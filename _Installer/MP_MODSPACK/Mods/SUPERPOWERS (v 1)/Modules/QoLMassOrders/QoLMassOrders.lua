--------------------------------------------------------------------
-- QoL Mass Orders (simple)
--   Ctrl/Shift + CLICK on the Sleep / Alert / Upgrade button in the unit
--   panel applies the same order to all your other units, then shows a
--   message with how many units were affected.
--
-- The unit panel belongs to the base game and can't be hooked directly,
-- so on Ctrl/Shift+click we remember the selected unit's state. When the
-- game reports the unit changed (slept / sentried / gold spent on upgrade),
-- we apply the same order to all your other units.
--
-- Multiplayer / determinism notes:
--   * Every order goes through Game.HandleAction, i.e. the normal network
--     command path. The engine re-validates each command, so nothing here
--     can desync. Local-only state (selection, timers, message text) never
--     influences game state except through those commands.
--   * Units are processed in ascending unit-ID order (a snapshot taken up
--     front), so the same click always produces the same command sequence
--     regardless of container iteration order or units created/destroyed
--     while the batch runs (e.g. upgrades replace the old unit).
--   * No random numbers and no wall-clock / CPU-clock values are used.
--     The click window is measured with the engine's per-frame delta time.
--------------------------------------------------------------------

local MAX_ORDERS   = 250
local CLICK_WINDOW = 3.0   -- seconds (frame time) to wait for the click's effect;
                           -- a bit generous so network latency in MP doesn't miss it

local ACTIONS = {
	sleep   = "MISSION_SLEEP",
	alert   = "MISSION_ALERT",
	upgrade = "COMMAND_UPGRADE",
}

local actionCache = {}
local busy = false
local pending = nil   -- { playerID, unitID, unitType, activity, gold, canUpgrade, age, known }

---------------------------------------------------------------- helpers
local function GetActionIndex(typeName)
	local cached = actionCache[typeName]
	if cached ~= nil then
		if cached == false then return nil end
		return cached
	end
	actionCache[typeName] = false
	local ok, found = pcall(function()
		for i = 0, #GameInfoActions do
			local action = GameInfoActions[i]
			if action and action.Type == typeName then
				return i
			end
		end
		return nil
	end)
	if ok and found ~= nil then
		actionCache[typeName] = found
		return found
	end
	print("QoLMassOrders: action not found: " .. tostring(typeName))
	return nil
end

local function ShouldProcess(unit, mode)
	if unit:IsDelayedDeath() or unit:IsAutomated() then return false end
	if mode == "sleep" then
		return unit:GetActivityType() ~= ActivityTypes.ACTIVITY_SLEEP
	elseif mode == "alert" then
		return unit:GetActivityType() ~= ActivityTypes.ACTIVITY_SENTRY
	else
		return unit:CanUpgradeRightNow()
	end
end

-- Returns the gold cost of upgrading, or nil if it can't be determined.
local function UpgradeCost(unit)
	local ok, cost = pcall(function()
		return unit:UpgradePrice(unit:GetUpgradeUnitType())
	end)
	if ok and type(cost) == "number" then return cost end
	return nil
end

