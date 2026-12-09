-- NewUnitsRules (hardened / multiplayer-safe)
--------------------------------------------------------------
--  * Full carriers still upgrade old aircraft (the "is full" test only blocks NEW aircraft)
--  * Only aircraft actually loaded on the carrier being serviced are touched
--  * Newer loadouts also upgrade leftover aircraft from older tiers
--  * Nimitz tech upgrade follows the same loadout table as the turn restock,
--    and waits if the carrier is docked in a city
--  * Units are processed in unit-ID order
--  * Errors are caught per unit, so one failure doesn't stop the rest of the turn
--  * No Game.GetActivePlayer(), no random numbers, no pairs() iteration,
--    no kill/spawn while iterating, no unbounded loops
--------------------------------------------------------------

include( "UtilityFunctions.lua" )  -- expected to provide AICanBeBoss

local DEBUG = false
local function dprint(...)
	if DEBUG then print(...) end
end

-- Gameplay switches
local RESTOCK_REQUIRES_BORDERS = true   -- aircraft carriers only restock/upgrade inside own borders
local MISTRAL_REQUIRES_BORDERS = false  -- set true to apply the same rule to the Mistral
local MISTRAL_MAX_SPAWNS       = 16     -- hard cap per Mistral per turn

local MAX_MAJOR = GameDefines.MAX_MAJOR_CIVS
local Players, Teams, GameInfoTypes = Players, Teams, GameInfoTypes

----------------------------------------------------------------------
-- Error handling
----------------------------------------------------------------------

-- Runs fn and logs any Lua error. (Cannot catch crashes inside the game DLL.)
local function Safe(label, fn, ...)
	local ok, result = pcall(fn, ...)
	if not ok then
		print("NewUnitsRules ERROR in " .. label .. ": " .. tostring(result))
		return nil
	end
	return result
end

----------------------------------------------------------------------
-- Cached IDs
----------------------------------------------------------------------

local function TypeID(name)
	local id = GameInfoTypes[name]
	if not id then
		print("NewUnitsRules: missing type " .. name)
	end
	return id
end

