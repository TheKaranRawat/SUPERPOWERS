-- UtilityFunctions (optimized for performance + multiplayer determinism)
-- Original author: linco
--
-- MP RULES THIS FILE FOLLOWS (keep following them in callers):
--   * No Game.GetActivePlayer(), math.random, os.clock/os.time, or UI-only state in gameplay logic.
--   * Iterate players with an explicit numeric loop, and game-state changes with ipairs over
--     arrays (never pairs(), whose order is not guaranteed).
--   * Cache only DB-derived data (identical on all clients). Never cache game state
--     (humans, wars, happiness...) across calls: players can drop / be replaced by AI mid-game.
--   * Functions that CHANGE game state (SetCityLevelbyDistance, RemoveConflictFeatures) must be
--     called from code that runs on every client (e.g. GameEvents.*), never from a UI callback
--     that runs on one machine only.

local DEBUG = false -- set true only for local testing

local MAX_MAJOR = GameDefines.MAX_MAJOR_CIVS

------------------------------------------------------------------------------
-- Cached DB ids (looked up once at load instead of on every call)
------------------------------------------------------------------------------
local RES_CONSUMER        = GameInfoTypes["RESOURCE_CONSUMER"]    -- immigration only (disabled)
local RES_ELECTRICITY     = GameInfoTypes["RESOURCE_ELECTRICITY"] -- immigration only (disabled)
local ERA_MODERN          = GameInfoTypes["ERA_MODERN"]           -- immigration only (disabled)

local POLICY_IRON_CURTAIN = GameInfoTypes["POLICY_IRON_CURTAIN"]       -- immigration only (disabled)
local POLICY_TREATY_ORG   = GameInfoTypes["POLICY_TREATY_ORGANIZATION"] -- immigration only (disabled)
local POLICY_DICTATORSHIP = GameInfoTypes["POLICY_DICTATORSHIP_PROLETARIAT"]
local POLICY_REPRESENTATION = GameInfoTypes["POLICY_REPRESENTATION"]
local POLICY_POLICE_STATE = GameInfoTypes["POLICY_POLICE_STATE"]

local CIV_POLYNESIA = GameInfoTypes["CIVILIZATION_POLYNESIA"]
local CIV_ENGLAND   = GameInfoTypes["CIVILIZATION_ENGLAND"]
local CIV_VENICE    = GameInfoTypes["CIVILIZATION_VENICE"]
local CIV_PERSIA    = GameInfoTypes["CIVILIZATION_PERSIA"]

local PROCESS_WEALTH = GameInfoTypes["PROCESS_WEALTH"]

local FEATURE_FOREST = FeatureTypes.FEATURE_FOREST
local FEATURE_MARSH  = FeatureTypes.FEATURE_MARSH
local FEATURE_JUNGLE = FeatureTypes.FEATURE_JUNGLE

local SPICE_RESOURCES = {}
for _, name in ipairs({ "RESOURCE_NUTMEG", "RESOURCE_CLOVES", "RESOURCE_PEPPER" }) do
	local id = GameInfoTypes[name]
	if id ~= nil then SPICE_RESOURCES[id] = true end
end

local function DebugPrint(a, b)
	if DEBUG then print(a, b) end -- no concatenation, so nearly free when off
end

------------------------------------------------------------------------------
-- Players
------------------------------------------------------------------------------

-- DEPRECATE [COMBAT]
-- Despite the names, both arguments are player OBJECTS, not ids.
function PlayersAtWar(iPlayer, ePlayer)
	if iPlayer == nil or ePlayer == nil then return false end
	return Teams[iPlayer:GetTeam()]:IsAtWar(ePlayer:GetTeam())
end

-- DEPRECATE [COMBAT]
-- BEHAVIOUR CHANGE: the old version only looked at the FIRST human found and returned
-- immediately. In MP that made the result depend on slot order. Now true if at war with ANY human.
function PlayerAtWarWithHuman(player)
	if player == nil then return false end
	local team = Teams[player:GetTeam()]
	for i = 0, MAX_MAJOR - 1 do
		local human = Players[i]
		if human ~= nil and human:IsHuman() and human:IsAlive() and team:IsAtWar(human:GetTeam()) then
			return true
		end
	end
	return false
end

