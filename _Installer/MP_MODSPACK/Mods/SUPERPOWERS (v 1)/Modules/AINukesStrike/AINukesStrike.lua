--==========================================================
-- AI Nuclear Retaliation + Tactical strikes (hardened build 2)
--
-- PART 1 - RETALIATION
-- When an AI loses a city to a human (or another AI), it announces a
-- strike, then tries to nuke the captor's cities on the following turn.
--
-- PART 2 - TACTICAL STRIKES
-- An AI that has EVER lost a city to a player remembers that player as a
-- "grudge". While at war with a grudge player, every TACTICAL_SCAN_INTERVAL
-- turns it scans for a massed group. The target gets a WARNING, and the nuke
-- is dropped at the start of the AI's NEXT turn if conditions still hold.
--
-- Notifications are plain engine alert messages. No .xml file is needed.
--
-- CHANGES IN THIS BUILD (on top of the previous crash-fix build)
--  * BUG: detonation alerts never appeared. MISSION_NUKE detonates
--    immediately inside PushMission, so the NuclearDetonation event fired
--    BEFORE the pending record / launch-ledger entry were created. Both are
--    now recorded BEFORE the push and rolled back if the push fails.
--  * Nuke units are re-resolved by ID (pAI:GetUnitByID) right before use, so
--    a stale userdata (a unit killed/consumed earlier in the same loop) is
--    never touched.
--  * Per-turn cost: HasNukes (full unit scan) now only runs on turns where
--    this script actually has work due for that player.
--  * Dead players have their plans / tactical records dropped.
--  * Loaded save data is validated (player IDs range-checked, counts
--    clamped); GameDefines.MAX_MAJOR_CIVS has a fallback; xpcall has a
--    fallback; all UI calls go through pcall.
--  * All game-state decisions use only synced data (no active-player,
--    locale, camera or UI state). Those are confined to alert text.
--
-- MULTIPLAYER NOTE
--  State is kept in Modding.OpenSaveData(), which lives in the save file but
--  is NOT network-synced. Every client runs the same events in the same order
--  so the state stays identical, but a client that joins/reconnects mid-game
--  from a different save than the others will have different script state.
--  Start and reload multiplayer games from the same save on all machines.
--==========================================================
print("AINuke> loading script (hardened build 2)")

------------------------- CONFIG -------------------------
local MAX_NUKES_PER_STRIKE = 4
local RETRY_DELAY          = 5
local MAX_RETRIES          = 10
local MAX_PREP_ATTEMPTS    = 3
local REBASE_RANGE_MULT    = 2
local AI_VS_AI             = true
local AI_ALERT_ONLY_IF_MET = true
local UNIT_SEARCH_RADIUS   = 2
local SPARE_ORIGINAL_CITIES = true
local DEBUG_LOG            = true   -- one line per launch / skipped strike
local DEBUG_TRACE          = false  -- breadcrumb trace before risky calls (turn on only to hunt a crash)
local TRACE_UNITS          = false  -- also per-unit / per-plot trace (very verbose)
local TRACE_EVERY_TURN     = false
local BLAST_SAFETY_MARGIN  = 1
local USE_CANNUKE_PRECHECK = true   -- if nukes stop firing entirely, set false
local PROTECT_THIRD_PARTY_TERRITORY = true -- skip blast areas touching borders of teams not at war with the AI

-- Retaliation safety
local RETALIATION_SAFETY_RADIUS         = 1
local RETALIATION_MAX_FRIENDLY          = 0
local RETALIATION_PROTECT_OWN_TERRITORY = false

-- Tactical strikes
local TACTICAL_ENABLED            = true
local TACTICAL_SCAN_INTERVAL      = 10
local TACTICAL_GROUP_RADIUS       = 2
local TACTICAL_MIN_GROUP_UNITS    = 3
local TACTICAL_BLAST_RADIUS       = 1
local TACTICAL_MIN_UNITS_IN_BLAST = 2
local TACTICAL_FRIENDLY_RADIUS    = 2
local TACTICAL_MAX_FRIENDLY       = 0
local TACTICAL_INCLUDE_LAND       = true
local TACTICAL_INCLUDE_SEA        = true
local TACTICAL_IGNORE_UNITS_IN_CITIES = true
local TACTICAL_REQUIRE_VISIBLE    = true
local TACTICAL_MAX_UNITS_SCANNED  = 300
local TACTICAL_MAX_SCAN_RANGE     = 18
local TACTICAL_SCAN_TARGET_TERRITORY = true
local TACTICAL_SCAN_UNOWNED_LAND    = false
local TACTICAL_SCAN_UNOWNED_WATER   = true

-- Combat class names (land) and unit type names (naval). Unknown names are reported and skipped.
local TACTICAL_LAND_COMBAT_CLASSES = { "UNITCOMBAT_MELEE", "UNITCOMBAT_SIEGE", "UNITCOMBAT_GUN", "UNITCOMBAT_ARMOR" }
local TACTICAL_NAVAL_UNIT_TYPES    = { "UNIT_BATTLESHIP", "UNIT_FUTURE_BATTLESHIP", "UNIT_CARRIER", "UNIT_AMERICAN_NIMITZ", "UNIT_NUCLEAR_CARRIER", "UNIT_SUPER_CARRIER" }
local TACTICAL_NUKE_RESERVE       = 0
local TACTICAL_RETARGET_RADIUS    = 2
local TACTICAL_PROTECT_OWN_TERRITORY = true
local TACTICAL_OWN_TERRITORY_RADIUS  = 1

-- Alerts
local SHOW_PREPARING_ALERT        = true
local SHOW_DETONATION_ALERT       = true
local SHOW_TACTICAL_WARNING_ALERT = true
local TACTICAL_WARNING_LOOKAT     = false -- camera move is a risky UI call during turn processing
local SAVE_KEY         = "AINukesStrike_State_v1"
local GRUDGE_KEY       = "AINukesStrike_Grudges_v1"
local TACTICAL_KEY     = "AINukesStrike_Tactical_v1"
local LOST_KEY         = "AINukesStrike_LostCities_v1"
-----------------------------------------------------------

local PHASE_ALERT = 1
local PHASE_ACT   = 2

local PlotDistance = Map.PlotDistance
local PlotXYWithRangeCheck = Map.PlotXYWithRangeCheck
local mathFloor, mathMax, mathMin = math.floor, math.max, math.min

-- Some builds do not expose xpcall; degrade to pcall rather than failing at load.
local xpcall = xpcall or function(f, handler)
    local ok, e = pcall(f)
    if ok then return true end
    local okh, msg = pcall(handler, e)
    return false, okh and msg or tostring(e)
