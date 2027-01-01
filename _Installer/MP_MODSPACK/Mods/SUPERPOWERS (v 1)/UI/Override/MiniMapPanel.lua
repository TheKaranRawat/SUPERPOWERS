----------------------------------------------------------------        
----------------------------------------------------------------        
include( "InstanceManager" );

local g_LegendIM = InstanceManager:new( "LegendKey", "Item", Controls.LegendStack );
local g_Overlays = GetStrategicViewOverlays();
local g_IconModes = GetStrategicViewIconSettings();

----------------------------------------------------------------        
----------------------------------------------------------------        
local SCALE = 0.8;   -- minimap size (1 = original)

function OnMinimapInfo( uiHandle, width, height, paddingX )
    Controls.Minimap:SetTextureHandle( uiHandle );
    local w, h = math.floor( width * SCALE + 0.5 ), math.floor( height * SCALE + 0.5 );
    Controls.Minimap:SetSizeVal( w, h );
    Controls.MinimapFrame:SetSizeVal( w + 32, h + 86 );   -- keep the background fitted around the map
end
Events.MinimapTextureBroadcastEvent.Add( OnMinimapInfo );
UI:RequestMinimapBroadcast();

----------------------------------------------------------------        
----------------------------------------------------------------        
function OnMinimapClick( _, _, _, x, y )
    Events.MinimapClickedEvent( x, y );
end
Controls.Minimap:RegisterCallback( Mouse.eLClick, OnMinimapClick );

----------------------------------------------------------------        
----------------------------------------------------------------        
function OnStrategicView()
	local bIsObserver = PreGame.GetSlotStatus( Game.GetActivePlayer() ) == SlotStatus.SS_OBSERVER;
	if (bIsObserver) then
		-- Observer gets to toggle the world view completely off.
		local eViewType = GetGameViewRenderType();
		if (eViewType == GameViewTypes.GAMEVIEW_NONE) then
			SetGameViewRenderType(GameViewTypes.GAMEVIEW_STANDARD);			
		else
			if (eViewType == GameViewTypes.GAMEVIEW_STANDARD) then
				SetGameViewRenderType(GameViewTypes.GAMEVIEW_STRATEGIC);
			else
				SetGameViewRenderType(GameViewTypes.GAMEVIEW_NONE);
			end
		end
	else
		ToggleStrategicView();
	end		
end
Controls.StrategicViewButton:RegisterCallback( Mouse.eLClick, OnStrategicView );

----------------------------------------------------------------        
----------------------------------------------------------------        
function OnStrategicViewStateChanged(bStrategicView)
	if bStrategicView then
		Controls.ShowResources:SetDisabled( true );
		Controls.ShowResources:SetAlpha( 0.5 );
		Controls.StrategicViewButton:SetTexture( "assets/UI/Art/Icons/MainWorldButton.dds" );
		Controls.StrategicMO:SetTexture( "assets/UI/Art/Icons/MainWorldButton.dds" );
		Controls.StrategicHL:SetTexture( "assets/UI/Art/Icons/MainWorldButtonHL.dds" );
	else
		Controls.ShowGrid:SetCheck(OptionsManager.GetGridOn());
		Controls.ShowResources:SetDisabled( false );
		Controls.ShowResources:SetAlpha( 1.0 );
		Controls.StrategicViewButton:SetTexture( "assets/UI/Art/Icons/MainStrategicButton.dds" );
		Controls.StrategicMO:SetTexture( "assets/UI/Art/Icons/MainStrategicButton.dds" );
		Controls.StrategicHL:SetTexture( "assets/UI/Art/Icons/MainStrategicButtonHL.dds" );
	end

	SetLegend();
    UpdateOptionsPanel();
end
Events.StrategicViewStateChanged.Add( OnStrategicViewStateChanged );


----------------------------------------------------------------        
----------------------------------------------------------------        
function OnMapOptions()	
	Controls.OptionsPanel:SetHide( not Controls.OptionsPanel:IsHidden() );
	Controls.SideStack:CalculateSize();
	Controls.SideStack:ReprocessAnchoring();
	
	SetLegend();
    UpdateOptionsPanel();
