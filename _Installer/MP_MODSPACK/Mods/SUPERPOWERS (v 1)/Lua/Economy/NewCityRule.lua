-- NewCityRule
-- Author: Lincoln_lyf
-- Edited by Tokata
-- Optimized pass: cached IDs, single turn handler, write-only-on-change,
-- nil guards, no UI-side events (multiplayer safe).
-- Fix pass: safe capital locator, stale capital-only buildings cleared,
-- integer-only math, single founding handler, per-player values hoisted.
-- Hardening pass: every entry point is pcall-wrapped, holes in the size-building
-- table can no longer break loops, debug args are no longer evaluated when DEBUG
-- is off, Germany UA logging is gated, capital-locator adoption cannot loop on
-- captured capitals, and load-time validation reports missing database entries.
--------------------------------------------------------------
-- NOTE: include() is intentionally NOT wrapped in pcall; it resolves the file
-- relative to the calling environment. SetCityLevelbyDistance is nil-guarded below.
include( "UtilityFunctions.lua" )

--==========================================================================================
-- Config
--==========================================================================================
local DEBUG = false
-- SetCityLevelbyDistance used to run only when a human founds a city.
-- Set to true if it was meant to refresh every turn (costs more per turn).
local DISTANCE_EACH_TURN = false

-- NOTE: arguments are evaluated even when DEBUG is false. Never pass expensive
-- calls (city:GetName() etc.) directly; wrap the call site in "if DEBUG then".
local function dprint(...)
	if DEBUG then print(...) end
end

--==========================================================================================
-- Cached lookups (resolved ONCE at load, not per city per turn)
--==========================================================================================
local civGermany  = GameInfoTypes["CIVILIZATION_GERMANY"]
local civChina    = GameInfoTypes["CIVILIZATION_CHINA"]
local civVenice   = GameInfoTypes["CIVILIZATION_VENICE"]

local polReligiousPolitics = GameInfoTypes["POLICY_RELIGIOUS_POLITICS"]
local polCapitalism        = GameInfoTypes["POLICY_CAPITALISM"]
local polMonarchy          = GameInfoTypes["POLICY_MONARCHY"]
local polAristocracy       = GameInfoTypes["POLICY_ARISTOCRACY"]

local bPalace   = GameInfoTypes["BUILDING_PALACE"]
local bLocator  = GameInfoTypes["BUILDING_CAPITAL_LOCATOR"]

local bTown   = GameInfoTypes["BUILDING_CITY_SIZE_TOWN"]
-- WARNING: this table may contain nil "holes" if a building is missing from the
-- database, which makes the # operator unreliable. Never use #bSizes; use NUM_SIZES.
local bSizes  = {  -- index = size level 1..6
	GameInfoTypes["BUILDING_CITY_SIZE_SMALL"],
	GameInfoTypes["BUILDING_CITY_SIZE_MEDIUM"],
	GameInfoTypes["BUILDING_CITY_SIZE_LARGE"],
	GameInfoTypes["BUILDING_CITY_SIZE_XL"],
	GameInfoTypes["BUILDING_CITY_SIZE_XXL"],
	GameInfoTypes["BUILDING_CITY_SIZE_GLOBAL"],
}
-- minimum population for each size level (same index as bSizes). No holes, so # is safe.
local SIZE_MIN_POP = { 6, 15, 26, 40, 60, 80 }
local NUM_SIZES    = #SIZE_MIN_POP

local bTradManpower   = GameInfoTypes["BUILDING_TRADITION_MANPOWER"]
local bTradFood       = GameInfoTypes["BUILDING_TRADITION_FOOD_GROWTH"]
local bPuppetGov      = GameInfoTypes["BUILDING_PUPPET_GOVERNEMENT"]       -- (sic)
local bPuppetGovFull  = GameInfoTypes["BUILDING_PUPPET_GOVERNEMENT_FULL"]  -- (sic)

local bFaithPolitics  = GameInfoTypes["BUILDING_FAITH_RELIGIOUS_POLITICS"]
local bTradeToScience = GameInfoTypes["BUILDING_TRADE_TO_SCIENCE"]
local bArtOfWar       = GameInfoTypes["BUILDING_TB_ART_OF_WAR"]
local bGermanProd     = GameInfoTypes["BUILDING_TB_CONVERTS_LAND_BARBARIANS"]

