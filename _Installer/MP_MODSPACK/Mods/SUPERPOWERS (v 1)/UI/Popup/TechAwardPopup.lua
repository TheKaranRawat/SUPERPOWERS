-------------------------------------------------
-- Technology Award Popup (compact bottom notification)
-------------------------------------------------
include( "InstanceManager" );
include( "TechButtonInclude" );

local maxSmallButtons = 4;     -- number of unlocked-item icons shown
local kBonusIconSize  = 45;    -- atlas size used for the unlocked-item icons (must match B1..B4 Size in the XML; 45 / 64 / 128 are available)

-------------------------------------------------
-- Big tech icon + its background frame
-------------------------------------------------
-- Civ 5 does not scale icon art, so the icon is shown at the atlas size it is requested at.
-- Use a size the tech atlas has (e.g. 45 / 64 / 80 / 128 / 214 / 256) and make sure it fits inside the frame.
local kTechIconSize    = 256;   -- size of the tech icon (atlas size = on-screen size)
local kTechIconOffsetY = -22;   -- moves the icon relative to the centre of the frame (negative = up, positive = down).
                                -- -45 keeps the round art clear of the title; lower it further (e.g. -60) to raise the icon more.
local kTechFrameW      = 300;   -- size of the TechPopupTop300.dds frame behind the icon
local kTechFrameH      = 200;
local kFrameBelowTitle = 38;    -- how far the bottom of the frame extends below the top of the title.
                                -- Increase to lower the frame (towards the title), decrease to raise it.
                                -- The frame keeps this position relative to the title however small the panel is.

-------------------------------------------------
-- Unlock icons (bottom row)
-------------------------------------------------
local kBonusOverlapPct = 0.6;   -- fraction of each unlock icon that sits inside the panel (0.5 = half in, half hanging below)
local kBonusSpacing    = -12;    -- pixels between neighbouring unlock icons. 0 = touching, negative = overlapping, positive = gaps

-------------------------------------------------
-- Drop shadows (light from the upper left)
-- Darkness is the last number of each Color in the XML.
-------------------------------------------------
local kTechShadowStepX   = 5;   -- each of the 3 tech icon shadow layers moves this much further right...
local kTechShadowStepY   = 7;   -- ...and this much further down
local kBonusShadowStepX  = 2;   -- same for the unlock icons
local kBonusShadowStepY  = 3;
local kPanelShadowInset  = 2;   -- tucks the panel shadow under the frame's edge so there is no gap
local kPanelShadowSize   = 2;   -- thickness of each panel shadow strip: 1 = 8px shadow, 2 = 16px

-------------------------------------------------
-- Position + animation settings
-- (seconds / pixels). Set a duration to 0 to
-- disable that animation entirely.
-------------------------------------------------
-- Resting position: how many pixels the panel's bottom edge sits above the bottom edge of the screen
local kBottomMargin     = 100;   -- (the unlock icons hang below the panel by about kBonusIconSize * (1 - kBonusOverlapPct), so keep this above that)

-- Panel layout
local kPanelPadX        = 20;    -- horizontal padding around the title/quote
local kPanelPadTop      = 4;     -- space between the top of the panel and the title (the text box has a little built-in space too)
local kPanelPadBottom   = 2;     -- space between the bottom of the quote and the top of the unlock icons
                                 -- (if a tech unlocks nothing, the space between the quote and the bottom of the panel)
local kPanelWidth       = 286;   -- fixed panel width, so it lines up with the header frame (TechPopupTop300.dds).
                                 -- Lower it to pull the panel in from both sides, raise it to widen it.
                                 -- The quote wraps to fit (panel width minus 2 * kPanelPadX).
                                 -- Set to 0 to size the panel to the text instead (never narrower than kPanelMinWidth).
local kPanelMinWidth    = 300;   -- minimum panel width (only used when kPanelWidth = 0)
local kPanelExtraTop    = 8;     -- extra panel height added at the top (the title and frame move down with it)