function AICanBeBoss(player)
	-- cheapest checks first, and world totals only if we actually need them
	if player == nil or player:IsHuman() or player:IsBarbarian() or player:IsMinorCiv() then
		return false -- (old code returned nil for minors)
	end

	local cities = player:GetNumCities()
	if cities <= 1 then return false end
	local pop = player:GetTotalPopulation()
	if pop <= 1 then return false end
	local tourism = player:GetTourism()
	if tourism <= 1 then return false end

	if cities >= 16 or tourism > 600 then return true end
	return cities >= Game.GetNumCities() / 10 or pop >= Game.GetTotalPopulation() / 10
end

------------------------------------------------------------------------------
-- Plots
------------------------------------------------------------------------------

-- DEPRECATE [COMBAT]
-- BEHAVIOUR CHANGE: true if ANY human's team can see the plot (old code: first human only).
function PlotIsVisibleToHuman(plot)
	if plot == nil then return false end
	for i = 0, MAX_MAJOR - 1 do
		local human = Players[i]
		if human ~= nil and human:IsHuman() and human:IsAlive() and plot:IsVisible(human:GetTeam()) then
			return true
		end
	end
	return false
end

-- DEPRECATE [NO USE DETECTED]
function isFriendlyCity(pUnit, pCity)
	if pUnit == nil or pCity == nil then return false end
	return pCity:GetTeam() == pUnit:GetTeam()
		and not pCity:IsResistance()
		and not pCity:IsRazing()
		and not (pCity:IsOccupied() and not pCity:IsNoOccupiedUnhappiness())
end

------------------------------------------------------------------------------
-- Units (results come from the static DB, so they are safe to memoize)
------------------------------------------------------------------------------
local civUnitCache = {} -- [civType][unitClass] = unitType or false

-- Returns nil if the civ cannot have this unit class (override row with no UnitType).
function GetCivSpecificUnit(player, sUnitClass)
	if player == nil or sUnitClass == nil then return nil end
	local civID = player:GetCivilizationType()
	local civ = GameInfo.Civilizations[civID]
	if civ == nil then return nil end

	local byClass = civUnitCache[civID]
	if byClass == nil then
		byClass = {}
		civUnitCache[civID] = byClass
	end

	local cached = byClass[sUnitClass]
	if cached ~= nil then
		return cached or nil
	end

	local found, sUnitType = false, nil
	-- let the query run to completion instead of breaking out of the DB iterator
	for row in GameInfo.Civilization_UnitClassOverrides{ CivilizationType = civ.Type, UnitClassType = sUnitClass } do
		if not found then
			found, sUnitType = true, row.UnitType
		end
	end
	if not found then
		local class = GameInfo.UnitClasses[sUnitClass]
		sUnitType = class and class.DefaultUnit or nil
	end

	byClass[sUnitClass] = sUnitType or false
	return sUnitType
end

function GetUpgradeUnit(player, sUnitType)
	if player == nil or sUnitType == nil then return nil end
	local info = GameInfo.Units[sUnitType]
	if info == nil or info.GoodyHutUpgradeUnitClass == nil then return nil end

	local sUpgrade = GetCivSpecificUnit(player, info.GoodyHutUpgradeUnitClass)
	if sUpgrade == nil then return nil end
	local upgrade = GameInfo.Units[sUpgrade]
	if upgrade == nil then return nil end

	local prereq = upgrade.PrereqTech
	if prereq == nil then return sUpgrade end
	local techID = GameInfoTypes[prereq]
	if techID ~= nil and Teams[player:GetTeam()]:IsHasTech(techID) then
		return sUpgrade
	end
	return nil
end

