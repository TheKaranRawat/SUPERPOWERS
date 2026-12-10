include( "UtilityFunctions.lua" )

-- ANNEX CITY FIX-UP (gameplay side)
--
-- Replaces the game-state changes that used to happen inside the popup click handler.
-- It is driven by game state (city is no longer a puppet but still carries the puppet
-- buildings), not by a UI click, so it produces the same result on every machine and
-- it is idempotent: running it twice does nothing the second time.
--
-- Register this file the same way you register your other GameEvents scripts.

local DEBUG       = false
local HUMANS_ONLY = true   -- original behaviour only applied to the human who clicked Annex

local PUPPET_BUILDING_TYPES = {
    "BUILDING_PUPPET_GOVERNEMENT",        -- spelling kept to match your database
    "BUILDING_PUPPET_GOVERNEMENT_FULL",
}

-- Resolve building IDs once. Missing types are skipped instead of crashing.
local puppetBuildingIDs = {}
for _, typeName in ipairs(PUPPET_BUILDING_TYPES) do
    local id = GameInfoTypes[typeName]
    if id ~= nil then
        table.insert(puppetBuildingIDs, id)
    else
        print("[AnnexCity] WARNING: building type not found: " .. typeName)
    end
end

local function FixAnnexedCity(player, city)
    if city == nil or city:IsPuppet() then return end

    local removedAny = false
    for _, buildingID in ipairs(puppetBuildingIDs) do
        if city:GetNumRealBuilding(buildingID) > 0 then
            city:SetNumRealBuilding(buildingID, 0)
            removedAny = true
        end
    end

    if not removedAny then return end

    city:SetProductionAutomated(false)

    if SetCityLevelbyDistance ~= nil then
        SetCityLevelbyDistance(player, city)
    else
        print("[AnnexCity] WARNING: SetCityLevelbyDistance is not available")
    end

    if DEBUG then print("[AnnexCity] City hall fix-up applied: " .. tostring(city:GetName())) end
end

local function OnPlayerDoTurn(playerID)
    local player = Players[playerID]
    if player == nil or not player:IsAlive() then return end
    if HUMANS_ONLY and not player:IsHuman() then return end

    -- Iteration order of Cities() is deterministic, and every city is handled independently.
    for city in player:Cities() do
        local ok, err = pcall(FixAnnexedCity, player, city)
        if not ok then
            print("[AnnexCity] Error fixing city: " .. tostring(err))
        end
    end
end

GameEvents.PlayerDoTurn.Add(OnPlayerDoTurn)
