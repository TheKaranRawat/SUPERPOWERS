-- AIParadrop.lua
-- AI paratrooper attacks on human players (Civ V, G&K / BNW).
--
-- Determinism rules followed here (keep them if you edit this file):
--   * No random numbers at all.
--   * No pairs() in game logic; only ordered arrays with full tie-breaks.
--   * No saved or cached state between turns (cooldown comes from the turn number).
--   * Game state never depends on which machine is running the script.

----------------------------------------------------------------------------
-- CONFIG (every player in a multiplayer game needs identical values)
----------------------------------------------------------------------------
local CONFIG = {
    DEBUG = false,

    -- Timing
    FIRST_TURN = 1,          -- no drops before this turn
    COOLDOWN_TURNS = 10,     -- drops happen only on every Nth turn (1 = every turn)

    -- City targets
    CITY_DROP_RANGE = 10,    -- target city must be this close to one of the AI's cities
    AI_SUPPORT_RADIUS = 5,   -- "AI units are nearby" means within this many tiles...
    AI_SUPPORT_MIN = 3,      -- ...and at least this many AI land military units

    -- Unit targets
    UNIT_CITY_RADIUS = 4,    -- target unit must be this close to one of the player's cities
    UNIT_MIN_CLUSTER = 4,    -- player needs this many land military units in that radius
    UNIT_NEEDS_DROP_RANGE = false, -- true = unit targets also obey CITY_DROP_RANGE

    PREFER = "CITY",         -- which to try first: "CITY" or "UNIT"

    -- Landing
    SPAWN_RINGS = 2,         -- 1 = adjacent tiles only; 2 = may spill into the next ring
    MIN_DROP = 2,            -- cancel if fewer than this many tiles are free

    -- Drop size. Whose city count picks the tier: "ATTACKER" or "TARGET"
    CITY_COUNT_FROM = "ATTACKER",
    DEFAULT_DROP_SIZE = 4,

    -- Per era (the ATTACKER's era). An era that is not listed gets no drops.
    --   units: unit types, used in rotation (mix them if you like)
    --   sizes: { minimum cities, paratroopers }, in ascending order of cities.
    --          Leave sizes out to use DEFAULT_DROP_SIZE.
    ERAS = {
        ERA_MODERN = {
            units = { "UNIT_PARATROOPER" },
            sizes = { {1, 4}, {3, 5}, {5, 6} },
        },
        ERA_POSTMODERN = {   -- shown in game as the Atomic Era
            units = { "UNIT_PARATROOPER" },
            sizes = { {1, 4}, {3, 5}, {5, 6} },
        },
        ERA_FUTURE = {       -- shown in game as the Information Era
            units = { "UNIT_XCOM_SQUAD" },
            sizes = { {1, 4}, {3, 5}, {5, 6} },
        },
    },
}

----------------------------------------------------------------------------
-- Helpers
----------------------------------------------------------------------------
local function log(msg)
    if CONFIG.DEBUG then print("[AIParadrop] " .. msg) end
end

local function distance(a, b)
    return Map.PlotDistance(a.x, a.y, b.x, b.y)
end

local function countWithin(list, centre, radius)
    local n = 0
    for i = 1, #list do
        if distance(list[i], centre) <= radius then n = n + 1 end
    end
    return n
end

local function getCities(player)
    local list = {}
    for city in player:Cities() do
        list[#list + 1] = {
            id = city:GetID(), x = city:GetX(), y = city:GetY(),
            damage = city:GetDamage(), name = city:GetName(),
        }
    end
    table.sort(list, function(a, b) return a.id < b.id end)
    return list
end

-- Land combat units only: no ships, air units, civilians or embarked units
local function isLandMilitary(unit)
    return unit:IsCombatUnit() and not unit:IsEmbarked()
       and unit:GetDomainType() == DomainTypes.DOMAIN_LAND
end

local function getLandMilitary(player)
    local list = {}
    for unit in player:Units() do
        if isLandMilitary(unit) then
            list[#list + 1] = { id = unit:GetID(), x = unit:GetX(), y = unit:GetY() }
        end
    end
    return list
end

local function inDropRange(target, aiCities)
    for i = 1, #aiCities do
        if distance(target, aiCities[i]) <= CONFIG.CITY_DROP_RANGE then return true end
    end
    return false
end

----------------------------------------------------------------------------
-- Landing tiles
----------------------------------------------------------------------------
local function canLandOn(plot, aiID, aiTeam, victimID)
    if plot:IsWater() or plot:IsMountain() or plot:IsImpassable() or plot:IsCity() then
        return false
    end
    if plot:GetNumUnits() > 0 then return false end

    -- Never drop into a third party's territory
    local owner = plot:GetOwner()
    if owner == -1 or owner == aiID or owner == victimID then return true end
    return aiTeam:IsAtWar(Players[owner]:GetTeam())
end

-- Fixed scan order (ring, dx, dy) gives the same tiles on every machine
local function findLandingPlots(target, wanted, aiID, aiTeam, victimID)
    local found = {}
    for ring = 1, CONFIG.SPAWN_RINGS do
        for dx = -ring, ring do
            for dy = -ring, ring do
                local plot = Map.PlotXYWithRangeCheck(target.x, target.y, dx, dy, ring)
                if plot
                   and Map.PlotDistance(target.x, target.y, plot:GetX(), plot:GetY()) == ring
                   and canLandOn(plot, aiID, aiTeam, victimID) then
                    found[#found + 1] = plot
                    if #found >= wanted then return found end
                end
            end
        end
    end
    return found
end

----------------------------------------------------------------------------
-- Target selection
----------------------------------------------------------------------------
local function byScore(a, b)
    if a.score ~= b.score then return a.score > b.score end
    if a.damage ~= b.damage then return a.damage > b.damage end
    return a.id < b.id
end

-- Score = number of supporting AI units, then most damaged city
local function cityTargets(victimCities, aiCities, aiUnits)
    local list = {}
    for i = 1, #victimCities do
        local c = victimCities[i]
        if inDropRange(c, aiCities) then
            local support = countWithin(aiUnits, c, CONFIG.AI_SUPPORT_RADIUS)
            if support >= CONFIG.AI_SUPPORT_MIN then
                list[#list + 1] = {
                    kind = "CITY", id = c.id, x = c.x, y = c.y,
                    score = support, damage = c.damage, name = c.name,
                }
            end
        end
    end
    table.sort(list, byScore)
    return list
end

-- Score = size of the defending cluster, then most damaged unit
local function unitTargets(victim, victimCities, aiCities)
    local military = getLandMilitary(victim)

    -- Count once per city, not once per unit
    local clusters = {}
    for i = 1, #victimCities do
        local c = victimCities[i]
        local n = countWithin(military, c, CONFIG.UNIT_CITY_RADIUS)
        if n >= CONFIG.UNIT_MIN_CLUSTER then
            clusters[#clusters + 1] = { city = c, size = n }
        end
    end
    local list = {}
    if #clusters == 0 then return list end

    local victimID = victim:GetID()
    for unit in victim:Units() do
        local plot = unit:GetPlot()
        if plot and plot:GetOwner() == victimID and not plot:IsWater()
           and isLandMilitary(unit) then
            local t = { kind = "UNIT", id = unit:GetID(), x = unit:GetX(), y = unit:GetY(),
                        damage = unit:GetDamage(), score = 0 }
            for i = 1, #clusters do
                local cl = clusters[i]
                if distance(t, cl.city) <= CONFIG.UNIT_CITY_RADIUS and cl.size > t.score then
                    t.score, t.name = cl.size, cl.city.name
                end
            end
            if t.score > 0
               and (not CONFIG.UNIT_NEEDS_DROP_RANGE or inDropRange(t, aiCities)) then
                list[#list + 1] = t
            end
        end
    end
    table.sort(list, byScore)
    return list
end

----------------------------------------------------------------------------
-- The drop
----------------------------------------------------------------------------
local function dropSize(eraCfg, cityCount)
    local size = CONFIG.DEFAULT_DROP_SIZE
    if eraCfg.sizes then
        for i = 1, #eraCfg.sizes do
            if cityCount >= eraCfg.sizes[i][1] then size = eraCfg.sizes[i][2] end
        end
    end
    return size
end

local function alert(ai, victim, target, count)
    local where = (target.kind == "CITY") and target.name
                  or ("your forces near " .. target.name)
    local title = "Enemy paratroopers!"
    local text = string.format("%s has dropped %d paratrooper unit(s) next to %s!",
                               ai:GetCivilizationShortDescription(), count, where)

    -- The notification belongs to the victim, so this is safe on every machine
    victim:AddNotification(NotificationTypes.NOTIFICATION_GENERIC,
                           text, title, target.x, target.y)

    -- On-screen banner: display only, so checking the local player is safe
    if victim:GetID() == Game.GetActivePlayer() then
        Events.GameplayAlertMessage(text)
    end
end

local function tryAttack(ai, victim, eraCfg, unitTypes, aiCities, aiUnits)
    local aiID, victimID = ai:GetID(), victim:GetID()
    local aiTeam = Teams[ai:GetTeam()]
    local victimCities = getCities(victim)
    if #victimCities == 0 then return false end

    local cityCount = (CONFIG.CITY_COUNT_FROM == "TARGET") and #victimCities or #aiCities
    local size = dropSize(eraCfg, cityCount)
    if size <= 0 then return false end
    local minimum = math.min(CONFIG.MIN_DROP, size)

    local order = (CONFIG.PREFER == "UNIT") and { "UNIT", "CITY" } or { "CITY", "UNIT" }
    for o = 1, #order do
        local targets
        if order[o] == "CITY" then
            targets = cityTargets(victimCities, aiCities, aiUnits)
        else
            targets = unitTargets(victim, victimCities, aiCities)
        end

        for i = 1, #targets do
            local target = targets[i]
            local plots = findLandingPlots(target, size, aiID, aiTeam, victimID)
            if #plots >= minimum then
                for p = 1, #plots do
                    local unitType = unitTypes[(p - 1) % #unitTypes + 1]
                    ai:InitUnit(unitType, plots[p]:GetX(), plots[p]:GetY(),
                                UnitAITypes.UNITAI_ATTACK)
                end
                alert(ai, victim, target, #plots)
                log(string.format("player %d -> player %d: %d units at %d,%d (%s)",
                    aiID, victimID, #plots, target.x, target.y, target.kind))
                return true
            end
        end
    end
    return false
end

----------------------------------------------------------------------------
-- Turn hook
----------------------------------------------------------------------------
local function resolveEra(ai)
    local era = GameInfo.Eras[ai:GetCurrentEra()]
    local cfg = era and CONFIG.ERAS[era.Type]
    if not cfg then return nil end

    local types = {}
    for i = 1, #cfg.units do
        local id = GameInfoTypes[cfg.units[i]]
        if id then
            types[#types + 1] = id
        else
            print("[AIParadrop] Unknown unit type in CONFIG: " .. cfg.units[i])
        end
    end
    if #types == 0 then return nil end
    return cfg, types
end

local function onPlayerDoTurn(playerID)
    -- Cheapest checks first: most calls end here
    if playerID >= GameDefines.MAX_MAJOR_CIVS then return end  -- no city-states/barbarians
    local turn = Game.GetGameTurn()
    if turn < CONFIG.FIRST_TURN then return end
    -- All AIs share the same drop turns: 10, 20, 30...
    if turn % math.max(1, CONFIG.COOLDOWN_TURNS) ~= 0 then return end

    local ai = Players[playerID]
    if not ai or ai:IsHuman() or not ai:IsAlive() then return end

    local aiTeam = Teams[ai:GetTeam()]
    local enemies = {}
    for id = 0, GameDefines.MAX_MAJOR_CIVS - 1 do
        local p = Players[id]
        if p and p:IsHuman() and p:IsAlive() and aiTeam:IsAtWar(p:GetTeam()) then
            enemies[#enemies + 1] = p
        end
    end
    if #enemies == 0 then return end

    local eraCfg, unitTypes = resolveEra(ai)
    if not eraCfg then return end

    local aiCities = getCities(ai)
    if #aiCities == 0 then return end
    local aiUnits = getLandMilitary(ai)

    -- One drop per AI per turn; rotate which human is considered first
    local start = math.floor(turn / math.max(1, CONFIG.COOLDOWN_TURNS)) % #enemies
    for n = 0, #enemies - 1 do
        local victim = enemies[(start + n) % #enemies + 1]
        if tryAttack(ai, victim, eraCfg, unitTypes, aiCities, aiUnits) then return end
    end
end

GameEvents.PlayerDoTurn.Add(onPlayerDoTurn)
print("[AIParadrop] loaded")