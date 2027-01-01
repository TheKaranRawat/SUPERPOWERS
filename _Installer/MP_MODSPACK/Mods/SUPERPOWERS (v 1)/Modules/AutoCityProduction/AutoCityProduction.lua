--------------------------------------------------------------------------------
-- Automate City Production
--
-- UI-only InGameUIAddin. Adds a checkbox to the city screen. When enabled,
-- the city keeps its queue stocked with BUILDINGS (food -> production -> other)
-- and falls back to the Science process when nothing is left to build.
-- An available Monument comes before everything else and goes to the front.
--
-- MULTIPLAYER SAFETY / DETERMINISM
--   * This script never changes game state directly. Every change goes through
--     the same networked commands the stock city screen uses (Game.CityPushOrder
--     and the pop-order command), so all clients receive identical orders in the
--     same sequence.
--   * It only acts for the local human player's own cities, on that player's turn.
--   * No randomness, no clocks, no iteration over unordered tables. The building
--     catalog is sorted with a total order (tier, cost, id); cities and queues
--     are walked in their natural order. The same game state therefore always
--     produces the same commands.
--   * The on/off flag is UI-side data only (never read by gameplay code), so it
--     cannot cause desyncs. It is stored in the save file so it survives reloads.
--
-- ROBUSTNESS
--   * Every event handler is wrapped in pcall; an error is printed once to the
--     log and never propagates into the game or stops other cities.
--   * Networked commands apply a moment after they are sent. Each batch of
--     commands is recorded together with the queue states it should pass
--     through, and the city is left alone while the queue matches one of the
--     unfinished states, so the same command is never sent twice. Any other
--     queue means the player changed it, and the record is discarded.
--   * Only the Science process is ever removed from a queue; other processes and
--     items the player queued themselves are never removed.
--   * A Science process with anything queued behind it is removed. At turn start
--     this is done by rebuilding the queue (first push replaces the queue, the
--     rest are appended), which works for any city, selected or not. Pop
--     commands are only used from the city screen, where the stock pop message
--     is reliable.
--   * A Monument is placed at the front with the same kind of rebuild.
--
-- PERFORMANCE
--   * Building catalog is built once and cached in sorted priority order.
--   * Each turn automated cities get an O(queue length) check and a Monument
--     check.
--   * The full building scan runs every CHECK_INTERVAL_TURNS turns per city
--     (staggered by city ID), or immediately if the queue is completely empty.
--   * The city screen refresh handler exits early unless commands are pending
--     or Science is actually blocking something.
--------------------------------------------------------------------------------

-------------------------------- CONFIG ----------------------------------------
local CHECK_INTERVAL_TURNS = 8   -- full building scan every N turns per city
local MIN_QUEUE_DEPTH      = 4   -- keep at least this many non-process items queued
                                 -- (2 means the queue never runs dry mid-interval)
local DEBUG                = false
local MAX_QUEUE_LENGTH     = 6   -- the stock city screen shows 6 queue slots

-- Building types the automation must never queue, e.g. "BUILDING_CIRCUS"
local EXCLUDED_BUILDINGS = {
}

-- Always treated as food / production tier even if the data scan misses them
local FOOD_OVERRIDES = {
	"BUILDING_GRANARY", "BUILDING_AQUEDUCT", "BUILDING_HARBOR", "BUILDING_LIGHTHOUSE",
}
local PRODUCTION_OVERRIDES = {
	"BUILDING_WORKSHOP", "BUILDING_FORGE", "BUILDING_FACTORY", "BUILDING_STONE_WORKS",
	"BUILDING_WATERMILL", "BUILDING_HYDRO_PLANT", "BUILDING_SOLAR_PLANT",
}

local TOOLTIP   = "Automate this city's production.[NEWLINE][NEWLINE]Builds only buildings: food first, "
               .. "then production, then everything else. Switches to the Science process when "
               .. "nothing is left to build.[NEWLINE][NEWLINE]Items you queue yourself are never removed "
               .. "and you can reorder the queue freely. Automated items are always added at the end."