end
Controls.MapOptionsButton:RegisterCallback( Mouse.eLClick, OnMapOptions );


----------------------------------------------------------------        
----------------------------------------------------------------        
g_MapOptionDefaults = nil;
local g_PerPlayerMapOptions = {};
----------------------------------------------------------------    
-- Get the map option defaults from the options manager    
----------------------------------------------------------------        
function GetMapOptionDefaults()
	if (g_MapOptionDefaults == nil) then
		-- Pull in the current setting the first time through
		g_MapOptionDefaults = {};
		g_MapOptionDefaults.ShowTrade = OptionsManager.GetShowTradeOn();
		g_MapOptionDefaults.ShowGrid = OptionsManager.GetGridOn();
		--g_MapOptionDefaults.ShowYield = OptionsManager.GetYieldOn();
		g_MapOptionDefaults.ShowYield = false;
		g_MapOptionDefaults.ShowResources = OptionsManager.GetResourceOn();
		g_MapOptionDefaults.HideTileRecommendations = OptionsManager.IsNoTileRecommendations();

		g_MapOptionDefaults.SVIconMode = 1;
		g_MapOptionDefaults.SVOverlayMode = 1;
		g_MapOptionDefaults.SVShowFeatures = true;
		g_MapOptionDefaults.SVShowFOW = true;
	end
	
	local mapOptions = {};
	for k, v in pairs(g_MapOptionDefaults) do mapOptions[k] = v; end 
	
	return mapOptions;
end

----------------------------------------------------------------    
-- Take the current options and apply them to the game
----------------------------------------------------------------        
function ApplyMapOptions(mapOptions)

	UI.SetGridVisibleMode( mapOptions.ShowGrid );
	UI.SetYieldVisibleMode( mapOptions.ShowYield );
	UI.SetResourceVisibleMode( mapOptions.ShowResources );
	Events.Event_ToggleTradeRouteDisplay(mapOptions.ShowTrade);
	
	LuaEvents.OnRecommendationCheckChanged(mapOptions.HideTileRecommendations);
	
	-- Because outside contexted will also want to access the settings, we have to push them back to the OptionsManager	
	if (PreGame.IsHotSeatGame()) then
		local bChanged = false;
		
		if (OptionsManager.GetGridOn() ~= mapOptions.ShowGrid) then
			OptionsManager.SetGridOn_Cached( mapOptions.ShowGrid );
			bChanged = true;
		end
		if (OptionsManager.GetShowTradeOn() ~= mapOptions.ShowTrade) then 
			OptionsManager.SetShowTradeOn_Cached( mapOptions.ShowTrade );
			bChanged = true;
		end
		if (OptionsManager.GetYieldOn() ~= mapOptions.ShowYield) then
			OptionsManager.SetYieldOn_Cached( mapOptions.ShowYield );
			bChanged = true;
		end
		if (OptionsManager.GetResourceOn() ~= mapOptions.ShowResources) then
			OptionsManager.SetResourceOn_Cached( mapOptions.ShowResources );
			bChanged = true;
		end
		if (OptionsManager.IsNoTileRecommendations() ~= mapOptions.HideTileRecommendations) then
			OptionsManager.SetNoTileRecommendations_Cached(mapOptions.HideTileRecommendations );
			bChanged = true;
		end
		-- We will tell the manager to not write them out
		if (bChanged) then 
			OptionsManager.CommitGameOptions(true);
		end
	end
	
	StrategicViewShowFeatures( mapOptions.SVShowFeatures );
	StrategicViewShowFogOfWar( mapOptions.SVShowFOW );
	SetStrategicViewIconSetting( mapOptions.SVIconMode ); 
	SetStrategicViewOverlay( mapOptions.SVOverlayMode ); 
end

----------------------------------------------------------------    
-- Store the current options to the specified player's slot
----------------------------------------------------------------        
function StoreMapOptions(iPlayer, mapOptions)
	g_PerPlayerMapOptions[iPlayer] = mapOptions;
