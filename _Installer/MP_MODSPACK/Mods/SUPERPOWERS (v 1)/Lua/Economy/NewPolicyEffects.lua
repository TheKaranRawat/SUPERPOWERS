-- NewPolicyEffects (hardened v3)
-- Changes vs the previous "optimized" version:
--  * HUMAN_ONLY now defaults to false (the old default silently stopped AI players
--    from getting any policy-adoption effects, which the original script never did)
--  * Every event callback is wrapped in pcall; each city is processed in its own
--    pcall so one bad city can no longer abort the rest of the loop
--  * Errors are always printed to Lua.log (never swallowed); debug chatter is gated
--  * Missing database entries are reported once at load instead of failing silently
--  * Dead / never-registered Citizenship code replaced by a flag-gated, fixed version
--    (the old commented copy used a nil global UNITAI_WORKER)
--  * Roman Senate is now removed when a Rome city drops from City Hall LV2
--    (old code only checked for the Constable, so Roman cities kept the Senate)
--  * Resistance halving uses plain integer math (floor(remaining / 2))
--  * IsAlive checks added; unused / misnamed event parameters cleaned up
--
-- Determinism: no Game.Rand, no pairs() over hash tables, no os/time calls, no
-- UI-only APIs. All iteration is over Cities() or fixed arrays, so every client
-- produces identical results. Everything here runs sim-side via GameEvents.

local DEBUG = false
local HUMAN_ONLY = false                      -- true = PolicyAdopted effects for human players only
local ENABLE_CITIZENSHIP_FREE_WORKER = false  -- true = re-enable free Worker on city founding

local function dprint(...)
	if DEBUG then print(...) end
end

local function logError(tag, err)
	print("[NewPolicyEffects] ERROR in " .. tostring(tag) .. ": " .. tostring(err))
end

-- Run fn(...) protected; log instead of silently aborting
local function Safe(tag, fn, ...)
	local ok, err = pcall(fn, ...)
	if not ok then logError(tag, err) end
	return ok
end

-- Run fn(city, arg) for every city of the player, each in its own pcall
local function ForEachCity(player, tag, fn, arg)
	for city in player:Cities() do
		local ok, err = pcall(fn, city, arg)
		if not ok then logError(tag, err) end
	end
end

