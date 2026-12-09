-- New Handicap (optimized for performance + multiplayer determinism)
--
-- Design rules used throughout:
--   * Every game-event handler must give identical results on every client, so:
--       - no pairs() over Players (numeric loops in ascending ID order instead)
--       - no caches whose value depends on *when* they were filled (caches are
--         keyed on game state, so a reloaded/rejoining client gets the same answer)
--       - no Game.Rand / os.time / local-only state (Lua state is NOT saved or synced)
--       - nothing is spawned or killed while iterating a live unit list
--   * Cheapest checks run first; DB lookups happen once at load, not per call.
--   * Missing DB entries never crash the script.

include("UtilityFunctions.lua")

local CONFIG = {
	-- Lowest handicap ID at which trained AI units get free promotions and escorts.
	MinHandicapForPromotions = 5,

	-- Optional hard cap on military units for free escorts. nil = rely on supply check only.
	MaxMilitaryForFreeEscorts = nil,

	-- Also apply the supply check to free carrier air wings / Mistral helicopters.
	RespectSupplyForCarrierAir = false,

	-- Caps on how many of certain unit types an AI player may own.
	-- Each entry is a group: the units share ONE pool (their unit classes are summed).
	-- cap = floor(base + perCity * number of cities the AI owns)
	-- Set perCity = 0 for a flat cap. Humans are never limited.
	AIUnitCaps = {
		{ units = { "UNIT_ANTI_TANK_GUN", "UNIT_TANK_DESTROYER" }, base = 2, perCity = 0.5 },
		-- { units = { "UNIT_SOME_OTHER_UNIT" }, base = 3, perCity = 0 },
	},

}

local handicap = Game.GetHandicapType()
local MAX_MAJOR = (GameDefines and GameDefines.MAX_MAJOR_CIVS) or 22

---------------------------------------------------------------------
-- CACHES (all resolved once at load)
---------------------------------------------------------------------

local PROMO_NAMES = {
	Ranged = "PROMOTION_ARCHERY_COMBAT", CitySiege = "PROMOTION_CITY_SIEGE",
	LandAOE = "PROMOTION_SPLASH_DAMAGE", HitandRun = "PROMOTION_HITANDRUN",
	Heli = "PROMOTION_HELI_ATTACK", NavalHR = "PROMOTION_NAVAL_HIT_AND_RUN",
	NavalRanged = "PROMOTION_NAVAL_RANGED_SHIP", Sub = "PROMOTION_SUBMARINE_COMBAT",
	CapitalShip = "PROMOTION_NAVAL_CAPITAL_SHIP", Carrier = "PROMOTION_CARRIER_UNIT",
	SSBN = "PROMOTION_CARGO_IX", Bomber = "PROMOTION_STRATEGIC_BOMBER",
	AirAttack = "PROMOTION_AIR_ATTACK",
	Coll1 = "PROMOTION_COLLATERAL_DAMAGE_1", Coll2 = "PROMOTION_COLLATERAL_DAMAGE_2", Coll3 = "PROMOTION_COLLATERAL_DAMAGE_3",
	Barrage1 = "PROMOTION_BARRAGE_1", Barrage2 = "PROMOTION_BARRAGE_2", Barrage3 = "PROMOTION_BARRAGE_3",
	FireSup1 = "PROMOTION_FIRESUPPORT_UNIT_1", FireSup2 = "PROMOTION_FIRESUPPORT_UNIT_2",
	Sunder1 = "PROMOTION_SUNDER_1", Sunder2 = "PROMOTION_SUNDER_2", Sunder3 = "PROMOTION_SUNDER_3",
	AOE1 = "PROMOTION_CLUSTER_ROCKET_1", AOE2 = "PROMOTION_CLUSTER_ROCKET_2",
	CapArmor1 = "PROMOTION_ARMOR_BATTLESHIP_1", CapArmor2 = "PROMOTION_ARMOR_BATTLESHIP_2",
	Napalm1 = "PROMOTION_NAPALMBOMB_1", Napalm2 = "PROMOTION_NAPALMBOMB_2", Napalm3 = "PROMOTION_NAPALMBOMB_3",
	DestroySup1 = "PROMOTION_DESTROY_SUPPLY_1", DestroySup2 = "PROMOTION_DESTROY_SUPPLY_2",
	AirBomb1 = "PROMOTION_AIR_BOMBARDMENT_1", AirBomb2 = "PROMOTION_AIR_BOMBARDMENT_2", AirBomb3 = "PROMOTION_AIR_BOMBARDMENT_3",
	AirTarget1 = "PROMOTION_AIR_TARGETING_1", AirTarget2 = "PROMOTION_AIR_TARGETING_2", AirTarget3 = "PROMOTION_AIR_TARGETING_3",
	AIHitandRun = "PROMOTION_RANGE_REDUCE", AIRange = "PROMOTION_RANGE",
	SetUp = "PROMOTION_MUST_SET_UP", Embark = "PROMOTION_EMBARKATION",
	WarFury = "PROMOTION_ENEMY_WAR_FURY",
}

