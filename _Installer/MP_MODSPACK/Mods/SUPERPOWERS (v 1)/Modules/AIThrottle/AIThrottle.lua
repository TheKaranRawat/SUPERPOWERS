-- AIUnitThrottle.lua
-- Staggered movement throttle for AI units, scaled by proximity, hostility toward humans,
-- empire size, unit role, war status, and whether a human military unit is in the AI's land.
--
-- DETERMINISM: every decision is a pure function of current game state (turn number, unit IDs,
-- player/team state). No randomness, no wall-clock time, no iteration over unordered tables
-- at runtime, and no memory that carries over between turns, so a client that loads a save
-- or reconnects mid-game computes exactly what an uninterrupted client computes.
-- The only module-level state is scratch buffers that are fully rewritten on every call, and
-- (only if INTRUDER_SHARED_SCAN = true) a per-turn snapshot of human units.

local DEBUG                 = true  -- logging is local-only and never affects game state

-- Base intervals (1 = never throttled; higher = more aggressive)
local DEFAULT_INTERVAL      = 5      -- AI with no relevant human relationship
local USE_BORDER_CHECK      = false
local BORDER_INTERVAL       = 3      -- max interval for an AI near a human (lower = freer)
local BORDER_DISTANCE       = 10     -- hexes between any AI city and any human city
local DENOUNCE_INTERVAL     = 3      -- AI has denounced a human
local NO_CONTACT_INTERVAL   = 4      -- AI has not met any living human: nearly idle
local COUNT_CITY_STATE_WARS = false   -- true = city-state wars count as "at war" for the AI-war settings

-- Tiny AI -----------------------------------------------------------
-- An AI with fewer units than this is never throttled. 0 = disable the rule.
local MIN_UNITS_TO_THROTTLE = 10

-- War handling ------------------------------------------------------
-- AI_WAR_INTERVAL: interval used while the AI is at war, but NOT with a human
--   (AI-vs-AI / city-state wars). 1 = no throttling during AI wars.
--   If WAR_SPLIT_VS_AI is false it applies to ALL of the AI's units.
--   If WAR_SPLIT_VS_AI is true it applies only to units INSIDE the AI's own borders.
local AI_WAR_INTERVAL       = 3

-- WAR_SPLIT_VS_AI: during an AI-vs-AI / city-state war, units OUTSIDE the AI's own
--   borders always run at full speed; units inside its borders use AI_WAR_INTERVAL.
local WAR_SPLIT_VS_AI       = true

-- WAR_SPLIT_VS_HUMAN: false = war with a human means FULL SPEED for every unit (safest).
--   true  = same border split as above, but inside-border units use HUMAN_WAR_INTERVAL.
local WAR_SPLIT_VS_HUMAN    = false
local HUMAN_WAR_INTERVAL    = 2      -- only used when WAR_SPLIT_VS_HUMAN = true

-- Human intruder rule -----------------------------------------------
-- While a human MILITARY unit stands on a plot owned by an AI, that AI's units are
-- not throttled.
--   INTRUDER_LOCAL = true : only AI units within INTRUDER_RADIUS hexes of an intruder
--                           run at full speed; the rest of the empire stays throttled.
--   INTRUDER_LOCAL = false: the whole AI runs at full speed.
local INTRUDER_DISABLES_THROTTLE = true
local INTRUDER_LOCAL             = true
local INTRUDER_RADIUS            = 6      -- hexes; only used when INTRUDER_LOCAL = true
local INTRUDER_COMBAT_ONLY       = true   -- ignore workers, caravans, settlers, etc.
local INTRUDER_REQUIRES_WAR      = false  -- true = only humans at war with that AI count
local INTRUDER_IGNORE_TYPES = {           -- never count these (scouts roam everywhere)
    "UNIT_SCOUT",
}

-- INTRUDER_SHARED_SCAN:
--   false = each AI scans human units itself, live (strictly stateless; default).
--   true  = the first AI each turn scans all human units once and the other AIs reuse that
--           snapshot (faster with many AIs). Still identical on every client that runs the
--           same turn from the start; it only differs from a live scan if a client is
--           loaded or reconnected in the middle of the turn-start AI processing.
local INTRUDER_SHARED_SCAN = false

