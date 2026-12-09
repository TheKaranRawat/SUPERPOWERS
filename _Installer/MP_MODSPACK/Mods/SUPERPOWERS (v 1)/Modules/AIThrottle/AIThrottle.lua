-- AIUnitThrottle.lua
-- Staggered movement throttle for AI units, scaled by proximity and hostility toward humans.
--
-- Multiplayer / determinism notes:
--  * Runs in the gameplay (GameEvents) context, so every client executes it in lockstep.
--  * No state is kept between calls: every decision is derived from game state
--    (turn number, unit IDs, diplomacy, cities). Nothing is cached, so a reload,
--    rejoin or late join cannot produce a different result.
--  * No randomness, no os/time calls, no dependence on pairs() order for game decisions.
--  * Logging is local-only (print) and never touches game state.

local DEBUG                 = false  -- print() is slow in Civ 5; leave off unless testing
local DEFAULT_INTERVAL      = 3      -- AI with no relevant human relationship
local BORDER_INTERVAL       = 2      -- max interval for an AI near a human (lower = freer)
local BORDER_DISTANCE       = 10     -- hexes between any AI city and any human city
local DENOUNCE_INTERVAL     = 2      -- AI has denounced a human
local COUNT_CITY_STATE_WARS = false  -- true = any war (incl. city-states) disables throttling

-- Exemptions
local EXEMPT_TYPES = {
    "UNIT_CARAVAN", "UNIT_CARGO_SHIP",   -- trade units
    "UNIT_SETTLER",                      -- expansion shouldn't be delayed
    -- "UNIT_WORKER", "UNIT_WORKBOAT",   -- add back if you re-enable them
}
local EXEMPT_AIR      = false   -- aircraft/missiles (rebasing and intercepts)
local EXEMPT_EMBARKED = true    -- units mid-landing or at sea
local EXEMPT_DAMAGED  = true    -- hurt units are probably in danger, let them act

-- Interval by the AI's approach toward a human (1 = never throttled).
-- Keyed by the enum suffix so it works with vanilla (MAJOR_CIV_APPROACH_*)
-- and Community Patch / Vox Populi (CIV_APPROACH_*).
local APPROACH_INTERVALS = {
    WAR       = 1,
    HOSTILE   = 1,
    DECEPTIVE = 2,
    GUARDED   = 3,
    AFRAID    = 3,
    NEUTRAL   = 3,
    FRIENDLY  = 4,
}

---------------------------------------------------------------------
-- Setup (runs once at load; static data, identical on every client)
---------------------------------------------------------------------
local Players, Teams, GameInfo, Game, Map = Players, Teams, GameInfo, Game, Map
local MAX_MAJOR        = GameDefines.MAX_MAJOR_CIVS
local MAX_CIV          = GameDefines.MAX_CIV_PLAYERS
local ACTIVITY_MISSION = ActivityTypes.ACTIVITY_MISSION
local DOMAIN_AIR       = DomainTypes.DOMAIN_AIR

local Log = DEBUG and function(...) print("[AIThrottle]", ...) end or function() end

-- Intervals must be whole numbers >= 1 (an interval of 0 would make "% interval" produce NaN
-- and freeze every unit every turn).
local function SanitizeInterval(v)
    v = math.floor(tonumber(v) or 1)
    if v < 1 then v = 1 end
    return v
end
DEFAULT_INTERVAL  = SanitizeInterval(DEFAULT_INTERVAL)
BORDER_INTERVAL   = SanitizeInterval(BORDER_INTERVAL)
DENOUNCE_INTERVAL = SanitizeInterval(DENOUNCE_INTERVAL)

local EXEMPT = {}
for _, typeName in ipairs(EXEMPT_TYPES) do
    local info = GameInfo.Units[typeName]
    if info then EXEMPT[info.ID] = true
    else Log("Exempt type not found, skipped:", typeName) end
end

-- Build approach-ID -> interval, trying every enum/prefix combination that exists.
-- Order of pairs() here only affects table construction, not game results.
local APPROACH = {}
local function AddApproaches(enum, prefix)
    if type(enum) ~= "table" then return end
    for suffix, interval in pairs(APPROACH_INTERVALS) do
        local id = enum[prefix .. suffix]
        if id ~= nil then APPROACH[id] = SanitizeInterval(interval) end
    end
end
AddApproaches(MajorCivApproachTypes, "MAJOR_CIV_APPROACH_")
AddApproaches(MajorCivApproachTypes, "CIV_APPROACH_")
AddApproaches(CivApproachTypes,      "CIV_APPROACH_")
AddApproaches(CivApproachTypes,      "MAJOR_CIV_APPROACH_")