end

----------------------------------------------------------------        
----------------------------------------------------------------        
function GetMapOptions(iPlayer)

	local mapOptions;
	
	-- Get the options from the local player cache
	if (g_PerPlayerMapOptions[iPlayer] == nil) then
		-- Initialize with the defaults
		mapOptions = GetMapOptionDefaults();			
		StoreMapOptions(iPlayer, mapOptions);
	else
		mapOptions = g_PerPlayerMapOptions[iPlayer];
	end
	
	return mapOptions;
end		

----------------------------------------------------------------        
----------------------------------------------------------------        
function UpdateOptionsPanel()
	
	local mapOptions = GetMapOptions(Game.GetActivePlayer());
	
	Controls.ShowTrade:SetCheck( mapOptions.ShowTrade );
	Controls.ShowGrid:SetCheck( mapOptions.ShowGrid );
	Controls.ShowYield:SetCheck( mapOptions.ShowYield );
	Controls.ShowResources:SetCheck( mapOptions.ShowResources );
	Controls.HideRecommendation:SetCheck( mapOptions.HideTileRecommendations );
	Controls.StrategicStack:SetHide( not InStrategicView() );
	
	Controls.ShowFeatures:SetCheck( mapOptions.SVShowFeatures );
	Controls.ShowFogOfWar:SetCheck( mapOptions.SVShowFOW );	

   	Controls.OverlayDropDown:GetButton():SetText(Locale.ConvertTextKey( g_Overlays[mapOptions.SVOverlayMode] ));
	SetLegend(mapOptions.SVOverlayMode);
	
	Controls.IconDropDown:GetButton():SetText( Locale.ConvertTextKey( g_IconModes[mapOptions.SVIconMode] ));
	
	Controls.StrategicStack:CalculateSize();
	Controls.MainStack:CalculateSize();
	Controls.OptionsPanel:DoAutoSize();
	
	Controls.SideStack:CalculateSize();
	Controls.SideStack:ReprocessAnchoring();
end
Events.GameOptionsChanged.Add(UpdateOptionsPanel);
	
----------------------------------------------------------------        
----------------------------------------------------------------        
function PopulateOverlayPulldown( pullDown )

	for i, text in pairs( g_Overlays ) do
	    controlTable = {};
        pullDown:BuildEntry( "InstanceOne", controlTable );

        controlTable.Button:SetVoid1( i );
        controlTable.Button:SetText( Locale.ConvertTextKey( text ) );
   	end
   	
   	Controls.OverlayDropDown:GetButton():SetText(Locale.ConvertTextKey( g_Overlays[1] ));
	
	pullDown:CalculateInternals();
    pullDown:RegisterSelectionCallback( OnOverlaySelected );
end


----------------------------------------------------------------        
----------------------------------------------------------------        
function OnOverlaySelected( index )
	SetStrategicViewOverlay(index); 
	
	local mapOptions = GetMapOptions(Game.GetActivePlayer());
	mapOptions.SVOverlayMode = index;
	
	Controls.OverlayDropDown:GetButton():SetText( Locale.ConvertTextKey( g_Overlays[index] ));
	SetLegend(index);
end

----------------------------------------------------------------        
----------------------------------------------------------------        
function SetLegend(index)
	g_LegendIM:ResetInstances();
	
	local info = GetOverlayLegend();
	if(index ~= nil) then
		Controls.OverlayTitle:SetText(Locale.ConvertTextKey( g_Overlays[index] ));
	end
	
	if(info ~= nil and InStrategicView()) then
		for i, v in pairs(info) do
			local controlTable = g_LegendIM:GetInstance();
			
			local keyColor = { x = v.Color.R, y = v.Color.G, z = v.Color.B, w = 1 };
			controlTable.KeyColor:SetColor(keyColor);
			controlTable.KeyName:LocalizeAndSetText(v.Name);
		end

		Controls.LegendStack:CalculateSize();
		Controls.LegendStack:ReprocessAnchoring();
		
		Controls.LegendFrame:SetHide(false);
		Controls.LegendFrame:DoAutoSize();
		
    	Controls.SideStack:CalculateSize();
    	Controls.SideStack:ReprocessAnchoring();
	else
		Controls.LegendFrame:SetHide(true);
    	Controls.SideStack:CalculateSize();
    	Controls.SideStack:ReprocessAnchoring();
	end
	