---------------------------------------------------------------------
-- Cached lookups (resolved once at load)
---------------------------------------------------------------------
local missing = {}
local function ID(name)
	local v = GameInfoTypes[name]
	if v == nil then missing[#missing + 1] = name end
	return v
end

local POLICY_MILITARISM               = ID("POLICY_MILITARISM")
local POLICY_DICTATORSHIP_PROLETARIAT = ID("POLICY_DICTATORSHIP_PROLETARIAT")
local POLICY_REPRESENTATION           = ID("POLICY_REPRESENTATION")
local POLICY_MONARCHY                 = ID("POLICY_MONARCHY")
local POLICY_ARISTOCRACY              = ID("POLICY_ARISTOCRACY")

local CIV_ROME = ID("CIVILIZATION_ROME")

local B_CITY_SIZE_TOWN         = ID("BUILDING_CITY_SIZE_TOWN")
local B_TRADITION_FOOD_GROWTH  = ID("BUILDING_TRADITION_FOOD_GROWTH")
local B_TRADITION_MANPOWER     = ID("BUILDING_TRADITION_MANPOWER")
local B_REPRESENTATION_CULTURE = ID("BUILDING_REPRESENTATION_CULTURE")

local B_CONSTABLE      = ID("BUILDING_CONSTABLE")
local B_ROMAN_SENATE   = ID("BUILDING_ROMAN_SENATE")
local B_SHERIFF_OFFICE = ID("BUILDING_SHERIFF_OFFICE")
local B_POLICE_STATION = ID("BUILDING_POLICE_STATION")
local B_PROCURATORATE  = ID("BUILDING_PROCURATORATE")

-- Highest size first; first match wins. Entries with a missing building are dropped.
local MANPOWER_BY_SIZE = {}
local function AddManpowerTier(name, amount)
	local id = ID(name)
	if id ~= nil then
		MANPOWER_BY_SIZE[#MANPOWER_BY_SIZE + 1] = { id, amount }
	end
end
AddManpowerTier("BUILDING_CITY_SIZE_GLOBAL", 5)
AddManpowerTier("BUILDING_CITY_SIZE_XXL",    4)
AddManpowerTier("BUILDING_CITY_SIZE_XL",     3)
AddManpowerTier("BUILDING_CITY_SIZE_LARGE",  2)
AddManpowerTier("BUILDING_CITY_SIZE_MEDIUM", 1)

-- Indexed by level 1..5 (entries may be nil if missing from the DB; never use #CITY_HALL)
local CITY_HALL = {}
CITY_HALL[1] = ID("BUILDING_CITY_HALL_LV1")
CITY_HALL[2] = ID("BUILDING_CITY_HALL_LV2")
CITY_HALL[3] = ID("BUILDING_CITY_HALL_LV3")
CITY_HALL[4] = ID("BUILDING_CITY_HALL_LV4")
CITY_HALL[5] = ID("BUILDING_CITY_HALL_LV5")

---------------------------------------------------------------------
-- Helpers
---------------------------------------------------------------------
-- Only touch the city if the value differs (each Set can trigger a yield recalc)
local function SetReal(city, buildingID, count)
	if buildingID ~= nil and city:GetNumRealBuilding(buildingID) ~= count then
		city:SetNumRealBuilding(buildingID, count)
	end
end

local function HasBuilding(city, buildingID)
	return buildingID ~= nil and city:IsHasBuilding(buildingID)
end

---------------------------------------------------------------------
-- Militarism: reduce city resistance time after capture
---------------------------------------------------------------------
local function CityCapturedImpl(oldPlayerID, isCapital, iX, iY, newPlayerID)
	if POLICY_MILITARISM == nil then return end

	local newPlayer = Players[newPlayerID]
	if newPlayer == nil or not newPlayer:IsAlive() then return end
	if newPlayer:IsBarbarian() or newPlayer:IsMinorCiv() then return end
	if not newPlayer:HasPolicy(POLICY_MILITARISM) then return end

	local pPlot = Map.GetPlot(iX, iY)
	local pCity = pPlot and pPlot:GetPlotCity()
	if pCity == nil then return end -- city may have been razed

	local turns = pCity:GetResistanceTurns()
	if turns == nil or turns <= 0 then return end

	local delta = 0

	-- Small cities: remove one turn of resistance per pop (clamped to actual turns)
	local pop = pCity:GetPopulation()
	if pop < 6 then
		delta = -math.min(pop, turns)
	end

	-- Then halve what's left (rounded down)
	local remaining = turns + delta
	if remaining > 1 then
		delta = delta - math.floor(remaining / 2)
	end

	if delta ~= 0 then
		dprint("Militarism resistance change:", delta)
		pCity:ChangeResistanceTurns(delta)
	end
end

local function OnCityCaptured(...)
	Safe("CityCaptureComplete", CityCapturedImpl, ...)
end
GameEvents.CityCaptureComplete.Add(OnCityCaptured)

---------------------------------------------------------------------
-- Citizenship: free Worker when a new city is founded (disabled by default)
---------------------------------------------------------------------
if ENABLE_CITIZENSHIP_FREE_WORKER then
	local POLICY_CITIZENSHIP   = GameInfoTypes["POLICY_CITIZENSHIP"]
	local UNIT_WORKER          = GameInfoTypes["UNIT_WORKER"]
	local UNIT_BRAZILIAN_LABOR = GameInfoTypes["UNIT_BRAZILIAN_LABOR"]
	local CIV_BRAZIL           = GameInfoTypes["CIVILIZATION_BRAZIL"]

	local function FreeUnitNewCityImpl(playerID, iX, iY)
		if POLICY_CITIZENSHIP == nil then return end

		local player = Players[playerID]
		if player == nil or not player:IsAlive() or not player:HasPolicy(POLICY_CITIZENSHIP) then
			return
		end

		local unitType = UNIT_WORKER
		if CIV_BRAZIL ~= nil and UNIT_BRAZILIAN_LABOR ~= nil and player:GetCivilizationType() == CIV_BRAZIL then
			unitType = UNIT_BRAZILIAN_LABOR
		end
		if unitType == nil then return end

		local newUnit = player:InitUnit(unitType, iX, iY, UnitAITypes.UNITAI_WORKER)
		if newUnit ~= nil then
			newUnit:JumpToNearestValidPlot()
		end
	end

	local function FreeUnitNewCity(...)
		Safe("PlayerCityFounded", FreeUnitNewCityImpl, ...)
	end
	GameEvents.PlayerCityFounded.Add(FreeUnitNewCity)
end

---------------------------------------------------------------------
-- Policy adoption effects (per-city workers, each run inside pcall)
---------------------------------------------------------------------
local function FoodGrowthCity(city)
	if HasBuilding(city, B_CITY_SIZE_TOWN) then
		city:ChangeFood(city:GrowthThreshold())
		SetReal(city, B_TRADITION_FOOD_GROWTH, 1)
		dprint("Aristocracy Growth Bonus!")
	end
end

local function FasterFoodGrowth(player)
	if B_CITY_SIZE_TOWN == nil then return end
	ForEachCity(player, "FasterFoodGrowth", FoodGrowthCity)
end

local function ManpowerCity(city)
	for i = 1, #MANPOWER_BY_SIZE do
		local entry = MANPOWER_BY_SIZE[i]
		if city:IsHasBuilding(entry[1]) then
			SetReal(city, B_TRADITION_MANPOWER, entry[2])
			break
		end
	end
end

local function AddAdditionalManpower(player)
	if B_TRADITION_MANPOWER == nil then return end
	ForEachCity(player, "AddAdditionalManpower", ManpowerCity)
end

local function PolicyCostCity(city)
	if not city:IsPuppet() and not city:IsCapital() then
		SetReal(city, B_REPRESENTATION_CULTURE, 1)
		dprint("Player has the Representation policy!")
	end
end

local function ReducePolicyCost(player)
	if B_REPRESENTATION_CULTURE == nil then return end
	ForEachCity(player, "ReducePolicyCost", PolicyCostCity)
end

-- Downgrade a city's City Hall by one level (and its law-enforcement building)
local function DowngradeCityAC(city, isRome)
	-- Find current city hall level (2..5), same precedence as original
	local level
	for i = 2, 5 do
		if HasBuilding(city, CITY_HALL[i]) then
			level = i
			break
		end
	end
	if level == nil then return end

	if level == 2 then
		-- Rome's Constable replacement is the Roman Senate, so check both
		if HasBuilding(city, B_CONSTABLE) or HasBuilding(city, B_ROMAN_SENATE) then
			SetReal(city, B_CONSTABLE, 0)
			SetReal(city, B_ROMAN_SENATE, 0)
		end

	elseif level == 3 then
		if HasBuilding(city, B_SHERIFF_OFFICE) then
			SetReal(city, B_SHERIFF_OFFICE, 0)
			if isRome then
				SetReal(city, B_CONSTABLE, 0)
				SetReal(city, B_ROMAN_SENATE, 1)
			else
				SetReal(city, B_CONSTABLE, 1)
			end
		end

	elseif level == 4 then
		if HasBuilding(city, B_POLICE_STATION) then
			SetReal(city, B_POLICE_STATION, 0)
			SetReal(city, B_SHERIFF_OFFICE, 1)
		end

	elseif level == 5 then
		if HasBuilding(city, B_PROCURATORATE) then
			SetReal(city, B_PROCURATORATE, 0)
			SetReal(city, B_POLICE_STATION, 1)
		end
	end

	-- Exactly one hall level (level - 1) remains
	for i = 1, 5 do
		SetReal(city, CITY_HALL[i], (i == level - 1) and 1 or 0)
	end
	dprint("AC building changed!")
end

local function ChangeACBuildings(player)
	local isRome = (CIV_ROME ~= nil and player:GetCivilizationType() == CIV_ROME)
	ForEachCity(player, "ChangeACBuildings", DowngradeCityAC, isRome)
end

-- Dispatch table: policyID -> handler (skips entries missing from the database)
local PolicyHandlers = {}
if POLICY_DICTATORSHIP_PROLETARIAT ~= nil then PolicyHandlers[POLICY_DICTATORSHIP_PROLETARIAT] = ChangeACBuildings end
if POLICY_REPRESENTATION           ~= nil then PolicyHandlers[POLICY_REPRESENTATION]           = ReducePolicyCost end
if POLICY_MONARCHY                 ~= nil then PolicyHandlers[POLICY_MONARCHY]                 = AddAdditionalManpower end
if POLICY_ARISTOCRACY              ~= nil then PolicyHandlers[POLICY_ARISTOCRACY]              = FasterFoodGrowth end

local function PolicyAdoptedImpl(playerID, policyID)
	if policyID == nil then return end

	local handler = PolicyHandlers[policyID]
	if handler == nil then return end -- most policies exit here, cheaply

	local player = Players[playerID]
	if player == nil or not player:IsAlive() then return end
	if HUMAN_ONLY and not player:IsHuman() then return end
	if player:GetNumCities() < 1 then return end

	handler(player)
end

local function PolicyAdoptedEffects(...)
	Safe("PlayerAdoptPolicy", PolicyAdoptedImpl, ...)
end
GameEvents.PlayerAdoptPolicy.Add(PolicyAdoptedEffects)

---------------------------------------------------------------------
-- Load report
---------------------------------------------------------------------
if #missing > 0 then
	print("[NewPolicyEffects] WARNING: missing database entries (related effects disabled): " .. table.concat(missing, ", "))
end
print("New Policy Effects Check Pass!")