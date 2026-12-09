-- EnemyWarFury.lua
-- Grants PROMOTION_ENEMY_WAR_FURY to every military unit an AI city trains or buys.
-- The actual bonus (e.g. +X% combat strength vs units/cities) is defined by the
-- promotion in the database, not here.
--
-- Determinism / multiplayer:
--  * GameEvents.CityTrained fires on every machine, and the handler only uses
--    game state (IsHuman, unit stats, promotion flag). No randomness, no time,
--    no per-client state, so all clients apply the same promotion.
--  * Every client must load the same version of this file (same mod checksum).

-- Optional switches. Defaults keep the original behavior (every non-human player).
local APPLY_TO_MINOR_CIVS = false
local APPLY_TO_BARBARIANS = false

local GameInfoTypes = GameInfoTypes
local Players = Players
local pcall = pcall
local type = type

local PROMO_ID = GameInfoTypes and GameInfoTypes.PROMOTION_ENEMY_WAR_FURY
if PROMO_ID == nil then
    print("EnemyWarFury: PROMOTION_ENEMY_WAR_FURY not found in database; script disabled")
    return
end

local function IsMilitary(unit)
    if not unit:IsCombatUnit() then
        return false
    end
    -- Melee or ranged/air strength; avoids a database lookup per unit.
    return (unit:GetBaseCombatStrength() or 0) > 0
        or (unit:GetBaseRangedCombatStrength() or 0) > 0
end

local function GrantFury(playerID, cityID, unitID)
    local player = Players[playerID]
    if player == nil or player:IsHuman() then
        return
    end
    if not APPLY_TO_BARBARIANS and player:IsBarbarian() then
        return
    end
    if not APPLY_TO_MINOR_CIVS and player:IsMinorCiv() then
        return
    end

    local unit = player:GetUnitByID(unitID)
    if unit == nil or unit:IsDead() then
        return
    end

    if IsMilitary(unit) and not unit:IsHasPromotion(PROMO_ID) then
        unit:SetHasPromotion(PROMO_ID, true)
    end
end

-- Extra event arguments (bGold, bFaithOrCulture) are ignored on purpose, so the
-- promotion applies to both trained and purchased units.
local function OnCityTrained(playerID, cityID, unitID)
    if type(playerID) ~= "number" or type(unitID) ~= "number" then
        return
    end
    local ok, err = pcall(GrantFury, playerID, cityID, unitID)
    if not ok then
        print("EnemyWarFury: error in CityTrained handler: " .. tostring(err))
    end
end

if GameEvents ~= nil and GameEvents.CityTrained ~= nil then
    local ok = pcall(function() GameEvents.CityTrained.Add(OnCityTrained) end)
    if not ok then
        print("EnemyWarFury: failed to register CityTrained handler")
    end
else
    print("EnemyWarFury: GameEvents.CityTrained is unavailable")
end