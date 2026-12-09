-------------------------------------------------------------------------------
-- AINavalReinforcements.lua  (v3.2 - hardened: unit class based, automatic
--                              upgrades, resource requirements)
-- Grants AI civs naval units (Capital ship / Escort / Carrier) in their
-- capital (or largest coastal city) once a tech is known. Every naval TYPE has
-- its OWN threshold and is topped up only when the AI owns fewer units of that
-- type than that type's threshold (per-type thresholds).
--
-- Tiers are resolved by UNIT CLASS per civilization, so a civ whose unique
-- unit replaces a class (Civilization_UnitClassOverrides) is granted its
-- unique unit instead of the default one.
--
-- AUTOMATIC UPGRADES: each tier's tech requirement is read from the resolved
-- unit's PrereqTech in the database. As soon as a civ researches the tech for
-- a newer tier, that tier is granted instead of the older one. Nothing to
-- maintain by hand; add Tech = "TECH_X" to a tier only to override.
--
-- RESOURCE REQUIREMENTS: a unit is only granted if the civ has the spare
-- strategic resources it needs (e.g. uranium for nuclear carriers). The
-- requirements are read from the database. Optionally falls back to the newest
-- older tier the civ can afford.
--
-- v3.2 CHANGES (review / hardening pass):
--   * FIX: column detection no longer relies on pairs() over a sample row
--     (NULL columns may be absent from a row, which could hide the legacy
--     Units.ResourceType column for every unit). Every column read is now a
--     pcall-protected read; a column is only treated as missing if the read
--     actually throws, and that result is remembered.
--   * FIX: threshold rounding. 10 cities * 0.3 is 3.0000000000000004 in
--     floating point and math.ceil turned it into 4. A small epsilon is now
--     subtracted before rounding up.
--   * Turn handler and Resolve() are wrapped in pcall; errors are logged
--     (capped) instead of propagating. No auto-disable on runtime errors, as
--     that could desync a multiplayer game if an error hit only one machine.
--   * CONFIG sections that are missing/malformed fall back to defaults.
--   * Deterministic: no pairs() over config tables, explicit city-ID
--     tie-break, duplicate GrantOrder entries removed.
--   * Performance: spawn city is looked up BEFORE iterating units (landlocked
--     AIs skip the unit scan); DB data (default unit per class, PrereqTech per
--     unit, resource requirement index) is resolved once and cached.
--
-- Multiplayer safe : no UI calls, no randomness, no stored gameplay state.
--                    Only runs for AI players inside GameEvents.PlayerDoTurn
--                    and uses ipairs-only iteration, so every client does
--                    exactly the same thing. Cached data is static database
--                    content, identical on every machine.
-- Performance      : each AI is checked once every CheckInterval turns
--                    (staggered by player ID), cheap checks first, per-civ
--                    unit lookups cached, one pass over the player's units.
-------------------------------------------------------------------------------