end

local MAX_CIVS = tonumber(GameDefines.MAX_MAJOR_CIVS) or 22
local ENGINE_BLAST = tonumber(GameDefines.NUKE_BLAST_RADIUS) or 1
local BLAST_T      = mathMax(TACTICAL_BLAST_RADIUS, ENGINE_BLAST)
local GROUP_R      = mathMax(TACTICAL_GROUP_RADIUS, BLAST_T)
local FRIENDLY_R   = mathMax(TACTICAL_FRIENDLY_RADIUS, BLAST_T + BLAST_SAFETY_MARGIN)
local OWN_TERR_R   = mathMax(TACTICAL_OWN_TERRITORY_RADIUS, BLAST_T + BLAST_SAFETY_MARGIN)
local RETAL_R      = mathMax(RETALIATION_SAFETY_RADIUS, ENGINE_BLAST + BLAST_SAFETY_MARGIN)

local TRACE_ON  = DEBUG_TRACE
local TRACE_U_ON = DEBUG_TRACE and TRACE_UNITS

local function ValidCivID(id)
    return type(id) == "number" and id >= 0 and id < MAX_CIVS and id == mathFloor(id)
end

local function Log(msg)
    if DEBUG_LOG then print("AI Nuclear Retaliation: " .. msg) end
end
Log("engine nuke blast radius = " .. tostring(ENGINE_BLAST))

local traceTag = ""
local function Trace(msg)
    if TRACE_ON then print("AINuke> " .. traceTag .. msg) end
end
local function TraceU(msg)
    if TRACE_U_ON then print("AINuke>   " .. traceTag .. msg) end
end

-- Synced game-logic state
local plans    = {}
local grudges  = {}
local tactical = {}
local lostCities = {}
local spent    = {}   -- [owner*1000000+unitID] = turn committed (same-turn only, not saved)
local spentTurn = -1
local dirtyPlans, dirtyTac = false, false

-- UI-only state (never read by game logic)
local pendingStrikes = {}
local HAS_DETONATION_EVENT = (GameEvents.NuclearDetonation ~= nil)

-- Cache which unit types are nukes
local nukeTypes = {}
for row in GameInfo.Units() do
    if (row.NukeDamageLevel and row.NukeDamageLevel > 0)
       or row.Type == "UNIT_ATOMIC_BOMB"
       or row.Type == "UNIT_NUCLEAR_MISSILE" then
        nukeTypes[row.ID] = true
        print("AINuke> nuke unit type: " .. tostring(row.Type))
    end
end

----------------------------------------------------------
-- Lost-city memory
----------------------------------------------------------
local function IsLostCity(iAI, x, y)
    local l = lostCities[iAI]
    if not l then return false end
    for i = 1, #l do
        if l[i].x == x and l[i].y == y then return true end
    end
    return false
end

local function AddLostCity(iAI, x, y)
    if IsLostCity(iAI, x, y) then return false end
    local l = lostCities[iAI]
    if not l then l = {}; lostCities[iAI] = l end
    l[#l + 1] = { x = x, y = y }
    return true
end

local function RemoveLostCity(iAI, x, y)
    local l = lostCities[iAI]
    if not l then return false end
    local removed = false
    for i = #l, 1, -1 do
        if l[i].x == x and l[i].y == y then
            table.remove(l, i)
            removed = true
        end
    end
    return removed
end

local function IsSparedCity(city, iAI, x, y)
    if SPARE_ORIGINAL_CITIES and city:GetOriginalOwner() == iAI then return true end
    if city.GetPreviousOwner and city:GetPreviousOwner() == iAI then return true end
    return IsLostCity(iAI, x, y)
end

----------------------------------------------------------
-- Persistence
----------------------------------------------------------
local function ReadBlob(key)
    Trace("ReadBlob " .. key)
    local ok, v = pcall(function() return Modding.OpenSaveData().GetValue(key) end)
    if ok then return v end
    return nil
end

local function WriteBlob(key, value)
    Trace("WriteBlob " .. key)
    pcall(function() Modding.OpenSaveData().SetValue(key, value) end)
end

local function SafeField(s)
    return (tostring(s or ""):gsub("[,;|:]", "_"))
end

local function Persist()
    local parts = {}
    for id = 0, MAX_CIVS - 1 do
        local p = plans[id]
        if p then
            parts[#parts + 1] = table.concat({
                id, 0,
                p.phase or 0, p.turn or 0, p.target or -1,
                p.remaining or 0, p.preps or 0, p.retries or 0,
                SafeField(p.cityKey),
                p.cityX or "", p.cityY or "",
            }, ",")
        end
    end
    WriteBlob(SAVE_KEY, table.concat(parts, ";"))
end

