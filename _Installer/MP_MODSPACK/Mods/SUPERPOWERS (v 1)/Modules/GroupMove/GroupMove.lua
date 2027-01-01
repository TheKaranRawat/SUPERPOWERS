-- GroupMove.lua : Ctrl+drag or Alt+drag box-select, right-click group dispatch,
-- hex highlight, alert-on-arrival and optional control groups.
--
-- MULTIPLAYER SAFETY
--  * UI side only. The script never sets unit positions or any game state.
--  * Every order (move, alert) goes through the engine's networked order
--    calls, one unit at a time, exactly like a manual order, so every client
--    receives the same commands.
--  * Orders are only issued while it is the player's turn, and only for the
--    active player's own units.
--  * Reads of other players' information are limited to what the player can
--    already see (destination tiles are only chosen from visible tiles).
--  * State is kept per player, so hotseat turn changes can't mix up units.
--
-- PERFORMANCE
--  * No polling. Everything runs from input, selection or unit events.
--  * The per-frame callback is only installed while there is deferred work
--    (a highlight redraw or a trip check) and removes itself afterward.
--  * Refreshes are coalesced to at most one per frame, and the highlight is
--    only redrawn when the set of occupied tiles actually changed.
--  * Mouse moves cost one comparison unless a box is being dragged.
--  * Unit events from other players' turns are ignored (they fire constantly
--    and none of our units can change then).
--  * Trip checks are throttled to one per CHECK_INTERVAL seconds, and a
--    throttled check stays pending so nothing is missed.
--  * Plain unit-movement events only refresh the highlight, never the preview.
--
-- NETWORK MULTIPLAYER
--  * The wait for an order to register is longer (ORDER_WAIT_TICKS_MP) since
--    orders take a network round trip. A late order is never sent twice: the
--    trip check re-sends at most once per unit per turn.
--  * Only tiles the player has seen (visible, or revealed for the last-resort
--    fallback and the preview) are ever examined when picking destinations.
--
-- ORDER PACING
--  * Orders are sent one unit per frame, and the next unit is only ordered once the
--    previous one shows that its order registered (otherwise it is re-sent).
--
-- MULTI-TURN TRIPS
--  * A dispatch creates a "trip" (state.moveTrack) that is independent of the
--    selection. It survives turn changes and survives you selecting other units.
--  * On every check, a trip unit that is not at its destination and has no
--    running mission (the engine dropped its order, e.g. because a friendly
--    unit blocked the tile it wanted to end its turn on) gets its move order
--    re-sent, at most once per turn. If it keeps failing it is sent to a free
--    tile near the original target, and after MAX_RETRIES turns without any
--    progress it is given up on.
--  * Left-clicking a unit that is part of a trip lights up its destination hex.
--  * Right-clicking with such a unit selected detaches it from the trip: it
--    heads to the clicked hex on its own, an alert says so, and the rest of
--    the group carries on to the original objective.
--  * Each unit is put on alert (civilians: sleep) as soon as it arrives. The
--    trip ends when nobody is left travelling.
--
-- REGROUPING A SCATTERED GROUP
--  * If a group recalled by its icon or number key is too spread out (no hex is
--    within REGROUP_RADIUS tiles of all of its units), a right-click gathers
--    everyone around the clicked hex instead of keeping the formation. Units
--    take separate tiles while there are usable ones, and only stack (up to
--    UNITS_PER_TILE) when there aren't. A civilian (Great General...) shares
--    a tile with a military unit of the group as its escort. The preview shows
--    these tiles.
--
-- The script keeps its own "logical" group (state.selected). The engine may
-- only be able to highlight one unit at a time, so the group is NOT read back
-- from the engine's selection; it is set by box select / recall and cleared
-- when YOU pick something else (engine-driven selection changes are ignored).

-- Speculative: some builds define Vector2 in this helper. If it isn't there,
-- the call fails harmlessly and the script uses fallbacks.
pcall(include, "MathHelpers")
pcall(include, "IconSupport")   -- IconHookup, for the group flag icons