end

----------------------------------------------------------------        
----------------------------------------------------------------        
function PopulateIconPulldown( pullDown )
	
	for i, text in pairs(g_IconModes) do
	    controlTable = {};
        pullDown:BuildEntry( "InstanceOne", controlTable );

        controlTable.Button:SetVoid1( i );
        controlTable.Button:SetText( Locale.ConvertTextKey( text ) );
   	end
   	
   	Controls.IconDropDown:GetButton():SetText(Locale.ConvertTextKey( g_IconModes[1] ));
	
	pullDown:CalculateInternals();
    pullDown:RegisterSelectionCallback( OnIconModeSelected );
end


----------------------------------------------------------------        
----------------------------------------------------------------        
function OnIconModeSelected( index )
	SetStrategicViewIconSetting(index); 
	
	local mapOptions = GetMapOptions(Game.GetActivePlayer());
	mapOptions.SVIconMode = index;
	
	Controls.IconDropDown:GetButton():SetText( Locale.ConvertTextKey( g_IconModes[index] ));
end


----------------------------------------------------------------        
----------------------------------------------------------------        
function OnShowFeaturesChecked( bIsChecked )
	StrategicViewShowFeatures( bIsChecked );
	local mapOptions = GetMapOptions(Game.GetActivePlayer());
	mapOptions.SVShowFeatures = bIsChecked;
end
Controls.ShowFeatures:RegisterCheckHandler( OnShowFeaturesChecked );


----------------------------------------------------------------        
----------------------------------------------------------------        
function OnShowFOWChecked( bIsChecked )
	StrategicViewShowFogOfWar( bIsChecked );
	local mapOptions = GetMapOptions(Game.GetActivePlayer());
	mapOptions.SVShowFOW = bIsChecked;
end
Controls.ShowFogOfWar:RegisterCheckHandler( OnShowFOWChecked );


----------------------------------------------------------------        
----------------------------------------------------------------        
function OnShowGridChecked( bIsChecked )
	
	UI.SetGridVisibleMode(bIsChecked);
	local mapOptions = GetMapOptions(Game.GetActivePlayer());
	mapOptions.ShowGrid = bIsChecked;
	
	OptionsManager.SetGridOn_Cached( bIsChecked );
	OptionsManager.CommitGameOptions( PreGame.IsHotSeatGame() );
		
end
Controls.ShowGrid:RegisterCheckHandler( OnShowGridChecked );


----------------------------------------------------------------        
----------------------------------------------------------------        
function OnGridOn()
    Controls.ShowGrid:SetCheck( true );
    
    local mapOptions = GetMapOptions(Game.GetActivePlayer());
	mapOptions.ShowGrid = true;
	
end
Events.SerialEventHexGridOn.Add( OnGridOn )


----------------------------------------------------------------        
----------------------------------------------------------------        
function OnGridOff()
    Controls.ShowGrid:SetCheck( false );
    
    local mapOptions = GetMapOptions(Game.GetActivePlayer());
	mapOptions.ShowGrid = false;
	
end
Events.SerialEventHexGridOff.Add( OnGridOff )

----------------------------------------------------------------        
----------------------------------------------------------------        
function OnShowTradeToggled( bIsChecked )
	Controls.ShowTrade:SetCheck(bIsChecked);
	
	local mapOptions = GetMapOptions(Game.GetActivePlayer());
	mapOptions.ShowTrade = bIsChecked;
end
Events.Event_ToggleTradeRouteDisplay.Add( OnShowTradeToggled )