local function PersistTactical()
    local g, t, lc = {}, {}, {}
    local maxID = MAX_CIVS - 1
    for id = 0, maxID do
        local gt = grudges[id]
        if gt then
            local ids = {}
            for tid = 0, maxID do
                if gt[tid] then ids[#ids + 1] = tid end
            end
            if #ids > 0 then g[#g + 1] = id .. ":" .. table.concat(ids, "|") end
        end
        local tr = tactical[id]
        if tr then
            t[#t + 1] = table.concat({ id, tr.turn, tr.target, tr.x, tr.y }, ",")
        end
        local l = lostCities[id]
        if l and #l > 0 then
            local c = {}
            for i = 1, #l do c[i] = l[i].x .. "_" .. l[i].y end
            lc[#lc + 1] = id .. ":" .. table.concat(c, "|")
        end
    end
    WriteBlob(GRUDGE_KEY, table.concat(g, ";"))
    WriteBlob(TACTICAL_KEY, table.concat(t, ";"))
    WriteBlob(LOST_KEY, table.concat(lc, ";"))
end

local function LoadState()
    pcall(function()
        local s = ReadBlob(SAVE_KEY)
        if type(s) ~= "string" or s == "" then return end
        for rec in string.gmatch(s, "[^;]+") do
            local f = {}
            for v in string.gmatch(rec .. ",", "([^,]*),") do f[#f + 1] = v end
            local id = tonumber(f[1])
            if ValidCivID(id) then
                local phase, target = tonumber(f[3]) or 0, tonumber(f[5]) or -1
                local remaining = mathMin(tonumber(f[6]) or 0, MAX_NUKES_PER_STRIKE)
                if (phase == PHASE_ALERT or phase == PHASE_ACT)
                   and ValidCivID(target) and remaining > 0 then
                    plans[id] = { phase = phase, turn = tonumber(f[4]) or 0, target = target,
                                  remaining = remaining,
                                  preps = mathMin(tonumber(f[7]) or 0, MAX_PREP_ATTEMPTS),
                                  retries = mathMin(tonumber(f[8]) or 0, MAX_RETRIES),
                                  cityKey = (f[9] and f[9] ~= "") and f[9] or nil,
                                  cityX = tonumber(f[10]), cityY = tonumber(f[11]) }
                end
            end
        end
    end)

    pcall(function()
        local g = ReadBlob(GRUDGE_KEY)
        if type(g) == "string" and g ~= "" then
            for rec in string.gmatch(g, "[^;]+") do
                local id, list = string.match(rec, "^(%d+):(.*)$")
                id = tonumber(id)
                if ValidCivID(id) and list then
                    local gt = {}
                    for v in string.gmatch(list, "%d+") do
                        local tid = tonumber(v)
                        if ValidCivID(tid) then gt[tid] = true end
                    end
                    grudges[id] = gt
                end
            end
        end
    end)

    pcall(function()
        local t = ReadBlob(TACTICAL_KEY)
        if type(t) == "string" and t ~= "" then
            for rec in string.gmatch(t, "[^;]+") do
                local f = {}
                for v in string.gmatch(rec .. ",", "([^,]*),") do f[#f + 1] = v end
                local id, turn, target = tonumber(f[1]), tonumber(f[2]), tonumber(f[3])
                local x, y = tonumber(f[4]), tonumber(f[5])
                if ValidCivID(id) and ValidCivID(target) and turn and x and y then
                    tactical[id] = { turn = turn, target = target, x = x, y = y }
                end
            end
        end
    end)

    pcall(function()
        local l = ReadBlob(LOST_KEY)
        if type(l) == "string" and l ~= "" then
            for rec in string.gmatch(l, "[^;]+") do
                local id, list = string.match(rec, "^(%d+):(.*)$")
                id = tonumber(id)
                if ValidCivID(id) and list then
                    local arr = {}
                    for x, y in string.gmatch(list, "(%d+)_(%d+)") do
                        arr[#arr + 1] = { x = tonumber(x), y = tonumber(y) }
                    end
                    if #arr > 0 then lostCities[id] = arr end
                end
            end
        end
    end)
end
LoadState()
Trace("state loaded")

local function ClearPlan(iAI)
    plans[iAI] = nil
    dirtyPlans = true
end

----------------------------------------------------------
-- Generic helpers
----------------------------------------------------------
local function CivName(pPlayer)
    return Locale.ConvertTextKey(pPlayer:GetCivilizationShortDescription())
end

local function CityName(key, fallback)
    if key then return Locale.ConvertTextKey(key) end
    return fallback
end

local function RealPop(city)
    local ok, v = pcall(city.GetRealPopulation, city)
    if ok and v then return v end
    return mathFloor(city:GetPopulation() ^ 2.8) * 1000
end

local function FormatNumber(n)
    local s = tostring(mathFloor(n))
    local out = s:reverse():gsub("(%d%d%d)", "%1,"):reverse()
    return (out:gsub("^,", ""))
end

local function MakeSpentKey(owner, id)
    return owner * 1000000 + id
end

local launchLedger = {}
-- Returns the record so the caller can roll it back if the launch fails.
local function RecordLaunch(iAI, x, y, kind)
    local rec = { iAI = iAI, x = x, y = y, turn = Game.GetGameTurn(), kind = kind }
    launchLedger[#launchLedger + 1] = rec
    if #launchLedger > 24 then table.remove(launchLedger, 1) end
    return rec
end

local function RollbackLaunch(rec)
    if launchLedger[#launchLedger] == rec then
        launchLedger[#launchLedger] = nil
    end
end

-- Takes plain values (never a unit object), so it is safe to call after a nuke is pushed.
local function MarkSpentKey(key)
    spent[key] = Game.GetGameTurn()
end

local function GetNukes(pPlayer)
    local list, turn = {}, Game.GetGameTurn()
    local pid = pPlayer:GetID()
    Trace("GetNukes: player " .. tostring(pid))
    for unit in pPlayer:Units() do
        if nukeTypes[unit:GetUnitType()]
           and spent[MakeSpentKey(pid, unit:GetID())] ~= turn
           and not (unit.IsDelayedDeath and unit:IsDelayedDeath()) then
            list[#list + 1] = unit
        end
    end
    Trace("GetNukes: found " .. #list)
    return list
end

local function HasNukes(pPlayer)
    if not pPlayer then return false end
    for unit in pPlayer:Units() do
        if nukeTypes[unit:GetUnitType()] then return true end
    end
    return false
end

local function CanNukeTarget(unit, x, y)
    if not USE_CANNUKE_PRECHECK or not unit.CanNukeAt then return true end
    local ok, r = pcall(unit.CanNukeAt, unit, x, y)
    if not ok then return true end
    return r and true or false
end

local function HiddenFrom(unit, teamID)
    if not unit.IsInvisible then return false end
    local ok, r = pcall(unit.IsInvisible, unit, teamID, false)
    return (ok and r) and true or false
end

local function GetCityList(pPlayer)
    local list = {}
    for city in pPlayer:Cities() do
        list[#list + 1] = { x = city:GetX(), y = city:GetY() }
    end
    return list
end

local function BuildTargets(pTarget, iAI, plan)
    local list = {}
    for city in pTarget:Cities() do
        local cx, cy = city:GetX(), city:GetY()
        if not (cx == plan.cityX and cy == plan.cityY)
           and not IsSparedCity(city, iAI, cx, cy) then
            list[#list + 1] = { x = cx, y = cy,
                                pop = city:GetPopulation(), nameKey = city:GetNameKey() }
        end
    end
    return list
end

local function CountEnemyUnits(x, y, aiTeam, aiTeamID)
    local R     = UNIT_SEARCH_RADIUS
    local count = 0
    for dx = -R, R do
        for dy = -R, R do
            local plot = PlotXYWithRangeCheck(x, y, dx, dy, R)
            if plot then
                for i = 0, plot:GetNumUnits() - 1 do
                    local u = plot:GetUnit(i)
                    if u and aiTeam:IsAtWar(u:GetTeam()) and not HiddenFrom(u, aiTeamID) then
                        count = count + 1
                    end
                end
            end
        end
    end
    return count
end

local function AreaScan(x, y, friendlyR, spareR, iAI, aiTeam)
    local R = mathMax(friendlyR, spareR)
    local count, cityBlocked, spared = 0, false, false
    for dx = -R, R do
        for dy = -R, R do
            local plot = PlotXYWithRangeCheck(x, y, dx, dy, R)
            if plot then
                local px, py = plot:GetX(), plot:GetY()
                local d = PlotDistance(x, y, px, py)
                local isCity = plot:IsCity()
                local city = isCity and plot:GetPlotCity() or nil
                if d <= friendlyR then
                    if city and not aiTeam:IsAtWar(city:GetTeam()) then
                        cityBlocked = true
                    end
                    for i = 0, plot:GetNumUnits() - 1 do
                        local u = plot:GetUnit(i)
                        if u and not aiTeam:IsAtWar(u:GetTeam()) then
                            count = count + 1
                        end
                    end
                end
                if city and d <= spareR and IsSparedCity(city, iAI, px, py) then
                    spared = true
                end
            end
        end
    end
    return count, cityBlocked, spared
end

local function TouchesOwnTerritory(x, y, aiTeamID, R)
    for dx = -R, R do
        for dy = -R, R do
            local plot = PlotXYWithRangeCheck(x, y, dx, dy, R)
            if plot and plot:GetTeam() == aiTeamID then return true end
        end
    end
    return false
end

-- True if any plot in the area is owned by a team that is neither the AI nor at war with it.
-- Hitting those borders can make the engine declare war mid-turn.
local function TouchesThirdPartyTerritory(x, y, aiTeamID, aiTeam, R)
    if not PROTECT_THIRD_PARTY_TERRITORY then return false end
    for dx = -R, R do
        for dy = -R, R do
            local plot = PlotXYWithRangeCheck(x, y, dx, dy, R)
            if plot then
                local o = plot:GetTeam()
                if o ~= -1 and o ~= aiTeamID and not aiTeam:IsAtWar(o) then
                    return true
                end
            end
        end
    end
    return false
end

----------------------------------------------------------
-- Tactical strike helpers
----------------------------------------------------------
local landClassIDs, navalTypeIDs = {}, {}
for i = 1, #TACTICAL_LAND_COMBAT_CLASSES do
    local name = TACTICAL_LAND_COMBAT_CLASSES[i]
    local row = GameInfo.UnitCombatInfos[name]
    if row then landClassIDs[row.ID] = true
    else print("AI Nuclear Retaliation: unknown combat class " .. tostring(name)) end
end
for i = 1, #TACTICAL_NAVAL_UNIT_TYPES do
    local name = TACTICAL_NAVAL_UNIT_TYPES[i]
    local row = GameInfo.Units[name]
    if row then navalTypeIDs[row.ID] = true
    else print("AI Nuclear Retaliation: unknown unit type " .. tostring(name)) end
end

local function BuildNukeReach(nukes)
    local reach = { x = {}, y = {}, r = {}, n = #nukes }
    for i = 1, #nukes do
        local u = nukes[i]
        reach.x[i], reach.y[i] = u:GetX(), u:GetY()
        reach.r[i] = mathMin(u:Range(), TACTICAL_MAX_SCAN_RANGE)
    end
    return reach
end

local function InNukeReach(reach, x, y)
    for i = 1, reach.n do
        if PlotDistance(reach.x[i], reach.y[i], x, y) <= reach.r[i] then return true end
    end
    return false
end

local function GatherTargetUnits(pTarget, aiTeamID, reach)
    local targetTeamID = pTarget:GetTeam()
    local px, py, pc, np, total = {}, {}, {}, 0, 0
    local index = {}
    Trace("Gather: player " .. tostring(pTarget:GetID()))
    for unit in pTarget:Units() do
        local isKey = false
        if TACTICAL_INCLUDE_SEA and navalTypeIDs[unit:GetUnitType()] then
            isKey = true
        elseif TACTICAL_INCLUDE_LAND and landClassIDs[unit:GetUnitCombatType()] then
            isKey = true
        end

        if isKey and not (unit.IsDelayedDeath and unit:IsDelayedDeath()) then
            local x, y = unit:GetX(), unit:GetY()
            if InNukeReach(reach, x, y) then
                local plot = Map.GetPlot(x, y)
                if plot and not (TACTICAL_IGNORE_UNITS_IN_CITIES and plot:IsCity()) then
                    local owner = plot:GetTeam()
                    local allowed = false
                    if owner == targetTeamID then
                        allowed = TACTICAL_SCAN_TARGET_TERRITORY
                    elseif owner == -1 then
                        if plot:IsWater() then
                            allowed = TACTICAL_SCAN_UNOWNED_WATER
                        else
                            allowed = TACTICAL_SCAN_UNOWNED_LAND
                        end
                    end
                    if allowed and (not TACTICAL_REQUIRE_VISIBLE
                                    or (plot:IsVisible(aiTeamID, false) and not HiddenFrom(unit, aiTeamID))) then
                        local k = x * 100000 + y
                        local idx = index[k]
                        if idx then
                            pc[idx] = pc[idx] + 1
                        else
                            np = np + 1
                            px[np], py[np], pc[np] = x, y, 1
                            index[k] = np
                        end
                        total = total + 1
                        if total >= TACTICAL_MAX_UNITS_SCANNED then break end
                    end
                end
            end
        end
    end
    Trace("Gather done: " .. total .. " key units on " .. np .. " plots")
    return px, py, pc, np, total
end

local function FindNukeInRange(nukes, x, y)
    if #nukes <= TACTICAL_NUKE_RESERVE then return nil end
    local best, bestD
    for n = 1, #nukes do
        local u = nukes[n]
        local d = PlotDistance(u:GetX(), u:GetY(), x, y)
        if d <= u:Range() and (not bestD or d < bestD) and CanNukeTarget(u, x, y) then
            best, bestD = u, d
        end
    end
    return best
end

local function FindTacticalGroup(pAI, pTarget, nukes, reach, anchorX, anchorY)
    local aiTeamID = pAI:GetTeam()
    local aiTeam   = Teams[aiTeamID]
    local iAI      = pAI:GetID()
    Trace("FindTacticalGroup: AI " .. iAI .. " vs player " .. tostring(pTarget:GetID()))
    local px, py, pc, np, total = GatherTargetUnits(pTarget, aiTeamID, reach)
    if total < TACTICAL_MIN_GROUP_UNITS then return nil end

    local bx, by, bGroup, bBlast
    for i = 1, np do
        local cx, cy = px[i], py[i]
        if not anchorX or PlotDistance(cx, cy, anchorX, anchorY) <= TACTICAL_RETARGET_RADIUS then
            local group, blast = 0, 0
            for j = 1, np do
                local d = PlotDistance(cx, cy, px[j], py[j])
                if d <= GROUP_R then
                    group = group + pc[j]
                    if d <= BLAST_T then blast = blast + pc[j] end
                end
            end

            if group >= TACTICAL_MIN_GROUP_UNITS
               and blast >= TACTICAL_MIN_UNITS_IN_BLAST
               and (not bx or blast > bBlast or (blast == bBlast and group > bGroup)) then
                if not (TACTICAL_PROTECT_OWN_TERRITORY and TouchesOwnTerritory(cx, cy, aiTeamID, OWN_TERR_R))
                   and not TouchesThirdPartyTerritory(cx, cy, aiTeamID, aiTeam, FRIENDLY_R) then
                    local friendly, cityBlocked, spared = AreaScan(cx, cy, FRIENDLY_R, BLAST_T + BLAST_SAFETY_MARGIN, iAI, aiTeam)
                    if friendly <= TACTICAL_MAX_FRIENDLY and not cityBlocked and not spared
                       and FindNukeInRange(nukes, cx, cy) then
                        bx, by, bGroup, bBlast = cx, cy, group, blast
                    end
                end
            end
        end
    end
    return bx, by, bGroup, bBlast
end

local function ScanForTactical(iAI, pAI)
    local gt = grudges[iAI]
    if not gt then return nil end

    local aiTeam = Teams[pAI:GetTeam()]
    local ids, ni = {}, 0
    for id = 0, MAX_CIVS - 1 do
        if gt[id] then
            local pT = Players[id]
            if pT and pT:IsAlive() and aiTeam:IsAtWar(pT:GetTeam()) then
                ni = ni + 1
                ids[ni] = id
            end
        end
    end
    if ni == 0 then return nil end
    Trace("ScanForTactical: AI " .. iAI .. " has " .. ni .. " war target(s)")

    local nukes = GetNukes(pAI)
    if #nukes <= TACTICAL_NUKE_RESERVE then return nil end
    local reach = BuildNukeReach(nukes)

    local best
    for k = 1, ni do
        local id = ids[k]
        local x, y, group, blast = FindTacticalGroup(pAI, Players[id], nukes, reach)
        if x and (not best or blast > best.blast
                  or (blast == best.blast and group > best.group)) then
            best = { target = id, x = x, y = y, group = group, blast = blast }
        end
    end
    return best
end

----------------------------------------------------------
-- Alert messages (local only; nothing here may affect game logic)
----------------------------------------------------------
local function SendAlert(text)
    if not Events.GameplayAlertMessage then return end
    Trace("UI: GameplayAlertMessage")
    Events.GameplayAlertMessage((text:gsub("%[NEWLINE%]", " ")))
end

local function IsVisibleToLocal(iAI, iTarget)
    local iActive = Game.GetActivePlayer()
    local pActive = Players[iActive]
    if not pActive or not pActive:IsAlive() then return false end
    if iActive == iAI or iActive == iTarget then return true end
    if Players[iTarget]:IsHuman() or not AI_ALERT_ONLY_IF_MET then return true end
    local team = Teams[pActive:GetTeam()]
    return team:IsHasMet(Players[iAI]:GetTeam()) or team:IsHasMet(Players[iTarget]:GetTeam())
end

local function QueuePreparing(iAI, plan)
    if not SHOW_PREPARING_ALERT then return end
    if not IsVisibleToLocal(iAI, plan.target) then return end
    SendAlert(CivName(Players[iAI]) .. " is preparing a nuclear strike after "
              .. CivName(Players[plan.target]) .. " captured "
              .. CityName(plan.cityKey, "one of its cities") .. ".")
end

local function QueueTacticalWarning(iAI, rec)
    if not SHOW_TACTICAL_WARNING_ALERT then return end
    local iActive = Game.GetActivePlayer()
    local pActive = Players[iActive]
    if not pActive or not pActive:IsAlive() then return end
    local pTarget = Players[rec.target]
    if not pTarget or pActive:GetTeam() ~= pTarget:GetTeam() then return end

    SendAlert("NUCLEAR WARNING! " .. CivName(Players[iAI])
              .. " is preparing a tactical nuclear strike on your massed forces near ("
              .. rec.x .. ", " .. rec.y .. "). It launches at the start of next turn - disperse your units now!")

    if TACTICAL_WARNING_LOOKAT then
        local plot = Map.GetPlot(rec.x, rec.y)
        if plot then UI.LookAt(plot) end
    end
end

local function QueueDetonation(rec)
    if not SHOW_DETONATION_ALERT then return end
    if not IsVisibleToLocal(rec.iAI, rec.target) then return end
    local plot = Map.GetPlot(rec.x, rec.y)
    local city = plot and plot:GetPlotCity()
    local after = city and RealPop(city) or 0
    local lost = mathMax((rec.realBefore or 0) - after, 0)

    local text = "Nuclear detonation over " .. CityName(rec.toKey, "a city") .. "! Launched by "
                 .. CivName(Players[rec.iAI]) .. " from " .. CityName(rec.fromKey, "a naval unit") .. "."
    if lost > 0 then text = text .. " " .. FormatNumber(lost) .. " lives lost." end
    SendAlert(text)
end

local function SafeUI(fn, a, b)
    local ok, err = pcall(fn, a, b)
    if not ok then print("AI Nuclear Retaliation (alert): " .. tostring(err)) end
end

----------------------------------------------------------
-- Strike execution
----------------------------------------------------------
local function PrunePending(turn)
    for i = #pendingStrikes, 1, -1 do
        if turn - pendingStrikes[i].turn > 5 then table.remove(pendingStrikes, i) end
    end
end

local function ScheduleRetry(iAI, plan, turn)
    plan.retries = plan.retries + 1
    if plan.retries > MAX_RETRIES then
        Log("AI " .. iAI .. " gave up its strike after " .. MAX_RETRIES .. " retries")
        ClearPlan(iAI)
        return
    end
    plan.phase = PHASE_ALERT
    plan.turn  = turn + RETRY_DELAY
    plan.preps = 0
end

local function TargetIsSafe(tc, iAI, aiTeam, aiTeamID)
    local friendly, cityBlocked, spared = AreaScan(tc.x, tc.y, RETAL_R, RETAL_R, iAI, aiTeam)
    if spared or cityBlocked then return false end
    if friendly > RETALIATION_MAX_FRIENDLY then return false end
    if RETALIATION_PROTECT_OWN_TERRITORY and TouchesOwnTerritory(tc.x, tc.y, aiTeamID, RETAL_R) then
        return false
    end
    if TouchesThirdPartyTerritory(tc.x, tc.y, aiTeamID, aiTeam, RETAL_R) then
        return false
    end
    return true
end

local function ExecutePlan(iAI, plan, turn)
    Trace("ExecutePlan: AI " .. iAI .. " -> player " .. tostring(plan.target) .. ", remaining " .. tostring(plan.remaining))
    local pAI     = Players[iAI]
    local pTarget = Players[plan.target]

    if not pAI or not pTarget or not pAI:IsAlive() or pAI:GetNumCities() == 0
       or not pTarget:IsAlive()
       or not Teams[pAI:GetTeam()]:IsAtWar(pTarget:GetTeam()) then
        ClearPlan(iAI)
        return
    end

    local nukes = GetNukes(pAI)
    if #nukes == 0 then ClearPlan(iAI) return end

    -- Remember only IDs; every unit is re-resolved right before it is used, so a unit
    -- that was consumed/killed earlier in this call is never touched through a stale handle.
    local nukeIDs = {}
    for n = 1, #nukes do nukeIDs[n] = nukes[n]:GetID() end
    nukes = nil

    local targets = BuildTargets(pTarget, iAI, plan)
    Trace("ExecutePlan: " .. #targets .. " candidate target(s)")
    if #targets == 0 then ClearPlan(iAI) return end

    PrunePending(turn)

    local aiTeamID = pAI:GetTeam()
    local aiTeam   = Teams[aiTeamID]
    local launched = 0
    local used     = {}
    local assigned = {}

    local function Safe(tc)
        if tc.safe == nil then
            tc.safe = TargetIsSafe(tc, iAI, aiTeam, aiTeamID)
            if not tc.safe then
                Log("AI " .. iAI .. " skips (" .. tc.x .. "," .. tc.y .. "): blast area not safe")
            end
        end
        return tc.safe
    end

    -- Pass 1: launch every nuke that already has a target in range
    for n = 1, #nukeIDs do
        if plan.remaining <= 0 then break end
        local uid  = nukeIDs[n]
        local unit = pAI:GetUnitByID(uid)
        if unit and not (unit.IsDelayedDeath and unit:IsDelayedDeath()) then
            -- Cache everything we need from the unit BEFORE it is ordered to nuke.
            local uowner = unit:GetOwner()
            local range = unit:Range()
            local ux, uy = unit:GetX(), unit:GetY()

            local skip = {}
            local best
            for _ = 1, 4 do
                best = nil
                local bestCount, bestUnits, bestPop
                for t = 1, #targets do
                    local tc = targets[t]
                    if not skip[t] and PlotDistance(ux, uy, tc.x, tc.y) <= range and Safe(tc) then
                        if not tc.units then
                            tc.units = CountEnemyUnits(tc.x, tc.y, aiTeam, aiTeamID)
                        end
                        local c = assigned[t] or 0
                        if not best
                           or c < bestCount
                           or (c == bestCount and (tc.units > bestUnits
                               or (tc.units == bestUnits and tc.pop > bestPop))) then
                            best, bestCount, bestUnits, bestPop = t, c, tc.units, tc.pop
                        end
                    end
                end
                if not best then break end
                if CanNukeTarget(unit, targets[best].x, targets[best].y) then break end
                skip[best] = true
                best = nil
            end

            if best then
                local tc = targets[best]

                local fromPlot = Map.GetPlot(ux, uy)
                local fromCity = fromPlot and fromPlot:GetPlotCity()
                local fromKey  = fromCity and fromCity:GetNameKey() or nil
                local realBefore = 0
                if SHOW_DETONATION_ALERT then
                    local toPlot = Map.GetPlot(tc.x, tc.y)
                    local toCity = toPlot and toPlot:GetPlotCity()
                    realBefore = toCity and RealPop(toCity) or 0
                end

                -- The nuke detonates INSIDE PushMission, so the NuclearDetonation event fires
                -- before PushMission returns. Register the records first, roll back on failure.
                local rec
                if SHOW_DETONATION_ALERT and HAS_DETONATION_EVENT then
                    rec = { iAI = iAI, target = plan.target, x = tc.x, y = tc.y,
                            fromKey = fromKey, toKey = tc.nameKey,
                            realBefore = realBefore, turn = turn }
                    pendingStrikes[#pendingStrikes + 1] = rec
                end
                local ledgerRec = RecordLaunch(iAI, tc.x, tc.y, "city strike")

                Trace("PushMission NUKE (city strike): unit " .. uid .. " to (" .. tc.x .. "," .. tc.y .. ")")
                local ok = pcall(unit.PushMission, unit, MissionTypes.MISSION_NUKE, tc.x, tc.y, 0, 0, 1)
                -- !! From here on the unit object must NOT be touched (it is consumed). !!
                unit = nil
                Trace("PushMission NUKE returned ok=" .. tostring(ok))
                if ok then
                    used[n] = true
                    MarkSpentKey(MakeSpentKey(uowner, uid))
                    launched = launched + 1
                    plan.remaining = plan.remaining - 1
                    dirtyPlans = true
                    assigned[best] = (assigned[best] or 0) + 1
                    Log("AI " .. iAI .. " CITY STRIKE nuke " .. uid .. " -> (" .. tc.x .. "," .. tc.y
                        .. ") turn " .. turn .. ", remaining " .. plan.remaining)
                    if DEBUG_LOG and pAI:GetUnitByID(uid) then
                        Log("note: nuke " .. uid .. " still exists after the push (mission queued, not yet executed)")
                    end

                    if SHOW_DETONATION_ALERT and not HAS_DETONATION_EVENT then
                        SafeUI(QueueDetonation, { iAI = iAI, target = plan.target, x = tc.x, y = tc.y,
                                                  fromKey = fromKey, toKey = tc.nameKey,
                                                  realBefore = realBefore, turn = turn })
                    end
                else
                    RollbackLaunch(ledgerRec)
                    if rec and pendingStrikes[#pendingStrikes] == rec then
                        pendingStrikes[#pendingStrikes] = nil
                    end
                end
            end
        end
    end

    -- Pass 2: rebase out-of-range nukes (never touches nukes marked used)
    local need  = plan.remaining
    local moved = 0
    if need > 0 then
        local myCities = GetCityList(pAI)
        for n = 1, #nukeIDs do
            if moved >= need then break end
            if not used[n] then
                local uid  = nukeIDs[n]
                local unit = pAI:GetUnitByID(uid)
                if unit and not (unit.IsDelayedDeath and unit:IsDelayedDeath()) then
                    local uowner = unit:GetOwner()
                    local range = unit:Range()
                    local rebaseRange = range * REBASE_RANGE_MULT
                    local ux, uy = unit:GetX(), unit:GetY()

                    local bestBase, bestDist
                    for m = 1, #myCities do
                        local mc = myCities[m]
                        if (mc.x ~= ux or mc.y ~= uy)
                           and PlotDistance(ux, uy, mc.x, mc.y) <= rebaseRange then
                            for t = 1, #targets do
                                local d = PlotDistance(mc.x, mc.y, targets[t].x, targets[t].y)
                                if d <= range and (not bestDist or d < bestDist) and Safe(targets[t]) then
                                    bestBase, bestDist = mc, d
                                end
                            end
                        end
                    end

                    if bestBase then
                        Trace("PushMission REBASE: unit " .. uid .. " to (" .. bestBase.x .. "," .. bestBase.y .. ")")
                        local ok = pcall(unit.PushMission, unit, MissionTypes.MISSION_REBASE,
                                         bestBase.x, bestBase.y)
                        unit = nil
                        if ok then
                            moved = moved + 1
                            MarkSpentKey(MakeSpentKey(uowner, uid))
                        end
                    end
                end
            end
        end
    end

    Trace("ExecutePlan: done, launched " .. launched .. ", moved " .. moved .. ", remaining " .. plan.remaining)
    dirtyPlans = true
    if plan.remaining <= 0 then
        ClearPlan(iAI)
    elseif moved > 0 and plan.preps < MAX_PREP_ATTEMPTS then
        plan.preps = plan.preps + 1
        plan.phase = PHASE_ACT
        plan.turn  = turn + 1
    else
        ScheduleRetry(iAI, plan, turn)
    end
end

local function ExecuteTactical(iAI, rec)
    Trace("ExecuteTactical: AI " .. iAI .. " warned spot (" .. rec.x .. "," .. rec.y .. ")")
    local pAI = Players[iAI]
    if not pAI or not pAI:IsAlive() or pAI:GetNumCities() == 0 then return end
    if plans[iAI] then return end

    local pTarget = Players[rec.target]
    if not pTarget or not pTarget:IsAlive()
       or not Teams[pAI:GetTeam()]:IsAtWar(pTarget:GetTeam()) then return end

    local nukes = GetNukes(pAI)
    if #nukes <= TACTICAL_NUKE_RESERVE then return end
    local reach = BuildNukeReach(nukes)

    local x, y = FindTacticalGroup(pAI, pTarget, nukes, reach, rec.x, rec.y)
    if not x then
        Log("AI " .. iAI .. " tactical strike cancelled (group gone or area no longer safe)")
        return
    end

    local unit = FindNukeInRange(nukes, x, y)
    if not unit then return end

    -- Cache before the push; do not touch the unit afterwards.
    local uid, uowner = unit:GetID(), unit:GetOwner()
    local ledgerRec = RecordLaunch(iAI, x, y, "tactical strike")
    Trace("PushMission NUKE (tactical): unit " .. uid .. " to (" .. x .. "," .. y .. ")")
    local ok = pcall(unit.PushMission, unit, MissionTypes.MISSION_NUKE, x, y, 0, 0, 1)
    unit = nil
    nukes = nil
    Trace("PushMission NUKE returned ok=" .. tostring(ok))
    if ok then
        MarkSpentKey(MakeSpentKey(uowner, uid))
        Log("AI " .. iAI .. " TACTICAL STRIKE nuke " .. uid .. " -> (" .. x .. "," .. y
            .. ") turn " .. Game.GetGameTurn())
    else
        RollbackLaunch(ledgerRec)
    end
end

----------------------------------------------------------
-- Event handlers
----------------------------------------------------------
local function CityCapturedBody(iOldOwner, bIsCapital, iX, iY, iNewOwner, iPop, bConquest)
    Trace("CityCaptureComplete at (" .. tostring(iX) .. "," .. tostring(iY) .. ") conquest=" .. tostring(bConquest))
    if bConquest == false then return end
    if iOldOwner == iNewOwner then return end
    if not ValidCivID(iOldOwner) then
        -- Minor civs / barbarians: nothing to track, but still clear any stale memory for the new owner.
        if ValidCivID(iNewOwner) and RemoveLostCity(iNewOwner, iX, iY) then PersistTactical() end
        return
    end

    if ValidCivID(iNewOwner) and RemoveLostCity(iNewOwner, iX, iY) then PersistTactical() end

    local pOld = Players[iOldOwner]
    local pNew = Players[iNewOwner]
    if not pOld or not pNew then return end

    if pOld:IsHuman() or pOld:IsMinorCiv() or pOld:IsBarbarian() then return end

    if AddLostCity(iOldOwner, iX, iY) then PersistTactical() end

    if pNew:IsMinorCiv() or pNew:IsBarbarian() then return end
    if not ValidCivID(iNewOwner) then return end
    if not pNew:IsHuman() and not AI_VS_AI then return end

    if TACTICAL_ENABLED then
        local gt = grudges[iOldOwner]
        if not gt then gt = {}; grudges[iOldOwner] = gt end
        if not gt[iNewOwner] then
            gt[iNewOwner] = true
            PersistTactical()
        end
    end

    if not HasNukes(pOld) then
        if plans[iOldOwner] then
            plans[iOldOwner] = nil
            Persist()
        end
        return
    end

    local plot = Map.GetPlot(iX, iY)
    local city = plot and plot:GetPlotCity()
    local cityKey = city and city:GetNameKey() or nil

    local plan = plans[iOldOwner]
    if plan then
        plan.remaining = mathMin(plan.remaining + 1, MAX_NUKES_PER_STRIKE)
        plan.target    = iNewOwner
        plan.cityKey   = cityKey
        plan.cityX, plan.cityY = iX, iY
    else
        plan = { phase = PHASE_ACT, turn = Game.GetGameTurn() + 1, target = iNewOwner,
                 remaining = 1, preps = 0, retries = 0, cityKey = cityKey,
                 cityX = iX, cityY = iY }
        plans[iOldOwner] = plan
        SafeUI(QueuePreparing, iOldOwner, plan)
    end
    Log("AI " .. iOldOwner .. " lost a city at (" .. iX .. "," .. iY .. "); strike plan now "
        .. plan.remaining .. " nuke(s)")
    Persist()
end

local function TraceError(e)
    local tb = ""
    if debug and debug.traceback then tb = "\n" .. debug.traceback("", 2) end
    return tostring(e) .. tb
end

local function OnCityCaptured(iOldOwner, bIsCapital, iX, iY, iNewOwner, iPop, bConquest)
    traceTag = "T" .. tostring(Game.GetGameTurn()) .. " capture " .. tostring(iOldOwner) .. "->" .. tostring(iNewOwner) .. " "
    local ok, err = xpcall(function()
        CityCapturedBody(iOldOwner, bIsCapital, iX, iY, iNewOwner, iPop, bConquest)
    end, TraceError)
    if not ok then print("AI Nuclear Retaliation (capture handler ERROR): " .. tostring(err)) end
    traceTag = ""
end

local function DoTurnLogic(iPlayer, turn)
    local plan   = plans[iPlayer]
    local grudge = TACTICAL_ENABLED and grudges[iPlayer]
    local planRan = false

    -- 1) City retaliation
    if plan and turn >= plan.turn then
        dirtyPlans = true
        if plan.phase == PHASE_ALERT then
            SafeUI(QueuePreparing, iPlayer, plan)
            plan.phase = PHASE_ACT
            plan.turn  = turn + 1
        else
            planRan = true
            ExecutePlan(iPlayer, plan, turn)
        end
    end

    if not TACTICAL_ENABLED then return end
    if planRan then return end

    -- 2) Tactical strike
    local tac = tactical[iPlayer]
    if tac then
        if turn >= tac.turn then
            tactical[iPlayer] = nil
            dirtyTac = true
            ExecuteTactical(iPlayer, tac)
        end
    elseif grudge and not plans[iPlayer]
           and (turn + iPlayer) % TACTICAL_SCAN_INTERVAL == 0 then
        local pAI = Players[iPlayer]
        if pAI and pAI:IsAlive() and pAI:GetNumCities() > 0 then
            local found = ScanForTactical(iPlayer, pAI)
            if found then
                local rec = { turn = turn + 1, target = found.target, x = found.x, y = found.y }
                tactical[iPlayer] = rec
                dirtyTac = true
                Log("AI " .. iPlayer .. " warns player " .. found.target .. " of a tactical strike at ("
                    .. found.x .. "," .. found.y .. ")")
                SafeUI(QueueTacticalWarning, iPlayer, rec)
            end
        end
    end
end

local function OnPlayerDoTurnBody(iPlayer)
    local turn = Game.GetGameTurn()

    -- New turn: forget last turn's committed nukes
    if turn ~= spentTurn then
        for k in pairs(spent) do spent[k] = nil end
        spentTurn = turn
    end

    if #pendingStrikes > 0 then PrunePending(turn) end

    local plan = plans[iPlayer]
    local tac  = tactical[iPlayer]
    if not plan and not tac and not (TACTICAL_ENABLED and grudges[iPlayer]) then
        return
    end

    local pPlayer = Players[iPlayer]
    if not pPlayer then return end

    -- Dead players: drop whatever we were holding for them
    if not pPlayer:IsAlive() then
        if plan then plans[iPlayer] = nil; dirtyPlans = true end
        if tac  then tactical[iPlayer] = nil; dirtyTac = true end
        if dirtyPlans then dirtyPlans = false; Persist() end
        if dirtyTac   then dirtyTac   = false; PersistTactical() end
        return
    end

    -- Only do the (full unit scan) work on turns where something here is actually due.
    local due = false
    if plan and turn >= plan.turn then due = true end
    if TACTICAL_ENABLED then
        if tac and turn >= tac.turn then due = true end
        if not tac and not plan and grudges[iPlayer]
           and (turn + iPlayer) % TACTICAL_SCAN_INTERVAL == 0 then
            due = true
        end
    end
    if not due then return end

    if not HasNukes(pPlayer) then
        if plan then
            plans[iPlayer] = nil
            Persist()
        end
        if tac then
            tactical[iPlayer] = nil
            PersistTactical()
        end
        return
    end

    traceTag = "T" .. tostring(turn) .. " P" .. tostring(iPlayer) .. " "
    if TRACE_EVERY_TURN then Trace("PlayerDoTurn: script entered") end

    local ok, err = xpcall(function() DoTurnLogic(iPlayer, turn) end, TraceError)
    if not ok then print("AI Nuclear Retaliation (turn logic ERROR): " .. tostring(err)) end

    if dirtyPlans then dirtyPlans = false; Persist() end
    if dirtyTac   then dirtyTac   = false; PersistTactical() end
    Trace("PlayerDoTurn: script returned (ok=" .. tostring(ok) .. ")")
    traceTag = ""
end

local function OnPlayerDoTurn(iPlayer)
    -- Outer guard: nothing in here may ever propagate an error into the engine's turn processing.
    local ok, err = xpcall(function() OnPlayerDoTurnBody(iPlayer) end, TraceError)
    if not ok then
        print("AI Nuclear Retaliation (PlayerDoTurn ERROR): " .. tostring(err))
        dirtyPlans, dirtyTac = false, false
        traceTag = ""
    end
end

-- Logs every nuclear detonation and whether this script launched it.
local function OnNuclearDetonation(iPlayer, iX, iY)
    local ok, err = pcall(function()
        local turn = Game.GetGameTurn()
        local ours
        for i = 1, #launchLedger do
            local r = launchLedger[i]
            if r.iAI == iPlayer and r.turn >= turn - 1 and PlotDistance(r.x, r.y, iX, iY) <= 1 then
                ours = r
                break
            end
        end

        if DEBUG_LOG then
            local info = ""
            local plot = Map.GetPlot(iX, iY)
            local city = plot and plot:GetPlotCity()
            if city then
                info = " | city there: original owner " .. tostring(city:GetOriginalOwner())
                       .. ", now owned by " .. tostring(city:GetOwner())
                       .. ", lost-by-launcher=" .. tostring(IsLostCity(iPlayer, iX, iY))
            end
            if ours then
                print("AINuke> DETONATION T" .. turn .. " by player " .. tostring(iPlayer) .. " at (" .. iX .. "," .. iY
                      .. ") = launched by THIS SCRIPT (" .. ours.kind .. " aimed at (" .. ours.x .. "," .. ours.y .. "))" .. info)
            else
                print("AINuke> DETONATION T" .. turn .. " by player " .. tostring(iPlayer) .. " at (" .. iX .. "," .. iY
                      .. ") = NOT launched by this script (engine AI or another mod)" .. info)
            end
        end

        for i = 1, #pendingStrikes do
            local rec = pendingStrikes[i]
            if rec.iAI == iPlayer and rec.x == iX and rec.y == iY then
                table.remove(pendingStrikes, i)
                SafeUI(QueueDetonation, rec)
                return
            end
        end
    end)
    if not ok then print("AINuke> detonation handler error: " .. tostring(err)) end
end

GameEvents.CityCaptureComplete.Add(OnCityCaptured)
GameEvents.PlayerDoTurn.Add(OnPlayerDoTurn)
if HAS_DETONATION_EVENT then
    GameEvents.NuclearDetonation.Add(OnNuclearDetonation)
else
    print("AINuke> NOTE: this build has no NuclearDetonation event; detonations cannot be attributed")
end

Trace("script loaded OK; events registered")
print("AINuke> script loaded OK")