local YIELD_PRODUCTION = YieldTypes.YIELD_PRODUCTION

-- Load-time validation: a missing entry silently disables its feature (every use
-- is nil-guarded), so say so once in the log instead of failing quietly forever.
do
	local required = {
		CIVILIZATION_GERMANY = civGermany, CIVILIZATION_CHINA = civChina,
		CIVILIZATION_VENICE = civVenice,
		POLICY_RELIGIOUS_POLITICS = polReligiousPolitics, POLICY_CAPITALISM = polCapitalism,
		POLICY_MONARCHY = polMonarchy, POLICY_ARISTOCRACY = polAristocracy,
		BUILDING_PALACE = bPalace, BUILDING_CAPITAL_LOCATOR = bLocator,
		BUILDING_CITY_SIZE_TOWN = bTown,
		BUILDING_CITY_SIZE_SMALL = bSizes[1], BUILDING_CITY_SIZE_MEDIUM = bSizes[2],
		BUILDING_CITY_SIZE_LARGE = bSizes[3], BUILDING_CITY_SIZE_XL = bSizes[4],
		BUILDING_CITY_SIZE_XXL = bSizes[5], BUILDING_CITY_SIZE_GLOBAL = bSizes[6],
		BUILDING_TRADITION_MANPOWER = bTradManpower, BUILDING_TRADITION_FOOD_GROWTH = bTradFood,
		BUILDING_PUPPET_GOVERNEMENT = bPuppetGov, BUILDING_PUPPET_GOVERNEMENT_FULL = bPuppetGovFull,
		BUILDING_FAITH_RELIGIOUS_POLITICS = bFaithPolitics, BUILDING_TRADE_TO_SCIENCE = bTradeToScience,
		BUILDING_TB_ART_OF_WAR = bArtOfWar, BUILDING_TB_CONVERTS_LAND_BARBARIANS = bGermanProd,
	}
	for name, id in pairs(required) do
		if id == nil then
			print("NewCityRule: WARNING - '" .. name .. "' not found in GameInfoTypes; the related effect is disabled")
		end
	end
end

--==========================================================================================
-- Helpers
--==========================================================================================

-- SetNumRealBuilding marks the city dirty and forces yield recalculation.
-- Only call it when the value actually changes. Reading the real-building
-- count is stateless, so this is safe across save/load and between clients.
local function SetBuilding(city, buildingID, count)
	if city == nil or buildingID == nil then return end
	if count == nil or count < 0 then count = 0 end
	count = math.floor(count)  -- always a whole number
	if city:GetNumRealBuilding(buildingID) ~= count then
		city:SetNumRealBuilding(buildingID, count)
	end
end

-- Integer division for non-negative values (no fractional results, floor on the rest).
local function IntDiv(a, b)
	if a == nil or a <= 0 then return 0 end
	return math.floor(a / b)
end

-- Returns 0 for "town" (< 6 pop), otherwise 1..6
local function GetSizeLevel(pop)
	if pop == nil then return 0 end
	for i = NUM_SIZES, 1, -1 do
		if pop >= SIZE_MIN_POP[i] then
			return i
		end
	end
	return 0
end

-- Calls the external SetCityLevelbyDistance defensively (it lives outside this file).
local function SafeSetCityLevelByDistance(player, city)
	if SetCityLevelbyDistance == nil then return end
	local ok, err = pcall(SetCityLevelbyDistance, player, city)
	if not ok then
		print("NewCityRule: SetCityLevelbyDistance failed: " .. tostring(err))
	end
end

