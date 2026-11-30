-------------------------------------------------------------------------------
-- AIAircraftGrant.lua  (v3 - unit class based)
-- Grants AI civs aircraft in their capital once a tech is known, topping them
-- up whenever they have fewer aircraft than a city-based threshold.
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

	-- Threshold = BaseThreshold + (number of cities * AircraftPerCity),
	-- rounded, then clamped to Min/Max.
	BaseThreshold   = 0,
	AircraftPerCity = 2,
	MinThreshold    = 4,
	MaxThreshold    = 16,

	-- true  : never grant past the threshold (grants are trimmed to fit)
	-- false : always grant the full per-type amounts when below threshold
	ClampToThreshold = false,

	-- Safety cap on AIR-domain units sitting in a city (capital or fallback).
	-- Base city air capacity is 6, so keep this at or below your ruleset's value.
	MaxAirUnitsPerCity = 10,

	-- If the capital is full, grant the remaining aircraft in the AI's largest
	-- other city (the second largest city when the capital is the largest).
	UseFallbackCity = true,

	-- How many of each type to grant per top-up.
	GrantPerType = {
		Fighter = 1,
		Bomber  = 1,
		Attack  = 2,
	},

	-- Order granted in (matters when ClampToThreshold trims the grants).
	GrantOrder = { "Fighter", "Bomber", "Attack" },

	-- Promotions given to every aircraft granted by this script.
	-- Leave empty ({}) for none.
	GrantPromotions = { "PROMOTION_ENEMY_WAR_FURY" },

	-- Upgrade tiers per type, OLDEST to NEWEST. The newest entry whose tech the
	-- civ has researched is what gets granted.
	--
	-- Each tier is identified by a unit CLASS:
	--     { Class = "UNITCLASS_FIGHTER" }
	-- or, for convenience, by any unit of that class (its class is looked up):
	--     { Unit = "UNIT_FIGHTER" }
	-- For each civ, the class is resolved to that civ's own unit, so unique
	-- units are granted to the civs that have them. The tech requirement is
	-- read from the resolved unit's PrereqTech in the database. Add
	-- Tech = "TECH_X" to a tier to override it.
	Tiers = {
		Fighter = {
			{ Unit = "UNIT_FIGHTER"     },
			{ Unit = "UNIT_INTERCEPTER" },
			{ Unit = "UNIT_JET_FIGHTER" },
		},
		Bomber = {
			{ Unit = "UNIT_BOMBER"         },
			{ Unit = "UNIT_JET_BOMBER"     },
			{ Unit = "UNIT_STEALTH_BOMBER" },
		},
		Attack = {
			{ Unit = "UNIT_DIVE_BOMBER"             },
			{ Unit = "UNIT_ATTACK_AIRCRAFT"         },
			{ Unit = "UNIT_STEALTH_ATTACK_AIRCRAFT" },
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
local resolvedTiers    = {}   -- [typeName] = { {classID=, techID=<id or nil>}, ... }
local trackedClassIDs  = {}   -- [unitClassID] = true (configured classes count toward the total)
local classOverrides   = {}   -- [civID][classID] = unitID, or false if the civ has no unit of that class
local civCache         = {}   -- [civID][typeName] = { {unitID=, techID=<id or false>}, ... }
local promotionIDs     = {}   -- promotions applied to every granted unit

local function Resolve()
	CONFIG.CheckInterval        = num(CONFIG.CheckInterval, 1)
	CONFIG.BaseThreshold        = num(CONFIG.BaseThreshold, 0)
	CONFIG.AircraftPerCity      = num(CONFIG.AircraftPerCity, 1)
	CONFIG.MinThreshold         = num(CONFIG.MinThreshold, 0)
	CONFIG.MaxThreshold         = num(CONFIG.MaxThreshold, 999)
	CONFIG.MaxAirUnitsPerCity   = num(CONFIG.MaxAirUnitsPerCity, 6)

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
					list[#list + 1] = { classID = classID, techID = techID }
					trackedClassIDs[classID] = true
				end
			end
		end
		resolvedTiers[typeName] = list
	end
end

-- The civ's own unit for each tier of a type (unique units substituted), cached.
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

-- One pass over the player's units: total aircraft owned.
local function CountAircraft(player)
	local total = 0
	for unit in player:Units() do
		if unit:GetDomainType() == DomainTypes.DOMAIN_AIR or trackedClassIDs[unit:GetUnitClassType()] then
			total = total + 1
		end
	end
	return total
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

local function GetThreshold(numCities)
	local t = CONFIG.BaseThreshold + numCities * CONFIG.AircraftPerCity
	t = math.floor(t + 0.5)
	if t < CONFIG.MinThreshold then t = CONFIG.MinThreshold end
	if t > CONFIG.MaxThreshold then t = CONFIG.MaxThreshold end
	return t
end

local function OnPlayerDoTurn(playerID)
	if not CONFIG.Enabled then return end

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

	local threshold = GetThreshold(numCities)
	local total = CountAircraft(player)
	if total >= threshold then return end

	local civID   = player:GetCivilizationType()
	local missing = threshold - total
	local maxPer  = CONFIG.MaxAirUnitsPerCity
	local granted = 0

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
	for _, typeName in ipairs(CONFIG.GrantOrder) do
		local want = num(CONFIG.GrantPerType[typeName], 0)
		if want > 0 then
			local unitID = GetBestUnit(civID, teamTechs, typeName)
			if unitID ~= nil then
				for _ = 1, want do
					if CONFIG.ClampToThreshold and missing <= 0 then break end
					if not EnsureRoom() then
						outOfRoom = true
						break
					end
					local newUnit = player:InitUnit(unitID, tx, ty)
					if newUnit ~= nil then
						for _, promoID in ipairs(promotionIDs) do
							newUnit:SetHasPromotion(promoID, true)
						end
						granted = granted + 1
						room = room - 1
						missing = missing - 1
					end
				end
			end
		end
		if outOfRoom then break end
	end

	if granted > 0 then
		dprint("player", playerID, "had", total, "of", threshold, "- granted", granted)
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