----------------------------------------------------------------        
----------------------------------------------------------------        
function OnShowTradeChecked( bIsChecked )
	Events.Event_ToggleTradeRouteDisplay(bIsChecked);
	
	local mapOptions = GetMapOptions(Game.GetActivePlayer());
	mapOptions.ShowTrade = bIsChecked;
    
	OptionsManager.SetShowTradeOn_Cached( bIsChecked );
	OptionsManager.CommitGameOptions( PreGame.IsHotSeatGame() );
end
Controls.ShowTrade:RegisterCheckHandler( OnShowTradeChecked );

----------------------------------------------------------------        
----------------------------------------------------------------        
function OnYieldChecked( bIsChecked )
    UI.SetYieldVisibleMode(bIsChecked);
    local mapOptions = GetMapOptions(Game.GetActivePlayer());
	mapOptions.ShowYield = bIsChecked;
    
	OptionsManager.SetYieldOn_Cached( bIsChecked );
	OptionsManager.CommitGameOptions( PreGame.IsHotSeatGame() );
end
Controls.ShowYield:RegisterCheckHandler( OnYieldChecked );
Controls.ShowYield:SetHide( true );
----------------------------------------------------------------        
----------------------------------------------------------------        
function OnResourcesChecked( bIsChecked )
    UI.SetResourceVisibleMode(bIsChecked);
    local mapOptions = GetMapOptions(Game.GetActivePlayer());
	mapOptions.ShowResources = bIsChecked;
    
	OptionsManager.SetResourceOn_Cached( bIsChecked );
	OptionsManager.CommitGameOptions(PreGame.IsHotSeatGame());
    
end
Controls.ShowResources:RegisterCheckHandler( OnResourcesChecked );


----------------------------------------------------------------        
----------------------------------------------------------------        
function OnYieldDisplay( type )

	local mapOptions = GetMapOptions(Game.GetActivePlayer());
	
    if( type == YieldDisplayTypes.USER_ALL_ON ) then
       -- Controls.ShowYield:SetCheck( true );
       -- mapOptions.ShowYield = true;
        
    elseif( type == YieldDisplayTypes.USER_ALL_OFF ) then
        Controls.ShowYield:SetCheck( false );
         mapOptions.ShowYield = false;
        
    elseif( type == YieldDisplayTypes.USER_ALL_RESOURCE_ON ) then
        Controls.ShowResources:SetCheck( true );
        mapOptions.ShowResources = true;
        
    elseif( type == YieldDisplayTypes.USER_ALL_RESOURCE_OFF ) then
        Controls.ShowResources:SetCheck( false );
        mapOptions.ShowResources = false;
    end
    
end
Events.RequestYieldDisplay.Add( OnYieldDisplay );


----------------------------------------------------------------        
----------------------------------------------------------------        
function OnRecommendationChecked( bIsChecked )

	local mapOptions = GetMapOptions(Game.GetActivePlayer());
	mapOptions.HideTileRecommendations = bIsChecked;
	
	OptionsManager.SetNoTileRecommendations_Cached( bIsChecked );
	OptionsManager.CommitGameOptions(PreGame.IsHotSeatGame());
	LuaEvents.OnRecommendationCheckChanged( bIsChecked );
end
Controls.HideRecommendation:RegisterCheckHandler( OnRecommendationChecked );

----------------------------------------------------------------        
----------------------------------------------------------------   
function UpdateStrategicViewToggleTT()
	local controlInfo = GameInfo.Controls.CONTROL_TOGGLE_STRATEGIC_VIEW;
	if( controlInfo ~= nil and type(controlInfo) == "table" ) then
		local hotKey = controlInfo.HotKey;
		if( hotKey ~= nil and type(hotKey) == "string" ) then
			local keyDesc = Locale.GetHotKeyDescription(hotKey, controlInfo.CtrlDown, controlInfo.AltDown, controlInfo.ShiftDown);
			if( keyDesc ~= nil and type(keyDesc) == "string" ) then
				local sToolTip = Locale.ConvertTextKey("TXT_KEY_POP_STRATEGIC_VIEW_TT");
				Controls.StrategicViewButton:SetToolTipString(sToolTip .. " (" .. keyDesc .. ")");
			end
		end
	end
