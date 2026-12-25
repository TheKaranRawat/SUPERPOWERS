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

-- Re-check for targets after a unit has moved
local ENTER_AFTER_MOVE = true
local MOVE_SETTLE_DELAY = 3        -- frames of "no further movement" before checking
local ENTER_AFTER_SETUP = true     -- siege units: enter range mode once set up

-- Aircraft
local AIR_STYLE = "FireRangeBorder"
local AIR_COLOR = Vector4(1, 0, 0, 0.6)
local AIR_RING_ONLY = false                      -- true = only the outer ring of hexes
local AIR_TARGET_STYLE = "ValidFireTargetBorder" -- verify this style exists
local AIR_TARGET_COLOR = Vector4(1, 0.9, 0, 1)   -- yellow
local AIR_SELECT_DELAY = 2                       -- frames to wait after selection
local AIR_DIRTY_DELAY = 1                        -- frames to wait after other updates
local AIR_DIRTY_INTERVAL = 10                    -- min frames between dirty-triggered air rescans

-- Auto-order for aircraft that have used all their attacks
local AUTO_AIR_ORDER = true                     -- MASTER SWITCH. false = the script never gives aircraft any
                                                 -- order (no heal/sleep, ever). true = enable the options below.
local AIR_ORDER_DELAY = 6                        -- frames to wait after the last attack (lets combat finish)
local AIR_ORDER_MAX_RETRIES = 60                 -- retry attempts while the unit/UI is still busy
local AIR_ORDER_RETRY_DELAY = 3                  -- frames between retries
local AIR_ORDER_IF_ALREADY_SPENT = false         -- also order aircraft that are already spent when selected
local AUTO_ORDER_ON_SELECT = true                -- at the START OF THE TURN only: the aircraft the game
                                                 -- selects automatically is ordered right away if no enemy
                                                 -- is in range (heal, else sleep). Clicking an aircraft later
                                                 -- in the turn never does this.
local AUTO_ORDER_ON_SELECT_WINDOW = 20          -- frames after turn start in which a selection counts as
                                                 -- "start of turn" (~2 s at 60 fps; 0 = never on select)
local AIR_SELECT_ORDER_DELAY = 1                 -- frames to wait after selection before ordering
local SLEEP_AFTER_REBASE = true                  -- after a rebase: no enemy in range -> sleep
-- First available one wins, in this order:
local AIR_ORDER_PRIORITY = { "MISSION_HEAL", "MISSION_SLEEP" }
-- If an enemy is still in range after the last attack, only these orders are allowed
-- (anything else is skipped, so the aircraft is left awake if none apply):
local AIR_ORDER_WITH_ENEMY = { MISSION_HEAL = true }

local RANGE_MODE = InterfaceModeTypes.INTERFACEMODE_RANGE_ATTACK
local SELECT_MODE = InterfaceModeTypes.INTERFACEMODE_SELECTION
local AIR_MODE = InterfaceModeTypes.INTERFACEMODE_AIRSTRIKE
local REBASE_MODE = InterfaceModeTypes.INTERFACEMODE_REBASE
local SWEEP_MODE = InterfaceModeTypes.INTERFACEMODE_AIR_SWEEP

local HAVE_UPDATE = ContextPtr ~= nil and ContextPtr.SetUpdate ~= nil

------------------------------------------------------------
-- State
------------------------------------------------------------
local g_weSetMode = false
local g_ownTileShown = false
local g_gameCheckBroken = false

-- Air display
local g_airShown = false
local g_airWait = 0
local g_airForce = false
local g_airCooldown = 0         -- frames until the next dirty-triggered rescan is allowed
local g_airPending = false      -- a dirty event arrived during the cooldown
local g_airID, g_airX, g_airY = nil, nil, nil   -- last selected aircraft (detects rebasing)
local g_frame = 0                                -- frame counter (advanced by the update callback)
-- Start-of-turn tracking (local UI state only; never networked)
local g_turnStartFrame = -100000                 -- frame on which the local player's turn started
local g_turnStartPending = false                 -- fallback when there is no update callback: first selection only

-- Auto-order for spent aircraft
local g_orderWait = 0           -- frames until the pending order is attempted
local g_orderID = nil           -- aircraft the pending order is for
local g_orderRetries = 0
local g_orderReason = nil       -- "spent", "turnstart" or "rebase"
local g_hadID = nil             -- aircraft whose attack state we are tracking
local g_hadAttacks = false      -- that aircraft still had attacks left last time we looked
local g_orderActions = nil      -- cached action IDs, in priority order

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

------------------------------------------------------------
-- Helpers
------------------------------------------------------------
local function GetUnitRange(unit)
    if unit.Range then return unit:Range() end
    if unit.GetRange then return unit:GetRange() end
    return 0
end