--==========================================================================================
-- CAPITAL LOCATOR (human only: guards against the unwanted capital-move bug)
--
-- Rules:
--  * The locator city is a city the player OWNS and ORIGINALLY founded.
--  * A locator left on a captured city (original owner is someone else) is ignored
--    and removed, so it can never pull the Palace onto a conquered city.
--  * If the player has no valid locator city (old save, original capital lost),
--    adopt the CURRENT capital, but only if the player originally founded it.
--    (A captured capital is never adopted; otherwise the locator would be added
--    and stripped again on every call.) In that case the Palace is left alone.
--  * Give the Palace first, remove it from the others after, so the player
--    never has a moment without a capital.
--==========================================================================================
local function EnsureCapitalLocator(player)
	if bPalace == nil or bLocator == nil then return end

	local playerID = player:GetID()
	local locatorCity = nil

	for city in player:Cities() do
		if city:GetNumRealBuilding(bLocator) > 0 then
			if locatorCity == nil and city:GetOriginalOwner() == playerID then
				locatorCity = city
			else
				-- Foreign (captured) or duplicate locator: remove it
				SetBuilding(city, bLocator, 0)
			end
		end
	end

	if locatorCity == nil then
		local cap = player:GetCapitalCity()
		if cap ~= nil and cap:GetOriginalOwner() == playerID then
			SetBuilding(cap, bLocator, 1)
			if DEBUG then dprint("NewCityRule: no valid locator, adopted current capital", cap:GetName()) end
		end
		return
	end

	local locatorID = locatorCity:GetID()
	SetBuilding(locatorCity, bPalace, 1)          -- give first
	for city in player:Cities() do                -- then remove from the rest
		if city:GetID() ~= locatorID then
			SetBuilding(city, bPalace, 0)
		end
	end
end

-- Other scripts that legitimately move the capital (e.g. a "New Palace" building)
-- should call this so the locator follows the capital instead of undoing the move:
--     NewCityRule_MoveCapitalLocator(player, newCapitalCity)
function NewCityRule_MoveCapitalLocator(player, newCapital)
	if player == nil or newCapital == nil or bLocator == nil then return end
	-- Refuse a city the player doesn't own (would plant a locator on a foreign city)
	if newCapital:GetOwner() ~= player:GetID() then return end

	local ok, err = pcall(function()
		SetBuilding(newCapital, bLocator, 1)
		local newID = newCapital:GetID()
		for city in player:Cities() do
			if city:GetID() ~= newID then
				SetBuilding(city, bLocator, 0)
			end
		end
	end)
	if not ok then
		print("NewCityRule: NewCityRule_MoveCapitalLocator failed: " .. tostring(err))
	end
end

--==========================================================================================
-- Per-human-player founding pass
-- (name kept for compatibility with other scripts; it runs on founding, not per turn)
--==========================================================================================
function SetCityPerTurnEffects(player)
	if player == nil or player:GetNumCities() <= 0 then return end

	if player:IsHuman() then
		local ok, err = pcall(EnsureCapitalLocator, player)
		if not ok then
			print("NewCityRule: EnsureCapitalLocator failed: " .. tostring(err))
		end
	end

	for city in player:Cities() do
		if DEBUG then dprint("Get the city:", city:GetName()) end
		SafeSetCityLevelByDistance(player, city)
	end
end

--==========================================================================================
-- City size buildings
-- ctx is built once per player per turn (see BuildContext)
--==========================================================================================
local function CitySetSize(city, cityPop, ctx)
	-- Venice: purchased city-states aren't flagged as puppets (engine bug workaround)
	-- NOTE: the building stays if another civ later captures the city.
	if ctx.isVenice and not city:IsCapital() then
		SetBuilding(city, bPuppetGovFull, 1)
		SetBuilding(city, bPuppetGov, 0)
	end

	local level = GetSizeLevel(cityPop)

	-- Size buildings are cumulative: level N => buildings 1..N present, rest absent
	-- (loop bound is NUM_SIZES, not #bSizes, because bSizes may contain nil holes;
	--  SetBuilding ignores a nil building ID)
	SetBuilding(city, bTown, (level == 0) and 1 or 0)
	for i = 1, NUM_SIZES do
		SetBuilding(city, bSizes[i], (level >= i) and 1 or 0)
	end

	-- Monarchy: manpower = level-1 from Medium (pop 15) upward (15->1 ... 80->5)
	local manpower = 0
	if ctx.hasMonarchy and level >= 2 then
		manpower = level - 1
	end
	SetBuilding(city, bTradManpower, manpower)

	-- Aristocracy: growth bonus for towns only
	local food = 0
	if ctx.hasAristocracy and level == 0 then
		food = 1
	end
	SetBuilding(city, bTradFood, food)