-- A table (not ~50 locals) avoids Lua's 60-upvalue-per-function limit.
local P = {}
for key, name in pairs(PROMO_NAMES) do   -- load-time only, order irrelevant
	P[key] = GameInfoTypes[name]
end

-- Build an array of IDs, silently dropping any that don't exist in the DB.
local function IDList(...)
	local t, n = {}, 0
	for i = 1, select("#", ...) do
		local v = select(i, ...)
		if v ~= nil then n = n + 1; t[n] = v end
	end
	return t
end

local LIST = {
	Bomber      = IDList(P.Napalm1, P.Napalm2, P.Napalm3, P.DestroySup1, P.DestroySup2),
	AirAttack   = IDList(P.AirBomb1, P.AirBomb2, P.AirBomb3, P.AirTarget1, P.AirTarget2, P.AirTarget3),
	CapitalShip = IDList(P.AOE1, P.AOE2, P.CapArmor1, P.CapArmor2),
	NavalRanged = IDList(P.Sunder1, P.Sunder2, P.Coll1, P.Coll2),
	NavalRangedLate = IDList(P.Coll3, P.Sunder3, P.AIRange),
	LandAOE     = IDList(P.AOE1, P.AOE2),
	HitandRun   = IDList(P.Sunder1, P.Sunder2, P.AIHitandRun),
	Heli        = IDList(P.Sunder1, P.Sunder2, P.Sunder3, P.AIRange),
	CitySiege   = IDList(P.Coll1),
	CitySiegeLate = IDList(P.Coll2, P.Coll3),
	Barrage     = IDList(P.Barrage1, P.Barrage2),
	BarrageLate = IDList(P.Barrage3, P.FireSup1, P.FireSup2),
}

local ConsumerResID    = GameInfoTypes["RESOURCE_CONSUMER"]
local ElectricityResID = GameInfoTypes["RESOURCE_ELECTRICITY"]
local ManPowerResID    = GameInfoTypes["RESOURCE_MANPOWER"]

local UNIT_WORKER      = GameInfoTypes["UNIT_WORKER"]
local UNIT_SETTLER     = GameInfoTypes["UNIT_SETTLER"]
local UNITCLASS_WORKER = GameInfoTypes["UNITCLASS_WORKER"]
local UNITCLASS_SETTLER = GameInfoTypes["UNITCLASS_SETTLER"]
local CIV_VENICE       = GameInfoTypes["CIVILIZATION_VENICE"]
local CIV_ENGLAND      = GameInfoTypes["CIVILIZATION_ENGLAND"]
local TECH_FUSION      = GameInfoTypes["TECH_NUCLEAR_FUSION"]

-- Unit AI types (works whether the DLL exposes them as globals or via UnitAITypes)
local function AIType(name, globalValue)
	return (UnitAITypes and UnitAITypes[name]) or globalValue or GameInfoTypes[name] or -1   -- -1 = NO_UNITAI
end
local AI_SETTLE      = AIType("UNITAI_SETTLE", UNITAI_SETTLE)
local AI_MISSILE_AIR = AIType("UNITAI_MISSILE_AIR", UNITAI_MISSILE_AIR)
local AI_ATTACK_AIR  = AIType("UNITAI_ATTACK_AIR", UNITAI_ATTACK_AIR)
local AI_DEFENSE_AIR = AIType("UNITAI_DEFENSE_AIR", UNITAI_DEFENSE_AIR)
local AI_ATTACK_SEA  = AIType("UNITAI_ATTACK_SEA", UNITAI_ATTACK_SEA)
local AI_ASSAULT_SEA = AIType("UNITAI_ASSAULT_SEA", UNITAI_ASSAULT_SEA)
local AI_ATTACK      = AIType("UNITAI_ATTACK", UNITAI_ATTACK)
local AI_FAST_ATTACK = AIType("UNITAI_FAST_ATTACK", UNITAI_FAST_ATTACK)

-- Carrier data
local UNIT_MISTRAL = GameInfoTypes["UNIT_FRANCE_MISTRAL"]
local UNIT_TIGER   = GameInfoTypes["UNIT_FRANCE_EUROCOPTER_TIGER"]
local U_CARRIER = GameInfoTypes["UNIT_CARRIER"]
local U_NIMITZ  = GameInfoTypes["UNIT_AMERICAN_NIMITZ"]
local U_NUCLEAR = GameInfoTypes["UNIT_NUCLEAR_CARRIER"]
local U_SUPER   = GameInfoTypes["UNIT_SUPER_CARRIER"]