--------------------------------------------------------------------------------

-- Sanitize config so a bad edit can never cause a modulo-by-zero or a stuck queue
CHECK_INTERVAL_TURNS = math.max(1, math.floor(tonumber(CHECK_INTERVAL_TURNS) or 8))
MIN_QUEUE_DEPTH      = math.max(1, math.floor(tonumber(MIN_QUEUE_DEPTH) or 4))
MIN_QUEUE_DEPTH      = math.min(MIN_QUEUE_DEPTH, MAX_QUEUE_LENGTH)

local function Log(msg) if DEBUG then print("[AutoCity] " .. tostring(msg)) end end

-- Errors are always printed, but only the first time per location (no log spam)
local errorsSeen = {}
local function ReportError(where, err)
	if not errorsSeen[where] then
		errorsSeen[where] = true
		print("[AutoCity] error in " .. tostring(where) .. ": " .. tostring(err))
	end
end

local function Guard(where, fn)
	return function(...)
		local ok, err = pcall(fn, ...)
		if not ok then ReportError(where, err) end
	end
end

-- ===== Persistence (UI-side flag only) ======================================
local saveDB = nil
do
	local ok, db = pcall(function() return Modding.OpenSaveData() end)
	if ok then saveDB = db end
end

local flagCache = {}   -- flagCache[owner][cityID] = true/false

local function SaveKey(owner, id)
	return "AutoCity_" .. tostring(owner) .. "_" .. tostring(id)
end

local function IsAutomated(city)
	local owner, id = city:GetOwner(), city:GetID()
	local byOwner = flagCache[owner]
	if not byOwner then
		byOwner = {}
		flagCache[owner] = byOwner
	end
	local cached = byOwner[id]
	if cached == nil then
		cached = false
		if saveDB then
			local ok, v = pcall(function() return saveDB.GetValue(SaveKey(owner, id)) end)
			if ok and v == 1 then cached = true end
		end
		byOwner[id] = cached
	end
	return cached
end

local function SetAutomated(city, enabled)
	local owner, id = city:GetOwner(), city:GetID()
	local byOwner = flagCache[owner]
	if not byOwner then
		byOwner = {}
		flagCache[owner] = byOwner
	end
	byOwner[id] = enabled
	if saveDB then
		pcall(function() saveDB.SetValue(SaveKey(owner, id), enabled and 1 or 0) end)
	end
end

-- ===== Building catalog (built once) ========================================
local catalog = nil          -- sorted array of { id, tier, cost }
local catalogFailed = false
local scienceProcessID = nil
local scienceResolved = false

local function ForEachRow(tableName, fn)
	local ok, t = pcall(function() return GameInfo[tableName] end)
	if ok and t then
		pcall(function() for row in t() do fn(row) end end)
	end
end

local YIELD_TABLES = {
	"Building_YieldChanges", "Building_YieldModifiers", "Building_SeaPlotYieldChanges",
	"Building_SeaResourceYieldChanges", "Building_ResourceYieldChanges",
	"Building_FeatureYieldChanges", "Building_TerrainYieldChanges",
	"Building_RiverPlotYieldChanges", "Building_LakePlotYieldChanges",
	"Building_YieldChangesPerPop",
}

local function IsPlainBuilding(b)
	if not b.Cost or b.Cost <= 0 then return false end
	local classes = GameInfo.BuildingClasses
	local class = classes and b.BuildingClass and classes[b.BuildingClass]
	if class then
		-- World / team / national wonders have instance limits; normal buildings do not.
		if (class.MaxGlobalInstances or -1) > 0 then return false end
		if (class.MaxTeamInstances or -1) > 0 then return false end
		if (class.MaxPlayerInstances or -1) > 0 then return false end
	end
	return true
end