---------------------------------------------------------------------------
-- CONFIG
---------------------------------------------------------------------------
local CONFIG = {
	Enabled = true,
	Debug   = false,           -- prints to Lua.log

	-- Nothing happens until the civ has this tech.
	ActivationTech = "TECH_FLIGHT",

	-- Only check each AI every N turns (staggered per player to spread load).
	CheckInterval = 10,

	-- Per-type thresholds. For each type:
	--     threshold = BaseThreshold + (cities * UnitsPerCity),
	--     rounded up, then clamped to MinThreshold..MaxThreshold.
	-- A type is topped up only while the AI owns fewer units of that type
	-- (every class listed in that type's Tiers counts) than its threshold.
	-- Any field left out of a type falls back to Default.
	Thresholds = {
		Default = { BaseThreshold = 0, UnitsPerCity = 1, MinThreshold = 2, MaxThreshold = 6 },

		Capital = { BaseThreshold = 0, UnitsPerCity = 0.5, MinThreshold = 2, MaxThreshold = 6 },
		Escort  = { BaseThreshold = 0, UnitsPerCity = 1,   MinThreshold = 3, MaxThreshold = 10 },
		Carrier = { BaseThreshold = 0, UnitsPerCity = 0.3, MinThreshold = 1, MaxThreshold = 3 },
	},

	-- Max units of each type to grant per check while below ITS threshold.
	GrantPerType = {
		Capital = 1,
		Escort  = 3,
		Carrier = 1,
	},

	-- Order served in. The starting point rotates every check so small
	-- deficits are not always filled by the first type.
	GrantOrder = { "Capital", "Escort", "Carrier" },

	-- Hard cap on total units granted in a single check, all types combined
	-- (safety valve).
	MaxGrantsPerCheck = 5,

	-- Only grant a unit if the civ has the spare strategic resources it needs
	-- (uranium for nuclear carriers, oil for battleships, etc.).
	RequireResources = true,

	-- If the newest researched tier can't be afforded, grant the newest older
	-- tier the civ CAN afford instead. false = grant nothing for that type.
	FallbackToOlderTier = true,

	-- If the capital is not coastal, spawn in the largest coastal city.
	FallbackToCoastalCity = true,

	-- Minimum size of adjacent water body for a city to count as coastal.
	-- nil = the game's own ocean threshold (recommended; keeps ships out of
	-- lakes). Only set a number if you deliberately want smaller seas.
	MinWaterSize = nil,

	-- true = AI only. false = also affects humans (not recommended).
	AIOnly = true,

	-- Optional AI behaviour assigned to granted units (missing = default).
	UnitAI = {
		Capital = "UNITAI_ASSAULT_SEA",
		Escort  = "UNITAI_ESCORT_SEA",
		Carrier = "UNITAI_CARRIER_SEA",
	},

	-- Promotions given to every granted unit. "All" applies to every type;
	-- the other lists apply to that type only. Leave a list empty for none.
	Promotions = {
		All     = { "PROMOTION_ENEMY_WAR_FURY" },
		Capital = {},
		Escort  = {},
		Carrier = {},
	},

	-- Upgrade tiers per type, OLDEST to NEWEST. The newest entry whose tech
	-- the civ has researched is what gets granted.
	--
	-- Each tier is identified by a unit CLASS:
	--     { Class = "UNITCLASS_FRIGATE" }
	-- or, for convenience, by any unit of that class (its class is looked up):
	--     { Unit = "UNIT_FRIGATE" }
	-- For each civ the class is resolved to that civ's own unit. The tech
	-- requirement is read from that unit's PrereqTech. Add Tech = "TECH_X" to
	-- a tier to override it. Verify names against your ruleset / mods.
	Tiers = {
		Capital = {
			{ Class = "UNITCLASS_DREADNOUGHT"       },
			{ Class = "UNITCLASS_BATTLESHIP"        },
			{ Class = "UNITCLASS_FUTURE_BATTLESHIP" },
		},
		Escort = {
			{ Class = "UNITCLASS_IRONCLAD"         },
			{ Class = "UNITCLASS_DESTROYER"        },
			{ Class = "UNITCLASS_MODERN_DESTROYER" },
		},
		Carrier = {
			{ Class = "UNITCLASS_CARRIER"         },
			{ Class = "UNITCLASS_NUCLEAR_CARRIER" },
			{ Class = "UNITCLASS_SUPER_CARRIER"   },
		},
	},
}

---------------------------------------------------------------------------
-- INTERNALS
---------------------------------------------------------------------------
local function dprint(...)
	if CONFIG.Debug then print("[AINavalReinf]", ...) end
end

local function num(value, default)
	value = tonumber(value)
	if value == nil then return default end
	return value
end

-- Error logging is capped so a repeating error cannot flood Lua.log. This
-- counter only affects printing, never gameplay, so it cannot desync clients.
local ERROR_LOG_LIMIT = 10
local errorCount = 0
local function LogError(where, err)
	errorCount = errorCount + 1
	if errorCount <= ERROR_LOG_LIMIT then
		print("[AINavalReinf] ERROR in " .. tostring(where) .. ": " .. tostring(err))
		if errorCount == ERROR_LOG_LIMIT then
			print("[AINavalReinf] further errors suppressed")
		end
	end
end

