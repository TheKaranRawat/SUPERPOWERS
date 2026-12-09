-------------------------------------------------------------------------------
-- AIAircraftGrant.lua  (v5 - hardened)
-- Grants AI civs aircraft in their capital once a tech is known. Every aircraft
-- TYPE (Fighter, Bomber, Attack, ...) has its OWN threshold, and is topped up
-- only when the AI owns fewer units of that type than that type's threshold.
--
-- Tiers are resolved by UNIT CLASS per civilization, so a civ with a unique
-- unit replacing a class (Civilization_UnitClassOverrides) is granted its
-- unique unit instead of the default one.
--
-- Multiplayer safe : no UI calls, no non-synced randomness, no pairs()/next()
--                    iteration, no os/time/clock use, no persistent state (so
--                    save/load and late joins cannot diverge). Only runs for AI
--                    players inside GameEvents.PlayerDoTurn. Every client
--                    executes exactly the same steps in exactly the same order.
-- Crash safe       : config + database resolution is pcall-protected, the turn
--                    handler is pcall-protected, every unit creation and
--                    promotion call is individually pcall-protected, all
--                    engine values are nil-checked. Errors are logged (rate
--                    limited) and never propagate into the game core.
-- Performance      : runs per AI player once every CheckInterval turns
--                    (staggered by player ID), the interval test happens
--                    before any engine call, cheap checks first, per-civ unit
--                    lookups cached, one pass over the player's units.
--
-- Changes from v4:
--   * Whole handler and init wrapped in pcall (a bad DB row / API difference
--     can no longer throw into the game or stop the script loading).
--   * Interval/stagger test moved first (pure arithmetic, no engine calls).
--   * A tier whose unit row cannot be found is now SKIPPED. Before it was
--     treated as "no tech needed" and could be granted the moment Flight was
--     researched.
--   * A class listed under two types is now dropped from the second type.
--     Before, the second type could never count those units and would be
--     topped up on every check until the city was full.
--   * Types with no valid tiers are dropped instead of triggering needless work.
--   * Thresholds/limits are floored to integers (fractional values could make
--     counts/loops inconsistent).
--   * City air room respects the engine's own air capacity when the API
--     exposes it (GetMaxAirUnits), in addition to MaxAirUnitsPerCity.
--   * Fallback city selection skips cities that have no plot.
--   * InitUnit and SetHasPromotion are individually protected, so one failure
--     no longer aborts the remaining grants.
--   * Loads only where GameEvents exists (not in a UI context).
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

	-- Safety cap on AIR-domain units sitting in a city (capital or fallback).
	-- Shared by all types. Base city air capacity is 6, so keep this at or
	-- below your ruleset's value. (If the engine reports a smaller capacity
	-- for a city, the smaller number is used.)
	MaxAirUnitsPerCity = 10,

	-- If the capital is full, grant the remaining aircraft in the AI's largest
	-- other city (the second largest city when the capital is the largest).
	UseFallbackCity = true,

	-- Promotions given to every aircraft granted by this script.
	-- Leave empty ({}) for none.
	GrantPromotions = { "PROMOTION_ENEMY_WAR_FURY" },

	-- One entry per aircraft type. Order matters: types earlier in the list
	-- are granted first (relevant when the capital/fallback runs out of room).
	--
	-- Per type:
	--   Name            label used in debug output
	--   BaseThreshold   threshold = BaseThreshold + (cities * PerCity),
	--   PerCity         rounded, then clamped to MinThreshold..MaxThreshold
	--   MinThreshold
	--   MaxThreshold
	--   MaxGrantPerCheck max units of this type granted per check
	--                    (0 = no limit, fill all the way up to the threshold)
	--   Tiers           upgrade tiers OLDEST to NEWEST. The newest entry whose
	--                   tech the civ has researched is what gets granted.
	--
	-- Each tier is identified by a unit CLASS:
	--     { Class = "UNITCLASS_FIGHTER" }
	-- or, for convenience, by any unit of that class (its class is looked up):
	--     { Unit = "UNIT_FIGHTER" }
	-- For each civ, the class is resolved to that civ's own unit, so unique
	-- units are granted to the civs that have them. The tech requirement is
	-- read from the resolved unit's PrereqTech in the database. Add
	-- Tech = "TECH_X" to a tier to override it.
	--
	-- Every class listed in a type's tiers counts toward THAT type's total.
	-- A class should only appear in one type (the first type wins, the later
	-- duplicate tier is skipped with a warning).
	Types = {
		{
			Name             = "Fighter",
			BaseThreshold    = 0,
			PerCity          = 1,
			MinThreshold     = 2,
			MaxThreshold     = 6,
			MaxGrantPerCheck = 1,
			Tiers = {
				{ Unit = "UNIT_FIGHTER"     },
				{ Unit = "UNIT_INTERCEPTER" },
				{ Unit = "UNIT_JET_FIGHTER" },
			},
		},
		{
			Name             = "Bomber",
			BaseThreshold    = 0,
			PerCity          = 1,
			MinThreshold     = 2,
			MaxThreshold     = 5,
			MaxGrantPerCheck = 1,
			Tiers = {
				{ Unit = "UNIT_BOMBER"         },
				{ Unit = "UNIT_JET_BOMBER"     },
				{ Unit = "UNIT_STEALTH_BOMBER" },
			},
		},
		{
			Name             = "Attack",
			BaseThreshold    = 0,
			PerCity          = 1,
			MinThreshold     = 2,
			MaxThreshold     = 6,
			MaxGrantPerCheck = 2,
			Tiers = {
				{ Unit = "UNIT_DIVE_BOMBER"             },
				{ Unit = "UNIT_ATTACK_AIRCRAFT"         },
				{ Unit = "UNIT_STEALTH_ATTACK_AIRCRAFT" },
			},
		},
	},
}

