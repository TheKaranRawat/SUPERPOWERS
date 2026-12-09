-- CityStateWarRules.lua  (sim-side, GameEvents only)
-- 1) War declared directly on a city-state: pledged protectors may join in,
--    and the city-state keeps fighting.
-- 2) City-state dragged into a war because its ally is at war: peace is made.
--
-- MULTIPLAYER NOTE: all script state below lives only in Lua memory (it is not
-- saved). Every machine must therefore start from the same load, which is
-- normal for MP. A client that hot-rejoins mid-game restarts its Lua state and
-- can diverge from the others for one sweep. See the Init() comment.

local MAX_MAJOR = GameDefines.MAX_MAJOR_CIVS
local MAX_CIV   = GameDefines.MAX_CIV_PLAYERS

-- Settings
local PROTECTORS_JOIN_AI    = true   -- AI civs pledged to protect a CS join its war
local PROTECTORS_JOIN_HUMAN = false  -- human players are never auto-declared into wars

local prevWar  = {}   -- [pairKey] = true, wars as of the last sweep
local prevAlly = {}   -- [minorID] = allyID as of the last sweep
local direct   = {}   -- [pairKey] = {minorTeam, majorTeam}, wars treated as "direct"
local initialised = false
local iLastTurn = -1
local bBusy = false   -- re-entrancy guard (DeclareWar/MakePeace fire engine events)

-- Numeric pair key: no string building / garbage. Team IDs are < 256.
local function Key(a, b)
    if a < b then return a * 256 + b end
    return b * 256 + a
end

-- One pass over the players: alive major teams (de-duplicated) and alive minors.
local function Collect()
    local majorTeams, seen, minors = {}, {}, {}

    for i = 0, MAX_MAJOR - 1 do
        local p = Players[i]
        if p and p:IsAlive() then
            local t = p:GetTeam()
            if not seen[t] then
                seen[t] = true
                majorTeams[#majorTeams + 1] = t
            end
        end
    end

    for i = MAX_MAJOR, MAX_CIV - 1 do
        local p = Players[i]
        if p and p:IsAlive() and p:IsMinorCiv() then
            minors[#minors + 1] = { id = i, team = p:GetTeam() }
        end
    end

    return majorTeams, minors
end

-- Only the pairs this script ever looks up: major-vs-major and minor-vs-major.
-- (Minor-vs-minor wars are never read, so they are not scanned.)
local function Snapshot(majorTeams, minors)
    local s = {}

    for i = 1, #majorTeams do
        local a = majorTeams[i]
        local ta = Teams[a]
        for j = i + 1, #majorTeams do
            local b = majorTeams[j]
            if ta:IsAtWar(b) then s[Key(a, b)] = true end
        end
        for _, m in ipairs(minors) do
            if ta:IsAtWar(m.team) then s[Key(a, m.team)] = true end
        end
    end

    return s
end

local function SnapshotAllies(minors)
    local t = {}
    for _, m in ipairs(minors) do
        t[m.id] = Players[m.id]:GetAlly()
    end
    return t
end

-- Majors pledged to protect this minor join the war against the aggressor
local function JoinProtectors(pMinor, iAggressorTeam)
    for iP = 0, MAX_MAJOR - 1 do
        local pP = Players[iP]
        if pP and pP:IsAlive() and pMinor:IsProtectedByMajor(iP) then
            local bAllowed
            if pP:IsHuman() then
                bAllowed = PROTECTORS_JOIN_HUMAN
            else
                bAllowed = PROTECTORS_JOIN_AI
            end

            local iPT = pP:GetTeam()
            if bAllowed
               and iPT ~= iAggressorTeam
               and not Teams[iPT]:IsAtWar(iAggressorTeam)
               and Teams[iPT]:CanDeclareWar(iAggressorTeam) then
                Teams[iPT]:DeclareWar(iAggressorTeam)
            end
        end
    end
end

-- Classify every newly-started minor-vs-major war.
-- Split out so a Lua error in here can be caught without losing the snapshot update.
local function Classify(majorTeams, minors)
    local handled = {}

    -- up to 3 passes so wars created by protectors joining (and any
    -- city-states dragged in by that) are classified too
    for pass = 1, 3 do
        local changed = false

        for _, m in ipairs(minors) do
            local iMinor, mt = m.id, m.team
            local pM = Players[iMinor]
            local tMinor = Teams[mt]

            local iAlly = pM:GetAlly()
            local at = nil
            if iAlly and iAlly >= 0 and Players[iAlly] then
                at = Players[iAlly]:GetTeam()
            end

            for _, xt in ipairs(majorTeams) do
                -- cheap test first; only build the key for actual wars
                if tMinor:IsAtWar(xt) then
                    local k = Key(mt, xt)

                    if not prevWar[k] and not handled[k] and not direct[k] then
                        handled[k] = true
                        changed = true

                        -- Dragged in: ally is at war with them AND either that war
                        -- is new too, or this CS only just became that ally's ally.
                        local dragged = false
                        if at and at ~= xt and Teams[at]:IsAtWar(xt) then
                            if not prevWar[Key(at, xt)] or prevAlly[iMinor] ~= iAlly then
                                dragged = true
                            end
                        end

                        if dragged then
                            tMinor:MakePeace(xt)
                        else
                            direct[k] = { mt, xt }
                            JoinProtectors(pM, xt)
                        end
                    end
                end
            end
        end

        if not changed then break end
    end
end

local function Sweep()
    local majorTeams, minors = Collect()

    local ok, err = pcall(Classify, majorTeams, minors)
    if not ok then
        print("CityStateWarRules: Classify error: " .. tostring(err))
    end

    -- forget direct wars that have ended
    for k, v in pairs(direct) do
        if not Teams[v[1]]:IsAtWar(v[2]) then direct[k] = nil end
    end

    -- Re-collect: Classify may have changed wars, but alive status can't change
    -- inside it, so the lists above are still valid. Always refresh the snapshot,
    -- even after an error, so one bad war can't be re-processed every turn.
    prevWar  = Snapshot(majorTeams, minors)
    prevAlly = SnapshotAllies(minors)
end

local function Init()
    local majorTeams, minors = Collect()
    prevWar  = Snapshot(majorTeams, minors)
    prevAlly = SnapshotAllies(minors)

    -- Wars that already exist when the script starts (new game OR load) are left
    -- alone and treated as direct. Consequence: after loading a save, any
    -- dragged-in war that had not been swept yet stays a war.
    for _, m in ipairs(minors) do
        for _, xt in ipairs(majorTeams) do
            if Teams[m.team]:IsAtWar(xt) then
                direct[Key(m.team, xt)] = { m.team, xt }
            end
        end
    end

    initialised = true
end

local function OnPlayerDoTurn(iPlayer)
    if iPlayer >= MAX_MAJOR then return end
    if bBusy then return end

    local iTurn = Game.GetGameTurn()
    if iTurn == iLastTurn then return end
    iLastTurn = iTurn

    bBusy = true
    local ok, err
    if not initialised then
        ok, err = pcall(Init)
    else
        ok, err = pcall(Sweep)
    end
    bBusy = false

    if not ok then
        print("CityStateWarRules: error on turn " .. tostring(iTurn) .. ": " .. tostring(err))
    end
end
GameEvents.PlayerDoTurn.Add(OnPlayerDoTurn)