local function IsAirUnit(unit)
    return unit ~= nil and unit.GetDomainType ~= nil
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
    return unit ~= nil and unit:GetOwner() == Game.GetActivePlayer()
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
local function TileHasTarget(unit, plot)
    local px, py = plot:GetX(), plot:GetY()

    -- Preferred: the game's own check
    if unit.CanRangeStrikeAt and not g_gameCheckBroken then
        local ok, res = pcall(unit.CanRangeStrikeAt, unit, px, py, true, INCLUDE_NONCOMBAT)
        if ok then
            return res and true or false
        end
        g_gameCheckBroken = true
        print("RangeDisplay: CanRangeStrikeAt failed, using fallback: " .. tostring(res))
    end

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
        if Events.ClearHexHighlightStyle then
            Events.ClearHexHighlightStyle(AIR_STYLE)
            if AIR_TARGET_STYLE ~= AIR_STYLE then
                Events.ClearHexHighlightStyle(AIR_TARGET_STYLE)
            end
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
-- Air range display
------------------------------------------------------------
local function ProcessAirRefresh()
    local force = g_airForce
    g_airForce = false
    if HAVE_UPDATE then g_airCooldown = AIR_DIRTY_INTERVAL end

    local unit = UI.GetHeadSelectedUnit()
    if not (IsAirUnit(unit) and IsLocalOwnedUnit(unit)) then
        ClearAirRange(false)
        return
    end

    -- No attacks / air sweeps left: nothing to show.
    if IsSpent(unit) then
        ClearAirRange(false)
        return
    end

    -- The game is already drawing its own air strike display; don't draw over it.
    if AIR_MODE and UI.GetInterfaceMode() == AIR_MODE then return end

    ScanAirTargets(unit)
    DrawAirRange(unit, force)
end

------------------------------------------------------------
-- Auto-order for aircraft that have used all their attacks
-- (heal > sleep, whichever the game says is available)
------------------------------------------------------------

