-- New Trait and Policies (multiplayer-safe, cached lookups, hardened)
-- Must run in the gameplay (GameEvents) context so it executes identically on all clients.
--
-- Determinism rules followed here:
--   * Only game-state-derived inputs (turn number, unit stats, city data) drive state changes.
--   * No pairs() iteration, random numbers, os.time or UI/local-player data affect game state.
--   * Script-side state (razeRewarded) is rebuilt identically on every client; see notes below.

----------------------------------------------------------------------
-- Cached lookups (once at load)
----------------------------------------------------------------------
local CIV_JAPAN   = GameInfoTypes["CIVILIZATION_JAPAN"]
local CIV_HUNS    = GameInfoTypes["CIVILIZATION_HUNS"]
local CIV_ASSYRIA = GameInfoTypes["CIVILIZATION_ASSYRIA"]
local PROMO_QUICK = GameInfoTypes["PROMOTION_GAME_QUICKSPEED"]
local SPEED_QUICK = GameInfoTypes["GAMESPEED_QUICK"]   -- no hardcoded fallback index

local HUN_PER_TURN = 10
local HUN_MAX      = 1000

local LOG_PREFIX = "[NewTraits] "

----------------------------------------------------------------------
-- Helpers
----------------------------------------------------------------------

-- Wrap a handler so a runtime error is logged instead of aborting the event chain
-- (and so one bad call can never take down the other handlers).
local function Safe(name, fn)
	return function(...)
		local ok, err = pcall(fn, ...)
		if not ok then
			print(LOG_PREFIX .. name .. " error: " .. tostring(err))
		end
	end
end

local function Notify(pPlayer, textKey, heading, x, y, ...)
	if pPlayer == nil or not pPlayer:IsHuman() then return end
	local text = Locale.ConvertTextKey(textKey, ...)
	pPlayer:AddNotification(NotificationTypes.NOTIFICATION_GENERIC, text, heading or text, x or -1, y or -1)
end

----------------------------------------------------------------------
-- Quick game speed promotion (only registered when it can matter)
----------------------------------------------------------------------
if PROMO_QUICK ~= nil and SPEED_QUICK ~= nil and Game.GetGameSpeedType() == SPEED_QUICK then
	local function SpecialUnitType(iPlayerID, iUnitID)
		local pPlayer = Players[iPlayerID]
		if pPlayer == nil then return end
		local pUnit = pPlayer:GetUnitByID(iUnitID)
		if pUnit == nil or pUnit:IsDead() then return end
		if pUnit:IsHasPromotion(PROMO_QUICK) then return end
		pUnit:SetHasPromotion(PROMO_QUICK, true)
	end
	GameEvents.UnitCreated.Add(Safe("UnitCreated", SpecialUnitType))
end

----------------------------------------------------------------------
-- Japan: culture from building combat units
----------------------------------------------------------------------
if CIV_JAPAN ~= nil then
	local function JapanCultureUnit(iPlayerID, iCityID, iUnitID)
		local pPlayer = Players[iPlayerID]
		if pPlayer == nil or not pPlayer:IsAlive() then return end
		if pPlayer:GetCivilizationType() ~= CIV_JAPAN then return end

		local pUnit = pPlayer:GetUnitByID(iUnitID)
		if pUnit == nil or not pUnit:IsCombatUnit() then return end

		local bonusCulture = math.ceil(pUnit:GetBaseCombatStrength())
		if bonusCulture <= 0 then return end

		pPlayer:ChangeJONSCulture(bonusCulture)
		Notify(pPlayer, "TXT_KEY_SP_TRAIT_CULTURE_FROM_UNIT", nil, -1, -1, tostring(bonusCulture), pUnit:GetName())
	end
	GameEvents.CityTrained.Add(Safe("JapanCultureUnit", JapanCultureUnit))
end