end

----------------------------------------------------------------
-- 'Active' (local human) player has changed
----------------------------------------------------------------
function OnActivePlayerChanged(iActivePlayer, iPrevActivePlayer)

	local mapOptions = GetMapOptions(iActivePlayer);
	ApplyMapOptions(mapOptions);
	UpdateOptionsPanel();
	
	if (not Controls.OptionsPanel:IsHidden()) then
		OnMapOptions();
	end
end
Events.GameplaySetActivePlayer.Add(OnActivePlayerChanged);

PopulateOverlayPulldown( Controls.OverlayDropDown );
PopulateIconPulldown( Controls.IconDropDown );

-- Force yields off at game start
UI.SetYieldVisibleMode( false );
GetMapOptions(Game.GetActivePlayer()).ShowYield = false;

UpdateOptionsPanel();
UpdateStrategicViewToggleTT();

PopulateOverlayPulldown( Controls.OverlayDropDown );
PopulateIconPulldown( Controls.IconDropDown );
UpdateOptionsPanel();
UpdateStrategicViewToggleTT();

----------------------------------------------------------------
-- AUTO END TURN TOGGLE
-- Local UI state only. The one gameplay action is the normal
-- CONTROL_ENDTURN, which is networked exactly like a manual click.
----------------------------------------------------------------
local AUTO_END_TURN_DELAY       = 0.5;    -- seconds to wait after turn start before the first attempt
local AUTO_END_TURN_POLL        = 0.5;    -- seconds between checks while waiting
local AUTO_END_TURN_RETRY       = 1.5;    -- seconds to wait after sending end-turn before trying again
local AUTO_END_TURN_KEEP_TRYING = true;   -- true = if something blocked the auto-end (production, research, idle units...),
                                          --        keep checking and end the turn as soon as it is cleared.
                                          -- false = skip auto-ending for the rest of that turn.
local AUTO_END_TURN_NO_NETPLAY  = false;  -- true = hide the button in network multiplayer
local AUTO_END_TURN_NO_HOTSEAT  = true;   -- true = never auto-end in hotseat
local AUTO_END_TURN_DEBUG       = true;   -- writes lines starting with [AutoEndTurn] to Lua.log

local g_AutoEndTurnOn    = false;         -- always starts OFF on load / new game
local g_AutoEndTurnSince = 0;             -- seconds since this turn started
local g_AutoEndTurnPoll  = 0;             -- seconds since the last check
local g_AutoEndTurnWait  = 0;             -- cooldown after sending end-turn
local g_LastBlockLogged  = nil;
local g_NoEndTurnBlock   = (EndTurnBlockingTypes and EndTurnBlockingTypes.NO_ENDTURN_BLOCKING_TYPE) or -1;

local function AutoEndTurn_Log( s )
	if AUTO_END_TURN_DEBUG then print( "[AutoEndTurn] " .. tostring( s ) ); end
end

----------------------------------------------------------------
-- Pause on pending trade deals
----------------------------------------------------------------
local g_PauseOnDealOn = false;            -- second tick box, starts OFF
local g_PendingDeals  = {};               -- [notification id] = true while that deal notification exists

-- Notification types that mean "a deal is waiting for you". Add your mod's own type here if it differs.
local g_DealNotificationTypes = {};
for _, sName in ipairs( { "NOTIFICATION_PLAYER_DEAL_RECEIVED" } ) do
	local iType = NotificationTypes[sName];
	if iType ~= nil then g_DealNotificationTypes[iType] = sName; end
end

-- Tracked all the time, so deals that arrived before you ticked the box still count.
Events.NotificationAdded.Add( function( iId, iType, sToolTip, sSummary )
	AutoEndTurn_Log( "notification " .. tostring( iId ) .. " type " .. tostring( iType ) .. ": " .. tostring( sSummary ) );
	if g_DealNotificationTypes[iType] then g_PendingDeals[iId] = true; end
end );
Events.NotificationRemoved.Add( function( iId ) g_PendingDeals[iId] = nil; end );