------------------------------------------------------------------------------
-- International immigration
-- Returns a number (0 where the old code returned nil on bad input).
------------------------------------------------------------------------------
--[[ DISABLE IMMIGRATION
function CheckMoveOutCounter(MoveOutPlayerID, MoveInPlayerID)
	local outP, inP = Players[MoveOutPlayerID], Players[MoveInPlayerID]
	if outP == nil or inP == nil then return 0 end

	-- Early exits before doing any of the expensive modifier work
	local base = inP:GetInfluenceLevel(MoveOutPlayerID)
	if base <= 0 then return 0 end

	local inHappy = inP:GetExcessHappiness()
	if inHappy <= 0 or inP:GetNumResourceAvailable(RES_CONSUMER, true) <= 0 then return 0 end
	if inP:GetCurrentEra() >= ERA_MODERN and inP:GetNumResourceAvailable(RES_ELECTRICITY, true) <= 0 then return 0 end
	if PlayersAtWar(outP, inP) then return 0 end

	local mod = 1

	-- Diplomacy
	if Teams[inP:GetTeam()]:IsAllowsOpenBordersToTeam(outP:GetTeam()) then mod = mod + 1 end
	if outP:IsDenouncedPlayer(MoveInPlayerID) or inP:IsDenouncedPlayer(MoveOutPlayerID) then mod = mod - 0.5 end
	if outP:IsDoF(MoveInPlayerID) then mod = mod + 0.5 end

	-- Religion
	local inReligion = inP:GetReligionCreatedByPlayer()
	if inReligion ~= nil and inReligion > 0 and outP:HasReligionInMostCities(inReligion) then
		mod = mod + 1
	end

	-- Happiness (human only)
	if inP:IsHuman() then
		if inHappy > 150 then mod = mod + 0.5
		elseif inHappy > 100 then mod = mod + 0.25
		elseif inHappy <= 20 then mod = mod - 0.5
		elseif inHappy <= 50 then mod = mod - 0.25
		end
	end

	if outP:IsHuman() then
		local outHappy = outP:GetExcessHappiness()
		-- FIX (please verify intent): the old code tested MoveInPlayer's happiness in the
		-- middle branches of this move-OUT block (copy/paste slip). Now uses outP throughout.
		if outHappy >= 150 then mod = mod - 0.5
		elseif outHappy > 100 then mod = mod - 0.25
		elseif outHappy <= 0 then mod = mod + 0.5
		elseif outHappy <= 20 then mod = mod + 0.25
		end
	end

	-- Ideology
	if outP:HasPolicy(POLICY_IRON_CURTAIN) then mod = mod - 0.5 end
	if inP:HasPolicy(POLICY_TREATY_ORG) then mod = mod + 0.5 end

	if mod < 0 then mod = 0 end
	local result = mod * base
	if DEBUG then print("MoveoutCounterFinal: " .. result) end
	return result
end
]]--

------------------------------------------------------------------------------
-- City level by distance from capital
------------------------------------------------------------------------------

-- Every building this function clears. An ARRAY, so the apply order is fixed on all clients.
local GOVERNMENT_BUILDINGS = {
	"BUILDING_PUPPET_GOVERNEMENT", "BUILDING_PUPPET_GOVERNEMENT_FULL",
	"BUILDING_CITY_HALL_LV1", "BUILDING_CITY_HALL_LV2", "BUILDING_CITY_HALL_LV3",
	"BUILDING_CITY_HALL_LV4", "BUILDING_CITY_HALL_LV5",
	"BUILDING_CONSTABLE", "BUILDING_ROMAN_SENATE", "BUILDING_SHERIFF_OFFICE",
	"BUILDING_POLICE_STATION", "BUILDING_PROCURATORATE",
	"BUILDING_POLICE_STATE_LV2", "BUILDING_POLICE_STATE_LV3",
	"BUILDING_POLICE_STATE_LV4", "BUILDING_POLICE_STATE_LV5",
}

-- Buildings left untouched (kept if already built) in an annexed city of each level
local KEEP_BY_LEVEL = {
	[1] = {},
	[2] = { BUILDING_CONSTABLE = true, BUILDING_ROMAN_SENATE = true },
	[3] = { BUILDING_SHERIFF_OFFICE = true },
	[4] = { BUILDING_POLICE_STATION = true },
	[5] = { BUILDING_PROCURATORATE = true },
}

local NONE = {}

local function SetBuilding(city, sBuilding, count)
	local id = GameInfoTypes[sBuilding] -- already a cached table lookup
	if id ~= nil then
		city:SetNumRealBuilding(id, count)
	end
end

-- Sets every government building to 1 (if in `grant`) or 0, skipping those in `keep`.
-- Each building is written once, so nothing is removed and then re-added.
local function ApplyGovernment(city, grant, keep)
	for _, sBuilding in ipairs(GOVERNMENT_BUILDINGS) do
		if grant[sBuilding] then
			SetBuilding(city, sBuilding, 1)
		elseif not keep[sBuilding] then
			SetBuilding(city, sBuilding, 0)
		end
	end
