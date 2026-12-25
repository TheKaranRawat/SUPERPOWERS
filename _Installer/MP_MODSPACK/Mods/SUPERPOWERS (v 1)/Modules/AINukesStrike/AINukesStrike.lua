--==========================================================
-- AI Nuclear Retaliation (game logic only, no UI)
--
-- When an AI loses a city, it tries to nuke the captor's
-- cities on its next turn. Add as InGameUIAddin, ONCE,
-- with the matching .xml (same name, same folder).
--
-- Multiplayer: uses only synced game state, fixed iteration
-- order, no randomness and nothing tied to the local player.
--==========================================================

local MAX_NUKES         = 3    -- most nukes owed against one captor
local MAX_PREP_ATTEMPTS = 3    -- rebase turns before backing off
local RETRY_DELAY       = 3    -- turns until the next attempt after backing off
local MAX_RETRIES       = 3
local AI_VS_AI          = true -- AI also retaliates against AI captors
local SPARE_BLAST       = true -- also skip targets whose blast reaches a lost city
local BLAST_RADIUS      = GameDefines.NUKE_BLAST_RADIUS or 2
local SAVE_KEY          = "AINukesStrike_State_v3"

-- Army / navy strikes (human players only)
local GROUP_STRIKES    = true
local GROUP_RADIUS     = 3  -- tiles counted around the centre
local GROUP_MIN_UNITS  = 7  -- "greater than 8"
-- Unit classes that can be the centre of a group
local KEY_CLASS_NAMES = {
    "UNITCLASS_CARRIER", "UNITCLASS_NUCLEAR_CARRIER", "UNITCLASS_SUPER_CARRIER", "UNITCLASS_BATTLESHIP", "UNITCLASS_FUTURE_BATTLESHIP", 
    "UNITCLASS_ARTILLERY", "UNITCLASS_SELF_PROPELLED_ARTILLERY", "UNITCLASS_ROCKET_ARTILLERY",
    "UNITCLASS_TANK", "UNITCLASS_MAIN_BATTLE_TANK", "UNITCLASS_MODERN_ARMOR",
}

local plans = {}  -- [aiID][captorID] = { turn, remaining, preps, retries }
local lost  = {}  -- [aiID] = list of { x, y } taken from that AI
local saveData = Modding.OpenSaveData()

local nukeTypes = {}
for row in GameInfo.Units() do
    if (row.NukeDamageLevel or -1) > 0 then nukeTypes[row.ID] = true end
end