local function BuildCatalog()
	local foodSet, prodSet, excluded = {}, {}, {}

	for _, name in ipairs(YIELD_TABLES) do
		ForEachRow(name, function(row)
			if row.Yield and row.Yield > 0 and row.BuildingType then
				if row.YieldType == "YIELD_FOOD" then foodSet[row.BuildingType] = true
				elseif row.YieldType == "YIELD_PRODUCTION" then prodSet[row.BuildingType] = true end
			end
		end)
	end
	for _, t in ipairs(FOOD_OVERRIDES) do foodSet[t] = true end
	for _, t in ipairs(PRODUCTION_OVERRIDES) do prodSet[t] = true end
	for _, t in ipairs(EXCLUDED_BUILDINGS) do excluded[t] = true end

	local list = {}
	for b in GameInfo.Buildings() do
		if not excluded[b.Type] and IsPlainBuilding(b) then
			local tier = 3
			if b.BuildingClass == "BUILDINGCLASS_MONUMENT" then tier = 0
			elseif foodSet[b.Type] or (b.FoodKept and b.FoodKept > 0) then tier = 1
			elseif prodSet[b.Type] then tier = 2 end
			list[#list + 1] = { id = b.ID, tier = tier, cost = b.Cost }
		end
	end

	-- Strict total order (id is unique), so the result is identical on every client
	table.sort(list, function(a, b)
		if a.tier ~= b.tier then return a.tier < b.tier end
		if a.cost ~= b.cost then return a.cost < b.cost end
		return a.id < b.id
	end)
	Log("Catalog built with " .. #list .. " buildings")
	return list
end

local function GetCatalog()
	if catalog then return catalog end
	if catalogFailed then return nil end
	local ok, result = pcall(BuildCatalog)
	if ok and result then
		catalog = result
	else
		catalogFailed = true
		ReportError("BuildCatalog", result)
	end
	return catalog
end

local function GetScienceProcessID()
	if scienceResolved then return scienceProcessID end
	scienceResolved = true
	local ok, err = pcall(function()
		local procs = GameInfo.Processes
		local p = procs and procs["PROCESS_RESEARCH"]
		if p then
			scienceProcessID = p.ID
		else
			ForEachRow("Process_ProductionYields", function(row)
				if not scienceProcessID and row.YieldType == "YIELD_SCIENCE" then
					local proc = procs and procs[row.ProcessType]
					if proc then scienceProcessID = proc.ID end
				end
			end)
		end
	end)
	if not ok then ReportError("GetScienceProcessID", err) end
	return scienceProcessID
end

-- ===== Queue helpers =========================================================
-- Snapshot of a city's order queue. `entries` / `sig` describe the exact queue
-- contents and are used to recognise when our own commands have been applied.
local function ReadQueue(city)
	local sciID = GetScienceProcessID()
	local entries = {}
	local info = {
		length = 0,
		real = 0,              -- non-process entries (buildings, units, wonders, projects)
		lastRealIndex = -1,
		processCount = 0,      -- all processes in the queue
		scienceIndices = {},   -- ascending; Science processes only
		buildingSet = {},      -- building IDs already queued
		entries = entries,
		orders = {},           -- { orderType, data1, repeat flag } per slot (used to rebuild the queue)
		sig = "",
	}

	local length = city:GetOrderQueueLength() or 0
	info.length = length
	for i = 0, length - 1 do
		local orderType, data1, _, isRepeat = city:GetOrderFromQueue(i)
		entries[i + 1] = tostring(orderType) .. ":" .. tostring(data1)
		info.orders[i + 1] = { orderType, data1, isRepeat == true }
		if orderType == OrderTypes.ORDER_MAINTAIN then
			info.processCount = info.processCount + 1
			if sciID and data1 == sciID then
				info.scienceIndices[#info.scienceIndices + 1] = i
			end
		else
			info.real = info.real + 1
			info.lastRealIndex = i
			if orderType == OrderTypes.ORDER_CONSTRUCT and data1 then
				info.buildingSet[data1] = true
			end
		end
	end
	info.sig = table.concat(entries, "|")
	return info
end

-- Is there a Science process with anything else queued behind it?
-- Cheap, allocation-free test used by the (frequent) city screen refresh event.
local function HasBlockingScience(city)
	local sciID = GetScienceProcessID()
	if not sciID then return false end
	local length = city:GetOrderQueueLength() or 0
	if length < 2 then return false end
	local sciFound = false
	for i = 0, length - 1 do
		local orderType, data1 = city:GetOrderFromQueue(i)
		if orderType == OrderTypes.ORDER_MAINTAIN and data1 == sciID then
			sciFound = true
		elseif sciFound then
			return true
		end
	end
	return false
end

local function CityKey(city)
	return tostring(city:GetOwner()) .. ":" .. tostring(city:GetID())
end

-- Remove the order at `index` (0-based, same as GetOrderFromQueue).
-- The stock-UI message is used when the city is the selected one (proven path);
-- otherwise Game.CityPopOrder is used, which works for any city. Returns true
-- if a command was actually sent.
local function SendPop(city, index)
	local sel = UI.GetHeadSelectedCity()
	if sel and sel:GetOwner() == city:GetOwner() and sel:GetID() == city:GetID() then
		Game.SelectedCitiesGameNetMessage(GameMessageTypes.GAMEMESSAGE_POP_ORDER, index)
		return true
	end
	if Game.CityPopOrder then
		local ok = pcall(Game.CityPopOrder, city, index)
		if ok then return true end
	end
	return false
end

-- Networked commands apply a moment after they are sent, so a queue read right
-- afterwards is stale. pending[key] = { turn, waiting, final } remembers the
-- states the queue passes through while our commands land. While it matches an
-- unfinished state the city is left alone, which prevents duplicate pushes and
-- wrong-index pops.
local pending = {}
local sending = false   -- blocks re-entry if a command raises an event immediately

local function CommandsInFlight(city, q)
	local key = CityKey(city)
	local p = pending[key]
	if not p then return false end
	-- Done, expired, or changed by the player
	if p.turn ~= Game.GetGameTurn() or q.sig == p.final or not p.waiting[q.sig] then
		pending[key] = nil
		return false
	end
	return true
end

-- ops: array of { kind = "push", order = <OrderTypes>, data = <id>, replace = <bool> }
--                 { kind = "pop",  index = <0-based queue index> }
-- Pushes are sent first (append only, except a `replace` push which wipes the
-- queue and must be the first op), then pops from the highest index down, so
-- every index stays valid while the batch is applied.
-- Networked command args: city, order, data, bAlt (repeat), bReplace, bAppend
local function CommitBatch(city, q, ops)
	if #ops == 0 then return end

	local sim = {}
	for i = 1, #q.entries do sim[i] = q.entries[i] end
	local waiting = { [q.sig] = true }   -- queue states seen while commands apply

	sending = true
	local ok, err = pcall(function()
		for _, op in ipairs(ops) do
			if op.kind == "push" then
				if op.replace then
					-- Replace the whole queue (used when rebuilding it)
					Game.CityPushOrder(city, op.order, op.data, op.isRepeat == true, true, false)
					sim = {}
				else
					Game.CityPushOrder(city, op.order, op.data, op.isRepeat == true, false, true)
				end
				sim[#sim + 1] = tostring(op.order) .. ":" .. tostring(op.data)
			elseif SendPop(city, op.index) then
				table.remove(sim, op.index + 1)
			end
			waiting[table.concat(sim, "|")] = true
		end
	end)
	sending = false
	if not ok then ReportError("CommitBatch", err) end

	pending[CityKey(city)] = { turn = Game.GetGameTurn(), waiting = waiting, final = table.concat(sim, "|") }
end

local function FindBuildings(city, queuedSet, needed)
	local found = {}
	local list = GetCatalog()
	if not list then return found end
	for i = 1, #list do
		local id = list[i].id
		if not queuedSet[id] then
			local ok, can = pcall(city.CanConstruct, city, id)
			if ok and can then
				found[#found + 1] = id
				if #found >= needed then break end
			end
		end
	end
	return found
end

-- Monument's building ID if the city can start one and it isn't queued, else nil
local function FindMonument(city, queuedSet)
	for _, b in ipairs(GetCatalog() or {}) do
		if b.tier > 0 then break end   -- Monuments sort first
		if not queuedSet[b.id] then
			local ok, can = pcall(city.CanConstruct, city, b.id)
			if ok and can then return b.id end
		end
	end
	return nil
end

local function CityIsManageable(city)
	if not city then return false end
	if city.IsPuppet and city:IsPuppet() then return false end
	if city.IsRazing and city:IsRazing() then return false end
	return true
end

-- True if `city` belongs to the local active player, it is that player's turn,
-- the city can be managed, and automation is switched on for it.
local function CanAutomate(city)
	if not city or not CityIsManageable(city) then return false end
	local activeID = Game.GetActivePlayer()
	if not activeID or activeID < 0 or city:GetOwner() ~= activeID then return false end
	local player = Players[activeID]
	if not player or not player:IsTurnActive() then return false end
	return IsAutomated(city)
end

-- A rebuild wipes the queue and pushes it again, so an item the game would now
-- refuse would be lost. Returns true only if every queued item can be re-added.
local function CanRebuild(city, q)
	for _, o in ipairs(q.orders) do
		local orderType, data = o[1], o[2]
		local test, flag = nil, 1   -- 1 = continuing something already queued
		if orderType == OrderTypes.ORDER_TRAIN then test = city.CanTrain
		elseif orderType == OrderTypes.ORDER_CONSTRUCT then test = city.CanConstruct
		elseif orderType == OrderTypes.ORDER_CREATE then test = city.CanCreate
		elseif orderType == OrderTypes.ORDER_MAINTAIN then test, flag = city.CanMaintain, 0 end
		if not test then return false end
		local ok, can = pcall(test, city, data, flag)
		if not ok or not can then return false end
	end
	return true
end

-- ===== Core logic ============================================================
local function ProcessCity(city, fullScan)
	if sending then return end
	local q = ReadQueue(city)
	if CommandsInFlight(city, q) then return end

	-- Queue contains only Science process(es): nothing of the player's to protect
	local scienceOnly = q.length > 0 and q.real == 0 and q.processCount == #q.scienceIndices

	-- A Science process sitting in front of real items would block them forever.
	local blocked = false
	for _, idx in ipairs(q.scienceIndices) do
		if idx < q.lastRealIndex then blocked = true break end
	end

	-- Checked every time, not just on scan turns
	local monument = FindMonument(city, q.buildingSet)

	-- Science-only queues are handled immediately, not just on scan turns
	if not (monument or q.length == 0 or scienceOnly or fullScan or blocked) then return end

	-- If the queue can't be safely rebuilt, only append, and add nothing at all
	-- when Science is queued (appended items would be stuck behind it)
	local canRebuild = CanRebuild(city, q)
	local room = MAX_QUEUE_LENGTH - q.length
	if canRebuild then
		room = room + #q.scienceIndices   -- Science can be dropped to make space
	elseif #q.scienceIndices > 0 then
		room = 0
	end
	if room < 1 then monument = nil end

	local needed = MIN_QUEUE_DEPTH - q.real
	if monument then
		needed = needed - 1
		room = room - 1
		q.buildingSet[monument] = true   -- don't add it a second time
	end
	needed = math.min(needed, room)

	-- 1) Other buildings to add
	local added = {}
	if needed > 0 then
		added = FindBuildings(city, q.buildingSet, needed)
	end

	-- Anything appended lands behind every existing entry
	local appended = #added
	if monument and not canRebuild then appended = appended + 1 end
	local lastReal = q.lastRealIndex
	if appended > 0 then lastReal = q.length + appended - 1 end

	-- 2) Not enough to build: Science should trail the queue
	local sciPush = nil
	if needed > 0 and #added < needed and #added < room then
		local trailingScience = false
		for _, idx in ipairs(q.scienceIndices) do
			if idx > lastReal then trailingScience = true end
		end
		local otherProcess = (q.processCount > #q.scienceIndices)
		if not trailingScience and not otherProcess then
			local pid = GetScienceProcessID()
			if pid then
				local ok, can = pcall(city.CanMaintain, city, pid)
				if ok and can then
					sciPush = pid
					if DEBUG then Log("City " .. tostring(city:GetName()) .. " -> science process") end
				end
			end
		end
	end

	-- 3) Which Science entries must go (the ones in front of real items)
	local dropped, anyDrop = {}, false
	for _, idx in ipairs(q.scienceIndices) do
		if canRebuild and idx < lastReal then dropped[idx] = true anyDrop = true end
	end

	-- Rebuild the queue to put the Monument in front or to remove Science.
	-- The first push of a rebuild replaces the queue, the rest append.
	-- No pop commands, so this works for non-selected cities too.
	local rebuild = canRebuild and (monument ~= nil or anyDrop)
	local ops = {}
	local function push(order, data, isRepeat)
		ops[#ops + 1] = { kind = "push", order = order, data = data, isRepeat = isRepeat,
		                  replace = rebuild and #ops == 0 }
	end

	if monument then push(OrderTypes.ORDER_CONSTRUCT, monument) end
	if rebuild then
		for i, o in ipairs(q.orders) do
			if not dropped[i - 1] then push(o[1], o[2], o[3]) end
		end
	end
	for _, id in ipairs(added) do push(OrderTypes.ORDER_CONSTRUCT, id) end
	if sciPush then push(OrderTypes.ORDER_MAINTAIN, sciPush) end

	CommitBatch(city, q, ops)
end

local function TurnStartCity(city, turn)
	if IsAutomated(city) and CityIsManageable(city) then
		local fullScan = ((turn + city:GetID()) % CHECK_INTERVAL_TURNS) == 0
		ProcessCity(city, fullScan)
	end
end

local function OnActivePlayerTurnStart()
	local playerID = Game.GetActivePlayer()
	if not playerID or playerID < 0 then return end
	local player = Players[playerID]
	if not player or not player:IsAlive() or not player:IsHuman() then return end

	local turn = Game.GetGameTurn()
	for city in player:Cities() do
		-- One bad city must never stop the others from being processed
		local ok, err = pcall(TurnStartCity, city, turn)
		if not ok then ReportError("TurnStartCity", err) end
	end
end

-- ===== Checkbox / UI =========================================================
local checkbox = Controls and Controls.AutoCityCheckbox
local cityScreenOpen = false
local isRefreshing = false  -- guards against SetCheck re-triggering the handler

local function RefreshButton()
	if not checkbox then return end
	local city = UI.GetHeadSelectedCity()
	if cityScreenOpen and city and city:GetOwner() == Game.GetActivePlayer() and CityIsManageable(city) then
		isRefreshing = true
		-- The flag is always cleared, even if SetCheck errors, or the checkbox would go dead
		local ok, err = pcall(function() checkbox:SetCheck(IsAutomated(city)) end)
		isRefreshing = false
		if not ok then ReportError("SetCheck", err) end
		ContextPtr:SetHide(false)
	else
		ContextPtr:SetHide(true)
	end
end

local SafeRefreshButton = Guard("RefreshButton", RefreshButton)

-- Strips Science processes that have something queued behind them; it never
-- adds anything. Runs every CHECK_SECONDS while the city screen is open, because the
-- dirty event can fire before a newly queued item has been applied.
local function StripBlockingScience()
	if sending or not cityScreenOpen then return end
	local city = UI.GetHeadSelectedCity()
	if not CanAutomate(city) then return end

	-- Clear the pending record as soon as our own commands have landed
	if pending[CityKey(city)] then CommandsInFlight(city, ReadQueue(city)) end

	if not HasBlockingScience(city) then return end
	local q = ReadQueue(city)
	if CommandsInFlight(city, q) then return end

	local sciID = GetScienceProcessID()
	local lastOther = -1
	for i, o in ipairs(q.orders) do
		if not (o[1] == OrderTypes.ORDER_MAINTAIN and o[2] == sciID) then lastOther = i - 1 end
	end

	local ops = {}
	for n = #q.scienceIndices, 1, -1 do
		local idx = q.scienceIndices[n]
		if idx < lastOther then
			ops[#ops + 1] = { kind = "pop", index = idx }
		end
	end
	CommitBatch(city, q, ops)
end

local function OnCityScreenDirty()
	SafeRefreshButton()
	StripBlockingScience()
end

local function OnCheckChanged(bIsChecked)
	if isRefreshing then return end

	local city = UI.GetHeadSelectedCity()
	if not city or city:GetOwner() ~= Game.GetActivePlayer() or not CityIsManageable(city) then return end

	local enabled = bIsChecked and true or false
	SetAutomated(city, enabled)

	if enabled then
		pcall(function()
			local name = Locale.ConvertTextKey(city:GetNameKey())
			Events.GameplayAlertMessage("Production automation enabled for " .. name)
		end)
		-- Act right away (only on our own turn) so the city isn't left idle
		local activeID = Game.GetActivePlayer()
		local player = activeID and activeID >= 0 and Players[activeID] or nil
		if player and player:IsTurnActive() then ProcessCity(city, true) end
	end
end

local function SafeAdd(eventName, fn)
	local ok, ev = pcall(function() return Events[eventName] end)
	if ok and ev then
		ev.Add(Guard(eventName, fn))
	else
		Log("Event missing: " .. eventName)
	end
end

local function OnEnterCityScreen()
	cityScreenOpen = true
	SafeRefreshButton()
	local city = UI.GetHeadSelectedCity()
	if CanAutomate(city) then
		ProcessCity(city, false)
	end
end

local function OnExitCityScreen()
	cityScreenOpen = false
	SafeRefreshButton()
end

ContextPtr:SetHide(true)
if checkbox then
	-- Label comes from the XML String attribute (CheckBox has no SetText).
	-- Tooltip is guarded so a missing method can never break script loading.
	pcall(function() checkbox:SetToolTipString(TOOLTIP) end)
	local ok, err = pcall(function()
		checkbox:RegisterCheckHandler(Guard("OnCheckChanged", OnCheckChanged))
	end)
	if not ok then ReportError("RegisterCheckHandler", err) end
else
	print("[AutoCity] Controls.AutoCityCheckbox not found - check the XML file")
end

-- Only ticks while this context is visible (i.e. on the city screen).
-- The update fires every frame, so add up frame times and check only now and then.
local CHECK_SECONDS = 0.10   -- 0.25 = 4 checks per second
local elapsed = 0
local SafeStrip = Guard("StripBlockingScience", StripBlockingScience)
ContextPtr:SetUpdate(function(fDTime)
	elapsed = elapsed + (fDTime or 0)
	if elapsed < CHECK_SECONDS then return end
	elapsed = 0
	SafeStrip()
end)

SafeAdd("SerialEventEnterCityScreen", OnEnterCityScreen)
SafeAdd("SerialEventExitCityScreen", OnExitCityScreen)
SafeAdd("SerialEventCityScreenDirty", OnCityScreenDirty)
SafeAdd("ActivePlayerTurnStart", OnActivePlayerTurnStart)