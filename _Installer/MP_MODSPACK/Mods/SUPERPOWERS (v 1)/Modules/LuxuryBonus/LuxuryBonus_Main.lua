-- LuxuryBonus_Main.lua  (InGameUIAddin)
-- Gameplay only. Runs from the synced PlayerDoTurn event on every client,
-- in a fixed order, with no random numbers or active-player checks.
include("LuxuryBonus_Core.lua")

local UNIT_STEPS = { 5, 10, 15 }  -- must match the promotions in the SQL
local interval = math.max(1, math.floor(LuxuryBonusConfig.CheckInterval))

local function Log(msg)
    if LuxuryBonusConfig.Debug then print("LuxuryBonus: " .. msg) end
end

-- Runs one step. An error is written to the log and the other steps still run.
local function Run(name, playerID, fn, ...)
    local ok, err = pcall(fn, ...)
    if not ok then
        print("LuxuryBonus ERROR in " .. name .. " (turn " .. Game.GetGameTurn()
            .. ", player " .. playerID .. "): " .. tostring(err))
    end
end

local function UpdateBuildings(pPlayer, totals)
    local pCapital = pPlayer:GetCapitalCity()
    for pCity in pPlayer:Cities() do
        local isCapital = pCapital and pCity:GetID() == pCapital:GetID()
        for _, t in ipairs(LuxuryBonusTypes) do
            if t.building then
                local wanted
                if t.perCity then
                    wanted = totals[t.key] or 0          -- every city
                else
                    wanted = isCapital and (totals[t.key] or 0) or 0
                end
                if pCity:GetNumRealBuilding(t.building) ~= wanted then
                    pCity:SetNumRealBuilding(t.building, wanted)
                end
            end
        end
    end
end

-- Unit bonuses use one promotion per tier. Units are only checked every
-- UnitInterval turns, so new units wait for the next check.
local unitInterval = math.max(1, math.floor(LuxuryBonusConfig.UnitInterval))
local unitTypes = {}
for _, t in ipairs(LuxuryBonusTypes) do
    if t.unit then
        table.insert(unitTypes, t)
        for _, step in ipairs(UNIT_STEPS) do
            local name = "PROMOTION_LUXB_" .. t.key .. "_" .. step
            if not GameInfoTypes[name] then
                print("LuxuryBonus ERROR: missing " .. name .. " (check Database.log)")
            end
        end
    end
end

local function UpdateUnits(pPlayer)
    local wanted = {}  -- list of { promoID, bool }
    for _, t in ipairs(unitTypes) do
        local value = LuxuryBonus_GetApplied(pPlayer, t.key)
        for _, step in ipairs(UNIT_STEPS) do
            local promo = GameInfoTypes["PROMOTION_LUXB_" .. t.key .. "_" .. step]
            if promo then table.insert(wanted, { promo, value == step }) end
        end
    end
    for pUnit in pPlayer:Units() do
        if pUnit:IsCombatUnit() then
            for _, w in ipairs(wanted) do
                if pUnit:IsHasPromotion(w[1]) ~= w[2] then
                    pUnit:SetHasPromotion(w[1], w[2])
                end
            end
        end
    end
end

-- Influence with every city-state we have met (and are not at war with).
-- The value is "per turn", so pay the whole interval at once.
local function ApplyCityStateInfluence(pPlayer)
    local value = LuxuryBonus_GetApplied(pPlayer, "CSINFLUENCE") * interval
    if value <= 0 then return end
    local pTeam = Teams[pPlayer:GetTeam()]
    local count = 0
    for id = GameDefines.MAX_MAJOR_CIVS, GameDefines.MAX_CIV_PLAYERS - 1 do
        local pMinor = Players[id]
        if pMinor and pMinor:IsAlive() and pMinor:IsMinorCiv() then
            local minorTeam = pMinor:GetTeam()
            if pTeam:IsHasMet(minorTeam) and not pTeam:IsAtWar(minorTeam) then
                pMinor:ChangeMinorCivFriendshipWithMajor(pPlayer:GetID(), value)
                count = count + 1
            end
        end
    end
    Log("+" .. value .. " influence with " .. count .. " city-states")
end

local function ApplyGoldenAgePoints(pPlayer)
    local value = LuxuryBonus_GetApplied(pPlayer, "GOLDENAGEPOINTS") * interval
    if value <= 0 then return end
    pPlayer:ChangeGoldenAgeProgressMeter(value)
    Log("+" .. value .. " Golden Age points")
end

local function UpdateBonuses(pPlayer)
    local totals = LuxuryBonus_Calculate(pPlayer)
    UpdateBuildings(pPlayer, totals)
    for key, value in pairs(totals) do
        if value > 0 then Log(key .. " = " .. value) end
    end
end

local function OnPlayerDoTurn(playerID)
    if playerID >= GameDefines.MAX_MAJOR_CIVS then return end
    local bonusTurn = LuxuryBonus_IsUpdateTurn()
    local unitTurn = Game.GetGameTurn() % unitInterval == 0
    if not bonusTurn and not unitTurn then return end

    local pPlayer = Players[playerID]
    if not pPlayer:IsAlive() then return end
    if not pPlayer:IsHuman() and not LuxuryBonusConfig.ApplyToAI then return end
    Log("turn " .. Game.GetGameTurn() .. ", player " .. playerID)

    if bonusTurn then Run("buildings", playerID, UpdateBonuses, pPlayer) end
    if unitTurn then Run("units", playerID, UpdateUnits, pPlayer) end
    if bonusTurn then
        Run("city-state influence", playerID, ApplyCityStateInfluence, pPlayer)
        Run("Golden Age points", playerID, ApplyGoldenAgePoints, pPlayer)
    end
end

GameEvents.PlayerDoTurn.Add(OnPlayerDoTurn)
print("LuxuryBonus: loaded")