end

local function BuildContext(player, civ, isMinor, isHuman, capital)
	local isChina   = (not isMinor) and civChina ~= nil and civ == civChina
	local isGermany = (not isMinor) and civGermany ~= nil and civ == civGermany
	return {
		player          = player,
		isGermany       = isGermany,
		isVenice        = civVenice ~= nil and civ == civVenice,
		hasMonarchy     = polMonarchy ~= nil and player:HasPolicy(polMonarchy),
		hasAristocracy  = polAristocracy ~= nil and player:HasPolicy(polAristocracy),
		-- Capital-only buildings exist for humans (policies) and China (golden age)
		clearCapitalOnly = (not isMinor) and (isHuman or isChina),
		distanceEachTurn = DISTANCE_EACH_TURN and isHuman,
		capitalID       = (capital ~= nil) and capital:GetID() or -1,
	}
end

--==========================================================================================
-- Capital-only effects (applied on the capital; cleared everywhere else)
--==========================================================================================
-- Human policies. Also resets to 0 when the policy is no longer held.
local function SetPolicyPerTurnEffects(player, pCity)
	if polReligiousPolitics ~= nil then
		local faithToHappiness = 0
		if player:HasPolicy(polReligiousPolitics) then
			-- integer-safe (no 0.1 float multiply)
			faithToHappiness = IntDiv(player:GetTotalFaithPerTurn(), 10)
		end
		SetBuilding(pCity, bFaithPolitics, faithToHappiness)
		if DEBUG then dprint("Faith to Happiness:", faithToHappiness) end
	end

	if polCapitalism ~= nil then
		local routes = 0
		if player:HasPolicy(polCapitalism) then
			routes = player:GetNumInternationalTradeRoutesUsed()
			if routes == nil or routes < 0 then routes = 0 end
		end
		SetBuilding(pCity, bTradeToScience, routes)
		if DEBUG then dprint("Science from trade routes:", routes) end
	end
end

-- China's UA
local function SetGoldenAgeBonus(player, pCity)
	SetBuilding(pCity, bArtOfWar, player:IsGoldenAge() and 1 or 0)
end

--==========================================================================================
-- Per-city work for one player's turn (called through pcall so one bad city
-- can't abort the loop and leave the rest of the player's cities unprocessed)
--
-- Germany's UA: yield is read with the building already in place. If
-- BUILDING_TB_CONVERTS_LAND_BARBARIANS itself modifies PRODUCTION you'd get
-- feedback (count oscillating turn to turn). If it only gives culture/science
-- this is fine. Identical on every client, so it is a balance issue, not a desync.
--
-- The zero-then-set call sequence is kept on purpose: it is the exact sequence
-- from the old working script. (It forces a recalc every turn for German cities;
-- see the notes if you ever want to switch it to SetBuilding for less overhead.)
--==========================================================================================
local function ProcessCity(city, ctx)
	-- Germany's UA first, using the same calls as the old working script
	if ctx.isGermany then
		if bGermanProd == nil then
			-- already reported once at load; stay silent here to avoid per-turn spam
			if DEBUG then dprint("GERMANY UA ERROR: BUILDING_TB_CONVERTS_LAND_BARBARIANS not found") end
		else
			local prod = city:GetYieldRate(YIELD_PRODUCTION)
			local rate = IntDiv(prod, 50)

			city:SetNumRealBuilding(bGermanProd, 0)
			if rate >= 1 then
				city:SetNumRealBuilding(bGermanProd, rate)
			end

			if DEBUG then
				dprint("German city: " .. city:GetName() .. " prod: " .. tostring(prod) ..
					" rate: " .. rate ..
					" built: " .. city:GetNumRealBuilding(bGermanProd))
			end
		end
	end

	-- Stale capital-only buildings
	if ctx.clearCapitalOnly and city:GetID() ~= ctx.capitalID then
		SetBuilding(city, bFaithPolitics, 0)
		SetBuilding(city, bTradeToScience, 0)
		SetBuilding(city, bArtOfWar, 0)
	end

	local pop = city:GetPopulation()
	if pop >= 1 then
		CitySetSize(city, pop, ctx)
	end

	if ctx.distanceEachTurn then
		SafeSetCityLevelByDistance(ctx.player, city)
	end