local activationTechID = nil
local maxMajorCivs     = 22
local typeOrder        = {}   -- ordered, de-duplicated list of type names (from GrantOrder)
local resolvedTiers    = {}   -- [typeName] = { {classID=, techID=<id or nil>, defaultUnitID=<id or false>}, ... }
local classToType      = {}   -- [unitClassID] = typeName (configured classes count toward that type's total)
local thresholds       = {}   -- [typeName] = { base=, perCity=, min=, max= }
local classOverrides   = {}   -- [civID][classID] = unitID, or false if the civ has no unit of that class
local civCache         = {}   -- [civID][typeName] = { {unitID=, techID=<id or false>}, ... }
local unitAI           = {}   -- [typeName] = UnitAI enum value
local promotionIDs     = {}   -- [typeName] = { promotionID, ... }
local unitReqCache     = {}   -- [unitID] = { {resID=, cost=}, ... }
local unitTechCache    = {}   -- [unitID] = { ok=bool, tech=<id or false> }
local resReqIndex      = nil  -- [unitTypeName] = { {resID=, cost=}, ... } (built lazily, once)

-- Safe column read for GameInfo rows (and any other table). Indexing a column
-- that does not exist on a GameInfo row throws "Cannot find key". The read is
-- pcall-protected; if it throws, that column is remembered as missing for this
-- tag so it is not attempted (and logged) again. A column that exists but is
-- NULL simply returns nil without throwing, so it is NOT marked missing.
local missingColumns = {}   -- ["tag.column"] = true

local function SafeGet(row, key, tag)
	if row == nil then return nil end
	local id = tostring(tag) .. "." .. tostring(key)
	if missingColumns[id] then return nil end
	local ok, value = pcall(function() return row[key] end)
	if ok then return value end
	missingColumns[id] = true
	return nil
end

local function BuildTypeOrder()
	typeOrder = {}
	local seen = {}
	local src = CONFIG.GrantOrder
	if type(src) ~= "table" then return end
	for _, typeName in ipairs(src) do
		if type(typeName) == "string" and not seen[typeName] then
			seen[typeName] = true
			typeOrder[#typeOrder + 1] = typeName
		end
	end
end

local function Resolve()
	CONFIG.CheckInterval     = math.max(1, math.floor(num(CONFIG.CheckInterval, 1)))
	CONFIG.MaxGrantsPerCheck = num(CONFIG.MaxGrantsPerCheck, 999)

	BuildTypeOrder()
	if #typeOrder == 0 then
		print("[AINavalReinf] ERROR: GrantOrder is empty or invalid - script disabled")
		CONFIG.Enabled = false
		return
	end

	if GameDefines ~= nil then
		maxMajorCivs = num(SafeGet(GameDefines, "MAX_MAJOR_CIVS", "GameDefines"), maxMajorCivs)
	end

	activationTechID = GameInfoTypes[CONFIG.ActivationTech]
	if activationTechID == nil then
		print("[AINavalReinf] ERROR: unknown ActivationTech " .. tostring(CONFIG.ActivationTech) .. " - script disabled")
		CONFIG.Enabled = false
		return
	end

	-- Unique unit overrides: which unit a civ uses for a unit class.
	for row in GameInfo.Civilization_UnitClassOverrides() do
		local civID   = GameInfoTypes[SafeGet(row, "CivilizationType", "Overrides")]
		local classID = GameInfoTypes[SafeGet(row, "UnitClassType", "Overrides")]
		if civID ~= nil and classID ~= nil then
			if classOverrides[civID] == nil then classOverrides[civID] = {} end
			local unitName = SafeGet(row, "UnitType", "Overrides")
			local unitID = unitName and GameInfoTypes[unitName] or nil
			classOverrides[civID][classID] = unitID or false
		end
	end

	-- Per-type thresholds (missing fields fall back to Default, then to built-ins).
	local thrCfg = type(CONFIG.Thresholds) == "table" and CONFIG.Thresholds or {}
	local thrDef = type(thrCfg.Default) == "table" and thrCfg.Default or {}
	for _, typeName in ipairs(typeOrder) do
		local t = type(thrCfg[typeName]) == "table" and thrCfg[typeName] or {}
		local minT = num(t.MinThreshold, num(thrDef.MinThreshold, 0))
		local maxT = num(t.MaxThreshold, num(thrDef.MaxThreshold, 999))
		if maxT < minT then maxT = minT end
		thresholds[typeName] = {
			base    = num(t.BaseThreshold, num(thrDef.BaseThreshold, 0)),
			perCity = num(t.UnitsPerCity, num(thrDef.UnitsPerCity, 1)),
			min     = minT,
			max     = maxT,
		}
	end

	-- Configured tiers -> class IDs (+ default unit and optional tech override).
	local tiersCfg = type(CONFIG.Tiers) == "table" and CONFIG.Tiers or {}
	for _, typeName in ipairs(typeOrder) do
		local list = {}
		local src = tiersCfg[typeName]
		if type(src) == "table" then
			for _, tier in ipairs(src) do
				local label = "?"
				local className = nil
				if type(tier) == "table" then
					label = tostring(tier.Class or tier.Unit)
					if tier.Class ~= nil then
						className = tier.Class
					elseif tier.Unit ~= nil then
						local info = GameInfo.Units[tier.Unit]
						if info ~= nil then className = SafeGet(info, "Class", "Units") end
					end
				end

				local classID = className ~= nil and GameInfoTypes[className] or nil
				local ok = true
				local techID = nil
				if classID == nil then
					print("[AINavalReinf] WARNING: unit/class not found, skipping: " .. label)
					ok = false
				elseif tier.Tech ~= nil then
					techID = GameInfoTypes[tier.Tech]
					if techID == nil then
						print("[AINavalReinf] WARNING: tech not found (" .. tostring(tier.Tech) .. "), skipping " .. label)
						ok = false
					end
				end

				if ok then
					-- Default unit of the class, resolved once here.
					local defaultUnitID = false
					local classInfo = GameInfo.UnitClasses[className]
					local defName = classInfo ~= nil and SafeGet(classInfo, "DefaultUnit", "UnitClasses") or nil
					if defName ~= nil and GameInfoTypes[defName] ~= nil then
						defaultUnitID = GameInfoTypes[defName]
					end

					list[#list + 1] = { classID = classID, techID = techID, defaultUnitID = defaultUnitID }
					if classToType[classID] == nil then
						classToType[classID] = typeName
					elseif classToType[classID] ~= typeName then
						print("[AINavalReinf] WARNING: class of " .. label .. " already belongs to type " .. classToType[classID] .. "; it will count there")
					end
				end
			end
		else
			print("[AINavalReinf] WARNING: no tiers configured for type " .. tostring(typeName))
		end
		resolvedTiers[typeName] = list
	end

	-- Optional unit AI per type (ipairs over the type list keeps it deterministic).
	local aiCfg = type(CONFIG.UnitAI) == "table" and CONFIG.UnitAI or {}
	for _, typeName in ipairs(typeOrder) do
		local aiName = aiCfg[typeName]
		if aiName ~= nil then
			local aiID = GameInfoTypes[aiName]
			if aiID == nil and UnitAITypes ~= nil then aiID = SafeGet(UnitAITypes, aiName, "UnitAITypes") end
			if aiID ~= nil then
				unitAI[typeName] = aiID
			else
				print("[AINavalReinf] WARNING: unknown unit AI '" .. tostring(aiName) .. "', using default")
			end
		end
	end

	-- Promotions per type (the "All" list is added to every type).
	local promoCfg = type(CONFIG.Promotions) == "table" and CONFIG.Promotions or {}
	local allIDs = {}
	for _, promoName in ipairs(type(promoCfg.All) == "table" and promoCfg.All or {}) do
		local promoID = GameInfoTypes[promoName]
		if promoID ~= nil then
			allIDs[#allIDs + 1] = promoID
		else
			print("[AINavalReinf] WARNING: unknown promotion '" .. tostring(promoName) .. "', ignoring")
		end
	end
	for _, typeName in ipairs(typeOrder) do
		local ids = {}
		for _, promoID in ipairs(allIDs) do ids[#ids + 1] = promoID end
		local own = type(promoCfg[typeName]) == "table" and promoCfg[typeName] or {}
		for _, promoName in ipairs(own) do
			local promoID = GameInfoTypes[promoName]
			if promoID ~= nil then
				ids[#ids + 1] = promoID
			else
				print("[AINavalReinf] WARNING: unknown promotion '" .. tostring(promoName) .. "', ignoring")
			end
		end
		promotionIDs[typeName] = ids
	end
end

-- Tech requirement of a unit (from PrereqTech), cached.
-- Returns ok, techID  (techID = false means "no tech requirement").
-- ok = false means PrereqTech names a tech that does not exist: skip the unit.
local function GetUnitTech(unitID)
	local cached = unitTechCache[unitID]
	if cached == nil then
		cached = { ok = true, tech = false }
		local unitInfo = GameInfo.Units[unitID]
		local techName = unitInfo ~= nil and SafeGet(unitInfo, "PrereqTech", "Units") or nil
		if techName ~= nil then
			local techID = GameInfoTypes[techName]
			if techID == nil then
				cached.ok = false
			else
				cached.tech = techID
			end
		end
		unitTechCache[unitID] = cached
	end
	return cached.ok, cached.tech
end

-- The civ's own unit for each tier of a type (unique units substituted), cached.
-- The tech for each tier comes from the resolved unit's PrereqTech unless the
-- tier specifies Tech explicitly. This is what makes upgrades automatic.
local function GetCivTiers(civID, typeName)
	local perCiv = civCache[civID]
	if perCiv == nil then
		perCiv = {}
		civCache[civID] = perCiv
	end
	local cached = perCiv[typeName]
	if cached ~= nil then return cached end

	local list = {}
	local overrides = classOverrides[civID]
	for _, tier in ipairs(resolvedTiers[typeName] or {}) do
		local unitID
		if overrides ~= nil and overrides[tier.classID] ~= nil then
			unitID = overrides[tier.classID]            -- unique unit, or false (none)
		else
			unitID = tier.defaultUnitID                 -- default unit of the class, or false
		end

		if unitID then
			local ok = true
			local techID = tier.techID
			if techID == nil then
				ok, techID = GetUnitTech(unitID)
			end
			if ok then
				list[#list + 1] = { unitID = unitID, techID = techID }
			end
		end
	end

	perCiv[typeName] = list
	return list
end

-- Builds, once, an index of Unit_ResourceQuantityRequirements by unit type.
local function BuildResourceIndex()
	resReqIndex = {}
	local okTable, tbl = pcall(function() return GameInfo.Unit_ResourceQuantityRequirements end)
	if not okTable or tbl == nil then return end

	local okLoop, err = pcall(function()
		for row in tbl() do
			local unitType = SafeGet(row, "UnitType", "ResReq")
			local resName  = SafeGet(row, "ResourceType", "ResReq")
			local resID    = resName ~= nil and GameInfoTypes[resName] or nil
			if unitType ~= nil and resID ~= nil then
				local list = resReqIndex[unitType]
				if list == nil then
					list = {}
					resReqIndex[unitType] = list
				end
				list[#list + 1] = { resID = resID, cost = num(SafeGet(row, "Cost", "ResReq"), 1) }
			end
		end
	end)
	if not okLoop then LogError("BuildResourceIndex", err) end
end

-- Strategic resources a unit needs, read from the database and cached.
local function GetUnitResourceReqs(unitID)
	local reqs = unitReqCache[unitID]
	if reqs ~= nil then return reqs end

	reqs = {}
	local info = GameInfo.Units[unitID]
	if info ~= nil then
		local seen = {}

		-- Standard source: Unit_ResourceQuantityRequirements (UnitType, ResourceType, Cost).
		if resReqIndex == nil then BuildResourceIndex() end
		local unitType = SafeGet(info, "Type", "Units")
		for _, req in ipairs(unitType ~= nil and resReqIndex[unitType] or {}) do
			if not seen[req.resID] then
				reqs[#reqs + 1] = { resID = req.resID, cost = req.cost }
				seen[req.resID] = true
			end
		end

		-- Legacy single-resource column (1 required). This column does not
		-- exist in every ruleset; SafeGet handles that (a NULL value is simply
		-- nil, a missing column is caught and remembered).
		local legacyRes = SafeGet(info, "ResourceType", "Units")
		if legacyRes ~= nil then
			local resID = GameInfoTypes[legacyRes]
			if resID ~= nil and not seen[resID] then
				reqs[#reqs + 1] = { resID = resID, cost = 1 }
			end
		end
	end

	unitReqCache[unitID] = reqs
	return reqs
end

-- True if the player has enough spare (unused, incl. imported) resources.
-- `pending` (optional) = resources granted units use that the engine has not
-- yet deducted from GetNumResourceAvailable (see NotePendingUse).
local function CanAffordUnit(player, unitID, pending)
	if not CONFIG.RequireResources then return true end
	for _, req in ipairs(GetUnitResourceReqs(unitID)) do
		local have = player:GetNumResourceAvailable(req.resID, true)
		if pending ~= nil then have = have - (pending[req.resID] or 0) end
		if have < req.cost then
			return false
		end
	end
	return true
end

-- Snapshot of available amounts for a unit's resources, taken before InitUnit.
local function SnapshotResources(player, unitID)
	local snap = {}
	if not CONFIG.RequireResources then return snap end
	for _, req in ipairs(GetUnitResourceReqs(unitID)) do
		snap[req.resID] = player:GetNumResourceAvailable(req.resID, true)
	end
	return snap
end

-- After InitUnit: if the engine did NOT deduct a resource yet (available is
-- unchanged), remember it locally so the next grant in this same check does
-- not spend it twice. If the engine already deducted it, nothing is recorded,
-- so there is never any double counting.
local function NotePendingUse(player, unitID, snap, pending)
	if not CONFIG.RequireResources then return end
	for _, req in ipairs(GetUnitResourceReqs(unitID)) do
		local before = snap[req.resID]
		if before ~= nil and player:GetNumResourceAvailable(req.resID, true) >= before then
			pending[req.resID] = (pending[req.resID] or 0) + req.cost
		end
	end
end

-- Newest tier the team has the tech for AND the player can afford, or nil.
local function GetBestUnit(player, civID, teamTechs, typeName, pending)
	local best = nil
	for _, tier in ipairs(GetCivTiers(civID, typeName)) do
		if tier.techID == false or teamTechs:HasTech(tier.techID) then
			if CanAffordUnit(player, tier.unitID, pending) then
				best = tier.unitID
			elseif not CONFIG.FallbackToOlderTier then
				best = nil      -- newest researched tier is unaffordable: grant nothing
			end
		end
	end
	return best
end

-- One pass over the player's units: how many they own of each configured type.
local function CountByType(player)
	local counts = {}
	for _, typeName in ipairs(typeOrder) do counts[typeName] = 0 end
	for unit in player:Units() do
		local typeName = classToType[unit:GetUnitClassType()]
		if typeName ~= nil then
			counts[typeName] = counts[typeName] + 1
		end
	end
	return counts
end

local function IsCoastalCity(city)
	if CONFIG.MinWaterSize then
		return city:IsCoastal(CONFIG.MinWaterSize)
	end
	return city:IsCoastal()      -- game default threshold
end

-- Capital if coastal, otherwise largest coastal city. Ties are broken by the
-- lowest city ID, so the result never depends on iteration order.
local function GetSpawnCity(player)
	local capital = player:GetCapitalCity()
	if capital ~= nil and IsCoastalCity(capital) then
		return capital
	end
	if not CONFIG.FallbackToCoastalCity then return nil end

	local best, bestPop, bestID = nil, -1, nil
	for city in player:Cities() do
		if IsCoastalCity(city) then
			local pop = city:GetPopulation()
			local id  = city:GetID()
			if pop > bestPop or (pop == bestPop and bestID ~= nil and id < bestID) then
				best, bestPop, bestID = city, pop, id
			end
		end
	end
	return best
end

local THRESHOLD_EPSILON = 0.000001   -- guards math.ceil against float noise (10 * 0.3 = 3.0000000000000004)

local function GetThreshold(typeName, numCities)
	local cfg = thresholds[typeName]
	if cfg == nil then return 0 end
	local t = math.ceil(cfg.base + numCities * cfg.perCity - THRESHOLD_EPSILON)
	if t < cfg.min then t = cfg.min end
	if t > cfg.max then t = cfg.max end
	return t
end

---------------------------------------------------------------------------
-- MAIN HANDLER
---------------------------------------------------------------------------
local function DoReinforcements(playerID)
	-- Cheapest rejections first (no lookups): city-states and barbarians.
	if playerID >= maxMajorCivs then return end

	-- Stateless stagger across turns.
	local turn = Game.GetGameTurn()
	local interval = CONFIG.CheckInterval
	if interval > 1 and ((turn + playerID) % interval) ~= 0 then return end

	local player = Players[playerID]
	if player == nil
		or not player:IsAlive()
		or player:IsBarbarian()
		or player:IsMinorCiv() then
		return
	end
	if CONFIG.AIOnly and player:IsHuman() then return end

	local numCities = player:GetNumCities()
	if numCities <= 0 then return end

	local teamTechs = Teams[player:GetTeam()]:GetTeamTechs()
	if not teamTechs:HasTech(activationTechID) then return end

	local order = typeOrder
	local numTypes = #order
	if numTypes == 0 then return end

	-- Find the spawn city BEFORE scanning units: landlocked AIs skip the scan.
	local city = GetSpawnCity(player)
	if city == nil then
		dprint("player", playerID, "has no coastal city")
		return
	end

	-- Per-type shortfall, counted before any grant.
	local counts = CountByType(player)
	local missing = {}
	local anyMissing = false
	for _, typeName in ipairs(order) do
		local m = GetThreshold(typeName, numCities) - counts[typeName]
		if m < 0 then m = 0 end
		missing[typeName] = m
		if m > 0 then anyMissing = true end
	end
	if not anyMissing then return end

	local x, y = city:GetX(), city:GetY()
	local civID = player:GetCivilizationType()
	local maxGrants = CONFIG.MaxGrantsPerCheck
	local grantCfg = type(CONFIG.GrantPerType) == "table" and CONFIG.GrantPerType or {}
	local granted = 0
	local pending = {}   -- [resourceID] = amount used by this check's grants but not yet deducted by the engine

	-- Deterministic rotation of which type is served first.
	local startIdx = math.floor(turn / interval) % numTypes

	for i = 0, numTypes - 1 do
		local typeName = order[((startIdx + i) % numTypes) + 1]
		local want = math.min(num(grantCfg[typeName], 0), missing[typeName] or 0)
		for _ = 1, want do
			if granted >= maxGrants then break end

			-- Re-evaluated each time: resources are used up by every grant.
			local unitID = GetBestUnit(player, civID, teamTechs, typeName, pending)
			if unitID == nil then break end

			local snap = SnapshotResources(player, unitID)

			local newUnit
			local ai = unitAI[typeName]
			if ai ~= nil then
				newUnit = player:InitUnit(unitID, x, y, ai)
			else
				newUnit = player:InitUnit(unitID, x, y)
			end

			if newUnit ~= nil then
				NotePendingUse(player, unitID, snap, pending)
				-- Promotions first: JumpToNearestValidPlot can remove the unit
				-- if no valid plot exists, so don't touch it afterwards.
				for _, promoID in ipairs(promotionIDs[typeName] or {}) do
					newUnit:SetHasPromotion(promoID, true)
				end
				newUnit:JumpToNearestValidPlot()   -- avoids illegal stacking in the city
				granted = granted + 1
			else
				break   -- InitUnit failed; don't keep retrying this type
			end
		end
		if granted >= maxGrants then break end
	end

	if granted > 0 then
		dprint("player", playerID, "granted", granted)
	end
end

-- pcall wrapper: an unexpected error is logged (capped) and swallowed, so it
-- can never take down the turn processing. It deliberately does NOT disable
-- the script: if an error ever occurred on only one machine, a local disable
-- would desync multiplayer games.
local function OnPlayerDoTurn(playerID)
	if not CONFIG.Enabled then return end
	local ok, err = pcall(DoReinforcements, playerID)
	if not ok then LogError("OnPlayerDoTurn(" .. tostring(playerID) .. ")", err) end
end

---------------------------------------------------------------------------
-- INIT
---------------------------------------------------------------------------
do
	local okResolve, errResolve = pcall(Resolve)
	if not okResolve then
		print("[AINavalReinf] ERROR during setup, script disabled: " .. tostring(errResolve))
		CONFIG.Enabled = false
	end

	if CONFIG.Enabled then
		local okAdd, errAdd = pcall(function() GameEvents.PlayerDoTurn.Add(OnPlayerDoTurn) end)
		if okAdd then
			dprint("loaded")
		else
			print("[AINavalReinf] ERROR registering PlayerDoTurn handler: " .. tostring(errAdd))
		end
	end
end