-- GarrisonRally_NoDLL.lua
-- On each AI turn: if an enemy at war has a land combat unit next to one of the
-- AI's cities, infantry defenders spawn around that city.
-- Multiplayer: game core event only, no random numbers, fixed scan order.
-- Cooldown is kept in the city plot's ScriptData, so it is part of the save.

-- CONFIG (must be identical for every player)
local COOLDOWN_TURNS = 15  -- per city, per owner

-- A city taken from another player (conquest, trade, gift) cannot rally until
-- it has been held this many turns. Cities the owner founded are never blocked.
-- Cities in resistance or being razed never rally.
local CONQUEST_DELAY_TURNS = 50

-- true  = garrisons rally only against human players
-- false = also against other AI civs and city-states (never barbarians)
local HUMANS_ONLY = true

-- Temporary garrisons: a rallied unit is disbanded after this many of its
-- owner's turns with no enemy nearby. 0 = garrisons are permanent.
local DISBAND_AFTER_QUIET_TURNS = 10
local THREAT_RADIUS = 2 -- how close (in tiles) an enemy counts as "nearby"

-- Garrison units look for nearby enemies (and can be disbanded) only once
-- every this many turns. AIs take turns on different checks to spread the load.
local THREAT_CHECK_INTERVAL = 5

-- Most rallied units one AI can have alive at once (0 = no limit)
local MAX_GARRISON_UNITS = 10

-- First era in which garrisons rally (inclusive). The era checked is that of
-- the more advanced side: the city owner or the attacker.
local START_ERA = "ERA_ANCIENT"

-- Defenders per rally in each era (0 = none in that era)
local ERA_DEFENDERS = {
    ERA_ANCIENT     = 0,
    ERA_CLASSICAL   = 0,
    ERA_MEDIEVAL    = 0,
    ERA_RENAISSANCE = 1,
    ERA_INDUSTRIAL  = 1,
    ERA_MODERN      = 2,
    ERA_WORLDWAR    = 2,
    ERA_POSTMODERN  = 2, -- Atomic
    ERA_INFORMATION = 2,
    ERA_FUTURE      = 2, -- Information
}

-- Unit classes spawned in each era. With several, spawns alternate between them.
-- A civ's unique unit replaces the class automatically.
local ERA_UNITS = {
    ERA_ANCIENT     = { "UNITCLASS_WARRIOR", "UNITCLASS_SPEARMAN" },
    ERA_CLASSICAL   = { "UNITCLASS_SPEARMAN" },
    ERA_MEDIEVAL    = { "UNITCLASS_PIKEMAN" },
    ERA_RENAISSANCE = { "UNITCLASS_MUSKETMAN" },
    ERA_INDUSTRIAL  = { "UNITCLASS_RIFLEMAN" },
    ERA_MODERN      = { "UNITCLASS_GREAT_WAR_INFANTRY" },
    ERA_POSTMODERN  = { "UNITCLASS_INFANTRY" },            -- Atomic
    ERA_FUTURE      = { "UNITCLASS_MECHANIZED_INFANTRY" }, -- Information
}

local SPAWN_RADIUS = 2
local PATTERN = "%[GarrisonRally:(%d+):(%d+)%]"
-- tag on each temporary unit: owner ID, last turn an enemy was nearby
local UNIT_PATTERN = "%[GarrisonUnit:(%d+):(%d+)%]"

local function TagUnit(unit, ownerID, turn)
    local otherData = string.gsub(unit:GetScriptData() or "", UNIT_PATTERN, "")
    unit:SetScriptData(otherData .. "[GarrisonUnit:" .. ownerID .. ":" .. turn .. "]")
end

-- A mistyped number would otherwise raise an error for every city every turn
local function Whole(value, default, lowest, highest)
    value = tonumber(value) or default
    return math.max(lowest, math.min(highest, math.floor(value)))
