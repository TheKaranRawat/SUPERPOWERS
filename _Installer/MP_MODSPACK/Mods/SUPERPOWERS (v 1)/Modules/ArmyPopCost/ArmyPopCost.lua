-- MilitaryPopCost.lua
-- Human players lose population in a city whenever it creates a military unit.

---------------------------------------------------------------
-- CONFIG
---------------------------------------------------------------
local POP_COST            = 1      -- population removed per military unit (whole number, 0 disables the mod)
local MIN_CITY_POP        = 1      -- a city never drops below this size (minimum 1)
local BLOCK_IF_TOO_SMALL  = true   -- hide units from the build list if the city can't afford the pop
local APPLY_TO_PURCHASED  = true   -- also charge when the unit is bought with gold/faith
local SHOW_NOTIFICATION   = true   -- show a short on-screen alert when pop is deducted

-- NOTE: BLOCK_IF_TOO_SMALL also blocks *purchases* in small cities, because the
-- CityCanTrain event cannot tell production from purchase. If you set
-- APPLY_TO_PURCHASED = false, small cities still can't buy military units
-- unless you also set BLOCK_IF_TOO_SMALL = false.

---------------------------------------------------------------
-- EXCLUSIONS (case-insensitive; must otherwise match the DB Type exactly)
---------------------------------------------------------------
local EXCLUDED_UNITS = {
    "UNIT_SCOUT",
    -- "UNIT_WORKBOAT",
}

local EXCLUDED_UNITCLASSES = {
    -- "UNITCLASS_ARCHER",
}

local EXCLUDED_DOMAINS = {
    -- "DOMAIN_AIR",
}
---------------------------------------------------------------

---------------------------------------------------------------
-- CONFIG SANITISING (a bad value must never break the game)
---------------------------------------------------------------
local function ToWholeNumber(value, default, minimum)
    value = tonumber(value)
    if value == nil or value ~= value then value = default end  -- nil / NaN
    value = math.floor(value)
    if value < minimum then value = minimum end
    return value
end

POP_COST     = ToWholeNumber(POP_COST, 1, 0)
MIN_CITY_POP = ToWholeNumber(MIN_CITY_POP, 1, 1)

BLOCK_IF_TOO_SMALL = (BLOCK_IF_TOO_SMALL == true)
APPLY_TO_PURCHASED = (APPLY_TO_PURCHASED == true)
SHOW_NOTIFICATION  = (SHOW_NOTIFICATION == true)

-- Nothing to do: don't register anything at all
if POP_COST <= 0 then return end

local MIN_POP_TO_TRAIN = POP_COST + MIN_CITY_POP

---------------------------------------------------------------
-- Error reporting: log only the first error per handler so a
-- recurring fault can't flood the log or slow the game.
---------------------------------------------------------------
local reported = {}
local function ReportOnce(tag, err)
    if not reported[tag] then
        reported[tag] = true
        print("[MilitaryPopCost] error in " .. tag .. ": " .. tostring(err))
    end
end

---------------------------------------------------------------
-- Exclusion sets
---------------------------------------------------------------
local function ToSet(list)
    local set = {}
    for _, name in ipairs(list) do
        if type(name) == "string" then
            set[string.upper(name)] = true
        end
    end
    return set
end

local excludedUnits   = ToSet(EXCLUDED_UNITS)
local excludedClasses = ToSet(EXCLUDED_UNITCLASSES)
local excludedDomains = ToSet(EXCLUDED_DOMAINS)

---------------------------------------------------------------
-- PREBUILT LOOKUP: chargedTypes[unitTypeID] = true if charged.
-- Built once at load from the database, so it is identical on
-- every client and costs nothing at runtime.
-- Wrapped in pcall: if the DB scan fails, the table stays empty
-- (mod does nothing) instead of the whole script failing to load.
---------------------------------------------------------------
local chargedTypes = {}