end

--==========================================================================================
-- Single PlayerDoTurn handler
-- Every stage is isolated with pcall so a failure in one stage (e.g. the capital
-- effects) can't stop the per-city pass, and a failure in one city can't stop
-- the other cities.
--==========================================================================================
local function ApplyCapitalEffects(player, civ, isHuman, capital)
	-- Civ UAs (all non-minor players, AI included, as in the original)
	if civChina ~= nil and civ == civChina then
		SetGoldenAgeBonus(player, capital)
	end
	-- Policy effects (human only, as in the original)
	if isHuman then
		SetPolicyPerTurnEffects(player, capital)
	end
end

local function DoPlayerTurn(playerID)
	local player = Players[playerID]
	if player == nil or player:IsBarbarian() or not player:IsAlive() then
		return
	end
	if player:GetNumCities() <= 0 then
		return
	end

	local isMinor = player:IsMinorCiv()
	local isHuman = player:IsHuman()
	local civ     = player:GetCivilizationType()
	local capital = player:GetCapitalCity()

	local ctx = BuildContext(player, civ, isMinor, isHuman, capital)

	if not isMinor and capital ~= nil then
		local ok, err = pcall(ApplyCapitalEffects, player, civ, isHuman, capital)
		if not ok then
			print("NewCityRule: capital effects failed: " .. tostring(err))
		end
	end

	-- Everyone incl. city-states
	for city in player:Cities() do
		local ok, err = pcall(ProcessCity, city, ctx)
		if not ok then
			print("NewCityRule: ProcessCity failed: " .. tostring(err))
		end
	end
end

function NewCitySystem(playerID)
	local ok, err = pcall(DoPlayerTurn, playerID)
	if not ok then
		print("NewCityRule: NewCitySystem failed for player " .. tostring(playerID) .. ": " .. tostring(err))
	end
end
GameEvents.PlayerDoTurn.Add(NewCitySystem)

--==========================================================================================
-- Single founding handler (was two separate handlers on PlayerCityFounded).
-- Applies immediately so new cities don't wait for next turn.
-- (Captured cities are picked up by the per-turn pass.)
--==========================================================================================
local function DoCityFounded(playerID, x, y)
	local player = Players[playerID]
	if player == nil or player:IsBarbarian() then return end

	local plot = Map.GetPlot(x, y)
	local city = plot and plot:GetPlotCity()
	if city == nil then return end

	local isHuman = player:IsHuman()

	-- Human: mark the original capital, then run the capital/distance pass.
	-- Isolated so a failure here still lets the size buildings below apply.
	if isHuman then
		local ok, err = pcall(function()
			if city:IsOriginalCapital() then
				SetBuilding(city, bLocator, 1)
				dprint("Marked with Capital label!")
			end
			SetCityPerTurnEffects(player)
			dprint("Human's New city founded!")
		end)
		if not ok then
			print("NewCityRule: founding (human) pass failed: " .. tostring(err))
		end
	end

	-- Size buildings right away
	local pop = city:GetPopulation()
	if pop >= 1 then
		local isMinor = player:IsMinorCiv()
		local ctx = BuildContext(player, player:GetCivilizationType(), isMinor,
			isHuman, player:GetCapitalCity())
		local ok, err = pcall(CitySetSize, city, pop, ctx)
		if not ok then
			print("NewCityRule: CitySetSize (founded) failed: " .. tostring(err))
		end
	end
end

function OnCityFounded(playerID, x, y)
	local ok, err = pcall(DoCityFounded, playerID, x, y)
	if not ok then
		print("NewCityRule: OnCityFounded failed: " .. tostring(err))
	end
end
GameEvents.PlayerCityFounded.Add(OnCityFounded)

print("New City Rule Check Pass!")