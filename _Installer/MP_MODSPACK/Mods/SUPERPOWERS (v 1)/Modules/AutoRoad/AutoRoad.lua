--------------------------------------------------------------------------------
-- AutoRoadNetwork.lua  (Civ 5 / BNW)
--
-- * After ROAD_TECH, builds a web of roads between your cities. Nearby pairs are
--   handled first; a road is added only if the existing route is too long.
-- * Cities the web leaves cut off are then joined to the network.
-- * Junctions that would draw clusters of triangles are avoided.
-- * After RAILROAD_TECH all managed roads are upgraded to railroads.
-- * Each city is also linked to the nearest foreign city / city-state.
--
-- Determinism: GameEvents only, no randomness, integer path costs, every
-- decision list sorted with full tie-breaks, all planning state saved.
--------------------------------------------------------------------------------

local CONFIG = {
    TURN_INTERVAL                  = 3,      -- run every N turns (per player)
    STAGGER_BY_PLAYER              = true,

    ROAD_TECH                      = "TECH_THE_WHEEL",  -- "" or false = no requirement
    RAILROAD_TECH                  = "TECH_RAILROAD",

    -- density: a road is added when the current route exceeds distance * percent / 100
    DETOUR_PERCENT                 = 150,
    NEAR_DETOUR_PERCENT            = 120,    -- for close neighbours
    CAPITAL_DETOUR_PERCENT         = 125,
    NEAR_DISTANCE                  = 7,
    MAX_LINK_DISTANCE              = 14,     -- farther pairs are linked only if otherwise cut off
    NEIGHBORS_PER_CITY             = 6,
    REFRESH_TURNS                  = 20,     -- re-check the whole web this often

    -- path costs (integers, so results are identical on every machine)
    COST_REUSE                     = 7,      -- tile that already has a road
    COST_NEW                       = 10,
    COST_HILLS                     = 10,
    COST_FEATURE                   = 10,
    COST_RIVER                     = 5,
    COST_TRIANGLE                  = 20,     -- new tile that closes one triangle

    -- performance limits (per player, per run)
    MAX_SEARCH_NODES               = 2500,
    MAX_SEARCHES_PER_PASS          = 3,
    MAX_CHECKS_PER_PASS            = 16,

    FOREIGN_ROADS_ENABLED          = true,
    FOREIGN_ROAD_DISTANCE          = 8,
    FOREIGN_INCLUDE_MAJORS         = true,
    FOREIGN_INCLUDE_CITY_STATES    = true,
    FOREIGN_REQUIRE_PEACE          = true,
    FOREIGN_CANDIDATES             = 2,
    FOREIGN_RETRY_TURNS            = 15,

    REPAIR_PILLAGED_ROADS          = true,
    ALLOW_NEUTRAL_TERRITORY        = true,
    APPLY_TO_HUMANS                = true,
    APPLY_TO_AI                    = true,
    USE_SAVE_DATA                  = true,
    DEBUG                          = false,
}

--------------------------------------------------------------------------------
-- Helpers
--------------------------------------------------------------------------------
local SAVE_PREFIX = "AUTOROADNET_P"
local ROUTE_NONE_RANK, ROUTE_ROAD_RANK, ROUTE_RAIL_RANK = 0, 1, 2

-- RouteTypes is not a global in Civ 5; route IDs come from GameInfoTypes
local ROUTE_ROAD     = GameInfoTypes["ROUTE_ROAD"] or 0
local ROUTE_RAILROAD = GameInfoTypes["ROUTE_RAILROAD"] or 1

local function Log(...)
    if CONFIG.DEBUG then print("[AutoRoadNetwork]", ...) end
end

local function ResolveTech(name)
    if name == nil or name == false or name == "" then return false end -- no requirement
    local id = GameInfoTypes[name]
    if id == nil then
        print("[AutoRoadNetwork] ERROR: unknown tech '" .. tostring(name) .. "' - feature disabled")
        return nil
    end
    return id
end

-- false = no requirement, nil = invalid (disabled), number = tech ID
local ROAD_TECH_ID = ResolveTech(CONFIG.ROAD_TECH)
local RAIL_TECH_ID = ResolveTech(CONFIG.RAILROAD_TECH)

