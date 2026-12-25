-- AIIntercept.lua
-- Puts idle AI aircraft on intercept each time a human player's turn is processed,
-- which in a normal turn order is after the AI has given its own orders.
-- Add to the mod as an InGameUIAddin. Single-player only.
--
-- PushMission does nothing for an AI unit outside its owner's turn (unless turns are
-- simultaneous), so the intercept state is set directly.
-- Requires a DLL with Unit:SetActivityType (e.g. VMC).

local DEBUG = true   -- set to false to log only errors
local TAG = "[AIIntercept]"

local function Log(...)
    if DEBUG then print(TAG, ...) end
end

local function LogError(...)
    print(TAG, "ERROR:", ...)
end

local MISSION_PATROL = GameInfoTypes.MISSION_AIRPATROL

-- Returns true if the unit was ordered to intercept
local function TrySetIntercept(unit)
    if unit == nil or unit:IsDead() or unit:IsDelayedDeath() then return false end
    if unit:GetDomainType() ~= DomainTypes.DOMAIN_AIR then return false end
    if unit:CurrInterceptionProbability() <= 0 then return false end
    if not unit:CanStartMission(MISSION_PATROL, unit:GetX(), unit:GetY()) then return false end

    unit:SetActivityType(ActivityTypes.ACTIVITY_INTERCEPT)

    return unit:GetActivityType() == ActivityTypes.ACTIVITY_INTERCEPT
end

local function ProcessPlayer(playerID)
    local player = Players[playerID]
    if player == nil or not player:IsAlive() or player:IsHuman() then return 0, 0 end

    local count, errors = 0, 0
    for unit in player:Units() do
        -- one bad unit must not stop the rest
        local ok, result = pcall(TrySetIntercept, unit)
        if not ok then
            errors = errors + 1
            if errors == 1 then LogError("player", playerID, result) end
        elseif result then
            count = count + 1
        end
    end
    return count, errors
end

local function OnPlayerDoTurn(playerID)
    local current = Players[playerID]
    if current == nil or not current:IsHuman() then return end

    local total, failed = 0, 0
    -- fixed numeric order so every machine processes players identically
    for otherID = 0, GameDefines.MAX_CIV_PLAYERS - 1 do
        local ok, count, errors = pcall(ProcessPlayer, otherID)
        if ok then
            total = total + count
            failed = failed + errors
        else
            LogError("player", otherID, count)
        end
    end

    Log("turn", Game.GetGameTurn(), "ordered", total, "unit issues", failed)
end

if MISSION_PATROL == nil then
    LogError("MISSION_AIRPATROL not found, script disabled")
else
    GameEvents.PlayerDoTurn.Add(OnPlayerDoTurn)
    Log("loaded")
end