-- Empire-size scaling: +1 interval step per N units, capped by MAX_INTERVAL
local UNITS_PER_EXTRA_STEP  = 50
local MAX_INTERVAL          = 6

-- Exemptions
local EXEMPT_TYPES = {
    "UNIT_CARAVAN", "UNIT_CARGO_SHIP",   -- trade units
    "UNIT_SETTLER",                      -- expansion shouldn't be delayed
    -- "UNIT_WORKER", "UNIT_WORKBOAT",   -- add back if you re-enable them
}
local EXEMPT_AIR      = false   -- aircraft/missiles (rebasing and intercepts)
local EXEMPT_EMBARKED = true    -- units mid-landing or at sea
local EXEMPT_DAMAGED  = true    -- hurt units are probably in danger, let them act

-- Per-role multiplier on the player's interval (non-combat units can wait longer)
local TYPE_MULTIPLIERS = {
    UNIT_WORKER            = 2,
    UNIT_WORKBOAT          = 2,
    UNIT_ARCHAEOLOGIST     = 2,
    UNIT_MISSIONARY        = 2,
    UNIT_INQUISITOR        = 2,
    UNIT_GREAT_WRITER      = 2,
    UNIT_GREAT_ARTIST      = 2,
    UNIT_GREAT_MUSICIAN    = 2,
    UNIT_GREAT_SCIENTIST   = 2,
    UNIT_GREAT_ENGINEER    = 2,
    UNIT_GREAT_MERCHANT    = 2,
    UNIT_GREAT_DIPLOMAT    = 2,
    UNIT_PROPHET           = 2,
}

-- Interval by the AI's approach toward a human (1 = never throttled)
local APPROACH_INTERVALS = {
    MAJOR_CIV_APPROACH_WAR       = 2,
    MAJOR_CIV_APPROACH_HOSTILE   = 2,
    MAJOR_CIV_APPROACH_DECEPTIVE = 3,
    MAJOR_CIV_APPROACH_GUARDED   = 4,
    MAJOR_CIV_APPROACH_AFRAID    = 4,
    MAJOR_CIV_APPROACH_NEUTRAL   = 5,
    MAJOR_CIV_APPROACH_FRIENDLY  = 6,
}

local Players, Teams, GameInfo, Game, Map = Players, Teams, GameInfo, Game, Map
local MAX_MAJOR        = GameDefines.MAX_MAJOR_CIVS
local MAX_CIV          = GameDefines.MAX_CIV_PLAYERS
local ACTIVITY_MISSION = ActivityTypes.ACTIVITY_MISSION
local DOMAIN_AIR       = DomainTypes.DOMAIN_AIR
local EXCLUDE_MINORS   = not COUNT_CITY_STATE_WARS
local floor            = math.floor

local Log = DEBUG and function(...) print("[AIThrottle]", ...) end or function() end

-- Lookup tables (built once at load from static data. pairs() order cannot matter here:
-- each entry is written to its own unique ID key.)
local EXEMPT = {}
for _, typeName in ipairs(EXEMPT_TYPES) do
    local info = GameInfo.Units[typeName]
    if info then EXEMPT[info.ID] = true
    else Log("Exempt type not found, skipped:", typeName) end
end

local INTRUDER_IGNORE = {}
for _, typeName in ipairs(INTRUDER_IGNORE_TYPES) do
    local info = GameInfo.Units[typeName]
    if info then INTRUDER_IGNORE[info.ID] = true
    else Log("Intruder-ignore type not found, skipped:", typeName) end
end

local TYPE_MULT = {}
for typeName, mult in pairs(TYPE_MULTIPLIERS) do
    local info = GameInfo.Units[typeName]
    if info then TYPE_MULT[info.ID] = mult
    else Log("Multiplier type not found, skipped:", typeName) end
end

local APPROACH = {}
if MajorCivApproachTypes then
    for name, interval in pairs(APPROACH_INTERVALS) do
        local id = MajorCivApproachTypes[name]
        if id ~= nil then APPROACH[id] = interval end
    end
