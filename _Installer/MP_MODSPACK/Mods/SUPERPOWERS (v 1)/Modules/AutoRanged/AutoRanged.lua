print("RangeDisplay: file start")

if not Vector2 then
    Vector2 = function(x, y) return { x = x, y = y } end
end
if not Vector4 then
    Vector4 = function(x, y, z, w) return { x = x, y = y, z = z, w = w } end
end

local STYLE = "FireRangeBorder"
local COLOR = Vector4(1, 0.3, 0.3, 1)
local HIGHLIGHT_OWN_TILE = true    -- extra highlight on the unit's own tile (land/sea ranged)
local INCLUDE_NONCOMBAT = true     -- count workers/settlers etc. as targets
local DEBUG = false
local MAX_RANGE = 24               -- sanity clamp for range loops (real ranges are far smaller)

-- Re-check for targets after a unit has moved
local ENTER_AFTER_MOVE = true
local MOVE_SETTLE_DELAY = 3        -- frames of "no further movement" before checking
local MOVE_MAX_WAITS = 600         -- give up waiting for a "moving" unit after this many settle cycles
local ENTER_AFTER_SETUP = true     -- siege units: enter range mode once set up

-- Aircraft
local AIR_STYLE = "FireRangeBorder"
local AIR_COLOR = Vector4(1, 0, 0, 1)
local AIR_RING_ONLY = false                      -- true = only the outer ring of hexes
local AIR_TARGET_STYLE = "ValidFireTargetBorder" -- verify this style exists
local AIR_TARGET_COLOR = Vector4(1, 0.9, 0, 1)   -- yellow
local AIR_SELECT_DELAY = 2                       -- frames to wait after selection
local AIR_DIRTY_DELAY = 1                        -- frames to wait after other updates
local AIR_DIRTY_INTERVAL = 10                    -- min frames between dirty-triggered air rescans
local AUTO_AIRSTRIKE = true                      -- aircraft enter air strike mode when enemies are in range

-- Auto-order for aircraft that have used all their attacks
local AUTO_AIR_ORDER = true                     -- MASTER SWITCH. false = the script never gives aircraft any
                                                 -- order (no heal/sleep, ever). true = enable the options below.
local AIR_ORDER_DELAY = 6                        -- frames to wait after the last attack (lets combat finish)
local AIR_ORDER_MAX_RETRIES = 20                 -- retry attempts while the unit/UI is still busy
local AIR_ORDER_RETRY_DELAY = 3                  -- frames between retries
local AIR_ORDER_IF_ALREADY_SPENT = false         -- also order aircraft that are already spent when selected
local AUTO_ORDER_ON_SELECT = true                -- at the START OF THE TURN only: the aircraft the game
                                                 -- selects automatically is ordered right away if no enemy
                                                 -- is in range (heal, else sleep). Clicking an aircraft later
                                                 -- in the turn never does this.
local AUTO_ORDER_ON_SELECT_WINDOW = 20          -- frames after turn start in which a selection counts as
                                                 -- "start of turn" (~2 s at 60 fps; 0 = never on select)
local AIR_SELECT_ORDER_DELAY = 1                 -- frames to wait after selection before ordering
local AUTO_ORDER_WHEN_CLEAR = false               -- also re-check after a strike (attacks may remain) or a rebase:
                                                 -- no enemy in range -> heal, else sleep
-- First available one wins, in this order:
local AIR_ORDER_PRIORITY = { "MISSION_HEAL", "MISSION_SLEEP" }
-- If an enemy is still in range after the last attack, only these orders are allowed
-- (anything else is skipped, so the aircraft is left awake if none apply):
local AIR_ORDER_WITH_ENEMY = { MISSION_HEAL = true }

-- Engine enums: looked up defensively so a missing name disables a feature
-- instead of erroring while the file loads.
local IMT = InterfaceModeTypes or {}
local RANGE_MODE = IMT.INTERFACEMODE_RANGE_ATTACK
local SELECT_MODE = IMT.INTERFACEMODE_SELECTION
local AIR_MODE = IMT.INTERFACEMODE_AIRSTRIKE
local MODES_OK = RANGE_MODE ~= nil and SELECT_MODE ~= nil
if not MODES_OK then
    print("RangeDisplay: interface mode enums missing; land/sea range mode and auto orders are disabled")
end

local HAVE_UPDATE = ContextPtr ~= nil and ContextPtr.SetUpdate ~= nil

------------------------------------------------------------
-- State
------------------------------------------------------------
local g_weSetMode = false
local g_ownTileShown = false
local g_gameCheckBroken = false
local g_checkFails = 0              -- consecutive CanRangeStrikeAt failures

-- Air display
local g_airShown = false
local g_airWait = 0
local g_airForce = false
local g_airTryEnter = false     -- next air refresh may auto-enter air strike mode
local g_airCooldown = 0         -- frames until the next dirty-triggered rescan is allowed
local g_airPending = false      -- a dirty event arrived during the cooldown
local g_weSetAirMode = false    -- we put the game into air strike mode
local g_leavingAir = false      -- we are leaving air strike mode ourselves
local g_airID, g_airX, g_airY = nil, nil, nil   -- selected aircraft (detects rebasing)
local g_airLeft = false         -- the game just left air strike mode; decide strike vs cancel on the next refresh
local g_airRetry = 0            -- retries while the aircraft is still busy (attack animation)
local g_airStruck = false       -- a combat by the selected aircraft finished (event-based strike detection)
local g_madeID, g_madeNum = nil, nil            -- attacks made so far (strike detection by count)
local AIR_REENTER_DELAY = 4                      -- frames to wait after leaving air strike mode before deciding
local g_frame = 0                                -- frame counter (advanced by the update callback)
local g_airLeftFrame = 0                         -- frame on which air strike mode was left
local g_cancelFrame = -1000                      -- frame of the last right click / Escape