end
COOLDOWN_TURNS            = Whole(COOLDOWN_TURNS, 15, 0, 1000)
CONQUEST_DELAY_TURNS      = Whole(CONQUEST_DELAY_TURNS, 20, 0, 1000)
DISBAND_AFTER_QUIET_TURNS = Whole(DISBAND_AFTER_QUIET_TURNS, 10, 0, 1000)
THREAT_RADIUS             = Whole(THREAT_RADIUS, 3, 1, 5)
MAX_GARRISON_UNITS        = Whole(MAX_GARRISON_UNITS, 30, 0, 1000)
THREAT_CHECK_INTERVAL     = Whole(THREAT_CHECK_INTERVAL, 5, 1, 100)
for eraName, count in pairs(ERA_DEFENDERS) do
    ERA_DEFENDERS[eraName] = Whole(count, 0, 0, 18) -- 18 tiles in radius 2
end

-- Each distinct error is logged once, so a repeating fault cannot flood Lua.log
local logged = {}
local function LogError(where, err)
    local message = "GarrisonRally " .. where .. " error: " .. tostring(err)
    if not logged[message] then
        logged[message] = true
        print(message)
    end
end

-- Config checks: a typo is reported in Lua.log instead of failing silently
local startEraID = GameInfoTypes[START_ERA]
if not startEraID then
    print("GarrisonRally: unknown START_ERA " .. tostring(START_ERA) .. ", using the first era")
    startEraID = 0
end
for eraName, classes in pairs(ERA_UNITS) do -- warnings only, order is irrelevant
    if not GameInfo.Eras[eraName] then
        print("GarrisonRally: unknown era " .. eraName)
    end
    for _, className in ipairs(classes) do
        if not GameInfo.UnitClasses[className] then
            print("GarrisonRally: unknown unit class " .. className)
        end
    end
end

-- civType -> { unitClass = unitType, or false if the civ cannot build it }
local overrides = {}
for row in GameInfo.Civilization_UnitClassOverrides() do
    local civ = overrides[row.CivilizationType] or {}
    civ[row.UnitClassType] = row.UnitType or false
    overrides[row.CivilizationType] = civ
end

-- The configured units for an era, resolved once per civ and era
local unitCache = {}