-- Snapshot of all unit IDs (sorted, so order is deterministic) plus a set.
-- Taking a snapshot first means we never iterate the live unit list while
-- orders (especially upgrades, which destroy + create units) modify it.
local function CollectUnitIDs(player)
	local ids, set = {}, {}
	for unit in player:Units() do
		local id = unit:GetID()
		ids[#ids + 1] = id
		set[id] = true
	end
	table.sort(ids)
	return ids, set
end

---------------------------------------------------------------- work
-- Returns the number of orders issued.
--   skipUnitID : the unit the player actually clicked (already handled)
--   knownIDs   : set of unit IDs that existed at click time; anything else
--                (e.g. the freshly upgraded replacement unit) is ignored
local function DoWork(mode, skipUnitID, knownIDs)
	local playerID = Game.GetActivePlayer()
	local player = Players[playerID]
	if player == nil or not player:IsAlive() or not player:IsHuman() then return 0 end
	if not player:IsTurnActive() then return 0 end

	local actionIdx = GetActionIndex(ACTIONS[mode])
	if actionIdx == nil then return 0 end

	local previous = UI.GetHeadSelectedUnit()
	local prevID = previous and previous:GetID()
	local gold = player:GetGold()
	local issued = 0

	local ids = CollectUnitIDs(player)

	for _, id in ipairs(ids) do
		if issued >= MAX_ORDERS then break end
		if id ~= skipUnitID and (knownIDs == nil or knownIDs[id]) then
			-- one bad unit must never abort the whole batch
			local ok, err = pcall(function()
				local unit = player:GetUnitByID(id)
				if unit == nil or not ShouldProcess(unit, mode) then return end

				local cost = 0
				if mode == "upgrade" then
					cost = UpgradeCost(unit)
					if cost == nil or cost > gold then return end
				end

				UI.ClearSelectionList()
				UI.SelectUnit(unit)
				if Game.CanHandleAction(actionIdx) then
					Game.HandleAction(actionIdx)
					gold = gold - cost
					issued = issued + 1
				end
			end)
			if not ok then
				print("QoLMassOrders: unit " .. tostring(id) .. " failed: " .. tostring(err))
			end
		end
	end

	-- restore the player's selection
	pcall(function()
		UI.ClearSelectionList()
		if prevID then
			local u = player:GetUnitByID(prevID)
			if u then UI.SelectUnit(u) end
		end
	end)
	return issued
end

local function Notify(mode, count)
	local text
	if mode == "sleep" then
		text = (count == 1) and "1 unit was put on sleep"
			or (count .. " units were put on sleep")
	elseif mode == "alert" then
		text = (count == 1) and "1 unit was put on alert"
			or (count .. " units were put on alert")
	else
		text = (count == 1) and "1 unit was upgraded"
			or (count .. " units were upgraded")
	end
	local ok, err = pcall(function() Events.GameplayAlertMessage(text) end)
	if not ok then print("QoLMassOrders: notify failed: " .. tostring(err)) end
end

local function Run(mode, skipUnitID, knownIDs)
	if busy then return end
	busy = true
	local ok, result = pcall(DoWork, mode, skipUnitID, knownIDs)
	busy = false
	if not ok then
		print("QoLMassOrders error: " .. tostring(result))
		return
	end
	-- +1 for the unit you actually clicked, which the game already handled
	Notify(mode, (result or 0) + 1)
end

---------------------------------------------------------------- clicks
local function SnapshotClick()
	pending = nil
	if busy then return end
	if not (UIManager:GetControl() or UIManager:GetShift()) then return end

	local playerID = Game.GetActivePlayer()
	local player = Players[playerID]
	if player == nil or not player:IsHuman() or not player:IsTurnActive() then return end

	local unit = UI.GetHeadSelectedUnit()
	if unit == nil or unit:GetOwner() ~= playerID then return end

	local _, known = CollectUnitIDs(player)
	pending = {
		playerID   = playerID,
		unitID     = unit:GetID(),
		unitType   = unit:GetUnitType(),
		activity   = unit:GetActivityType(),
		gold       = player:GetGold(),
		canUpgrade = unit:CanUpgradeRightNow(),
		age        = 0,
		known      = known,
	}
end

local function CheckPendingInner()
	if pending == nil or busy then return end
	if pending.age > CLICK_WINDOW then pending = nil return end

	-- active player changed (hotseat) or player is gone: drop it
	if Game.GetActivePlayer() ~= pending.playerID then pending = nil return end
	local player = Players[pending.playerID]
	if player == nil then pending = nil return end

	local unit = player:GetUnitByID(pending.unitID)

	-- upgrade clicked: gold dropped, the unit could upgrade before, and the
	-- clicked unit is now gone/replaced (upgrading swaps in a new unit).
	-- Requiring the unit change avoids false triggers from unrelated gold
	-- changes (purchases, turn processing...).
	if pending.canUpgrade and player:GetGold() < pending.gold then
		if unit == nil or unit:GetUnitType() ~= pending.unitType then
			local known = pending.known
			pending = nil
			Run("upgrade", nil, known)
			return
		end
	end

	if unit == nil then return end
	local act = unit:GetActivityType()
	if act ~= pending.activity then
		local id, known = pending.unitID, pending.known
		if act == ActivityTypes.ACTIVITY_SLEEP then
			pending = nil
			Run("sleep", id, known)
		elseif act == ActivityTypes.ACTIVITY_SENTRY then
			pending = nil
			Run("alert", id, known)
		end
	end
end

local function CheckPending()
	if pending == nil then return end   -- cheap early-out; this event fires a lot
	local ok, err = pcall(CheckPendingInner)
	if not ok then
		print("QoLMassOrders: check failed: " .. tostring(err))
		pending = nil
	end
end

Events.SerialEventUnitInfoDirty.Add(CheckPending)

-- Per-frame: age the pending click (so it expires reliably even if no more
-- events arrive) and poll once more in case the dirty event fired before the
-- unit's new state was visible (can happen with network latency in MP).
ContextPtr:SetUpdate(function(fDTime)
	if pending == nil then return end
	pending.age = pending.age + (tonumber(fDTime) or 0)
	CheckPending()
end)

function InputHandler(uiMsg, wParam, lParam)
	if MouseEvents ~= nil and uiMsg == MouseEvents.LButtonDown then
		local ok, err = pcall(SnapshotClick)
		if not ok then
			pending = nil
			print("QoLMassOrders: snapshot failed: " .. tostring(err))
		end
	end
	return false   -- never swallow input
end
ContextPtr:SetInputHandler(InputHandler)
print("QoLMassOrders: loaded")