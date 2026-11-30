-------------------------------------------------------------------------------
-- AINavalReinforcements.lua  (v2 - unit class based, automatic upgrades)
-- Grants AI civs naval units (Capital ship / Escort / Carrier) in their
-- capital (or largest coastal city) once a tech is known, topping them up
-- whenever they have fewer combat naval units than a city-based threshold.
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

	-- Threshold = BaseThreshold + (number of cities * UnitsPerCity),
	-- rounded up, then clamped to Min/Max.
	BaseThreshold = 0,
	UnitsPerCity  = 1,
	MinThreshold  = 5,
	MaxThreshold  = 20,

	-- How many of each type to grant per check while below the threshold.
	GrantPerType = {
		Capital = 1,
		Escort  = 3,
		Carrier = 1,
	},

	-- Order served in. The starting point rotates every check so small
	-- deficits are not always filled by the first type.
	GrantOrder = { "Capital", "Escort", "Carrier" },

	-- Hard cap on total units granted in a single check (safety valve).
	MaxGrantsPerCheck = 5,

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
            { Class = "UNITCLASS_DREADNOUGHT"          },
            { Class = "UNITCLASS_BATTLESHIP"        },
            { Class = "UNITCLASS_FUTURE_BATTLESHIP" },
        },
        Escort = {
            { Class = "UNITCLASS_IRONCLAD"         },
            { Class = "UNITCLASS_DESTROYER"       },
            { Class = "UNITCLASS_MODERN_DESTROYER" },
        },
        Carrier = {
            { Class = "UNITCLASS_CARRIER" },
            { Class = "UNITCLASS_NUCLEAR_CARRIER" },
            { Class = "UNITCLASS_SUPER_CARRIER" },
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

local activationTechID = nil
local maxMajorCivs     = 22
local resolvedTiers    = {}   -- [typeName] = { {classID=, techID=<id or nil>}, ... }
local trackedClassIDs  = {}   -- [unitClassID] = true (configured classes always count as naval)
local classOverrides   = {}   -- [civID][classID] = unitID, or false if the civ has no unit of that class
local civCache         = {}   -- [civID][typeName] = { {unitID=, techID=<id or false>}, ... }
local unitAI           = {}   -- [typeName] = UnitAI enum value
local countableCache   = {}   -- [unitTypeID] = true/false
local promotionIDs     = {}   -- [typeName] = { promotionID, ... }

local function Resolve()
	CONFIG.CheckInterval      = math.max(1, math.floor(num(CONFIG.CheckInterval, 1)))
	CONFIG.BaseThreshold      = num(CONFIG.BaseThreshold, 0)
	CONFIG.UnitsPerCity       = num(CONFIG.UnitsPerCity, 1)
	CONFIG.MinThreshold       = num(CONFIG.MinThreshold, 0)
	CONFIG.MaxThreshold       = num(CONFIG.MaxThreshold, 999)
	CONFIG.MaxGrantsPerCheck  = num(CONFIG.MaxGrantsPerCheck, 999)

	if GameDefines ~= nil and GameDefines.MAX_MAJOR_CIVS ~= nil then
		maxMajorCivs = GameDefines.MAX_MAJOR_CIVS
	end

	activationTechID = GameInfoTypes[CONFIG.ActivationTech]
	if activationTechID == nil then
		print("[AINavalReinf] ERROR: unknown ActivationTech " .. tostring(CONFIG.ActivationTech) .. " - script disabled")
		CONFIG.Enabled = false
		return
	end

	-- Unique unit overrides: which unit a civ uses for a unit class.
	for row in GameInfo.Civilization_UnitClassOverrides() do
		local civID   = GameInfoTypes[row.CivilizationType]
		local classID = GameInfoTypes[row.UnitClassType]
		if civID ~= nil and classID ~= nil then
			if classOverrides[civID] == nil then classOverrides[civID] = {} end
			local unitID = row.UnitType and GameInfoTypes[row.UnitType] or nil
			classOverrides[civID][classID] = unitID or false
		end
	end

	-- Configured tiers -> class IDs.
	for _, typeName in ipairs(CONFIG.GrantOrder) do
		local list = {}
		local src = CONFIG.Tiers[typeName]
		if src then
			for _, tier in ipairs(src) do
				local classID = nil
				local label = tostring(tier.Class or tier.Unit)
				if tier.Class ~= nil then
					classID = GameInfoTypes[tier.Class]
				elseif tier.Unit ~= nil then
					local info = GameInfo.Units[tier.Unit]
					if info ~= nil then classID = GameInfoTypes[info.Class] end
				end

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
					list[#list + 1] = { classID = classID, techID = techID }
					trackedClassIDs[classID] = true
				end
			end
		else
			print("[AINavalReinf] WARNING: no tiers configured for type " .. tostring(typeName))
		end
		resolvedTiers[typeName] = list
	end

	-- Optional unit AI per type.
	for typeName, aiName in pairs(CONFIG.UnitAI or {}) do
		local aiID = GameInfoTypes[aiName] or (UnitAITypes ~= nil and UnitAITypes[aiName]) or nil
		if aiID ~= nil then
			unitAI[typeName] = aiID
		else
			print("[AINavalReinf] WARNING: unknown unit AI '" .. tostring(aiName) .. "', using default")
		end
	end

	-- Promotions per type (the "All" list is added to every type).
	local promoCfg = CONFIG.Promotions or {}
	local allIDs = {}
	for _, promoName in ipairs(promoCfg.All or {}) do
		local promoID = GameInfoTypes[promoName]
		if promoID ~= nil then
			allIDs[#allIDs + 1] = promoID
		else
			print("[AINavalReinf] WARNING: unknown promotion '" .. tostring(promoName) .. "', ignoring")
		end
	end
	for _, typeName in ipairs(CONFIG.GrantOrder) do
		local ids = {}
		for _, promoID in ipairs(allIDs) do ids[#ids + 1] = promoID end
		for _, promoName in ipairs(promoCfg[typeName] or {}) do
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
		local unitID = nil
		if overrides ~= nil and overrides[tier.classID] ~= nil then
			unitID = overrides[tier.classID]            -- unique unit, or false (none)
		else
			local classInfo = GameInfo.UnitClasses[tier.classID]
			if classInfo ~= nil and classInfo.DefaultUnit ~= nil then
				unitID = GameInfoTypes[classInfo.DefaultUnit]
			end
		end

		if unitID then
			local ok = true
			local techID = tier.techID
			if techID == nil then
				techID = false                          -- false = no tech requirement
				local unitInfo = GameInfo.Units[unitID]
				local techName = unitInfo and unitInfo.PrereqTech or nil
				if techName ~= nil then
					techID = GameInfoTypes[techName]
					if techID == nil then ok = false end
				end
			end
			if ok then
				list[#list + 1] = { unitID = unitID, techID = techID }
			end
		end
	end

	perCiv[typeName] = list
	return list
end

-- Newest tier the team has the tech for, or nil.
local function GetBestUnit(civID, teamTechs, typeName)
	local best = nil
	for _, tier in ipairs(GetCivTiers(civID, typeName)) do
		if tier.techID == false or teamTechs:HasTech(tier.techID) then
			best = tier.unitID
		end
	end
	return best
end

-- Combat naval unit? Sea domain AND (has combat/ranged strength OR belongs to
-- a configured class). Excludes work boats and cargo ships. Cached per type.
local function IsCountableNaval(unitTypeID)
	local c = countableCache[unitTypeID]
	if c ~= nil then return c end

	c = false
	local info = GameInfo.Units[unitTypeID]
	if info ~= nil and info.Domain == "DOMAIN_SEA" then
		if (info.Combat or 0) > 0
			or (info.RangedCombat or 0) > 0
			or trackedClassIDs[GameInfoTypes[info.Class]] then
			c = true
		end
	end
	countableCache[unitTypeID] = c
	return c
end

local function CountNavalUnits(player)
	local count = 0
	for unit in player:Units() do
		if IsCountableNaval(unit:GetUnitType()) then
			count = count + 1
		end
	end
	return count
end

local function IsCoastalCity(city)
	if CONFIG.MinWaterSize then
		return city:IsCoastal(CONFIG.MinWaterSize)
	end
	return city:IsCoastal()      -- game default threshold
end

-- Capital if coastal, otherwise largest coastal city (ties: first found, which
-- is deterministic because city iteration order is identical on all clients).
local function GetSpawnCity(player)
	local capital = player:GetCapitalCity()
	if capital ~= nil and IsCoastalCity(capital) then
		return capital
	end
	if not CONFIG.FallbackToCoastalCity then return nil end

	local best, bestPop = nil, -1
	for city in player:Cities() do
		if IsCoastalCity(city) then
			local pop = city:GetPopulation()
			if pop > bestPop then best, bestPop = city, pop end
		end
	end
	return best
end

local function GetThreshold(numCities)
	local t = CONFIG.BaseThreshold + numCities * CONFIG.UnitsPerCity
	t = math.ceil(t)
	if t < CONFIG.MinThreshold then t = CONFIG.MinThreshold end
	if t > CONFIG.MaxThreshold then t = CONFIG.MaxThreshold end
	return t
end

---------------------------------------------------------------------------
-- MAIN HANDLER
---------------------------------------------------------------------------
local function OnPlayerDoTurn(playerID)
	if not CONFIG.Enabled then return end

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

	-- Only now iterate units.
	local threshold = GetThreshold(numCities)
	local navalCount = CountNavalUnits(player)
	if navalCount >= threshold then return end

	local city = GetSpawnCity(player)
	if city == nil then
		dprint("player", playerID, "has no coastal city")
		return
	end

	local x, y = city:GetX(), city:GetY()
	local civID = player:GetCivilizationType()
	local order = CONFIG.GrantOrder
	local numTypes = #order
	if numTypes == 0 then return end

	local maxGrants = CONFIG.MaxGrantsPerCheck
	local granted = 0

	-- Deterministic rotation of which type is served first.
	local startIdx = math.floor(turn / interval) % numTypes

	for i = 0, numTypes - 1 do
		local typeName = order[((startIdx + i) % numTypes) + 1]
		local want = num(CONFIG.GrantPerType[typeName], 0)
		if want > 0 then
			local unitID = GetBestUnit(civID, teamTechs, typeName)
			if unitID ~= nil then
				for _ = 1, want do
					if navalCount >= threshold or granted >= maxGrants then break end

					local newUnit
					local ai = unitAI[typeName]
					if ai ~= nil then
						newUnit = player:InitUnit(unitID, x, y, ai)
					else
						newUnit = player:InitUnit(unitID, x, y)
					end

					if newUnit ~= nil then
						-- Promotions first: JumpToNearestValidPlot can remove the unit
						-- if no valid plot exists, so don't touch it afterwards.
						for _, promoID in ipairs(promotionIDs[typeName] or {}) do
							newUnit:SetHasPromotion(promoID, true)
						end
						newUnit:JumpToNearestValidPlot()   -- avoids illegal stacking in the city
						navalCount = navalCount + 1
						granted = granted + 1
					end
				end
			end
		end
		if navalCount >= threshold or granted >= maxGrants then break end
	end

	if granted > 0 then
		dprint("player", playerID, "now", navalCount, "of", threshold, "- granted", granted)
	end
end

---------------------------------------------------------------------------
-- INIT
---------------------------------------------------------------------------
Resolve()
if CONFIG.Enabled then
	GameEvents.PlayerDoTurn.Add(OnPlayerDoTurn)
	dprint("loaded")
end