-- Full-screen invisible layer behind the popup (like the original popup's background block).
-- true  = right click / mouse side button / Esc / Enter close the popup from anywhere, but clicks don't reach the game while it is shown
-- false = the game stays clickable, but right click / side button only work while the mouse is over the panel
local kBlockGameInput   = true;

-- Auto close: seconds the popup stays on screen (after sliding in) before it slides out by itself.
-- Set to 0 to disable and require a manual close.
local AUTO_CLOSE_DELAY  = 6;

-- Slide in (comes up from the bottom)
local ANIM_IN_DURATION  = 0.45;   -- seconds
local ANIM_SLIDE_IN     = true;   -- slide up into place
local kSlideInDist      = 150;    -- pixels it travels while sliding in (starts this far below its resting spot)
local ANIM_FADE_IN      = true;   -- fade alpha in

-- Slide out (goes back down)
local ANIM_OUT_DURATION = 0.45;   -- seconds
local ANIM_SLIDE_OUT    = true;   -- slide down when closing
local kSlideOutDist     = 150;    -- pixels it travels while sliding out
local ANIM_FADE_OUT     = true;   -- fade alpha out

-- list any localized strings that we are going to need a bunch

-- I'll need these before I'm done
-- KWG: Not all these are used.  Are they referenced in the includes?
local playerID = Game.GetActivePlayer();	
local player = Players[playerID];
local civType = GameInfo.Civilizations[player:GetCivilizationType()].Type;
local activeTeamID = Game.GetActiveTeam();
local activeTeam = Teams[activeTeamID];

local storedPopupInfo = {};

GatherInfoAboutUniqueStuff( civType );

local m_PopupInfo = nil;

-------------------------------------------------------------------------------
-- Animation state
-------------------------------------------------------------------------------
local baseX, baseY = 0, kBottomMargin;  -- resting offset (anchored bottom-center; for a bottom anchor, POSITIVE Y = up)
local animProgress = 1;     -- 0 = hidden, 1 = fully shown
local animDir      = 0;     -- 1 = opening, -1 = closing, 0 = idle
local isClosing    = false;
local animDist     = 0;     -- slide distance of the animation currently playing
local animFade     = false; -- whether the animation currently playing fades
local autoTimer    = 0;     -- seconds spent fully shown (for auto close)

Controls.OuterGrid:SetOffsetVal( baseX, baseY );
Controls.InputBlock:SetHide( not kBlockGameInput );

-- Smooth S-curve (smoothstep): eases in and out
local function Ease( p )
	return p * p * (3 - 2 * p);
end

local function ApplyAnim( p )
	local e = Ease( p );
	if animFade then
		Controls.OuterGrid:SetAlpha( e );
	else
		Controls.OuterGrid:SetAlpha( 1 );
	end
	-- Lower Y moves a bottom-anchored popup down, so it sits below its resting spot while hidden
	local d = animDist * (1 - e);
	Controls.OuterGrid:SetOffsetVal( baseX, baseY - d );
end

-- Actually removes the popup (no animation)
local function FinishClose()
	isClosing = false;
	animDir = 0;
	ContextPtr:ClearUpdate();
	UIManager:DequeuePopup( ContextPtr );
end

local OnAnimUpdate;  -- forward declaration

-- Called when the slide-in is finished (or skipped).
-- The update callback is deliberately left registered so the auto close timer keeps running.
local function GetClock()
	local ok, t = pcall( function() return os.clock(); end );
	if ok then
		return t;
	end
	return nil;
end

local autoStartClock = nil;

local function FinishOpen()
	animProgress = 1;
	animDir = 0;
	ApplyAnim( 1 );
	autoTimer = 0;
	autoStartClock = GetClock();
end

OnAnimUpdate = function( fDTime )
	fDTime = fDTime or 0;

	if animDir == 0 then
		-- fully shown: count down to auto close
		if AUTO_CLOSE_DELAY > 0 and not isClosing then
			autoTimer = autoTimer + fDTime;
			local elapsed = autoTimer;
			-- also measure with the real clock (if available) in case the frame time is unreliable
			local now = GetClock();
			if now and autoStartClock then
				elapsed = math.max( elapsed, now - autoStartClock );
			end
			if elapsed >= AUTO_CLOSE_DELAY then
				OnClose();
			end
		end
		return;
	end

	local duration = ANIM_IN_DURATION;
	if animDir < 0 then
		duration = ANIM_OUT_DURATION;
	end

	if duration <= 0 then
		animProgress = (animDir > 0) and 1 or 0;
	else
		animProgress = animProgress + animDir * fDTime / duration;
	end

	if animDir > 0 and animProgress >= 1 then
		FinishOpen();
	elseif animDir < 0 and animProgress <= 0 then
		animProgress = 0;
		ApplyAnim( animProgress );
		FinishClose();
	else
		ApplyAnim( animProgress );
	end
end

local function StartOpenAnim()
	isClosing = false;
	autoTimer = 0;
	animDist = ANIM_SLIDE_IN and kSlideInDist or 0;
	animFade = ANIM_FADE_IN;

	-- Register the per-frame update for as long as the popup is shown (drives the animation and the auto close timer)
	ContextPtr:SetUpdate( OnAnimUpdate );

	if ANIM_IN_DURATION <= 0 or (animDist <= 0 and not animFade) then
		FinishOpen();
	else
		animProgress = 0;
		animDir = 1;
		ApplyAnim( 0 );  -- start hidden so there is no one-frame flash
	end
end

local function StartCloseAnim()
	if isClosing then
		return;
	end
	isClosing = true;

	local outDist = ANIM_SLIDE_OUT and kSlideOutDist or 0;
	local outFade = ANIM_FADE_OUT;

	if ANIM_OUT_DURATION <= 0 or (outDist <= 0 and not outFade) then
		FinishClose();
	else
		-- If closed mid slide-in, keep the popup where it is on screen: find the
		-- progress value on the slide-out path that gives the same offset.
		if animDir > 0 and animProgress < 1 and animDist > 0 and outDist > 0 then
			local d = animDist * (1 - Ease( animProgress ));
			local newE = 1 - math.min( d / outDist, 1 );
			animProgress = 0.5 - math.sin( math.asin( 1 - 2 * newE ) / 3 );  -- inverse smoothstep
		end
		animDist = outDist;
		animFade = outFade;
		animDir = -1;  -- the update callback is already registered; it plays the slide-out
	end
end

-------------------------------------------------------------------------------
-- Drop shadow helpers
-------------------------------------------------------------------------------
-- Fills the unlock buttons exactly as before, while noting which icon the include puts on each one,
-- so the same art can be put on that button's shadows. The include only ever sees the real buttons.
local function AddButtonsWithShadows( pTechInfo )
	local icons = {};
	local realIconHookup = IconHookup;
	IconHookup = function( index, size, atlas, control )
		icons[control] = { index, size, atlas };
		return realIconHookup( index, size, atlas, control );
	end

	AddSmallButtonsToTechButton( Controls, pTechInfo, maxSmallButtons, kBonusIconSize );
	IconHookup = realIconHookup;

	for i = 1, maxSmallButtons do
		local icon = icons[ Controls["B" .. i] ];
		for layer = 1, 3 do
			local shadow = Controls["BS" .. layer .. "_" .. i];
			if icon and not Controls["B" .. i]:IsHidden() then
				realIconHookup( icon[1], icon[2], icon[3], shadow );
				shadow:SetHide( false );
			else
				shadow:SetHide( true );
			end
		end
	end
end

local function LayoutShadows( panelW, panelH )
	local right  = panelW - kPanelShadowInset;
	local bottom = panelH - kPanelShadowInset;
	local s = kPanelShadowSize;
	for k = 1, 8 do
		-- the diagonal offsets make the corner meet cleanly without doubling up
		Controls["PR" .. k]:SetSizeVal( s, bottom );
		Controls["PR" .. k]:SetOffsetVal( right + (k - 1) * s, k * s );
		Controls["PB" .. k]:SetSizeVal( right, s );
		Controls["PB" .. k]:SetOffsetVal( (k - 1) * s, bottom + (k - 1) * s );
	end

	for layer = 1, 3 do
		Controls["TS" .. layer]:SetOffsetVal( layer * kTechShadowStepX,
		                                      kTechIconOffsetY + layer * kTechShadowStepY );
	end
end

-------------------------------------------------------------------------------
-- Lays out the visible unlock icons in a row using kBonusSpacing.
-- Returns how many icons are shown.
-------------------------------------------------------------------------------
local function LayoutBonusRow()
	local visible = {};
	for i = 1, maxSmallButtons do
		local button = Controls["B" .. i];
		if button and not button:IsHidden() then
			table.insert( visible, { button = button, slot = i } );
		end
	end

	local count = #visible;
	local step = kBonusIconSize + kBonusSpacing;
	for i, entry in ipairs( visible ) do
		local x = (i - 1) * step;
		entry.button:SetSizeVal( kBonusIconSize, kBonusIconSize );
		entry.button:SetOffsetVal( x, 0 );
		for layer = 1, 3 do
			local shadow = Controls["BS" .. layer .. "_" .. entry.slot];
			shadow:SetSizeVal( kBonusIconSize, kBonusIconSize );
			shadow:SetOffsetVal( x + layer * kBonusShadowStepX, layer * kBonusShadowStepY );
		end
	end

	local rowW = 1;
	if count > 0 then
		rowW = count * kBonusIconSize + (count - 1) * kBonusSpacing;
	end
	Controls.BonusRow:SetSizeVal( math.max( rowW, 1 ), kBonusIconSize );
	Controls.BonusRow:SetHide( count == 0 );

	return count;
end

-------------------------------------------------------------------------------
-------------------------------------------------------------------------------
function OnPopup( popupInfo )

	if popupInfo.Type ~= ButtonPopupTypes.BUTTONPOPUP_TECH_AWARD then
		return;
	end
	
	if popupInfo.Data3 == -1 then
		return;
	end

	-- "Close Popups" ticked in the tech tree: report the popup as shown and handled without queuing it.
	-- This screen is never shown, so the turn timer is never held. Local UI only (multiplayer safe).
	if MapModData[ "HideTechAward" .. Game.GetActivePlayer() ] == true then
		Events.SerialEventGameMessagePopupShown( popupInfo );
		Events.SerialEventGameMessagePopupProcessed.CallImmediate( ButtonPopupTypes.BUTTONPOPUP_TECH_AWARD, 0 );
		return;
	end

	m_PopupInfo = popupInfo;

	local pTechInfo = GameInfo.Technologies[popupInfo.Data3];
	if pTechInfo == nil then
		return;
	end

	storedPopupInfo = popupInfo;

  	RefreshDisplay( pTechInfo );
  	
	UIManager:QueuePopup( ContextPtr, PopupPriority.TechAward );
end
Events.SerialEventGameMessagePopup.Add( OnPopup );


-------------------------------------------------------------------------------
-------------------------------------------------------------------------------
function RefreshDisplay( pTechInfo )
	if pTechInfo then
	
		local playerID = Game.GetActivePlayer();	
		local player = Players[playerID];
		
		-- Tech Name
		Controls.TechName:SetText( Locale.ConvertTextKey( pTechInfo.Description ) );
		
		-- Tech Quote
		Controls.TechQuote:SetText( Locale.ConvertTextKey( pTechInfo.Quote ) );
		
		-- if we have one, update the tech picture (the frame behind it is always shown)
		Controls.TechIcon:SetSizeVal( kTechIconSize, kTechIconSize );
		local hasIcon = IconHookup( pTechInfo.PortraitIndex, kTechIconSize, pTechInfo.IconAtlas, Controls.TechIcon );
		Controls.TechIcon:SetHide( not hasIcon );
		for layer = 1, 3 do
			local shadow = Controls["TS" .. layer];
			shadow:SetSizeVal( kTechIconSize, kTechIconSize );
			IconHookup( pTechInfo.PortraitIndex, kTechIconSize, pTechInfo.IconAtlas, shadow );
			shadow:SetHide( not hasIcon );
		end
		
		-- Update the little icons
		techPediaSearchStrings = {};
		AddButtonsWithShadows( pTechInfo );
		local bonusCount = LayoutBonusRow();
		-- if the code ever supports first place awards add a handler here
		
		-- Tech Info
		Controls.TechHelp:SetText( Locale.ConvertTextKey( pTechInfo.Help ) );
		
		-- How much of each unlock icon sits inside the panel (reserved below the quote so they never cover the text)
		local bonusInside = 0;
		if bonusCount > 0 then
			bonusInside = math.floor( kBonusIconSize * kBonusOverlapPct + 0.5 );
		end

		-- Size the panel to the title + quote, plus room for the top half of the unlock icons
		-- With a fixed width, wrap the quote so it fits inside the panel
		if kPanelWidth > 0 then
			local wrapW = math.max( kPanelWidth - 2 * kPanelPadX, 50 );
			Controls.TechQuote:SetWrapWidth( wrapW );
			Controls.TechHelp:SetWrapWidth( wrapW );
		end

		Controls.TextStack:SetOffsetVal( 0, kPanelPadTop + kPanelExtraTop );
		Controls.TextStack:CalculateSize();
		Controls.TextStack:ReprocessAnchoring();
		local stackSize = Controls.TextStack:GetSize();
		local panelW;
		if kPanelWidth > 0 then
			panelW = kPanelWidth;
		else
			panelW = math.max( stackSize.x + 2 * kPanelPadX, kPanelMinWidth );
		end
		local panelH = kPanelExtraTop + kPanelPadTop + stackSize.y + kPanelPadBottom + bonusInside;

		Controls.OuterGrid:SetSizeVal( panelW, panelH );
		Controls.PanelBG:SetSizeVal( panelW - 6, panelH - 8 );     -- sits just inside the frame border
		Controls.ContinueButton:SetSizeVal( panelW, panelH );      -- click anywhere on the panel to dismiss

		-- Big tech icon frame: overlapping the top edge
		-- (anchored inside the top edge: negative Y moves it up)
		Controls.TechFrame:SetSizeVal( kTechFrameW, kTechFrameH );
		local frameOverlap = kPanelPadTop + kPanelExtraTop + kFrameBelowTitle;  -- how much of the frame is below the panel's top edge
		Controls.TechFrame:SetOffsetVal( 0, -(kTechFrameH - frameOverlap) );
		Controls.TechIcon:SetOffsetVal( 0, kTechIconOffsetY );                  -- centered in the frame, nudged by kTechIconOffsetY

		LayoutShadows( panelW, panelH );

		-- Unlock icons: overlapping the bottom edge
		-- (anchored inside the bottom edge: negative Y moves it down, so only bonusInside stays inside the panel)
		Controls.BonusRow:SetOffsetVal( 0, bonusInside - kBonusIconSize );

		Controls.OuterGrid:ReprocessAnchoring();
	end	
end


-------------------------------------------------------------------------------
-------------------------------------------------------------------------------
function OnContinueButtonClicked ()
	OnClose();
end
Controls.ContinueButton:RegisterCallback( Mouse.eLClick, OnContinueButtonClicked );

-------------------------------------------------------------------------------
-- Animated close (slides/fades out, then dequeues)
-------------------------------------------------------------------------------
function OnClose()
    StartCloseAnim();
end
Controls.CloseButton:RegisterCallback( Mouse.eLClick, OnClose );


-------------------------------------------------------------------------------
-------------------------------------------------------------------------------
function InputHandler( uiMsg, wParam, lParam )
    if uiMsg == KeyEvents.KeyDown then
        if wParam == Keys.VK_ESCAPE or wParam == Keys.VK_RETURN then
            OnClose();
            return true;
        end

    -- right click closes the screen
    --elseif uiMsg == MouseEvents.RButtonUp then
    --    OnClose();
    --    return true;

    -- mouse side button closes the screen
    elseif uiMsg == 523 then   -- WM_XBUTTONDOWN
        local xButton = math.floor( wParam / 65536 ) % 256   -- high word
        if xButton == 0 then xButton = wParam end            -- fallback if already unpacked
        if xButton == 1 then   -- same button as the other screens; use 1 for the other one
            OnClose();
            return true;
        end
    end
end
ContextPtr:SetInputHandler( InputHandler );


-------------------------------------------------------------------------------
-------------------------------------------------------------------------------
function ShowHideHandler( bIsHide, bInitState )

    if( not bInitState ) then
        if( not bIsHide ) then
        	UI.incTurnTimerSemaphore();
        	Events.SerialEventGameMessagePopupShown(m_PopupInfo);
        	StartOpenAnim();
        else
            UI.decTurnTimerSemaphore();
            Events.SerialEventGameMessagePopupProcessed.CallImmediate(ButtonPopupTypes.BUTTONPOPUP_TECH_AWARD, 0);

            -- reset everything so the next show starts clean
            ContextPtr:ClearUpdate();
            animDir = 0;
            isClosing = false;
            animProgress = 1;
            ApplyAnim( 1 );
        end
    end
end
ContextPtr:SetShowHideHandler( ShowHideHandler );

----------------------------------------------------------------
-- 'Active' (local human) player has changed
----------------------------------------------------------------
function OnTechAwardActivePlayerChanged( iActivePlayer, iPrevActivePlayer )
	playerID = Game.GetActivePlayer();	
	player = Players[playerID];
	civType = GameInfo.Civilizations[player:GetCivilizationType()].Type;
	activeTeamID = Game.GetActiveTeam();
	activeTeam = Teams[activeTeamID];
	
	GatherInfoAboutUniqueStuff( civType );
	
	-- Make sure its closed so the next player doesn't see the previous players popup.
	-- Skip the animation here so it's gone instantly.
	FinishClose();
end

Events.GameplaySetActivePlayer.Add(OnTechAwardActivePlayerChanged);