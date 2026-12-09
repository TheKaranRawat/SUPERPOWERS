-- Auto City Strike: cities fire at the best enemy target at turn start.
-- UI-context script (InGameUIAddin). Commands go through the network layer,
-- so it behaves exactly like a manual click and is multiplayer safe.
--
-- Hardened revision:
--   * every engine call that can fail is guarded (one bad city/plot/unit can't kill the run)
--   * only targets units/cities of players we are actually at war with
--   * civilians are skipped by default (ranged strikes can't hurt them anyway)
--   * runs at most once per player per turn
--   * waits (bounded) for the turn to become active instead of silently doing nothing
--   * selection is cleared before every shot so a command never hits >1 city
--   * fully deterministic: fixed scan order, no randomness (damage estimate excludes RNG),
--     no pairs() iteration, strict tie-breaking (first plot in scan order wins)

local CONFIG = {
    TARGET_CITIES             = true,   -- fall back to enemy cities if no units are in range
    TARGET_NONCOMBAT          = false,  -- also consider workers/settlers/etc.
    FRAME_DELAY               = 2,      -- frames to wait after turn start (lets visibility settle)
    MAX_WAIT_FRAMES           = 120,    -- max extra frames to wait for the turn to become active
    SKIP_PUPPETS              = false,
    MAX_SHOTS_PER_CITY_TARGET = 1,      -- how many of our cities may shoot the same enemy city per volley
    DEBUG                     = true,   -- log errors/actions to Lua.log
}

-- Score tiers (higher = better). Kills always beat damage, damage beats city fallback.
local SCORE_KILL_BASE   = 1000   -- + target base combat strength
local SCORE_MIN_UNIT    = 0.5    -- floor for a unit hit (so a failed damage estimate still beats a city)
local SCORE_CITY        = 0.1

local pendingFrames  = 0
local waitedFrames   = 0
local lastRunTurn    = {}        -- [playerID] = game turn we already fired on

local function Log(msg)
    if CONFIG.DEBUG then print("[AutoCityStrike] " .. tostring(msg)) end
end

---------------------------------------------------------------
-- Safe method call: returns ok, result. Never throws.
---------------------------------------------------------------
local function Call(obj, name, ...)
    if obj == nil then return false end
    local fn = obj[name]
    if type(fn) ~= "function" then return false end
    return pcall(fn, obj, ...)
end

---------------------------------------------------------------
-- Plot lookup by offset (grid info cached lazily, not at load time)
---------------------------------------------------------------
local gridW, gridH, wrapX

local function GetPlotOffset(cx, cy, dx, dy, range)
    if Map.PlotXYWithRangeCheck then
        return Map.PlotXYWithRangeCheck(cx, cy, dx, dy, range)
    end
    if not gridW then
        gridW, gridH = Map.GetGridSize()
        wrapX = Map.IsWrapX()
    end
    local x, y = cx + dx, cy + dy
    if wrapX then x = x % gridW end
    if y < 0 or y >= gridH or x < 0 or x >= gridW then return nil end
    return Map.GetPlot(x, y)
end

local function GetCityRange()
    local r = GameDefines and GameDefines.CITY_ATTACK_RANGE
    if type(r) ~= "number" or r < 1 then r = 2 end
    return math.floor(r)
end

---------------------------------------------------------------
-- War check: is ownerID a player our team is at war with?
---------------------------------------------------------------
local function IsEnemyOwner(teamID, ownerID)
    if type(ownerID) ~= "number" or ownerID < 0 then return false end
    local pOwner = Players[ownerID]
    if not pOwner then return false end
    local ownerTeam = pOwner:GetTeam()
    if ownerTeam == teamID then return false end
    local team = Teams[teamID]
    return team ~= nil and team:IsAtWar(ownerTeam) == true
end

local function IsMilitary(u)
    local ok, v = Call(u, "IsCombatUnit")
    if ok then return v == true end
    local ok2, str = Call(u, "GetBaseCombatStrength")
    return ok2 and type(str) == "number" and str > 0
end

---------------------------------------------------------------
-- Estimated damage of this city's shot on a defender unit
-- (bIncludeRand = false -> deterministic)
---------------------------------------------------------------
local function EstimateDamage(pCity, pUnit)
    local ok, dmg = Call(pCity, "RangeCombatDamage", pUnit, nil, false)
    if ok and type(dmg) == "number" and dmg > 0 then return dmg end
    return 0
end

---------------------------------------------------------------
-- Pick the best target for one city.
-- Returns x, y, key, dmg, isCity  (x == nil if nothing to shoot)
-- expected: [unitKey] = damage already assigned this volley
-- cityShots: [cityKey] = shots already assigned this volley
---------------------------------------------------------------
local function FindBestTarget(pCity, teamID, expected, cityShots)
    local cx, cy = pCity:GetX(), pCity:GetY()
    local range  = GetCityRange()
    local bestScore, bx, by, bkey, bdmg, bIsCity = -1, nil, nil, nil, 0, false

    for dx = -range, range do
        for dy = -range, range do
            local plot = GetPlotOffset(cx, cy, dx, dy, range)
            if plot then
                local px, py = plot:GetX(), plot:GetY()

                if Map.PlotDistance(cx, cy, px, py) <= range
                   and plot:IsVisible(teamID, false) then

                    local numUnits = plot:GetNumUnits()
                    local hasCity  = CONFIG.TARGET_CITIES and plot:IsCity()

                    -- Cheap pre-filter first, then the (more expensive) legality check
                    if (numUnits > 0 or hasCity)
                       and pCity:CanRangeStrikeAt(px, py, true, CONFIG.TARGET_NONCOMBAT) then

                        local unitFound = false

                        for i = 0, numUnits - 1 do
                            local u = plot:GetUnit(i)
                            if u and not u:IsDead()
                               and not u:IsInvisible(teamID, false)
                               and IsEnemyOwner(teamID, u:GetOwner())
                               and (CONFIG.TARGET_NONCOMBAT or IsMilitary(u)) then

                                unitFound = true
                                local key = px .. ":" .. py .. ":" .. u:GetID() .. ":" .. u:GetOwner()
                                local hp  = u:GetCurrHitPoints() - (expected[key] or 0)
                                if hp > 0 then
                                    local dmg   = EstimateDamage(pCity, u)
                                    local score
                                    if dmg >= hp then
                                        score = SCORE_KILL_BASE + (u:GetBaseCombatStrength() or 0)
                                    else
                                        score = math.max(100 * dmg / hp, SCORE_MIN_UNIT)
                                    end
                                    if score > bestScore then
                                        bestScore, bx, by, bkey, bdmg, bIsCity = score, px, py, key, dmg, false
                                    end
                                end
                            end
                        end

                        -- City fallback only when no (live, targetable) unit stands on the plot
                        if hasCity and not unitFound then
                            local pTarget = plot:GetPlotCity()
                            if pTarget and IsEnemyOwner(teamID, pTarget:GetOwner()) then
                                local key = px .. ":" .. py .. ":city"
                                if SCORE_CITY > bestScore
                                   and (cityShots[key] or 0) < CONFIG.MAX_SHOTS_PER_CITY_TARGET then
                                    bestScore, bx, by, bkey, bdmg, bIsCity = SCORE_CITY, px, py, key, 0, true
                                end
                            end
                        end
                    end
                end
            end
        end
    end

    return bx, by, bkey, bdmg, bIsCity
end

---------------------------------------------------------------
-- Issue the shot through the network layer (same path as a UI click)
---------------------------------------------------------------
local function FireAt(pCity, x, y)
    return pcall(function()
        UI.ClearSelectedCities()          -- guarantee exactly one city is selected
        UI.SelectCity(pCity)
        Game.SelectedCitiesGameNetMessage(
            GameMessageTypes.GAMEMESSAGE_DO_TASK,
            TaskTypes.TASK_RANGED_ATTACK, x, y)
    end)
end

---------------------------------------------------------------
-- Main routine
---------------------------------------------------------------
local function AutoFire()
    local playerID = Game.GetActivePlayer()
    if type(playerID) ~= "number" or playerID < 0 then return end

    local pPlayer = Players[playerID]
    if not pPlayer or not pPlayer:IsAlive() or not pPlayer:IsHuman() then return end
    if not pPlayer:IsTurnActive() then return end
    if not (GameMessageTypes and TaskTypes and UI and Map) then
        Log("required API tables missing, aborting")
        return
    end

    -- Once per player per turn (guards double-fires from hotseat/reloads/duplicate events)
    local turn = Game.GetGameTurn()
    if lastRunTurn[playerID] == turn then return end
    lastRunTurn[playerID] = turn

    local teamID    = pPlayer:GetTeam()
    local expected  = {}
    local cityShots = {}
    local touchedSelection = false

    -- Cities() iterates in a fixed (ID) order -> deterministic volley order
    for pCity in pPlayer:Cities() do
        local okCity, errCity = pcall(function()
            if CONFIG.SKIP_PUPPETS and pCity:IsPuppet() then return end
            if not pCity:CanRangeStrikeNow() then return end

            local x, y, key, dmg, isCity = FindBestTarget(pCity, teamID, expected, cityShots)
            if not x then return end

            touchedSelection = true
            local ok, err = FireAt(pCity, x, y)
            if ok then
                if isCity then
                    cityShots[key] = (cityShots[key] or 0) + 1
                else
                    expected[key] = (expected[key] or 0) + dmg
                end
                Log(pCity:GetName() .. " fires at " .. x .. "," .. y)
            else
                Log("fire failed for " .. tostring(pCity:GetName()) .. ": " .. tostring(err))
            end
        end)
        if not okCity then
            Log("city error: " .. tostring(errCity))
        end
    end

    if touchedSelection then pcall(UI.ClearSelectedCities) end
end

---------------------------------------------------------------
-- Scheduling: wait a couple of frames after turn start, run once
---------------------------------------------------------------
local function StopUpdate()
    pendingFrames = 0
    waitedFrames  = 0
    pcall(function() ContextPtr:ClearUpdate() end)
end

local function OnUpdate()
    if pendingFrames > 0 then
        pendingFrames = pendingFrames - 1
        return
    end

    -- Bounded wait for the turn to actually become active (can lag in MP)
    local pid = Game.GetActivePlayer()
    local pPlayer = (type(pid) == "number" and pid >= 0) and Players[pid] or nil
    if pPlayer and pPlayer:IsAlive() and not pPlayer:IsTurnActive()
       and waitedFrames < CONFIG.MAX_WAIT_FRAMES then
        waitedFrames = waitedFrames + 1
        return
    end

    StopUpdate()
    local ok, err = pcall(AutoFire)
    if not ok then Log("AutoFire error: " .. tostring(err)) end
end

local function OnActivePlayerTurnStart()
    pendingFrames = math.max(1, CONFIG.FRAME_DELAY)   -- 0 would never fire
    waitedFrames  = 0
    pcall(function() ContextPtr:SetUpdate(OnUpdate) end)
end

local function OnActivePlayerTurnEnd()
    StopUpdate()   -- don't fire into the next player's turn
end

Events.ActivePlayerTurnStart.Add(OnActivePlayerTurnStart)
if Events.ActivePlayerTurnEnd then
    Events.ActivePlayerTurnEnd.Add(OnActivePlayerTurnEnd)
end