----------------------------------------------------------------------
-- Huns: yields for razing cities
-- SerialEventCityDestroyed is UI-only, so instead detect cities the Hun
-- player owns that are razing, once per city.
--
-- razeRewarded[playerID][cityID] = true once a city has paid out. It is kept
-- for as long as the player owns the city (so stopping and restarting a raze
-- can't be farmed) and pruned when the city is gone.
--
-- Lua state is not saved. On the first scan of a player in a session (fresh
-- game, load, or a multiplayer reconnect) cities that are already razing are
-- only recorded, never paid, so reloading a save or rejoining cannot pay a
-- raze twice and cannot desync a client from the others.
----------------------------------------------------------------------
if CIV_HUNS ~= nil then
	local razeRewarded = {}

	local function HunRazeRewards(iPlayerID)
		local pPlayer = Players[iPlayerID]
		if pPlayer == nil or not pPlayer:IsAlive() then return end
		if pPlayer:GetCivilizationType() ~= CIV_HUNS then return end

		local rewarded  = razeRewarded[iPlayerID]
		local firstScan = (rewarded == nil)
		if firstScan then
			rewarded = {}
			razeRewarded[iPlayerID] = rewarded
		end

		local owned    = {}
		local newRazes = 0

		for pCity in pPlayer:Cities() do
			local id = pCity:GetID()
			owned[id] = true
			if pCity:IsRazing() and not rewarded[id] then
				rewarded[id] = true
				if not firstScan then newRazes = newRazes + 1 end
			end
		end

		-- prune cities we no longer own (order-independent, no effect on game state)
		for id in pairs(rewarded) do
			if not owned[id] then rewarded[id] = nil end
		end

		if newRazes == 0 then return end

		local output = math.min(HUN_PER_TURN * Game.GetGameTurn(), HUN_MAX) * newRazes
		if output <= 0 then return end

		pPlayer:ChangeJONSCulture(output)
		pPlayer:ChangeGold(output)
		pPlayer:ChangeFaith(output)

		local iTech = pPlayer:GetCurrentResearch()
		if iTech ~= nil and iTech >= 0 then
			local pTeam = Teams[pPlayer:GetTeam()]
			local pTeamTechs = pTeam and pTeam:GetTeamTechs()
			if pTeamTechs ~= nil and not pTeamTechs:HasTech(iTech) then
				pTeamTechs:ChangeResearchProgress(iTech, output, iPlayerID)
			end
		end

		Notify(pPlayer, "TXT_KEY_SP_NOTIFICATION_TRAIT_OUTPUT_FROM_RAZING", nil, -1, -1, tostring(output))
	end

	local safeRaze = Safe("HunRazeRewards", HunRazeRewards)
	GameEvents.PlayerDoTurn.Add(safeRaze)
	-- Also scan at end of turn so a 1-pop city that burns down before the next
	-- turn start is still caught. Dedupe makes the double scan harmless.
	if GameEvents.PlayerDoneTurn ~= nil then
		GameEvents.PlayerDoneTurn.Add(safeRaze)
	end
end

----------------------------------------------------------------------
-- Assyria: +1 population in capital after capturing a city (pop > 4)
----------------------------------------------------------------------
if CIV_ASSYRIA ~= nil then
	local function AssyriaCityCapture(iOldPlayer, bCapital, iX, iY, iNewPlayer)
		local pNewPlayer = Players[iNewPlayer]
		if pNewPlayer == nil or not pNewPlayer:IsAlive() then return end
		if pNewPlayer:GetCivilizationType() ~= CIV_ASSYRIA then return end

		local pPlot = Map.GetPlot(iX, iY)
		if pPlot == nil then return end
		local pCity = pPlot:GetPlotCity()
		if pCity == nil or pCity:GetPopulation() <= 4 then return end

		local pCapital = pNewPlayer:GetCapitalCity()
		if pCapital == nil then return end

		pCapital:ChangePopulation(1, true)
		Notify(pNewPlayer, "TXT_KEY_SP_NOTIFICATION_ASSYRIA_POPULATION",
			Locale.ConvertTextKey("TXT_KEY_SP_NOTIFICATION_ASSYRIA_POPULATION_SHORT"),
			pCapital:GetX(), pCapital:GetY(), pCapital:GetName())
	end
	GameEvents.CityCaptureComplete.Add(Safe("AssyriaCityCapture", AssyriaCityCapture))
end