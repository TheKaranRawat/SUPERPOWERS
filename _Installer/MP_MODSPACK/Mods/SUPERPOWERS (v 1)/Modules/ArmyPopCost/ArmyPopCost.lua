-- ArmyPopCost.lua
-- Human players lose population in a city when it creates a military unit,
-- or any other unit given a cost below (e.g. settlers).

---------------------------------------------------------------
-- CONFIG
---------------------------------------------------------------
local MILITARY_POP_COST   = 1      -- default cost for any combat unit (0 = only charge listed units)
local MIN_CITY_POP        = 1      -- a city never drops below this size (at least 1)
local BLOCK_IF_TOO_SMALL  = true   -- hide units from the build list if the city can't afford the pop
local APPLY_TO_PURCHASED  = true   -- also charge when the unit is bought with gold/faith
local SHOW_NOTIFICATION   = false  -- tell the player when pop is deducted

---------------------------------------------------------------
-- PER-UNIT COSTS
-- Override the default, and add non-military units. 0 = free.
-- A UNIT_ entry beats a UNITCLASS_ entry, which beats the military default.
---------------------------------------------------------------
local UNIT_COSTS = {
    UNIT_SETTLER = 2,
    -- UNIT_WORKER  = 1,
    -- UNIT_TANK    = 2,
}

local UNITCLASS_COSTS = {
    -- UNITCLASS_SETTLER = 2,   -- also covers modded unique settlers
}

---------------------------------------------------------------
-- EXCLUSIONS (never charged; these win over the costs above)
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
-- No need to edit below this line.
---------------------------------------------------------------

local LOG_PREFIX = "[ArmyPopCost] "

local function Log(message)
    print(LOG_PREFIX .. tostring(message))
end

-- Returns a whole number >= minimum, or the fallback if the value is unusable
local function ToWholeNumber(value, minimum, fallback, label)
    if type(value) ~= "number" or value ~= value or value == math.huge or value < minimum then
        Log("Invalid " .. label .. " (" .. tostring(value) .. "), using " .. fallback)
        return fallback
    end
    return math.floor(value)
end

local function NormalizeName(name)
    if type(name) ~= "string" then return nil end
    return string.upper(name)
end

local function ToSet(list)
    local set = {}
    for _, name in ipairs(list) do
        local key = NormalizeName(name)
        if key then set[key] = true end
    end
    return set
end

-- If two keys differ only by case, the higher cost wins, so the result
-- never depends on the (unspecified) order of pairs()
local function ToCostMap(costs, label)
    local map = {}
    for name, cost in pairs(costs) do
        local key = NormalizeName(name)
        if key then
            local value = ToWholeNumber(cost, 0, 0, label .. "." .. key)
            if map[key] == nil or value > map[key] then map[key] = value end
        else
            Log("Ignoring non-text key in " .. label)
        end
    end
    return map
end

local militaryCost = ToWholeNumber(MILITARY_POP_COST, 0, 1, "MILITARY_POP_COST")
local minCityPop   = ToWholeNumber(MIN_CITY_POP, 1, 1, "MIN_CITY_POP")

local unitCosts       = ToCostMap(UNIT_COSTS, "UNIT_COSTS")
local classCosts      = ToCostMap(UNITCLASS_COSTS, "UNITCLASS_COSTS")
local excludedUnits   = ToSet(EXCLUDED_UNITS)
local excludedClasses = ToSet(EXCLUDED_UNITCLASSES)
local excludedDomains = ToSet(EXCLUDED_DOMAINS)

---------------------------------------------------------------
-- PREBUILT LOOKUP: popCost[unitTypeID] = population charged.
-- Built once at load from the database. Units that are free
-- are simply absent.
---------------------------------------------------------------
local popCost = {}
local knownUnits, knownClasses = {}, {}

