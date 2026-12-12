-------------------------------------------------
-- Great Work popup (slides/fades in from the bottom)
-------------------------------------------------

include( "IconSupport" );
include( "InfoTooltipInclude" );
include( "CommonBehaviors" );

-------------------------------------------------
-- Position + animation settings
-- (seconds / pixels). Set a duration to 0 to
-- disable that animation entirely.
-------------------------------------------------
-- Resting offset of the window (must match the Window Offset in the XML; anchored centre, POSITIVE Y = down)
local kBaseX = 0;
local kBaseY = 26;

-- Slide in (comes up from the bottom)
local ANIM_IN_DURATION  = 0.45;   -- seconds
local ANIM_SLIDE_IN     = true;   -- slide up into place
local kSlideInDist      = 200;    -- pixels it travels while sliding in (starts this far below its resting spot)
local ANIM_FADE_IN      = true;   -- fade alpha in

-- Slide out (goes back down)
local ANIM_OUT_DURATION = 0.45;   -- seconds
local ANIM_SLIDE_OUT    = true;   -- slide down when closing
local kSlideOutDist     = 200;    -- pixels it travels while sliding out
local ANIM_FADE_OUT     = true;   -- fade alpha out

-- Also fade the full-screen dimming background together with the window
local kFadeBackground   = true;

-- Closing inputs
local kCloseOnRightClick  = true;  -- right click anywhere closes the popup
local kCloseOnSideButton  = true;  -- mouse side button closes the popup
local kSideButton         = 1;     -- which side button: 1 = back (same as the other screens), 2 = forward

-------------------------------------------------

local iconTextureOffsets = 
{
	GREAT_WORK_ART = {u = 128 , v = 0 },
	GREAT_WORK_MUSIC = {u = 0 ,v = 128 },
	GREAT_WORK_LITERATURE = {u = 128 ,v = 128 },
}

local g_PopupInfo = nil;
local g_AnimUpdate = nil;   -- the splash image zoom effect

local gwsWidth, gwsHeight = Controls.GreatWorkSplash:GetSizeVal();
local windowWidth, windowHeight = Controls.Window:GetSizeVal();


local deltaWidth = windowWidth - gwsWidth;
local deltaHeight = windowHeight - gwsHeight;

-------------------------------------------------------------------------------
-- Slide / fade animation state
-------------------------------------------------------------------------------
local animProgress = 1;     -- 0 = hidden, 1 = fully shown
local animDir      = 0;     -- 1 = opening, -1 = closing, 0 = idle
local isClosing    = false;
local animDist     = 0;     -- slide distance of the animation currently playing
local animFade     = false; -- whether the animation currently playing fades

Controls.Window:SetOffsetVal( kBaseX, kBaseY );

-- Smooth S-curve (smoothstep): eases in and out
local function Ease( p )
	return p * p * (3 - 2 * p);
end

local function ApplyAnim( p )
	local e = Ease( p );
	local alpha = 1;
	if animFade then
		alpha = e;
	end
	Controls.Window:SetAlpha( alpha );
	if kFadeBackground then
		Controls.BGBlock:SetAlpha( alpha );
	else
		Controls.BGBlock:SetAlpha( 1 );
	end
	-- Centre anchor: higher Y moves the window down, so it sits below its resting spot while hidden
	local d = animDist * (1 - e);
	Controls.Window:SetOffsetVal( kBaseX, kBaseY + d );
end

-- Actually removes the popup (no animation)
local function FinishClose()
	isClosing = false;
	animDir = 0;
	ContextPtr:ClearUpdate();
	UIManager:DequeuePopup( ContextPtr );
end

