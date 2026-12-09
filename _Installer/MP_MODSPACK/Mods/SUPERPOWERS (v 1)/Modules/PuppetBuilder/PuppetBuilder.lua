-- PuppetBuilder.lua (gameplay script)

local CONFIG = {
    CHECK_INTERVAL           = 4,     -- run every N turns (1 = every turn)
    QUEUE_DEPTH              = 5,     -- buildings queued per puppet, so it stays busy between checks
    HUMANS_ONLY              = false, -- true = ignore AI players' puppets
    INCLUDE_NATIONAL_WONDERS = false,
    INCLUDE_WORLD_WONDERS    = false,
    EXCLUDED_BUILDINGS       = {      -- building types the puppet should never build
        -- "BUILDING_CASTLE",
    },
}

-- Bad config values (nil, strings, 0, negatives, decimals) fall back safely
-- instead of throwing at load time and silently disabling the whole script.
local function ToPositiveInt(value, default)
    value = tonumber(value)
    if not value then return default end
    return math.max(1, math.floor(value))
end

local INTERVAL = ToPositiveInt(CONFIG.CHECK_INTERVAL, 4)
local DEPTH    = ToPositiveInt(CONFIG.QUEUE_DEPTH, 5)

local PROCESS_WEALTH = GameInfo.Processes["PROCESS_WEALTH"]
local FOCUS_PROD     = CityAIFocusTypes.CITY_AI_FOCUS_TYPE_PRODUCTION
local FOCUS_GOLD     = CityAIFocusTypes.CITY_AI_FOCUS_TYPE_GOLD

local excluded = {}
for _, t in ipairs(CONFIG.EXCLUDED_BUILDINGS or {}) do
    excluded[t] = true
    if not GameInfo.Buildings[t] then
        print("PuppetBuilder: unknown building in EXCLUDED_BUILDINGS: " .. tostring(t))
    end
end

-- Eligible buildings are worked out once, then reused every check.
local buildingCache

local function IsAllowed(building)
    if excluded[building.Type] then return false end
    local class = GameInfo.BuildingClasses[building.BuildingClass]
    if class then
        -- world wonders (and team-limited wonders)
        if not CONFIG.INCLUDE_WORLD_WONDERS then
            if class.MaxGlobalInstances and class.MaxGlobalInstances > 0 then return false end
            if class.MaxTeamInstances and class.MaxTeamInstances > 0 then return false end
        end
        -- national wonders
        if not CONFIG.INCLUDE_NATIONAL_WONDERS and class.MaxPlayerInstances and class.MaxPlayerInstances == 1 then
            return false
        end
    end
    return true
end

local function GetBuildingCache()
    if buildingCache then return buildingCache end
    local list = {}
    for building in GameInfo.Buildings() do
        -- Cost <= 0 means "not a normal production item" (faith-only, free/hidden
        -- buildings granted by other effects), so those are skipped entirely.
        local cost = building.Cost
        if cost and cost > 0 and IsAllowed(building) then
            list[#list + 1] = { id = building.ID, cost = cost }
        end
    end
    -- cheapest first; ID tiebreak keeps the order identical on every client
    table.sort(list, function(a, b)
        if a.cost ~= b.cost then return a.cost < b.cost end
        return a.id < b.id
    end)
    buildingCache = list
    return list
end

-- One pass over the cache, returns up to maxCount buildable IDs (cheapest first).
-- CanConstruct already rejects buildings that are in the city's queue, so no
-- separate "already queued" bookkeeping is needed.
local function FindBuildings(city, maxCount)
    local found = {}
    if maxCount <= 0 then return found end
    local list = GetBuildingCache()
    for i = 1, #list do
        local id = list[i].id
        if city:CanConstruct(id) then
            found[#found + 1] = id
            if #found >= maxCount then break end
        end
    end
    return found
end

local function SetFocus(city, focus)
    if city:GetFocusType() ~= focus then
        city:SetFocusType(focus)
    end
end

local function HandlePuppet(city)
    local queueLen  = city:GetOrderQueueLength()
    local onProcess = queueLen > 0 and city:IsProductionProcess()

    -- already busy with a full queue of real orders: nothing to do
    if queueLen >= DEPTH and not onProcess then
        SetFocus(city, FOCUS_PROD)
        return
    end

    -- a Wealth process gets cleared if we find real work, so it doesn't count toward depth
    local usedSlots = onProcess and 0 or queueLen
    local picks = FindBuildings(city, DEPTH - usedSlots)

    if #picks == 0 then
        if queueLen == 0 or onProcess then
            SetFocus(city, FOCUS_GOLD)
            if queueLen == 0 and PROCESS_WEALTH then
                city:PushOrder(OrderTypes.ORDER_MAINTAIN, PROCESS_WEALTH.ID, -1, false, false, true)
            end
        else
            SetFocus(city, FOCUS_PROD) -- still finishing what's already queued
        end
        return
    end

    SetFocus(city, FOCUS_PROD)
    if onProcess then
        city:ClearOrderQueue()
    end

    for i = 1, #picks do
        city:PushOrder(OrderTypes.ORDER_CONSTRUCT, picks[i], -1, false, false, true)
    end
end

local function PuppetBuilder_DoTurn(playerID)
    -- the player ID offset spreads players across different turns
    if (Game.GetGameTurn() + playerID) % INTERVAL ~= 0 then return end

    local player = Players[playerID]
    if not player or not player:IsAlive() or player:IsMinorCiv() or player:IsBarbarian() then return end
    if CONFIG.HUMANS_ONLY and not player:IsHuman() then return end

    for city in player:Cities() do
        if city:IsPuppet() and not city:IsRazing() then
            local ok, err = pcall(HandlePuppet, city)
            if not ok then
                print("PuppetBuilder error (" .. tostring(city:GetName()) .. "): " .. tostring(err))
            end
        end
    end
end

GameEvents.PlayerDoTurn.Add(PuppetBuilder_DoTurn)