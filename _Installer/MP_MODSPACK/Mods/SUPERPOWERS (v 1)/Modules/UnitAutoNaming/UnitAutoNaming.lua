--==========================================================================
-- UnitAutoNaming.lua
-- Names every newly TRAINED military land unit: "3rd Tokyo Riflemen"
--   * counts per city AND per unit type (3rd Tokyo Riflemen is separate from 3rd Tokyo Cannon)
--   * military units only (workers, settlers, missionaries, great people ignored)
--   * event driven: no per-turn loops, runs only when a city finishes a unit
--   * crash hardened: every engine call is guarded, handler can never throw
--   * multiplayer safe: gameplay-only (no UI calls, no randomness, no
--     dependence on the local player, no local-only storage in network games)
--==========================================================================

----------------------------------------------------------------------------
-- CONFIG
----------------------------------------------------------------------------
local INCLUDE_AI          = true   -- false = only human players get named units
local INCLUDE_CITY_STATES = false   -- only matters if INCLUDE_AI is true
local INCLUDE_BARBARIAN   = false  -- barbarians never train in cities anyway
local PERSIST_COUNTS      = true   -- single-player / hotseat: keep counters across save/load

----------------------------------------------------------------------------
-- MULTIPLAYER NOTE
-- Save-data (Modding.OpenSaveData) is a LOCAL per-machine file. In a network
-- game, a client that reloads or rejoins would have different counters than
-- the others, so names would diverge. In network multiplayer this script
-- therefore does NOT use counters at all: the next number is derived from the
-- units that currently exist in the game ("scan mode"), which every client
-- computes identically from the shared game state. Trade-off: if the 3rd
-- Riflemen from Tokyo dies and nothing higher is alive, the next one is
-- named 3rd again. Single-player and hotseat keep strictly increasing counters.
----------------------------------------------------------------------------

----------------------------------------------------------------------------
-- Cache globals (cheaper lookups, and safe if something is missing)
----------------------------------------------------------------------------
local Players   = Players
local tostring  = tostring
local tonumber  = tonumber
local type      = type
local pcall     = pcall
local strsub    = string.sub
local strmatch  = string.match

----------------------------------------------------------------------------
-- Safe helpers
----------------------------------------------------------------------------
local function ConvertKey(key)
    if key == nil then return nil end
    if Locale and Locale.ConvertTextKey then
        local ok, text = pcall(Locale.ConvertTextKey, key)
        if ok and type(text) == "string" and text ~= "" then
            return text
        end
    end
    return tostring(key)
end

local function IsNetworkMultiplayer()
    local ok, result = pcall(function()
        return Game ~= nil
           and Game.IsNetworkMultiPlayer ~= nil
           and Game.IsNetworkMultiPlayer() == true
    end)
    return ok and result == true
end

----------------------------------------------------------------------------
-- Counter storage (single-player / hotseat only)
----------------------------------------------------------------------------
local counts = {}
local saveDB = nil
local saveDBTried = false

local function GetSaveDB()
    if not PERSIST_COUNTS then return nil end
    if not saveDBTried then
        saveDBTried = true
        if Modding and Modding.OpenSaveData then
            local ok, db = pcall(Modding.OpenSaveData)
            if ok and db then saveDB = db end
        end
    end
    return saveDB
end

local function GetCount(key)
    local n = counts[key]
    if n == nil then
        n = 0
        local db = GetSaveDB()
        if db then
            local ok, v = pcall(db.GetValue, key)
            v = ok and tonumber(v) or nil
            if v and v > 0 then n = v end
        end
        counts[key] = n
    end
    return n
end

local function SetCount(key, n)
    counts[key] = n
    local db = GetSaveDB()
    if db then
        pcall(db.SetValue, key, n)
    end
end

----------------------------------------------------------------------------
-- Scan mode (network multiplayer): highest existing ordinal for this
-- city + unit type among the player's units. Deterministic: depends only on
-- shared game state, and uses max() so iteration order cannot matter.
----------------------------------------------------------------------------
local function HighestExistingOrdinal(player, newUnit, unitType, suffix)
    local best = 0
    local sufLen = #suffix
    for u in player:Units() do
        if u ~= newUnit and u:GetUnitType() == unitType then
            local nm = u:GetName()
            if type(nm) == "string" and #nm > sufLen and strsub(nm, -sufLen) == suffix then
                local head = strsub(nm, 1, #nm - sufLen)
                local digits = strmatch(head, "^(%d+)%a%a$")
                local num = digits and tonumber(digits)
                if num and num > best then best = num end
            end
        end
    end
    return best
end

----------------------------------------------------------------------------
-- English ordinal: 1st 2nd 3rd 4th ... 11th 12th 13th ... 21st 22nd 101st 111th
----------------------------------------------------------------------------
local function Ordinal(n)
    local m100 = n % 100
    local suffix = "th"
    if m100 < 11 or m100 > 13 then
        local m10 = n % 10
        if     m10 == 1 then suffix = "st"
        elseif m10 == 2 then suffix = "nd"
        elseif m10 == 3 then suffix = "rd"
        end
    end
    return tostring(n) .. suffix
end

----------------------------------------------------------------------------
-- Main logic (called inside pcall, so any unexpected error is contained)
----------------------------------------------------------------------------
local function NameUnit(playerID, cityID, unitID)
    local player = Players[playerID]
    if player == nil then return end

    if player:IsBarbarian() then
        if not INCLUDE_BARBARIAN then return end
    else
        if not INCLUDE_AI and not player:IsHuman() then return end
        if not INCLUDE_CITY_STATES and player:IsMinorCiv() then return end
    end

    local unit = player:GetUnitByID(unitID)
    if unit == nil then return end
    if unit.IsDead and unit:IsDead() then return end

    -- Never overwrite a name someone else already gave (also makes a
    -- double-fired event harmless)
    if unit.HasName and unit:HasName() then return end

    -- Military land units only (skips civilians, great people, naval, air)
    if not unit:IsCombatUnit() then return end
    if unit:GetDomainType() ~= DomainTypes.DOMAIN_LAND then return end

    local city = player:GetCityByID(cityID)
    if city == nil then return end

    local cityName = city:GetName()
    if type(cityName) ~= "string" or cityName == "" then return end

    local unitName = ConvertKey(unit:GetNameKey())
    if unitName == nil or unitName == "" then return end

    local unitType = unit:GetUnitType()
    local suffix = " " .. cityName .. " " .. unitName

    local n
    if IsNetworkMultiplayer() then
        n = HighestExistingOrdinal(player, unit, unitType, suffix) + 1
    else
        local key = "UAN_" .. playerID .. "_" .. cityID .. "_" .. unitType
        n = GetCount(key) + 1
        SetCount(key, n)
    end

    unit:SetName(Ordinal(n) .. suffix)
end

local function OnCityTrained(playerID, cityID, unitID, bGold, bFaith)
    local ok, err = pcall(NameUnit, playerID, cityID, unitID)
    if not ok then
        print("[UnitAutoNaming] error: " .. tostring(err))
    end
end

if GameEvents and GameEvents.CityTrained and GameEvents.CityTrained.Add then
    GameEvents.CityTrained.Add(OnCityTrained)
else
    print("[UnitAutoNaming] GameEvents.CityTrained not available, script inactive")
end