local function ResolveIDs(names)
	local out = {}
	for i = 1, #names do
		local id = TypeID(names[i])
		if id then out[#out + 1] = id end
	end
	return out
end

local function ResolvePairs(namePairs)
	local out = {}
	for i = 1, #namePairs do
		local f, t = TypeID(namePairs[i][1]), TypeID(namePairs[i][2])
		if f and t then out[#out + 1] = { f, t } end
	end
	return out
end

local PROMO_CARRIER_UNIT    = TypeID("PROMOTION_CARRIER_UNIT")
local PROMO_CARRIER_FIGHTER = TypeID("PROMOTION_CARRIER_FIGHTER")
local PROMO_SETUP           = TypeID("PROMOTION_MUST_SET_UP")
local PROMO_FORMATION_1     = TypeID("PROMOTION_FORMATION_1")
local PROMO_FORMATION_2     = TypeID("PROMOTION_FORMATION_2")
local PROMO_AMBUSH_1        = TypeID("PROMOTION_AMBUSH_1")
local PROMO_AMBUSH_2        = TypeID("PROMOTION_AMBUSH_2")

local POLICY_AI_ATWAR_BONUS = TypeID("POLICY_AI_ATWAR_BONUS")
local TECH_NUCLEAR_FUSION   = TypeID("TECH_NUCLEAR_FUSION")

-- Civs and civ-specific units may legitimately be absent, so these stay quiet
local CIV_ENGLAND = GameInfoTypes.CIVILIZATION_ENGLAND
local CIV_FRANCE  = GameInfoTypes.CIVILIZATION_FRANCE

local UNIT_ANTI_TANK_GUN = TypeID("UNIT_ANTI_TANK_GUN")
local UNIT_HOWITZER      = TypeID("UNIT_HOWITZER")
local UNIT_MISTRAL       = GameInfoTypes.UNIT_FRANCE_MISTRAL
local UNIT_TIGER         = GameInfoTypes.UNIT_FRANCE_EUROCOPTER_TIGER

-- A missing unit only disables the loadouts that need it
local U = {
	CARRIER         = TypeID("UNIT_CARRIER"),
	NUCLEAR_CARRIER = TypeID("UNIT_NUCLEAR_CARRIER"),
	SUPER_CARRIER   = TypeID("UNIT_SUPER_CARRIER"),
	NIMITZ          = TypeID("UNIT_AMERICAN_NIMITZ"),
	ZERO            = TypeID("UNIT_JAPANESE_ZERO"),
	JET             = TypeID("UNIT_CARRIER_FIGHTER_JET"),
	ADV             = TypeID("UNIT_CARRIER_FIGHTER_ADV"),
	HARRIER         = TypeID("UNIT_CARRIER_FIGHTER_ENGLISH_HARRIER"),
	HARRIER_ADV     = TypeID("UNIT_CARRIER_FIGHTER_ENGLISH_HARRIER_ADV"),
}

-- UnitAI enums live in the UnitAITypes table; a bare UNITAI_* global may be nil
local AI_ATTACK_AIR  = (UnitAITypes and UnitAITypes.UNITAI_ATTACK_AIR)  or UNITAI_ATTACK_AIR
local AI_MISSILE_AIR = (UnitAITypes and UnitAITypes.UNITAI_MISSILE_AIR) or UNITAI_MISSILE_AIR

local TEMP_PROMOS = ResolveIDs{
	"PROMOTION_RAPID_MARCH",
	"PROMOTION_MARKED_TARGET",
	"PROMOTION_TRAGET_CLEARSHOOT_3",   -- (sic) spelling matches the database
	"PROMOTION_LEGION_GROUP",
	"PROMOTION_BLACKBIRD_RECON",
}

local DEBUFF_TRIGGER = ResolveIDs{
	"PROMOTION_PENETRATION_1",
	"PROMOTION_MOVEMENT_LOST_1",
	"PROMOTION_MORAL_WEAKEN_1",
	"PROMOTION_LOSE_SUPPLY",
}
local DEBUFF_ALL = ResolveIDs{
	"PROMOTION_PENETRATION_1", "PROMOTION_PENETRATION_2",
	"PROMOTION_MOVEMENT_LOST_1", "PROMOTION_MOVEMENT_LOST_2",
	"PROMOTION_MORAL_WEAKEN_1", "PROMOTION_MORAL_WEAKEN_2",
	"PROMOTION_LOSE_SUPPLY",
}

local CARRIER_PROMO_MAP = ResolvePairs{
	{ "PROMOTION_CARRIER_FIGHTER_ANTI_AIR_1", "PROMOTION_CARRIER_FIGHTER_AIRFIGHT_1" },
	{ "PROMOTION_CARRIER_FIGHTER_ANTI_AIR_2", "PROMOTION_CARRIER_FIGHTER_AIRFIGHT_2" },
	{ "PROMOTION_CARRIER_FIGHTER_ATTACK_1",   "PROMOTION_CARRIER_FIGHTER_ATTACK_1" },
	{ "PROMOTION_CARRIER_FIGHTER_ATTACK_2",   "PROMOTION_CARRIER_FIGHTER_ATTACK_2" },
	{ "PROMOTION_CARRIER_FIGHTER_SIEGE_1",    "PROMOTION_CARRIER_FIGHTER_SIEGE_1" },
	{ "PROMOTION_CARRIER_FIGHTER_SIEGE_2",    "PROMOTION_CARRIER_FIGHTER_SIEGE_2" },
	{ "PROMOTION_CARRIER_SUPPLY_2",           "PROMOTION_CARRIER_SUPPLY_2" },
	{ "PROMOTION_CARRIER_FIGHTER_SORTIE",     "PROMOTION_CARRIER_FIGHTER_SORTIE" },
}

local AAS_PROMO_MAP = ResolvePairs{
	{ "PROMOTION_SUNDER_1",            "PROMOTION_SUNDER_1" },
	{ "PROMOTION_SUNDER_2",            "PROMOTION_SUNDER_2" },
	{ "PROMOTION_SUNDER_3",            "PROMOTION_SUNDER_3" },
	{ "PROMOTION_COLLATERAL_DAMAGE_1", "PROMOTION_COLLATERAL_DAMAGE_1" },
	{ "PROMOTION_COLLATERAL_DAMAGE_2", "PROMOTION_COLLATERAL_DAMAGE_2" },
	{ "PROMOTION_COLLATERAL_DAMAGE_3", "PROMOTION_COLLATERAL_DAMAGE_3" },
	{ "PROMOTION_LOGISTICS",           "PROMOTION_LOGISTICS" },
}

----------------------------------------------------------------------
-- Helpers
----------------------------------------------------------------------

local function IsAtWar(a, b)
	local team = Teams[a:GetTeam()]
	return team ~= nil and team:IsAtWar(b:GetTeam())
end

local function HasAny(unit, ids)
	for i = 1, #ids do
		if unit:IsHasPromotion(ids[i]) then return true end
	end
	return false
end

local function ClearPromos(unit, ids)
	for i = 1, #ids do
		if unit:IsHasPromotion(ids[i]) then
			unit:SetHasPromotion(ids[i], false)
		end
	end
end

local function SwapPromo(unit, fromID, toID)
	if fromID and toID and unit:IsHasPromotion(fromID) then
		unit:SetHasPromotion(fromID, false)
		unit:SetHasPromotion(toID, true)
	end
end

-- Build a lookup set, skipping missing (nil) IDs
local function MakeSet(...)
	local set = {}
	for i = 1, select("#", ...) do
		local id = select(i, ...)
		if id then set[id] = true end
	end
	return set
end

local function IsPendingDeath(unit)
	return unit.IsDelayedDeath ~= nil and unit:IsDelayedDeath()
end

-- True only if "unit" is loaded on this particular carrier
local function IsAboard(unit, carrier)
	if not unit:IsCargo() or unit:GetOwner() ~= carrier:GetOwner() then
		return false
	end
	if unit.GetTransportUnit == nil then return true end  -- fallback if not exposed
	local transport = unit:GetTransportUnit()
	return transport ~= nil
		and transport:GetID() == carrier:GetID()
		and transport:GetOwner() == carrier:GetOwner()
end

-- Sorted unit IDs of the carrier's cargo (optionally filtered by unit type)
local function CargoIDs(carrier, plot, typeSet)
	local ids = {}
	for i = 0, plot:GetNumUnits() - 1 do
		local u = plot:GetUnit(i)
		if u and not IsPendingDeath(u) and IsAboard(u, carrier)
		   and (not typeSet or typeSet[u:GetUnitType()]) then
			ids[#ids + 1] = u:GetID()
		end
	end
	table.sort(ids)
	return ids
end

local function RemoveUnit(unit)
	unit:Kill(false, -1)  -- immediate, so the cargo slot is freed right away
end

-- Spawn an aircraft onto the carrier. Returns nil (and removes it) if it didn't load.
local function SpawnAboard(player, unitTypeID, carrier, plot, aiType)
	local u = player:InitUnit(unitTypeID, plot:GetX(), plot:GetY(), aiType)
	if not u then return nil end
	if not IsAboard(u, carrier) then
		RemoveUnit(u)
		return nil
	end
	u:SetMoves(0)
	return u
end

-- Copy any promotions the carrier has onto its own cargo
local function TransferToCargo(carrier, player, plot, promoMap, requiredCargoPromo)
	if not carrier:HasCargo() then return end

	local active
	for i = 1, #promoMap do
		if carrier:IsHasPromotion(promoMap[i][1]) then
			active = active or {}
			active[#active + 1] = promoMap[i][2]
		end
	end
	if not active then return end

	local ids = CargoIDs(carrier, plot, nil)
	for i = 1, #ids do
		local u = player:GetUnitByID(ids[i])
		if u and (not requiredCargoPromo or u:IsHasPromotion(requiredCargoPromo)) then
			for j = 1, #active do
				if not u:IsHasPromotion(active[j]) then
					u:SetHasPromotion(active[j], true)
				end
			end
		end
	end
end

-- 1:1 replacement of the carrier's outdated aircraft.
-- Skipped in cities, where a replacement may not load back onto the carrier.
local function UpgradeCargo(player, carrier, plot, oldSet, newID)
	if not oldSet or not newID or plot:IsCity() then return end

	local ids = CargoIDs(carrier, plot, oldSet)
	for i = 1, #ids do
		local old = player:GetUnitByID(ids[i])
		if old then
			local oldType = old:GetUnitType()
			RemoveUnit(old)
			if not SpawnAboard(player, newID, carrier, plot, AI_ATTACK_AIR) then
				SpawnAboard(player, oldType, carrier, plot, AI_ATTACK_AIR)  -- put the old type back
				print("NewUnitsRules: replacement aircraft failed to load; upgrade stopped")
				return
			end
		end
	end
end

-- Returns: set of outdated aircraft types, current aircraft type
local function GetLoadout(carrier, player, hasFusion)
	local t = carrier:GetUnitType()
	local english = CIV_ENGLAND ~= nil and player:GetCivilizationType() == CIV_ENGLAND

	if t == U.CARRIER then
		return nil, U.ZERO

	elseif t == U.NUCLEAR_CARRIER then
		if english then
			return MakeSet(U.ZERO), U.HARRIER
		end
		return MakeSet(U.ZERO), U.JET

	elseif t == U.SUPER_CARRIER or t == U.NIMITZ then
		if english then
			return MakeSet(U.ZERO, U.JET, U.HARRIER), U.HARRIER_ADV
		end
		if t == U.SUPER_CARRIER then
			return MakeSet(U.ZERO, U.JET), U.ADV
		end
		if hasFusion == nil then
			local team = Teams[player:GetTeam()]
			hasFusion = TECH_NUCLEAR_FUSION ~= nil and team ~= nil
				and team:IsHasTech(TECH_NUCLEAR_FUSION)
		end
		if hasFusion then
			return MakeSet(U.ZERO, U.JET), U.ADV
		end
		return MakeSet(U.ZERO), U.JET
	end

	return nil, nil
end

local function RestoreCarrierAir(carrier, player, plot)
	local oldSet, newID = GetLoadout(carrier, player)
	if not newID then return end

	UpgradeCargo(player, carrier, plot, oldSet, newID)

	-- At most one new aircraft per turn, and only if there is room
	if not carrier:IsFull() and SpawnAboard(player, newID, carrier, plot, AI_ATTACK_AIR) then
		dprint("Carrier air wing restocked")
	end
end

local function RestoreMistral(carrier, player, plot)
	if not UNIT_TIGER then return end
	for _ = 1, MISTRAL_MAX_SPAWNS do
		if carrier:IsFull() then break end
		if not SpawnAboard(player, UNIT_TIGER, carrier, plot, AI_MISSILE_AIR) then break end
	end
end

local function ServiceCarrier(carrierID, player)
	local unit = player:GetUnitByID(carrierID)
	if not unit or IsPendingDeath(unit) then return end
	local plot = unit:GetPlot()
	if not plot then return end

	local isAirCarrier = PROMO_CARRIER_UNIT ~= nil and unit:IsHasPromotion(PROMO_CARRIER_UNIT)
	local isMistral    = UNIT_MISTRAL ~= nil and unit:GetUnitType() == UNIT_MISTRAL

	-- Promotions first (aircraft added this turn pick them up next turn)
	-- If the fighter marker promotion is missing, don't apply fighter promos to all cargo
	if isAirCarrier and PROMO_CARRIER_FIGHTER then
		TransferToCargo(unit, player, plot, CARRIER_PROMO_MAP, PROMO_CARRIER_FIGHTER)
	end
	if isMistral then
		TransferToCargo(unit, player, plot, AAS_PROMO_MAP, nil)
	end

	-- Restock and upgrade only at sea
	if plot:IsCity() then return end
	local inBorders = plot:GetOwner() == player:GetID()

	if isAirCarrier and (inBorders or not RESTOCK_REQUIRES_BORDERS) then
		RestoreCarrierAir(unit, player, plot)
	end
	if isMistral and (inBorders or not MISTRAL_REQUIRES_BORDERS) then
		RestoreMistral(unit, player, plot)
	end
end

----------------------------------------------------------------------
-- Human turn: unit cleanups + carrier service
----------------------------------------------------------------------

-- Returns true if the unit is a carrier that needs servicing
local function CleanUpUnit(unit, isFrance)
	local uType = unit:GetUnitType()

	if uType == UNIT_ANTI_TANK_GUN then
		SwapPromo(unit, PROMO_FORMATION_1, PROMO_AMBUSH_1)
		SwapPromo(unit, PROMO_FORMATION_2, PROMO_AMBUSH_2)

	elseif uType == UNIT_HOWITZER and isFrance and PROMO_SETUP then
		if unit:IsHasPromotion(PROMO_SETUP) then
			unit:SetHasPromotion(PROMO_SETUP, false)
		end
	end

	ClearPromos(unit, TEMP_PROMOS)

	-- Debuffs clear once fully healed (damage check is the cheaper test, do it first)
	if unit:GetDamage() == 0 and HasAny(unit, DEBUFF_TRIGGER) then
		ClearPromos(unit, DEBUFF_ALL)
	end

	return (PROMO_CARRIER_UNIT ~= nil and unit:IsHasPromotion(PROMO_CARRIER_UNIT))
		or (UNIT_MISTRAL ~= nil and uType == UNIT_MISTRAL)
end

local function HumanTurn(player)
	local isFrance = CIV_FRANCE ~= nil and player:GetCivilizationType() == CIV_FRANCE
	local carrierIDs = {}

	for unit in player:Units() do
		if Safe("unit cleanup", CleanUpUnit, unit, isFrance) then
			carrierIDs[#carrierIDs + 1] = unit:GetID()
		end
	end

	-- Service carriers AFTER the loop so spawns don't happen mid-iteration
	table.sort(carrierIDs)
	for i = 1, #carrierIDs do
		Safe("carrier service", ServiceCarrier, carrierIDs[i], player)
	end
end

----------------------------------------------------------------------
-- AI turn: war bonus when at war with ANY human
----------------------------------------------------------------------

local function AtWarWithAnyHuman(ai)
	for i = 0, MAX_MAJOR - 1 do
		local p = Players[i]
		if p and p:IsHuman() and p:IsAlive() and IsAtWar(p, ai) then
			return true
		end
	end
	return false
end

local function AITurn(ai)
	if not POLICY_AI_ATWAR_BONUS then return end

	local hasBonus = ai:HasPolicy(POLICY_AI_ATWAR_BONUS)

	if AtWarWithAnyHuman(ai) then
		if not hasBonus and type(AICanBeBoss) == "function" then
			local capital = ai:GetCapitalCity()
			if capital and capital:GetPopulation() > 9 and AICanBeBoss(ai) then
				ai:SetHasPolicy(POLICY_AI_ATWAR_BONUS, true)
				dprint("AI war bonus granted")
			end
		end
	elseif hasBonus then
		ai:SetHasPolicy(POLICY_AI_ATWAR_BONUS, false)
		dprint("AI war bonus removed")
	end
end

----------------------------------------------------------------------
-- Event handlers
----------------------------------------------------------------------

local function NewUnitCreationRules(playerID)
	local player = Players[playerID]
	if not player or not player:IsAlive() or player:IsBarbarian() or player:IsMinorCiv() then
		return
	end
	if player:GetNumCities() < 1 then
		return
	end

	if player:IsHuman() then
		HumanTurn(player)
	else
		AITurn(player)
	end
end
GameEvents.PlayerDoTurn.Add(function(playerID)
	Safe("PlayerDoTurn", NewUnitCreationRules, playerID)
end)

-- Nimitz aircraft upgrade immediately when Nuclear Fusion is researched.
-- (1:1 swap of existing aircraft, not a restock, so no border requirement.)
-- A Nimitz docked in a city is upgraded later by the turn service.
local function UpgradeNimitz(unitID, player)
	local unit = player:GetUnitByID(unitID)
	local plot = unit and unit:GetPlot()
	if not plot then return end
	local oldSet, newID = GetLoadout(unit, player, true)
	UpgradeCargo(player, unit, plot, oldSet, newID)
end

local function NimitzBugFix(teamID, techID, bAdopted)
	if not bAdopted or not TECH_NUCLEAR_FUSION or techID ~= TECH_NUCLEAR_FUSION then return end
	if not U.NIMITZ then return end

	for i = 0, MAX_MAJOR - 1 do
		local player = Players[i]
		if player and player:IsHuman() and player:IsAlive() and player:GetTeam() == teamID then
			local nimitzIDs = {}
			for unit in player:Units() do
				if unit:GetUnitType() == U.NIMITZ then
					nimitzIDs[#nimitzIDs + 1] = unit:GetID()
				end
			end
			table.sort(nimitzIDs)
			for j = 1, #nimitzIDs do
				Safe("Nimitz upgrade", UpgradeNimitz, nimitzIDs[j], player)
			end
		end
	end
end
GameEvents.TeamSetHasTech.Add(function(teamID, techID, bAdopted)
	Safe("TeamSetHasTech", NimitzBugFix, teamID, techID, bAdopted)
end)

print("NewUnitRules Check success!")