-- Start-of-turn tracking (local UI state only; never networked)
local g_turnStartFrame = -100000                 -- frame on which the local player's turn started
local g_turnStartPending = false                 -- fallback when there is no update callback: first selection only

-- Auto-order for spent aircraft
local g_orderWait = 0           -- frames until the pending order is attempted
local g_orderID = nil           -- aircraft the pending order is for
local g_orderRetries = 0
local g_orderOnSelect = false   -- pending order came from a start-of-turn selection / rebase / strike (not from spending attacks)
local g_hadID = nil             -- aircraft whose attack state we are tracking
local g_hadAttacks = false      -- that aircraft still had attacks left last time we looked
local g_orderActions = nil      -- cached action IDs, in priority order
local g_orderActionFails = 0    -- failed attempts to read the action table

-- Cached range geometry (rebuilt only when unit/position/range changes)
local g_cID, g_cX, g_cY, g_cRange = nil, nil, nil, nil
local g_scanPlots, g_nScan = {}, 0
local g_drawX, g_drawY, g_nDraw = {}, {}, 0
local g_tgtX, g_tgtY, g_nTgt = {}, {}, 0

-- What is currently drawn (to skip redundant redraws without building strings)
local g_sigID, g_sigX, g_sigY, g_sigRange = nil, nil, nil, nil
local g_sigTX, g_sigTY, g_sigN = {}, {}, 0

-- Post-move tracking (land/sea ranged units)
local g_moveWait = 0
local g_moveWaits = 0
local g_trackID, g_trackX, g_trackY = nil, nil, nil
local g_trackedSetUp = nil

------------------------------------------------------------
-- Safety wrappers: a script error must never break later events
------------------------------------------------------------
local function Safe(name, fn)
    return function(...)
        local ok, err = pcall(fn, ...)
        if not ok then print("RangeDisplay: error in " .. name .. ": " .. tostring(err)) end
    end
end

local function Run(name, fn)
    local ok, err = pcall(fn)
    if not ok then print("RangeDisplay: error in " .. name .. ": " .. tostring(err)) end
end

-- Registers an event handler only if the event exists in this build.
local function Hook(eventName, name, fn)
    local ev = Events and Events[eventName]
    if not ev or not ev.Add then
        print("RangeDisplay: event not available: " .. eventName)
        return false
    end
    local ok, err = pcall(ev.Add, Safe(name, fn))
    if not ok then
        print("RangeDisplay: could not register " .. eventName .. ": " .. tostring(err))
        return false
    end
    return true
end

local function ClearStyle(style)
    local f = Events and Events.ClearHexHighlightStyle
    if f then
        local ok, err = pcall(f, style)
        if not ok then print("RangeDisplay: ClearHexHighlightStyle failed: " .. tostring(err)) end
    end
end

------------------------------------------------------------
-- Helpers
------------------------------------------------------------
local function GetUnitRange(unit)
    local fn = unit.Range or unit.GetRange
    if not fn then return 0 end
    local ok, r = pcall(fn, unit)
    if not ok or type(r) ~= "number" or r ~= r then return 0 end
    if r < 0 then return 0 end
    if r > MAX_RANGE then return MAX_RANGE end
    return math.floor(r)
end

local function IsAirUnit(unit)
    return unit ~= nil and DomainTypes ~= nil and unit.GetDomainType ~= nil
        and unit:GetDomainType() == DomainTypes.DOMAIN_AIR
end

local function IsRangedUnit(unit)
    if not unit then return false end
    local ranged
    if unit.IsRanged then
        ranged = unit:IsRanged()
    elseif unit.GetBaseRangedCombatStrength then
        ranged = unit:GetBaseRangedCombatStrength() > 0
    else
        ranged = false
    end
    return ranged and GetUnitRange(unit) > 0
end

local function CanShowFor(unit)
    if unit.IsEmbarked and unit:IsEmbarked() then return false end
    if unit.IsOutOfAttacks and unit:IsOutOfAttacks() then return false end
    if unit.CanMove and not unit:CanMove() then return false end
    return true
end

-- Multiplayer safety: interface mode and hex highlights are local UI only.
-- The one thing that changes game state (the auto heal/sleep order) goes
-- through Game.HandleAction, the same networked path the unit panel buttons use,
-- so every machine receives and applies it identically. We only ever act on the
-- local player's own units during their own turn. All timing (frame counters,
-- the start-of-turn window) is purely local and never influences what other
-- machines see; only the resulting HandleAction is sent over the network.
local function IsLocalOwnedUnit(unit)
    if unit == nil then return false end
    local pid = Game.GetActivePlayer()
    return pid ~= nil and pid >= 0 and unit:GetOwner() == pid
end

local function IsMyTurn()
    local pid = Game.GetActivePlayer()
    if pid == nil or pid < 0 then return false end
    local player = Players[pid]
    return player ~= nil and player:IsTurnActive()
end

local function IsSetUp(unit)
    return unit.IsSetUpForRangedAttack ~= nil and unit:IsSetUpForRangedAttack() and true or false
end

local function IsSpent(unit)
    return unit.IsOutOfAttacks ~= nil and unit:IsOutOfAttacks() and true or false
end

-- Cheap pre-filter: a tile with no units and no city cannot hold a target,
-- so skip the expensive game-side checks for it.
local function MayHaveTarget(plot)
    return plot:GetNumUnits() > 0 or plot:IsCity()