local function EraUnits(player, eraName)
    local civ = GameInfo.Civilizations[player:GetCivilizationType()]
    if not civ then return {} end

    local key = civ.Type .. "|" .. eraName
    if unitCache[key] then return unitCache[key] end

    local civUnits = overrides[civ.Type] or {}
    local units = {}
    for _, className in ipairs(ERA_UNITS[eraName] or {}) do
        local class = GameInfo.UnitClasses[className]
        local unitType = civUnits[className]
        if unitType == nil and class then
            unitType = class.DefaultUnit
        end
        local unit = unitType and GameInfo.Units[unitType]
        if unit then
            units[#units + 1] = unit
        end
    end
    unitCache[key] = units
    return units
end

-- Players at war with this team that count as threats (nil if none)
local function Enemies(team)
    local enemies
    -- MAX_CIV_PLAYERS covers major civs and city-states, not barbarians
    for playerID = 0, GameDefines.MAX_CIV_PLAYERS - 1 do
        local player = Players[playerID]
        if player and player:IsAlive() and (player:IsHuman() or not HUMANS_ONLY)
            and team:IsAtWar(player:GetTeam())
        then
            enemies = enemies or {}
            enemies[playerID] = true
        end
    end
    return enemies
end

-- ID of the owner of an enemy land combat unit on the plot, if any
local function EnemyOnPlot(plot, enemies)
    for i = 0, plot:GetNumUnits() - 1 do
        local unit = plot:GetUnit(i)
        if unit and enemies[unit:GetOwner()] and not unit:IsDelayedDeath()
            and unit:IsCombatUnit()
            and not unit:IsEmbarked()
            and unit:GetDomainType() == DomainTypes.DOMAIN_LAND
        then
            return unit:GetOwner()
        end
    end
end

-- Returns the ID of an enemy with a land combat unit next to the city
local function AdjacentAttacker(city, enemies)
    local x, y = city:GetX(), city:GetY()
    for direction = 0, DirectionTypes.NUM_DIRECTION_TYPES - 1 do
        local plot = Map.PlotDirection(x, y, direction)
        local attackerID = plot and EnemyOnPlot(plot, enemies)
        if attackerID then return attackerID end
    end
end

local function EnemyNear(unit, enemies)
    local x, y = unit:GetX(), unit:GetY()
    for dx = -THREAT_RADIUS, THREAT_RADIUS do
        for dy = -THREAT_RADIUS, THREAT_RADIUS do
            local plot = Map.PlotXYWithRangeCheck(x, y, dx, dy, THREAT_RADIUS)
            if plot and EnemyOnPlot(plot, enemies) then return true end
        end
    end
    return false
end

-- Refreshes this owner's temporary units and disbands those quiet for too long
local function UpdateGarrisons(owner, enemies, checkTurn)
    local ownerID, turn = owner:GetID(), Game.GetGameTurn()
    local expired = {}
    local alive = 0

    for unit in owner:Units() do
        local taggedID, lastThreat = string.match(unit:GetScriptData() or "", UNIT_PATTERN)
        -- a unit gifted or passed to someone else is left alone
        if tonumber(taggedID) == ownerID and not unit:IsDelayedDeath() then
            alive = alive + 1
            if checkTurn then
                if enemies and EnemyNear(unit, enemies) then
                    if tonumber(lastThreat) ~= turn then
                        TagUnit(unit, ownerID, turn)
                    end
                elseif turn - tonumber(lastThreat) >= DISBAND_AFTER_QUIET_TURNS then
                    expired[#expired + 1] = unit
                end
            end
        end
    end

    -- killed after the loop, so the unit list is not changed while reading it
    for _, unit in ipairs(expired) do
        unit:Kill(false, -1)
    end
    return alive - #expired
end

local function RecentlyAcquired(city)
    return city:GetPreviousOwner() ~= -1
        and Game.GetGameTurn() - city:GetGameTurnAcquired() < CONQUEST_DELAY_TURNS
end

local function OnCooldown(plot, ownerID)
    local owner, turn = string.match(plot:GetScriptData() or "", PATTERN)
    return tonumber(owner) == ownerID
        and Game.GetGameTurn() - tonumber(turn) < COOLDOWN_TURNS
end

local function CanSpawnOn(plot, ownerID, areaID)
    local plotOwner = plot:GetOwner()
    return (plotOwner == -1 or plotOwner == ownerID)
        and plot:GetArea() == areaID
        and plot:GetNumUnits() == 0
        and not (plot:IsWater() or plot:IsMountain() or plot:IsImpassable() or plot:IsCity())
end

-- Spawns on the nearest free tiles; returns the count and the unit names
local function SpawnDefenders(city, owner, units, wanted)
    local cx, cy = city:GetX(), city:GetY()
    local areaID = city:Plot():GetArea()
    local ownerID = owner:GetID()
    local spawned = 0
    local names, seen = {}, {}

    for ring = 1, SPAWN_RADIUS do
        for dx = -ring, ring do
            for dy = -ring, ring do
                if spawned >= wanted then return spawned, names end
                local plot = Map.PlotXYWithRangeCheck(cx, cy, dx, dy, ring)
                if plot
                    and Map.PlotDistance(cx, cy, plot:GetX(), plot:GetY()) == ring
                    and CanSpawnOn(plot, ownerID, areaID)
                then
                    local unit = units[spawned % #units + 1]
                    local newUnit = owner:InitUnit(unit.ID, plot:GetX(), plot:GetY(), GameInfoTypes.UNITAI_DEFENSE)
                    if newUnit then
                        TagUnit(newUnit, ownerID, Game.GetGameTurn())
                        spawned = spawned + 1
                        local name = Locale.ConvertTextKey(unit.Description)
                        if not seen[name] then
                            seen[name] = true
                            names[#names + 1] = name
                        end
                    end
                end
            end
        end
    end
    return spawned, names
end

local function Rally(city, owner, attackerID, room)
    -- the more advanced of the two sides decides the era
    local eraID = math.max(owner:GetCurrentEra(), Players[attackerID]:GetCurrentEra())
    if eraID < startEraID then return 0 end

    local era = GameInfo.Eras[eraID]
    if not era then return 0 end

    local wanted = math.min(ERA_DEFENDERS[era.Type] or 0, room)
    if wanted <= 0 then return 0 end

    local units = EraUnits(owner, era.Type)
    if #units == 0 then return 0 end

    -- Start the cooldown BEFORE spawning, so an error part way through can
    -- never cause a new wave every turn
    local plot = city:Plot()
    local oldData = plot:GetScriptData() or ""
    local otherData = string.gsub(oldData, PATTERN, "")
    plot:SetScriptData(otherData .. "[GarrisonRally:" .. owner:GetID() .. ":" .. Game.GetGameTurn() .. "]")

    local spawned, names = SpawnDefenders(city, owner, units, wanted)
    if spawned == 0 then
        plot:SetScriptData(oldData) -- no room: try again next turn
        return 0
    end

    local attacker = Players[attackerID]
    if not attacker:IsHuman() then return 0 end

    attacker:AddNotification(NotificationTypes.NOTIFICATION_GENERIC,
        "The garrison of " .. city:GetName() .. " has rallied out to defend it: "
            .. spawned .. " x " .. table.concat(names, ", ") .. ".",
        "City garrison rallies!", city:GetX(), city:GetY())
    return spawned
end

-- Returns how many units rallied
local function CheckCity(city, owner, enemies, room)
    if city:IsResistance() or city:IsRazing() or RecentlyAcquired(city)
        or OnCooldown(city:Plot(), owner:GetID())
    then
        return 0
    end

    local attackerID = AdjacentAttacker(city, enemies)
    if not attackerID then return 0 end
    return Rally(city, owner, attackerID, room)
end

local function CheckCities(playerID)
    local owner = Players[playerID]
    if not owner or not owner:IsAlive() or owner:IsHuman() or owner:IsBarbarian() then return end

    local enemies = Enemies(Teams[owner:GetTeam()])

    -- runs in peacetime too, so leftover garrisons still expire
    local alive = 0
    local checkTurn = DISBAND_AFTER_QUIET_TURNS > 0
        and (Game.GetGameTurn() + playerID) % THREAT_CHECK_INTERVAL == 0
    if checkTurn or (MAX_GARRISON_UNITS > 0 and enemies) then
        local ok, result = pcall(UpdateGarrisons, owner, enemies, checkTurn)
        if ok then
            alive = result
        else
            LogError("disband", result)
        end
    end

    if not enemies then return end -- no threats: skip every city

    local room = math.huge
    if MAX_GARRISON_UNITS > 0 then room = MAX_GARRISON_UNITS - alive end

    for city in owner:Cities() do
        if room <= 0 then break end -- at the cap
        -- one failing city does not stop the rest
        local ok, result = pcall(CheckCity, city, owner, enemies, room)
        if ok then
            room = room - result
        else
            LogError("city", result)
        end
    end
end

GameEvents.PlayerDoTurn.Add(function(playerID)
    local ok, err = pcall(CheckCities, playerID)
    if not ok then LogError("turn", err) end
end)

-- An upgrade replaces the unit, so carry the tag over to the new one.
-- This event is fired by the custom DLL.
if GameEvents.UnitUpgraded then
    GameEvents.UnitUpgraded.Add(function(playerID, oldUnitID, newUnitID)
        local ok, err = pcall(function()
            local player = Players[playerID]
            local oldUnit = player and player:GetUnitByID(oldUnitID)
            local newUnit = player and player:GetUnitByID(newUnitID)
            if oldUnit and newUnit then
                local tag = string.match(oldUnit:GetScriptData() or "", "%[GarrisonUnit:%d+:%d+%]")
                if tag then newUnit:SetScriptData((newUnit:GetScriptData() or "") .. tag) end
            end
        end)
        if not ok then LogError("upgrade", err) end
    end)
end