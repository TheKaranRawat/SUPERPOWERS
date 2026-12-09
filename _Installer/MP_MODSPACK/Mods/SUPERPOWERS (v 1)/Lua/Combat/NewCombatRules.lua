-- New Combat Rules (hardened, MP-safe)
--
-- Design notes
--  * Everything here runs inside GameEvents.CombatEnded, i.e. game-core code that every
--    MP client executes in the same order. So: no math.random, no pairs() over hash
--    tables, no local-UI events, no per-client state. Damage previews use bIncludeRand=false.
--  * IDs are resolved once at load time.
--  * Every rule runs under pcall, so one failing rule can't kill the others, and a Lua
--    error can never abort the whole event. Errors are logged (rate-limited).
--  * Nothing is called on a unit that may have just died; outcomes are computed from
--    numbers first, and units are re-fetched by ID where an earlier rule may have killed them.

pcall(include, "UtilityFunctions.lua")  -- provides AICanBeBoss; a missing file must not abort loading

----------------------------------------------------------------------------
-- Settings
----------------------------------------------------------------------------
local DEBUG                    = false -- print() writes to lua.log (disk I/O); keep off in release
local ENABLE_AI_CITY_CAPTURE   = true  -- AI ranged units may take another AI's weakened city
local SF_CAPTURE_NEEDS_EMPTY   = true  -- Special Forces only capture if no enemy combat unit is in the city
local SF_SABOTAGE_DAMAGE       = 150   -- extra city damage from SP Force 2 on an ungarrisoned city
local AIR_TARGETING_BASE_DMG   = 20    -- attack aircraft damage to every enemy unit in the city
local ERROR_LOG_LIMIT          = 25    -- max error lines written to the log per game session

local function dprint(...)
	if DEBUG then print(...) end
end

----------------------------------------------------------------------------
-- Error handling
----------------------------------------------------------------------------
local errorCount = 0
local function LogError(where, err)
	if errorCount < ERROR_LOG_LIMIT then
		errorCount = errorCount + 1
		print("NewCombatRules ERROR in " .. tostring(where) .. ": " .. tostring(err))
		if errorCount == ERROR_LOG_LIMIT then
			print("NewCombatRules: error limit reached, further errors suppressed")
		end
	end
end

-- Runs fn under pcall. Returns ok, result.
local function SafeRun(where, fn, ...)
	local ok, result = pcall(fn, ...)
	if not ok then LogError(where, result) end
	return ok, result
end

----------------------------------------------------------------------------
-- Cached IDs (resolved once at load, not on every combat)
----------------------------------------------------------------------------
local StgBomberID        = GameInfoTypes["PROMOTION_STRATEGIC_BOMBER"]
local EMPBomberID        = GameInfoTypes["PROMOTION_EMP_ATTACK"]
local NapalmBomb1ID      = GameInfoTypes["PROMOTION_NAPALMBOMB_1"]
local NapalmBomb2ID      = GameInfoTypes["PROMOTION_NAPALMBOMB_2"]
local NapalmBomb3ID      = GameInfoTypes["PROMOTION_NAPALMBOMB_3"]
local AirSiege1ID        = GameInfoTypes["PROMOTION_AIR_SIEGE_1"]
local AirSiege2ID        = GameInfoTypes["PROMOTION_AIR_SIEGE_2"]
local AirSiege3ID        = GameInfoTypes["PROMOTION_AIR_SIEGE_3"]
local AirTarget1ID       = GameInfoTypes["PROMOTION_AIR_TARGETING_1"]
local AirTarget2ID       = GameInfoTypes["PROMOTION_AIR_TARGETING_2"]
local AirTarget3ID       = GameInfoTypes["PROMOTION_AIR_TARGETING_3"]
local CarrierFighterID   = GameInfoTypes["PROMOTION_CARRIER_FIGHTER"]
local AirTargetCarrierID = GameInfoTypes["PROMOTION_CARRIER_FIGHTER_SIEGE_2"]
local SPForce2ID         = GameInfoTypes["PROMOTION_SP_FORCE_2"]
local KnightID           = GameInfoTypes["PROMOTION_KNIGHT_COMBAT"]
local TankID             = GameInfoTypes["PROMOTION_TANK_COMBAT"]
local AntiAirID          = GameInfoTypes["PROMOTION_ANTI_AIR"]
local DestroyerID        = GameInfoTypes["PROMOTION_DESTROYER_COMBAT"]
local CruiserID          = GameInfoTypes["PROMOTION_NAVAL_RANGED_CRUISER"]
local NuclearArtilleryID = GameInfoTypes["PROMOTION_NUCLEAR_ARTILLERY"]
local PillageFreeID      = GameInfoTypes["PROMOTION_CITY_PILLAGE_FREE"]

