-------------------------------------------------
-- Diplomacy and Advisors Buttons that float out in the screen
-------------------------------------------------
include( "TradeLogic" );

-- Remember which player we opened the deal screen for (used by Declare War)
local g_DWThem = -1;
local _OrigOpenDeal = OnOpenPlayerDealScreen;
function OnOpenPlayerDealScreen( iOtherPlayer, ... )
	g_DWThem = iOtherPlayer;
	return _OrigOpenDeal( iOtherPlayer, ... );
end

Events.OpenPlayerDealScreenEvent.Add( OnOpenPlayerDealScreen );
Controls.ModifyButton:RegisterCallback( Mouse.eLClick, OnModify );



local _OrigInputHandler = InputHandler;
local function ExtendedInputHandler( uiMsg, wParam, lParam )
	if not ContextPtr:IsHidden() then
		local close = (uiMsg == MouseEvents.RButtonUp);

		-- Side buttons (back / forward). Names are checked defensively in case this build doesn't expose them.
		if not close then
			for _, name in ipairs({ "XButton1Up", "XButton2Up", "XButton1Down", "XButton2Down" }) do
				local code = MouseEvents[name];
				if code ~= nil and uiMsg == code then close = true; break; end
			end
		end

		if close then
			OnBack();
			return true;
		end
	end
	return _OrigInputHandler( uiMsg, wParam, lParam );
end
ContextPtr:SetInputHandler( ExtendedInputHandler );

Controls.CloseButton:RegisterCallback( Mouse.eLClick, OnBack );

----------------------------------------------------------------
-- 'Active' (local human) player has changed
----------------------------------------------------------------
function OnDiploActivePlayerChanged( iActivePlayer, iPrevActivePlayer )
	if (not ContextPtr:IsHidden()) then
		OnBack();
	end
end
Events.GameplaySetActivePlayer.Add(OnDiploActivePlayerChanged);

local sgPrevCursor = 0;
----------------------------------------------------------------

-- Panels to hide while the trade screen is open (absolute paths; missing ones are skipped)
local HIDE_PANELS = {
	"/InGame/TopPanel",
	-- "/InGame/WorldView/MiniMapPanel",
	"/InGame/WorldView/UnitPanel",
	--"/InGame/WorldView/EnemyUnitPanel",
	"/InGame/WorldView/InfoCorner",
	-- "/InGame/WorldView/DiploCorner",
	--"/InGame/WorldView/ActionInfoPanel",
	--"/InGame/WorldView/NotificationPanel",
};
local g_hiddenByUs = {};

local function HideBackgroundPanels()
	g_hiddenByUs = {};
	for _, path in ipairs(HIDE_PANELS) do
		local ok, ctrl = pcall(function() return ContextPtr:LookUpControl(path); end);
		if ok and ctrl then
			print("HidePanels: found " .. path .. " hidden=" .. tostring(ctrl:IsHidden()));
			if not ctrl:IsHidden() then
				ctrl:SetHide(true);
				g_hiddenByUs[#g_hiddenByUs + 1] = ctrl;
			end
		else
			print("HidePanels: NOT found " .. path);
		end
	end
end

local function RestoreBackgroundPanels()
	for _, ctrl in ipairs(g_hiddenByUs) do
		pcall(function() ctrl:SetHide(false); end);
	end
	g_hiddenByUs = {};
end
----------------------------------------------------------------
function OnShowHide( bHide )
	if(not bHide) then
		sgPrevCursor = UIManager:SetUICursor(0);
		HideBackgroundPanels();
		LuaEvents.OpenSimpleDiploTrade();
		-- Tell the embedded stats panel which player to show
		if g_DWThem >= 0 then
			LuaEvents.LeaderStatsSetPlayer( g_DWThem, true );
		end
		LuaEvents.CivRelationsShowEmbedded();
	else
		RestoreBackgroundPanels(); 
		UIManager:SetUICursor(sgPrevCursor);
		LuaEvents.LeaderStatsHide();
		LuaEvents.CivRelationsHide();
	end
end
ContextPtr:SetShowHideHandler( OnShowHide );


----------------------------------------------------------------
----------------------------------------------------------------
function OnOpenAILeaderDiploTrade()
	-- An AI leader trade was started while we're open, close ourselves.
	if (not ContextPtr:IsHidden()) then
		OnBack();
	end
end
LuaEvents.OpenAILeaderDiploTrade.Add(OnOpenAILeaderDiploTrade);

----------------------------------------------------------------
-- Declare war on the player this screen was opened for
----------------------------------------------------------------
function OnDeclareWar()
	local pThem = Players[g_DWThem];
	if pThem == nil then
		print("DeclareWar: bad player id " .. tostring(g_DWThem));
		return;
	end
	local iUsTeam = Players[Game.GetActivePlayer()]:GetTeam();
	local iThemTeam = pThem:GetTeam();
	if Teams[iUsTeam]:CanDeclareWar(iThemTeam) then
		Network.SendChangeWar(iThemTeam, true);
		OnBack();
	else
		print("DeclareWar: CanDeclareWar returned false (us team " .. tostring(iUsTeam) .. ", them team " .. tostring(iThemTeam) .. ")");
	end
end
Controls.DeclareWarButton:RegisterCallback(Mouse.eLClick, OnDeclareWar);