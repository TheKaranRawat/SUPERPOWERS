-- Mouse button 5 (XBUTTON2, usually the "forward" side button)
-- Priority: Heal, then Alert, then Sleep (first one the selected unit can use)
-- Civ 5 uses Lua 5.1: no bit operators, no goto, no integer division.

-- Set to true to print what the handler sees to Lua.log (useful to confirm
-- the engine actually forwards the side-button message to this context).
local DEBUG = false

local WM_XBUTTONDOWN = (MouseEvents and MouseEvents.XButtonDown) or 523  -- 0x020B
local XBUTTON2       = 2

-- Actions to try, highest priority first
local ACTION_PRIORITY = { "MISSION_HEAL", "MISSION_ALERT", "MISSION_SLEEP" }

local function Log(...)
    if DEBUG then print("[XButtonUnitAction]", ...) end
end

---------------------------------------------------------------------
-- Action ID lookup (done once, retried lazily if it found nothing)
---------------------------------------------------------------------
local ACTION_IDS = {}
local actionsResolved = false

local function ResolveActionIDs()
    if actionsResolved then return true end
    if GameInfoActions == nil then return false end

    local wanted = {}
    for _, name in ipairs(ACTION_PRIORITY) do wanted[name] = true end

    local ok, err = pcall(function()
        -- GameInfoActions is 0-based, same loop the Unit Panel uses
        for i = 0, #GameInfoActions do
            local action = GameInfoActions[i]
            if action then
                local t = action.Type
                local m = action.MissionType
                if t and wanted[t] and ACTION_IDS[t] == nil then
                    ACTION_IDS[t] = i
                elseif m and wanted[m] and ACTION_IDS[m] == nil then
                    ACTION_IDS[m] = i
                end
            end
        end
    end)

    if not ok then
        Log("ResolveActionIDs failed:", tostring(err))
    end

    -- Only mark resolved once at least one ID was found, otherwise retry later
    actionsResolved = (next(ACTION_IDS) ~= nil)
    return actionsResolved
end

ResolveActionIDs()

---------------------------------------------------------------------
-- Core logic
---------------------------------------------------------------------
local function HealAlertOrSleepSelectedUnit()
    if not ResolveActionIDs() then return false end

    local iActive = Game.GetActivePlayer()
    if iActive == nil or iActive < 0 then return false end

    local pPlayer = Players[iActive]
    if pPlayer == nil or not pPlayer:IsTurnActive() then return false end

    -- Don't hijack the button while targeting (ranged attack, build route, etc.)
    if InterfaceModeTypes and UI.GetInterfaceMode
       and UI.GetInterfaceMode() ~= InterfaceModeTypes.INTERFACEMODE_SELECTION then
        return false
    end

    local pUnit = UI.GetHeadSelectedUnit()
    if pUnit == nil or pUnit:GetOwner() ~= iActive then return false end

    for _, name in ipairs(ACTION_PRIORITY) do
        local id = ACTION_IDS[name]
        if id ~= nil and Game.CanHandleAction(id) then
            -- Multiplayer-safe: same command path the Unit Panel buttons use,
            -- so the action is synchronized through the game core.
            Game.HandleAction(id)
            Log("Handled", name)
            return true
        end
    end

    return false
end

---------------------------------------------------------------------
-- Input handler
---------------------------------------------------------------------
local function OnInput(uiMsg, wParam, lParam)
    -- Cheap early-out: this fires for every input message, including mouse moves
    if uiMsg ~= WM_XBUTTONDOWN then return false end
    if type(wParam) ~= "number" then return false end

    -- Which X button is in the high word of wParam (Lua 5.1 has no bit ops)
    local whichButton = math.floor(wParam / 65536) % 65536
    if whichButton ~= XBUTTON2 then return false end

    -- Never let an error escape into the engine's input pipeline
    local ok, handled = pcall(HealAlertOrSleepSelectedUnit)
    if not ok then
        Log("Error:", tostring(handled))
        return false
    end

    return handled == true  -- true = input consumed
end

ContextPtr:SetInputHandler(OnInput)