end

-- True only shortly after the local player's turn started, i.e. for the unit the
-- game selects automatically. A click later in the turn is outside the window.
local function InTurnStartWindow()
    if AUTO_ORDER_ON_SELECT_WINDOW <= 0 then return false end
    if HAVE_UPDATE then
        return (g_frame - g_turnStartFrame) <= AUTO_ORDER_ON_SELECT_WINDOW
    end
    -- No frame counter available: only the first selection after turn start counts.
    if g_turnStartPending then
        g_turnStartPending = false
        return true
    end
    return false
end

------------------------------------------------------------
-- Target detection
------------------------------------------------------------

-- Asks the game whether the unit can range-strike the tile.
-- Returns true/false, or nil if the check is unavailable (caller uses the fallback).
-- A single failure no longer disables the check for the rest of the session;
-- only three failures in a row do.
local function GameCanStrike(unit, px, py)
    if not unit.CanRangeStrikeAt or g_gameCheckBroken then return nil end
    local ok, res = pcall(unit.CanRangeStrikeAt, unit, px, py, true, INCLUDE_NONCOMBAT)
    if ok then
        g_checkFails = 0
        return res and true or false
    end
    g_checkFails = g_checkFails + 1
    if g_checkFails >= 3 then
        g_gameCheckBroken = true
        print("RangeDisplay: CanRangeStrikeAt keeps failing, using fallback: " .. tostring(res))
    end
    return nil
end

local function TileHasTarget(unit, plot)
    local px, py = plot:GetX(), plot:GetY()

    -- Preferred: the game's own check
    local r = GameCanStrike(unit, px, py)
    if r ~= nil then return r end

    -- Fallback: visible enemy unit or enemy city
    if plot.IsVisibleEnemyUnit and plot:IsVisibleEnemyUnit(unit:GetOwner()) then
        return true
    end
    if plot.IsEnemyCity and plot:IsEnemyCity(unit) then
        return true
    end
    return false
end

-- Land/sea ranged units (small range, early exit on the first target)
local function HasTargetInRange(unit)
    local x, y, range = unit:GetX(), unit:GetY(), GetUnitRange(unit)
    if range <= 0 then return false end
    local team = Game.GetActiveTeam()

    for dx = -range, range do
        for dy = -range, range do
            local plot = Map.PlotXYWithRangeCheck(x, y, dx, dy, range)
            if plot and not (plot:GetX() == x and plot:GetY() == y) then
                if MayHaveTarget(plot) and plot:IsVisible(team, false) and TileHasTarget(unit, plot) then
                    return true
                end
            end
        end
    end
    return false
end

------------------------------------------------------------
-- Aircraft: cached geometry + target scan
------------------------------------------------------------
local function BuildAirCache(unit, x, y, range)
    g_cID, g_cX, g_cY, g_cRange = unit:GetID(), x, y, range
    g_nScan, g_nDraw = 0, 0
    local seen = {}

    for dx = -range, range do
        for dy = -range, range do
            local plot = Map.PlotXYWithRangeCheck(x, y, dx, dy, range)
            if plot then
                local px, py = plot:GetX(), plot:GetY()
                local key = px + py * 4096
                if not seen[key] then
                    seen[key] = true
                    if (not AIR_RING_ONLY) or Map.PlotDistance(x, y, px, py) == range then
                        g_nDraw = g_nDraw + 1
                        g_drawX[g_nDraw] = px
                        g_drawY[g_nDraw] = py
                    end
                    if not (px == x and py == y) then
                        g_nScan = g_nScan + 1
                        g_scanPlots[g_nScan] = plot
                    end
                end
            end
        end
    end
end

-- Fills g_tgtX/g_tgtY/g_nTgt. One pass over cached plots; no allocations.
local function ScanAirTargets(unit)
    local x, y, range = unit:GetX(), unit:GetY(), GetUnitRange(unit)
    g_nTgt = 0
    if range <= 0 then
        g_nScan, g_nDraw = 0, 0
        g_cID = nil
        return
    end

    if g_cID ~= unit:GetID() or g_cX ~= x or g_cY ~= y or g_cRange ~= range then
        BuildAirCache(unit, x, y, range)
    end

    local team = Game.GetActiveTeam()
    for i = 1, g_nScan do
        local plot = g_scanPlots[i]
        if MayHaveTarget(plot) and plot:IsVisible(team, false) and TileHasTarget(unit, plot) then
            g_nTgt = g_nTgt + 1
            g_tgtX[g_nTgt] = plot:GetX()
            g_tgtY[g_nTgt] = plot:GetY()
        end
    end
end

local function ClearAirRange(force)
    if g_airShown or force then
        g_airShown = false
        ClearStyle(AIR_STYLE)
        if AIR_TARGET_STYLE ~= AIR_STYLE then
            ClearStyle(AIR_TARGET_STYLE)
        end
    end
end

local function AirSigMatches(unit)
    if g_sigID ~= unit:GetID() or g_sigX ~= unit:GetX() or g_sigY ~= unit:GetY()
       or g_sigRange ~= g_cRange or g_sigN ~= g_nTgt then
        return false
    end
    for i = 1, g_nTgt do
        if g_sigTX[i] ~= g_tgtX[i] or g_sigTY[i] ~= g_tgtY[i] then return false end
    end
    return true
end

local function SaveAirSig(unit)
    g_sigID, g_sigX, g_sigY, g_sigRange, g_sigN = unit:GetID(), unit:GetX(), unit:GetY(), g_cRange, g_nTgt
    for i = 1, g_nTgt do
        g_sigTX[i] = g_tgtX[i]
        g_sigTY[i] = g_tgtY[i]
    end