-- Look up the game's action IDs once. Using the game's own action list means
-- availability checks and the command itself match the unit panel buttons.
local function GetOrderActions()
    if g_orderActions then return g_orderActions end
    g_orderActions = {}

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
        print("RangeDisplay: could not read GameInfoActions: " .. tostring(err))
        return g_orderActions
    end

    for _, name in ipairs(AIR_ORDER_PRIORITY) do
        local id = idByName[name]
        if id ~= nil then
            g_orderActions[#g_orderActions + 1] = { id = id, name = name }
        elseif DEBUG then
            print("RangeDisplay: no game action found for " .. name)
        end
    end
    return g_orderActions
end

local function ClearOrder()
    g_orderWait = 0
    g_orderID = nil
    g_orderRetries = 0
    g_orderReason = nil
end

local function QueueOrderRetry(id)
    if g_orderRetries >= AIR_ORDER_MAX_RETRIES then
        if DEBUG then print("RangeDisplay: gave up waiting to order aircraft") end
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
    local canStrike = unit.CanRangeStrikeAt and not g_gameCheckBroken

    for dx = -range, range do
        for dy = -range, range do
            local plot = Map.PlotXYWithRangeCheck(x, y, dx, dy, range)
            if plot and not (plot:GetX() == x and plot:GetY() == y)
               and MayHaveTarget(plot) and plot:IsVisible(team, false) then
                if canStrike then
                    local ok, res = pcall(unit.CanRangeStrikeAt, unit, plot:GetX(), plot:GetY(), true, INCLUDE_NONCOMBAT)
                    if ok and res then return true end
                end
                if plot.IsVisibleEnemyUnit and plot:IsVisibleEnemyUnit(owner) then return true end
                if plot.IsEnemyCity and plot:IsEnemyCity(unit) then return true end
            end
        end
    end
    return false
end

-- Interceptors are read from the game database, so modded units are included:
-- anything with an interception range, or with an air sweep promotion.
local function IsInterceptor(unit)
    local info = GameInfo.Units[unit:GetUnitType()]
    if info and (info.AirInterceptRange or 0) > 0 then return true end
    for promotion in GameInfo.UnitPromotions("AirSweepCapable = 1") do
        if unit:IsHasPromotion(promotion.ID) then return true end
    end
    return false
end

local function ProcessAirOrder()
    local id = g_orderID
    g_orderID = nil
    if id == nil then return end
    if not AUTO_AIR_ORDER then return end   -- master switch: never issue an order

    -- Re-validate everything: this runs a few frames after the trigger.
    if not IsMyTurn() then return end
    local unit = UI.GetHeadSelectedUnit()
    if not unit or unit:GetID() ~= id then return end
    if not IsAirUnit(unit) or not IsLocalOwnedUnit(unit) then return end
    local spent = IsSpent(unit)
    if not spent and g_orderReason == "spent" then return end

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
    if (AIR_MODE and mode == AIR_MODE) or (REBASE_MODE and mode == REBASE_MODE) or (SWEEP_MODE and mode == SWEEP_MODE) then QueueOrderRetry(id) return end
    if mode ~= SELECT_MODE then return end   -- the player is doing something else; leave them alone

    local enemyNear = EnemyInRange(unit)
    if DEBUG then print("RangeDisplay: enemy in range = " .. tostring(enemyNear) .. ", spent = " .. tostring(spent)) end

    -- A target in range: leave it for the player (after the last attack, it may still heal).
    if enemyNear and (g_orderReason == "rebase" or not spent) then return end

    -- A spent interceptor may sleep even with an enemy in range.
    local restAnyway = spent and IsInterceptor(unit)

    for _, action in ipairs(GetOrderActions()) do
        local allowed = (not enemyNear) or restAnyway or AIR_ORDER_WITH_ENEMY[action.name]
        -- A rebase only ever sleeps.
        if g_orderReason == "rebase" then allowed = action.name == "MISSION_SLEEP" end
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

local function ScheduleAirOrder(unit, reason, delay)
    if not AUTO_AIR_ORDER then return end   -- master switch
    g_orderID = unit:GetID()
    g_orderRetries = 0
    g_orderReason = reason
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
        if IsMyTurn() then ScheduleAirOrder(unit, "spent") end
    end
end

------------------------------------------------------------
-- Own tile highlight (land/sea ranged mode)
------------------------------------------------------------
local function ClearOwnTile()
    if g_ownTileShown then
        g_ownTileShown = false
        if Events.ClearHexHighlightStyle then
            Events.ClearHexHighlightStyle(STYLE)
        end
    end
end

local function ShowOwnTile(unit)
    if not HIGHLIGHT_OWN_TILE then return end
    local hex = ToHexFromGrid(Vector2(unit:GetX(), unit:GetY()))
    local ok, err = pcall(Events.SerialEventHexHighlight, hex, true, COLOR, STYLE)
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
        if UI.GetInterfaceMode() == RANGE_MODE then
            UI.SetInterfaceMode(SELECT_MODE)
        end
    end
end

-- Shared by "just selected" and "just moved". Returns true if range mode was entered.
local function TryEnterRangeMode(unit)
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

    -- Still travelling along a multi-turn/multi-tile path? Wait for it to finish.
    if unit.IsMoving and unit:IsMoving() then
        g_moveWait = MOVE_SETTLE_DELAY
        return
    end

    -- Don't hijack other modes (build, move-to, ranged mode we already set, etc.)
    if UI.GetInterfaceMode() ~= SELECT_MODE then return end

    g_trackID, g_trackX, g_trackY = unit:GetID(), unit:GetX(), unit:GetY()
    TryEnterRangeMode(unit)
end

local function RequestAirRefresh(force, delay)
    if force then g_airForce = true end
    if HAVE_UPDATE then
        if g_airWait < delay then g_airWait = delay end
    else
        Run("air refresh", ProcessAirRefresh)
    end
end

-- Debounced: every new position pushes the check back, so it runs once after movement stops.
local function RequestMoveCheck()
    if HAVE_UPDATE then
        g_moveWait = MOVE_SETTLE_DELAY
    else
        Run("move check", ProcessMoveCheck)
    end
end

if HAVE_UPDATE then
    ContextPtr:SetUpdate(function()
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
    g_airCooldown = 0
    g_airPending = false
    g_moveWait = 0
    g_trackID, g_trackX, g_trackY = nil, nil, nil
    g_trackedSetUp = nil
end

local function ResetAll()
    ResetPending()
    ClearAirRange(true)
    LeaveRangeMode()
end

local function ResetEverything()
    ClearOrder()
    g_hadID, g_hadAttacks = nil, false
    g_turnStartFrame = -100000     -- no start-of-turn window until the next turn starts
    g_turnStartPending = false
    g_airID, g_airX, g_airY = nil, nil, nil
    ResetAll()
end

------------------------------------------------------------
-- Rebase detection
------------------------------------------------------------
-- Remembers where the selected aircraft is. Kept across reselection, because the
-- game may re-fire selection events during a rebase. Selecting any other unit
-- replaces it, so moving a carrier doesn't count as rebasing its aircraft.
local function TrackAircraft(unit)
    local id, x, y = unit:GetID(), unit:GetX(), unit:GetY()
    local rebased = id == g_airID and (x ~= g_airX or y ~= g_airY)
    g_airID, g_airX, g_airY = id, x, y
    if rebased and SLEEP_AFTER_REBASE and IsMyTurn() then
        ScheduleAirOrder(unit, "rebase")
    end
    return rebased
end

------------------------------------------------------------
-- Events
------------------------------------------------------------
Events.UnitSelectionChanged.Add(Safe("selection", function(playerID, unitID, i, j, k, isSelected)
    ResetAll()
    g_hadID = nil   -- re-evaluate the aircraft's attack state on the next dirty event
    if not isSelected then return end
    if playerID ~= Game.GetActivePlayer() then return end

    local unit = Players[playerID]:GetUnitByID(unitID)
    if not unit then return end

    g_trackID, g_trackX, g_trackY = unit:GetID(), unit:GetX(), unit:GetY()
    g_trackedSetUp = IsSetUp(unit)

    -- Aircraft: draw the range and mark targets
    if IsAirUnit(unit) then
        if AUTO_AIR_ORDER then
            g_hadID = unit:GetID()
            g_hadAttacks = (not IsSpent(unit)) or AIR_ORDER_IF_ALREADY_SPENT
            if g_hadAttacks and IsSpent(unit) then CheckAirSpent(unit) end
        end
        -- Only at the start of the turn (the game's automatic selection): if nothing is in
        -- range, heal/sleep right away. Clicking an aircraft later in the turn never does this.
        if AUTO_AIR_ORDER and AUTO_ORDER_ON_SELECT and IsMyTurn() and InTurnStartWindow() then
            ScheduleAirOrder(unit, "turnstart", AIR_SELECT_ORDER_DELAY)
        end
        TrackAircraft(unit)   -- after the turn-start order, so a rebase takes precedence
        RequestAirRefresh(true, AIR_SELECT_DELAY)
        return
    end

    g_airID, g_airX, g_airY = nil, nil, nil

    TryEnterRangeMode(unit)
end))

-- Keep the aircraft display in sync (rebase, enemy moves into/out of range),
-- and detect when a selected ranged unit has changed tile. This event fires
-- often, so everything before the actual work is a few cheap number compares.
Events.SerialEventUnitInfoDirty.Add(Safe("unit dirty", function()
    local unit = UI.GetHeadSelectedUnit()
    if unit == nil then return end

    if IsAirUnit(unit) then
        if not IsLocalOwnedUnit(unit) then
            if g_airShown then ClearAirRange(false) end
            return
        end

        if AUTO_AIR_ORDER then CheckAirSpent(unit) end

        if TrackAircraft(unit) then
            RequestAirRefresh(true, AIR_DIRTY_DELAY)
        elseif g_airCooldown > 0 then
            g_airPending = true        -- throttled; flushed when the cooldown ends
        else
            RequestAirRefresh(false, AIR_DIRTY_DELAY)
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
end))

-- Fires when a unit's queued movement changes/finishes; makes the post-move
-- check snappier. Guarded because not every build exposes this event.
if ENTER_AFTER_MOVE and Events.UnitMoveQueueChanged then
    Events.UnitMoveQueueChanged.Add(Safe("move queue", function(playerID, unitID, hasRemainingMoves)
        if hasRemainingMoves then return end
        if playerID ~= Game.GetActivePlayer() then return end
        local sel = UI.GetHeadSelectedUnit()
        if sel and sel:GetID() == unitID and IsRangedUnit(sel) and not IsAirUnit(sel) then
            RequestMoveCheck()
        end
    end))
end

Events.InterfaceModeChanged.Add(Safe("mode changed", function(oldMode, newMode)
    if newMode ~= RANGE_MODE then
        ClearOwnTile()
        g_weSetMode = false
    end

    -- Left air strike or rebase mode: redraw the range.
    if (AIR_MODE and oldMode == AIR_MODE and newMode ~= AIR_MODE)
       or (REBASE_MODE and oldMode == REBASE_MODE and newMode ~= REBASE_MODE) then
        if IsAirUnit(UI.GetHeadSelectedUnit()) then
            RequestAirRefresh(true, AIR_SELECT_DELAY)
        end
    end
end))

-- Remember when the local player's turn started, so only the unit the game selects
-- automatically at that moment can be ordered on selection. Local UI state only.
local function MarkTurnStart()
    ClearOrder()                   -- drop anything left over from before the new turn
    g_turnStartFrame = g_frame
    g_turnStartPending = true
end
if Events.ActivePlayerTurnStart then
    Events.ActivePlayerTurnStart.Add(Safe("turn start", MarkTurnStart))
end

-- Don't leave stale modes/highlights/pending orders behind when the turn ends or
-- the active player changes (hotseat). Guarded because not every build exposes these.
if Events.ActivePlayerTurnEnd then
    Events.ActivePlayerTurnEnd.Add(Safe("turn end", ResetEverything))
end
if Events.GameplaySetActivePlayer then
    Events.GameplaySetActivePlayer.Add(Safe("active player", ResetEverything))
end

print("RangeDisplay: file loaded")