local function AutoEndTurn_IsDealPending()
	if next( g_PendingDeals ) ~= nil then return true; end
	-- Also ask the game about offers from other human players.
	if UI.ProposedDealExists then
		local iMe = Game.GetActivePlayer();
		for i = 0, GameDefines.MAX_MAJOR_CIVS - 1 do
			if i ~= iMe and UI.ProposedDealExists( i, iMe ) then return true; end
		end
	end
	return false;
end

local function AutoEndTurn_RefreshDealPause()
	Controls.AutoEndTurnDealCheck:SetCheck( g_PauseOnDealOn );
	Controls.AutoEndTurnDealCheck:SetToolTipString( "Pause on trade deals: "
		.. ( g_PauseOnDealOn and "[COLOR_POSITIVE_TEXT]ON[ENDCOLOR]" or "OFF" )
		.. "[NEWLINE]Auto End Turn waits while a trade deal is pending." );
end

local function AutoEndTurn_Refresh()
	local sTip;
	if g_AutoEndTurnOn then
		sTip = "Auto End Turn: [COLOR_POSITIVE_TEXT]ON[ENDCOLOR][NEWLINE]Click to turn off. Turns off automatically when a war starts.";
	else
		sTip = "Auto End Turn: OFF[NEWLINE]Click to end your turns automatically when nothing needs your attention.";
	end
	Controls.AutoEndTurnCheck:SetCheck( g_AutoEndTurnOn );   -- always force it to match our real state
	Controls.AutoEndTurnButton:SetToolTipString( sTip );
	Controls.AutoEndTurnCheck:SetToolTipString( sTip );
end

local function AutoEndTurn_SetOn( bOn, sAlert )
	if g_AutoEndTurnOn ~= bOn then
		AutoEndTurn_Log( "toggle -> " .. tostring( bOn ) .. ( sAlert and ( " (" .. sAlert .. ")" ) or "" ) );
	end
	g_AutoEndTurnOn = bOn;
	if not bOn then
		ContextPtr:ClearUpdate();
		if sAlert and Events.GameplayAlertMessage then
			Events.GameplayAlertMessage( sAlert );
		end
	end
	AutoEndTurn_Refresh();
end

local function AutoEndTurn_Stop()
	ContextPtr:ClearUpdate();
end

-- Runs only while armed (from turn start until the turn ends). Checks a couple of times a second.
local function AutoEndTurn_OnUpdate( fDTime )
	fDTime = fDTime or 0.016;
	g_AutoEndTurnSince = g_AutoEndTurnSince + fDTime;
	g_AutoEndTurnPoll  = g_AutoEndTurnPoll + fDTime;
	if g_AutoEndTurnWait > 0 then g_AutoEndTurnWait = g_AutoEndTurnWait - fDTime; end

	if g_AutoEndTurnPoll < AUTO_END_TURN_POLL then return; end
	g_AutoEndTurnPoll = 0;

	if not g_AutoEndTurnOn then AutoEndTurn_Stop(); return; end
	if g_AutoEndTurnSince < AUTO_END_TURN_DELAY then return; end

	local pPlayer = Players[Game.GetActivePlayer()];
	if pPlayer == nil or not pPlayer:IsAlive() then AutoEndTurn_Stop(); return; end

	if not pPlayer:IsTurnActive() then
		-- Turn not active yet (just started) or already over (you ended it / sent it). Give up after a few seconds.
		if g_AutoEndTurnSince > 5 then AutoEndTurn_Stop(); end
		return;
	end

	-- Anything that needs you (city production, research, policy, idle units...) = don't auto-end yet.
	local iBlock = pPlayer:GetEndTurnBlockingType();
	if iBlock ~= g_NoEndTurnBlock then
		if iBlock ~= g_LastBlockLogged then
			AutoEndTurn_Log( "blocked by type " .. tostring( iBlock ) );
			g_LastBlockLogged = iBlock;
		end
		if not AUTO_END_TURN_KEEP_TRYING then AutoEndTurn_Stop(); end
		return;
	end

	-- A trade deal is waiting: keep polling, and carry on once it is resolved.
	if g_PauseOnDealOn and AutoEndTurn_IsDealPending() then
		if g_LastBlockLogged ~= "deal" then
			AutoEndTurn_Log( "paused: trade deal pending" );
			g_LastBlockLogged = "deal";
		end
		return;
	end

	if g_AutoEndTurnWait > 0 then return; end
	AutoEndTurn_Log( "ending turn" );
	g_AutoEndTurnWait = AUTO_END_TURN_RETRY;   -- if the turn is still active after this, we simply try again
	Game.DoControl( GameInfoTypes.CONTROL_ENDTURN );