end

-- Run inside one pcall (instead of one pcall per tile)
local function HighlightAll()
    local highlight = Events.SerialEventHexHighlight
    for i = 1, g_nDraw do
        highlight(ToHexFromGrid(Vector2(g_drawX[i], g_drawY[i])), true, AIR_COLOR, AIR_STYLE)
    end
    for i = 1, g_nTgt do
        highlight(ToHexFromGrid(Vector2(g_tgtX[i], g_tgtY[i])), true, AIR_TARGET_COLOR, AIR_TARGET_STYLE)
    end
end

local function DrawAirRange(unit, force)
    if g_nDraw == 0 then ClearAirRange(true) return end
    if not force and g_airShown and AirSigMatches(unit) then return end

    ClearAirRange(true)
    SaveAirSig(unit)
    g_airShown = true  -- set before drawing so a partial draw can still be cleared
    local ok, err = pcall(HighlightAll)
    if not ok then
        print("RangeDisplay: air highlight failed: " .. tostring(err))
    elseif DEBUG then
        print("RangeDisplay: air range drawn, targets = " .. g_nTgt)
    end
end

------------------------------------------------------------
-- Air strike mode (aircraft)
------------------------------------------------------------
local function LeaveAirMode()
    if g_weSetAirMode then
        g_weSetAirMode = false
        if AIR_MODE and SELECT_MODE and UI.GetInterfaceMode() == AIR_MODE then
            g_leavingAir = true   -- the mode-changed handler must not react to this
            local ok, err = pcall(UI.SetInterfaceMode, SELECT_MODE)
            g_leavingAir = false  -- always restored, even if the call failed
            if not ok then print("RangeDisplay: leaving air mode failed: " .. tostring(err)) end
        end
    end
end

local function CanAutoEnterAir(unit)
    if not AUTO_AIRSTRIKE or not AIR_MODE or not SELECT_MODE then return false end
    if not IsLocalOwnedUnit(unit) or not IsMyTurn() then return false end
    if UI.GetInterfaceMode() ~= SELECT_MODE then return false end   -- don't hijack other modes
    if not IsRangedUnit(unit) then return false end
    if unit.IsOutOfAttacks and unit:IsOutOfAttacks() then return false end
    if unit.CanAirAttack and not unit:CanAirAttack() then return false end
    return true
end

local function EnterAirMode()
    -- Remove our own circle first, so we don't wipe the game's highlights afterwards
    ClearAirRange(true)
    local ok, err = pcall(UI.SetInterfaceMode, AIR_MODE)
    if not ok then
        print("RangeDisplay: air SetInterfaceMode failed: " .. tostring(err))
        return false
    end
    g_weSetAirMode = true
    if DEBUG then print("RangeDisplay: entered air strike mode") end
    return true
end

-- Records the aircraft's attack count as the baseline for detecting a strike.
local function MadeAttacks(unit)
    local getter = unit.GetMadeAttackNum or unit.GetNumAttacksMade or unit.GetAttacksMade
    if getter then
        local ok, n = pcall(getter, unit)
        if ok and type(n) == "number" then return n end
    end
    return nil
end

local function NoteAttackBaseline(unit)
    local n = MadeAttacks(unit)
    if n ~= nil then g_madeID, g_madeNum = unit:GetID(), n end
end

-- True if the aircraft struck since the last baseline (attack count went up, or
-- a combat-finished event fired for it). A plain cancel (right click) is neither.
local function ConsumeStrike(unit)
    local struck = g_airStruck
    g_airStruck = false
    local n = MadeAttacks(unit)
    if n ~= nil then
        if g_madeID == unit:GetID() and g_madeNum ~= nil and n > g_madeNum then struck = true end
        g_madeID, g_madeNum = unit:GetID(), n
    end
    return struck
end

local function ProcessAirRefresh()
    local force, tryEnter, left = g_airForce, g_airTryEnter, g_airLeft
    g_airForce, g_airTryEnter, g_airLeft = false, false, false
    if HAVE_UPDATE then g_airCooldown = AIR_DIRTY_INTERVAL end

    local unit = UI.GetHeadSelectedUnit()
    if not (IsAirUnit(unit) and IsLocalOwnedUnit(unit)) then
        ClearAirRange(false)
        return
    end

    -- Too early to judge a just-left air strike mode (an unrelated refresh got here first):
    -- keep the flag and come back when the settle delay is over.
    if HAVE_UPDATE and left then
        local elapsed = g_frame - g_airLeftFrame
        if elapsed < AIR_REENTER_DELAY then
            g_airForce, g_airTryEnter, g_airLeft = force, tryEnter, true
            local remaining = AIR_REENTER_DELAY - elapsed
            if g_airWait < remaining then g_airWait = remaining end
            return
        end
    end

    -- Attack animation still running: decide a little later, otherwise the
    -- unit can't be re-entered into air strike mode yet.
    if HAVE_UPDATE and (tryEnter or left) and g_airRetry < AIR_ORDER_MAX_RETRIES
       and unit.IsBusy and unit:IsBusy() then
        g_airRetry = g_airRetry + 1
        g_airForce, g_airTryEnter, g_airLeft = force, tryEnter, left
        if g_airWait < 3 then g_airWait = 3 end
        return
    end
    g_airRetry = 0

    if left then
        -- We left air strike mode. Stay in strike mode (while attacks remain and targets are
        -- in range) unless the player cancelled: a right click / Escape around the moment the
        -- mode was left. A detected strike (attack count / combat event) always counts.
        local struck = ConsumeStrike(unit)
        local cancelled = g_cancelFrame >= g_airLeftFrame - 3
        if struck or not cancelled then tryEnter = true end
        if DEBUG then
            print("RangeDisplay: left air mode, struck=" .. tostring(struck)
                .. ", cancelled=" .. tostring(cancelled) .. ", reenter=" .. tostring(tryEnter))
        end
    elseif not (AIR_MODE and UI.GetInterfaceMode() == AIR_MODE) then
        NoteAttackBaseline(unit)
    end

    -- The game is already drawing its own air strike display; don't draw over it.
    if AIR_MODE and UI.GetInterfaceMode() == AIR_MODE then return end

    ScanAirTargets(unit)  -- single scan, shared by the auto-enter check and the circle

    if tryEnter and g_nTgt > 0 and CanAutoEnterAir(unit) and EnterAirMode() then
        return
    end
    DrawAirRange(unit, force)