----------------------------------------------------------------
-- Config
----------------------------------------------------------------
local MAX_GROUPS       = 9
local UNIQUE_ICONS     = true  -- new groups get a pre-industrial unique unit icon (false: the lead unit's icon)
local BADGE_NAME_CAPS  = true  -- group name on the unit panel in capitals (false: as typed)
local SIDE_BUTTON      = 0     -- mouse side button that deselects a group: 0 = either, 1 = XBUTTON1, 2 = XBUTTON2
local KEY_1            = 49    -- virtual-key code for '1'
local DRAG_THRESHOLD   = 6     -- pixels before a press becomes a drag
local MILITARY_ONLY    = true  -- box-select skips workers, settlers, etc. (not Great Generals/Admirals)
local REQUIRE_BOTH     = false -- false: Ctrl OR Alt alone starts a box select
                               -- true: both must be held together
local CLICK_CANCELS    = true  -- a plain left click deselects a multi-unit group
local MOVE_AT_TURN_START = true -- travelling units move as your turn begins (false: the game moves them
                                -- when you end the turn)
local ALERT_AFTER_MOVE = true  -- put units on alert when the group finishes moving
local UNITS_PER_TILE   = 3     -- your mod's stacking limit (military and civilians are counted separately)
local SPREAD_UNITS     = true  -- the group keeps its formation (false: everyone is sent to the clicked hex)
local SPREAD_RADIUS    = 4     -- how far from the clicked hex to look for free tiles
local REGROUP_RADIUS   = 3    -- a recalled group that no circle of this radius (in tiles) can hold regroups
                               -- around the clicked hex instead of keeping its formation (0 = never)
local MAX_TRACK_TURNS  = 30    -- stop watching a dispatched group after this many turns
local MAX_RETRIES      = 4     -- turns a unit may stay stuck (no progress) before it is given up on
local ORDER_WAIT_TICKS  = 60    -- frames to wait for proof that an order registered before moving on
local ORDER_WAIT_TICKS_MP = 90  -- same, in network multiplayer, where an order takes a network round trip
local CHECK_INTERVAL   = 0.25   -- seconds between trip checks (needs os.clock; otherwise one per frame)
local MAX_SEND_ATTEMPTS = 3    -- times one order is sent in a row, each retry aimed at another free tile (1 = never retry;
                               -- the once-per-turn check on later turns still tries again)
local RELAX_RADIUS     = 2     -- if no normal free tile works, any tile this close to the target is allowed
local KEEP_GROUP_SELECTED  = false -- true: re-select the whole group in the engine after ordering it.
                                   -- false: leave the engine selection empty (the group stays selected
                                   -- inside the script and is still highlighted). This avoids the game's
                                   -- auto-cycle jumping between units that already have orders.
local RIGHT_DRAG_DISPATCHES = true  -- true: hold right button, move to a hex, release = group goes to the
                                    -- hex you release on (like the game's hold-to-preview move).
                                    -- false: a right-drag longer than DRAG_THRESHOLD is passed to the engine
local DESELECT_AFTER_ORDER = true -- true: the group is deselected (highlight off, nothing selected in the
                                  -- game) as soon as you send it; the units keep travelling on their own
local PREVIEW          = true  -- show where the group would end up under the mouse (needs HIGHLIGHT)
local PREVIEW_MODE     = "always"  -- "always": whenever a group is selected
                                   -- "hold": only while the right mouse button is held
local PREVIEW_COLOR    = { 0.5, 0.8, 1.0, 1.0 }   -- r, g, b, a (0 to 1)
local HIGHLIGHT        = true  -- light up the hex under every unit in the group
local HL_COLOR         = { 1.0, 0.9, 0.5, 1.0 }   -- r, g, b, a (0 to 1)
local HL_STYLE         = nil   -- optional highlight style name passed to the game
local SHOW_GROUPMATES  = true  -- selecting one unit of a group faintly lights the tiles of the others
                               -- (needs HIGHLIGHT)
local GROUPMATE_COLOR  = { 1.0, 0.8, 0.25, 0.35 }  -- r, g, b, a (0 to 1); lower a (or r, g, b) for fainter
local SHOW_DEST        = true  -- selecting a single unit that is on a group trip lights its destination hex
                               -- (needs HIGHLIGHT)
local DEST_COLOR       = { 0.4, 1.0, 0.4, 1.0 }   -- r, g, b, a (0 to 1)
local DEBUG            = true  -- writes key events to Lua.log
local DEBUG_VERBOSE    = false -- also logs routine events (can be noisy)

local function Log(msg)
    if DEBUG then print("GroupMove: " .. msg) end
end

-- On-screen alert (the same message line the game uses for gameplay alerts).
-- Falls back to the log if the event isn't available in this build.
local function Alert(msg)
    local shown = false
    if Events and Events.GameplayAlertMessage then
        shown = pcall(Events.GameplayAlertMessage, msg)
    end
    if shown then
        Log(msg)
    else
        print("GroupMove: " .. msg)
    end
end

local function UnitDisplayName(unit)
    local ok, name = pcall(function() return Locale.ConvertTextKey(unit:GetNameKey()) end)
    if ok and name and name ~= "" then return name end
    return "Unit " .. unit:GetID()
end

-- Seconds, if the game exposes a clock. Without one, trip checks are simply
-- not throttled (CHECK_GAP is 0).
local function Now()
    if os and os.clock then return os.clock() end
    return 0
end
local CHECK_GAP = (os and os.clock) and CHECK_INTERVAL or 0

-- Frames to wait for an order to register: longer in network multiplayer
local orderWait = nil
local function OrderWait()
    if not orderWait then
        local ok, mp = pcall(function() return Game.IsNetworkMultiPlayer() end)
        orderWait = (ok and mp) and ORDER_WAIT_TICKS_MP or ORDER_WAIT_TICKS
        Log("order wait is " .. orderWait .. " frames" .. ((ok and mp) and " (multiplayer)" or ""))
    end
    return orderWait
end

----------------------------------------------------------------
-- Cached message ids
----------------------------------------------------------------
local MSG_LDOWN = MouseEvents.LButtonDown
local MSG_LUP   = MouseEvents.LButtonUp
local MSG_RDOWN = MouseEvents.RButtonDown
local MSG_RUP   = MouseEvents.RButtonUp
local MSG_MOVE  = MouseEvents.MouseMove
local MSG_KEY   = KeyEvents.KeyDown
local MSG_XDOWN = 523          -- WM_XBUTTONDOWN (mouse side buttons)

----------------------------------------------------------------
-- State (kept per player so hotseat turn changes can't mix up unit IDs)
----------------------------------------------------------------
local state = {}               -- state[playerID] = { groups, selected, moveTrack }

-- pairs() has no fixed order, so anything that issues calls walks sorted keys
local function SortedKeys(set)
    local keys = {}
    for k in pairs(set) do keys[#keys + 1] = k end
    table.sort(keys)
    return keys
end

-- Control groups are kept in the save file through Modding's save data: a local
-- UI store, so no game state changes and nothing is sent to other players.
local saveData = nil
pcall(function() saveData = Modding.OpenSaveData() end)

local function SaveKey(playerID) return "GroupMove_Groups_" .. playerID end

-- Stored as "slot:id,id;slot:id"
local function SaveGroups(playerID, groups)
    if not saveData then return end
    local parts = {}
    for n = 1, MAX_GROUPS do
        local ids = {}
        ids = SortedKeys(groups[n])
        if #ids > 0 then parts[#parts + 1] = n .. ":" .. table.concat(ids, ",") end
    end
    local ok, err = pcall(function() saveData.SetValue(SaveKey(playerID), table.concat(parts, ";")) end)
    if not ok then Log("could not save groups: " .. tostring(err)) end
end

local function LoadGroups(playerID, groups)
    if not saveData then return end
    local ok, text = pcall(function() return saveData.GetValue(SaveKey(playerID)) end)
    if not ok or type(text) ~= "string" then return end
    for slot, ids in string.gmatch(text, "(%d+):([%d,]+)") do
        local g = groups[tonumber(slot)]
        if g then
            for id in string.gmatch(ids, "%d+") do g[tonumber(id)] = true end
        end
    end
end

local function GetState(playerID)
    local s = state[playerID]
    if not s then
        s = { groups = {}, meta = {}, selected = {} }
        for n = 1, MAX_GROUPS do s.groups[n] = {} end
        LoadGroups(playerID, s.groups)
        state[playerID] = s
    end
    return s
end

local guard    = false         -- true while WE change the engine's selection
local boxing   = false         -- a modifier-held press is in progress
local dragging = false         -- passed the drag threshold
local startX, startY = 0, 0    -- screen position at mouse-down
local startHexX, startHexY     -- hex under cursor at mouse-down (fallback)

local clickTracking = false    -- plain left press that may become a cancel-click
local clickX, clickY = 0, 0    -- screen position of that press

local rDown = false            -- right button currently held
local rStartX, rStartY = 0, 0  -- screen position at right mouse-down

local userAction = false       -- true for one frame after a left click or key press

local OWN_SELECT_FRAMES = 10   -- how long engine events for our own SelectUnit calls may arrive late
local ownFrames = 0

local function CountSet(set, limit)
    local count = 0
    for _ in pairs(set) do
        count = count + 1
        if limit and count >= limit then break end
    end
    return count
end

-- True when two or more units are in the logical group
local function HasGroupSelected()
    return CountSet(GetState(Game.GetActivePlayer()).selected, 2) >= 2
end

-- Orders can only be issued on the player's own turn
local function CanIssueOrders(player)
    if player.IsTurnActive and not player:IsTurnActive() then return false end
    return true
end

-- True while the active player can act. Other players' turns fire unit events
-- constantly, but none of our own units can change then, so event handlers
-- use this to skip all work.
local function IsMyTurn()
    return CanIssueOrders(Players[Game.GetActivePlayer()])
end

-- Wraps a callback so an error is logged, never thrown into the game
local function Safe(name, fn)
    return function(...)
        local ok, err = pcall(fn, ...)
        if not ok then
            guard = false
            Log(name .. " error: " .. tostring(err))
        end
    end
end

----------------------------------------------------------------
-- Hex highlight (visual only)
----------------------------------------------------------------
-- Draws the game's hex overlay under each grouped unit. If the game's Vector2,
-- Vector4 or ToHexFromGrid are missing, small built-in versions are used.
local hlAvailable = nil         -- nil = untested, true = works, false = off
local litHex = {}               -- litHex[key] = hex position currently lit
local litCount = 0
local hlColor = nil

local function MakeVec2(x, y)
    if Vector2 then return Vector2(x, y) end
    return { x = x, y = y }
end

local function MakeVec4(x, y, z, w)
    if Vector4 then return Vector4(x, y, z, w) end
    return { x = x, y = y, z = z, w = w }
end

-- Plot grid coordinates to the hex coordinates the highlight event expects
local function MakeHex(gx, gy)
    if ToHexFromGrid then return ToHexFromGrid(MakeVec2(gx, gy)) end
    return { x = gx - (gy - (gy % 2)) / 2, y = gy }
end

local function SetHexHighlight(hex, on, color)
    if HL_STYLE then
        Events.SerialEventHexHighlight(hex, on, color, HL_STYLE)
    else
        Events.SerialEventHexHighlight(hex, on, color)
    end
end

local function CheckHighlight()
    if hlAvailable == nil then
        if not HIGHLIGHT then
            hlAvailable = false
        elseif not (Events and Events.SerialEventHexHighlight) then
            hlAvailable = false
            Log("hex highlight unavailable: Events.SerialEventHexHighlight is missing")
        else
            hlAvailable = true
            hlColor = MakeVec4(HL_COLOR[1], HL_COLOR[2], HL_COLOR[3], HL_COLOR[4])
            local substituted = {}
            if not Vector2 then substituted[#substituted + 1] = "Vector2" end
            if not Vector4 then substituted[#substituted + 1] = "Vector4" end
            if not ToHexFromGrid then substituted[#substituted + 1] = "ToHexFromGrid" end
            if #substituted > 0 then
                Log("hex highlight available, using built-in versions of: " .. table.concat(substituted, ", "))
            else
                Log("hex highlight available")
            end
        end
    end
    return hlAvailable
end

-- Redraws the highlight. Unless forced, nothing happens when the set of
-- occupied tiles is unchanged. A forced refresh redraws everything, which
-- also repairs tiles the game may have cleared itself after a selection change.
local function RefreshHighlights(force)
    if not CheckHighlight() then return end

    local pid = Game.GetActivePlayer()
    local s = GetState(pid)

    local want, wantCount = {}, 0
    if CountSet(s.selected, 2) >= 2 then
        local player = Players[pid]
        for id in pairs(s.selected) do
            local unit = player:GetUnitByID(id)
            if unit and not unit:IsDelayedDeath() then
                local ux, uy = unit:GetX(), unit:GetY()
                local key = ux * 1024 + uy
                if not want[key] then
                    want[key] = { ux, uy }
                    wantCount = wantCount + 1
                end
            end
        end
    end

    if not force and wantCount == litCount then
        local same = true
        for key in pairs(want) do
            if not litHex[key] then same = false break end
        end
        if same then return end
    end

    for _, hex in pairs(litHex) do
        SetHexHighlight(hex, false, hlColor)
    end
    litHex, litCount = {}, 0

    for key, xy in pairs(want) do
        local hex = MakeHex(xy[1], xy[2])
        SetHexHighlight(hex, true, hlColor)
        litHex[key] = hex
        litCount = litCount + 1
    end
    if DEBUG_VERBOSE then Log("highlighted " .. litCount .. " tiles") end
end

-- Destination highlight (visual only). When exactly one unit is selected and
-- it belongs to a dispatched trip, its destination hex is lit in DEST_COLOR.
-- Nothing is drawn for a unit that is not on a trip or has already arrived.
local destLit = nil             -- { key = tile key, hex = hex position } while a destination is lit
local destColor = nil

local function ClearDestHighlight()
    if not destLit then return end
    SetHexHighlight(destLit.hex, false, destColor)
    local lit = litHex[destLit.key]
    if lit then SetHexHighlight(lit, true, hlColor) end    -- don't strip a group highlight
    destLit = nil
end

local function RefreshDestHighlight()
    if not SHOW_DEST or not CheckHighlight() then return end
    if not destColor then
        destColor = MakeVec4(DEST_COLOR[1], DEST_COLOR[2], DEST_COLOR[3], DEST_COLOR[4])
    end

    local pid = Game.GetActivePlayer()
    local s = GetState(pid)
    local t = s.moveTrack

    local wantX, wantY
    if t and CountSet(s.selected, 2) == 1 then
        local id = next(s.selected)
        local d = t.dest[id]
        if d and not t.gaveUp[id] then
            local unit = Players[pid]:GetUnitByID(id)
            if unit and not unit:IsDelayedDeath()
               and not (unit:GetX() == d.x and unit:GetY() == d.y) then
                wantX, wantY = d.x, d.y
            end
        end
    end

    if not wantX then
        ClearDestHighlight()
        return
    end

    local key = wantX * 1024 + wantY
    if destLit and destLit.key == key then return end
    ClearDestHighlight()
    local hex = MakeHex(wantX, wantY)
    SetHexHighlight(hex, true, destColor)
    destLit = { key = key, hex = hex }
    if DEBUG_VERBOSE then Log("destination lit at " .. wantX .. "," .. wantY) end
end

----------------------------------------------------------------
-- Tile helpers (used by destination spreading and by trip re-routing)
----------------------------------------------------------------

-- Stacking slot of a tile: military and civilian units have separate limits
local function Slot(x, y, unit)
    return (x * 1024 + y) * 2 + (unit:IsCombatUnit() and 1 or 0)
end

-- True if another player's unit (that we can see) or city is on the tile
local function IsForeign(plot, pid, team)
    if not plot:IsVisible(team, false) then return false end
    if plot:IsCity() and plot:GetOwner() ~= pid then return true end
    for i = 0, plot:GetNumUnits() - 1 do
        local u = plot:GetUnit(i)
        if u and u:GetOwner() ~= pid
           and not (u.IsInvisible and u:IsInvisible(team, false)) then
            return true
        end
    end
    return false
end

-- True if the unit still fits on the tile. `taken` counts places promised to
-- units on their way; units in `moving` are leaving, so they don't count.
local function HasRoom(plot, unit, taken, moving)
    local pid, team = unit:GetOwner(), Game.GetActiveTeam()
    if IsForeign(plot, pid, team) then return false end
    local count = taken[Slot(plot:GetX(), plot:GetY(), unit)] or 0
    for i = 0, plot:GetNumUnits() - 1 do
        local u = plot:GetUnit(i)
        if u and u:GetOwner() == pid and u:GetID() ~= unit:GetID()
           and not (moving and moving[u:GetID()])
           and u:GetDomainType() ~= DomainTypes.DOMAIN_AIR
           and not (u.IsCargo and u:IsCargo())
           and not (u.IsTrade and u:IsTrade())
           and u:IsCombatUnit() == unit:IsCombatUnit() then
            count = count + 1
        end
    end
    return count < UNITS_PER_TILE
end

-- Places promised to trip units that haven't arrived yet. Units already in
-- `moving` are skipped; the ones counted here are added to it.
local function Reservations(player, trip, moving)
    local taken = {}
    if not trip then return taken end
    for id, d in pairs(trip.dest) do
        local u = not moving[id] and not trip.gaveUp[id] and not trip.done[id]
                  and player:GetUnitByID(id)
        if u and not (u:GetX() == d.x and u:GetY() == d.y) then
            local slot = Slot(d.x, d.y, u)
            taken[slot] = (taken[slot] or 0) + 1
            moving[id] = true
        end
    end
    return taken
end

-- A tile near the target that the unit could stand on. Only tiles the player
-- can currently see are considered, so nothing hidden influences the choice.
local function SpreadTileOk(plot, unit, taken, moving, team)
    if plot:IsImpassable() or plot:IsMountain() then return false end
    if not plot:IsVisible(team, false) then return false end
    if plot:IsCity() then return false end
    return HasRoom(plot, unit, taken, moving)
end

local function DomainOk(plot, unit)
    local d = unit:GetDomainType()
    if d == DomainTypes.DOMAIN_SEA then return plot:IsWater() end
    if d == DomainTypes.DOMAIN_LAND then return not plot:IsWater() end
    return false                            -- air etc.: no spreading
end

-- True if the game can find a path for this unit to the tile (read-only
-- check). If the API is missing or fails, the tile is not rejected.
local function CanReach(unit, plot)
    if not unit.GeneratePath then return true end
    local ok, res = pcall(unit.GeneratePath, unit, plot)
    if not ok then return true end
    return res and true or false
end

-- Tiles a regrouped unit should stay off when it is re-routed: the destinations
-- of the other trip units of its kind (military or civilian). nil for a unit
-- that wasn't regrouping.
local function SpreadAvoid(trip, unit)
    local id = unit:GetID()
    if not (trip and trip.dest[id] and trip.dest[id].spread) then return nil end
    local player = Players[unit:GetOwner()]
    local avoid = {}
    for other, d in pairs(trip.dest) do      -- builds a set, so order is irrelevant
        local u = other ~= id and not trip.gaveUp[other] and player:GetUnitByID(other)
        if u and u:IsCombatUnit() == unit:IsCombatUnit() then
            avoid[d.x * 1024 + d.y] = true
        end
    end
    return avoid
end

-- Finds the tile with room closest to the unit among the nearest ring around
-- (cx, cy) that has any. Tiles in `avoid` are only used if there is no other.
local function PickFreeTile(unit, cx, cy, taken, moving, avoid)
    local team = Game.GetActiveTeam()
    local ux, uy = unit:GetX(), unit:GetY()
    for pass = avoid and 1 or 2, 2 do
        for r = 0, SPREAD_RADIUS + 2 do
            local best, bestDist
            for x = cx - r, cx + r do
                for y = cy - r, cy + r do
                    if Map.PlotDistance(cx, cy, x, y) == r then
                        local p = Map.GetPlot(x, y)
                        if p and (pass == 2 or not avoid[p:GetX() * 1024 + p:GetY()])
                           and DomainOk(p, unit) and SpreadTileOk(p, unit, taken, moving, team) then
                            local d = Map.PlotDistance(ux, uy, x, y)
                            if (not bestDist or d < bestDist) and CanReach(unit, p) then best, bestDist = p, d end
                        end
                    end
                end
            end
            if best then return best end
        end
    end
    return nil
end

----------------------------------------------------------------
-- Destination fallbacks (so an order is only sent where the unit can go)
----------------------------------------------------------------
-- Last resort: ignores visibility, units and cities, and only asks that the
-- unit can path to the tile. Looks at the target itself and the rings
-- around it up to RELAX_RADIUS, nearest ring first.
local function PickRelaxedTile(unit, cx, cy, taken)
    local team = Game.GetActiveTeam()
    local ux, uy = unit:GetX(), unit:GetY()
    for r = 0, RELAX_RADIUS do
        local best, bestDist
        for x = cx - r, cx + r do
            for y = cy - r, cy + r do
                if Map.PlotDistance(cx, cy, x, y) == r
                   and (taken[Slot(x, y, unit)] or 0) < UNITS_PER_TILE then
                    local p = Map.GetPlot(x, y)
                    -- revealed tiles only: never probe terrain the player hasn't seen
                    if p and p:IsRevealed(team, false) and DomainOk(p, unit)
                       and not p:IsImpassable() then
                        local d = Map.PlotDistance(ux, uy, x, y)
                        if (not bestDist or d < bestDist) and CanReach(unit, p) then
                            best, bestDist = p, d
                        end
                    end
                end
            end
        end
        if best then return best end
    end
    return nil
end

-- Picks where to really send the unit: the planned tile if it can path there,
-- otherwise a free reachable tile near the target, otherwise any reachable
-- tile within RELAX_RADIUS of the target, otherwise the planned tile anyway.
local function ResolveDestination(unit, plot, tx, ty, taken, moving, avoid)
    if CanReach(unit, plot) then return plot end
    local alt = PickFreeTile(unit, tx, ty, taken, moving, avoid)
    if alt then return alt end
    alt = PickRelaxedTile(unit, tx, ty, taken)
    if alt then return alt end
    return plot
end

----------------------------------------------------------------
-- Destination planning (used by the dispatch and the preview)
----------------------------------------------------------------
-- True when the selection is a recalled group that is too scattered to move in
-- formation: no hex is within REGROUP_RADIUS tiles of every unit.
local function Regrouping(units)
    local s = GetState(Game.GetActivePlayer())
    if REGROUP_RADIUS <= 0 or s.recalled ~= s.selected then return false end

    local wrap = Map.IsWrapX and Map.IsWrapX()
    local width = wrap and Map.GetGridSize()
    local q0, r0
    local low, high = {}, {}                 -- extremes along the three hex axes
    for _, e in ipairs(units) do
        local x, r = e.unit:GetX(), e.unit:GetY()
        local q = x - (r - r % 2) / 2
        if not q0 then q0, r0 = q, r end
        if wrap then                         -- shortest way across the map seam
            local east = (q - q0) + (r - r0) / 2
            if east > width / 2 then q = q - width elseif east < -width / 2 then q = q + width end
        end
        for axis, v in ipairs({ q, r, -q - r }) do
            low[axis]  = math.min(low[axis] or v, v)
            high[axis] = math.max(high[axis] or v, v)
        end
    end
    if not q0 then return false end

    -- a hex within the radius of all units exists only if all of these hold
    for axis = 1, 3 do
        if high[axis] - low[axis] > 2 * REGROUP_RADIUS then return true end
    end
    return high[1] + high[2] + high[3] > 3 * REGROUP_RADIUS
        or low[1] + low[2] + low[3] < -3 * REGROUP_RADIUS
end

-- Moves the formation as it is: one tile of the group goes to the clicked hex and
-- every other tile keeps its offset from it, so units sharing a tile stay
-- together. A unit whose spot is unusable takes the nearest tile with room.
-- Military units are placed (and later ordered) first, so escorts lead and
-- Great Generals follow. A scattered group (see Regrouping) drops the formation:
-- each unit takes its own tile as close to the clicked hex as possible.
-- Returns the units in order, each with e.dest (and e.spread) set.
local function PlanDestinations(units, plot, checkReach)
    local pid = Game.GetActivePlayer()
    local player = Players[pid]
    local team = Game.GetActiveTeam()
    local px, py = plot:GetX(), plot:GetY()

    local moving = {}
    for _, e in ipairs(units) do
        moving[e.unit:GetID()] = true
        e.combat = e.unit:IsCombatUnit()
        e.start  = e.unit:GetX() * 1024 + e.unit:GetY()
        e.dest   = plot
    end
    table.sort(units, function(a, b)
        if a.combat ~= b.combat then return a.combat end
        if a.dist ~= b.dist then return a.dist < b.dist end
        if a.start ~= b.start then return a.start < b.start end
        return a.unit:GetID() < b.unit:GetID()
    end)
    if not SPREAD_UNITS then return units end

    local taken = Reservations(player, GetState(pid).moveTrack, moving)
    local attack = IsForeign(plot, pid, team)
    local regroup = Regrouping(units)
    local used = {}                          -- tile -> start tile of the units placed there
    -- tiles already given to this group's military / civilian units
    local held = { [true] = {}, [false] = {} }

    -- Start tiles in axial hex coordinates, relative to the first unit
    local wrap = Map.IsWrapX and Map.IsWrapX()
    local width = wrap and Map.GetGridSize()
    local function Axial(x, y) return x - (y - y % 2) / 2, y end
    local q0, r0 = Axial(units[1].unit:GetX(), units[1].unit:GetY())
    local sumQ, sumR = 0, 0
    for _, e in ipairs(units) do
        local q, r = Axial(e.unit:GetX(), e.unit:GetY())
        if wrap then                         -- shortest way across the map seam
            local east = (q - q0) + (r - r0) / 2
            if east > width / 2 then q = q - width elseif east < -width / 2 then q = q + width end
        end
        e.q, e.r = q, r
        sumQ, sumR = sumQ + q, sumR + r
    end

    -- The anchor goes to the clicked hex: the tile nearest the group's centre,
    -- or, when attacking, the nearest military tile
    local anchor = units[1]
    if not attack then
        local cq, cr = sumQ / #units, sumR / #units
        local bestD
        for _, e in ipairs(units) do
            local dq, dr = e.q - cq, e.r - cr
            local d = math.abs(dq) + math.abs(dr) + math.abs(dq + dr)
            if e.combat == units[1].combat
               and (not bestD or d < bestD or (d == bestD and e.start < anchor.start)) then
                anchor, bestD = e, d
            end
        end
    end
    local tq, tr = Axial(px, py)
    local noPath = {}                        -- failed path checks, so none is repeated
    local toWater = plot:IsRevealed(team, false) and plot:IsWater()

    local function Reaches(unit, start, p)
        local key = start .. ":" .. p:GetX() .. ":" .. p:GetY() .. ":" .. unit:GetUnitType()
        if noPath[key] then return false end
        if CanReach(unit, p) then return true end
        noPath[key] = true
        return false
    end
    -- Land units sent to water travel embarked, so water tiles suit them then
    local function Fits(p, unit)
        if toWater and unit:GetDomainType() == DomainTypes.DOMAIN_LAND then return p:IsWater() end
        return DomainOk(p, unit)
    end

    for _, e in ipairs(units) do
        local unit = e.unit
        local ux, uy = unit:GetX(), unit:GetY()
        local best
        -- this unit's place in the formation
        local gy = tr + (e.r - anchor.r)
        local gx = tq + (e.q - anchor.q) + (gy - gy % 2) / 2
        if wrap then gx = gx % width end
        e.spread = regroup
        -- when regrouping, every unit searches outward from the clicked hex
        local spot = not regroup and Map.GetPlot(gx, gy) or plot
        local sx, sy = spot:GetX(), spot:GetY()

        if attack and e.combat and e.start == anchor.start then
            best = plot
        else
            -- A regrouping unit gets up to three passes, strictest first:
            --   1 (civilians) a tile with a military escort and no other civilian
            --   2 a tile none of the group's units of this kind has taken
            --   3 any tile with room (stacking)
            -- Keeping formation only needs the last one.
            local first = 3
            if regroup then first = e.combat and 2 or 1 end
            for pass = first, 3 do
                for r = 0, SPREAD_RADIUS do
                    local bestScore
                    for x = sx - r, sx + r do
                        for y = sy - r, sy + r do
                            if Map.PlotDistance(sx, sy, x, y) == r then
                                local p = Map.GetPlot(x, y)
                                -- unexplored tiles are accepted unseen; only known terrain is judged
                                local ok = p ~= nil
                                if ok and p:IsRevealed(team, false) then
                                    -- the clicked hex itself is the player's own choice
                                    ok = Fits(p, unit)
                                         and (p == plot or not (p:IsImpassable() or p:IsMountain()))
                                         and (r == 0 or not p:IsCity())
                                end
                                if ok and pass < 3 then
                                    local key = p:GetX() * 1024 + p:GetY()
                                    ok = not held[e.combat][key]
                                         and (pass ~= 1 or held[true][key] == true)
                                end
                                if ok and HasRoom(p, unit, taken, moving) then
                                    -- stay with its own stack, then avoid other stacks
                                    local owner = used[p:GetX() * 1024 + p:GetY()]
                                    local score = Map.PlotDistance(ux, uy, x, y)
                                    if not regroup then
                                        if owner == nil then score = score + 10000
                                        elseif owner ~= e.start then score = score + 20000 end
                                    end
                                    if (not bestScore or score < bestScore)
                                       and (not checkReach or Reaches(unit, e.start, p)) then
                                        best, bestScore = p, score
                                    end
                                end
                            end
                        end
                    end
                    if best then break end
                end
                if best then break end
            end
        end
        if best then
            e.dest = best
            local slot = Slot(best:GetX(), best:GetY(), unit)
            taken[slot] = (taken[slot] or 0) + 1
            used[best:GetX() * 1024 + best:GetY()] = e.start
            held[e.combat][best:GetX() * 1024 + best:GetY()] = true
        else
            Log("no tile with room for unit " .. unit:GetID() .. ", sending it to the target")
        end
    end
    return units
end

----------------------------------------------------------------
-- Deferred work: highlight redraws, trip checks, paced orders
----------------------------------------------------------------
local hlDirty = false
local hlForce = false
local refreshing = false
local checking = false          -- inside a trip check (its own orders must not re-trigger it)
local moveTrackActive = false   -- a dispatched group is being watched
local moveCheckDirty = false
local lastCheck = -1000         -- Now() of the last trip check (throttle)
local updateInstalled = false

local QueueRefresh              -- forward declarations, assigned below
local OnFrameUpdate
local InstallUpdate
local EnqueueOrder
local RefreshGroupBar
local F = { rows = {}, pick = {}, lead = {} }   -- names, tooltip, popup and unit panel badge

local function UnitOnMission(unit)
    return ActivityTypes ~= nil
       and unit:GetActivityType() == ActivityTypes.ACTIVITY_MISSION
end

-- Awake (or skipped) with no orders: the engine dropped its mission.
-- Sleeping, fortified, alerted etc. count as "the player took over".
local function UnitIsIdle(unit)
    if not ActivityTypes then return false end
    local a = unit:GetActivityType()
    return a == ActivityTypes.ACTIVITY_AWAKE
        or (ActivityTypes.ACTIVITY_HOLD ~= nil and a == ActivityTypes.ACTIVITY_HOLD)
end

local function MovesLeftOf(unit)
    if unit.MovesLeft then return unit:MovesLeft() end
    if unit.GetMoves then return unit:GetMoves() end
    return 0
end

----------------------------------------------------------------
-- Paced orders
----------------------------------------------------------------
-- The engine's order calls work on the current selection, and a multi-turn
-- move can take longer to register than a one-turn move. Sending a whole group
-- in one burst therefore only reliably moved the first unit. Orders are now
-- sent ONE PER FRAME, and the next one is only sent after the previous unit
-- shows proof that its order registered (it moved, it has a mission, or it
-- spent movement). A unit that shows no proof is re-sent a few times.
-- Every order still goes through the engine's networked order calls.
local orderQueue = {}    -- orders waiting to be sent
local current = nil      -- order that was just sent and awaits proof
local queued = {}        -- queued[unitID] = true while a MOVE for that unit is queued or in flight
local snap = nil         -- the player's selection from before we started changing it
local tick = 0

-- The game enters its "move to" preview when the right button goes down and
-- leaves it when the button comes up. We swallow the button-up when we send a
-- group, so the game never leaves that mode and every unit you cycle to shows
-- its movement prediction. This puts the game back in normal selection mode.
-- With onlyIfMoveMode, any other mode (an attack, a ranged strike...) is left alone.
local function ResetMoveMode(onlyIfMoveMode)
    if not (UI and UI.SetInterfaceMode and InterfaceModeTypes
            and InterfaceModeTypes.INTERFACEMODE_SELECTION) then
        return
    end
    if onlyIfMoveMode then
        local ok, mode = pcall(UI.GetInterfaceMode)
        local moveTo = InterfaceModeTypes.INTERFACEMODE_MOVE_TO
        if not (ok and moveTo ~= nil and mode == moveTo) then return end
    end
    pcall(UI.SetInterfaceMode, InterfaceModeTypes.INTERFACEMODE_SELECTION)
end

local function EnsureSnapshot()
    if snap then return end
    local s = GetState(Game.GetActivePlayer())
    local ok, head = pcall(UI.GetHeadSelectedUnit)
    if not ok then head = nil end
    snap = {
        headID = head and head:GetID() or nil,
        group  = head ~= nil and s.selected[head:GetID()] ~= nil
                 and CountSet(s.selected, 2) >= 2,
    }
end

-- Puts the player's selection back (the group if it was the visible
-- selection, otherwise the single unit that was selected)
local function RestoreSnapshot()
    if not snap then return end
    local sn = snap
    snap = nil
    local pid = Game.GetActivePlayer()
    local player = Players[pid]
    local s = GetState(pid)
    guard = true
    pcall(function()
        UI.ClearSelectionList()
        if sn.group then
            for _, id in ipairs(SortedKeys(KEEP_GROUP_SELECTED and s.selected or {})) do
                local u = player:GetUnitByID(id)
                if u and not u:IsDelayedDeath() then UI.SelectUnit(u) end
            end
        elseif sn.headID then
            local u = player:GetUnitByID(sn.headID)
            if u and not u:IsDelayedDeath() then UI.SelectUnit(u) end
        end
    end)
    guard = false
    ResetMoveMode(true)
end

local function DropAllOrders()
    orderQueue, current, queued, snap = {}, nil, {}, nil
end

local function SendOrder(player, e)
    local unit = player:GetUnitByID(e.id)
    if not unit or unit:IsDelayedDeath() then
        if e.kind == "move" then queued[e.id] = nil end
        return
    end
    local plot
    if e.kind == "move" then
        if unit:GetX() == e.x and unit:GetY() == e.y then
            queued[e.id] = nil
            return
        end
        plot = Map.GetPlot(e.x, e.y)
        if not plot then
            queued[e.id] = nil
            return
        end

        -- Never send an order the unit can't path to: re-aim near the target first
        if e.tx then
            local trip = GetState(Game.GetActivePlayer()).moveTrack
            local moving = { [e.id] = true }
            local taken = Reservations(player, trip, moving)
            local better = ResolveDestination(unit, plot, e.tx, e.ty, taken, moving,
                                              SpreadAvoid(trip, unit))
            if better:GetX() ~= plot:GetX() or better:GetY() ~= plot:GetY() then
                Log("unit " .. e.id .. " cannot path to " .. e.x .. "," .. e.y
                    .. ", sending it to " .. better:GetX() .. "," .. better:GetY() .. " instead")
                plot = better
                e.x, e.y = plot:GetX(), plot:GetY()
                if trip and trip.dest[e.id] then
                    trip.dest[e.id].x, trip.dest[e.id].y = e.x, e.y
                end
                if unit:GetX() == e.x and unit:GetY() == e.y then
                    queued[e.id] = nil
                    return
                end
            end
        end
    end

    -- a unit already on a mission can't prove a new order by being on one
    local wasOnMission = UnitOnMission(unit)
    -- read before sending: a move can be carried out at once
    local fromKey, fromMoves = unit:GetX() * 1024 + unit:GetY(), MovesLeftOf(unit)
    EnsureSnapshot()
    e.attempts = e.attempts + 1
    guard = true
    local ok, err = pcall(function()
        UI.ClearSelectionList()
        UI.SelectUnit(unit)
        -- never let an order land on a different unit
        local head = UI.GetHeadSelectedUnit()
        if not head or head:GetID() ~= e.id then error("the game did not select the unit") end
        if e.kind == "alert" then
            if not (MissionTypes and MissionTypes.MISSION_ALERT
                    and GameMessageTypes and Game.SelectionListGameNetMessage) then
                error("alert mission or message API not available")
            end
            Game.SelectionListGameNetMessage(GameMessageTypes.GAMEMESSAGE_PUSH_MISSION,
                                             MissionTypes.MISSION_ALERT, 0, 0, 0, false, false)
        elseif e.kind == "sleep" then
            if not (MissionTypes and MissionTypes.MISSION_SLEEP
                    and GameMessageTypes and Game.SelectionListGameNetMessage) then
                error("sleep mission or message API not available")
            end
            Game.SelectionListGameNetMessage(GameMessageTypes.GAMEMESSAGE_PUSH_MISSION,
                                             MissionTypes.MISSION_SLEEP, 0, 0, 0, false, false)
        else
            Game.SelectionListMove(plot, e.alt, e.shift, e.ctrl)
        end
    end)
    guard = false
    -- A unit just put on alert or to sleep is done: don't select it again
    if ok and (e.kind == "alert" or e.kind == "sleep") and snap and snap.headID == e.id then
        snap.headID, snap.group = nil, false
    end
    -- Give the player's selection back at once, so their own clicks can't reach
    -- a unit the script picked while it waits for the order to register
    RestoreSnapshot()
    if not ok then
        Log("order for unit " .. e.id .. " failed: " .. tostring(err))
        if e.kind == "move" then queued[e.id] = nil end
        return
    end

    e.tick  = tick
    e.wasOnMission = wasOnMission
    e.key   = fromKey
    e.moves = fromMoves
    current = e
    if DEBUG_VERBOSE then
        Log("sent " .. e.kind .. " order to unit " .. e.id .. " (attempt " .. e.attempts .. ")")
    end
end

-- Tells the player a trip unit can't get there. Each unit is reported once per
-- order you give, and units failing on the same turn share one message.
local function WarnUnreachable(trip, id)
    if not trip or not trip.dest[id] then return end
    trip.warned = trip.warned or {}
    if trip.warned[id] then return end
    trip.warned[id] = true
    local turn = Game.GetGameTurn()
    if trip.alertTurn ~= turn then
        trip.alertTurn = turn
        Alert("Unit cannot reach destination.")
    end
end

-- Runs once per frame while orders are pending
local function ProcessOrders()
    local pid = Game.GetActivePlayer()
    local player = Players[pid]
    tick = tick + 1

    -- Still waiting for proof that the last order registered?
    if current then
        local e = current
        local unit = player:GetUnitByID(e.id)
        local done, resend = false, false
        if not unit or unit:IsDelayedDeath() or e.kind ~= "move" then
            done = true
        elseif unit:GetX() * 1024 + unit:GetY() ~= e.key
               or (UnitOnMission(unit) and not e.wasOnMission)
               or MovesLeftOf(unit) ~= e.moves then
            done = true
        elseif tick - e.tick >= OrderWait() then
            done = true
            local act = ActivityTypes and unit:GetActivityType() or "?"
            local moves = MovesLeftOf(unit)
            local where = ""
            if e.kind == "move" then
                where = " (unit at " .. unit:GetX() .. "," .. unit:GetY()
                        .. ", target " .. e.x .. "," .. e.y .. ", moves left " .. tostring(moves) .. ")"
                local p, team = Map.GetPlot(e.x, e.y), Game.GetActiveTeam()
                where = where .. " [sea unit " .. tostring(unit:GetDomainType() == DomainTypes.DOMAIN_SEA)
                        .. ", target water " .. tostring(p and p:IsWater())
                        .. ", revealed " .. tostring(p and p:IsRevealed(team, false))
                        .. ", path check available " .. tostring(unit.GeneratePath ~= nil) .. "]"
            end
            if e.kind == "move" and moves <= 0 then
                Log("unit " .. e.id .. " has no movement left, order not accepted" .. where
                    .. ", leaving it for the next turn")
            elseif e.attempts < MAX_SEND_ATTEMPTS then
                resend = true
                Log("unit " .. e.id .. " showed no response to its order (activity "
                    .. tostring(act) .. ")" .. where .. ", resending")
                if e.kind == "move" and e.tx then
                    -- that tile may be unreachable for this unit: aim at another free
                    -- tile near the original target instead
                    e.tried = e.tried or {}
                    e.tried[Slot(e.x, e.y, unit)] = UNITS_PER_TILE
                    local alt = PickFreeTile(unit, e.tx, e.ty, e.tried, nil,
                                             SpreadAvoid(GetState(pid).moveTrack, unit))
                    if alt then
                        e.x, e.y = alt:GetX(), alt:GetY()
                        local trip = GetState(pid).moveTrack
                        if trip and trip.dest[e.id] then
                            trip.dest[e.id].x, trip.dest[e.id].y = e.x, e.y
                        end
                    end
                end
            else
                -- it has movement left but didn't react: there is no way there
                if e.kind == "move" then WarnUnreachable(GetState(pid).moveTrack, e.id) end
                Log("unit " .. e.id .. " ignored " .. e.attempts
                    .. " orders (activity " .. tostring(act) .. ")" .. where
                    .. ", leaving it for the next turn")
            end
        end
        if not done then return end
        current = nil
        if resend then
            table.insert(orderQueue, 1, e)
        elseif e.kind == "move" then
            queued[e.id] = nil
        end
    end

    local e = table.remove(orderQueue, 1)
    if e then
        if CanIssueOrders(player) then
            SendOrder(player, e)
        else
            -- Not our turn: drop everything, the trip check re-sends later
            if e.kind == "move" then queued[e.id] = nil end
            for _, o in ipairs(orderQueue) do
                if o.kind == "move" then queued[o.id] = nil end
            end
            orderQueue = {}
        end
    end

    if not current and not orderQueue[1] then RestoreSnapshot() end
end

EnqueueOrder = function(e)
    e.attempts = e.attempts or 0
    if e.kind == "move" then
        for i = #orderQueue, 1, -1 do           -- newest order for a unit wins
            local o = orderQueue[i]
            if o.kind == "move" and o.id == e.id then table.remove(orderQueue, i) end
        end
        queued[e.id] = true
    end
    orderQueue[#orderQueue + 1] = e
    InstallUpdate()
end

----------------------------------------------------------------
-- Destination preview (visual only)
----------------------------------------------------------------
-- With a group selected, lights the hexes the group would be sent to if you
-- right-clicked the hex under the mouse (path checks are skipped here).
local pvHex = {}                -- pvHex[key] = hex position currently lit for the preview
local pvColor = nil
local pvX, pvY = nil, nil       -- hex under the mouse
local pvDirty = false
local pvBroken = false
local previewOn = false         -- true while mouse moves need to be watched

local function PreviewChanged()
    pvDirty = true
    InstallUpdate()
end

local function ClearPreview()
    for key, hex in pairs(pvHex) do
        SetHexHighlight(hex, false, pvColor)
        local lit = litHex[key]
        if lit then SetHexHighlight(lit, true, hlColor) end   -- don't strip a group highlight
    end
    pvHex = {}
end

local function RefreshPreview()
    if pvBroken then return end
    if not PREVIEW or not CheckHighlight() then
        previewOn = false
        return
    end
    if not pvColor then
        pvColor = MakeVec4(PREVIEW_COLOR[1], PREVIEW_COLOR[2], PREVIEW_COLOR[3], PREVIEW_COLOR[4])
    end

    local pid = Game.GetActivePlayer()
    local s = GetState(pid)
    local grouped = CountSet(s.selected, 2) >= 2
    previewOn = grouped
    if not grouped or (PREVIEW_MODE == "hold" and not rDown) then
        ClearPreview()
        return
    end
    if not pvX then pvX, pvY = UI.GetMouseOverHex() end
    if not pvX or pvX < 0 then
        ClearPreview()
        return
    end

    local player = Players[pid]
    local target = Map.GetPlot(pvX, pvY)
    local units = {}
    for _, id in ipairs(SortedKeys(s.selected)) do
        local u = player:GetUnitByID(id)
        if u and not u:IsDelayedDeath() and target and u:GetDomainType() ~= DomainTypes.DOMAIN_AIR then
            units[#units + 1] = { unit = u, dist = Map.PlotDistance(u:GetX(), u:GetY(), pvX, pvY) }
        end
    end
    if #units == 0 then
        ClearPreview()
        return
    end

    local want = {}
    local plan = PlanDestinations(units, target, false)
    for _, e in ipairs(plan) do
        local gx, gy = e.dest:GetX(), e.dest:GetY()
        want[gx * 1024 + gy] = { gx, gy }
    end

    for key, hex in pairs(pvHex) do
        if not want[key] or litHex[key] then
            SetHexHighlight(hex, false, pvColor)
            local lit = litHex[key]
            if lit then SetHexHighlight(lit, true, hlColor) end
            pvHex[key] = nil
        end
    end
    for key, xy in pairs(want) do
        if not pvHex[key] and not litHex[key] then
            local hex = MakeHex(xy[1], xy[2])
            SetHexHighlight(hex, true, pvColor)
            pvHex[key] = hex
        end
    end
end

----------------------------------------------------------------
-- Trip check
----------------------------------------------------------------
-- Looks after a dispatched group across turns:
--  * units that arrived are left alone
--  * units still travelling (or with an order queued) are left alone
--  * units that stopped short with no orders get their move order re-sent
--    (once per turn); repeated failures re-route them to a free tile near the
--    original target, and units that make no progress for MAX_RETRIES turns
--    are given up on
--  * each unit goes on alert or sleeps as it arrives; the trip ends when
--    nobody is left travelling
local function CheckMovementComplete()
    local pid = Game.GetActivePlayer()
    local s = GetState(pid)
    local t = s.moveTrack
    if not t then
        moveTrackActive = false
        return
    end

    local player = Players[pid]
    local turn = Game.GetGameTurn()

    if turn - t.turn > MAX_TRACK_TURNS then
        s.moveTrack = nil
        moveTrackActive = false
        Log("stopped watching the group (took too long), selection kept")
        QueueRefresh(true)
        return
    end

    -- Places already promised to units still on their way
    local moving = {}
    local taken = Reservations(player, t, moving)

    local redo, pending = {}, 0
    -- Each unit settles as soon as it arrives, without waiting for the others:
    -- military units go on alert, civilians (Great Generals...) sleep
    local function SettleOnArrival(id, unit, d)
        if not ALERT_AFTER_MOVE or t.slept[id] then return end
        if unit:GetX() ~= d.x or unit:GetY() ~= d.y then return end
        if ActivityTypes and not UnitIsIdle(unit) then
            -- on the tile, but the game may not have closed its move order yet
            if UnitOnMission(unit) then
                t.waits = t.waits or {}
                t.waits[id] = (t.waits[id] or 0) + 1
                if t.waits[id] <= (CHECK_GAP > 0 and 20 or 300) then
                    pending = pending + 1
                    moveCheckDirty = true       -- look again even if no unit event arrives
                elseif t.waits[id] == (CHECK_GAP > 0 and 21 or 301) then
                    Log("unit " .. id .. " arrived but its move order never closed")
                end
            end
            return
        end
        if not CanIssueOrders(player) then
            pending = pending + 1               -- keep the trip until it can be told
            return
        end
        t.slept[id] = true
        local kind = unit:IsCombatUnit() and "alert" or "sleep"
        EnqueueOrder({ kind = kind, id = id })
        Log("unit " .. id .. " arrived, setting it to " .. kind)
    end
    for _, id in ipairs(SortedKeys(t.dest)) do
        local d = t.dest[id]
        local unit = player:GetUnitByID(id)
        if not unit or unit:IsDelayedDeath() then
            t.dest[id] = nil
        elseif t.gaveUp[id] then
            -- finished with this one: it is never ordered again
        elseif t.done[id] or (unit:GetX() == d.x and unit:GetY() == d.y) then
            t.done[id] = true
            SettleOnArrival(id, unit, d)
        elseif queued[id] then
            pending = pending + 1               -- an order is on its way
        else
            -- any movement since the last check counts as progress
            local key = unit:GetX() * 1024 + unit:GetY()
            if t.pos[id] ~= key then
                t.pos[id] = key
                t.tries[id] = 0
            end

            local onMission = UnitOnMission(unit)
            if onMission or UnitIsIdle(unit) then
                pending = pending + 1
                -- A dropped order is always re-sent. A running one is re-sent to
                -- make the unit move now instead of when the turn ends.
                local due = not onMission or (MOVE_AT_TURN_START and MovesLeftOf(unit) > 0)
                if due and t.ordered[id] ~= turn and CanIssueOrders(player) then
                    local tries = (t.tries[id] or 0) + 1
                    local target = Map.GetPlot(d.x, d.y)
                    local foreign = target and IsForeign(target, pid, Game.GetActiveTeam())
                    if foreign and onMission then
                        t.ordered[id] = turn        -- leave the running order to the game
                    elseif foreign then
                        -- re-sending would attack (or declare war) without a click
                        t.dest[id] = nil
                        pending = pending - 1
                        Alert(UnitDisplayName(unit) .. " stopped: another player now holds its destination.")
                    elseif tries > MAX_RETRIES then
                        WarnUnreachable(t, id)
                        t.gaveUp[id] = true
                        pending = pending - 1
                        Log("giving up on unit " .. id .. ", no progress for " .. MAX_RETRIES .. " turns")
                    else
                        t.tries[id] = tries
                        redo[#redo + 1] = { id = id, unit = unit, d = d, tries = tries }
                    end
                end
            else
                -- fortified, sleeping, on alert...: the player took over
                t.dest[id] = nil
            end
        end
    end

    -- Re-send orders for units whose mission was dropped
    local resent = 0
    for _, r in ipairs(redo) do
        local plot = Map.GetPlot(r.d.x, r.d.y)
        if r.tries >= 2 then
            -- same order failed before: try a free tile near the original target
            local old = Slot(r.d.x, r.d.y, r.unit)
            local alt = PickFreeTile(r.unit, r.d.tx, r.d.ty, taken, moving,
                                     SpreadAvoid(t, r.unit))
            if alt then
                plot = alt
                r.d.x, r.d.y = alt:GetX(), alt:GetY()
                if taken[old] then taken[old] = taken[old] - 1 end
                local slot = Slot(r.d.x, r.d.y, r.unit)
                taken[slot] = (taken[slot] or 0) + 1
            end
        end
        if plot then
            t.ordered[r.id] = turn
            EnqueueOrder({ kind = "move", id = r.id, x = plot:GetX(), y = plot:GetY(),
                           tx = r.d.tx, ty = r.d.ty,
                           alt = false, shift = false, ctrl = false })
            resent = resent + 1
        end
    end
    if resent > 0 then Log("re-sending move orders for " .. resent .. " unit(s)") end

    if pending > 0 then return end          -- someone is still on the way

    -- The group was already released at dispatch when DESELECT_AFTER_ORDER is
    -- set, so anything selected now is the player's newer choice: leave it
    if not DESELECT_AFTER_ORDER then
        for id in pairs(t.dest) do s.selected[id] = nil end
    end

    s.moveTrack = nil
    moveTrackActive = false
    Log("movement complete, group cleared")
    QueueRefresh(true)
end

local function ClearUpdateNow() ContextPtr:ClearUpdate() end
local function SetUpdateNow()   ContextPtr:SetUpdate(OnFrameUpdate) end

OnFrameUpdate = function()
    updateInstalled = false
    pcall(ClearUpdateNow)
    userAction = false
    if ownFrames > 0 then ownFrames = ownFrames - 1 end

    -- Trip checks are throttled to one per CHECK_GAP seconds. A check that is
    -- too early stays pending (and keeps this callback alive, see the end of
    -- the function) so the last unit's arrival is never missed.
    if moveCheckDirty then
        local now = Now()
        if now - lastCheck >= CHECK_GAP then
            lastCheck = now
            moveCheckDirty = false
            checking = true
            local ok, err = pcall(CheckMovementComplete)
            checking = false
            if not ok then
                moveTrackActive = false
                guard = false
                Log("movement check error: " .. tostring(err))
            end
        end
    end

    local redrawMates = hlDirty or pvDirty
    if hlDirty then
        local force = hlForce
        hlDirty, hlForce = false, false
        refreshing = true
        local ok, err = pcall(RefreshHighlights, force)
        if not ok then
            hlAvailable = false
            Log("hex highlight error, disabled: " .. tostring(err))
        end
        local okd, errd = pcall(RefreshDestHighlight)
        refreshing = false
        if not okd then
            SHOW_DEST = false
            Log("destination highlight error, disabled: " .. tostring(errd))
        end
    end

    if pvDirty then
        pvDirty = false
        refreshing = true
        local ok, err = pcall(RefreshPreview)
        refreshing = false
        if not ok then
            pvBroken = true
            previewOn = false
            Log("destination preview error, disabled: " .. tostring(err))
            pcall(ClearPreview)
        end
    end

    if redrawMates and F.RefreshMates then
        refreshing = true
        local ok, err = pcall(F.RefreshMates)
        refreshing = false
        if not ok then
            SHOW_GROUPMATES = false
            Log("groupmate highlight error, disabled: " .. tostring(err))
        end
    end

    if current or orderQueue[1] then
        local ok, err = pcall(ProcessOrders)
        if not ok then
            Log("order error: " .. tostring(err))
            DropAllOrders()
            guard = false
        end
    end

    -- Orders are paced one frame at a time, and a throttled trip check waits
    -- for its interval, so keep running while either is pending
    if current or orderQueue[1] or moveCheckDirty or ownFrames > 0 then InstallUpdate() end
end

-- Installs the per-frame callback once; it removes itself when it has run
InstallUpdate = function()
    if updateInstalled then return end
    updateInstalled = true
    if not pcall(SetUpdateNow) then updateInstalled = false end
end

QueueRefresh = function(force)
    if hlAvailable == false then return end
    hlDirty = true
    if force then
        -- the preview only depends on the selection, which forced refreshes
        -- cover; plain unit-movement refreshes don't need to redo it
        hlForce = true
        pvDirty = true
    end
    InstallUpdate()
end

local function QueueMoveCheck()
    moveCheckDirty = true
    InstallUpdate()
end

-- Marks the next engine selection change as caused by the user
local function MarkUserAction()
    userAction = true
    InstallUpdate()
end

----------------------------------------------------------------
-- Detaching one unit from a running trip
----------------------------------------------------------------
-- Takes the unit out of the trip so the trip check never re-sends its old
-- orders, drops any of its orders still waiting in the queue, and tells the
-- player. The rest of the trip is untouched and keeps its original targets.
-- The unit's NEW order is not sent here: the caller lets the engine handle
-- the right-click as usual.
local function DetachFromTrip(unit)
    local pid = Game.GetActivePlayer()
    local s = GetState(pid)
    local t = s.moveTrack
    local id = unit:GetID()
    if not (t and t.dest[id]) then return false end

    t.dest[id]    = nil
    t.ordered[id] = nil
    t.tries[id]   = nil
    t.gaveUp[id]  = nil
    t.done[id]    = nil
    t.slept[id]   = nil
    t.pos[id]     = nil
    queued[id]    = nil
    for i = #orderQueue, 1, -1 do
        local o = orderQueue[i]
        if o.kind == "move" and o.id == id then table.remove(orderQueue, i) end
    end

    local remaining = CountSet(t.dest)
    local name = UnitDisplayName(unit)
    if remaining > 0 then
        Alert(name .. " removed from the group and is moving on its own. "
              .. remaining .. " unit(s) continue to the original objective.")
        QueueMoveCheck()
    else
        Alert(name .. " removed from the group and is moving on its own. The group has no units left.")
        s.moveTrack = nil
        moveTrackActive = false
    end
    QueueRefresh(true)
    return true
end

-- Right-click with a single unit selected: if the game's selected unit is on a
-- group trip, it leaves the trip (the engine then moves it to the clicked hex).
local function TryDetachSelected()
    local pid = Game.GetActivePlayer()
    local t = GetState(pid).moveTrack
    if not t then return end
    if not CanIssueOrders(Players[pid]) then return end

    local ok, head = pcall(UI.GetHeadSelectedUnit)
    if not ok or not head then return end
    if not t.dest[head:GetID()] then return end

    local hx, hy = UI.GetMouseOverHex()
    if not (hx and Map.GetPlot(hx, hy)) then return end

    DetachFromTrip(head)
end

-- Keep the highlight and the trip check up to date as units move. Both
-- hooks do nothing unless a highlight or a watched trip is active.
if Events.SerialEventUnitInfoDirty then
    Events.SerialEventUnitInfoDirty.Add(Safe("unit update", function()
        if refreshing or checking then return end
        if not IsMyTurn() then return end       -- other players' turns: nothing of ours can change
        if litCount > 0 or destLit or next(F.mateLit) then QueueRefresh(false) end
        if moveTrackActive then QueueMoveCheck() end
    end))
end
if Events.ActivePlayerTurnStart then
    Events.ActivePlayerTurnStart.Add(Safe("turn start", function()
        -- A new turn is when blocked units need their orders re-sent. This also
        -- covers hotseat: the new active player gets their own trip and highlight.
        DropAllOrders()
        F.adding, F.overBadge, F.eat = nil, false, nil
        if F.EndCreate then F.EndCreate() end
        if Controls.Formation then Controls.Formation:SetHide(true) end
        RefreshGroupBar()
        moveTrackActive = GetState(Game.GetActivePlayer()).moveTrack ~= nil
        -- (also repaints or clears overlays left by the previous hotseat player)
        if litCount > 0 or destLit or next(pvHex) or next(F.mateLit) then QueueRefresh(true) end
        if moveTrackActive then QueueMoveCheck() end
    end))
end

----------------------------------------------------------------
-- Selection tracking (event driven, no polling)
----------------------------------------------------------------
-- Events we cause ourselves are ignored (guard). Selection changes the game
-- makes on its own, such as auto-advancing to the next unit after an order,
-- are ignored too, so they can't silently drop the group. Only a change that
-- follows a left click or key press collapses the group to what the user
-- picked (Shift adds instead). Picking a unit that is on a trip does NOT
-- remove it from the trip: it just lights up its destination (see
-- RefreshDestHighlight). A right-click with it selected detaches it.
local function OnSelectionChanged(playerID, unitID, i, j, k, isSelected)
    if guard then return end
    if playerID ~= Game.GetActivePlayer() then return end
    QueueRefresh(false)         -- groupmates follow the game's selection, however it changed
    if not userAction then
        if DEBUG_VERBOSE then
            Log("ignored engine-driven selection change for unit " .. tostring(unitID))
        end
        return
    end
    -- a click on a unit flag only reaches us as a selection change
    if F.adding and isSelected and F.Add(unitID) then return end
    local s = GetState(playerID)
    -- late echo of a box select or group recall: must not shrink the group
    if ownFrames > 0 and s.selected[unitID] then return end
    if isSelected then
        if UIManager:GetShift() then
            s.selected[unitID] = true
        else
            s.selected = { [unitID] = true }
        end
    elseif s.selected[unitID] and CountSet(s.selected, 2) < 2 then
        s.selected[unitID] = nil
    end
    QueueRefresh(true)
end
if Events.UnitSelectionChanged then
    Events.UnitSelectionChanged.Add(Safe("selection", OnSelectionChanged))
end

local function OnUnitDestroyed(playerID, unitID)
    if playerID ~= Game.GetActivePlayer() then return end
    local s = GetState(playerID)
    local wasSelected = s.selected[unitID]
    s.selected[unitID] = nil
    if s.moveTrack then s.moveTrack.dest[unitID] = nil end
    for n = 1, MAX_GROUPS do s.groups[n][unitID] = nil end
    RefreshGroupBar()
    if wasSelected then QueueRefresh(true) end
end
if Events.SerialEventUnitDestroyed then
    Events.SerialEventUnitDestroyed.Add(Safe("unit destroyed", OnUnitDestroyed))
end

----------------------------------------------------------------
-- Control groups and the group icon bar
----------------------------------------------------------------
local groupButtons = {}        -- one button per group number, built once
local RecallGroup              -- forward declaration, the icons call it

-- The unit whose flag stands for the group: the most common unit type in it,
-- preferring a type no earlier icon is showing. Ties go to the lowest unit ID.
local function LeadUnit(units, shown)
    local count = {}
    for _, u in ipairs(units) do
        local t = u:GetUnitType()
        count[t] = (count[t] or 0) + 1
    end
    local best, bestScore
    for _, u in ipairs(units) do
        local t = u:GetUnitType()
        local score = count[t] + (shown[t] and 0 or 1000)
        if not best or score > bestScore
           or (score == bestScore and u:GetID() < best:GetID()) then
            best, bestScore = u, score
        end
    end
    return best
end

-- Draws a button like the unit's own flag: round base in the civ's secondary
-- colour, outline and icon in its primary colour. iconType overrides the icon.
local function DrawFlag(inst, unit, player, iconType, badge)
    local primary, secondary = player:GetPlayerColors()
    if player:IsMinorCiv() then primary, secondary = secondary, primary end

    local texture = unit:IsCombatUnit() and "UnitFlagBase.dds" or "UnitFlagCiv.dds"
    if unit:GetDomainType() == DomainTypes.DOMAIN_AIR then texture = "UnitFlagBase.dds" end
    -- group badges use the shield that fortified units get
    if badge then texture = "UnitFlagFortify.dds" end
    inst.FlagShadow:SetTexture(texture)
    inst.FlagBaseOutline:SetTexture(texture)
    inst.FlagBase:SetTexture(texture)
    inst.LightEffect:SetTexture(texture)
    inst.FlagBase:SetColor(secondary)
    inst.FlagBaseOutline:SetColor(primary)
    inst.Icon:SetColor(primary)

    local offset, atlas
    local info = iconType and iconType ~= "" and GameInfo.Units[iconType]
    if info then
        offset, atlas = info.UnitFlagIconOffset, info.UnitFlagAtlas
    else
        offset, atlas = UI.GetUnitFlagIcon(unit)
    end
    IconHookup(offset, 32, atlas, inst.Icon)
    IconHookup(offset, 32, atlas, inst.IconShadow)
end

----------------------------------------------------------------
-- Group names
----------------------------------------------------------------
F.ADJECTIVES = { "Iron", "Crimson", "Silent", "Golden", "Northern", "Savage", "Royal", "Black",
                 "Swift", "Stalwart", "Emerald", "Thunder" }
F.NOUNS = {
    recon    = { "Pathfinders", "Rangers", "Outriders", "Watchers", "Trackers" },
    infantry = { "Legion", "Guard", "Phalanx", "Vanguard", "Regiment" },
    ranged   = { "Marksmen", "Volley", "Arrows", "Skirmishers", "Rifles" },
    cavalry  = { "Lancers", "Riders", "Hussars", "Chargers", "Cavalcade" },
    armor    = { "Panzers", "Ironclads", "Spearhead", "Column", "Juggernauts" },
    siege    = { "Battery", "Hammers", "Breakers", "Bombards", "Artillery" },
    navy     = { "Fleet", "Armada", "Squadron", "Flotilla", "Tide" },
    air      = { "Wing", "Talons", "Falcons", "Flight", "Raiders" },
    civilian = { "Caravan", "Expedition", "Company", "Convoy", "Pioneers" },
    mixed    = { "Battlegroup", "Host", "Brigade", "Expeditionary Force", "Army" },
}
F.CLASSES = {
    UNITCOMBAT_RECON = "recon", UNITCOMBAT_ARCHER = "ranged", UNITCOMBAT_MOUNTED = "cavalry",
    UNITCOMBAT_ARMOR = "armor", UNITCOMBAT_HELICOPTER = "air", UNITCOMBAT_SIEGE = "siege",
}

F.MOTTOS = { "Steel before surrender", "First in, last out", "We hold the line", "Fortune favors the bold",
             "No step backward", "Swift and certain", "Honor above all", "By land and sea",
             "Strength in unity", "Ever watchful", "Victory or nothing", "None shall pass" }

-- Unit type of a pre-industrial unique military unit, for a new group's icon.
-- Fleets get naval units and everyone else land units; icons other groups
-- already use are skipped while there are others left.
function F.UniqueIcon(pid, n, cat, seed)
    local industrial = GameInfo.Eras["ERA_INDUSTRIAL"].ID
    local used = {}
    for i = 1, MAX_GROUPS do
        local other = i ~= n and F.Meta(pid, i)
        if other then used[other.icon] = true end
    end
    local fresh, any, seen = {}, {}, {}
    for row in GameInfo.Civilization_UnitClassOverrides() do
        local info = row.UnitType and row.CivilizationType ~= "CIVILIZATION_BARBARIAN"
                     and row.CivilizationType ~= "CIVILIZATION_MINOR" and GameInfo.Units[row.UnitType]
        if info and not seen[info.Type] and info.UnitFlagAtlas and (info.UnitFlagIconOffset or -1) >= 0
           and (info.Combat > 0 or info.RangedCombat > 0)
           and (info.Domain == "DOMAIN_SEA") == (cat == "navy") then
            local tech = info.PrereqTech and GameInfo.Technologies[info.PrereqTech]
            if not tech or GameInfo.Eras[tech.Era].ID < industrial then
                seen[info.Type] = true
                any[#any + 1] = info.Type
                if not used[info.Type] then fresh[#fresh + 1] = info.Type end
            end
        end
    end
    local list = #fresh > 0 and fresh or any
    if #list == 0 then return "" end
    return list[seed % #list + 1]
end

-- The kind of unit making up more than half the group, or "mixed"
function F.Category(units)
    local count = {}
    for _, u in ipairs(units) do
        local info = GameInfo.Units[u:GetUnitType()]
        local domain = u:GetDomainType()
        local c
        if not u:IsCombatUnit() and domain ~= DomainTypes.DOMAIN_AIR then c = "civilian"
        elseif domain == DomainTypes.DOMAIN_AIR then c = "air"
        elseif domain == DomainTypes.DOMAIN_SEA then c = "navy"
        else c = (info and F.CLASSES[info.CombatClass]) or "infantry" end
        count[c] = (count[c] or 0) + 1
    end
    for c, n in pairs(count) do
        if n * 2 > #units then return c end
    end
    return "mixed"
end

function F.Units(pid, n)
    local player, units = Players[pid], {}
    for id in pairs(GetState(pid).groups[n]) do
        local u = player:GetUnitByID(id)
        if u and not u:IsDelayedDeath() then units[#units + 1] = u end
    end
    table.sort(units, function(a, b) return a:GetID() < b:GetID() end)
    return units
end

-- Name, icon choice and category of a group, kept in the save like its members
function F.Meta(pid, n)
    local s = GetState(pid)
    if s.meta[n] == nil then
        s.meta[n] = false
        if saveData then
            local ok, text = pcall(function() return saveData.GetValue("GroupMove_Meta_" .. pid .. "_" .. n) end)
            if ok and type(text) == "string" then
                local cat, custom, icon, name = string.match(text, "^([^|]*)|([01])|([^|]*)|(.+)$")
                if name then s.meta[n] = { cat = cat, custom = custom == "1", icon = icon, name = name } end
            end
            local okm, motto = pcall(function() return saveData.GetValue("GroupMove_Motto_" .. pid .. "_" .. n) end)
            if s.meta[n] and okm and type(motto) == "string" and motto ~= "" then s.meta[n].motto = motto end
        end
    end
    return s.meta[n] or nil
end

function F.SetMeta(pid, n, m)
    GetState(pid).meta[n] = m or false
    if not saveData then return end
    local text = m and (m.cat .. "|" .. (m.custom and "1" or "0") .. "|" .. m.icon .. "|" .. m.name) or ""
    pcall(function() saveData.SetValue("GroupMove_Meta_" .. pid .. "_" .. n, text) end)
    pcall(function() saveData.SetValue("GroupMove_Motto_" .. pid .. "_" .. n, m and m.motto or "") end)
end

-- Gives a group a name. A name typed by the player is never replaced; a random
-- one is rolled again only when the kind of units in the group changes.
function F.Name(pid, n, units)
    local cat = F.Category(units)
    local m = F.Meta(pid, n)
    if m and (m.custom or m.cat == cat) then
        if not m.motto then             -- groups saved before mottos existed
            m.motto = F.MOTTOS[(pid * 31 + n * 7) % #F.MOTTOS + 1]
            F.SetMeta(pid, n, m)
        end
        return m
    end
    local used = {}
    for i = 1, MAX_GROUPS do
        local other = F.Meta(pid, i)
        if other then used[other.name] = true end
    end
    local nouns, name = F.NOUNS[cat], nil
    -- picked from the group itself: the same group always gets the same name
    local seed = pid * 31 + n * 7
    for _, u in ipairs(units) do seed = seed + u:GetID() end
    for try = 0, #F.ADJECTIVES - 1 do
        name = F.ADJECTIVES[(seed + try) % #F.ADJECTIVES + 1] .. " " .. nouns[(seed + try) % #nouns + 1]
        if not used[name] then break end
    end
    local icon = m and m.icon
    if not m and UNIQUE_ICONS then icon = F.UniqueIcon(pid, n, cat, seed) end
    m = { cat = cat, custom = false, icon = icon or "", name = name,
          motto = m and m.motto or F.MOTTOS[seed % #F.MOTTOS + 1] }
    F.SetMeta(pid, n, m)
    return m
end

----------------------------------------------------------------
-- Unit panel badge (the controls live in UnitPanel)
----------------------------------------------------------------
-- All of this only edits this player's own UI lists and save data: no game
-- state changes and nothing is sent to other players.
function F.SlotOf(pid, unitID)
    local groups = GetState(pid).groups
    for n = 1, MAX_GROUPS do
        if groups[n][unitID] then return n end
    end
end

local function HeadUnit(pid)
    local ok, head = pcall(UI.GetHeadSelectedUnit)
    if ok and head and head:GetOwner() == pid then return head end
end

-- Faint highlight under the rest of a group while one of its units is selected.
-- Redrawn after the other highlights, which take priority on a shared tile.
F.mateLit = {}
function F.RefreshMates()
    if not CheckHighlight() then return end
    F.mateColor = F.mateColor or MakeVec4(GROUPMATE_COLOR[1], GROUPMATE_COLOR[2],
                                          GROUPMATE_COLOR[3], GROUPMATE_COLOR[4])
    -- switching a tile off also removes other layers, so put those back
    for key, hex in pairs(F.mateLit) do
        SetHexHighlight(hex, false, F.mateColor)
        if litHex[key] then SetHexHighlight(litHex[key], true, hlColor) end
        if destLit and destLit.key == key then SetHexHighlight(destLit.hex, true, destColor) end
        if pvHex[key] then SetHexHighlight(pvHex[key], true, pvColor) end
    end
    F.mateLit = {}

    if not SHOW_GROUPMATES then return end
    local pid = Game.GetActivePlayer()
    -- with several units selected, the group highlight already covers them
    if CountSet(GetState(pid).selected, 2) >= 2 then return end
    local head = HeadUnit(pid)
    local n = head and F.SlotOf(pid, head:GetID())
    if not n then return end
    local own = head:GetX() * 1024 + head:GetY()
    for _, u in ipairs(F.Units(pid, n)) do
        local key = u:GetX() * 1024 + u:GetY()
        if key ~= own and not F.mateLit[key] and not litHex[key] and not pvHex[key]
           and not (destLit and destLit.key == key) then
            local hex = MakeHex(u:GetX(), u:GetY())
            SetHexHighlight(hex, true, F.mateColor)
            F.mateLit[key] = hex
        end
    end
end

-- Shows the group of the selected unit on the unit panel, or hides the badge
function F.DrawBadge()
    local badge = F.badge
    if not badge then return end
    local ok, err = pcall(function()
        local pid = Game.GetActivePlayer()
        local head = HeadUnit(pid)
        local n = F.adding or (head and F.SlotOf(pid, head:GetID()))
        local units = n and F.Units(pid, n) or {}
        if not head or #units == 0 then
            badge.Button:SetHide(true)
            badge.Name:SetHide(true)
            if badge.Motto then badge.Motto:SetHide(true) end
            F.overBadge = false         -- a hidden button sends no mouse-exit
            return
        end
        local player = Players[pid]
        local lead = (F.lead[n] and player:GetUnitByID(F.lead[n])) or units[1]
        local m = F.Name(pid, n, units)
        DrawFlag(badge, lead, player, m.icon, true)
        badge.Slot:SetText(tostring(n))
        local label = BADGE_NAME_CAPS and Locale.ToUpper(m.name) or m.name
        badge.Name:SetText(F.adding and "Click a unit to add to " .. label or label)
        badge.Button:SetHide(false)
        badge.Name:SetHide(false)
        if badge.Motto then
            badge.Motto:SetText(m.motto or "")
            badge.Motto:SetHide(false)
        end
    end)
    if not ok then Log("unit panel badge error: " .. tostring(err)) end
end

function F.Cancel()
    F.adding = nil
    F.DrawBadge()
end

-- Adds a unit to the group being filled. Returns false if it can't be added.
function F.Add(unitID)
    local n = F.adding
    local pid = Game.GetActivePlayer()
    local unit = Players[pid]:GetUnitByID(unitID)
    local s = GetState(pid)
    if not n or not unit or unit:IsDelayedDeath() or s.groups[n][unitID] then return false end
    for m = 1, MAX_GROUPS do                -- a unit belongs to one group only
        if s.groups[m][unitID] then
            s.groups[m][unitID] = nil
            if next(s.groups[m]) == nil then F.SetMeta(pid, m, nil) end
        end
    end
    s.groups[n][unitID] = true
    SaveGroups(pid, s.groups)
    F.adding = nil
    RefreshGroupBar()           -- may rename the group, so read the name afterwards
    local m = F.Meta(pid, n)
    Alert(UnitDisplayName(unit) .. " added to " .. (m and m.name or "group " .. n) .. ".")
    return true
end

-- Adds the first of our units on the hex under the mouse that isn't in the group
function F.AddAtMouse()
    local x, y = UI.GetMouseOverHex()
    local plot = x and Map.GetPlot(x, y)
    if not plot then return false end
    local pid = Game.GetActivePlayer()
    for i = 0, plot:GetNumUnits() - 1 do
        local unit = plot:GetUnit(i)
        if unit and unit:GetOwner() == pid and F.Add(unit:GetID()) then return true end
    end
    return false
end

-- Right-click on the badge: the selected unit leaves its group
function F.Remove()
    local pid = Game.GetActivePlayer()
    local head = HeadUnit(pid)
    if not head then return end
    local id = head:GetID()
    local n = F.SlotOf(pid, id)
    if not n then return end
    local s = GetState(pid)
    local m = F.Meta(pid, n)
    local groupName = m and m.name or "group " .. n
    s.groups[n][id] = nil
    if next(s.groups[n]) == nil then F.SetMeta(pid, n, nil) end
    s.selected = { [id] = true }            -- the others no longer move with it
    F.adding = nil
    SaveGroups(pid, s.groups)
    RefreshGroupBar()
    QueueRefresh(true)
    Alert(UnitDisplayName(head) .. " removed from " .. groupName .. ".")
end

if LuaEvents then
    LuaEvents.GroupMove_BadgeRequest.Add(function(controls)
        F.badge = controls
        F.DrawBadge()
    end)
    LuaEvents.GroupMove_BadgeAdd.Add(function()
        local pid = Game.GetActivePlayer()
        local head = HeadUnit(pid)
        -- a second click on the badge cancels
        F.adding = (not F.adding and head and F.SlotOf(pid, head:GetID())) or nil
        F.DrawBadge()
    end)
    LuaEvents.GroupMove_BadgeRemove.Add(F.Remove)
    LuaEvents.GroupMove_BadgeHover.Add(function(over) F.overBadge = over end)
end

----------------------------------------------------------------
-- Group icon tooltip
----------------------------------------------------------------
F.tip, F.tipIcons = {}, {}
if TTManager then TTManager:GetTypeControlTable("GroupTip", F.tip) end

-- Small flags (round, or square if asked), one per unit type with a count when there are several,
-- laid out left to right. pool holds the controls already built for this parent.
F.SLOT = 42
function F.Icons(pool, parent, units, perRow, player, alwaysCount)
    local list, byType = {}, {}
    for _, unit in ipairs(units) do
        local t = unit:GetUnitType()
        local entry = byType[t]
        if not entry then
            entry = { unit = unit, count = 0 }
            byType[t] = entry
            list[#list + 1] = entry
        end
        entry.count = entry.count + 1
    end
    for i, entry in ipairs(list) do
        local inst = pool[i]
        if not inst then
            inst = {}
            ContextPtr:BuildInstanceForControl("SmallUnit", inst, parent)
            pool[i] = inst
        end
        DrawFlag(inst, entry.unit, player)
        inst.Count:SetText((alwaysCount or entry.count > 1) and tostring(entry.count) or "")
        inst.Slot:SetOffsetVal(((i - 1) % perRow) * F.SLOT, math.floor((i - 1) / perRow) * F.SLOT)
        inst.Slot:SetHide(false)
    end
    for i = #list + 1, #pool do pool[i].Slot:SetHide(true) end
    local w = math.min(#list, perRow) * F.SLOT
    local h = math.ceil(#list / perRow) * F.SLOT
    parent:SetSizeVal(w, h)
    return w, h
end

-- Total base strength (the higher of melee and ranged for each unit) and the
-- group's share of upkeep. The game only reports upkeep for the whole army, so
-- the share is an estimate: the army's average per unit times the group size.
function F.Stats(units, player)
    local strength = 0
    for _, u in ipairs(units) do
        strength = strength + math.max(u:GetBaseCombatStrength(), u:GetBaseRangedCombatStrength())
    end
    local upkeep, total = 0, player:GetNumUnits()
    if total > 0 then upkeep = player:CalculateUnitCost() * #units / total end
    return string.format("[ICON_STRENGTH] %d    [ICON_GOLD] %d Maintenance", strength, math.floor(upkeep + 0.5))
end

function F.Tooltip(n)
    local tip = F.tip
    if not tip.Box then return end
    local pid = Game.GetActivePlayer()
    local units = F.Units(pid, n)
    if #units == 0 then return end
    local m = F.Name(pid, n, units)
    tip.Title:SetText(m.name .. "  (" .. n .. ")")
    local w, h = F.Icons(F.tipIcons, tip.Icons, units, 8, Players[pid], true)
    tip.Box:SetSizeVal(math.max(w, tip.Title:GetSizeX()) + 16, h + 36)
end

local function BuildGroupButtons()
    if not Controls.GroupStack then
        Log("GroupStack is missing from GroupMove.xml, group icons are off")
        return
    end
    for n = MAX_GROUPS, 1, -1 do   -- the stack grows leftward, so build 9 first to put 1 on the left
        local inst = {}
        ContextPtr:BuildInstanceForControl("GroupIcon", inst, Controls.GroupStack)
        inst.Button:SetVoid1(n)
        inst.Button:RegisterCallback(Mouse.eLClick, function(slot)
            local ok, err = pcall(RecallGroup, slot)
            if not ok then
                guard = false
                Log("group icon error: " .. tostring(err))
            end
        end)
        if F.tip.Box then
            inst.Button:SetToolTipType("GroupTip")
            inst.Button:SetToolTipCallback(function()
                local ok, err = pcall(F.Tooltip, n)
                if not ok then Log("group tooltip error: " .. tostring(err)) end
            end)
        end
        inst.Button:SetHide(true)
        groupButtons[n] = inst
    end
end

local function UpdateGroupBar()
    local pid = Game.GetActivePlayer()
    local s = GetState(pid)
    local player = Players[pid]
    local shown = {}                        -- unit types already on an icon
    for n, inst in ipairs(groupButtons) do
        local g = s.groups[n]
        local units = {}
        for id in pairs(g) do
            local unit = player:GetUnitByID(id)
            if unit and not unit:IsDelayedDeath() then
                units[#units + 1] = unit
            end
        end
        if #units == 0 then
            inst.Button:SetHide(true)
        else
            local lead = LeadUnit(units, shown)
            shown[lead:GetUnitType()] = true
            local m = F.Name(pid, n, units)
            F.lead[n] = lead:GetID()
            DrawFlag(inst, lead, player, m.icon, true)
            inst.Count:SetText(tostring(#units))
            if inst.Slot then inst.Slot:SetText(tostring(n)) end
            inst.Button:SetHide(false)
        end
    end
    if Controls.GroupStack then
        Controls.GroupStack:CalculateSize()
        Controls.GroupStack:ReprocessAnchoring()
    end
end

-- Tells the unit flags which group each unit is in. The flags live in another
-- Lua context, so this goes through a LuaEvent (local UI only).
function F.PublishGroups()
    if not LuaEvents then return end
    local ok, err = pcall(function()
        local pid = Game.GetActivePlayer()
        local groups = GetState(pid).groups
        local slots = {}
        for n = 1, MAX_GROUPS do
            for id in pairs(groups[n]) do slots[id] = n end
        end
        LuaEvents.GroupMove_GroupsChanged(pid, slots)
    end)
    if not ok then Log("group number update error: " .. tostring(err)) end
end

-- the flags ask when they load after this script
if LuaEvents then LuaEvents.GroupMove_GroupsRequest.Add(F.PublishGroups) end

RefreshGroupBar = function()
    F.PublishGroups()
    local ok, err = pcall(UpdateGroupBar)
    if not ok then Log("group bar error: " .. tostring(err)) end
    if F.DrawBadge then F.DrawBadge() end
    QueueRefresh(false)         -- group members may have changed
end

local function AssignGroup(n)
    local pid = Game.GetActivePlayer()
    local s = GetState(pid)

    -- If the game's selected unit isn't in our list (e.g. the game auto-selected
    -- it), the list is stale: group just that unit.
    local picked = s.selected
    local ok, head = pcall(UI.GetHeadSelectedUnit)
    if ok and head and head:GetOwner() == pid and not picked[head:GetID()] then
        picked = { [head:GetID()] = true }
        s.selected = picked
    end
    if next(picked) == nil then return end

    local g, kept = {}, false
    for id in pairs(picked) do
        g[id] = true
        if s.groups[n][id] then kept = true end
        for m = 1, MAX_GROUPS do            -- a unit belongs to one group only
            if m ~= n and s.groups[m][id] then
                s.groups[m][id] = nil
                if next(s.groups[m]) == nil then F.SetMeta(pid, m, nil) end
            end
        end
    end
    if not kept then F.SetMeta(pid, n, nil) end    -- none of the old units: a new group
    s.groups[n] = g
    SaveGroups(pid, s.groups)
    userAction = false
    RefreshGroupBar()
    QueueRefresh(true)
end

RecallGroup = function(n)
    F.adding = nil
    if F.creating then F.EndCreate() end
    local pid = Game.GetActivePlayer()
    local s = GetState(pid)
    local g = s.groups[n]
    if next(g) == nil then return false end
    local player = Players[pid]

    guard = true
    UI.ClearSelectionList()
    local recalled = {}
    for _, id in ipairs(SortedKeys(g)) do
        local unit = player:GetUnitByID(id)
        if unit and not unit:IsDelayedDeath() then
            UI.SelectUnit(unit)
            recalled[id] = true
        else
            g[id] = nil                     -- lazy prune (safe during pairs)
        end
    end
    guard = false
    RefreshGroupBar()

    if next(recalled) == nil then return false end
    s.selected = recalled
    s.recalled = recalled       -- only a recalled group can regroup
    snap = nil                  -- orders still going out must not restore an older selection
    userAction = false
    ownFrames = OWN_SELECT_FRAMES
    InstallUpdate()
    clickTracking = false       -- the click on an icon is not a "cancel" click
    QueueRefresh(true)
    return true
end

-- Releases the current group selection. The saved group and its icon stay, and
-- units already travelling carry on. Returns false if no group was selected.
local function DeselectGroup()
    local s = GetState(Game.GetActivePlayer())
    local active = CountSet(s.selected, 2) >= 2
    if not active then
        local id = next(s.selected)         -- a group that has only one unit
        if id then
            for n = 1, MAX_GROUPS do
                if s.groups[n][id] then active = true break end
            end
        end
    end
    if not active then return false end

    guard = true
    UI.ClearSelectionList()
    guard = false
    s.selected = {}
    snap = nil
    ResetMoveMode(true)
    QueueRefresh(true)
    return true
end

----------------------------------------------------------------
-- Unit Formation popup
----------------------------------------------------------------
function F.IsOpen() return Controls.Formation ~= nil and not Controls.Formation:IsHidden() end

-- Stores whatever is in the name boxes
function F.Commit()
    local pid = Game.GetActivePlayer()
    if F.owner ~= pid then return end
    for n, row in pairs(F.rows) do
        local m = F.Meta(pid, n)
        if row.shown and m then
            local text = (row.Name:GetText() or ""):gsub("|", ""):match("^%s*(.-)%s*$")
            -- the box shows capitals, so a difference in case alone is not a rename
            if text ~= "" and Locale.ToUpper(text) ~= Locale.ToUpper(m.name) then
                m.name, m.custom = text, true
                F.SetMeta(pid, n, m)
            end
            row.Name:SetText(Locale.ToUpper(m.name))
            local motto = (row.Motto:GetText() or ""):match("^%s*(.-)%s*$")
            if motto == "" then
                row.Motto:SetText(m.motto)
            elseif motto ~= m.motto then
                m.motto = motto
                F.SetMeta(pid, n, m)
            end
        end
    end
end

function F.Fill()
    local pid = Game.GetActivePlayer()
    local player = Players[pid]
    F.owner = pid
    -- two columns, filled left to right; each line is as tall as its taller box
    local shown, y, lineHeight = 0, 0, 0
    for n = 1, MAX_GROUPS do
        local row = F.rows[n]
        local units = F.Units(pid, n)
        row.shown = #units > 0
        row.Row:SetHide(not row.shown)
        if row.shown then
            local m = F.Name(pid, n, units)
            DrawFlag(row, LeadUnit(units, {}), player, m.icon, true)
            row.Num:SetText(tostring(n))
            row.Name:SetText(Locale.ToUpper(m.name))
            row.Motto:SetText(m.motto)
            local _, h = F.Icons(row.pool, row.Units, units, 8, player, true)
            row.Stats:SetText(F.Stats(units, player))
            local city = F.NearestCity(LeadUnit(units, {}))
            row.LocationText:SetText("[COLOR_POSITIVE_TEXT]Location: "
                                     .. (city and city:GetName() or "Unknown") .. "[ENDCOLOR]")
            row.Location:SetOffsetVal(12 + row.Stats:GetSizeX() + 14, 8)
            row.Location:SetSizeVal(row.LocationText:GetSizeX(), 20)
            local height = h + 102
            local column = shown % 2
            if column == 0 and shown > 0 then y, lineHeight = y + lineHeight + 8, 0 end
            row.Row:SetSizeVal(374, height)
            row.Row:SetOffsetVal(column * 382, y)
            lineHeight = math.max(lineHeight, height)
            shown = shown + 1
        end
    end
    Controls.FormationEmpty:SetHide(shown > 0)
    Controls.FormationGrid:SetSizeVal(756, y + lineHeight)
    Controls.FormationScroll:CalculateInternalSize()
end

-- The revealed city (anyone's) closest to the group's lead unit
function F.NearestCity(unit)
    local team = Game.GetActiveTeam()
    local best, bestDistance
    for i = 0, GameDefines.MAX_CIV_PLAYERS - 1 do
        local owner = Players[i]
        if owner and owner:IsAlive() then
            for city in owner:Cities() do
                if city:Plot():IsRevealed(team, false) then
                    local d = Map.PlotDistance(unit:GetX(), unit:GetY(), city:GetX(), city:GetY())
                    if not bestDistance or d < bestDistance then best, bestDistance = city, d end
                end
            end
        end
    end
    return best
end

-- Closes the popup and moves the camera to the group (local view only)
function F.Locate(n)
    local units = F.Units(Game.GetActivePlayer(), n)
    if #units == 0 then return end
    local lead = LeadUnit(units, {})
    F.Close()
    UI.LookAt(Map.GetPlot(lead:GetX(), lead:GetY()), 0)
end

-- Every unit flag in the game, the group's own unit types first
function F.OpenPicker(n)
    F.Commit()
    F.picking = n
    local pid = Game.GetActivePlayer()
    local list, seen = {}, {}
    local function add(info)
        if info and info.UnitFlagAtlas and (info.UnitFlagIconOffset or -1) >= 0 then
            local key = info.UnitFlagAtlas .. ":" .. info.UnitFlagIconOffset
            if not seen[key] then
                seen[key] = true
                list[#list + 1] = info
            end
        end
    end
    for _, u in ipairs(F.Units(pid, n)) do add(GameInfo.Units[u:GetUnitType()]) end
    for info in GameInfo.Units() do add(info) end

    for i, info in ipairs(list) do
        local inst = F.pick[i]
        if not inst then
            inst = {}
            ContextPtr:BuildInstanceForControl("PickIcon", inst, Controls.PickerGrid)
            inst.Button:SetVoid1(i)
            inst.Button:RegisterCallback(Mouse.eLClick, Safe("icon pick", function(index) F.Choose(F.list[index].Type) end))
            F.pick[i] = inst
        end
        IconHookup(info.UnitFlagIconOffset, 32, info.UnitFlagAtlas, inst.Icon)
        inst.Button:SetToolTipString(Locale.ConvertTextKey(info.Description))
        inst.Button:SetOffsetVal(((i - 1) % 10) * 42, math.floor((i - 1) / 10) * 42)
        inst.Button:SetHide(false)
    end
    for i = #list + 1, #F.pick do F.pick[i].Button:SetHide(true) end
    F.list = list
    Controls.PickerGrid:SetSizeVal(420, math.ceil(#list / 10) * 42)
    Controls.Picker:SetHide(false)
    Controls.PickerScroll:CalculateInternalSize()
end

-- iconType "" goes back to the automatic icon
function F.Choose(iconType)
    local pid = Game.GetActivePlayer()
    local m = F.picking and F.Meta(pid, F.picking)
    if m then
        m.icon = iconType
        F.SetMeta(pid, F.picking, m)
    end
    Controls.Picker:SetHide(true)
    F.Fill()
    RefreshGroupBar()
end

function F.Close()
    F.Commit()
    Controls.Picker:SetHide(true)
    Controls.Formation:SetHide(true)
    RefreshGroupBar()
end

-- "Create Formation": the panel steps aside while a box is dragged on the map
function F.FreeSlot()
    local pid = Game.GetActivePlayer()
    for n = 1, MAX_GROUPS do
        if #F.Units(pid, n) == 0 then return n end
    end
end

function F.EndCreate()
    F.creating = false
    if Controls.CreateHint then Controls.CreateHint:SetHide(true) end
end

function F.StartCreate()
    if not F.FreeSlot() then
        Alert("All " .. MAX_GROUPS .. " formations are in use.")
        return
    end
    F.Close()
    F.adding = nil
    F.DrawBadge()
    F.creating = true
    Controls.CreateHint:SetHide(false)
end

function F.Toggle()
    F.EndCreate()
    if F.IsOpen() then F.Close() return end
    local ok, err = pcall(F.Fill)
    if not ok then Log("formation popup error: " .. tostring(err)) return end
    Controls.Picker:SetHide(true)
    Controls.Formation:SetHide(false)
    F.Fill()        -- sizes are only right once the panel is visible
end

if Controls.Formation then
    for n = 1, MAX_GROUPS do
        local row = { pool = {} }
        ContextPtr:BuildInstanceForControl("FormationRow", row, Controls.FormationGrid)
        row.Flag:SetVoid1(n)
        row.Flag:RegisterCallback(Mouse.eLClick, Safe("icon picker", F.OpenPicker))
        row.Location:SetVoid1(n)
        row.Location:RegisterCallback(Mouse.eLClick, F.Locate)
        row.Name:RegisterCallback(Safe("rename", function() F.Commit() RefreshGroupBar() end))
        row.Motto:RegisterCallback(Safe("motto", F.Commit))
        F.rows[n] = row
    end
    Controls.CreateFormation:RegisterCallback(Mouse.eLClick, Safe("create formation", F.StartCreate))
    Controls.FormationClose:RegisterCallback(Mouse.eLClick, Safe("popup close", F.Close))
    Controls.PickerAuto:RegisterCallback(Mouse.eLClick, Safe("icon reset", function() F.Choose("") end))
    Controls.PickerBack:RegisterCallback(Mouse.eLClick, function() Controls.Picker:SetHide(true) end)
    if LuaEvents then LuaEvents.GroupMove_ToggleFormation.Add(Safe("popup", F.Toggle)) end
else
    Log("Formation panel is missing from GroupMove.xml")
end

BuildGroupButtons()

-- show saved groups once the game has finished loading
if Events.LoadScreenClose then Events.LoadScreenClose.Add(RefreshGroupBar) end

----------------------------------------------------------------
-- Selection box visual
----------------------------------------------------------------
local function DrawBox(x1, y1, x2, y2)
    Controls.SelBox:SetOffsetVal(math.min(x1, x2), math.min(y1, y2))
    Controls.SelBox:SetSizeVal(math.abs(x2 - x1), math.abs(y2 - y1))
    Controls.SelBox:SetHide(false)
end

local function HideBox()
    Controls.SelBox:SetHide(true)
end

----------------------------------------------------------------
-- Box select (runs once, on mouse release)
----------------------------------------------------------------
-- Great Generals and Admirals are civilians to the game, but belong with an army.
-- Checked by unit class, so unique replacements (e.g. the Khan) count too.
local function IsCommander(unit)
    local class = unit:GetUnitClassType()
    return class == GameInfoTypes.UNITCLASS_GREAT_GENERAL
        or class == GameInfoTypes.UNITCLASS_GREAT_ADMIRAL
end

local function Eligible(unit)
    if unit:IsDelayedDeath() or unit:GetDomainType() == DomainTypes.DOMAIN_AIR then return false end
    if MILITARY_ONLY and not unit:IsCombatUnit() and not IsCommander(unit) then return false end
    return true
end

-- Screen-space pass. These globals can differ between builds, so the whole
-- pass runs inside a single pcall (see BoxSelect) instead of one per unit.
local function CollectScreen(player, left, top, right, bottom)
    local picked = {}
    for unit in player:Units() do
        if Eligible(unit) then
            local world = HexToWorld(ToHexFromGrid(Vector2(unit:GetX(), unit:GetY())))
            local sx, sy = WorldPositionToScreenXY(world)
            if sx >= left and sx <= right and sy >= top and sy <= bottom then
                picked[#picked + 1] = unit
            end
        end
    end
    return picked
end

-- Fallback: compare positions as they appear on the map. Odd rows sit half a
-- hex to the right, so raw grid columns don't match the box drawn on screen.
local function CollectHex(player)
    local picked = {}
    local endHexX, endHexY = UI.GetMouseOverHex()
    if not (startHexX and endHexX) then return picked end

    local width = Map.GetGridSize()
    local wraps = Map.IsWrapX()
    local function MapX(x, y) return x + (y % 2) / 2 end
    -- shortest horizontal offset from the start hex, across the map seam if needed
    local function FromStart(x, y)
        local d = MapX(x, y) - MapX(startHexX, startHexY)
        if wraps then
            if d > width / 2 then d = d - width elseif d < -width / 2 then d = d + width end
        end
        return d
    end

    local span = FromStart(endHexX, endHexY)
    local left, right = math.min(0, span) - 0.5, math.max(0, span) + 0.5
    local yMin, yMax = math.min(startHexY, endHexY), math.max(startHexY, endHexY)
    for unit in player:Units() do
        if Eligible(unit) then
            local ux, uy = unit:GetX(), unit:GetY()
            if uy >= yMin and uy <= yMax then
                local d = FromStart(ux, uy)
                if d >= left and d <= right then picked[#picked + 1] = unit end
            end
        end
    end
    return picked
end

local screenOK = nil           -- nil = untested, true = works, false = use hex box

local function BoxSelect(x1, y1, x2, y2, addToSelection)
    local left,  right  = math.min(x1, x2), math.max(x1, x2)
    local top,   bottom = math.min(y1, y2), math.max(y1, y2)
    local pid = Game.GetActivePlayer()
    local player = Players[pid]

    local picked
    if screenOK ~= false then
        local ok, result = pcall(CollectScreen, player, left, top, right, bottom)
        if ok then
            screenOK = true
            picked = result
        else
            screenOK = false
            Log("screen projection unavailable (" .. tostring(result) .. "), using hex box from now on")
        end
    end
    if not picked then picked = CollectHex(player) end
    Log("box picked " .. #picked .. " units")

    if #picked == 0 then return false end

    local s = GetState(pid)
    guard = true
    if not addToSelection then
        UI.ClearSelectionList()
        s.selected = {}
    end
    for _, unit in ipairs(picked) do
        UI.SelectUnit(unit)
        s.selected[unit:GetID()] = true
    end
    guard = false
    snap = nil
    userAction = false
    ownFrames = OWN_SELECT_FRAMES
    InstallUpdate()
    QueueRefresh(true)
    return true
end

----------------------------------------------------------------
-- Group dispatch (runs once per right-click, only with 2+ units selected)
----------------------------------------------------------------

local function DispatchMove(plot, alt, shift, ctrl)
    local pid = Game.GetActivePlayer()
    local player = Players[pid]
    local s = GetState(pid)

    if not CanIssueOrders(player) then
        Log("dispatch skipped, it is not your turn")
        return false
    end

    local px, py = plot:GetX(), plot:GetY()
    local units = {}
    for _, id in ipairs(SortedKeys(s.selected)) do
        local unit = player:GetUnitByID(id)
        -- a move order makes an aircraft rebase or strike, so they stay out
        if unit and not unit:IsDelayedDeath() and unit:GetDomainType() ~= DomainTypes.DOMAIN_AIR then
            units[#units + 1] = {
                unit = unit,
                id   = id,
                dist = Map.PlotDistance(unit:GetX(), unit:GetY(), px, py),
            }
        end
    end
    if #units == 0 then
        Log("dispatch skipped, no units in the group can be moved")
        return false
    end

    local ok, err = pcall(PlanDestinations, units, plot, true)
    if not ok then
        Log("destination planning failed (" .. tostring(err) .. "), sending everyone to the target")
        for _, e in ipairs(units) do e.dest = plot end
    end

    Log("dispatching " .. #units .. " units toward " .. px .. "," .. py)

    if DESELECT_AFTER_ORDER then
        -- The trip below keeps looking after the units, so the group itself is
        -- released now: no highlight, and nothing is re-selected when the
        -- orders have gone out.
        s.selected = {}
        snap = snap or {}
        snap.headID, snap.group = nil, false
    else
        local keep = {}
        for _, e in ipairs(units) do keep[e.id] = true end
        if s.recalled == s.selected then s.recalled = keep end
        s.selected = keep
    end

    -- Start (or extend) the trip: remember where each unit is going so it can
    -- be re-ordered on later turns if the engine drops its mission. Units from
    -- an earlier, still-running trip keep their own destinations.
    local turn = Game.GetGameTurn()
    local t = s.moveTrack
    if not t then
        t = { dest = {}, ordered = {}, tries = {}, gaveUp = {}, pos = {}, done = {}, slept = {} }
        s.moveTrack = t
    end
    t.turn = turn
    for _, e in ipairs(units) do
        local dx, dy = e.dest:GetX(), e.dest:GetY()
        t.dest[e.id]    = { x = dx, y = dy, tx = dx, ty = dy, spread = e.spread }
        t.ordered[e.id] = turn          -- just ordered, don't re-send this turn
        t.tries[e.id]   = 0
        t.gaveUp[e.id]  = nil
        t.done[e.id]    = nil
        t.slept[e.id]   = nil
        if t.waits then t.waits[e.id] = nil end
        if t.warned then t.warned[e.id] = nil end
        t.alertTurn     = nil
        t.pos[e.id]     = nil
        EnqueueOrder({ kind = "move", id = e.id, x = dx, y = dy, tx = dx, ty = dy,
                       alt = alt, shift = shift, ctrl = ctrl })
    end
    moveTrackActive = true
    QueueMoveCheck()
    QueueRefresh(true)
    return true
end

----------------------------------------------------------------
-- Input
----------------------------------------------------------------
-- True if the unit the game currently has selected belongs to our group.
-- If the player picked a different unit some way we couldn't see (a unit
-- banner, the unit panel), the group is stale and must not hijack right-click.
local function GroupMatchesEngineSelection()
    local ok, head = pcall(UI.GetHeadSelectedUnit)
    if not ok then return true end          -- can't tell, assume it matches
    if not head then return true end        -- nothing selected: the script's group still applies
    return GetState(Game.GetActivePlayer()).selected[head:GetID()] ~= nil
end

local function BoxModifierHeld()
    local ctrl, alt = UIManager:GetControl(), UIManager:GetAlt()
    if REQUIRE_BOTH then return ctrl and alt end
    return ctrl or alt
end

local function InputHandlerImpl(uiMsg, wParam)

    -- With the popup open only Escape and the side button are ours; typing and clicks go to it
    if F.IsOpen() then
        local side = uiMsg == MSG_XDOWN
                     and (SIDE_BUTTON == 0 or math.floor(wParam / 65536) == SIDE_BUTTON)
        if side or (uiMsg == MSG_KEY and wParam == 27) then
            if Controls.Picker:IsHidden() then F.Close() else Controls.Picker:SetHide(true) end
            return true
        end
        return false
    end

    -- the button-up that belongs to a press we swallowed
    if F.eat == uiMsg then
        F.eat = nil
        return true
    end
    -- over the unit panel badge, every click belongs to that button
    if F.overBadge and (uiMsg == MSG_LDOWN or uiMsg == MSG_LUP
                        or uiMsg == MSG_RDOWN or uiMsg == MSG_RUP) then
        return false
    end
    -- add mode: left-click a unit to add it; right-click, Escape or the side button cancel
    if F.adding then
        if uiMsg == MSG_LDOWN then
            if F.AddAtMouse() then
                F.eat = MSG_LUP
                return true
            end
            MarkUserAction()            -- may be a click on a unit flag
            boxing, clickTracking = false, false
            return false
        elseif uiMsg == MSG_RDOWN then
            F.Cancel()
            F.eat = MSG_RUP
            return true
        elseif uiMsg == MSG_XDOWN or (uiMsg == MSG_KEY and wParam == 27) then
            F.Cancel()
            return true
        end
    end

    -- new formation: left-drag draws the box; right-click, Escape or the side button cancel
    if F.creating then
        if uiMsg == MSG_LDOWN then
            boxing, dragging = true, false
            startX, startY = UIManager:GetMousePos()
            startHexX, startHexY = UI.GetMouseOverHex()
            return true
        elseif uiMsg == MSG_RDOWN or uiMsg == MSG_XDOWN or (uiMsg == MSG_KEY and wParam == 27) then
            if uiMsg == MSG_RDOWN then F.eat = MSG_RUP end
            boxing, dragging = false, false
            HideBox()
            F.EndCreate()
            F.Toggle()                  -- back to the panel
            return true
        end
    end

    -- Mouse. Without the modifier(s) nothing here is swallowed, so normal
    -- clicks and left-drag map panning behave exactly as before.
    if uiMsg == MSG_LDOWN then
        if BoxModifierHeld() then
            boxing, dragging = true, false
            startX, startY = UIManager:GetMousePos()
            startHexX, startHexY = UI.GetMouseOverHex()
            return true            -- swallow so the map doesn't pan
        end
        boxing = false
        MarkUserAction()
        clickTracking = CLICK_CANCELS and not UIManager:GetShift() and HasGroupSelected()
        if clickTracking then clickX, clickY = UIManager:GetMousePos() end
        return false

    elseif uiMsg == MSG_MOVE then
        if boxing then
            local x, y = UIManager:GetMousePos()
            if not dragging
               and (math.abs(x - startX) > DRAG_THRESHOLD
                    or math.abs(y - startY) > DRAG_THRESHOLD) then
                dragging = true
            end
            if dragging then DrawBox(startX, startY, x, y) end
            return true
        end
        if previewOn then
            -- one comparison per mouse move; the redraw itself waits for the next frame
            local hx, hy = UI.GetMouseOverHex()
            if hx ~= pvX or hy ~= pvY then
                pvX, pvY = hx, hy
                PreviewChanged()
            end
        end
        return false

    elseif uiMsg == MSG_LUP then
        if boxing then
            local wasDragging = dragging
            boxing, dragging = false, false
            HideBox()
            if wasDragging then
                local x, y = UIManager:GetMousePos()
                if not F.creating then
                    BoxSelect(startX, startY, x, y, UIManager:GetShift())
                elseif BoxSelect(startX, startY, x, y, false) then
                    -- an empty box leaves the mode on, so you can drag again
                    local n = F.FreeSlot()
                    F.EndCreate()
                    if n then AssignGroup(n) end
                    F.Toggle()
                end
            end
            return true
        end

        MarkUserAction()

        -- Plain click (not a drag) while a group is selected: cancel it.
        -- The click still passes through; we only clear if the group is still
        -- the logical selection, so clicking a unit keeps that new selection.
        -- (Units already sent on a trip keep travelling.)
        if clickTracking then
            clickTracking = false
            local x, y = UIManager:GetMousePos()
            if math.abs(x - clickX) <= DRAG_THRESHOLD
               and math.abs(y - clickY) <= DRAG_THRESHOLD
               and HasGroupSelected() then
                guard = true
                UI.ClearSelectionList()
                guard = false
                local s = GetState(Game.GetActivePlayer())
                s.selected = {}
                QueueRefresh(true)
            end
        end
        return false

    -- Right-click: with 2+ units in the group, send them all to the clicked
    -- hex. Right-drags (map panning) and single-unit orders pass through.
    elseif uiMsg == MSG_RDOWN then
        rDown = true
        rStartX, rStartY = UIManager:GetMousePos()
        if PREVIEW_MODE == "hold" then PreviewChanged() end
        -- With a group selected the button-up is ours (it sends the group), so the
        -- button-down is swallowed too. If the game saw the down without the up, it
        -- would stay in its hold-to-preview state and show movement paths for every
        -- unit you select afterwards.
        if HasGroupSelected() and GroupMatchesEngineSelection() then
            return true
        end
        return false

    elseif uiMsg == MSG_RUP then
        if not rDown then return false end
        rDown = false
        if PREVIEW_MODE == "hold" then PreviewChanged() end
        local x, y = UIManager:GetMousePos()
        if not RIGHT_DRAG_DISPATCHES
           and (math.abs(x - rStartX) > DRAG_THRESHOLD
                or math.abs(y - rStartY) > DRAG_THRESHOLD) then
            return false
        end
        if not HasGroupSelected() then
            -- A single unit that is part of a running group trip leaves the
            -- trip here. The click itself passes through, so the engine sends
            -- the unit to the clicked hex on its own.
            TryDetachSelected()
            if DEBUG_VERBOSE then Log("right-click passed to engine, no group selected") end
            return false
        end
        if not GroupMatchesEngineSelection() then
            Log("group dropped: the selected unit is not part of it")
            local s = GetState(Game.GetActivePlayer())
            s.selected = {}
            QueueRefresh(true)
            return false                -- let the engine move the selected unit
        end
        local hx, hy = UI.GetMouseOverHex()
        local plot = hx and Map.GetPlot(hx, hy)
        if not plot then
            Log("right-click ignored, no plot under cursor")
            return false
        end
        local handled = DispatchMove(plot, UIManager:GetAlt(), UIManager:GetShift(), UIManager:GetControl())
        if handled then ResetMoveMode(false) end   -- we ate the button-up, so end the game's move preview
        return handled

    -- Mouse side button: deselect the group. With no group selected the press
    -- passes through, so other side-button bindings still work.
    elseif uiMsg == MSG_XDOWN then
        if SIDE_BUTTON ~= 0 and math.floor(wParam / 65536) ~= SIDE_BUTTON then return false end
        return DeselectGroup()

    -- Keyboard: Ctrl+1..9 assigns, 1..9 recalls
    elseif uiMsg == MSG_KEY then
        if wParam < 16 or wParam > 18 then MarkUserAction() end   -- 16-18: Shift, Ctrl, Alt
        local n = wParam - KEY_1 + 1
        if n < 1 or n > MAX_GROUPS then return false end
        if UIManager:GetControl() then
            AssignGroup(n)
            return true
        end
        if not UIManager:GetShift() and not UIManager:GetAlt() then
            return RecallGroup(n)
        end
    end

    return false
end

-- Any error is logged and every transient flag is reset, so one failure can
-- never leave the script stuck in a half-finished state.
local function InputHandler(uiMsg, wParam, lParam)
    -- Fast path: mouse moves are by far the most frequent message
    if uiMsg == MSG_MOVE and not boxing and not previewOn then return false end

    local ok, result = pcall(InputHandlerImpl, uiMsg, wParam)
    if ok then return result end
    Log("ERROR in input handler: " .. tostring(result))
    guard, boxing, dragging, clickTracking, rDown = false, false, false, false, false
    pcall(HideBox)
    return false
end
ContextPtr:SetInputHandler(InputHandler)