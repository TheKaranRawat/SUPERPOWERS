----------------------------------------------------
-- Mods Menu (Styled to match MainMenu)
----------------------------------------------------
include( "InstanceManager" );

g_InstanceManager = InstanceManager:new( "ModInstance", "Label", Controls.ModsStack );

local i1, i2 = string.find( UI.GetVersionInfo(), " " );
local versionNumber = string.sub(UI.GetVersionInfo(), 1, i2-1);
Controls.VersionNumber:SetText(versionNumber);

--------------------------------------------------
-- Wallpaper Selector Controls (Synced with FrontEnd)
--------------------------------------------------
local bRandomWallpaperOnLoad = Modding.GetSystemProperty("bRandomWallpaperOnLoad");
Controls.BG_Checkbox:SetCheck(bRandomWallpaperOnLoad == "1");

Controls.BG_Checkbox:RegisterCheckHandler( function(bCheck)
    if(bCheck) then
        Modding.SetSystemProperty("bRandomWallpaperOnLoad", "1");
    else
        Modding.SetSystemProperty("bRandomWallpaperOnLoad", "0");
    end
    
    bRandomWallpaperOnLoad = Modding.GetSystemProperty("bRandomWallpaperOnLoad");
    Controls.BG_Checkbox:SetCheck(bRandomWallpaperOnLoad == "1");
end);

Controls.PreviousBG:RegisterCallback( Mouse.eLClick, function()
	LuaEvents.Suk_ChangeBackground(-1);
end);

Controls.NextBG:RegisterCallback( Mouse.eLClick, function()
	LuaEvents.Suk_ChangeBackground(1);
end);

--------------------------------------------------
-- Navigation Routines (Installed,Online,Back)
--------------------------------------------------
function NavigateBack()
	UIManager:SetUICursor( 1 );
	Modding.DeactivateMods();
	UIManager:DequeuePopup( ContextPtr );
	UIManager:SetUICursor( 0 );
	
	Events.SystemUpdateUI( SystemUpdateUIType.RestoreUI, "ModsBrowserReset" );
end

----------------------------------------------------
-- UI Event Handlers
----------------------------------------------------
function OnSinglePlayerClick()
	UIManager:QueuePopup( Controls.ModdingSinglePlayer, PopupPriority.ModdingSinglePlayer );
end
Controls.SinglePlayerButton:RegisterCallback(Mouse.eLClick, OnSinglePlayerClick);
----------------------------------------------------
function OnMultiPlayerClick()
	UIManager:QueuePopup( Controls.ModdingMultiplayer, PopupPriority.ModMultiplayerSelectScreen );
end
Controls.MultiPlayerButton:RegisterCallback(Mouse.eLClick, OnMultiPlayerClick);
----------------------------------------------------
function OnOptionsClick()
	UIManager:QueuePopup( Controls.Options, PopupPriority.OptionsMenu );
end
Controls.OptionsButton:RegisterCallback(Mouse.eLClick, OnOptionsClick);
----------------------------------------------------------------------
Controls.BackButton:RegisterCallback(Mouse.eLClick, NavigateBack);


--------------------------------------------------
-- Show/Hide Handler
--------------------------------------------------
ContextPtr:SetShowHideHandler(function(isHiding)
	if(not isHiding) then
		Controls.Civ5Logo:SetTexture( "CivilzationV_Logo.dds" );
		Controls.BG_Checkbox:SetCheck(Modding.GetSystemProperty("bRandomWallpaperOnLoad") == "1");

		local supportsSinglePlayer = Modding.AllEnabledModsContainPropertyValue("SupportsSinglePlayer", 1);
		local supportsMultiplayer = Modding.AllEnabledModsContainPropertyValue("SupportsMultiplayer", 1);
		
		Controls.SinglePlayerButton:SetDisabled(not supportsSinglePlayer);
		Controls.MultiPlayerButton:SetDisabled(not supportsMultiplayer);
		
		g_InstanceManager:ResetInstances();
		
		local mods = Modding.GetEnabledModsByActivationOrder();
		
		if(#mods == 0) then
			Controls.ModsInUseLabel:SetHide(true);
		else
			Controls.ModsInUseLabel:SetHide(false);
			for i,v in ipairs(mods) do
				local displayName = Modding.GetModProperty(v.ModID, v.Version, "Name");
				local displayNameVersion = string.format("[ICON_BULLET] %s (v. %i)", displayName, v.Version);			
				local listing = g_InstanceManager:GetInstance();
				listing.Label:SetText(displayNameVersion);
				listing.Label:SetToolTipString(displayNameVersion);
			end
		end

		Controls.MainStack:CalculateSize();
		Controls.MainStack:ReprocessAnchoring();
		Controls.ModsStack:CalculateSize();
		Controls.ModsStack:ReprocessAnchoring();
		Controls.ModsScrollPanel:CalculateInternalSize();
	else
		Controls.Civ5Logo:UnloadTexture();
	end
end);
--------------------------------------------------
-- Input Handler
--------------------------------------------------
ContextPtr:SetInputHandler( function(uiMsg, wParam, lParam)

	if uiMsg == KeyEvents.KeyDown then
		if wParam == Keys.VK_ESCAPE then
			NavigateBack();
		end
	end

	return true;
end);

Controls.MultiPlayerButton:SetHide(true);
Controls.MainStack:CalculateSize();
Controls.MainStack:ReprocessAnchoring();