end

------------------------------------------------------------
-- Auto-order for aircraft that have used all their attacks
-- (heal > sleep, whichever the game says is available)
------------------------------------------------------------

-- Look up the game's action IDs once. Using the game's own action list means
-- availability checks and the command itself match the unit panel buttons.
-- A failed lookup is not cached forever: it is retried a few times.
local function GetOrderActions()
    if g_orderActions then return g_orderActions end
    local result = {}

    local idByName = {}
    local ok, err = pcall(function()
        -- GameInfoActions is an indexed table (as in the base UnitPanel), not an
        -- iterator; the action ID is the index itself.
        for i = 0, #GameInfoActions - 1 do
            local row = GameInfoActions[i]
            if row then
                local name = row.MissionType
                if name and not idByName[name] then idByName[name] = i end
                if row.Type and not idByName[row.Type] then idByName[row.Type] = i end
            end
        end
    end)
    if not ok then
        g_orderActionFails = g_orderActionFails + 1
        print("RangeDisplay: could not read GameInfoActions: " .. tostring(err))
        if g_orderActionFails >= 3 then g_orderActions = result end  -- stop retrying
        return result
    end

    for _, name in ipairs(AIR_ORDER_PRIORITY) do
        local id = idByName[name]
        if id ~= nil then
            result[#result + 1] = { id = id, name = name }
        elseif DEBUG then
            print("RangeDisplay: no game action found for " .. name)
        end
    end
    g_orderActions = result
    return result
end

local function ClearOrder()
    g_orderWait = 0
    g_orderID = nil
    g_orderRetries = 0
    g_orderOnSelect = false
end

local function QueueOrderRetry(id)
    if g_orderRetries >= AIR_ORDER_MAX_RETRIES then
        if DEBUG then print("RangeDisplay: gave up waiting to order aircraft") end
        g_orderOnSelect = false
        return
    end
    g_orderRetries = g_orderRetries + 1
    g_orderID = id
    g_orderWait = AIR_ORDER_RETRY_DELAY
end

-- Is any visible enemy unit/city within the aircraft's range? Early exit, runs
-- once per order. Doesn't use the cached scan, and doesn't rely only on the
-- game's CanRangeStrikeAt, since that may report false for a unit that is out
-- of attacks; the visible-enemy fallback covers that.
local function EnemyInRange(unit)
    local x, y, range = unit:GetX(), unit:GetY(), GetUnitRange(unit)
    if range <= 0 then return false end
    local team, owner = Game.GetActiveTeam(), unit:GetOwner()

    for dx = -range, range do
        for dy = -range, range do
            local plot = Map.PlotXYWithRangeCheck(x, y, dx, dy, range)
            if plot and not (plot:GetX() == x and plot:GetY() == y)
               and MayHaveTarget(plot) and plot:IsVisible(team, false) then
                if GameCanStrike(unit, plot:GetX(), plot:GetY()) then return true end
                if plot.IsVisibleEnemyUnit and plot:IsVisibleEnemyUnit(owner) then return true end
                if plot.IsEnemyCity and plot:IsEnemyCity(unit) then return true end
            end
        end
    end
    return false
end

local function ProcessAirOrder()
    local id = g_orderID
    g_orderID = nil
    if id == nil then return end
    if not AUTO_AIR_ORDER or not MODES_OK then return end   -- master switch: never issue an order

    -- Re-validate everything: this runs a few frames after the trigger.
    if not IsMyTurn() then return end
    local unit = UI.GetHeadSelectedUnit()
    if not unit or unit:GetID() ~= id then return end
    if not IsAirUnit(unit) or not IsLocalOwnedUnit(unit) then return end
    local spent = IsSpent(unit)
    if not spent and not g_orderOnSelect then return end

    -- Game.HandleAction applies to the whole selection; only act on a lone unit.
    if UI.GetNumSelectedUnits and UI.GetNumSelectedUnits() > 1 then return end

    -- Only act if the unit is idle (not already healing/sleeping/alert/fortified).
    if unit.GetActivityType and ActivityTypes
       and unit:GetActivityType() ~= ActivityTypes.ACTIVITY_AWAKE then
        return
    end

    -- Still animating combat, or the game hasn't dropped out of air strike mode yet: try again shortly.
    if unit.IsBusy and unit:IsBusy() then QueueOrderRetry(id) return end
    local mode = UI.GetInterfaceMode()
    if AIR_MODE and mode == AIR_MODE then QueueOrderRetry(id) return end
    if mode ~= SELECT_MODE then return end   -- the player is doing something else; leave them alone

    local enemyNear = EnemyInRange(unit)
    if DEBUG then print("RangeDisplay: enemy in range = " .. tostring(enemyNear) .. ", spent = " .. tostring(spent)) end

    -- Selected with attacks left and a target in range: leave it for the player.
    if enemyNear and not spent then return end

    for _, action in ipairs(GetOrderActions()) do
        local allowed = (not enemyNear) or AIR_ORDER_WITH_ENEMY[action.name]
        local okCan, can = false, false
        if allowed then okCan, can = pcall(Game.CanHandleAction, action.id) end
        if okCan and can then
            ClearAirRange(true)   -- circle is meaningless for a spent unit
            local ok, err = pcall(Game.HandleAction, action.id)
            if ok then
                if DEBUG then print("RangeDisplay: aircraft ordered: " .. action.name) end
            else
                print("RangeDisplay: HandleAction failed: " .. tostring(err))
            end
            return
        end
    end
    if DEBUG then print("RangeDisplay: no heal/sleep action available") end
end

local function ScheduleAirOrder(unit, onSelect, delay)
    if not AUTO_AIR_ORDER then return end   -- master switch
    g_orderID = unit:GetID()
    g_orderRetries = 0
    g_orderOnSelect = onSelect and true or false
    if HAVE_UPDATE then
        g_orderWait = delay or AIR_ORDER_DELAY
    else
        Run("air order", ProcessAirOrder)
    end
end

-- Called from the (frequent) unit-dirty event: only a few cheap getters.
-- Fires the order once, on the transition "had attacks left" -> "out of attacks".
local function CheckAirSpent(unit)
    local id = unit:GetID()
    local spent = IsSpent(unit)

    if id ~= g_hadID then
        -- First look at this aircraft since it was selected.
        g_hadID = id
        g_hadAttacks = (not spent) or AIR_ORDER_IF_ALREADY_SPENT
        if not g_hadAttacks then return end
    end

    if not spent then
        g_hadAttacks = true
    elseif g_hadAttacks then
        g_hadAttacks = false
        if IsMyTurn() then ScheduleAirOrder(unit) end
    end
end

------------------------------------------------------------
-- Own tile highlight (land/sea ranged mode)
------------------------------------------------------------
local function ClearOwnTile()
    if g_ownTileShown then
        g_ownTileShown = false
        ClearStyle(STYLE)
    end
end

local function ShowOwnTile(unit)
    if not HIGHLIGHT_OWN_TILE then return end
    -- Everything (including ToHexFromGrid) runs inside the pcall.
    local ok, err = pcall(function()
        local hex = ToHexFromGrid(Vector2(unit:GetX(), unit:GetY()))
        Events.SerialEventHexHighlight(hex, true, COLOR, STYLE)
    end)
    if ok then
        g_ownTileShown = true
    else
        print("RangeDisplay: own tile highlight failed: " .. tostring(err))
    end
end

------------------------------------------------------------
-- Ranged attack mode (land/sea)
------------------------------------------------------------
local function EnterRangeMode(unit)
    local ok, err = pcall(UI.SetInterfaceMode, RANGE_MODE)
    if not ok then
        print("RangeDisplay: SetInterfaceMode failed: " .. tostring(err))
        return
    end
    g_weSetMode = true
    ShowOwnTile(unit)
    if DEBUG then print("RangeDisplay: entered range mode") end
end

local function LeaveRangeMode()
    ClearOwnTile()
    if g_weSetMode then
        g_weSetMode = false
        if MODES_OK and UI.GetInterfaceMode() == RANGE_MODE then
            local ok, err = pcall(UI.SetInterfaceMode, SELECT_MODE)
            if not ok then print("RangeDisplay: leaving range mode failed: " .. tostring(err)) end
        end
    end
end

-- Shared by "just selected" and "just moved". Returns true if range mode was entered.
local function TryEnterRangeMode(unit)
    if not MODES_OK then return false end
    if not unit or not IsLocalOwnedUnit(unit) then return false end
    if IsAirUnit(unit) then return false end
    if not IsMyTurn() then return false end
    if not IsRangedUnit(unit) or not CanShowFor(unit) then return false end
    if HasTargetInRange(unit) then
        EnterRangeMode(unit)
        return true
    elseif DEBUG then
        print("RangeDisplay: no target in range, staying in normal mode")
    end
    return false
end

------------------------------------------------------------
-- Deferred work (one cheap per-frame update; does nothing when idle)
------------------------------------------------------------
local function ProcessMoveCheck()
    local unit = UI.GetHeadSelectedUnit()
    if not unit or IsAirUnit(unit) or not IsLocalOwnedUnit(unit) then return end

    -- Still travelling along a multi-turn/multi-tile path? Wait for it to finish
    -- (bounded, so a unit that reports "moving" forever cannot keep this alive).
    if unit.IsMoving and unit:IsMoving() then
        g_moveWaits = g_moveWaits + 1
        if g_moveWaits <= MOVE_MAX_WAITS then
            g_moveWait = MOVE_SETTLE_DELAY
        end
        return
    end
    g_moveWaits = 0

    -- Don't hijack other modes (build, move-to, ranged mode we already set, etc.)
    if UI.GetInterfaceMode() ~= SELECT_MODE then return end

    g_trackID, g_trackX, g_trackY = unit:GetID(), unit:GetX(), unit:GetY()
    TryEnterRangeMode(unit)
end

local function RequestAirRefresh(force, delay, tryEnter)
    if force then g_airForce = true end
    if tryEnter then g_airTryEnter = true end
    if HAVE_UPDATE then
        if g_airWait < delay then g_airWait = delay end
    else
        Run("air refresh", ProcessAirRefresh)
    end
end

-- Debounced: every new position pushes the check back, so it runs once after movement stops.
local function RequestMoveCheck()
    if HAVE_UPDATE then
        g_moveWaits = 0
        g_moveWait = MOVE_SETTLE_DELAY
    else
        Run("move check", ProcessMoveCheck)
    end
end

if HAVE_UPDATE then
    local ok, err = pcall(ContextPtr.SetUpdate, ContextPtr, function()
        g_frame = g_frame + 1

        -- Idle fast path: nothing pending, nothing to do.
        if g_airCooldown == 0 and g_airWait == 0 and g_moveWait == 0 and g_orderWait == 0 then
            return
        end

        if g_airCooldown > 0 then
            g_airCooldown = g_airCooldown - 1
            -- trailing refresh for dirty events that arrived during the cooldown
            if g_airCooldown == 0 and g_airPending then
                g_airPending = false
                if g_airWait < AIR_DIRTY_DELAY then g_airWait = AIR_DIRTY_DELAY end
            end
        end
        if g_airWait > 0 then
            g_airWait = g_airWait - 1
            if g_airWait == 0 then Run("air refresh", ProcessAirRefresh) end
        end
        if g_moveWait > 0 then
            g_moveWait = g_moveWait - 1
            if g_moveWait == 0 then Run("move check", ProcessMoveCheck) end
        end
        if g_orderWait > 0 then
            g_orderWait = g_orderWait - 1
            if g_orderWait == 0 then Run("air order", ProcessAirOrder) end
        end
    end)
    if not ok then
        print("RangeDisplay: SetUpdate failed: " .. tostring(err))
        HAVE_UPDATE = false   -- fall back to the immediate (non-deferred) code paths
    end
end

------------------------------------------------------------
-- Reset (selection change, end of turn, active player change)
------------------------------------------------------------
-- Note: a pending aircraft order is deliberately NOT cleared here. The game may
-- re-fire selection events right after an attack, and ProcessAirOrder re-validates
-- the selected unit anyway. It is cleared on turn end / active player change.
local function ResetPending()
    g_airWait = 0
    g_airForce = false
    g_airTryEnter = false
    g_airCooldown = 0
    g_airPending = false
    g_airLeft = false
    g_airRetry = 0
    g_airStruck = false
    g_madeID, g_madeNum = nil, nil
    g_airID, g_airX, g_airY = nil, nil, nil
    g_moveWait = 0
    g_moveWaits = 0
    g_trackID, g_trackX, g_trackY = nil, nil, nil
    g_trackedSetUp = nil
end

-- force = true also wipes the highlight styles even if we don't think we drew them
-- (turn end / player change). A plain selection change only clears what we drew,
-- so the game's own highlights that share a style name are left alone.
local function ResetAll(force)
    ResetPending()
    ClearAirRange(force and true or false)
    LeaveAirMode()
    LeaveRangeMode()
end

local function ResetEverything()
    ClearOrder()
    g_hadID, g_hadAttacks = nil, false
    g_turnStartFrame = -100000     -- no start-of-turn window until the next turn starts
    g_turnStartPending = false
    ResetAll(true)
end

------------------------------------------------------------
-- Events
------------------------------------------------------------
Hook("UnitSelectionChanged", "selection", function(playerID, unitID, i, j, k, isSelected)
    ResetAll(false)
    g_hadID = nil   -- re-evaluate the aircraft's attack state on the next dirty event
    if not isSelected then return end
    if playerID ~= Game.GetActivePlayer() then return end

    local player = Players[playerID]
    if not player then return end
    local unit = player:GetUnitByID(unitID)
    if not unit then return end

    g_trackID, g_trackX, g_trackY = unit:GetID(), unit:GetX(), unit:GetY()
    g_trackedSetUp = IsSetUp(unit)

    -- Aircraft: red circle normally; auto air strike mode if an enemy is in range
    if IsAirUnit(unit) then
        g_airID, g_airX, g_airY = g_trackID, g_trackX, g_trackY
        if AUTO_AIR_ORDER then
            g_hadID = unit:GetID()
            g_hadAttacks = (not IsSpent(unit)) or AIR_ORDER_IF_ALREADY_SPENT
            if g_hadAttacks and IsSpent(unit) then CheckAirSpent(unit) end
        end
        -- Only at the start of the turn (the game's automatic selection): if nothing is in
        -- range, heal/sleep right away. Clicking an aircraft later in the turn never does this.
        if AUTO_AIR_ORDER and AUTO_ORDER_ON_SELECT and IsMyTurn() and InTurnStartWindow() then
            ScheduleAirOrder(unit, true, AIR_SELECT_ORDER_DELAY)
        end
        RequestAirRefresh(true, AIR_SELECT_DELAY, true)
        return
    end

    TryEnterRangeMode(unit)
end)

-- Keep the aircraft display in sync (rebase, enemy moves into/out of range),
-- and detect when a selected ranged unit has changed tile. This event fires
-- often, so everything before the actual work is a few cheap number compares.
Hook("SerialEventUnitInfoDirty", "unit dirty", function()
    local unit = UI.GetHeadSelectedUnit()
    if unit == nil then
        -- Nothing selected any more (unit died / was deselected): don't leave a circle behind.
        if g_airShown then ClearAirRange(false) end
        return
    end

    if IsAirUnit(unit) then
        if not IsLocalOwnedUnit(unit) then
            if g_airShown then ClearAirRange(false) end
            return
        end

        if AUTO_AIR_ORDER then CheckAirSpent(unit) end

        local id, x, y = unit:GetID(), unit:GetX(), unit:GetY()
        if id ~= g_airID or x ~= g_airX or y ~= g_airY then
            -- Rebased: rescan right away and allow auto-entering air strike mode again
            g_airID, g_airX, g_airY = id, x, y
            RequestAirRefresh(true, AIR_DIRTY_DELAY, true)
            if AUTO_AIR_ORDER and AUTO_ORDER_WHEN_CLEAR and IsMyTurn() then
                ScheduleAirOrder(unit, true, AIR_ORDER_DELAY)
            end
        elseif g_airCooldown > 0 then
            g_airPending = true        -- throttled; flushed when the cooldown ends
        else
            RequestAirRefresh(false, AIR_DIRTY_DELAY, false)
        end
        return
    elseif g_airShown then
        ClearAirRange(false)
    end

    if not ENTER_AFTER_MOVE or not IsLocalOwnedUnit(unit) then return end

    -- Cheap gate: a few getters, no map scan unless the unit actually changed tile.
    local id, x, y = unit:GetID(), unit:GetX(), unit:GetY()
    if id ~= g_trackID or x ~= g_trackX or y ~= g_trackY then
        g_trackID, g_trackX, g_trackY = id, x, y
        if IsRangedUnit(unit) then
            RequestMoveCheck()
        end
    end

    -- Siege set-up: react only when the state flips from not set up to set up.
    if ENTER_AFTER_SETUP and unit.IsSetUpForRangedAttack then
        local setUp = IsSetUp(unit)
        if setUp ~= g_trackedSetUp then
            g_trackedSetUp = setUp
            if setUp and IsRangedUnit(unit) then
                RequestMoveCheck()
            end
        end
    end
end)

-- Fires when a unit's queued movement changes/finishes; makes the post-move
-- check snappier. Guarded because not every build exposes this event.
if ENTER_AFTER_MOVE and Events and Events.UnitMoveQueueChanged then
    Hook("UnitMoveQueueChanged", "move queue", function(playerID, unitID, hasRemainingMoves)
        if hasRemainingMoves then return end
        if playerID ~= Game.GetActivePlayer() then return end
        local sel = UI.GetHeadSelectedUnit()
        if sel and sel:GetID() == unitID and IsRangedUnit(sel) and not IsAirUnit(sel) then
            RequestMoveCheck()
        end
    end)
end

Hook("InterfaceModeChanged", "mode changed", function(oldMode, newMode)
    if newMode ~= RANGE_MODE then
        ClearOwnTile()
        g_weSetMode = false
    end

    -- Left air strike mode (right click / cancel / attack done): bring the red circle back.
    if AIR_MODE and oldMode == AIR_MODE and newMode ~= AIR_MODE and not g_leavingAir then
        g_weSetAirMode = false
        local sel = UI.GetHeadSelectedUnit()
        if IsAirUnit(sel) then
            -- Strike or cancel? Decided in ProcessAirRefresh once the attack has settled:
            -- a strike re-enters air strike mode if attacks remain and targets are in range,
            -- a cancel does not (so cancel sticks).
            g_airLeft = true
            g_airLeftFrame = g_frame
            RequestAirRefresh(true, AIR_REENTER_DELAY, false)
            -- After a strike the plane may still have attacks left; if nothing is in range now, heal/sleep.
            if AUTO_AIR_ORDER and AUTO_ORDER_WHEN_CLEAR and IsLocalOwnedUnit(sel) and IsMyTurn() then
                ScheduleAirOrder(sel, true, AIR_ORDER_DELAY)
            end
        end
    end
end)

-- Passive input watcher: only notes WHEN the player right-clicked or pressed Escape
-- (so a cancelled air strike stays cancelled). It never consumes input.
-- Wrapped so an unexpected argument can never throw into the engine's input path.
if ContextPtr ~= nil and ContextPtr.SetInputHandler ~= nil and MouseEvents ~= nil then
    local ok, err = pcall(ContextPtr.SetInputHandler, ContextPtr, function(uiMsg, wParam)
        local hit = false
        if uiMsg == MouseEvents.RButtonDown or uiMsg == MouseEvents.RButtonUp then
            hit = true
        elseif KeyEvents ~= nil and Keys ~= nil and uiMsg == KeyEvents.KeyDown and wParam == Keys.VK_ESCAPE then
            hit = true
        end
        if hit then g_cancelFrame = g_frame end
        return false
    end)
    if not ok then print("RangeDisplay: SetInputHandler failed: " .. tostring(err)) end
end

-- Second way to detect that the selected aircraft actually struck (in case the
-- attack-count getter isn't available). Guarded: not every build exposes it.
Hook("EndCombatSim", "combat end", function(attackerPlayerID, attackerUnitID)
    if attackerPlayerID == Game.GetActivePlayer() and g_airID ~= nil and attackerUnitID == g_airID then
        g_airStruck = true
    end
end)

-- Remember when the local player's turn started, so only the unit the game selects
-- automatically at that moment can be ordered on selection. Local UI state only.
local function MarkTurnStart()
    ClearOrder()                   -- drop anything left over from before the new turn
    g_turnStartFrame = g_frame
    g_turnStartPending = true
end
Hook("ActivePlayerTurnStart", "turn start", MarkTurnStart)

-- Don't leave stale modes/highlights/pending orders behind when the turn ends or
-- the active player changes (hotseat). Guarded because not every build exposes these.
Hook("ActivePlayerTurnEnd", "turn end", ResetEverything)
Hook("GameplaySetActivePlayer", "active player", ResetEverything)

print("RangeDisplay: file loaded")