local function BuildChargedTypes()
    for row in GameInfo.Units() do
        local isMilitary = (row.Combat or 0) > 0 or (row.RangedCombat or 0) > 0
        if isMilitary
           and not excludedUnits[string.upper(row.Type)]
           and not (row.Class  and excludedClasses[string.upper(row.Class)])
           and not (row.Domain and excludedDomains[string.upper(row.Domain)]) then
            chargedTypes[row.ID] = true
        end
    end
end

do
    local ok, err = pcall(BuildChargedTypes)
    if not ok then
        ReportOnce("BuildChargedTypes", err)
        chargedTypes = {}
    end
end

---------------------------------------------------------------
-- Alert message (short banner at the top of the screen).
-- Isolated so a display problem can never touch gameplay logic;
-- text is local UI only and not game state.
---------------------------------------------------------------
local function Notify(player, city, unitType, deduct)
    -- Only show the alert on the machine of the player who lost the pop
    if Game.GetActivePlayer() ~= player:GetID() then return end

    local unitName = "unit"
    local unitInfo = GameInfo.Units[unitType]
    if unitInfo and unitInfo.Description then
        unitName = Locale.ConvertTextKey(unitInfo.Description)
    end

    local text = string.format("%s lost %d population from training a %s.",
                               city:GetName(), deduct, unitName)
    Events.GameplayAlertMessage(text)
end

---------------------------------------------------------------
-- Charge population after a unit is created
---------------------------------------------------------------
local function OnCityTrainedInner(playerID, cityID, unitID, bGold, bFaithOrCulture)
    if not APPLY_TO_PURCHASED and (bGold or bFaithOrCulture) then return end

    local player = Players[playerID]
    -- Only human players are affected (IsHuman is synced across clients)
    if player == nil or not player:IsHuman() then return end

    local unit = player:GetUnitByID(unitID)
    if unit == nil then return end

    local unitType = unit:GetUnitType()
    if not chargedTypes[unitType] then return end

    local city = player:GetCityByID(cityID)
    if city == nil then return end

    local deduct = math.min(POP_COST, city:GetPopulation() - MIN_CITY_POP)
    if deduct <= 0 then return end

    city:ChangePopulation(-deduct, true)  -- true = reassign citizens automatically

    if SHOW_NOTIFICATION then
        local ok, err = pcall(Notify, player, city, unitType, deduct)
        if not ok then ReportOnce("Notify", err) end
    end
end

local function OnCityTrained(playerID, cityID, unitID, bGold, bFaithOrCulture)
    local ok, err = pcall(OnCityTrainedInner, playerID, cityID, unitID, bGold, bFaithOrCulture)
    if not ok then ReportOnce("OnCityTrained", err) end
end

---------------------------------------------------------------
-- Block training/buying if the city is too small.
-- This fires very often (every build-list refresh, AI checks),
-- so the cheapest checks come first.
---------------------------------------------------------------
local function OnCityCanTrainInner(playerID, cityID, unitType)
    if not chargedTypes[unitType] then return true end

    local player = Players[playerID]
    if player == nil or not player:IsHuman() then return true end

    local city = player:GetCityByID(cityID)
    if city == nil then return true end

    return city:GetPopulation() >= MIN_POP_TO_TRAIN
end

local function OnCityCanTrain(playerID, cityID, unitType)
    local ok, result = pcall(OnCityCanTrainInner, playerID, cityID, unitType)
    if not ok then
        ReportOnce("OnCityCanTrain", result)
        return true  -- fail open: an error must never lock the build list
    end
    return result ~= false
end

---------------------------------------------------------------
-- Register (skip entirely if nothing is charged)
---------------------------------------------------------------
if next(chargedTypes) ~= nil then
    GameEvents.CityTrained.Add(OnCityTrained)

    -- Don't register the hot-path handler at all if it isn't needed
    if BLOCK_IF_TOO_SMALL then
        GameEvents.CityCanTrain.Add(OnCityCanTrain)
    end
end