-- NoMinorCivUnits.lua
-- Prevents city-states (minor civs) from training units.
--
-- Notes on design:
--  * Deterministic: depends only on game state (the player's minor-civ flag).
--    No randomness, no os/time calls, no per-client state, so every machine in a
--    multiplayer game computes the same result.
--  * Fail-open: any unexpected error or bad argument returns true (allow), so a
--    script problem can never silently block training for everyone. Because the
--    same inputs fail identically on every client, this stays in sync.
--  * Cheap: PlayerCanTrain fires very often (AI re-checks it constantly), so the
--    handler does one table lookup and one method call, with no allocations.

local Players = Players
local pcall = pcall
local type = type

local function CheckCanTrain(playerID, unitType)
    local player = Players[playerID]
    if player ~= nil and player:IsMinorCiv() then
        return false
    end
    return true
end

local function NoMinorCivUnits(playerID, unitType)
    if type(playerID) ~= "number" then
        return true
    end

    local ok, result = pcall(CheckCanTrain, playerID, unitType)
    if ok then
        return result
    end
    return true
end

-- Only register if the event exists, and don't let a registration problem crash the load.
if GameEvents ~= nil and GameEvents.PlayerCanTrain ~= nil then
    local ok = pcall(function() GameEvents.PlayerCanTrain.Add(NoMinorCivUnits) end)
    if not ok then
        print("NoMinorCivUnits: failed to register PlayerCanTrain handler")
    end
else
    print("NoMinorCivUnits: GameEvents.PlayerCanTrain is unavailable")
end