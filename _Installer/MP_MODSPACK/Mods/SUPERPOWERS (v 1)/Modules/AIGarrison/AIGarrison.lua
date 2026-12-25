-- GarrisonRally_NoDLL.lua
-- On each AI turn: if a human at war has a land combat unit next to one of the
-- AI's cities, infantry defenders spawn around that city.
-- Multiplayer: game core event only, no random numbers, fixed scan order.
-- Cooldown is kept in the city plot's ScriptData, so it is part of the save.

-- CONFIG (must be identical for every player)
local DEFENDERS      = 4   -- units per rally
local COOLDOWN_TURNS = 15  -- per city, per owner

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

-- civType -> { unitClass = unitType, or false if the civ cannot build it }
local overrides = {}
for row in GameInfo.Civilization_UnitClassOverrides() do
    local civ = overrides[row.CivilizationType] or {}
    civ[row.UnitClassType] = row.UnitType or false
    overrides[row.CivilizationType] = civ
end

-- The configured units for an era, resolved for this civ
local function EraUnits(player, era)
    local civUnits = overrides[GameInfo.Civilizations[player:GetCivilizationType()].Type] or {}
    local units = {}

    for _, className in ipairs(ERA_UNITS[GameInfo.Eras[era].Type] or {}) do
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
    return units
end

-- Returns the ID of a human with a land combat unit next to the city
local function AdjacentAttacker(city, team)
    for direction = 0, DirectionTypes.NUM_DIRECTION_TYPES - 1 do
        local plot = Map.PlotDirection(city:GetX(), city:GetY(), direction)
        if plot then
            for i = 0, plot:GetNumUnits() - 1 do
                local unit = plot:GetUnit(i)
                if unit and unit:IsCombatUnit() and not unit:IsEmbarked()
                    and unit:GetDomainType() == DomainTypes.DOMAIN_LAND
                then
                    local player = Players[unit:GetOwner()]
                    if player:IsHuman() and team:IsAtWar(player:GetTeam()) then
                        return unit:GetOwner()
                    end
                end
            end
        end
    end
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

-- Spawns on the nearest free tiles and returns how many units were created
local function SpawnDefenders(city, owner, units)
    local cx, cy = city:GetX(), city:GetY()
    local areaID = city:Plot():GetArea()
    local spawned = 0
    local names = {}

    for ring = 1, SPAWN_RADIUS do
        for dx = -SPAWN_RADIUS, SPAWN_RADIUS do
            for dy = -SPAWN_RADIUS, SPAWN_RADIUS do
                if spawned >= DEFENDERS then return spawned, names end
                local unit = units[spawned % #units + 1]
                local plot = Map.PlotXYWithRangeCheck(cx, cy, dx, dy, SPAWN_RADIUS)
                if plot
                    and Map.PlotDistance(cx, cy, plot:GetX(), plot:GetY()) == ring
                    and CanSpawnOn(plot, owner:GetID(), areaID)
                    and owner:InitUnit(unit.ID, plot:GetX(), plot:GetY(), GameInfoTypes.UNITAI_DEFENSE)
                then
                    spawned = spawned + 1
                    local name = Locale.ConvertTextKey(unit.Description)
                    if not names[name] then
                        names[name] = true
                        names[#names + 1] = name
                    end
                end
            end
        end
    end
    return spawned, names
end

local function Rally(city, owner, attackerID)
    -- the more advanced of the two sides decides the era
    local era = math.max(owner:GetCurrentEra(), Players[attackerID]:GetCurrentEra())
    local units = EraUnits(owner, era)
    if #units == 0 then return end

    local spawned, names = SpawnDefenders(city, owner, units)
    if spawned == 0 then return end -- no room: try again next turn

    local plot = city:Plot()
    local otherData = string.gsub(plot:GetScriptData() or "", PATTERN, "")
    plot:SetScriptData(otherData .. "[GarrisonRally:" .. owner:GetID() .. ":" .. Game.GetGameTurn() .. "]")

    Players[attackerID]:AddNotification(NotificationTypes.NOTIFICATION_GENERIC,
        "The garrison of " .. city:GetName() .. " has rallied out to defend it: "
            .. spawned .. " x " .. table.concat(names, ", ") .. ".",
        "City garrison rallies!", city:GetX(), city:GetY())
end

local function CheckCities(playerID)
    local owner = Players[playerID]
    if not owner or not owner:IsAlive() or owner:IsHuman() or owner:IsBarbarian() then return end

    local team = Teams[owner:GetTeam()]
    for city in owner:Cities() do
        if not OnCooldown(city:Plot(), playerID) then
            local attackerID = AdjacentAttacker(city, team)
            if attackerID then
                Rally(city, owner, attackerID)
            end
        end
    end
end

GameEvents.PlayerDoTurn.Add(function(playerID)
    local ok, err = pcall(CheckCities, playerID)
    if not ok then print("GarrisonRally error: " .. tostring(err)) end
end)