----------------------------------------------------------
-- Save / load
----------------------------------------------------------
local lastSaved -- skip the database write when nothing changed
local function Save()
    local records = {}
    for id = 0, GameDefines.MAX_MAJOR_CIVS - 1 do
        for captor = 0, GameDefines.MAX_MAJOR_CIVS - 1 do
            local p = plans[id] and plans[id][captor]
            if p then
                records[#records + 1] = table.concat(
                    { "P", id, captor, p.turn, p.remaining, p.preps, p.retries }, ",")
            end
        end
        for _, c in ipairs(lost[id] or {}) do
            records[#records + 1] = table.concat({ "L", id, c.x, c.y }, ",")
        end
    end
    local state = table.concat(records, ";")
    if state ~= lastSaved then
        saveData.SetValue(SAVE_KEY, state)
        lastSaved = state
    end
end

local function Load()
    local s = saveData.GetValue(SAVE_KEY)
    if type(s) ~= "string" then return end
    for record in s:gmatch("[^;]+") do
        local f = {}
        for v in record:gmatch("[^,]+") do f[#f + 1] = v end
        local kind, id = f[1], tonumber(f[2])
        if kind == "P" then
            plans[id] = plans[id] or {}
            plans[id][tonumber(f[3])] = {
                turn = tonumber(f[4]), remaining = tonumber(f[5]),
                preps = tonumber(f[6]), retries = tonumber(f[7]) }
        elseif kind == "L" then
            lost[id] = lost[id] or {}
            table.insert(lost[id], { x = tonumber(f[3]), y = tonumber(f[4]) })
        end
    end
end

----------------------------------------------------------
-- Lost cities
----------------------------------------------------------
local function SetLost(id, x, y, isLost)
    local list = lost[id] or {}
    for i = #list, 1, -1 do
        if list[i].x == x and list[i].y == y then table.remove(list, i) end
    end
    if isLost then list[#list + 1] = { x = x, y = y } end
    lost[id] = list
end

-- True if nuking this city would hit one the AI founded or lost
local function IsSpared(id, city)
    if city:GetOriginalOwner() == id then return true end
    local x, y = city:GetX(), city:GetY()
    local radius = SPARE_BLAST and BLAST_RADIUS or 0
    for _, c in ipairs(lost[id] or {}) do
        local held = Map.GetPlot(c.x, c.y):GetPlotCity()
        if held and held:GetOwner() ~= id
           and Map.PlotDistance(x, y, c.x, c.y) <= radius then
            return true
        end
    end
    -- Founded by this AI, taken before the script was tracking it
    if SPARE_BLAST then
        for i = 0, GameDefines.MAX_CIV_PLAYERS - 1 do
            local p = Players[i]
            if i ~= id and p and p:IsAlive() then
                for other in p:Cities() do
                    if other:GetOriginalOwner() == id
                       and Map.PlotDistance(x, y, other:GetX(), other:GetY()) <= radius then
                        return true
                    end
                end
            end
        end
    end
    return false
end

----------------------------------------------------------
-- Strike
----------------------------------------------------------
-- True if a blast here would reach a city the AI currently holds
local function HitsOwnCity(pAI, x, y)
    for city in pAI:Cities() do
        if Map.PlotDistance(x, y, city:GetX(), city:GetY()) <= BLAST_RADIUS then
            return true
        end
    end
    return false
end

-- City in reach with the fewest nukes assigned, then the highest population
local function PickTarget(unit, targets)
    local best = nil
    for _, t in ipairs(targets) do
        if t.plot:IsCity() and unit:CanNukeAt(t.x, t.y)
           and (not best or t.hits < best.hits
                or (t.hits == best.hits and t.pop > best.pop)) then
            best = t
        end
    end
    return best
end

-- Own city this nuke can rebase to and fire from (closest to a target)
local function PickBase(unit, pAI, targets)
    local from, best, bestDist = unit:GetPlot(), nil, nil
    for city in pAI:Cities() do
        local x, y = city:GetX(), city:GetY()
        if unit:CanRebaseAt(from, x, y) then
            for _, t in ipairs(targets) do
                local d = Map.PlotDistance(x, y, t.x, t.y)
                if d > 0 and (unit:Range() <= 0 or d <= unit:Range()) then
                    if not bestDist or d < bestDist then
                        best, bestDist = city, d
                    end
                end
            end
        end
    end
    return best
end

-- Returns true if the plan should be kept
local function ExecutePlan(aiID, captorID, plan, turn)
    local pAI, pTarget = Players[aiID], Players[captorID]

    -- Store IDs, not unit objects: a blast can destroy other units
    local nukeIDs = {}
    for unit in pAI:Units() do
        if nukeTypes[unit:GetUnitType()] then
            nukeIDs[#nukeIDs + 1] = unit:GetID()
        end
    end

    local targets = {}
    for city in pTarget:Cities() do
        if not IsSpared(aiID, city) and not HitsOwnCity(pAI, city:GetX(), city:GetY()) then
            targets[#targets + 1] = { plot = city:Plot(), x = city:GetX(), y = city:GetY(),
                                      pop = city:GetPopulation(), hits = 0 }
        end
    end

    print("NUKE plan: ai", aiID, "turn", turn, "nukes", #nukeIDs, "targets", #targets, "owed", plan.remaining)

    -- Diagnostic: list everything in each blast that isn't at war with this AI
    local team = Teams[pAI:GetTeam()]
    for _, t in ipairs(targets) do
        local function Report(what, owner, plot)
            if owner >= 0 and not team:IsAtWar(Players[owner]:GetTeam()) then
                print("NUKE blocker: target", t.x, t.y, what, "owner", owner,
                      Players[owner]:GetCivilizationShortDescription(), "at", plot:GetX(), plot:GetY())
            end
        end
        for dx = -BLAST_RADIUS, BLAST_RADIUS do
            for dy = -BLAST_RADIUS, BLAST_RADIUS do
                local plot = Map.PlotXYWithRangeCheck(t.x, t.y, dx, dy, BLAST_RADIUS)
                if plot then
                    Report("territory", plot:GetOwner(), plot)
                    for i = 0, plot:GetNumUnits() - 1 do
                        Report("unit", plot:GetUnit(i):GetOwner(), plot)
                    end
                end
            end
        end
    end

    -- Nothing to fire or nothing to hit yet: keep waiting
    if #nukeIDs == 0 or #targets == 0 then
        plan.turn = turn + 1
        return true
    end

    local waiting, tired = {}, false
    for _, id in ipairs(nukeIDs) do
        if plan.remaining <= 0 then return false end
        local unit = pAI:GetUnitByID(id)
        if unit then
            print("NUKE unit", id, "moves", unit:MovesLeft(), "range", unit:Range(), "at", unit:GetX(), unit:GetY())
            if unit:MovesLeft() <= 0 then
                tired = true
            else
                local t = PickTarget(unit, targets)
                for _, c in ipairs(targets) do
                    print("NUKE check: target", c.x, c.y, "distance",
                          Map.PlotDistance(unit:GetX(), unit:GetY(), c.x, c.y),
                          "canNuke", unit:CanNukeAt(c.x, c.y), "picked", t == c)
                end
                if t then
                    unit:PushMission(MissionTypes.MISSION_NUKE, t.x, t.y)
                    local after = pAI:GetUnitByID(id)
                    if not after or after:IsDelayedDeath() or after:MovesLeft() <= 0 then
                        t.hits = t.hits + 1
                        plan.remaining = plan.remaining - 1
                    end
                else
                    waiting[#waiting + 1] = id
                end
            end
        end
    end
    if plan.remaining <= 0 then return false end

    local moved = 0
    for _, id in ipairs(waiting) do
        if moved >= plan.remaining then break end
        local unit = pAI:GetUnitByID(id)
        local base = unit and PickBase(unit, pAI, targets)
        if base then
            unit:PushMission(MissionTypes.MISSION_REBASE, base:GetX(), base:GetY())
            moved = moved + 1
        end
    end

    if moved > 0 and plan.preps < MAX_PREP_ATTEMPTS then
        plan.preps = plan.preps + 1
        plan.turn  = turn + 1
    elseif moved == 0 and tired then
        plan.turn  = turn + 1
    else
        plan.preps   = 0
        plan.retries = plan.retries + 1
        plan.turn    = turn + RETRY_DELAY
    end
    return plan.retries <= MAX_RETRIES
end

----------------------------------------------------------
-- Events
----------------------------------------------------------
local function OnCityCaptured(iOldOwner, _, iX, iY, iNewOwner, _, bConquest)
    if iOldOwner == iNewOwner then return end

    -- A city that comes back is no longer lost
    if lost[iNewOwner] then SetLost(iNewOwner, iX, iY, false) end

    local pOld, pNew = Players[iOldOwner], Players[iNewOwner]
    if bConquest == false or not pOld or not pNew
       or pOld:IsHuman() or pOld:IsMinorCiv() or pOld:IsBarbarian() then
        Save()
        return
    end

    SetLost(iOldOwner, iX, iY, true)

    if not pNew:IsMinorCiv() and not pNew:IsBarbarian()
       and (AI_VS_AI or pNew:IsHuman()) then
        plans[iOldOwner] = plans[iOldOwner] or {}
        local old = plans[iOldOwner][iNewOwner]
        local nextTurn = Game.GetGameTurn() -- fires on the AI's next turn
        plans[iOldOwner][iNewOwner] = {
            turn      = old and math.min(old.turn, nextTurn) or nextTurn,
            remaining = math.min((old and old.remaining or 0) + 1, MAX_NUKES),
            preps     = 0,
            retries   = 0,
        }
    end
    print("NUKE capture: victim", iOldOwner, "captor", iNewOwner, "turn", Game.GetGameTurn())
    Save()
end

local function OnPlayerDoTurn(iPlayer)
    local mine = plans[iPlayer]
    if not mine then return end

    local turn, pAI = Game.GetGameTurn(), Players[iPlayer]
    for captor = 0, GameDefines.MAX_MAJOR_CIVS - 1 do
        local plan = mine[captor]
        if plan then
            local pTarget = Players[captor]
            -- Checked every turn so peace cancels the debt at once
            if not pAI:IsAlive() or not pTarget:IsAlive()
               or not Teams[pAI:GetTeam()]:IsAtWar(pTarget:GetTeam()) then
                mine[captor] = nil
            elseif turn >= plan.turn
                   and not ExecutePlan(iPlayer, captor, plan, turn) then
                mine[captor] = nil
            end
        end
    end
    Save()
end

----------------------------------------------------------
-- Army / navy strikes (human players only, no LOS needed)
----------------------------------------------------------

-- Only these can be the centre of a group (unit classes include unique units)
local KEY_CLASSES = {}
for _, name in ipairs(KEY_CLASS_NAMES) do
    local row = GameInfo.UnitClasses[name]
    if row then KEY_CLASSES[row.ID] = true
    else print("AI nukes: unknown unit class " .. name) end
end

-- Blast may spill onto own land. No own or spared cities, no own units, nothing belonging to a team we're at peace with
local function BlastIsSafe(aiID, x, y)
    local team = Teams[Players[aiID]:GetTeam()]
    local myTeam = Players[aiID]:GetTeam()
    local function Protected(owner)
        if owner < 0 then return false end
        local t = Players[owner]:GetTeam()
        return t == myTeam or not team:IsAtWar(t)
    end
    local r = BLAST_RADIUS
    for dx = -r, r do
        for dy = -r, r do
            local plot = Map.PlotXYWithRangeCheck(x, y, dx, dy, r)
            if plot then
                local owner = plot:GetOwner()
                if owner ~= aiID and Protected(owner) then return false end
                local city = plot:GetPlotCity()
                if city and (city:GetOwner() == aiID or IsSpared(aiID, city)) then return false end
                for i = 0, plot:GetNumUnits() - 1 do
                    if Protected(plot:GetUnit(i):GetOwner()) then return false end
                end
            end
        end
    end
    return true
end

local function OnGroupStrikeTurn(aiID)
    local pAI = Players[aiID]
    if not GROUP_STRIKES or not pAI or not pAI:IsAlive() or pAI:IsHuman()
       or pAI:IsMinorCiv() or pAI:IsBarbarian() then return end

    -- Cheapest exit first: most AIs have no ready nuke
    local nukes = {}
    for unit in pAI:Units() do
        if nukeTypes[unit:GetUnitType()] and unit:MovesLeft() > 0 then
            nukes[#nukes + 1] = unit
        end
    end
    if #nukes == 0 then return end

    local team = Teams[pAI:GetTeam()]
    -- Where each ready nuke is and how far it reaches
    local launches = {}
    for _, nuke in ipairs(nukes) do
        launches[#launches + 1] = { x = nuke:GetX(), y = nuke:GetY(), range = nuke:Range() }
    end
    local function InReach(x, y, extra)
        for _, l in ipairs(launches) do
            if Map.PlotDistance(l.x, l.y, x, y) <= l.range + extra then return true end
        end
        return false
    end

    local enemies = {}
    for i = 0, GameDefines.MAX_MAJOR_CIVS - 1 do
        local p = Players[i]
        if p and p:IsAlive() and p:IsHuman() and team:IsAtWar(p:GetTeam()) then
            for unit in p:Units() do
                if unit:IsCombatUnit() and unit:GetDomainType() ~= DomainTypes.DOMAIN_AIR
                   and unit:GetPlot():GetOwner() ~= aiID
                   -- extra radius: units just past the range still count in a group
                   and InReach(unit:GetX(), unit:GetY(), GROUP_RADIUS) then
                    enemies[#enemies + 1] = { x = unit:GetX(), y = unit:GetY(),
                                              key = KEY_CLASSES[unit:GetUnitClassType()] }
                end
            end
        end
    end
    if #enemies < GROUP_MIN_UNITS then return end

    local bestCount, bestUnit, bestSpot = GROUP_MIN_UNITS - 1, nil, nil
    for _, centre in ipairs(enemies) do
        if centre.key and InReach(centre.x, centre.y, 0) then
            local count = 0
            for _, e in ipairs(enemies) do
                if Map.PlotDistance(centre.x, centre.y, e.x, e.y) <= GROUP_RADIUS then
                    count = count + 1
                end
            end
            if count > bestCount then
                for _, nuke in ipairs(nukes) do
                    if nuke:CanNukeAt(centre.x, centre.y) then
                        if BlastIsSafe(aiID, centre.x, centre.y) then
                            bestCount, bestUnit, bestSpot = count, nuke, centre
                        end
                        break
                    end
                end
            end
        end
    end

    -- One group strike per AI per turn
    if bestUnit then
        bestUnit:PushMission(MissionTypes.MISSION_NUKE, bestSpot.x, bestSpot.y)
    end
end

Load()
GameEvents.CityCaptureComplete.Add(OnCityCaptured)
GameEvents.PlayerDoTurn.Add(OnPlayerDoTurn)
-- Registered second, so city retaliation gets first pick of the nukes
GameEvents.PlayerDoTurn.Add(OnGroupStrikeTurn)