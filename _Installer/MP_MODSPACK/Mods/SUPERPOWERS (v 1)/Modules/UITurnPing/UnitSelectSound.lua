-- UnitSelectSound.lua (InGameUIAddin)
-- Prints CIV_SELECT_<UNITTYPE> to Lua.log whenever the active player selects a unit.
-- The UnitSelect plugin DLL watches the log and plays the matching sound.
-- Needs LoggingEnabled = 1 in Civ V's config.ini.

local PREFIX = "CIV_SELECT_"

local function OnUnitSelectionChanged(playerID, unitID, hexI, hexJ, hexK, isSelected, isChecked)
    if not isSelected then return end                     -- ignore deselection
    if playerID ~= Game.GetActivePlayer() then return end -- only your own units

    local name = "UNKNOWN"
    local player = Players[playerID]
    local unit = player and player:GetUnitByID(unitID)
    if unit then
        local info = GameInfo.Units[unit:GetUnitType()]
        if info and info.Type then
            name = (string.gsub(info.Type, "^UNIT_", ""))
        end
    end
    print(PREFIX .. name)
end

Events.UnitSelectionChanged.Add(OnUnitSelectionChanged)