---------------------------------------------------------------------------
-- INTERNALS
---------------------------------------------------------------------------
local TAG = "[AIAircraftGrant] "

local function dprint(...)
	if CONFIG.Debug then print("[AIAircraftGrant]", ...) end
end

-- Numeric coercion with default. Rejects NaN and non-numbers.
local function num(value, default)
	value = tonumber(value)
	if value == nil or value ~= value then return default end
	return value
end

-- Integer coercion (floor) with default.
local function int(value, default)
	return math.floor(num(value, default))
end

-- GameInfoTypes lookup that tolerates nil / non-string keys.
local function TypeID(name)
	if type(name) ~= "string" then return nil end
	return GameInfoTypes[name]
end

local activationTechID = nil
local resolvedTypes    = {}   -- [index] = { name=, base=, perCity=, min=, max=, maxGrant=, tiers={ {classID=, techID=<id or nil>}, ... } }
local classToType      = {}   -- [unitClassID] = type index (configured classes count toward that type's total)
local classOverrides   = {}   -- [civID][classID] = unitID, or false if the civ has no unit of that class
local civCache         = {}   -- [civID][typeIndex] = { {unitID=, techID=<id or false>}, ... }
local promotionIDs     = {}   -- promotions applied to every granted unit

local function Resolve()
	CONFIG.CheckInterval      = math.max(1, int(CONFIG.CheckInterval, 1))
	CONFIG.MaxAirUnitsPerCity = math.max(0, int(CONFIG.MaxAirUnitsPerCity, 6))

	activationTechID = TypeID(CONFIG.ActivationTech)
	if activationTechID == nil then
		print(TAG .. "ERROR: unknown ActivationTech " .. tostring(CONFIG.ActivationTech) .. " - script disabled")
		CONFIG.Enabled = false
		return
	end

	-- Promotions to apply to granted units.
	for _, promoName in ipairs(CONFIG.GrantPromotions or {}) do
		local promoID = TypeID(promoName)
		if promoID ~= nil then
			promotionIDs[#promotionIDs + 1] = promoID
		else
			print(TAG .. "WARNING: promotion not found, skipping: " .. tostring(promoName))
		end
	end

	-- Unique unit overrides: which unit a civ uses for a unit class.
	for row in GameInfo.Civilization_UnitClassOverrides() do
		local civID   = TypeID(row.CivilizationType)
		local classID = TypeID(row.UnitClassType)
		if civID ~= nil and classID ~= nil then
			if classOverrides[civID] == nil then classOverrides[civID] = {} end
			local unitID = TypeID(row.UnitType)
			classOverrides[civID][classID] = unitID or false
		end
	end

	-- Configured types -> tiers -> class IDs.
	for _, typeCfg in ipairs(CONFIG.Types or {}) do
		local typeIndex = #resolvedTypes + 1
		local name = tostring(typeCfg.Name or ("Type" .. typeIndex))

		local minT = int(typeCfg.MinThreshold, 0)
		local maxT = int(typeCfg.MaxThreshold, 999)
		if maxT < minT then maxT = minT end

		local entry = {
			name     = name,
			base     = num(typeCfg.BaseThreshold, 0),
			perCity  = num(typeCfg.PerCity, 1),
			min      = minT,
			max      = maxT,
			maxGrant = math.max(0, int(typeCfg.MaxGrantPerCheck, 0)),
			tiers    = {},
		}

		for _, tier in ipairs(typeCfg.Tiers or {}) do
			local classID = nil
			local label = "?"
			if type(tier) == "table" then
				label = tostring(tier.Class or tier.Unit)
				if tier.Class ~= nil then
					classID = TypeID(tier.Class)
				elseif tier.Unit ~= nil and type(tier.Unit) == "string" then
					local info = GameInfo.Units[tier.Unit]
					if info ~= nil then classID = TypeID(info.Class) end
				end
			end

			local ok = true
			local techID = nil
			if classID == nil then
				print(TAG .. "WARNING: unit/class not found, skipping: " .. label)
				ok = false
			elseif tier.Tech ~= nil then
				techID = TypeID(tier.Tech)
				if techID == nil then
					print(TAG .. "WARNING: tech not found (" .. tostring(tier.Tech) .. "), skipping " .. label)
					ok = false
				end
			end

			if ok then
				local owner = classToType[classID]
				if owner == nil or owner == typeIndex then
					classToType[classID] = typeIndex
					entry.tiers[#entry.tiers + 1] = { classID = classID, techID = techID }
				else
					-- Counted by another type already; granting it here would never be
					-- reflected in this type's count and would over-grant forever.
					print(TAG .. "WARNING: class of " .. label .. " already belongs to another type; skipped in " .. name)
				end
			end
		end

		if #entry.tiers > 0 then
			resolvedTypes[typeIndex] = entry
		else
			print(TAG .. "WARNING: type '" .. name .. "' has no valid tiers and is ignored")
		end
	end

	if #resolvedTypes == 0 then
		print(TAG .. "ERROR: no valid aircraft types configured - script disabled")
		CONFIG.Enabled = false
	end
end

-- The civ's own unit for each tier of a type (unique units substituted), cached.
local function GetCivTiers(civID, typeIndex)
	local perCiv = civCache[civID]
	if perCiv == nil then
		perCiv = {}
		civCache[civID] = perCiv
	end
	local cached = perCiv[typeIndex]
	if cached ~= nil then return cached end

	local list = {}
	local overrides = classOverrides[civID]
	for _, tier in ipairs(resolvedTypes[typeIndex].tiers) do
		local unitID = nil
		if overrides ~= nil and overrides[tier.classID] ~= nil then
			unitID = overrides[tier.classID]            -- unique unit, or false (none)
		else
			local classInfo = GameInfo.UnitClasses[tier.classID]
			if classInfo ~= nil then
				unitID = TypeID(classInfo.DefaultUnit)
			end
		end

		if unitID then
			local unitInfo = GameInfo.Units[unitID]
			local ok = (unitInfo ~= nil)                -- unknown unit row: never grant
			local techID = tier.techID
			if ok and techID == nil then
				techID = false                          -- false = no tech requirement
				local techName = unitInfo.PrereqTech
				if techName ~= nil then
					techID = TypeID(techName)
					if techID == nil then ok = false end
				end
			end
			if ok then
				list[#list + 1] = { unitID = unitID, techID = techID }
			end
		end
	end

	perCiv[typeIndex] = list
	return list
end

-- Newest tier the team has the tech for, or nil.
local function GetBestUnit(civID, teamTechs, typeIndex)
	local best = nil
	for _, tier in ipairs(GetCivTiers(civID, typeIndex)) do
		if tier.techID == false or teamTechs:HasTech(tier.techID) then
			best = tier.unitID
		end
	end
	return best
end

-- One pass over the player's units: how many they own of each configured type.
local function CountByType(player)
	local counts = {}
	for i = 1, #resolvedTypes do counts[i] = 0 end
	for unit in player:Units() do
		if unit ~= nil then
			local typeIndex = classToType[unit:GetUnitClassType()]
			if typeIndex ~= nil then
				counts[typeIndex] = counts[typeIndex] + 1
			end
		end
	end
	return counts
end

-- Air-domain units currently on a plot (city air capacity usage).
local function CountAirOnPlot(plot)
	local n = 0
	for i = 0, plot:GetNumUnits() - 1 do
		local unit = plot:GetUnit(i)
		if unit ~= nil and unit:GetDomainType() == DomainTypes.DOMAIN_AIR then
			n = n + 1
		end
	end
	return n
end

-- How many more air units this city can take: the smaller of our own cap and
-- the engine's capacity (when the API provides it), minus what is there now.
local function GetAirRoom(city, plot)
	local cap = CONFIG.MaxAirUnitsPerCity
	local okEngine, engineMax = pcall(function() return city:GetMaxAirUnits() end)
	if okEngine and type(engineMax) == "number" and engineMax > 0 and engineMax < cap then
		cap = engineMax
	end
	local room = cap - CountAirOnPlot(plot)
	if room < 0 then room = 0 end
	return room
end

-- Largest city (by population) that is not the capital. Ties go to the city
-- that comes first in the player's city list, which is the same on every client.
local function FindFallbackCity(player, capital)
	local capitalID = capital:GetID()
	local best, bestPop = nil, -1
	for city in player:Cities() do
		if city ~= nil and city:GetID() ~= capitalID and city:Plot() ~= nil then
			local pop = city:GetPopulation()
			if pop > bestPop then
				best, bestPop = city, pop
			end
		end
	end
	return best
end

local function GetThreshold(entry, numCities)
	local t = entry.base + numCities * entry.perCity
	t = math.floor(t + 0.5)
	if t < entry.min then t = entry.min end
	if t > entry.max then t = entry.max end
	return t
end

-- Creates one unit and applies the promotions. Never throws. Returns the unit or nil.
local function CreateUnit(player, unitID, x, y)
	local ok, newUnit = pcall(player.InitUnit, player, unitID, x, y)
	if not ok or newUnit == nil then
		return nil
	end
	for _, promoID in ipairs(promotionIDs) do
		pcall(newUnit.SetHasPromotion, newUnit, promoID, true)
	end
	return newUnit
end

local function ProcessPlayer(playerID)
	local player = Players[playerID]
	if player == nil
		or not player:IsAlive()
		or player:IsHuman()
		or player:IsBarbarian()
		or player:IsMinorCiv() then
		return
	end

	-- Cheap early-outs first.
	local numCities = player:GetNumCities()
	if numCities <= 0 then return end

	local team = Teams[player:GetTeam()]
	if team == nil then return end
	local teamTechs = team:GetTeamTechs()
	if teamTechs == nil or not teamTechs:HasTech(activationTechID) then return end

	local capital = player:GetCapitalCity()
	if capital == nil then return end
	local capPlot = capital:Plot()
	if capPlot == nil then return end

	-- Per-type shortfall. Counting happens fully before any unit is created.
	local counts = CountByType(player)
	local missingByType = {}
	local anyMissing = false
	for i, entry in ipairs(resolvedTypes) do
		local missing = GetThreshold(entry, numCities) - counts[i]
		if missing < 0 then missing = 0 end
		missingByType[i] = missing
		if missing > 0 then anyMissing = true end
	end
	if not anyMissing then return end

	local civID = player:GetCivilizationType()

	-- Current grant target: starts at the capital, may switch once to a fallback city.
	local tx, ty = capPlot:GetX(), capPlot:GetY()
	local room = GetAirRoom(capital, capPlot)
	local fallbackTried = false

	-- Returns true if the current target has room, switching to the fallback
	-- city (once) when the capital is full.
	local function EnsureRoom()
		if room > 0 then return true end
		if fallbackTried or not CONFIG.UseFallbackCity then return false end
		fallbackTried = true
		local fallback = FindFallbackCity(player, capital)
		if fallback == nil then return false end
		local fbPlot = fallback:Plot()
		if fbPlot == nil then return false end
		tx, ty = fbPlot:GetX(), fbPlot:GetY()
		room = GetAirRoom(fallback, fbPlot)
		dprint("player", playerID, "capital full, using fallback city", fallback:GetName())
		return room > 0
	end

	for i, entry in ipairs(resolvedTypes) do
		local toGrant = missingByType[i]
		if toGrant > 0 then
			if entry.maxGrant > 0 and toGrant > entry.maxGrant then
				toGrant = entry.maxGrant
			end

			local unitID = GetBestUnit(civID, teamTechs, i)
			if unitID ~= nil then
				local grantedThisType = 0
				local outOfRoom = false
				for _ = 1, toGrant do
					if not EnsureRoom() then
						outOfRoom = true
						break
					end
					if CreateUnit(player, unitID, tx, ty) ~= nil then
						grantedThisType = grantedThisType + 1
						room = room - 1
					else
						break   -- creation failed for this unit; don't hammer it, try next type
					end
				end
				if grantedThisType > 0 then
					dprint("player", playerID, entry.name, "had", counts[i],
						"of", GetThreshold(entry, numCities), "- granted", grantedThisType)
				end
				if outOfRoom then return end
			end
		end
	end
end

local errorsLogged = 0
local MAX_ERRORS_LOGGED = 10

local function OnPlayerDoTurn(playerID)
	if not CONFIG.Enabled then return end

	-- Stagger across turns so not every AI is processed on the same turn.
	-- Pure arithmetic: done before any engine lookups.
	local interval = CONFIG.CheckInterval
	if interval > 1 and ((Game.GetGameTurn() + playerID) % interval) ~= 0 then
		return
	end

	local ok, err = pcall(ProcessPlayer, playerID)
	if not ok and errorsLogged < MAX_ERRORS_LOGGED then
		errorsLogged = errorsLogged + 1
		print(TAG .. "ERROR for player " .. tostring(playerID) .. ": " .. tostring(err))
	end
end

---------------------------------------------------------------------------
-- INIT
---------------------------------------------------------------------------
if GameEvents == nil or GameEvents.PlayerDoTurn == nil then
	print(TAG .. "GameEvents.PlayerDoTurn not available in this context - script not loaded")
else
	local okResolve, errResolve = pcall(Resolve)
	if not okResolve then
		print(TAG .. "ERROR during init, script disabled: " .. tostring(errResolve))
		CONFIG.Enabled = false
	end
	if CONFIG.Enabled then
		GameEvents.PlayerDoTurn.Add(OnPlayerDoTurn)
		dprint("loaded")
	end
end