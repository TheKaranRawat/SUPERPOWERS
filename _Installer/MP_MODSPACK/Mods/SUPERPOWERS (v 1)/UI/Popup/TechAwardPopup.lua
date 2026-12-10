-------------------------------------------------
-- Technology Award Popup (compact bottom notification)
-------------------------------------------------
include( "InstanceManager" );
include( "TechButtonInclude" );

local maxSmallButtons = 4;     -- number of unlocked-item icons shown
local kTechIconSize   = 256;   -- atlas art size requested for the tech icon (256 is the largest the game has)
local kTechIconDisplay = 256;   -- size the tech icon is shown at on screen (must match TechIcon Size in the XML; the art is natively 256)
local kBonusIconSize  = 45;    -- atlas size used for the unlocked-item icons (must match B1..B4 Size in the XML; 45 / 64 / 128 are available)

-------------------------------------------------
-- Position + animation settings
-- (seconds / pixels). Set a duration to 0 to
-- disable that animation entirely.
-------------------------------------------------
-- Resting position: how many pixels the notification sits above the bottom edge of the screen
local kBottomMargin     = 100;   -- (the unlock icons hang below the panel by kBonusIconSize - kBonusOverlap, so keep this above that)

-- Panel layout
local kPanelPadX        = 20;    -- horizontal padding around the title/quote
local kPanelPadTop      = 4;     -- space between the top of the panel and the title (the text box has a little built-in space too)
local kPanelPadBottom   = -2;    -- space between the quote and the bottom of the panel (can be negative; the text box has built-in space)
local kPanelMinWidth    = 300;   -- minimum panel width
local kIconBelowTitle    = 37;    -- how far the bottom of the big icon image extends below the top of the title.
                                 -- Increase to lower the icon (towards the title), decrease to raise it.
                                 -- The icon keeps this position relative to the title however small the panel is.
local kBonusOverlap     = 16;    -- how many pixels the unlock icons overlap the bottom of the panel
local kPanelExtraTop    = 8;     -- extra panel height added at the top (the title, big icon and unlock icons do NOT move)
local kPanelExtraBottom = 8;     -- extra panel height added at the bottom (the title, big icon and unlock icons do NOT move)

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
local baseX, baseY = 0, kBottomMargin - kPanelExtraBottom;  -- resting offset (anchored bottom-center; for a bottom anchor, POSITIVE Y = up)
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
-------------------------------------------------------------------------------
function OnPopup( popupInfo )

	if popupInfo.Type ~= ButtonPopupTypes.BUTTONPOPUP_TECH_AWARD then
		return;
	end
	
	if popupInfo.Data3 == -1 then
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
		
		-- if we have one, update the tech picture
		if IconHookup( pTechInfo.PortraitIndex, kTechIconSize, pTechInfo.IconAtlas, Controls.TechIcon ) then
			Controls.TechIcon:SetHide( false );
		else
			Controls.TechIcon:SetHide( true );
		end
		
		-- Update the little icons
		techPediaSearchStrings = {};
		AddSmallButtonsToTechButton( Controls, pTechInfo, maxSmallButtons, kBonusIconSize );
		Controls.BonusStack:CalculateSize();
		Controls.BonusStack:ReprocessAnchoring();
		-- if the code ever supports first place awards add a handler here
		
		-- Tech Info
		Controls.TechHelp:SetText( Locale.ConvertTextKey( pTechInfo.Help ) );
		
		-- Size the panel to the title + quote only (the icons overlap its edges)
		Controls.TextStack:SetOffsetVal( 0, kPanelPadTop + kPanelExtraTop );
		Controls.TextStack:CalculateSize();
		Controls.TextStack:ReprocessAnchoring();
		local stackSize = Controls.TextStack:GetSize();
		local panelW = math.max( stackSize.x + 2 * kPanelPadX, kPanelMinWidth );
		local panelH = stackSize.y + kPanelPadTop + kPanelPadBottom + kPanelExtraTop + kPanelExtraBottom;

		Controls.OuterGrid:SetSizeVal( panelW, panelH );
		Controls.PanelBG:SetSizeVal( panelW - 4, panelH - 4 );     -- sits just inside the frame border
		Controls.ContinueButton:SetSizeVal( panelW, panelH );      -- click anywhere on the panel to dismiss

		-- Big tech icon: overlapping the top edge
		Controls.TechIcon:SetSizeVal( kTechIconDisplay, kTechIconDisplay );
		-- (anchored inside the top edge: negative Y moves it up)
		local iconOverlap = kPanelPadTop + kIconBelowTitle + kPanelExtraTop;  -- how much of the icon image is below the panel's top edge
		Controls.TechIcon:SetOffsetVal( 0, -(kTechIconDisplay - iconOverlap) );

		-- Unlock icons: overlapping the bottom edge
		-- (anchored inside the bottom edge: negative Y moves it down, so only kBonusOverlap stays inside the panel)
		Controls.BonusStack:SetOffsetVal( 0, kBonusOverlap + kPanelExtraBottom - kBonusIconSize );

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