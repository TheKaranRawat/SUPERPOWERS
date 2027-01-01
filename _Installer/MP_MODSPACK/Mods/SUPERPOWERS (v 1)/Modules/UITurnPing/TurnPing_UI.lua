-- TurnPing_UI.lua  (InGameUIAddin)
-- Prints  CIV_TURN_<NAME>  lines to Lua.log. The TurnPing plugin watches the log and plays
-- the sound listed for that exact token under [SOUND] in turnping.ini
-- (and only if it isn't switched off under [ENABLED]).
--
-- Your own events: from any UI/gameplay script, just  print("CIV_TURN_MYEVENT")
-- and add   CIV_TURN_MYEVENT = mysound.mp3   to [SOUND]. Text after the token is ignored.
--
-- MULTIPLAYER SAFETY: every handler here is read-only. They never change game state, never
-- use randomness, never send anything over the network and never return a value to the game,
-- so they cannot cause a desync. The small tables below are local bookkeeping that is allowed
-- to differ between players' machines because nothing in the game depends on it.

local function ping(name, extra)
    if extra ~= nil then
        print("CIV_TURN_" .. name .. " " .. tostring(extra))
    else
        print("CIV_TURN_" .. name)
    end
end

-- Diagnostics are printed WITHOUT the CIV_TURN_ prefix so they never trigger a sound.
-- Capped so they can't flood the log.
local diagCount = 0
local function diag(msg)
    if diagCount < 60 then
        diagCount = diagCount + 1
        print("TurnPing_UI: " .. msg)
    end
end

-- Runs a handler so a Lua error can never leak into the game.
local function safe(fn)
    return function(...)
        local ok, err = pcall(fn, ...)
        if not ok then diag("handler error: " .. tostring(err)) end
    end
end

-- Registers a handler without ever breaking the script if an event doesn't exist.
local function hook(label, getEvent, fn)
    local ok = pcall(function() getEvent().Add(fn) end)
    print("TurnPing_UI: hook " .. label .. (ok and " ok" or " FAILED (event not available)"))
end

------------------------------------------------------------------------------------------
-- Multiplayer: another human finished their turn / you are the last one still playing
--   CIV_TURN_PLAYER_DONE <playerID>      CIV_TURN_LAST_PLAYER <turn>
------------------------------------------------------------------------------------------
local MAXP = (GameDefines and GameDefines.MAX_MAJOR_CIVS) or 22
local curTurn      = -1
local doneThisTurn = {}     -- [playerID] = true once we know that human finished this turn
local seenActive   = {}     -- [playerID] = true once we saw that human's turn active this turn
local doneCount    = 0
local lastFired    = false

local function isNetMP()
    local ok, r = pcall(function() return Game.IsNetworkMultiPlayer() end)
    return ok and r and true or false
end

-- New turn -> forget last turn's bookkeeping.
local function syncTurn()
    local t = Game.GetGameTurn()
    if t ~= curTurn then
        curTurn = t
        doneThisTurn, seenActive = {}, {}
        doneCount = 0
        lastFired = false
    end
end

-- Fires CIV_TURN_LAST_PLAYER once per turn: at least one other human has finished, EVERY other
-- living human has finished, and your own turn is still active.
local function checkLast()
    if lastFired or doneCount == 0 then return end
    local me = Game.GetActivePlayer()
    local mine = Players[me]
    if not (mine and mine:IsAlive() and mine:IsTurnActive()) then return end
    for pid = 0, MAXP - 1 do
        if pid ~= me then
            local p = Players[pid]
            if p and p:IsHuman() and p:IsAlive() and not doneThisTurn[pid] then return end
        end
    end
    lastFired = true
    ping("LAST_PLAYER", curTurn)
end

local function markDone(pid)
    if not isNetMP() then return end
    syncTurn()
    if pid == Game.GetActivePlayer() or doneThisTurn[pid] then return end
    local p = Players[pid]
    if not (p and p:IsHuman() and p:IsAlive()) then return end
    doneThisTurn[pid] = true
    doneCount = doneCount + 1
    ping("PLAYER_DONE", pid)
    checkLast()
end

-- Fallback detector: a human we saw active this turn is no longer active.
local function scan()
    if not isNetMP() then return end
    syncTurn()
    local me = Game.GetActivePlayer()
    for pid = 0, MAXP - 1 do
        if pid ~= me then
            local p = Players[pid]
            if p and p:IsHuman() and p:IsAlive() then
                if p:IsTurnActive() then
                    seenActive[pid] = true
                elseif seenActive[pid] and not doneThisTurn[pid] then
                    markDone(pid)
                end
            end
        end
    end
    checkLast()
end

-- Primary detector: the sim reports a player finished their turn.
hook("mp-player-done", function() return GameEvents.PlayerDoneTurn end, safe(function(pid, ...)
    if isNetMP() then diag("PlayerDoneTurn " .. tostring(pid)) end
    markDone(pid)
end))

-- Fallback detector: lobby/player status updates.
hook("mp-player-updated", function() return Events.MultiplayerGamePlayerUpdated end, safe(function() scan() end))

------------------------------------------------------------------------------------------
-- Your own cities: puppeted / razing started (state changes), tracked by a light check.
--   CIV_TURN_CITY_PUPPETED <x> <y>      CIV_TURN_CITY_RAZE_STARTED <x> <y>
-- A city seen for the first time (game load, newly founded/captured) only records its state,
-- so loading a save never makes noise.
------------------------------------------------------------------------------------------
local cityState = {}   -- [cityID] = { puppet = bool, razing = bool }

local function scanCities()
    local me = Game.GetActivePlayer()
    local p = Players[me]
    if not (p and p:IsAlive()) then return end
    local seen = {}
    for city in p:Cities() do
        local id = city:GetID()
        seen[id] = true
        local puppet = city:IsPuppet() and true or false
        local razing = city:IsRazing() and true or false
        local st = cityState[id]
        if st then
            if puppet and not st.puppet then
                ping("CITY_PUPPETED", tostring(city:GetX()) .. " " .. tostring(city:GetY()))
            end
            if razing and not st.razing then
                ping("CITY_RAZE_STARTED", tostring(city:GetX()) .. " " .. tostring(city:GetY()))
            end
            st.puppet, st.razing = puppet, razing
        else
            cityState[id] = { puppet = puppet, razing = razing }
        end
    end
    for id in pairs(cityState) do
        if not seen[id] then cityState[id] = nil end
    end
end

------------------------------------------------------------------------------------------
-- All your wars have ended -> CIV_TURN_PEACE_ALL <turn>
-- Includes wars with city-states, ignores barbarians. Loading a save makes no noise.
------------------------------------------------------------------------------------------
local wasAtWar = {}   -- [playerID] = true/false (per player, for hotseat)

local function scanPeace()
    local me = Game.GetActivePlayer()
    local p = Players[me]
    if not (p and p:IsAlive()) then return end
    local myTeam = p:GetTeam()
    local atWar = false
    local barb = (GameDefines and GameDefines.BARBARIAN_TEAM) or 63
    for t = 0, barb - 1 do
        local team = Teams[t]
        if t ~= myTeam and team and team:IsAlive() and Teams[myTeam]:IsAtWar(t) then
            atWar = true
            break
        end
    end
    if wasAtWar[me] and not atWar then ping("PEACE_ALL", Game.GetGameTurn()) end
    wasAtWar[me] = atWar
end

------------------------------------------------------------------------------------------
-- Your civ enters a new era -> CIV_TURN_NEW_ERA_<NAME>, e.g. CIV_TURN_NEW_ERA_MEDIEVAL
-- Checked like the peace state, so loading a save makes no noise.
------------------------------------------------------------------------------------------
local lastEra = {}   -- [playerID] = era ID (per player, for hotseat)

local function scanEra()
    local me = Game.GetActivePlayer()
    local p = Players[me]
    if not (p and p:IsAlive()) then return end
    local era = p:GetCurrentEra()
    if lastEra[me] and era > lastEra[me] then
        local name = era
        pcall(function() name = GameInfo.Eras[era].Type end)
        ping("NEW_ERA_" .. (tostring(name):gsub("^ERA_", "")))
    end
    lastEra[me] = era
end

------------------------------------------------------------------------------------------
-- Declarations on you are held briefly so that several arriving together play one sound:
--   one civ        -> CIV_TURN_WAR_ON_YOU <their team>
--   two or more    -> CIV_TURN_WAR_ON_YOU_MULTI <number of teams>
------------------------------------------------------------------------------------------
local WAR_WAIT = 3            -- seconds after the latest declaration; raise to group more
local pendingWars, warWait = {}, 0

local function flushWars(dt)
    if #pendingWars == 0 then return end
    warWait = warWait + (dt or 0)
    if warWait < WAR_WAIT then return end
    if #pendingWars == 1 then
        ping("WAR_ON_YOU", pendingWars[1])
    else
        ping("WAR_ON_YOU_MULTI", #pendingWars)
    end
    pendingWars = {}
end

-- One light check roughly every 30 frames drives both the multiplayer fallback and the city check.
local frames = 0
local okPoll = pcall(function()
    ContextPtr:SetHide(false) -- updates don't run on hidden contexts
    ContextPtr:SetUpdate(function(dt)
        safe(flushWars)(dt)
        frames = frames + 1
        if frames >= 30 then
            frames = 0
            safe(scan)()
            safe(scanCities)()
            safe(scanPeace)()
            safe(scanEra)()
        end
    end)
end)
print("TurnPing_UI: hook poll " .. (okPoll and "ok" or "FAILED (no per-frame update; city checks then run at turn start and after captures only)"))

------------------------------------------------------------------------------------------
-- 0. It's your turn (after AI turns finish) -> CIV_TURN_READY <turn>
------------------------------------------------------------------------------------------
local lastTurn = -1
hook("turn-ready", function() return Events.ActivePlayerTurnStart end, function()
    local turn = Game.GetGameTurn()
    if turn ~= lastTurn then          -- once per turn
        lastTurn = turn
        ping("READY", turn)
    end
    safe(scan)()                      -- (multiplayer) note who is active at turn start
    safe(scanCities)()
    safe(scanPeace)()
    safe(scanEra)()
end)

------------------------------------------------------------------------------------------
-- 1. A nuke detonates anywhere in the world -> CIV_TURN_NUKE <playerID> <x> <y>
------------------------------------------------------------------------------------------
hook("nuke", function() return GameEvents.NuclearDetonation end, function(playerID, x, y, ...)
    ping("NUKE", tostring(playerID) .. " " .. tostring(x) .. " " .. tostring(y))
end)

------------------------------------------------------------------------------------------
-- 2. City changes hands (args: oldOwner, isCapital, x, y, newOwner, population, isConquest)
--   you take a city                         -> CIV_TURN_CITY_CAPTURED <x> <y>
--   you lose one of yours                   -> CIV_TURN_CITY_LOST <x> <y>
--   you hand a city back to its original
--   owner without conquest (liberation)     -> CIV_TURN_CITY_LIBERATED <x> <y>
------------------------------------------------------------------------------------------
local function cityAt(x, y)
    local ok, city = pcall(function() return Map.GetPlot(x, y):GetPlotCity() end)
    if ok then return city end
    return nil
end

hook("city-captured", function() return GameEvents.CityCaptureComplete end,
    safe(function(oldOwnerID, isCapital, x, y, newOwnerID, pop, isConquest)
        local me = Game.GetActivePlayer()
        if oldOwnerID == newOwnerID then return end
        local where = tostring(x) .. " " .. tostring(y)
        if diagCount < 20 then
            diag("CityCaptureComplete old=" .. tostring(oldOwnerID) .. " new=" .. tostring(newOwnerID) ..
                 " conquest=" .. tostring(isConquest) .. " at " .. where)
        end
        local liberated = false
        if oldOwnerID == me and newOwnerID ~= me and (isConquest == false or isConquest == 0) then
            local city = cityAt(x, y)
            local ok, orig = pcall(function() return city:GetOriginalOwner() end)
            liberated = ok and orig == newOwnerID
        end
        if liberated then
            ping("CITY_LIBERATED", where)
        elseif newOwnerID == me then
            ping("CITY_CAPTURED", where)
        elseif oldOwnerID == me then
            ping("CITY_LOST", where)
        end
        safe(scanCities)()
    end))

------------------------------------------------------------------------------------------
-- 3. A city is founded by you -> CIV_TURN_CITY_FOUNDED <x> <y>
------------------------------------------------------------------------------------------
hook("city-founded", function() return GameEvents.PlayerCityFounded end, safe(function(playerID, x, y)
    if playerID == Game.GetActivePlayer() then
        ping("CITY_FOUNDED", tostring(x) .. " " .. tostring(y))
    end
end))

------------------------------------------------------------------------------------------
-- 4. A city is destroyed (razing finished, or razed by an enemy) where you were involved
--    -> CIV_TURN_CITY_RAZED <playerID of former owner>
------------------------------------------------------------------------------------------
hook("city-destroyed", function() return Events.SerialEventCityDestroyed end,
    safe(function(hexPos, playerID, cityID, newPlayerID)
        local me = Game.GetActivePlayer()
        if playerID == me or newPlayerID == me then
            ping("CITY_RAZED", playerID)
        end
    end))

------------------------------------------------------------------------------------------
-- 5. Wars, using the DLL's GameEvents.DeclareWar, which says who declared.
--   you (or a teammate) declare war  -> CIV_TURN_WAR_YOU_DECLARED <their team>
--   war is declared on you           -> CIV_TURN_WAR_ON_YOU <their team>
-- The arguments depend on the DLL option EVENTS_WAR_AND_PEACE:
--   off: (declaringTeam, targetTeam)     on: (playerID, targetTeam, isAggressor)
-- Barbarians and city-states joining an ally's war are ignored.
------------------------------------------------------------------------------------------
local warTurn, warSeen = -1, {}
hook("war", function() return GameEvents.DeclareWar end, safe(function(first, targetTeam, aggressor)
    local legacy = (aggressor == nil)
    local fromTeam = first
    if not legacy then
        local p = Players[first]
        if not p then return end
        fromTeam = p:GetTeam()
    end

    local barb = GameDefines and GameDefines.BARBARIAN_TEAM
    if barb and (fromTeam == barb or targetTeam == barb) then return end

    local myTeam = Players[Game.GetActivePlayer()]:GetTeam()
    diag("DeclareWar first=" .. tostring(first) .. " target=" .. tostring(targetTeam) ..
         " aggressor=" .. tostring(aggressor) .. " myTeam=" .. tostring(myTeam))

    local follower = (aggressor == false or aggressor == 0)
    if (legacy or follower) and Teams[fromTeam]:IsMinorCiv() then return end

    local token, other
    if fromTeam == myTeam and targetTeam ~= myTeam then
        token, other = "WAR_YOU_DECLARED", targetTeam
    elseif targetTeam == myTeam and fromTeam ~= myTeam then
        token, other = "WAR_ON_YOU", fromTeam
    else
        return
    end

    local turn = Game.GetGameTurn()
    if turn ~= warTurn then warTurn, warSeen = turn, {} end
    local key = token .. tostring(other)
    if warSeen[key] then return end
    warSeen[key] = true
    if token == "WAR_ON_YOU" and okPoll then
        pendingWars[#pendingWars + 1] = other
        warWait = 0
    else
        ping(token, other)
    end
end))

------------------------------------------------------------------------------------------
-- 6. Your team finishes researching a technology -> CIV_TURN_TECH_RESEARCHED <TECH_TYPE>
------------------------------------------------------------------------------------------
hook("tech", function() return GameEvents.TeamTechResearched end, safe(function(teamID, techID, change)
    if teamID ~= Players[Game.GetActivePlayer()]:GetTeam() then return end
    if type(change) == "number" and change <= 0 then return end
    local name = techID
    pcall(function() name = GameInfo.Technologies[techID].Type end)
    ping("TECH_RESEARCHED", name)
end))