end

local function HasPolicySafe(player, policyID)
	return policyID ~= nil and player:HasPolicy(policyID)
end

local function Clamp(value, low, high)
	if value < low then return low end
	if value > high then return high end
	return value
end

local function GetCityLevel(player, distance)
	local width = Map.GetGridSize() -- first return value is the map width
	local lv1 = 7
	local lv2 = Clamp(width / 8, 14, 18)
	local lv3 = Clamp(width / 5, 26, 30)
	local lv4 = Clamp(width / 3, 36, 44)

	local civ = player:GetCivilizationType()
	if civ == CIV_POLYNESIA then
		lv3, lv4 = 999, 999 -- no level 4-5 cities
	elseif civ == CIV_ENGLAND or HasPolicySafe(player, POLICY_DICTATORSHIP) then
		lv1, lv2, lv3, lv4 = lv2, lv3, lv4, 999 -- thresholds shifted up one step
	end

	if distance <= lv1 then return 1
	elseif distance <= lv2 then return 2
	elseif distance <= lv3 then return 3
	elseif distance <= lv4 then return 4
	end
	return 5
end

function SetCityLevelbyDistance(player, city)
	if player == nil or city == nil then return end
	if city:GetOwner() ~= player:GetID() then return end
	local capital = player:GetCapitalCity()
	if capital == nil then return end

	if city:IsCapital() then
		ApplyGovernment(city, NONE, NONE)
		SetBuilding(city, "BUILDING_REPRESENTATION_CULTURE", 0)

	elseif city:IsPuppet() then
		-- Venice puppets get a government with no penalties
		local government = "BUILDING_PUPPET_GOVERNEMENT"
		if player:GetCivilizationType() == CIV_VENICE then
			government = "BUILDING_PUPPET_GOVERNEMENT_FULL"
		end
		ApplyGovernment(city, { [government] = true }, NONE)
		SetBuilding(city, "BUILDING_REPRESENTATION_CULTURE", 0)

		-- Idle puppets produce gold. Only push onto an EMPTY queue.
		if PROCESS_WEALTH ~= nil and not city:IsResistance() and city:GetOrderQueueLength() <= 0 then
			city:PushOrder(OrderTypes.ORDER_MAINTAIN, PROCESS_WEALTH, -1, 0, false, false)
		end

	else -- annexed / founded city
		local distance = Map.PlotDistance(city:GetX(), city:GetY(), capital:GetX(), capital:GetY())
		local level = GetCityLevel(player, distance)
		DebugPrint("City distance / level:", distance .. " / " .. level)

		SetBuilding(city, "BUILDING_REPRESENTATION_CULTURE",
			HasPolicySafe(player, POLICY_REPRESENTATION) and 1 or 0)

		local plot = city:Plot()
		if SPICE_RESOURCES[plot:GetResourceType()] and city:GetOriginalOwner() == player:GetID() then
			-- Indonesian spice cities are free from corruption
			ApplyGovernment(city, NONE, NONE)
			-- as before, a level 1 Persian city still gets its court
			if level == 1 and player:GetCivilizationType() == CIV_PERSIA then
				SetBuilding(city, "BUILDING_SATRAPS_COURT", 1)
			end
			return
		end

		local grant = {}
		if level == 1 and player:GetCivilizationType() == CIV_PERSIA then
			SetBuilding(city, "BUILDING_SATRAPS_COURT", 1) -- replaces City Hall Lv1
		else
			grant["BUILDING_CITY_HALL_LV" .. level] = true
		end
		if level >= 2 and HasPolicySafe(player, POLICY_POLICE_STATE) then
			grant["BUILDING_POLICE_STATE_LV" .. level] = true
		end
		ApplyGovernment(city, grant, KEEP_BY_LEVEL[level])
	end
end

------------------------------------------------------------------------------
-- Misc
------------------------------------------------------------------------------
function RemoveConflictFeatures(plot)
	if plot == nil then return end
	local feature = plot:GetFeatureType()
	if feature == FEATURE_FOREST or feature == FEATURE_MARSH or feature == FEATURE_JUNGLE then
		plot:SetFeatureType(-1)
	end
end

print("UtilityFunctions Check Pass!")