end

-- Scratch buffers. Each is completely rewritten (with an explicit count) at the start of
-- every use, so nothing from a previous call or turn can influence a result.
local humanBuf     = {}   -- IDs of living humans on other teams than the current AI
local humanTeamBuf = {}   -- their team IDs
local hcx, hcy     = {}, {}  -- human city coordinates (border check only)

-- Optional per-turn snapshot (INTRUDER_SHARED_SCAN = true only)
local snapTurn       = -1
local snapByOwner    = {}   -- [ownerID] = { {x =, y =, team =}, ... }

---------------------------------------------------------------------
-- Helpers
---------------------------------------------------------------------

-- One pass over the players per AI per turn; reused by the war check, the interval
-- calculation and the intruder scan (they used to loop over all players separately).
local function CollectHumans(aiTeam)
    local n = 0
    for i = 0, MAX_MAJOR - 1 do
        local h = Players[i]
        if h:IsHuman() and h:IsAlive() then
            local t = h:GetTeam()
            if t ~= aiTeam then
                n = n + 1
                humanBuf[n]     = i
                humanTeamBuf[n] = t
            end
        end
    end
    return n
end

-- Any war at all (used for the AI-war interval / border split)
local function IsAtWar(player, team, myTeam)
    if team.GetAtWarCount then
        return team:GetAtWarCount(EXCLUDE_MINORS) > 0
    end
    for i = 0, MAX_CIV - 1 do
        local other = Players[i]
        if other:IsAlive() and other:GetTeam() ~= myTeam
           and (COUNT_CITY_STATE_WARS or not other:IsMinorCiv())
           and team:IsAtWar(other:GetTeam()) then
            return true
        end
    end
    return false
end

local function IsCombat(unit)
    if unit.IsCombatUnit then return unit:IsCombatUnit() end
    return unit:GetBaseCombatStrength() > 0
end