---------------------------------------------------------------------
-- Helpers (all derive their answer fresh from game state each call)
---------------------------------------------------------------------
local function IsAtWar(player)
    local myTeam = player:GetTeam()
    local team = Teams[myTeam]
    if team.GetAtWarCount then
        local ok, count = pcall(team.GetAtWarCount, team, not COUNT_CITY_STATE_WARS)
        if ok and count then return count > 0 end
    end
    for i = 0, MAX_CIV - 1 do
        local other = Players[i]
        if other and other:IsAlive() and other:GetTeam() ~= myTeam
           and (COUNT_CITY_STATE_WARS or not other:IsMinorCiv())
           and team:IsAtWar(other:GetTeam()) then
            return true
        end
    end
    return false
end

local function BordersPlayer(ai, human)
    for aiCity in ai:Cities() do
        local ax, ay = aiCity:GetX(), aiCity:GetY()
        for hCity in human:Cities() do
            if Map.PlotDistance(ax, ay, hCity:GetX(), hCity:GetY()) <= BORDER_DISTANCE then
                return true
            end
        end
    end
    return false
end

-- API names differ between vanilla / Community Patch / Vox Populi, so every call is pcall-guarded.
local function GetApproach(ai, humanID)
    local fn = ai.GetCivApproach or ai.GetMajorCivApproach
    if fn then
        local ok, approach = pcall(fn, ai, humanID)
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

-- Interval for this AI against one human (lower = less throttling)
local function IntervalVsHuman(ai, human, humanID)
    local approach = GetApproach(ai, humanID)
    local interval = (approach ~= nil and APPROACH[approach]) or DEFAULT_INTERVAL

    if interval > DENOUNCE_INTERVAL and HasDenounced(ai, humanID) then
        interval = DENOUNCE_INTERVAL
    end
    if interval > BORDER_INTERVAL and BordersPlayer(ai, human) then
        interval = BORDER_INTERVAL
    end
    if DEBUG then
        Log("   vs human", humanID, "| approach:", tostring(approach), "| interval:", interval)
    end
    return interval
end

-- Most hostile / closest human wins (lowest interval).
-- Starts from nil rather than DEFAULT_INTERVAL so intervals above the default
-- (e.g. FRIENDLY = 4) can actually take effect.
local function GetInterval(ai)
    if IsAtWar(ai) then return 1 end

    local interval = nil
    local aiTeam = ai:GetTeam()
    for i = 0, MAX_MAJOR - 1 do
        local human = Players[i]
        if human and human:IsAlive() and human:IsHuman() and human:GetTeam() ~= aiTeam then
            local v = IntervalVsHuman(ai, human, i)
            if interval == nil or v < interval then interval = v end
            if interval <= 1 then return 1 end
        end
    end
    return interval or DEFAULT_INTERVAL
end

---------------------------------------------------------------------
-- Main hook
---------------------------------------------------------------------
local function AIThrottle_PlayerDoTurn(playerID)
    local player = Players[playerID]
    if not player or not player:IsAlive() or player:IsHuman()
       or player:IsBarbarian() or player:IsMinorCiv() then return end
    if player:GetNumUnits() == 0 then return end

    local interval = GetInterval(player)
    if interval <= 1 then return end   -- full processing, skip the unit scan entirely

    local turn = Game.GetGameTurn()
    local total, frozen = 0, 0

    for unit in player:Units() do
        if DEBUG then total = total + 1 end
        if (turn + unit:GetID()) % interval ~= 0
           and unit:GetMoves() > 0
           and not EXEMPT[unit:GetUnitType()]
           and unit:GetActivityType() ~= ACTIVITY_MISSION
           and not (EXEMPT_DAMAGED and unit:GetDamage() > 0)
           and not (EXEMPT_AIR and unit:GetDomainType() == DOMAIN_AIR)
           and not (EXEMPT_EMBARKED and unit:IsEmbarked()) then
            unit:SetMoves(0)
            if DEBUG then frozen = frozen + 1 end
        end
    end

    if DEBUG then
        Log("Turn", turn, "| player", playerID, "| interval:", interval,
            "| units:", total, "| frozen:", frozen)
    end
end

GameEvents.PlayerDoTurn.Add(AIThrottle_PlayerDoTurn)
Log("Loaded | exempt types:", #EXEMPT_TYPES, "| default interval:", DEFAULT_INTERVAL)