-- Per-frame update: drives the slide/fade and the splash zoom effect together
local function OnUpdate( fDTime )
	fDTime = fDTime or 0;

	-- Splash image zoom
	if g_AnimUpdate ~= nil then
		if g_AnimUpdate( fDTime ) == true then
			g_AnimUpdate = nil;
		end
	end

	-- Slide / fade
	if animDir ~= 0 then
		local duration = (animDir > 0) and ANIM_IN_DURATION or ANIM_OUT_DURATION;
		if duration <= 0 then
			animProgress = (animDir > 0) and 1 or 0;
		else
			animProgress = animProgress + animDir * fDTime / duration;
		end

		if animDir > 0 and animProgress >= 1 then
			animProgress = 1;
			animDir = 0;
			ApplyAnim( 1 );
		elseif animDir < 0 and animProgress <= 0 then
			animProgress = 0;
			ApplyAnim( 0 );
			FinishClose();
			return;
		else
			ApplyAnim( animProgress );
		end
	end

	-- Nothing left to animate
	if animDir == 0 and g_AnimUpdate == nil then
		ContextPtr:ClearUpdate();
	end
end

local function StartOpenAnim()
	isClosing = false;
	animDist = ANIM_SLIDE_IN and kSlideInDist or 0;
	animFade = ANIM_FADE_IN;

	if ANIM_IN_DURATION <= 0 or (animDist <= 0 and not animFade) then
		animProgress = 1;
		animDir = 0;
		ApplyAnim( 1 );
	else
		animProgress = 0;
		animDir = 1;
		ApplyAnim( 0 );  -- start hidden so there is no one-frame flash
	end

	ContextPtr:SetUpdate( OnUpdate );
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
		return;
	end

	-- If closed mid slide-in, keep the window where it is on screen: find the
	-- progress value on the slide-out path that gives the same offset.
	if animDir > 0 and animProgress < 1 and animDist > 0 and outDist > 0 then
		local d = animDist * (1 - Ease( animProgress ));
		local newE = 1 - math.min( d / outDist, 1 );
		animProgress = 0.5 - math.sin( math.asin( 1 - 2 * newE ) / 3 );  -- inverse smoothstep
	end
	animDist = outDist;
	animFade = outFade;
	animDir = -1;

	-- The update may have been cleared after the slide-in finished, so register it again
	ContextPtr:SetUpdate( OnUpdate );
end

-------------------------------------------------
-- On Popup
-------------------------------------------------
function OnPopup( popupInfo )

	if( popupInfo.Type ~= ButtonPopupTypes.BUTTONPOPUP_GREAT_WORK_COMPLETED_ACTIVE_PLAYER ) then
		return;
	end
	
	g_PopupInfo = popupInfo;
		  
	-- If the priority is PopupPriority.Default, then use our default, else just pass it through
	local iPriority = popupInfo.Priority;
	if (iPriority == PopupPriority.Default) then 
		iPriority = PopupPriority.GreatWorkPopup;
	end
	
	UIManager:QueuePopup( ContextPtr, iPriority );
	
end
Events.SerialEventGameMessagePopup.Add( OnPopup );

-------------------------------------------------------------------------------
-- Animated close (slides/fades out, then dequeues)
-------------------------------------------------------------------------------
function OnClose()
	StartCloseAnim();
end
Controls.CloseButton:RegisterCallback( Mouse.eLClick, OnClose);


