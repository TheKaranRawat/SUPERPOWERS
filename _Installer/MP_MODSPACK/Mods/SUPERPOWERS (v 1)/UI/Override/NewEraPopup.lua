-------------------------------------------------
-- New Era Popup (non-blocking slide-in from the left)
-- UI only: it changes no game state and sends nothing over the network.
-------------------------------------------------

-- Settings (times are in seconds)
local SLIDE_IN_TIME  = 0.5;
local HOLD_TIME      = 6.0;
local SLIDE_OUT_TIME = 0.5;

local PANEL_WIDTH = 334;	-- must match the Grid width in the XML
local REST_X      = -30;	-- resting X: negative keeps that many pixels off screen
local OFFSET_Y    = 0;		-- must match the Grid Y offset in the XML

local ERA_IMAGES = {
	ERA_CLASSICAL   = "Art/Images/Era/1_classical.dds",
	ERA_MEDIEVAL    = "Art/Images/Era/2_medieval.dds",
	ERA_RENAISSANCE = "Art/Images/Era/3_renaissance.dds",
	ERA_INDUSTRIAL  = "Art/Images/Era/4_industrial.dds",
	ERA_MODERN      = "Art/Images/Era/5_modern.dds",
	ERA_WORLDWAR    = "Art/Images/Era/6_worldwar.dds",
	ERA_POSTMODERN  = "Art/Images/Era/7_atomic.dds",
	ERA_INFORMATION = "Art/Images/Era/8_information.dds",
	ERA_FUTURE      = "Art/Images/Era/9_future.dds",
};

local m_Time = 0;
local m_bOnTop = false;

-------------------------------------------------
-- Later controls draw on top, so move the panel to the end of /InGame
-- to put it above the alert messages. Only needed once.
-------------------------------------------------
local function BringToTop()
	if m_bOnTop then return; end
	local root = ContextPtr:LookUpControl( "/InGame" );
	if root then
		Controls.Panel:ChangeParent( root );
		m_bOnTop = true;
	end
end

-------------------------------------------------
-- 0 = fully off screen, 1 = fully on screen
-------------------------------------------------
local function SetSlide( fShown )
	local iHidden = -(PANEL_WIDTH + 60);	-- extra 60 hides the ornament and shadow
	Controls.Panel:SetOffsetVal( math.floor( iHidden + (REST_X - iHidden) * fShown ), OFFSET_Y );
end

-------------------------------------------------
-------------------------------------------------
local function Close()
	ContextPtr:ClearUpdate();
	ContextPtr:SetHide( true );
	Controls.Panel:SetHide( true );	-- no longer inside this context
	Controls.EraImage:UnloadTexture();
end

-------------------------------------------------
-- Runs every frame, but only while the image is up
-------------------------------------------------
local function OnUpdate( fDTime )
	-- cap long frames so a loading hitch doesn't skip the slide
	m_Time = m_Time + math.min( fDTime, 0.1 );

	local fOutStart = SLIDE_IN_TIME + HOLD_TIME;

	if m_Time < SLIDE_IN_TIME then
		local t = 1 - m_Time / SLIDE_IN_TIME;
		SetSlide( 1 - t * t );		-- ease out
	elseif m_Time < fOutStart then
		SetSlide( 1 );
	elseif m_Time < fOutStart + SLIDE_OUT_TIME then
		local t = (m_Time - fOutStart) / SLIDE_OUT_TIME;
		SetSlide( 1 - t * t );		-- ease in
	else
		Close();
	end
end

-------------------------------------------------
-- On Popup
-------------------------------------------------
local function OnPopup( popupInfo )

	if popupInfo.Type ~= ButtonPopupTypes.BUTTONPOPUP_NEW_ERA then
		return;
	end

	local era = GameInfo.Eras[popupInfo.Data1];
	local strImage = era and ERA_IMAGES[era.Type];

	if strImage then
		m_Time = 0;
		BringToTop();
		Controls.Panel:SetHide( false );
		SetSlide( 0 );
		Controls.EraImage:UnloadTexture();
		Controls.EraImage:SetTexture( strImage );
		Controls.TitleLabel:LocalizeAndSetText( era.Description );
		ContextPtr:SetHide( false );
		ContextPtr:SetUpdate( OnUpdate );
	end

	-- We never block the game, so tell it straight away that the popup is dealt with
	Events.SerialEventGameMessagePopupShown( popupInfo );
	Events.SerialEventGameMessagePopupProcessed.CallImmediate( ButtonPopupTypes.BUTTONPOPUP_NEW_ERA, 0 );
end
Events.SerialEventGameMessagePopup.Add( OnPopup );

-- Hotseat: don't leave one player's image up for the next player
Events.GameplaySetActivePlayer.Add( Close );

ContextPtr:SetHide( true );