end

local function AutoEndTurn_OnTurnStart()
	if not g_AutoEndTurnOn then return; end
	if AUTO_END_TURN_NO_HOTSEAT and PreGame.IsHotSeatGame() then return; end
	g_AutoEndTurnSince = 0;
	g_AutoEndTurnPoll  = 0;
	g_AutoEndTurnWait  = 0;
	g_LastBlockLogged  = nil;
	ContextPtr:SetUpdate( AutoEndTurn_OnUpdate );
end
Events.ActivePlayerTurnStart.Add( AutoEndTurn_OnTurnStart );

-- War involving the active team (declared by you OR on you) switches it off.
local function AutoEndTurn_OnWarStateChanged( iTeam1, iTeam2, bIsAtWar )
	if not bIsAtWar or not g_AutoEndTurnOn then return; end
	local iMyTeam = Game.GetActiveTeam();
	if iTeam1 == iMyTeam or iTeam2 == iMyTeam then
		AutoEndTurn_Log( "war event: team " .. tostring( iTeam1 ) .. " vs team " .. tostring( iTeam2 ) );
		AutoEndTurn_SetOn( false, "Auto End Turn disabled: war!" );
	end
end
Events.WarStateChanged.Add( AutoEndTurn_OnWarStateChanged );

-- Hotseat / player switch: reset to off.
Events.GameplaySetActivePlayer.Add( function() AutoEndTurn_Log( "active player changed" ); g_PendingDeals = {}; AutoEndTurn_SetOn( false ); UI.RebroadcastNotifications(); end );

local function AutoEndTurn_OnClick()
	AutoEndTurn_SetOn( not g_AutoEndTurnOn );
end
Controls.AutoEndTurnButton:RegisterCallback( Mouse.eLClick, AutoEndTurn_OnClick );
-- The tick box handles its own clicks and reports its new state through the check handler (not eLClick).
Controls.AutoEndTurnCheck:RegisterCheckHandler( function( bIsChecked )
	if bIsChecked == g_AutoEndTurnOn then return; end   -- ignore echoes of our own SetCheck
	AutoEndTurn_SetOn( bIsChecked );
end );

Controls.AutoEndTurnDealCheck:RegisterCheckHandler( function( bIsChecked )
	g_PauseOnDealOn = bIsChecked;
	-- Pick up offers sent before this script was listening (e.g. after loading a save).
	if bIsChecked then UI.RebroadcastNotifications(); end
	AutoEndTurn_RefreshDealPause();
end );

-- Hide for observers (and optionally in network MP).
if PreGame.GetSlotStatus( Game.GetActivePlayer() ) == SlotStatus.SS_OBSERVER
   or ( AUTO_END_TURN_NO_NETPLAY and Game.IsNetworkMultiPlayer() ) then
	Controls.AutoEndTurnButton:SetHide( true );
	Controls.AutoEndTurnDealCheck:SetHide( true );
end

AutoEndTurn_Refresh();
AutoEndTurn_RefreshDealPause();

-- Unit Formation popup lives in GroupMove.lua
Controls.UnitFormationButton:RegisterCallback( Mouse.eLClick, function() LuaEvents.GroupMove_ToggleFormation(); end );