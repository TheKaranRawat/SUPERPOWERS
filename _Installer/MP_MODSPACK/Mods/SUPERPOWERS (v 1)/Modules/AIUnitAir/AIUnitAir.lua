-------------------------------------------------------------------------------
-- AIAircraftGrant.lua  (v4 - per-type thresholds, unit class based)
-- Grants AI civs aircraft in their capital once a tech is known. Every aircraft
-- TYPE (Fighter, Bomber, Attack, ...) has its OWN threshold, and is topped up
-- only when the AI owns fewer units of that type than that type's threshold.
--
-- Tiers are resolved by UNIT CLASS per civilization, so a civ with a unique
-- unit replacing a class (Civilization_UnitClassOverrides) is granted its
-- unique unit instead of the default one.
--
-- Multiplayer safe : no UI calls, no non-synced randomness, only runs for AI
--                    players inside GameEvents.PlayerDoTurn, ipairs-only
--                    iteration so every client does exactly the same thing.
-- Performance      : runs per AI player once every CheckInterval turns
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

	-- Safety cap on AIR-domain units sitting in a city (capital or fallback).
	-- Shared by all types. Base city air capacity is 6, so keep this at or
	-- below your ruleset's value.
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
	-- A class should only appear in one type (the first type wins otherwise).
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
local function dprint(...)
	if CONFIG.Debug then print("[AIAircraftGrant]", ...) end
end

local function num(value, default)
	value = tonumber(value)
	if value == nil then return default end
	return value
end

local activationTechID = nil
local resolvedTypes    = {}   -- [index] = { name=, base=, perCity=, min=, max=, maxGrant=, tiers={ {classID=, techID=<id or nil>}, ... } }
local classToType      = {}   -- [unitClassID] = type index (configured classes count toward that type's total)
local classOverrides   = {}   -- [civID][classID] = unitID, or false if the civ has no unit of that class
local civCache         = {}   -- [civID][typeIndex] = { {unitID=, techID=<id or false>}, ... }
local promotionIDs     = {}   -- promotions applied to every granted unit

local function Resolve()
	CONFIG.CheckInterval      = num(CONFIG.CheckInterval, 1)
	CONFIG.MaxAirUnitsPerCity = num(CONFIG.MaxAirUnitsPerCity, 6)

	activationTechID = GameInfoTypes[CONFIG.ActivationTech]
	if activationTechID == nil then
		print("[AIAircraftGrant] ERROR: unknown ActivationTech " .. tostring(CONFIG.ActivationTech) .. " - script disabled")
		CONFIG.Enabled = false
		return
	end

	-- Promotions to apply to granted units.
	for _, promoName in ipairs(CONFIG.GrantPromotions or {}) do
		local promoID = GameInfoTypes[promoName]
		if promoID ~= nil then
			promotionIDs[#promotionIDs + 1] = promoID
		else
			print("[AIAircraftGrant] WARNING: promotion not found, skipping: " .. tostring(promoName))
		end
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

	-- Configured types -> tiers -> class IDs.
	for _, typeCfg in ipairs(CONFIG.Types or {}) do
		local typeIndex = #resolvedTypes + 1
		local name = tostring(typeCfg.Name or ("Type" .. typeIndex))

		local minT = num(typeCfg.MinThreshold, 0)
		local maxT = num(typeCfg.MaxThreshold, 999)
		if maxT < minT then maxT = minT end

		local entry = {
			name     = name,
			base     = num(typeCfg.BaseThreshold, 0),
			perCity  = num(typeCfg.PerCity, 1),
			min      = minT,
			max      = maxT,
			maxGrant = num(typeCfg.MaxGrantPerCheck, 0),
			tiers    = {},
		}

		for _, tier in ipairs(typeCfg.Tiers or {}) do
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
				print("[AIAircraftGrant] WARNING: unit/class not found, skipping: " .. label)
				ok = false
			elseif tier.Tech ~= nil then
				techID = GameInfoTypes[tier.Tech]
				if techID == nil then
					print("[AIAircraftGrant] WARNING: tech not found (" .. tostring(tier.Tech) .. "), skipping " .. label)
					ok = false
				end
			end

			if ok then
				entry.tiers[#entry.tiers + 1] = { classID = classID, techID = techID }
				if classToType[classID] == nil then
					classToType[classID] = typeIndex
				elseif classToType[classID] ~= typeIndex then
					print("[AIAircraftGrant] WARNING: class of " .. label .. " already belongs to another type; it will count there")
				end
			end
		end

		resolvedTypes[typeIndex] = entry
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
		local typeIndex = classToType[unit:GetUnitClassType()]
		if typeIndex ~= nil then
			counts[typeIndex] = counts[typeIndex] + 1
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

-- Largest city (by population) that is not the capital. Ties go to the city
-- that comes first in the player's city list, which is the same on every client.
local function FindFallbackCity(player, capital)
	local capitalID = capital:GetID()
	local best, bestPop = nil, -1
	for city in player:Cities() do
		if city:GetID() ~= capitalID then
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

local function OnPlayerDoTurn(playerID)
	if not CONFIG.Enabled then return end
	if #resolvedTypes == 0 then return end

	local player = Players[playerID]
	if player == nil
		or not player:IsAlive()
		or player:IsHuman()
		or player:IsBarbarian()
		or player:IsMinorCiv() then
		return
	end

	-- Stagger across turns so not every AI is processed on the same turn.
	local interval = CONFIG.CheckInterval
	if interval > 1 and ((Game.GetGameTurn() + playerID) % interval) ~= 0 then
		return
	end

	-- Cheap early-outs first.
	local numCities = player:GetNumCities()
	if numCities <= 0 then return end

	local teamTechs = Teams[player:GetTeam()]:GetTeamTechs()
	if not teamTechs:HasTech(activationTechID) then return end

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

	local civID  = player:GetCivilizationType()
	local maxPer = CONFIG.MaxAirUnitsPerCity

	-- Current grant target: starts at the capital, may switch once to a fallback city.
	local tx, ty = capPlot:GetX(), capPlot:GetY()
	local room = maxPer - CountAirOnPlot(capPlot)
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
		room = maxPer - CountAirOnPlot(fbPlot)
		dprint("player", playerID, "capital full, using fallback city", fallback:GetName())
		return room > 0
	end

	local outOfRoom = false
	for i, entry in ipairs(resolvedTypes) do
		local toGrant = missingByType[i]
		if toGrant > 0 then
			if entry.maxGrant > 0 and toGrant > entry.maxGrant then
				toGrant = entry.maxGrant
			end

			local unitID = GetBestUnit(civID, teamTechs, i)
			if unitID ~= nil then
				local grantedThisType = 0
				for _ = 1, toGrant do
					if not EnsureRoom() then
						outOfRoom = true
						break
					end
					local newUnit = player:InitUnit(unitID, tx, ty)
					if newUnit ~= nil then
						for _, promoID in ipairs(promotionIDs) do
							newUnit:SetHasPromotion(promoID, true)
						end
						grantedThisType = grantedThisType + 1
						room = room - 1
					end
				end
				if grantedThisType > 0 then
					dprint("player", playerID, entry.name, "had", counts[i],
						"of", GetThreshold(entry, numCities), "- granted", grantedThisType)
				end
			end
		end
		if outOfRoom then break end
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