for row in GameInfo.Units() do
    local unitType  = NormalizeName(row.Type)
    local unitClass = NormalizeName(row.Class)
    local domain    = NormalizeName(row.Domain)

    if unitType  then knownUnits[unitType] = true end
    if unitClass then knownClasses[unitClass] = true end

    local excluded = (unitType  and excludedUnits[unitType])
                  or (unitClass and excludedClasses[unitClass])
                  or (domain    and excludedDomains[domain])

    if not excluded then
        local cost = unitType and unitCosts[unitType]
        if cost == nil and unitClass then cost = classCosts[unitClass] end
        if cost == nil and ((row.Combat or 0) > 0 or (row.RangedCombat or 0) > 0) then
            cost = militaryCost
        end
        if cost and cost > 0 then popCost[row.ID] = cost end
    end
end

-- Report typos in the config (see Lua.log)
local function WarnUnknown(names, known, label)
    for name in pairs(names) do
        if not known[name] then Log("Unknown name in " .. label .. ": " .. name) end
    end
end

WarnUnknown(unitCosts, knownUnits, "UNIT_COSTS")
WarnUnknown(classCosts, knownClasses, "UNITCLASS_COSTS")
WarnUnknown(excludedUnits, knownUnits, "EXCLUDED_UNITS")
WarnUnknown(excludedClasses, knownClasses, "EXCLUDED_UNITCLASSES")

-- Only human players are affected
local function GetAffectedPlayer(playerID)
    local player = Players[playerID]
    if player and player:IsHuman() then return player end
    return nil
end

---------------------------------------------------------------
-- Charge population after a unit is created
---------------------------------------------------------------
local function ChargePopulation(playerID, cityID, unitID, bGold, bFaithOrCulture)
    if not APPLY_TO_PURCHASED and (bGold or bFaithOrCulture) then return end

    local player = GetAffectedPlayer(playerID)
    if not player then return end

    local unit = player:GetUnitByID(unitID)
    if not unit then return end

    local unitType = unit:GetUnitType()
    local cost = popCost[unitType]
    if not cost then return end

    local city = player:GetCityByID(cityID)
    if not city then return end

    local deduct = math.min(cost, city:GetPopulation() - minCityPop)
    if deduct <= 0 then return end

    city:ChangePopulation(-deduct, true)  -- true = reassign citizens automatically

    if SHOW_NOTIFICATION then
        -- A display problem must never interrupt gameplay logic
        local ok, err = pcall(function()
            local unitName = Locale.ConvertTextKey(GameInfo.Units[unitType].Description)
            local text = string.format("%s lost %d population from training: %s.",
                                       city:GetName(), deduct, unitName)
            player:AddNotification(NotificationTypes.NOTIFICATION_GENERIC,
                                   text, "Population lost",
                                   city:GetX(), city:GetY())
        end)
        if not ok then Log("Notification failed: " .. tostring(err)) end
    end
end

---------------------------------------------------------------
-- Can this city afford the unit?
-- This fires very often, so the cheapest check comes first.
---------------------------------------------------------------
local function CanAfford(playerID, cityID, unitType)
    local cost = popCost[unitType]
    if not cost then return true end

    local player = GetAffectedPlayer(playerID)
    if not player then return true end

    local city = player:GetCityByID(cityID)
    if not city then return true end

    return city:GetPopulation() >= cost + minCityPop
end

---------------------------------------------------------------
-- Guarded event handlers: log each kind of error once
---------------------------------------------------------------
local reported = {}

local function ReportOnce(where, err)
    if not reported[where] then
        reported[where] = true
        Log("Error in " .. where .. ": " .. tostring(err))
    end
end

local function OnCityTrained(...)
    local ok, err = pcall(ChargePopulation, ...)
    if not ok then ReportOnce("CityTrained", err) end
end

local function OnCityCanTrain(...)
    local ok, result = pcall(CanAfford, ...)
    if not ok then
        ReportOnce("CityCanTrain", result)
        return true  -- fail open: never lock the build list because of a bug
    end
    return result
end

GameEvents.CityTrained.Add(OnCityTrained)

-- Don't register the hot-path handler at all if it isn't needed
if BLOCK_IF_TOO_SMALL then
    GameEvents.CityCanTrain.Add(OnCityCanTrain)
end