-------------------------------------------------------------------------------
-------------------------------------------------------------------------------
function InputHandler( uiMsg, wParam, lParam )
	if uiMsg == KeyEvents.KeyDown then
		if wParam == Keys.VK_ESCAPE or wParam == Keys.VK_RETURN then
			OnClose();
			return true;
		end

	-- right click closes the screen
	elseif uiMsg == MouseEvents.RButtonUp then
		if kCloseOnRightClick then
			OnClose();
			return true;
		end

	-- mouse side button closes the screen
	elseif uiMsg == 523 then   -- WM_XBUTTONDOWN
		if kCloseOnSideButton then
			local xButton = math.floor( wParam / 65536 ) % 256   -- high word
			if xButton == 0 then xButton = wParam end            -- fallback if already unpacked
			if xButton == kSideButton then
				OnClose();
				return true;
			end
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
        	Events.SerialEventGameMessagePopupShown(g_PopupInfo);
        	
			local iGWIndex;
			local eGWType;
			local greatWork;

			iGWIndex = g_PopupInfo.Data1;
			
			if (iGWIndex ~= -1) then
				eGWType = Game.GetGreatWorkType(iGWIndex);
			else
				eGWType = g_PopupInfo.Data2;
			end
			
			greatWork = GameInfo.GreatWorks[eGWType];
		        
			local greatWorkImage = greatWork.Image;
			if(greatWorkImage == nil) then
    			greatWorkImage = "GW_Starry_Night.dds"
			end
			
			local textureOffset = iconTextureOffsets[greatWork.GreatWorkClassType];

			if(textureOffset ~= nil) then
				Controls.TopIcon:SetTextureOffsetVal(textureOffset.u, textureOffset.v);
			end
			
			Controls.GreatWorkSplash:SetTextureAndResize(greatWorkImage);
			
			m_fOriginalSizeX, m_fOriginalSizeY = Controls.GreatWorkSplash:GetSizeVal();
		  	
			Controls.Window:SetSizeVal(m_fOriginalSizeX + deltaWidth, m_fOriginalSizeY + deltaHeight);
			Controls.GreatWorkSplashClip:SetSizeVal(m_fOriginalSizeX, m_fOriginalSizeY);


			g_AnimUpdate = ZoomOutEffect{
				SplashControl = Controls.GreatWorkSplash, 
				ScaleFactor = 0.5,
				AnimSeconds = 5
			};
			
			local lcMaxWidth = m_fOriginalSizeX + deltaWidth - 34;
			Controls.LowerCaption:SetWrapWidth(lcMaxWidth);
			    
			if (not greatWork.ArchaeologyOnly) then
   				Controls.Title:LocalizeAndSetText(Game.GetGreatWorkArtist(iGWIndex));
   			else
   				Controls.Title:LocalizeAndSetText("TXT_KEY_GREAT_WORK_POPUP_WRITTEN_ARTIFACT");
   			end
   			Controls.LowerCaption:LocalizeAndSetText(greatWork.Description);
		   	
   			local lcWidth, lcHeight = Controls.LowerCaption:GetSizeVal();
			local lbcWidth, lcbHeight = Controls.LowerCaptionFrame:GetSizeVal();

			local lcNewWidth = math.min(lcWidth + 100, lcMaxWidth);
			local lcNewHeight = lcHeight + 20;
		
			Controls.LowerCaptionFrame:SetSizeVal(lcNewWidth, lcNewHeight);
			Controls.LowerCaptionFrame:SetDisabled(true);

			Controls.LowerCaptionFrame:ReprocessAnchoring();
			
			Controls.GreatWorkSplashClip:ReprocessAnchoring();
			
			Controls.GreatWorkSplashContainer:SetSizeVal(m_fOriginalSizeX, m_fOriginalSizeY);
			Controls.GreatWorkSplashContainer:ReprocessAnchoring();
				
   			if(greatWork.Quote ~= nil) then
   				Controls.Quote:LocalizeAndSetText(greatWork.Quote);
				Controls.Quote:SetHide(false);
   			else
   				Controls.Quote:SetHide(true);
   			end

			-- Slide/fade in (also starts the per-frame update that runs the zoom effect)
			StartOpenAnim();
        else
            UI.decTurnTimerSemaphore();
            if(g_PopupInfo ~= nil) then
				Events.SerialEventGameMessagePopupProcessed.CallImmediate(g_PopupInfo.Type, 0);
            end
            
            ContextPtr:ClearUpdate();
			g_AnimUpdate = nil;
			Controls.GreatWorkSplash:UnloadTexture();

			-- reset everything so the next show starts clean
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
-- Close instantly (no animation) so the next player doesn't see it.
----------------------------------------------------------------
Events.GameplaySetActivePlayer.Add( function()
	FinishClose();
end );