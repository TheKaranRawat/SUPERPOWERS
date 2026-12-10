include( "UtilityFunctions.lua" )

-- ANNEX CITY POPUP
-- This popup occurs when a player clicks on a puppeted City.
--
-- DESIGN NOTE (multiplayer / determinism):
-- This file runs in the UI Lua state. The UI state must NEVER modify game state
-- directly (SetPuppet, SetNumRealBuilding, SetCityLevelbyDistance, ...), because
-- those changes only happen on the local machine and cause out-of-sync errors.
-- The UI only sends the network task. The post-annex "City Hall" fix-up lives in
-- AnnexCity_Gameplay.lua, which runs from a game event on every machine.

local DEBUG = false

local function Log(msg)
    if DEBUG then print("[AnnexCityPopup] " .. tostring(msg)) end
end

-- Returns activePlayerID, activePlayer (or nil, nil if there is no valid active player)
local function GetActivePlayerSafe()
    local activePlayerID = Game.GetActivePlayer()
    if activePlayerID == nil or activePlayerID < 0 then
        return nil, nil
    end
    local activePlayer = Players[activePlayerID]
    if activePlayer == nil then
        return nil, nil
    end
    return activePlayerID, activePlayer
end

-- Looks the city up again every time (the city may have changed hands, been
-- destroyed or already been annexed since the popup was queued).
local function GetCitySafe(cityID)
    if cityID == nil then return nil end
    local _, activePlayer = GetActivePlayerSafe()
    if activePlayer == nil then return nil end
    return activePlayer:GetCityByID(cityID)
end

PopupLayouts[ButtonPopupTypes.BUTTONPOPUP_ANNEX_CITY] = function(popupInfo)

    -- Always leave the popup in a closable state, even if something is stale/invalid.
    local function ShowFallbackPopup(reason)
        Log("Fallback popup: " .. tostring(reason))
        SetPopupText("")
        Controls.CloseButton:SetHide( false )
    end

    if popupInfo == nil then
        ShowFallbackPopup("popupInfo is nil")
        return
    end

    local cityID = popupInfo.Data1
    local city   = GetCitySafe(cityID)

    if city == nil then
        ShowFallbackPopup("city not found, id=" .. tostring(cityID))
        return
    end

    if not city:IsPuppet() then
        ShowFallbackPopup("city is no longer a puppet")
        return
    end

    -- Initialize popup text.
    local cityNameKey = city:GetNameKey()
    local popupText   = Locale.ConvertTextKey("TXT_KEY_POPUP_ANNEX_PUPPET", cityNameKey)
    SetPopupText(popupText)

    -- Initialize 'Annex City' button.
    local annexSent = false  -- guards against double clicks sending the task twice

    local OnAnnexClicked = function()
        if annexSent then return end

        local c = GetCitySafe(cityID)
        if c == nil or not c:IsPuppet() then
            Log("Annex ignored: city missing or not a puppet")
            return
        end

        annexSent = true
        local ok, err = pcall(function()
            Network.SendDoTask(cityID, TaskTypes.TASK_ANNEX_PUPPET, -1, -1, false, false, false, false)
        end)
        if not ok then
            annexSent = false
            print("[AnnexCityPopup] SendDoTask failed: " .. tostring(err))
        end
        -- NOTE: no direct game state changes here. See AnnexCity_Gameplay.lua.
    end

    local annexText = Locale.ConvertTextKey("TXT_KEY_POPUP_ANNEX_CITY")
    AddButton(annexText, OnAnnexClicked)

    -- Initialize 'Leave City as a Puppet' button (no action needed).
    local noText = Locale.ConvertTextKey("TXT_KEY_POPUP_DONT_ANNEX_CITY")
    AddButton(noText)

    -- Initialize 'View City' button.
    local OnViewCityClicked = function()
        local c = GetCitySafe(cityID)
        if c == nil then return end
        local plot = c:Plot()
        if plot == nil then return end
        UI.SetCityScreenViewingMode(true)
        UI.DoSelectCityAtPlot(plot)
    end

    local viewText    = Locale.ConvertTextKey("TXT_KEY_POPUP_VIEW_CITY")
    local viewToolTip = Locale.ConvertTextKey("TXT_KEY_POPUP_VIEW_CITY_DETAILS")
    AddButton(viewText, OnViewCityClicked, viewToolTip)

    Controls.CloseButton:SetHide( false )

end

----------------------------------------------------------------
-- Key Down Processing
----------------------------------------------------------------
PopupInputHandlers[ButtonPopupTypes.BUTTONPOPUP_ANNEX_CITY] = function( uiMsg, wParam, lParam )
    if uiMsg == KeyEvents.KeyDown then
        if( wParam == Keys.VK_ESCAPE or wParam == Keys.VK_RETURN ) then
            HideWindow()
            return true
        end
    end
    return false
end

----------------------------------------------------------------
-- 'Active' (local human) player has changed
----------------------------------------------------------------
Events.GameplaySetActivePlayer.Add(HideWindow)