local UNIT_CARRIER_TYPES = {}   -- nil-safe
for _, id in ipairs({ U_CARRIER or -1, U_NIMITZ or -1, U_NUCLEAR or -1, U_SUPER or -1 }) do
	if id ~= -1 then UNIT_CARRIER_TYPES[id] = true end
end

local AIR = {
	Zero      = GameInfoTypes["UNIT_JAPANESE_ZERO"],
	Jet       = GameInfoTypes["UNIT_CARRIER_FIGHTER_JET"],
	Adv       = GameInfoTypes["UNIT_CARRIER_FIGHTER_ADV"],
	Harrier   = GameInfoTypes["UNIT_CARRIER_FIGHTER_ENGLISH_HARRIER"],
	HarrierAdv = GameInfoTypes["UNIT_CARRIER_FIGHTER_ENGLISH_HARRIER_ADV"],
}

-- Unit CLASSES of every carrier-like unit. player:GetUnitClassCount() is O(1), so we
-- can skip walking an AI's whole unit list on turns where it owns no carrier at all.
-- (Built with ipairs-style arrays; the load-time pairs() below only feeds a set, order irrelevant.)
local CARRIER_CLASS_IDS = {}
do
	local seen = {}
	local function addClassOf(unitTypeID)
		if unitTypeID == nil then return end
		local info = GameInfo.Units[unitTypeID]
		if info and info.Class then
			local classID = GameInfoTypes[info.Class]
			if classID ~= nil and not seen[classID] then
				seen[classID] = true
				CARRIER_CLASS_IDS[#CARRIER_CLASS_IDS + 1] = classID
			end
		end
	end
	addClassOf(UNIT_MISTRAL)
	addClassOf(U_CARRIER)
	addClassOf(U_NIMITZ)
	addClassOf(U_NUCLEAR)
	addClassOf(U_SUPER)
end

---------------------------------------------------------------------
-- SMALL HELPERS
---------------------------------------------------------------------

local function HasPromo(unit, id)
	return id ~= nil and unit:IsHasPromotion(id)
end

-- Only call SetHasPromotion when it actually changes something
local function GivePromos(unit, list)
	for i = 1, #list do
		local id = list[i]
		if not unit:IsHasPromotion(id) then
			unit:SetHasPromotion(id, true)
		end
	end
end

local function GivePromo(unit, id)
	if unit ~= nil and id ~= nil and not unit:IsHasPromotion(id) then
		unit:SetHasPromotion(id, true)
	end
end

local function RemovePromo(unit, id)
	if id ~= nil and unit:IsHasPromotion(id) then
		unit:SetHasPromotion(id, false)
	end
end

-- Delayed kill is safer inside event callbacks (unit isn't torn down mid-callback).
-- If your DLL's Kill() signature differs, change it here only.
local function KillUnit(unit)
	unit:Kill(true, -1)
end

-- Supply check. True only if the player still has room for at least ONE more unit
-- (i.e. at or over the limit = no room). Uses the Vox Populi / CP supply API; if the DLL
-- doesn't expose it, returns true (the CONFIG cap still applies).
-- To only block when strictly OVER the limit, change "<" to "<=".
local function HasSupplyRoom(player)
	if player.GetNumUnitsSupplied == nil then return true end
	return player:GetNumUnits() < player:GetNumUnitsSupplied()
end

-- Guarded calls into UtilityFunctions.lua: a missing function means "no bonus", not an error.
if type(AICanBeBoss) ~= "function" then print("NewHandicap: WARNING - AICanBeBoss is missing (check UtilityFunctions.lua)") end
if type(PlayerAtWarWithHuman) ~= "function" then print("NewHandicap: WARNING - PlayerAtWarWithHuman is missing (check UtilityFunctions.lua)") end
if type(GetCivSpecificUnit) ~= "function" then print("NewHandicap: WARNING - GetCivSpecificUnit is missing (check UtilityFunctions.lua)") end
if type(GetUpgradeUnit) ~= "function" then print("NewHandicap: WARNING - GetUpgradeUnit is missing (check UtilityFunctions.lua)") end

local function IsBoss(player)
	return type(AICanBeBoss) == "function" and AICanBeBoss(player) and true or false
end

local function AtWarWithHuman(player)
	return type(PlayerAtWarWithHuman) == "function" and PlayerAtWarWithHuman(player) and true or false
end

---------------------------------------------------------------------
-- AI UNIT CAP RULES (shared by CityCanTrain and free escorts)
---------------------------------------------------------------------

-- Keyed on unit CLASS, so civ-unique replacements are capped too.
local CAP_RULE_BY_CLASS = {}
local CAP_RULE_BY_UNIT = {}

do
	local rules = CONFIG.AIUnitCaps or {}
	for r = 1, #rules do
		local entry = rules[r]
		local rule = { classIDs = {}, base = entry.base or 0, perCity = entry.perCity or 0 }
		local units = entry.units or {}

		for i = 1, #units do
			local unitID = GameInfoTypes[units[i]]
			local info = unitID ~= nil and GameInfo.Units[unitID]
			local classID = info and info.Class and GameInfoTypes[info.Class]
			if classID == nil then
				print("NewHandicap: AIUnitCaps - unknown unit " .. tostring(units[i]) .. " (skipped)")
			elseif CAP_RULE_BY_CLASS[classID] ~= rule then
				CAP_RULE_BY_CLASS[classID] = rule
				rule.classIDs[#rule.classIDs + 1] = classID
			end
		end
	end

	for info in GameInfo.Units() do
		local classID = info.Class and GameInfoTypes[info.Class]
		if classID ~= nil then
			CAP_RULE_BY_UNIT[info.ID] = CAP_RULE_BY_CLASS[classID]
		end
	end
end

local function IsUnderAICap(player, unitID)
	local rule = CAP_RULE_BY_UNIT[unitID]
	if rule == nil then return true end            -- not a capped unit: exit immediately

	local owned = 0
	local classIDs = rule.classIDs
	for i = 1, #classIDs do
		owned = owned + player:GetUnitClassCount(classIDs[i])
	end

	return owned < math.floor(rule.base + rule.perCity * player:GetNumCities())
end

---------------------------------------------------------------------
-- AI ERA BONUS (NOT REGISTERED - kept for reference, original was disabled for desync risk)
---------------------------------------------------------------------

local ERA_POLICIES = {
	[2] = "POLICY_AI_MEDIEVAL", [3] = "POLICY_AI_RENAISSANCE", [4] = "POLICY_AI_INDUSTRY",
	[5] = "POLICY_AI_MODERN",   [6] = "POLICY_AI_WORLDWAR",    [7] = "POLICY_AI_ATOMIC",
	[8] = "POLICY_AI_INFORMATION",
}

function AIEraBonus(iCounter)
	local policyID = ERA_POLICIES[iCounter] and GameInfoTypes[ERA_POLICIES[iCounter]]
	if policyID == nil then return end
	for id = 0, MAX_MAJOR - 1 do
		local player = Players[id]
		if player ~= nil and player:IsAlive() and not player:IsHuman() and player:GetNumCities() > 1 then
			if not player:HasPolicy(policyID) then player:SetHasPolicy(policyID, true) end
		end
	end
end

---------------------------------------------------------------------
-- AI BONUS WHEN HUMAN EXPANDS
---------------------------------------------------------------------

local CITY_TIERS = {   -- ordered highest -> lowest; first match wins
	{ abs = 36, div = 3,  policy = GameInfoTypes["POLICY_AI_PLAYER_CITIES_30"] },
	{ abs = 30, div = 5,  policy = GameInfoTypes["POLICY_AI_PLAYER_CITIES_20"] },
	{ abs = 22, div = 8,  policy = GameInfoTypes["POLICY_AI_PLAYER_CITIES_10"] },
	{ abs = 12, div = 10, policy = GameInfoTypes["POLICY_AI_PLAYER_CITIES_6"] },
}

--[[ disable free settler 
local function GiveSettlerIfNeeded(player)
	if UNIT_SETTLER == nil or UNITCLASS_SETTLER == nil then return end
	if player:GetUnitClassCount(UNITCLASS_SETTLER) >= 1 or player:GetCurrentEra() > 6 then return end
	local capital = player:GetCapitalCity()
	if capital == nil then return end
	local newUnit = player:InitUnit(UNIT_SETTLER, capital:GetX(), capital:GetY(), AI_SETTLE)
	if newUnit ~= nil then
		GivePromo(newUnit, P.Embark)
		newUnit:JumpToNearestValidPlot()
	end
end
]]--

function AIBonusByPlayer(humanCities, worldCities)
	-- Work out the tier ONCE, not once per AI
	local tierPolicy = nil
	if not (humanCities >= 40 or humanCities >= worldCities / 2) then   -- "unstoppable": no extra help
		for i = 1, #CITY_TIERS do
			local t = CITY_TIERS[i]
			-- tiers whose policy is missing from the DB are skipped (fall through to the next one)
			if t.policy ~= nil and (humanCities >= t.abs or humanCities >= worldCities / t.div) then
				tierPolicy = t.policy
				break
			end
		end
	end
	if tierPolicy == nil then return end   -- nothing to hand out: skip the player loop

	for id = 0, MAX_MAJOR - 1 do   -- fixed ascending order = deterministic
		local player = Players[id]
		if player ~= nil and player:IsAlive() and not player:IsHuman()
			and player:GetCivilizationType() ~= CIV_VENICE then

			--disable free settler
			--GiveSettlerIfNeeded(player)

			if not player:HasPolicy(tierPolicy) and IsBoss(player) then
				player:SetHasPolicy(tierPolicy, true)
			end
		end
	end
end

-- GameEvents.PlayerCityFounded passes (playerID, x, y).
function AIBonusWhenPlayerExpand(playerID, iX, iY)
	if playerID == nil or playerID >= MAX_MAJOR then return end
	local founder = Players[playerID]
	if founder == nil or not founder:IsHuman() then return end

	local humanCities = founder:GetNumCities()
	if humanCities > 1 then
		AIBonusByPlayer(humanCities, Game.GetNumCities())
	end
end
GameEvents.PlayerCityFounded.Add(AIBonusWhenPlayerExpand)

---------------------------------------------------------------------
-- AI UNITS ASSIST: resources + carrier air-wing resupply
---------------------------------------------------------------------

local function GetCarrierAirUnit(player, uType)
	if uType == U_CARRIER then
		return AIR.Zero
	elseif uType == U_NIMITZ then
		local team = Teams[player:GetTeam()]
		if TECH_FUSION ~= nil and team ~= nil and team:IsHasTech(TECH_FUSION) then
			return AIR.Adv
		end
		return AIR.Jet
	elseif uType == U_NUCLEAR then
		if player:GetCivilizationType() == CIV_ENGLAND then return AIR.Harrier end
		return AIR.Jet
	elseif uType == U_SUPER then
		if player:GetCivilizationType() == CIV_ENGLAND then return AIR.HarrierAdv end
		return AIR.Adv
	end
	return nil
end

local function PlayerHasAnyCarrier(player)
	local n = #CARRIER_CLASS_IDS
	if n == 0 then return true end   -- couldn't resolve classes: fall back to scanning
	for i = 1, n do
		if player:GetUnitClassCount(CARRIER_CLASS_IDS[i]) > 0 then return true end
	end
	return false
end

function AIUnitsAssist(playerID)
	if playerID == nil or playerID >= MAX_MAJOR then return end   -- minors / barbarians
	local player = Players[playerID]
	if player == nil or player:IsHuman() or not player:IsAlive() then return end
	if player:GetNumCities() < 1 then return end

	-- Extra resources (AICanBeBoss only evaluated if something is actually needed)
	local needElectricity = ElectricityResID ~= nil and player:GetCurrentEra() >= 5
		and player:GetNumResourceAvailable(ElectricityResID, true) <= 0
	local needManpower = ManPowerResID ~= nil
		and player:GetNumResourceAvailable(ManPowerResID, true) <= 0

	if needElectricity or needManpower then
		if IsBoss(player) then
			if needElectricity then player:ChangeNumResourceTotal(ElectricityResID, 1) end
			if needManpower then player:ChangeNumResourceTotal(ManPowerResID, 1) end
		end
	end

	--[[ RESOURCE_CONSUMER DEP
	if ConsumerResID ~= nil and player:GetNumResourceAvailable(ConsumerResID, true) <= 0 then
		player:ChangeNumResourceTotal(ConsumerResID, 2)
	end
	]]--

	-- Carrier resupply: skip the unit scan entirely when no carrier exists
	if not PlayerHasAnyCarrier(player) then return end

	-- Pass 1: collect (never spawn while iterating the live unit list)
	local types, xs, ys, slots, count = {}, {}, {}, {}, 0
	for unit in player:Units() do
		local uType = unit:GetUnitType()
		if uType == UNIT_MISTRAL or (UNIT_CARRIER_TYPES[uType] and HasPromo(unit, P.Carrier)) then
			if not unit:IsFull() then
				local plot = unit:GetPlot()
				if plot ~= nil and not plot:IsCity() then
					count = count + 1
					types[count] = uType
					xs[count] = plot:GetX()
					ys[count] = plot:GetY()
					-- free cargo slots (nil if the DLL can't tell us)
					if unit.CargoSpace ~= nil and unit.GetCargo ~= nil then
						slots[count] = unit:CargoSpace() - unit:GetCargo()
					end
				end
			end
		end
	end

	-- Pass 2: spawn
	local respectSupply = CONFIG.RespectSupplyForCarrierAir
	for i = 1, count do
		local uType = types[i]
		if uType == UNIT_MISTRAL then
			if UNIT_TIGER ~= nil then
				for _ = 1, math.min(4, slots[i] or 4) do
					if respectSupply and not HasSupplyRoom(player) then break end
					local newUnit = player:InitUnit(UNIT_TIGER, xs[i], ys[i], AI_MISSILE_AIR)
					GivePromo(newUnit, P.WarFury)
				end
			end
		else
			local airType = GetCarrierAirUnit(player, uType)
			if airType ~= nil and not (respectSupply and not HasSupplyRoom(player)) then
				local newUnit = player:InitUnit(airType, xs[i], ys[i], AI_ATTACK_AIR)
				GivePromo(newUnit, P.WarFury)
			end
		end
	end
end
GameEvents.PlayerDoTurn.Add(AIUnitsAssist)

---------------------------------------------------------------------
-- FREE ESCORT UNITS
-- (original globals kept as thin wrappers in case other files call them)
---------------------------------------------------------------------

function AINewUnitSetUp(NewUnit, NewUnitEXP)
	if NewUnit == nil then return end
	NewUnit:SetExperience(NewUnitEXP or 0)
	-- give war fury promotion (ID resolved at load; original crashed if the name was missing)
	GivePromo(NewUnit, P.WarFury)

	-- MUST BE LAST: if no valid plot exists, the DLL removes the unit inside this call,
	-- so the object must not be touched afterwards.
	local domain = NewUnit:GetDomainType()
	if domain == DomainTypes.DOMAIN_LAND or domain == DomainTypes.DOMAIN_SEA then
		NewUnit:JumpToNearestValidPlot()
	end
end

local ESCORT = {
	Air      = { class = "UNITCLASS_TRIPLANE",        exp = 20, ai = AI_DEFENSE_AIR },
	NavalEsc = { class = "UNITCLASS_GALLEASS",        exp = 5,  ai = AI_ATTACK_SEA  },
	NavalHR  = { class = "UNITCLASS_FIRE_SHIP",       exp = 15, ai = AI_ASSAULT_SEA },
	Infantry = { class = "UNITCLASS_SWORDSMAN",       exp = 5,  ai = AI_ATTACK      },
	Mobile   = { class = "UNITCLASS_HORSEMAN",        exp = 10, ai = AI_FAST_ATTACK },
	LandHR   = { class = "UNITCLASS_MEDIEVAL_CHARIOT", exp = 25, ai = AI_FAST_ATTACK },
}

local function ResolveEscortType(player, className)
	if type(GetCivSpecificUnit) ~= "function" or type(GetUpgradeUnit) ~= "function" then return nil end

	local sUnitType = GetCivSpecificUnit(player, className)
	if sUnitType == nil then return nil end

	local guard = 0   -- protects against a cyclic upgrade chain
	local sUpgrade = GetUpgradeUnit(player, sUnitType)
	while sUpgrade ~= nil and guard < 20 do
		sUnitType = sUpgrade
		sUpgrade = GetUpgradeUnit(player, sUnitType)
		guard = guard + 1
	end
	return GameInfoTypes[sUnitType]
end

local function SpawnEscort(unitX, unitY, player, key)
	if unitX == nil or unitY == nil or player == nil then return end
	if Map.GetPlot(unitX, unitY) == nil then return end

	-- Supply gate: no free units for an AI that is at/over its supply limit.
	-- Re-checked on EVERY spawn because each spawned escort consumes supply.
	if not HasSupplyRoom(player) then return end

	local cap = CONFIG.MaxMilitaryForFreeEscorts
	if cap ~= nil and player:GetNumMilitaryUnits() >= cap then return end

	local spec = ESCORT[key]
	if spec == nil then return end
	local typeID = ResolveEscortType(player, spec.class)
	if typeID == nil then return end
	if not player:IsHuman() and not IsUnderAICap(player, typeID) then return end

	local newUnit = player:InitUnit(typeID, unitX, unitY, spec.ai)
	AINewUnitSetUp(newUnit, player:GetCurrentEra() * spec.exp)
end

function AIForceBuildAirEscortUnits(x, y, player)   SpawnEscort(x, y, player, "Air")      end
function AIForceBuildNavalEscortUnits(x, y, player) SpawnEscort(x, y, player, "NavalEsc") end
function AIForceBuildNavalHRUnits(x, y, player)     SpawnEscort(x, y, player, "NavalHR")  end
function AIForceBuildInfantryUnits(x, y, player)    SpawnEscort(x, y, player, "Infantry") end
function AIForceBuildMobileUnits(x, y, player)      SpawnEscort(x, y, player, "Mobile")   end
function AIForceBuildLandHRUnits(x, y, player)      SpawnEscort(x, y, player, "LandHR")   end

---------------------------------------------------------------------
-- UNIT-COUNT HELPERS
---------------------------------------------------------------------

-- Original passed a class *name* string to GetUnitClassCount (which needs an ID) and
-- crashed on nil unit info. Fixed.
function UnitIsOutofDate(player, unit)
	if player == nil or unit == nil then return false end
	local info = GameInfo.Units[unit:GetUnitType()]
	if info == nil then return false end
	local sNewUnitClass = info.GoodyHutUpgradeUnitClass
	if sNewUnitClass == nil then return false end
	local classID = GameInfoTypes[sNewUnitClass]
	return classID ~= nil and player:GetUnitClassCount(classID) >= 1
end

function AIHasTooManySameUnits(player, ThisUnitClass)
	if player == nil or ThisUnitClass == nil then return false end
	local ratio = math.max(player:GetNumMilitaryUnits() * 0.2, 3)
	-- cheapest test first; result is identical to the original OR chain
	if player:GetUnitClassCount(ThisUnitClass) >= ratio then return true end
	return IsBoss(player) or AtWarWithHuman(player)
end

-- Supply check FIRST (cheap, and lets us skip the AICanBeBoss / war checks entirely
-- when the AI couldn't receive an escort anyway).
local function WantsEscorts(player, unitClass)
	if not HasSupplyRoom(player) then return false end
	return AIHasTooManySameUnits(player, unitClass)
end

---------------------------------------------------------------------
-- AI PROMOTIONS + ESCORTS ON CITY TRAIN
---------------------------------------------------------------------

local function SpawnGroundEscorts(x, y, player)
	SpawnEscort(x, y, player, "Infantry")
	SpawnEscort(x, y, player, "Mobile")
	SpawnEscort(x, y, player, "LandHR")
end

-- Bombers / air attackers: air escort + (naval set if coastal, else ground set)
local function SpawnStrikeEscorts(x, y, player, iCity)
	SpawnEscort(x, y, player, "Air")
	local city = player:GetCityByID(iCity)
	if city ~= nil and city:IsCoastal() then
		SpawnEscort(x, y, player, "NavalEsc")
		SpawnEscort(x, y, player, "NavalHR")
	else
		SpawnGroundEscorts(x, y, player)
	end
end

function AIPromotion(iPlayer, iCity, iUnit, bGold, bFaith)
	if iUnit == nil or iPlayer == nil or iPlayer >= MAX_MAJOR then return end
	-- Everything below is the difficulty bonus; bail out before any object lookups.
	-- (If you re-enable the worker/siege cleanup block, move this check below it.)
	if handicap < CONFIG.MinHandicapForPromotions then return end

	local player = Players[iPlayer]
	if player == nil or player:IsHuman() then return end

	local aiCityCount = player:GetNumCities()
	if aiCityCount < 1 then return end

	local era = player:GetCurrentEra()
	if era <= 1 then return end
	if ManPowerResID == nil or player:GetNumResourceAvailable(ManPowerResID, true) <= 0 then return end

	local unit = player:GetUnitByID(iUnit)
	if unit == nil then return end

	local x, y = unit:GetX(), unit:GetY()
	if x == nil or y == nil then return end

	local unitClass = unit:GetUnitClassType()

	--[[ DISABLE: WORKERS DISABLED IN CODE (would need to run before the handicap/era gates above)
	if unit:GetUnitType() == UNIT_WORKER then
		local n = player:GetUnitClassCount(unitClass)
		if n > aiCityCount or n > 20 then
			KillUnit(unit)
			return
		end
	end

	if HasPromo(unit, P.CitySiege) and not AtWarWithHuman(player) then
		if player:GetUnitClassCount(unitClass) > aiCityCount then
			KillUnit(unit)
			return
		end
	end
	]]--

	-- First matching branch wins (same order as the original if/elseif chain)
	if HasPromo(unit, P.Bomber) then
		GivePromos(unit, LIST.Bomber)
		if WantsEscorts(player, unitClass) then SpawnStrikeEscorts(x, y, player, iCity) end

	elseif HasPromo(unit, P.AirAttack) then
		GivePromos(unit, LIST.AirAttack)
		if WantsEscorts(player, unitClass) then SpawnStrikeEscorts(x, y, player, iCity) end

	elseif HasPromo(unit, P.CapitalShip) then
		GivePromos(unit, LIST.CapitalShip)
		if WantsEscorts(player, unitClass) then
			SpawnEscort(x, y, player, "NavalEsc")
			SpawnEscort(x, y, player, "NavalHR")
			SpawnEscort(x, y, player, "Infantry")
			SpawnEscort(x, y, player, "Mobile")
		end

	elseif HasPromo(unit, P.Carrier) then
		if WantsEscorts(player, unitClass) then
			SpawnEscort(x, y, player, "NavalEsc")
			SpawnEscort(x, y, player, "NavalHR")
			SpawnEscort(x, y, player, "Air")
			SpawnEscort(x, y, player, "Infantry")
			SpawnEscort(x, y, player, "Mobile")
		end

	elseif HasPromo(unit, P.SSBN) then
		if WantsEscorts(player, unitClass) then
			SpawnEscort(x, y, player, "NavalEsc")
			SpawnEscort(x, y, player, "NavalHR")
			SpawnEscort(x, y, player, "Air")
		end

	elseif HasPromo(unit, P.NavalRanged) then
		GivePromos(unit, LIST.NavalRanged)
		if WantsEscorts(player, unitClass) then
			SpawnEscort(x, y, player, "NavalEsc")
			SpawnEscort(x, y, player, "NavalHR")
		end
		if era > 4 then GivePromos(unit, LIST.NavalRangedLate) end

	elseif HasPromo(unit, P.LandAOE) then
		GivePromos(unit, LIST.LandAOE)
		RemovePromo(unit, P.SetUp)
		if WantsEscorts(player, unitClass) then SpawnGroundEscorts(x, y, player) end

	elseif HasPromo(unit, P.HitandRun) then   -- era > 1 already guaranteed above
		GivePromos(unit, LIST.HitandRun)
		if era > 5 then
			RemovePromo(unit, P.AIHitandRun)
			GivePromo(unit, P.AIRange)
		end

	elseif HasPromo(unit, P.Heli) then
		GivePromos(unit, LIST.Heli)
		if WantsEscorts(player, unitClass) then
			SpawnEscort(x, y, player, "Infantry")
			SpawnEscort(x, y, player, "Mobile")
		end

	elseif HasPromo(unit, P.CitySiege) then
		GivePromos(unit, LIST.CitySiege)
		RemovePromo(unit, P.SetUp)
		if era > 3 then GivePromos(unit, LIST.CitySiegeLate) end
		if WantsEscorts(player, unitClass) then
			SpawnEscort(x, y, player, "Infantry")
			SpawnEscort(x, y, player, "LandHR")
		end

	else
		local isRanged = HasPromo(unit, P.Ranged)
		local isNavalHR = HasPromo(unit, P.NavalHR)
		local isSub = HasPromo(unit, P.Sub)
		if isRanged or isNavalHR or isSub then
			GivePromos(unit, LIST.Barrage)
			if era > 4 then GivePromos(unit, LIST.BarrageLate) end
			if WantsEscorts(player, unitClass) then
				if isRanged then
					SpawnEscort(x, y, player, "Infantry")
				else
					SpawnEscort(x, y, player, "NavalEsc")
				end
			end
		end
	end
end

---------------------------------------------------------------------
-- MINOR CIVS: keep unit counts low
---------------------------------------------------------------------

function MinorNoCombatUnits(iPlayer, iCity, iUnit, bGold, bFaith)
	if iUnit == nil then return end
	local player = Players[iPlayer]
	if player == nil or not player:IsMinorCiv() then return end
	if player:GetNumCities() < 1 then return end

	local unit = player:GetUnitByID(iUnit)
	if unit == nil then return end

	if UNITCLASS_WORKER ~= nil and unit:GetUnitClassType() == UNITCLASS_WORKER
		and player:GetUnitClassCount(UNITCLASS_WORKER) > 1 then
		KillUnit(unit)
		return
	end
	if unit:IsCombatUnit() and player:GetNumMilitaryUnits() > 3 then
		KillUnit(unit)
	end
end

---------------------------------------------------------------------
-- AI UNIT CAPS (CityCanTrain) - rules are built near the top of the file
---------------------------------------------------------------------

local function AICanTrainCappedUnit(playerID, cityID, unitID)
	if CAP_RULE_BY_UNIT[unitID] == nil then return true end

	local player = Players[playerID]
	if player == nil or player:IsHuman() then return true end

	return IsUnderAICap(player, unitID)
end
GameEvents.CityCanTrain.Add(AICanTrainCappedUnit)

-- ONE CityTrained listener instead of two. The handicap gate is applied here so that on
-- low difficulties AI-trained units cost nothing beyond this comparison.
local function OnCityTrained(iPlayer, iCity, iUnit, bGold, bFaith)
	if iPlayer == nil then return end
	if iPlayer < MAX_MAJOR then
		if handicap >= CONFIG.MinHandicapForPromotions then
			AIPromotion(iPlayer, iCity, iUnit, bGold, bFaith)
		end
	else
		MinorNoCombatUnits(iPlayer, iCity, iUnit, bGold, bFaith)
	end
end
GameEvents.CityTrained.Add(OnCityTrained)

--print("New Handicap Check Pass!")