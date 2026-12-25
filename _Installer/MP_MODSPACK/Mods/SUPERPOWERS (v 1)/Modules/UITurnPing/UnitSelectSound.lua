-- UnitSelectSound.lua (InGameUIAddin)
-- Prints lines to Lua.log for unit selection, air sweep results and your units' kills.
-- The UnitSelect plugin DLL watches the log and plays the matching sound.
-- Needs LoggingEnabled = 1 in Civ V's config.ini.

local PREFIX = "CIV_SELECT_"
local SWEEP_HIT = "CIV_SELECT_SWEEP_HIT"
local SWEEP_CLEAR = "CIV_SELECT_SWEEP_CLEAR"
local KILL_DELAY = 0  -- extra seconds before a kill sound (set delays in the ini)

local clock = 0
local sweep = nil   -- snapshot of the sweeping unit
local kills = {}    -- kill lines waiting to be printed

local function UnitName(unit)
    local info = unit and GameInfo.Units[unit:GetUnitType()]
    if info and info.Type then
        return (string.gsub(info.Type, "^UNIT_", ""))
    end
end

local function QueueKill(name)
    table.insert(kills, { line = PREFIX .. "KILL_" .. name, time = clock + KILL_DELAY })
end

---------------------------------------------------------------- selection

local function OnUnitSelectionChanged(playerID, unitID, hexI, hexJ, hexK, isSelected, isChecked)
    if not isSelected then return end
    if playerID ~= Game.GetActivePlayer() then return end

    local player = Players[playerID]
    local unit = player and player:GetUnitByID(unitID)
    print(PREFIX .. (UnitName(unit) or "UNKNOWN"))
end

---------------------------------------------------------------- kills

-- VMC DLL event, fires after combat is resolved (also works for air attacks)
local function OnCombatEnded(attPlayer, attUnit, attDmg, attFinal, attMax,
                             defPlayer, defUnit, defDmg, defFinal, defMax,
                             intPlayer, intUnit, intDmg, plotX, plotY)
    local me = Game.GetActivePlayer()
    local attDied = attUnit >= 0 and attFinal >= attMax
    local defDied = defUnit >= 0 and defFinal >= defMax -- defUnit is -1 for cities

    -- one diagnostic line per combat involving you
    if attPlayer == me or defPlayer == me or intPlayer == me then
        print("UnitSelect combat: attDied=" .. tostring(attDied) .. " defDied=" .. tostring(defDied)
              .. " interceptDamage=" .. tostring(intDmg))
    end

    local unitID
    if attPlayer == me and defDied then
        unitID = attUnit -- you attacked and killed
    elseif attDied and intPlayer == me and intDmg > 0 then
        unitID = intUnit -- your interceptor shot it down
    elseif attDied and defPlayer == me and defUnit >= 0 then
        unitID = defUnit -- you defended and killed
    else
        return
    end

    local name = UnitName(Players[me]:GetUnitByID(unitID))
    if name then QueueKill(name) end
end

---------------------------------------------------------------- air sweep

local function CheckSweep(deltaTime)
    sweep.elapsed = sweep.elapsed + deltaTime
    local unit = Players[sweep.playerID]:GetUnitByID(sweep.unitID)

    if not unit or unit:IsDelayedDeath() or unit:GetDamage() > sweep.damage then
        print(SWEEP_HIT)
        sweep = nil
        return
    end

    local used = unit:IsOutOfAttacks() or unit:GetMoves() < sweep.moves

    if used and not unit:IsFighting() then
        sweep.quiet = (sweep.quiet or 0) + deltaTime
        if sweep.quiet >= 0.2 then -- short safety margin
            print(SWEEP_CLEAR)
            sweep = nil
        end
    else
        sweep.quiet = 0
        if sweep.elapsed >= 10 then sweep = nil end -- cancelled or stuck
    end
end

local function StartSweep(unit, watching)
    if not unit then return end
    sweep = {
        playerID = unit:GetOwner(),
        unitID = unit:GetID(),
        damage = unit:GetDamage(),
        moves = unit:GetMoves(),
        elapsed = 0,
        watching = watching,
    }
end

-- right-click air sweep: fired by your right-click code just before the mission
local function OnDirectAirSweep(unit)
    StartSweep(unit, true)
end

-- air sweep button
local function OnInterfaceModeChanged(oldMode, newMode)
    if newMode == InterfaceModeTypes.INTERFACEMODE_AIR_SWEEP then
        StartSweep(UI.GetHeadSelectedUnit(), false)
    elseif oldMode == InterfaceModeTypes.INTERFACEMODE_AIR_SWEEP and sweep then
        sweep.watching = true
    end
end

---------------------------------------------------------------- timer

local function OnUpdate(deltaTime)
    clock = clock + deltaTime

    if sweep and sweep.watching then CheckSweep(deltaTime) end

    for i = #kills, 1, -1 do
        if clock >= kills[i].time then
            print(kills[i].line)
            table.remove(kills, i)
        end
    end
end

ContextPtr:SetHide(false) -- updates don't run on hidden contexts
ContextPtr:SetUpdate(OnUpdate)
Events.UnitSelectionChanged.Add(OnUnitSelectionChanged)
Events.InterfaceModeChanged.Add(OnInterfaceModeChanged)
LuaEvents.UnitSelectAirSweep.Add(OnDirectAirSweep)
GameEvents.CombatEnded.Add(OnCombatEnded)