local BombShelterID      = GameInfoTypes["BUILDING_BOMB_SHELTER"]
local TechComputersID    = GameInfoTypes["TECH_COMPUTERS"]

local UnitBazookaID      = GameInfoTypes["UNIT_BAZOOKA"]
local UnitMirage2000ID   = GameInfoTypes["UNIT_FRANCE_MIRRAGE2000"]
local UnitTempCaptureID  = GameInfoTypes["UNIT_ROMAN_LEGION"]

local CombatFighterID    = GameInfoTypes["UNITCOMBAT_FIGHTER"]
local CombatGunID        = GameInfoTypes["UNITCOMBAT_GUN"]

-- UNITAI_ATTACK is not guaranteed to exist as a bare global; fall back to NO_UNITAI (-1).
local UnitAIAttack = (UnitAITypes and UnitAITypes.UNITAI_ATTACK) or UNITAI_ATTACK or -1

-- Resolve a list of building type names to IDs once. Missing names are skipped
-- instead of crashing the whole script.
local function BuildingIDs(names)
	local ids = {}
	for _, name in ipairs(names) do
		local id = GameInfoTypes[name]
		if id then
			ids[#ids + 1] = id
		else
			print("NewCombatRules: unknown building " .. name)
		end
	end
	return ids
end

-- Priority order = order of destruction (first one found is removed)
local SiegeLv1Buildings = BuildingIDs({
	"BUILDING_MILITARY_BASE", "BUILDING_SHIPYARD", "BUILDING_ARSENAL", "BUILDING_BARRACKS",
})
local SiegeLv2Buildings = BuildingIDs({
	"BUILDING_FUSION_PLANT", "BUILDING_NUCLEAR_PLANT_EXTEND", "BUILDING_NUCLEAR_PLANT",
	"BUILDING_COAL_PLANT_EXTEND", "BUILDING_COAL_PLANT", "BUILDING_WIND_PLANT",
	"BUILDING_HYDRO_PLANT", "BUILDING_OIL_PLANT", "BUILDING_GAS_PLANT", "BUILDING_TIDAL_PLANT",
})
local SiegeLv3Buildings = BuildingIDs({
	"BUILDING_SPACESHIP_FACTORY", "BUILDING_FACTORY",
	"BUILDING_STEEL_MILL", "BUILDING_OIL_REFINERY",
	"BUILDING_MINGING_FACTORY", "BUILDING_INLAND_CANAL", "BUILDING_METAL_FACTORY",
})

----------------------------------------------------------------------------
-- Helpers
----------------------------------------------------------------------------
local function HasPromo(pUnit, iPromo)
	return iPromo ~= nil and pUnit:IsHasPromotion(iPromo)
end

-- Removes the first real (non-free) building found in the list.
local function DestroyFirstBuilding(pCity, idList)
	for i = 1, #idList do
		local id = idList[i]
		if pCity:GetNumRealBuilding(id) > 0 then
			pCity:SetNumRealBuilding(id, 0)
			return true
		end
	end
	return false
end

-- Per-player notification. Unlike Events.GameplayAlertMessage (a local UI event that
-- shows on EVERY client in MP), this only reaches the intended player.
-- Failure to notify must never break gameplay logic, so it is isolated.
local function NotifyImpl(pPlayer, sKey, x, y, ...)
	local text = Locale.ConvertTextKey(sKey, ...)
	pPlayer:AddNotification(NotificationTypes.NOTIFICATION_GENERIC, text, text, x, y)
end

local function Notify(pPlayer, sKey, x, y, ...)
	if pPlayer and pPlayer:IsHuman() then
		local ok, err = pcall(NotifyImpl, pPlayer, sKey, x, y, ...)
		if not ok then LogError("Notify", err) end
	end
end

-- AICanBeBoss comes from UtilityFunctions.lua. If it is missing or errors, answer "true"
-- (= "can be boss"), which makes the capture rule do nothing: the safe default.
local function SafeAICanBeBoss(pPlayer)
	if type(AICanBeBoss) ~= "function" then return true end
	local ok, result = pcall(AICanBeBoss, pPlayer)
	if not ok then
		LogError("AICanBeBoss", result)
		return true
	end
	return result and true or false
end

-- Spawn-and-kill a temporary unit on the city plot (this is how the mod forces a capture).
local function CaptureWithTempUnit(pPlayer, x, y)
	if not UnitTempCaptureID then return false end
	local pTemp = pPlayer:InitUnit(UnitTempCaptureID, x, y, UnitAIAttack)
	if pTemp then pTemp:Kill() end
	return pTemp ~= nil
end

-- True if the plot holds a living combat unit belonging to a team at war with iAttTeam.
local function PlotHasEnemyDefenders(pPlot, iAttTeam)
	local pAttTeam = Teams[iAttTeam]
	for i = pPlot:GetNumUnits() - 1, 0, -1 do
		local u = pPlot:GetUnit(i)
		if u and not u:IsDead() and u:IsCombatUnit() then
			local iTeam = u:GetTeam()
			if iTeam ~= iAttTeam and pAttTeam:IsAtWar(iTeam) then
				return true
			end
		end
	end
	return false
end

----------------------------------------------------------------------------
-- Rule: AI vs AI city capture by ranged attack
----------------------------------------------------------------------------
local function RuleAICityCapture(c)
	local pCity = c.pCity
	if not ENABLE_AI_CITY_CAPTURE or c.pDefUnit or not pCity then return end
	if not c.pAttUnit:IsRanged() then return end
	if pCity:GetOwner() ~= c.iDefPlayer then return end

	-- cheap checks first, AICanBeBoss last (likely the most expensive call)
	if pCity:GetDamage() >= 80
		and c.defFinalDamage < pCity:GetMaxHitPoints()
		and pCity:GetPopulation() < 15
		and not SafeAICanBeBoss(c.pDefPlayer)
	then
		if CaptureWithTempUnit(c.pAttPlayer, c.x, c.y) then
			dprint("AI ranged unit took another AI's city")
		end
	end
end

----------------------------------------------------------------------------
-- Rule: strategic bomber vs city: population loss + building destruction
----------------------------------------------------------------------------
local function RuleStrategicBomber(c)
	local pCity, pAtt = c.pCity, c.pAttUnit
	if c.pDefUnit or not pCity or not HasPromo(pAtt, StgBomberID) then return end

	local cityPop = pCity:GetPopulation()
	if cityPop > 1 then
		-- Count how many napalm/nuclear levels the bomber has
		local levels = 0
		if HasPromo(pAtt, NapalmBomb1ID) then levels = levels + 1 end
		if HasPromo(pAtt, NapalmBomb2ID) then levels = levels + 1 end
		if HasPromo(pAtt, NapalmBomb3ID) or HasPromo(pAtt, NuclearArtilleryID) then
			levels = levels + 1
		end

		if levels > 0 then
			local sheltered = BombShelterID and pCity:IsHasBuilding(BombShelterID)

			-- At least 1 pop lost per level, so small cities aren't immune.
			-- Unsheltered: ~4% (rounded up). Sheltered: ~2% (rounded down, min 1).
			local perLevel
			if sheltered then
				perLevel = math.max(1, math.floor(cityPop / 50))
			else
				perLevel = math.max(1, math.ceil(cityPop / 25))
			end

			-- Never reduce the city below 1 pop
			local loss = math.min(perLevel * levels, cityPop - 1)
			if loss > 0 then
				pCity:ChangePopulation(-loss, true)
				dprint("Bomber pop loss:", cityPop, levels, sheltered, loss)
			end
		end
	end

	if HasPromo(pAtt, AirSiege1ID) then DestroyFirstBuilding(pCity, SiegeLv1Buildings) end
	if HasPromo(pAtt, AirSiege2ID) then DestroyFirstBuilding(pCity, SiegeLv2Buildings) end
	if HasPromo(pAtt, AirSiege3ID) then DestroyFirstBuilding(pCity, SiegeLv3Buildings) end
end

----------------------------------------------------------------------------
-- Rule: attack aircraft damage every ENEMY unit inside the attacked city
-- (original hit every unit not owned by the attacker, including teammates/friends)
----------------------------------------------------------------------------
local function RuleAirTargeting(c)
	local pCity, pAtt, pPlot = c.pCity, c.pAttUnit, c.pPlot
	if not pCity then return end
	if not (HasPromo(pAtt, AirTarget1ID) or HasPromo(pAtt, AirTargetCarrierID)) then return end

	local dmg = AIR_TARGETING_BASE_DMG
	if HasPromo(pAtt, AirTarget2ID) then dmg = dmg + 10 end
	if HasPromo(pAtt, AirTarget3ID) then dmg = dmg + 10 end

	local iAttTeam = c.pAttPlayer:GetTeam()
	local pAttTeam = Teams[iAttTeam]

	-- Iterate backwards with live indexing: units can die (and leave the plot) while we
	-- damage them, and we never hold a stale reference to a deleted unit.
	for i = pPlot:GetNumUnits() - 1, 0, -1 do
		if i < pPlot:GetNumUnits() then
			local pFound = pPlot:GetUnit(i)
			if pFound and not pFound:IsDead() and pFound:GetOwner() ~= c.iAttPlayer then
				local iFoundTeam = pFound:GetTeam()
				if iFoundTeam ~= iAttTeam and pAttTeam:IsAtWar(iFoundTeam) then
					pFound:ChangeDamage(dmg, c.pAttPlayer)
				end
			end
		end
	end
end

----------------------------------------------------------------------------
-- Rule: EMP bomber -> resistance on cities of players that have Computers
----------------------------------------------------------------------------
local function RuleEMP(c)
	if not (c.pCity and HasPromo(c.pAttUnit, EMPBomberID) and TechComputersID) then return end
	local pTeam = Teams[c.pDefPlayer:GetTeam()]
	if pTeam and pTeam:IsHasTech(TechComputersID) then
		c.pCity:ChangeResistanceTurns(1)
	end
end

----------------------------------------------------------------------------
-- Rule: special forces sabotage
----------------------------------------------------------------------------
local function RuleSpecialForcesSabotage(c)
	local pCity = c.pCity
	if not (pCity and HasPromo(c.pAttUnit, SPForce2ID)) then return end

	pCity:ChangeResistanceTurns(1)
	if pCity:GetGarrisonedUnit() == nil then
		-- Add extra damage on top of what the city already has, never exceeding max HP
		local iToAdd = math.min(SF_SABOTAGE_DAMAGE, pCity:GetMaxHitPoints() - pCity:GetDamage())
		if iToAdd > 0 then
			pCity:ChangeDamage(iToAdd)
		end
	end
end

----------------------------------------------------------------------------
-- Rule: heavy knight / tank attacking a city lose all moves
----------------------------------------------------------------------------
local function RuleLoseMoves(c)
	local pAtt = c.pAttUnit
	if c.pCity and (HasPromo(pAtt, KnightID) or HasPromo(pAtt, TankID)) then
		if not HasPromo(pAtt, PillageFreeID) then
			pAtt:SetMoves(0)
		end
	end
end

----------------------------------------------------------------------------
-- Rule: fighter air sweep. Returns false if the attacker died (caller must stop touching it).
----------------------------------------------------------------------------
local function RuleAirSweep(c)
	if not (c.attCombatType == CombatFighterID or c.attUnitType == UnitMirage2000ID) then return true end
	if not c.pDefUnit then return true end

	-- Re-fetch the defender: an earlier rule (air targeting) may have killed it.
	local pDef = c.pDefPlayer:GetUnitByID(c.iDefUnit)
	if not pDef or pDef:IsDead() then return true end

	if not (HasPromo(pDef, AntiAirID) or HasPromo(pDef, DestroyerID) or HasPromo(pDef, CruiserID)) then
		return true
	end

	local pAtt = c.pAttUnit
	local x, y = c.x, c.y

	local myDamage = math.max(0, pAtt:GetRangeCombatDamage(pDef, nil, false))
	local theirDamage
	if pDef:IsRanged() then
		-- original passed the defender as its own target (typo); fixed to the attacker
		theirDamage = math.floor(math.max(0, pDef:GetRangeCombatDamage(pAtt, nil, false)) * 0.5)
	else
		theirDamage = math.floor(myDamage * 0.25)
	end

	-- Decide outcomes from numbers BEFORE applying damage, so we never query a unit that just died.
	local attName = pAtt:GetName()
	local defName = pDef:GetName()
	local attDead = (pAtt:GetDamage() + theirDamage) >= pAtt:GetMaxHitPoints()
	local defDead = (pDef:GetDamage() + myDamage)    >= pDef:GetMaxHitPoints()

	pDef:ChangeDamage(myDamage, c.pAttPlayer)
	pAtt:ChangeDamage(theirDamage, c.pDefPlayer)

	if attDead then
		Notify(c.pAttPlayer, "TXT_KEY_SP_NOTIFICATION_AIRSWEEP_KILLED_BY_ENEMY",      x, y, attName)
		Notify(c.pDefPlayer, "TXT_KEY_SP_NOTIFICATION_AIRSWEEP_KILLED_ENEMY_FIGHTER", x, y, attName)
		return false
	end

	pAtt:ChangeExperience(4)
	Notify(c.pAttPlayer, "TXT_KEY_SP_NOTIFICATION_AIRSWEEP_TO_ENEMY", x, y, tostring(myDamage), defName)

	if defDead then
		Notify(c.pAttPlayer, "TXT_KEY_SP_NOTIFICATION_AIRSWEEP_KILLED_ENEMY_AA",    x, y, defName)
		Notify(c.pDefPlayer, "TXT_KEY_SP_NOTIFICATION_AIRSWEEP_AA_KILLED_BY_ENEMY", x, y, defName)
	else
		pDef:ChangeExperience(2)
		Notify(c.pDefPlayer, "TXT_KEY_SP_NOTIFICATION_AIRSWEEP_BY_ENEMY", x, y, defName, tostring(myDamage))
	end

	dprint("Air Sweep damage dealt/received:", myDamage, theirDamage)
	return true
end

----------------------------------------------------------------------------
-- Rule: carrier-based aircraft pass EXP to their carrier
-- (runs AFTER the air sweep so the sweep's XP is passed on too)
----------------------------------------------------------------------------
local function RuleCarrierExp(c)
	local pAtt = c.pAttUnit
	if not HasPromo(pAtt, CarrierFighterID) then return end
	local exp = pAtt:GetExperience()
	if exp > 0 then
		local pCarrier = pAtt:GetTransportUnit()
		if pCarrier then
			pCarrier:ChangeExperience(exp)
			pAtt:SetExperience(0)
		end
	end
end

----------------------------------------------------------------------------
-- Rule: special forces (GUN) capture a fully-damaged city
----------------------------------------------------------------------------
local function RuleSpecialForcesCapture(c)
	local pCity = c.pCity
	if not pCity or CombatGunID == nil or c.attCombatType ~= CombatGunID then return end
	if pCity:GetOwner() == c.iAttPlayer then return end -- already ours (e.g. captured by the engine)
	if pCity:GetDamage() < pCity:GetMaxHitPoints() then return end
	if SF_CAPTURE_NEEDS_EMPTY and PlotHasEnemyDefenders(c.pPlot, c.pAttPlayer:GetTeam()) then return end

	if CaptureWithTempUnit(c.pAttPlayer, c.x, c.y) then
		c.pAttUnit:SetXY(c.x, c.y)
		dprint("Special Forces took the city")
	end
end

----------------------------------------------------------------------------
-- Rule: ranged fire on a nearly-dead city kills population
----------------------------------------------------------------------------
local function RuleCityPopLoss(c)
	local pCity, pAtt = c.pCity, c.pAttUnit
	if not pCity or c.attCombatType == CombatFighterID or not pAtt:IsRanged() then return end

	-- The city may have just changed hands (special forces / engine capture). Only punish
	-- the player we actually attacked.
	if pCity:GetOwner() ~= c.iDefPlayer then return end

	local iMaxHP = pCity:GetMaxHitPoints()
	if pCity:GetDamage() >= iMaxHP - 1 and c.defFinalDamage < iMaxHP then
		local cityPop = pCity:GetPopulation()
		if cityPop > 1 then
			pCity:SetPopulation(cityPop - 1, true)

			if c.pDefPlayer:IsHuman() then
				local text    = Locale.ConvertTextKey("TXT_KEY_SP_NOTIFICATION_CITY_POPULATION_LOST_BY_RANGEDFIRE", pAtt:GetName(), pCity:GetName())
				local heading = Locale.ConvertTextKey("TXT_KEY_SP_NOTIFICATION_CITY_POPULATION_LOST_BY_RANGEDFIRE_SHORT")
				c.pDefPlayer:AddNotification(NotificationTypes.NOTIFICATION_STARVING, text, heading, c.x, c.y)
			end
		end
	end
end

----------------------------------------------------------------------------
-- Rule: one-shot launcher kills itself. Runs for EVERY attacker type of player
-- (including AI-vs-AI and barbarians, which the original skipped), and always LAST.
----------------------------------------------------------------------------
local function RuleOneShot(c)
	if UnitBazookaID and c.attUnitType == UnitBazookaID then
		c.pAttUnit:ChangeDamage(100)
	end
end

----------------------------------------------------------------------------
-- Main combat handler
----------------------------------------------------------------------------
local function ProcessCombat(iAttackingPlayer, iAttackingUnit, attackerDamage, attackerFinalDamage, attackerMaxHP, iDefendingPlayer, iDefendingUnit, defenderDamage, defenderFinalDamage, defenderMaxHP, iInterceptingPlayer, iInterceptingUnit, interceptorDamage, plotX, plotY)

	-- Cheap validation first (city attackers / nukes give -1 IDs -> nil lookups -> early out)
	local pAttackingPlayer = Players[iAttackingPlayer]
	if not pAttackingPlayer then return end

	local pDefendingPlayer = Players[iDefendingPlayer]
	if not pDefendingPlayer then return end

	local pAttackingUnit = pAttackingPlayer:GetUnitByID(iAttackingUnit)
	if not pAttackingUnit or pAttackingUnit:IsDead() then return end -- attacker died: no effects

	local pDefendedPlot = Map.GetPlot(plotX, plotY)
	if not pDefendedPlot then return end

	local c = {
		pAttPlayer      = pAttackingPlayer,
		pDefPlayer      = pDefendingPlayer,
		pAttUnit        = pAttackingUnit,
		pDefUnit        = pDefendingPlayer:GetUnitByID(iDefendingUnit), -- nil when a city was attacked
		pPlot           = pDefendedPlot,
		pCity           = pDefendedPlot:GetPlotCity(),                  -- nil if no city on plot
		iAttPlayer      = iAttackingPlayer,
		iDefPlayer      = iDefendingPlayer,
		iDefUnit        = iDefendingUnit,
		x               = plotX,
		y               = plotY,
		defFinalDamage  = defenderFinalDamage or 0,
		attUnitType     = pAttackingUnit:GetUnitType(),
		attCombatType   = pAttackingUnit:GetUnitCombatType(),
	}

	----------------------------------------------------------------------
	-- AI vs AI: only the capture rule applies (+ the one-shot self-destruct)
	----------------------------------------------------------------------
	if not pAttackingPlayer:IsHuman() and not pDefendingPlayer:IsHuman() then
		SafeRun("AICityCapture", RuleAICityCapture, c)
		SafeRun("OneShot", RuleOneShot, c)
		return
	end

	-- Nothing else applies to barbarians (but a barbarian one-shot launcher must still die)
	if pAttackingPlayer:IsBarbarian() then
		SafeRun("OneShot", RuleOneShot, c)
		return
	end

	SafeRun("StrategicBomber",  RuleStrategicBomber,       c)
	SafeRun("AirTargeting",     RuleAirTargeting,          c)
	SafeRun("EMP",              RuleEMP,                   c)
	SafeRun("SFSabotage",       RuleSpecialForcesSabotage, c)
	SafeRun("LoseMoves",        RuleLoseMoves,             c)

	-- If the sweep killed the attacker (or errored mid-way and we can't tell), stop here.
	local ok, attackerAlive = SafeRun("AirSweep", RuleAirSweep, c)
	if not ok or attackerAlive == false then return end

	SafeRun("CarrierExp",       RuleCarrierExp,            c)
	SafeRun("SFCapture",        RuleSpecialForcesCapture,  c)
	SafeRun("CityPopLoss",      RuleCityPopLoss,           c)
	SafeRun("OneShot",          RuleOneShot,               c) -- LAST: nothing may touch the unit after this
end

-- Outer safety net: no Lua error may ever escape into the engine's event dispatch.
local function OnCombatEnded(...)
	local ok, err = pcall(ProcessCombat, ...)
	if not ok then LogError("ProcessCombat", err) end
end

if GameEvents and GameEvents.CombatEnded then
	GameEvents.CombatEnded.Add(OnCombatEnded)
else
	print("NewCombatRules: GameEvents.CombatEnded not available, rules NOT active")
end

print("New Combat Rules Check Pass!")