local function HasTech(player, techID)
    if techID == false then return true end
    if techID == nil then return false end
    local team = Teams[player:GetTeam()]
    return team ~= nil and team:GetTeamTechs():HasTech(techID)
end

local function RouteRank(routeType)
    if routeType == ROUTE_RAILROAD then return ROUTE_RAIL_RANK end
    if routeType == ROUTE_ROAD then return ROUTE_ROAD_RANK end
    return ROUTE_NONE_RANK
end

local mapW = nil
local function MapWidth()
    if mapW == nil then mapW = Map.GetGridSize() end
    return mapW
end

local function KeyOf(x, y) return y * MapWidth() + x end
local function XYOf(key)
    local w = MapWidth()
    local x = key % w
    return x, (key - x) / w
end

local function IsEligible(player)
    if player == nil or not player:IsAlive() then return false end
    if player:IsBarbarian() or player:IsMinorCiv() then return false end
    if player:IsHuman() then return CONFIG.APPLY_TO_HUMANS end
    return CONFIG.APPLY_TO_AI
end

local function Split(s, sep)
    local out = {}
    if s == nil or s == "" then return out end
    local pos = 1
    while true do
        local a, b = string.find(s, sep, pos, true)
        if not a then
            out[#out + 1] = string.sub(s, pos)
            break
        end
        out[#out + 1] = string.sub(s, pos, a - 1)
        pos = b + 1
    end
    return out
end

--------------------------------------------------------------------------------
-- State (per player)
--   tiles[key]   = foreign owner the road was built for, or -1
--   sig, cursor  = progress through the pair list
--   done         = turn the last full check finished (-1 = still planning)
--------------------------------------------------------------------------------
local saveDB = nil
if CONFIG.USE_SAVE_DATA and Modding and Modding.OpenSaveData then
    local ok, db = pcall(Modding.OpenSaveData)
    if ok then saveDB = db end
end

local States = {}

local function SortedKeys(t)
    local keys = {}
    for k in pairs(t) do keys[#keys + 1] = k end   -- order fixed by the sort below
    table.sort(keys)
    return keys
end

local function AddTile(st, key, owner)
    if st.tiles[key] == nil then
        st.tiles[key] = owner
        st.order[#st.order + 1] = key
    end
end

local function LoadState(pid)
    local st = { tiles = {}, order = {}, sig = "", cursor = 0, done = -1, foreign = {}, foreignTry = {} }
    if not saveDB then return st end
    local ok, raw = pcall(saveDB.GetValue, SAVE_PREFIX .. pid)
    if not ok or not raw or raw == "" then return st end
    raw = tostring(raw)
    local sec = Split(raw, "#")
    if sec[1] == "v2" then
        st.sig, st.cursor, st.done = sec[2] or "", tonumber(sec[3]) or 0, tonumber(sec[4]) or -1
        for _, rec in ipairs(Split(sec[5], ";")) do
            local f = Split(rec, ":")
            if tonumber(f[1]) then AddTile(st, tonumber(f[1]), tonumber(f[2]) or -1) end
        end
        for _, rec in ipairs(Split(sec[6], ";")) do
            if tonumber(rec) then st.foreign[tonumber(rec)] = true end
        end
        for _, rec in ipairs(Split(sec[7], ";")) do
            local f = Split(rec, ":")
            if tonumber(f[1]) and tonumber(f[2]) then st.foreignTry[tonumber(f[1])] = tonumber(f[2]) end
        end
    else
        -- previous format: capID # cid:kind:rail:path:other ; ... # pending # foreignTry
        for _, rec in ipairs(Split(sec[2], ";")) do
            local f = Split(rec, ":")
            for _, k in ipairs(Split(f[4], ",")) do
                if tonumber(k) then AddTile(st, tonumber(k), tonumber(f[5]) or -1) end
            end
            if f[2] == "F" and tonumber(f[1]) then st.foreign[tonumber(f[1])] = true end
        end
    end
    return st
end

local function GetState(pid)
    local st = States[pid]
    if st == nil then
        st = LoadState(pid)
        States[pid] = st
    end
    return st
end

local function SaveState(pid)
    local st = States[pid]
    if not saveDB or st == nil then return end
    local tiles, foreign, tries = {}, {}, {}
    for i = 1, #st.order do
        local k = st.order[i]
        tiles[i] = k .. ":" .. st.tiles[k]
    end
    for _, cid in ipairs(SortedKeys(st.foreign)) do foreign[#foreign + 1] = cid end
    for _, cid in ipairs(SortedKeys(st.foreignTry)) do tries[#tries + 1] = cid .. ":" .. st.foreignTry[cid] end
    pcall(saveDB.SetValue, SAVE_PREFIX .. pid, table.concat({
        "v2", st.sig, st.cursor, st.done,
        table.concat(tiles, ";"), table.concat(foreign, ";"), table.concat(tries, ";") }, "#"))
end

--------------------------------------------------------------------------------
-- Map access
--------------------------------------------------------------------------------
-- Map geometry never changes, so neighbours are computed once per tile.
-- Directions 0..5 go round the hex, so d and d+1 are adjacent to each other.
local neighbourCache = {}
local function Neighbours(key)
    local r = neighbourCache[key]
    if r then return r end
    local x, y = XYOf(key)
    r = {}
    for d = 0, 5 do
        local p = Map.PlotDirection(x, y, d)
        r[d + 1] = p and KeyOf(p:GetX(), p:GetY()) or false
    end
    neighbourCache[key] = r
    return r
end

local function PlotOf(key) return Map.GetPlot(XYOf(key)) end

local function IsRoadLike(plot)
    return plot:IsCity() or RouteRank(plot:GetRouteType()) > ROUTE_NONE_RANK
end

local function CanCross(plot, pid, allowedOwner)
    if plot:IsWater() or plot:IsImpassable() then return false end
    if plot.IsMountain and plot:IsMountain() then return false end
    if plot.IsNaturalWonder and plot:IsNaturalWonder() then return false end
    local owner = plot:GetOwner()
    if owner == pid or owner == allowedOwner then return true end
    return owner < 0 and CONFIG.ALLOW_NEUTRAL_TERRITORY
end

-- Breadth-first walk over existing usable roads. Stops at goalKey or maxSteps.
-- Returns (reachedGoal, visitedSet).
local function WalkRoads(pid, startKey, goalKey, maxSteps)
    local seen, frontier, steps = { [startKey] = true }, { startKey }, 0
    while #frontier > 0 and steps < maxSteps do
        steps = steps + 1
        local nextFrontier = {}
        for i = 1, #frontier do
            local nbs = Neighbours(frontier[i])
            for d = 1, 6 do
                local k = nbs[d]
                if k and not seen[k] then
                    local p = PlotOf(k)
                    local owner = p:GetOwner()
                    local usable = (p:IsCity() and owner == pid)
                        or (not p:IsCity() and (owner == pid or owner < 0)
                            and RouteRank(p:GetRouteType()) > ROUTE_NONE_RANK
                            and not (p.IsRoutePillaged and p:IsRoutePillaged()))
                    if usable then
                        if k == goalKey then return true, seen end
                        seen[k] = true
                        nextFrontier[#nextFrontier + 1] = k
                    end
                end
            end
        end
        frontier = nextFrontier
    end
    return false, seen
end

--------------------------------------------------------------------------------
-- Path finding (A*, bounded, integer costs)
--------------------------------------------------------------------------------
-- Number of triangles a new road tile would draw with roads around it
-- (Civ 5 visually joins every pair of adjacent road tiles).
local function Triangles(key, cur, prev)
    local nbs, road = Neighbours(key), {}
    for d = 1, 6 do
        local k = nbs[d]
        road[d] = k and (k == cur or k == prev or IsRoadLike(PlotOf(k))) or false
    end
    local count = 0
    for d = 1, 6 do
        if road[d] and road[d % 6 + 1] then count = count + 1 end
    end
    return count
end

-- relaxed: used only to rescue a cut-off city
local function FindPath(pid, startKey, goalKey, allowedOwner, relaxed)
    if startKey == goalKey then return nil end
    local sx, sy = XYOf(startKey)
    local gx, gy = XYOf(goalKey)
    local direct = Map.PlotDistance(sx, sy, gx, gy)
    local slack = math.max(6, math.floor(direct / 2))
    if relaxed then slack = slack + 14 end
    local maxTotal = direct + slack
    local maxNodes = CONFIG.MAX_SEARCH_NODES * (relaxed and 2 or 1)

    local heap, n, seq = {}, 0, 0
    local function less(a, b)
        if a.f ~= b.f then return a.f < b.f end
        if a.h ~= b.h then return a.h < b.h end
        return a.s < b.s
    end
    local function push(k, f, h)
        n, seq = n + 1, seq + 1
        local node, i = { k = k, f = f, h = h, s = seq }, n
        while i > 1 do
            local p = math.floor(i / 2)
            if not less(node, heap[p]) then break end
            heap[i] = heap[p]; i = p
        end
        heap[i] = node
    end
    local function pop()
        local top, last = heap[1], heap[n]
        heap[n] = nil
        n = n - 1
        local i = 1
        while n > 0 do
            local c = i * 2
            if c > n then break end
            if c < n and less(heap[c + 1], heap[c]) then c = c + 1 end
            if not less(heap[c], last) then break end
            heap[i] = heap[c]; i = c
        end
        if n > 0 then heap[i] = last end
        return top.k
    end

    local g, from, closed, expanded = { [startKey] = 0 }, {}, {}, 0
    push(startKey, direct * CONFIG.COST_REUSE, direct * CONFIG.COST_REUSE)

    while n > 0 do
        local cur = pop()
        if not closed[cur] then
            if cur == goalKey then
                local path, k = {}, cur
                while k do table.insert(path, 1, k); k = from[k] end
                return path
            end
            closed[cur] = true
            expanded = expanded + 1
            if expanded > maxNodes then return nil end

            local nbs, curPlot = Neighbours(cur), PlotOf(cur)
            for d = 1, 6 do
                local nk = nbs[d]
                if nk and not closed[nk] then
                    local nx, ny = XYOf(nk)
                    local toGoal = Map.PlotDistance(nx, ny, gx, gy)
                    if Map.PlotDistance(sx, sy, nx, ny) + toGoal <= maxTotal then
                        local plot, cost = PlotOf(nk), nil
                        if nk == goalKey then
                            cost = CONFIG.COST_NEW
                        elseif CanCross(plot, pid, allowedOwner) then
                            if IsRoadLike(plot) then
                                cost = CONFIG.COST_REUSE
                            else
                                local tri = Triangles(nk, cur, from[cur])
                                if tri < 2 or relaxed then
                                    cost = CONFIG.COST_NEW + tri * CONFIG.COST_TRIANGLE
                                    if plot:IsHills() then cost = cost + CONFIG.COST_HILLS end
                                    if plot:GetFeatureType() >= 0 then cost = cost + CONFIG.COST_FEATURE end
                                    if curPlot.IsRiverCrossing and curPlot:IsRiverCrossing(d - 1) then
                                        cost = cost + CONFIG.COST_RIVER
                                    end
                                end
                            end
                        end
                        if cost then
                            local ng = g[cur] + cost
                            if g[nk] == nil or ng < g[nk] then
                                g[nk], from[nk] = ng, cur
                                local h = toGoal * CONFIG.COST_REUSE
                                push(nk, ng + h, h)
                            end
                        end
                    end
                end
            end
        end
    end
    return nil
end

--------------------------------------------------------------------------------
-- Building / maintaining
--------------------------------------------------------------------------------
local function IsAtWarWith(player, otherPid)
    local other = Players[otherPid]
    return other ~= nil and Teams[player:GetTeam()]:IsAtWar(other:GetTeam())
end

local function SetRoute(plot, routeType, repair)
    if RouteRank(plot:GetRouteType()) < RouteRank(routeType) then
        plot:SetRouteType(routeType)
        if plot.SetRoutePillaged then plot:SetRoutePillaged(false) end
        return true
    elseif repair and plot.IsRoutePillaged and plot:IsRoutePillaged() then
        plot:SetRoutePillaged(false)
        return true
    end
    return false
end

-- returns true if the map changed
local function Build(player, pid, st, path, foreignOwner)
    local routeType = HasTech(player, RAIL_TECH_ID) and ROUTE_RAILROAD or ROUTE_ROAD
    local changed = false
    for i = 1, #path do
        local plot = PlotOf(path[i])
        if not plot:IsCity() then
            local owner = plot:GetOwner()
            if owner == pid or owner < 0 or owner == foreignOwner then
                if SetRoute(plot, routeType, true) then changed = true end
                AddTile(st, path[i], foreignOwner or -1)
            end
        end
    end
    return changed
end

-- one pass over the managed tiles: upgrade to rail, repair
local function Maintain(player, pid, st)
    local rail = HasTech(player, RAIL_TECH_ID)
    local repair = CONFIG.REPAIR_PILLAGED_ROADS
    if not rail and not repair then return end
    for i = 1, #st.order do
        local key = st.order[i]
        local plot = PlotOf(key)
        local owner, other = plot:GetOwner(), st.tiles[key]
        local allowed = owner == pid or owner < 0
            or (owner == other and not IsAtWarWith(player, other))
        if allowed and not plot:IsCity() then
            local current = RouteRank(plot:GetRouteType())
            local routeType = (rail or current == ROUTE_RAIL_RANK) and ROUTE_RAILROAD or ROUTE_ROAD
            if repair then
                SetRoute(plot, routeType, true)
            elseif current == ROUTE_ROAD_RANK then
                SetRoute(plot, routeType, false)
            end
        end
    end
end

--------------------------------------------------------------------------------
-- Planning the web
--------------------------------------------------------------------------------
local function ById(a, b) return a.id < b.id end
local function ByDist(a, b)
    if a.d ~= b.d then return a.d < b.d end
    if a.a.id ~= b.a.id then return a.a.id < b.a.id end
    return a.b.id < b.b.id
end

local function CityList(player)
    local list = {}
    for c in player:Cities() do
        list[#list + 1] = { id = c:GetID(), x = c:GetX(), y = c:GetY(),
                            key = KeyOf(c:GetX(), c:GetY()), area = c:Plot():GetArea() }
    end
    table.sort(list, ById)
    return list
end

local function Pair(a, b)
    if b.id < a.id then a, b = b, a end
    return { a = a, b = b, d = Map.PlotDistance(a.x, a.y, b.x, b.y) }
end

local function CandidatePairs(cities)
    local pairList, seen = {}, {}
    for i = 1, #cities do
        local near = {}
        for j = 1, #cities do
            if i ~= j and cities[i].area == cities[j].area then
                local p = Pair(cities[i], cities[j])
                if p.d <= CONFIG.MAX_LINK_DISTANCE then near[#near + 1] = p end
            end
        end
        table.sort(near, ByDist)
        for k = 1, math.min(#near, CONFIG.NEIGHBORS_PER_CITY) do
            local id = near[k].a.id .. "-" .. near[k].b.id
            if not seen[id] then
                seen[id] = true
                pairList[#pairList + 1] = near[k]
            end
        end
    end
    table.sort(pairList, ByDist)
    return pairList
end

local function AllowedLength(p, capID)
    local pct = CONFIG.DETOUR_PERCENT
    if p.d <= CONFIG.NEAR_DISTANCE then pct = CONFIG.NEAR_DETOUR_PERCENT end
    if p.a.id == capID or p.b.id == capID then pct = math.min(pct, CONFIG.CAPITAL_DETOUR_PERCENT) end
    return math.floor(p.d * pct / 100)
end

-- join cities that are still cut off; returns true if anything was built
local function Reconnect(player, pid, st, cities, capID, budget)
    local roots = {}                       -- area -> root city (capital preferred)
    for i = 1, #cities do
        local c = cities[i]
        if roots[c.area] == nil or c.id == capID then roots[c.area] = c end
    end
    local reached = {}                     -- area -> tiles connected to the root
    local cands = {}
    for i = 1, #cities do
        local c = cities[i]
        if reached[c.area] == nil then
            local _, seen = WalkRoads(pid, roots[c.area].key, -1, math.huge)
            reached[c.area] = seen
        end
    end
    for i = 1, #cities do
        local c = cities[i]
        if not reached[c.area][c.key] then
            for j = 1, #cities do
                local o = cities[j]
                if o.area == c.area and reached[c.area][o.key] then cands[#cands + 1] = Pair(c, o) end
            end
        end
    end
    table.sort(cands, ByDist)
    local tried = {}                       -- cut-off city id -> attempts
    for i = 1, #cands do
        if budget.searches <= 0 then break end
        local p = cands[i]
        local from = reached[p.a.area][p.a.key] and p.b or p.a
        local to = (from == p.a) and p.b or p.a
        if (tried[from.id] or 0) < 2 then
            tried[from.id] = (tried[from.id] or 0) + 1
            budget.searches = budget.searches - 1
            local path = FindPath(pid, from.key, to.key, nil, false)
                      or FindPath(pid, from.key, to.key, nil, true)
            if path then
                Build(player, pid, st, path)
                return true                -- connectivity changed; continue next run
            end
        end
    end
    return false
end

local function Plan(player, pid, st, budget)
    local cities = CityList(player)
    if #cities < 2 then return false end
    local capital = player:GetCapitalCity()
    local capID = capital and capital:GetID() or -1

    local ids = { capID }
    for i = 1, #cities do ids[#ids + 1] = cities[i].id end
    local sig = table.concat(ids, ",")
    local turn = Game.GetGameTurn()
    if sig ~= st.sig or (st.done >= 0 and turn - st.done >= CONFIG.REFRESH_TURNS) then
        st.sig, st.cursor, st.done = sig, 0, -1
    end
    if st.done >= 0 then return false end

    local pairList = CandidatePairs(cities)
    local checks = CONFIG.MAX_CHECKS_PER_PASS
    while st.cursor < #pairList and checks > 0 and budget.searches > 0 do
        st.cursor = st.cursor + 1
        checks = checks - 1
        local p = pairList[st.cursor]
        if not WalkRoads(pid, p.a.key, p.b.key, AllowedLength(p, capID)) then
            budget.searches = budget.searches - 1
            local path = FindPath(pid, p.a.key, p.b.key, nil, false)
            if path then Build(player, pid, st, path) end
        end
    end
    if st.cursor >= #pairList and budget.searches > 0 then
        if not Reconnect(player, pid, st, cities, capID, budget) then st.done = turn end
    end
    return true
end

--------------------------------------------------------------------------------
-- Foreign links
--------------------------------------------------------------------------------
local function SortForeign(a, b)
    if a.d ~= b.d then return a.d < b.d end
    if a.owner ~= b.owner then return a.owner < b.owner end
    return a.id < b.id
end

-- all foreign cities (majors / city-states) we are allowed to connect to
local function CollectForeignCities(player, pid)
    local list = {}
    local myTeamID = player:GetTeam()
    local myTeam = Teams[myTeamID]
    local maxID = ((GameDefines and GameDefines.MAX_CIV_PLAYERS) or 63) - 1
    for oid = 0, maxID do
        if oid ~= pid then
            local other = Players[oid]
            if other and other:IsAlive() and not other:IsBarbarian() then
                local isMinor = other:IsMinorCiv()
                if (isMinor and CONFIG.FOREIGN_INCLUDE_CITY_STATES)
                   or (not isMinor and CONFIG.FOREIGN_INCLUDE_MAJORS) then
                    local otherTeamID = other:GetTeam()
                    local met = (otherTeamID == myTeamID) or myTeam:IsHasMet(otherTeamID)
                    local war = (otherTeamID ~= myTeamID) and myTeam:IsAtWar(otherTeamID)
                    if met and not (CONFIG.FOREIGN_REQUIRE_PEACE and war) then
                        for city in other:Cities() do
                            list[#list + 1] = {
                                x = city:GetX(), y = city:GetY(), id = city:GetID(),
                                owner = oid, area = city:Plot():GetArea(),
                            }
                        end
                    end
                end
            end
        end
    end
    return list
end

local function BuildForeignLinks(player, pid, st, budget)
    local turn = Game.GetGameTurn()
    local todo = {}
    for _, city in ipairs(CityList(player)) do
        local last = st.foreignTry[city.id]
        if not st.foreign[city.id] and (last == nil or turn - last >= CONFIG.FOREIGN_RETRY_TURNS) then
            todo[#todo + 1] = city
        end
    end
    if #todo == 0 then return false end

    local foreign = CollectForeignCities(player, pid)
    local city = todo[1]                      -- one city per run
    local cands = {}
    for j = 1, #foreign do
        local f = foreign[j]
        if f.area == city.area then
            local d = Map.PlotDistance(city.x, city.y, f.x, f.y)
            if d <= CONFIG.FOREIGN_ROAD_DISTANCE then
                cands[#cands + 1] = { x = f.x, y = f.y, d = d, id = f.id, owner = f.owner }
            end
        end
    end
    table.sort(cands, SortForeign)

    for k = 1, math.min(#cands, CONFIG.FOREIGN_CANDIDATES) do
        if budget.searches <= 0 then return false end
        budget.searches = budget.searches - 1
        local c = cands[k]
        local path = FindPath(pid, city.key, KeyOf(c.x, c.y), c.owner, false)
        if path then
            Build(player, pid, st, path, c.owner)
            st.foreign[city.id] = true
            st.foreignTry[city.id] = nil
            return true
        end
    end
    st.foreignTry[city.id] = turn
    return true
end

--------------------------------------------------------------------------------
-- Event handlers
--------------------------------------------------------------------------------
local function RunPass(pid)
    local player = Players[pid]
    if not IsEligible(player) or player:GetNumCities() < 1 then return end
    if not HasTech(player, ROAD_TECH_ID) then return end
    local st = GetState(pid)
    local dirty = Plan(player, pid, st, { searches = CONFIG.MAX_SEARCHES_PER_PASS })
    if CONFIG.FOREIGN_ROADS_ENABLED then
        if BuildForeignLinks(player, pid, st, { searches = CONFIG.MAX_SEARCHES_PER_PASS }) then dirty = true end
    end
    Maintain(player, pid, st)
    if dirty then SaveState(pid) end
end

local function OnPlayerDoTurn(pid)
    local offset = CONFIG.STAGGER_BY_PLAYER and pid or 0
    if (Game.GetGameTurn() + offset) % CONFIG.TURN_INTERVAL ~= 0 then return end
    RunPass(pid)
end

-- link a founded / captured city to its nearest city straight away
local function HandleNewCity(pid, x, y)
    local player = Players[pid]
    if not IsEligible(player) or not HasTech(player, ROAD_TECH_ID) then return end
    local plot = Map.GetPlot(x, y)
    local city = plot and plot:GetPlotCity()
    if city == nil then return end

    local me, cands = nil, {}
    local cities = CityList(player)
    for i = 1, #cities do
        if cities[i].id == city:GetID() then me = cities[i] end
    end
    if me == nil then return end
    for i = 1, #cities do
        local o = cities[i]
        if o.id ~= me.id and o.area == me.area then
            local p = Pair(me, o)
            if p.d <= CONFIG.MAX_LINK_DISTANCE then cands[#cands + 1] = p end
        end
    end
    table.sort(cands, ByDist)

    local st = GetState(pid)
    for i = 1, math.min(#cands, CONFIG.MAX_SEARCHES_PER_PASS) do
        local p = cands[i]
        local other = (p.a.id == me.id) and p.b or p.a
        local path = FindPath(pid, me.key, other.key, nil, false)
        if path then
            Build(player, pid, st, path)
            SaveState(pid)
            return
        end
    end
end

local function Safe(fn)
    return function(...)
        local ok, err = pcall(fn, ...)
        if not ok then print("[AutoRoadNetwork] ERROR: " .. tostring(err)) end
    end
end

local function OnCityFounded(pid, x, y)
    HandleNewCity(pid, x, y)
end

-- (oldOwner, isCapital, x, y, newOwner, population, isConquest)
local function OnCityCaptured(oldOwner, isCapital, x, y, newOwner)
    HandleNewCity(newOwner, x, y)
end

GameEvents.PlayerDoTurn.Add(Safe(OnPlayerDoTurn))
GameEvents.PlayerCityFounded.Add(Safe(OnCityFounded))
GameEvents.CityCaptureComplete.Add(Safe(OnCityCaptured))

print("[AutoRoadNetwork] loaded")