-- Live per-AI scan: human military units standing on land owned by this AI.
-- Returns a list of {x, y} or nil. With INTRUDER_LOCAL = false it stops at the first hit.
local function ScanIntruders(aiID, aiTeamObj, nHumans)
    local result = nil
    for k = 1, nHumans do
        if not INTRUDER_REQUIRES_WAR or aiTeamObj:IsAtWar(humanTeamBuf[k]) then
            for unit in Players[humanBuf[k]]:Units() do
                local plot = unit:GetPlot()
                if plot ~= nil and plot:GetOwner() == aiID
                   and not INTRUDER_IGNORE[unit:GetUnitType()]
                   and (not INTRUDER_COMBAT_ONLY or IsCombat(unit)) then
                    result = result or {}
                    result[#result + 1] = { x = plot:GetX(), y = plot:GetY() }
                    if not INTRUDER_LOCAL then return result end
                end
            end
        end
    end
    return result
end

-- Shared snapshot: one pass over every human unit, bucketed by plot owner.
local function BuildSnapshot(turn)
    snapTurn    = turn
    snapByOwner = {}
    for i = 0, MAX_MAJOR - 1 do
        local h = Players[i]
        if h:IsHuman() and h:IsAlive() then
            local hTeam = h:GetTeam()
            for unit in h:Units() do
                local plot = unit:GetPlot()
                if plot ~= nil then
                    local owner = plot:GetOwner()
                    if owner ~= nil and owner >= 0 and owner ~= i
                       and not INTRUDER_IGNORE[unit:GetUnitType()]
                       and (not INTRUDER_COMBAT_ONLY or IsCombat(unit)) then
                        local list = snapByOwner[owner]
                        if not list then list = {}; snapByOwner[owner] = list end
                        list[#list + 1] = { x = plot:GetX(), y = plot:GetY(), team = hTeam }
                    end
                end
            end
        end
    end
end

local function LookupSnapshot(aiID, aiTeam, aiTeamObj, turn)
    if snapTurn ~= turn then BuildSnapshot(turn) end   -- also rebuilds if turn went backwards
    local list = snapByOwner[aiID]
    if not list then return nil end
    local result = nil
    for _, e in ipairs(list) do
        if e.team ~= aiTeam
           and (not INTRUDER_REQUIRES_WAR or aiTeamObj:IsAtWar(e.team)) then
            result = result or {}
            result[#result + 1] = e
        end
    end
    return result
end

local function GetIntruders(aiID, aiTeam, nHumans, turn)
    if nHumans == 0 then return nil end   -- no other-team living human: nobody can intrude
    local aiTeamObj = Teams[aiTeam]
    if INTRUDER_SHARED_SCAN then
        return LookupSnapshot(aiID, aiTeam, aiTeamObj, turn)
    end
    return ScanIntruders(aiID, aiTeamObj, nHumans)
end

-- Is this plot within INTRUDER_RADIUS of any intruder?
local function NearIntruder(plot, intruders)
    local x, y = plot:GetX(), plot:GetY()
    for i = 1, #intruders do
        local e = intruders[i]
        if Map.PlotDistance(x, y, e.x, e.y) <= INTRUDER_RADIUS then
            return true
        end
    end
    return false
end

-- Live, with the human cities read once into flat arrays instead of re-walking the
-- city iterator for every AI city.
local function BordersPlayer(ai, human)
    local n = 0
    for c in human:Cities() do
        n = n + 1
        hcx[n], hcy[n] = c:GetX(), c:GetY()
    end
    if n == 0 then return false end
    for aiCity in ai:Cities() do
        local ax, ay = aiCity:GetX(), aiCity:GetY()
        for k = 1, n do
            if Map.PlotDistance(ax, ay, hcx[k], hcy[k]) <= BORDER_DISTANCE then
                return true
            end
        end
    end
    return false
end

-- API names differ between vanilla / Community Patch / Vox Populi, so every call is pcall-guarded.
local function GetApproach(ai, humanID)
    if ai.GetMajorCivApproach then
        local ok, approach = pcall(ai.GetMajorCivApproach, ai, humanID)
        if ok then return approach end
    end
    return nil
end

local function HasDenounced(ai, humanID)
    if ai.IsDenouncedPlayer then
        local ok, result = pcall(ai.IsDenouncedPlayer, ai, humanID)
        if ok and result then return true end
    end
    return false
end

local function HasMetHuman(aiTeam, humanTeamObj)
    if humanTeamObj.IsHasMet then
        local ok, result = pcall(humanTeamObj.IsHasMet, humanTeamObj, aiTeam)
        if ok then return result and true or false end
    end
    return true  -- API unavailable: assume contact so we never over-throttle
end

-- Interval for this AI against one human (lower = less throttling)
local function IntervalVsHuman(ai, aiTeam, humanID, humanTeam)
    if not HasMetHuman(aiTeam, Teams[humanTeam]) then
        if DEBUG then Log("   vs human", humanID, "| no contact | interval:", NO_CONTACT_INTERVAL) end
        return NO_CONTACT_INTERVAL
    end

    local approach = GetApproach(ai, humanID)
    local interval = APPROACH[approach] or DEFAULT_INTERVAL

    if interval > DENOUNCE_INTERVAL and HasDenounced(ai, humanID) then
        interval = DENOUNCE_INTERVAL
    end
    if USE_BORDER_CHECK and interval > BORDER_INTERVAL
       and BordersPlayer(ai, Players[humanID]) then
        interval = BORDER_INTERVAL
    end
    if DEBUG then
        Log("   vs human", humanID, "| approach:", tostring(approach), "| interval:", interval)
    end
    return interval
end

-- Interval from the AI's relationship with the living humans. Computed live every call.
local function ComputeBaseInterval(ai, aiTeam, nHumans)
    if nHumans == 0 then return DEFAULT_INTERVAL end
    local interval = nil
    for k = 1, nHumans do
        local v = IntervalVsHuman(ai, aiTeam, humanBuf[k], humanTeamBuf[k])
        if not interval or v < interval then interval = v end
        if interval <= 1 then return 1 end
    end
    return interval
end

-- Returns: interval, splitWar
--   interval  = throttle interval (1 = full speed, no unit scan)
--   splitWar  = true if units OUTSIDE the AI's own borders must stay at full speed
local function GetInterval(ai, aiTeam, numUnits, nHumans)
    local aiTeamObj = Teams[aiTeam]
    local interval, splitWar = nil, false

    local warWithHuman = false
    for k = 1, nHumans do
        if aiTeamObj:IsAtWar(humanTeamBuf[k]) then warWithHuman = true; break end
    end

    if warWithHuman then
        if not WAR_SPLIT_VS_HUMAN then return 1, false end
        interval, splitWar = HUMAN_WAR_INTERVAL, true
    else
        interval = ComputeBaseInterval(ai, aiTeam, nHumans)
        if interval <= 1 then return 1, false end

        -- AI-vs-AI / city-state war
        if IsAtWar(ai, aiTeamObj, aiTeam) then
            if interval > AI_WAR_INTERVAL then interval = AI_WAR_INTERVAL end
            splitWar = WAR_SPLIT_VS_AI
        end
    end

    if interval <= 1 then return 1, false end

    -- Bigger empires cost more, so throttle them harder
    interval = interval + floor(numUnits / UNITS_PER_EXTRA_STEP)
    if interval > MAX_INTERVAL then interval = MAX_INTERVAL end
    return interval, splitWar
end

---------------------------------------------------------------------
-- Main hook
---------------------------------------------------------------------
function AIThrottle_PlayerDoTurn(playerID)
    local player = Players[playerID]
    if not player:IsAlive() or player:IsHuman()
       or player:IsBarbarian() or player:IsMinorCiv() then return end

    -- Tiny AI (also covers zero units): nothing worth saving
    local numUnits = player:GetNumUnits()
    if numUnits == 0 or numUnits < MIN_UNITS_TO_THROTTLE then return end

    local turn    = Game.GetGameTurn()
    local aiTeam  = player:GetTeam()
    local nHumans = CollectHumans(aiTeam)

    local interval, splitWar = GetInterval(player, aiTeam, numUnits, nHumans)
    if interval <= 1 then return end   -- full processing, skip the unit scan entirely

    -- Human military units inside this AI's land
    local intruders = nil
    if INTRUDER_DISABLES_THROTTLE then
        intruders = GetIntruders(playerID, aiTeam, nHumans, turn)
        if intruders and not INTRUDER_LOCAL then
            if DEBUG then
                Log("Turn", turn, "| player", playerID, "| human intruder: throttle off")
            end
            return
        end
    end

    local needPlot = splitWar or intruders ~= nil
    local frozen   = 0

    for unit in player:Units() do
        local unitType = unit:GetUnitType()
        -- Every condition is a side-effect-free query, ordered cheapest/most selective first
        if not EXEMPT[unitType]
           and (turn + unit:GetID()) % (interval * (TYPE_MULT[unitType] or 1)) ~= 0
           and unit:GetMoves() > 0
           and unit:GetActivityType() ~= ACTIVITY_MISSION
           and not (EXEMPT_DAMAGED and unit:GetDamage() > 0)
           and not (EXEMPT_AIR and unit:GetDomainType() == DOMAIN_AIR)
           and not (EXEMPT_EMBARKED and unit:IsEmbarked()) then

            local freeze = true
            if needPlot then
                local plot = unit:GetPlot()   -- fetched once, shared by both rules
                if splitWar and (plot == nil or plot:GetOwner() ~= playerID) then
                    freeze = false            -- outside own borders during a split war
                elseif intruders and plot ~= nil and NearIntruder(plot, intruders) then
                    freeze = false            -- close to a human intruder
                end
            end
            if freeze then
                unit:SetMoves(0)
                frozen = frozen + 1
            end
        end
    end

    if DEBUG then
        Log("Turn", turn, "| player", playerID, "| interval:", interval,
            "| war split:", tostring(splitWar),
            "| intruders:", intruders and #intruders or 0,
            "| units:", numUnits, "| frozen:", frozen)
    end
end

GameEvents.PlayerDoTurn.Add(AIThrottle_PlayerDoTurn)
Log("Loaded | exempt types:", #EXEMPT_TYPES, "| default interval:", DEFAULT_INTERVAL)