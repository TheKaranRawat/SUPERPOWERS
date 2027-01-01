--==========================================================
-- Tech Tree Popup
-- Re-written by bc1 using Notepad++
-- capture choose tech & steal tech popup events
-- fix escape/enter popup exit code
-- support Technology_ORPrereqTechs in addition to Technology_PrereqTechs
-- code is common except for vanila gk_mode needs to be set false
--
-- Added: fade + slide in from the bottom, fade + slide out on close
--        (Esc / Enter / right click / mouse side button)
-- Added: multiplayer / hot-seat safety and performance work (see notes in code)
-- Added: selectable easing curves for slide and fade, backdrop alpha via color
-- Added: "Close Popups" toggle that stops the "technology researched" popup (TechAwardPopup)
--==========================================================

--==========================================================
-- USER CONFIGURATION
--==========================================================
local TECH_TREE_ANIMATION = {
	Enabled           = true,	-- false = open/close instantly, no animation
	-- Fade and slide have their own timings, so the fade can be slower (or faster) than the slide.
	-- Animation is finished when the longer of the two is done. 0 = that part is instant.
	FadeInTime        = 0.5,	-- seconds for the whole panel to fade in
	FadeOutTime       = 0.5,	-- seconds for the whole panel to fade out
	SlideInTime       = 0.4,	-- seconds to slide in
	SlideOutTime      = 0.4,	-- seconds to slide out
	SlideDistance     = 720,	-- pixels the panel travels. Positive = comes up from below, negative = comes down from above
	-- Easing curves. Choices: "Smoothstep", "Smootherstep", "OutCubic", "OutQuint", "OutExpo", "InOutQuint"
	-- Closing plays the curve in reverse (out-curves become slow start, fast exit).
	SlideCurve        = "OutQuint",		-- curve for the slide
	FadeEase          = "Smootherstep",	-- curve for the fade (avoid OutExpo / OutQuint here, the fade barely reads)
	FadeCurve         = 1.0,	-- extra power applied to the fade: 1 = none; above 1 stays transparent longer then fades in late, below 1 fades in early
	BackdropSlides    = true,	-- true = the dark backdrop slides with the panel, false = it only fades (stays full screen)
	CloseOnRightClick = true,	-- right click on empty space closes the tech tree (right click on a tech still opens the Pedia)
	CloseOnSideButton1 = true,	-- mouse side button 1 (usually "Back") closes the tech tree
	CloseOnSideButton2 = false,	-- mouse side button 2 (usually "Forward") closes the tech tree
	-- Performance
	HideShineWhileAnimating = true,	-- true = the gold shine on researched techs is paused while sliding (there can be 80+ animated controls)
	TurnLabelsPerFrame = 8,			-- "N turns" labels are filled in this many per frame while sliding (each is an expensive game query)
}
--==========================================================

Events.SequenceGameInitComplete.Add(function()

include "UserInterfaceSettings"
local UserInterfaceSettings = UserInterfaceSettings

include "GameInfoCache" -- warning! booleans are true, not 1, and use iterator ONLY with table field conditions, NOT string SQL query
local GameInfo = GameInfoCache

g_UseSmallIcons = true
include "TechButtonInclude" -- includes "IconHookup"
local IconHookup = IconHookup
local GatherInfoAboutUniqueStuff = GatherInfoAboutUniqueStuff
local AddSmallButtonsToTechButton = AddSmallButtonsToTechButton
local freeString = freeString
local lockedString = lockedString

--==========================================================
-- Minor lua optimizations
--==========================================================

local abs = math.abs
local max = math.max
local min = math.min
local pairs = pairs

local ButtonPopupTypes = ButtonPopupTypes
local ContextPtr = ContextPtr
local Controls = Controls
local Events = Events
local Game = Game
local GameInfoTechnologies = GameInfo.Technologies
local GameInfoTypes = GameInfoTypes
local L = Locale.ConvertTextKey
local Locale = Locale
local Mouse = Mouse
local Network_SendResearch = Network.SendResearch
local Players = Players
local PopupPriority_InGameUtmost = PopupPriority.InGameUtmost
local Teams = Teams
local UI = UI
local UIManager = UIManager

local gk_mode = Players[0].GetNumTechsToSteal ~= nil

local g_scienceEnabled = not Game.IsOption(GameOptionTypes.GAMEOPTION_NO_SCIENCE)

local g_popupInfoType, g_stealingTechTargetPlayer
local g_stealingTechTargetPlayerID = -1

local g_techButtons = {}
local g_eraBlocks = {}

local g_maxSmallButtons = 5

local g_blockSizeX = 270	-- tech block width
local g_blockOffsetX = 64
local g_blockSpacingY = 68	-- tech block vertical spacing
local g_blockOffsetY = 32 - 5*g_blockSpacingY
local g_blockSpacingX = g_blockSizeX + 96

local g_maxTechNameLength = 22 - Locale.Length(L"TXT_KEY_TURNS")

local CloseTechTree

-- popup / animation state
local g_isShown = false	-- our context is queued in the popup manager (includes the fade-out)
local g_isClosing = false	-- fade-out in progress; the game side of the popup is already released
local g_needsFullRefresh = true	-- small buttons must be rebuilt on next open (active player changed)
local g_refreshPending = false	-- a research change arrived; refresh once on the next frame (coalesces bursts of events)

-- cached once when the buttons are built, so a refresh never has to iterate the database
local g_techIDs = {}		-- i -> techID
local g_techEraIDs = {}	-- i -> era ID of that tech (false = none)
local g_techCount = 0

-- "N turns" labels waiting to be filled in (spread over several frames while animating)
local g_pendingTurnIDs, g_pendingTurnLabels = {}, {}
local g_pendingTurnCount, g_pendingTurnNext = 0, 1

-------------------------------------------------
-- Tech Pipe Management
-------------------------------------------------

local function AddTechPipes( techPairs, pipeColor )

	local blockSpacingX = g_blockSpacingX
	local blockSpacingY = g_blockSpacingY
	local connectorEndOffsetX = g_blockOffsetX
	local connectorStartOffsetX = connectorEndOffsetX + g_blockSizeX
	local connectorOffsetY = g_blockOffsetY

	local connectorOffsetY0 = connectorOffsetY + 3
	local connectorOffsetY1 = connectorOffsetY + 10
	local connectorOffsetY2 = connectorOffsetY1 - 15
	local connectorElbowBiasX = 12
	local connectorElbowSizeX = 32+connectorElbowBiasX	-- TechPipeInstance texture width plus offest
	local connectorElbowSizeY = 42+15	-- TechPipeInstance texture height
	local connectorElbowDeltaX = 64 + connectorElbowSizeX -- 64 = width of the tech icon hanging left of the panel, so vertical pipes stay clear of it
	local connectorElbowOffsetX2 = connectorEndOffsetX - connectorElbowDeltaX
	local connectorElbowOffsetX1 = connectorElbowOffsetX2 + connectorElbowBiasX

	local function GetPipeWithoutColor()
		local pipe = {}
		ContextPtr:BuildInstanceForControl( "TechPipeInstance", pipe, Controls.TechTreeScrollPanel )
		return pipe.TechPipeIcon
	end

	local GetPipe = pipeColor and
		function()
			local pipe = GetPipeWithoutColor()
			pipe:SetColor( pipeColor )
			return pipe
		end
	or GetPipeWithoutColor

	local function GetTexturedPipe( x, y, texture )
		local pipe = GetPipe()
		pipe:SetOffsetVal( x, y )
		pipe:SetTextureAndResize( texture )
		return pipe
	end

	local function AddElbowPipe( x, y, t_x, t_y )
		local pipe = GetPipe()
		pipe:SetOffsetVal( x, y )
		pipe:SetTextureOffsetVal( t_x, t_y )
	end

	local prereq, tech, elbowX, startX, endX, startY, endY, sizeY, sizeX

	-- add straight connectors first
	for row in techPairs() do
		prereq = GameInfoTechnologies[row.PrereqTech]
		tech = GameInfoTechnologies[row.TechType]
		if tech and prereq then
			startX = prereq.GridX*blockSpacingX + connectorStartOffsetX
			endX = tech.GridX*blockSpacingX + connectorEndOffsetX

			sizeY = abs( tech.GridY - prereq.GridY )

			if sizeY > 0 then
				elbowX = endX - connectorElbowDeltaX
				-- vertical connector
				sizeY = sizeY * blockSpacingY - connectorElbowSizeY
				if sizeY > 0 then
					GetTexturedPipe( elbowX + connectorElbowBiasX, (tech.GridY + prereq.GridY) * blockSpacingY / 2 + connectorOffsetY0, "TechBranchV.dds" ):SetSizeY( sizeY )
				end
				-- horizontal end connector
				endX, sizeX = elbowX, endX - elbowX - connectorElbowSizeX
				if sizeX > 0 then
					GetTexturedPipe( elbowX + connectorElbowSizeX, tech.GridY*blockSpacingY + connectorOffsetY, "TechBranchH.dds" ):SetSizeX( sizeX )
				end
			end

			-- horizontal main connector
			if endX > startX then
				GetTexturedPipe( startX, prereq.GridY*blockSpacingY + connectorOffsetY, "TechBranchH.dds" ):SetSizeX( endX - startX )
			end
		end
	end

	-- add elbow connectors on top
	for row in techPairs() do
		prereq = GameInfoTechnologies[row.PrereqTech]
		tech = GameInfoTechnologies[row.TechType]
		if tech and prereq then
			elbowX = tech.GridX*blockSpacingX
			startY = prereq.GridY
			endY = tech.GridY

			if startY < endY then -- elbow case: prereq above, tech below (down-right turn)

				AddElbowPipe( elbowX + connectorElbowOffsetX2, startY*blockSpacingY + connectorOffsetY1, 72, 0 )	-- upper corner
				AddElbowPipe( elbowX + connectorElbowOffsetX1, endY*blockSpacingY + connectorOffsetY2 , 0, 72 )		-- lower corner

			elseif startY > endY then -- elbow case: prereq below, tech above (up-right turn)

				AddElbowPipe( elbowX + connectorElbowOffsetX1, endY*blockSpacingY + connectorOffsetY1, 0, 0 )		-- upper corner
				AddElbowPipe( elbowX + connectorElbowOffsetX2, startY*blockSpacingY + connectorOffsetY2, 72, 72 )	-- lower corner
			end
		end
	end
end

-------------------------------------------------
-- Mouse Click Management
-------------------------------------------------

local function TechSelected( techID )
	if g_isClosing then return end	-- ignore clicks while fading out
	if GameInfoTechnologies[ techID ] then
		local activePlayer = Players[ Game.GetActivePlayer() ]
		local shift = UIManager:GetShift()
		if g_stealingTechTargetPlayer then
			if activePlayer:CanResearch( techID )
				and activePlayer:GetNumTechsToSteal( g_stealingTechTargetPlayerID ) > 0
				and Teams[ g_stealingTechTargetPlayer:GetTeam() ]:IsHasTech( techID )
			then
				Network_SendResearch( techID, 0, g_stealingTechTargetPlayerID, shift )
				CloseTechTree()
			end
		else
			Network_SendResearch( techID, activePlayer:GetNumFreeTechs(), -1, shift )
			if not shift and g_popupInfoType == ButtonPopupTypes.BUTTONPOPUP_CHOOSETECH and UserInterfaceSettings.ScreenAutoClose ~= 0 then
				CloseTechTree()
			end
		end
	end
end

local function TechPedia( techID )
	local tech = GameInfoTechnologies[ techID ]
	Events.SearchForPediaEntry( tech and tech.Description )
end

local TechTooltipCall = LuaEvents.TechTooltip.Call

local function ToolTipCallback( button )
	return TechTooltipCall( button:GetVoid1() )
end

local function ToolTipSetup( button )
	button:SetToolTipCallback( ToolTipCallback )
	button:SetToolTipType( "EUI_ItemTooltip" )
end

-------------------------------------------------
-- Display Refresh
-- Performance: per-player values are fetched once per refresh (not once per tech),
-- and controls are only touched when their state actually changed.
local STATE_RESEARCHED, STATE_FREE, STATE_CURRENT, STATE_AVAILABLE, STATE_UNAVAILABLE, STATE_LOCKED = 1, 2, 3, 4, 5, 6
local g_techState = {}		-- techID -> STATE_*
local g_techClickable = {}	-- techID -> boolean
local g_techQueueText = {}	-- techID -> queue label text (nil = hidden)
local g_techTurnText = {}	-- techID -> turns label text (false = hidden)
local g_lastEra

local function RefreshDisplay( isFullRefresh, deferTurns )

	local currentEra = 0
	local activePlayer = Players[ Game.GetActivePlayer() ]
	local activeTeamTechs = Teams[ Game.GetActiveTeam() ]:GetTeamTechs()

	-- values that are the same for every tech
	local numFreeTechs = activePlayer:GetNumFreeTechs()
	local currentResearchID = activePlayer:GetCurrentResearch()
	local showTurns = g_scienceEnabled and activePlayer:GetScience() > 0
	local hasResearchQueue = activePlayer:GetLengthResearchQueue() > 1
	local stealingTeam = g_stealingTechTargetPlayer and Teams[ g_stealingTechTargetPlayer:GetTeam() ]
	local isPickingFreeTech = g_stealingTechTargetPlayer or numFreeTechs > 0

	-- anything still waiting from an earlier refresh is out of date now
	g_pendingTurnCount, g_pendingTurnNext = 0, 1

	for i = 1, g_techCount do
		local techID = g_techIDs[i]
		local thisTechButton = g_techButtons[ techID ]

		-- Rebuild the small buttons if needed
		if isFullRefresh then
			AddSmallButtonsToTechButton( thisTechButton, GameInfoTechnologies[ techID ], g_maxSmallButtons, 45 )
			g_techClickable[ techID ] = nil	-- force callbacks to be registered again
		end

		local state, turnLabel, queueText, queueUpdate, isClickable

		if activeTeamTechs:HasTech( techID ) then
		-- the active player already has this tech
			state = STATE_RESEARCHED
			-- update the era marker for this tech
			local eraID = g_techEraIDs[i]
			if eraID and currentEra < eraID then
				currentEra = eraID
			end
		else
			local canResearchThisTech = activePlayer:CanResearch( techID )

			if isPickingFreeTech then
			-- Stealing a tech or Choosing a free tech
				if canResearchThisTech and (
					( stealingTeam and stealingTeam:IsHasTech( techID ) )
					or ( not g_stealingTechTargetPlayer and ( not gk_mode or activePlayer:CanResearchForFree( techID ) ) ) )
				then
					state = STATE_FREE
					turnLabel = thisTechButton.FreeTurns
					queueText = freeString	-- update queue number to say "FREE"
					isClickable = true
				else
					state = STATE_LOCKED
				end

			-- the active player is currently researching this one
			elseif currentResearchID == techID then
				state = STATE_CURRENT
				turnLabel = thisTechButton.CurrentlyResearchingTurns
				queueUpdate = hasResearchQueue	-- update queue number if needed
				isClickable = true -- to clear research queue

			-- the active player can research this one right now if he wants
			elseif canResearchThisTech and g_scienceEnabled then
				state = STATE_AVAILABLE
				turnLabel = thisTechButton.AvailableTurns
				queueUpdate = true	-- update queue number if needed
				isClickable = true

			elseif g_scienceEnabled and activePlayer:CanEverResearch( techID ) then
			-- currently unavailable
				state = STATE_UNAVAILABLE
				queueUpdate = true	-- update queue number if needed
				turnLabel = thisTechButton.UnavailableTurns
				isClickable = true  -- shift clickable
			else
				state = STATE_LOCKED
			end
		end

		-- show only the panel for the current state
		if g_techState[ techID ] ~= state then
			g_techState[ techID ] = state
			g_techTurnText[ techID ] = nil	-- the turns label is a different control now
			thisTechButton.AlreadyResearched:SetHide( state ~= STATE_RESEARCHED )
			thisTechButton.FreeTech:SetHide( state ~= STATE_FREE )
			thisTechButton.CurrentlyResearching:SetHide( state ~= STATE_CURRENT )
			thisTechButton.Available:SetHide( state ~= STATE_AVAILABLE )
			thisTechButton.Unavailable:SetHide( state ~= STATE_UNAVAILABLE )
			thisTechButton.Locked:SetHide( state ~= STATE_LOCKED )
		end

		-- queue number
		if state == STATE_LOCKED then
			queueText = lockedString	-- have queue number say "LOCKED"
		elseif queueUpdate then
			local queuePosition = activePlayer:GetQueuePosition( techID )
			if queuePosition ~= -1 then
				queueText = queuePosition
			end
		end
		if g_techQueueText[ techID ] ~= queueText then
			g_techQueueText[ techID ] = queueText
			if queueText then
				thisTechButton.TechQueueLabel:SetText( queueText )
			end
			thisTechButton.TechQueue:SetHide( not queueText )
		end

		-- click handlers (only re-registered when clickability changes)
		isClickable = isClickable and true or false
		if g_techClickable[ techID ] ~= isClickable then
			g_techClickable[ techID ] = isClickable
			if isClickable then
				thisTechButton.TechButton:RegisterCallback( Mouse.eLClick, TechSelected )
				thisTechButton.TechIconButton:RegisterCallback( Mouse.eLClick, TechSelected )
				for buttonNum = 1, g_maxSmallButtons do
					thisTechButton[ "B"..buttonNum ]:RegisterCallback( Mouse.eLClick, TechSelected )
				end
			else
				thisTechButton.TechButton:ClearCallback( Mouse.eLClick )
				thisTechButton.TechIconButton:ClearCallback( Mouse.eLClick )
				for buttonNum = 1, g_maxSmallButtons do
					thisTechButton[ "B"..buttonNum ]:ClearCallback( Mouse.eLClick )
				end
			end
		end

		-- turns label. GetResearchTurnsLeft is the most expensive call in this function, so it is only made
		-- for techs that show it, and while the screen is sliding it is queued and spread over several frames.
		if turnLabel then
			if not showTurns then
				if g_techTurnText[ techID ] ~= false then
					g_techTurnText[ techID ] = false
					turnLabel:SetHide( true )
				end
			elseif deferTurns then
				g_pendingTurnCount = g_pendingTurnCount + 1
				g_pendingTurnIDs[ g_pendingTurnCount ] = techID
				g_pendingTurnLabels[ g_pendingTurnCount ] = turnLabel
			else
				local turnText = L( "TXT_KEY_STR_TURNS", activePlayer:GetResearchTurnsLeft( techID, true ) )
				if g_techTurnText[ techID ] ~= turnText then
					g_techTurnText[ techID ] = turnText
					turnLabel:SetText( turnText )
					turnLabel:SetHide( false )
				end
			end
		end
	end

	-- update the era panels
	if isFullRefresh or g_lastEra ~= currentEra then
		g_lastEra = currentEra
		for eraID, eraBlock in pairs( g_eraBlocks ) do
			eraBlock.OldBar:SetHide( eraID >= currentEra )
			eraBlock.CurrentBlock:SetHide( eraID ~= currentEra )
			eraBlock.CurrentTop:SetHide( eraID ~= currentEra )
			eraBlock.FutureBlock:SetHide( eraID <= currentEra )
		end
	end
end

-- Fill in up to 'limit' of the queued "N turns" labels
local function ProcessPendingTurns( limit )
	if g_pendingTurnNext > g_pendingTurnCount then return end
	local activePlayer = Players[ Game.GetActivePlayer() ]
	local last = min( g_pendingTurnCount, g_pendingTurnNext + limit - 1 )
	for i = g_pendingTurnNext, last do
		local techID = g_pendingTurnIDs[ i ]
		local turnText = L( "TXT_KEY_STR_TURNS", activePlayer:GetResearchTurnsLeft( techID, true ) )
		if g_techTurnText[ techID ] ~= turnText then
			g_techTurnText[ techID ] = turnText
			local label = g_pendingTurnLabels[ i ]
			label:SetText( turnText )
			label:SetHide( false )
		end
	end
	g_pendingTurnNext = last + 1
end

-------------------------------------------------
-- find the range of columns that each era takes
-- and add the era panels to the background
local eraBlockX = -g_blockSpacingX-32
local eraID, eraBlock, eraBlockWidth
for tech in GameInfoTechnologies() do
	eraID = GameInfoTypes[tech.Era]
	eraBlock = g_eraBlocks[eraID]
	if eraBlock then
		if tech.GridX < eraBlock.minGridX then
			eraBlock.minGridX = tech.GridX
		end
		if tech.GridX > eraBlock.maxGridX then
			eraBlock.maxGridX = tech.GridX
		end
	else
		g_eraBlocks[eraID] = { minGridX = tech.GridX, maxGridX = tech.GridX }
	end
end

for era in GameInfo.Eras() do
	eraID = era.ID
	eraBlock = g_eraBlocks[eraID]
	if eraBlock then
		ContextPtr:BuildInstanceForControl( "EraBlockInstance", eraBlock, Controls.EraStack )
		eraBlock.OldLabel:SetText( era._Name )
		eraBlock.CurrentLabel:SetText( era._Name )
		eraBlock.FutureLabel:SetText( era._Name )

		eraBlockWidth = eraBlock.maxGridX * g_blockSpacingX
		eraBlockWidth, eraBlockX = eraBlockWidth - eraBlockX, eraBlockWidth

		eraBlock.EraBlock:SetSizeX( eraBlockWidth )
		eraBlock.OldBar:SetSizeX( eraBlockWidth )
		eraBlock.OldBlock:SetSizeX( eraBlockWidth )
		eraBlock.CurrentBlock:SetSizeX( eraBlockWidth )
		eraBlock.CurrentBlock2:SetSizeX( eraBlockWidth )
		eraBlock.CurrentTop:SetSizeX( eraBlockWidth )
		eraBlock.CurrentTop1:SetSizeX( eraBlockWidth )
		eraBlock.CurrentTop2:SetSizeX( eraBlockWidth )
		eraBlock.FutureBlock:SetSizeX( eraBlockWidth )
	end
end

-------------------------------------------------
-- add the tech button pipes
-------------------------------------------------
AddTechPipes( GameInfo.Technology_PrereqTechs )
AddTechPipes( GameInfo.Technology_ORPrereqTechs, { x=1.0, y=1.0, z=0.0, w=0.5 } )

-------------------------------------------------
-- add the tech buttons
for tech in GameInfoTechnologies() do
	local thisTechButton = {}
	local techID = tech.ID
	ContextPtr:BuildInstanceForControl( "TechButtonInstance", thisTechButton, Controls.TechTreeScrollPanel )

	-- store this instance off for later
	g_techButtons[techID] = thisTechButton
	g_techCount = g_techCount + 1
	g_techIDs[g_techCount] = techID
	g_techEraIDs[g_techCount] = GameInfoTypes[tech.Era] or false

	-- add the input handler to this button
	thisTechButton.TechButton:SetVoid1( techID )
	thisTechButton.TechButton:RegisterCallback( Mouse.eRClick, TechPedia )
	thisTechButton.TechButton:SetToolTipCallback( ToolTipSetup )
	thisTechButton.TechIconButton:SetVoid1( techID )
	thisTechButton.TechIconButton:RegisterCallback( Mouse.eRClick, TechPedia )
	thisTechButton.TechIconButton:SetToolTipCallback( ToolTipSetup )

--	if g_scienceEnabled then
--		thisTechButton.TechButton:RegisterCallback( Mouse.eLClick, TechSelected )
--	end

	-- position
	thisTechButton.TechButton:SetOffsetVal( tech.GridX*g_blockSpacingX + g_blockOffsetX, tech.GridY*g_blockSpacingY + g_blockOffsetY )

	-- name
	local techName = Locale.TruncateString( tech._Name, g_maxTechNameLength, true )
	thisTechButton.AlreadyResearchedTechName:SetText( techName )
	thisTechButton.CurrentlyResearchingTechName:SetText( techName )
	thisTechButton.AvailableTechName:SetText( techName )
	thisTechButton.UnavailableTechName:SetText( techName )
	thisTechButton.LockedTechName:SetText( techName )
	thisTechButton.FreeTechName:SetText( techName )

	-- picture
	local portrait = thisTechButton.TechPortrait
	local hasIcon = IconHookup( tech.PortraitIndex, 128, tech.IconAtlas, portrait )
	if not hasIcon then
		-- custom atlas without a 128px size: show the 64px icon in the middle
		portrait:SetSizeVal( 64, 64 )
		portrait:SetOffsetVal( -32, 0 )
		hasIcon = IconHookup( tech.PortraitIndex, 64, tech.IconAtlas, portrait )
	end
	portrait:SetHide( not hasIcon )

	for buttonNum = 1, g_maxSmallButtons do
		thisTechButton["B"..buttonNum]:SetVoid1( techID )
	end
end

-------------------------------------------------
-- Resize the panel to fit the contents, and the scroll bar for the display size
-------------------------------------------------
Controls.TechTreeScrollBar:SetSizeX( Controls.TechTreeScrollPanel:GetSizeX() - 150 )
Controls.EraStack:CalculateSize()
Controls.EraStack:ReprocessAnchoring()
Controls.TechTreeScrollPanel:CalculateInternalSize()

-------------------------------------------------
-- Open / close animation
-- Driven by a per-frame update that is ONLY registered while animating.
-- The animation is purely visual (local UI): it never touches game state,
-- so it cannot cause a multiplayer desync.
-------------------------------------------------
local g_backdrop = Controls.Backdrop		-- dim layer: fades (and slides if BackdropSlides)
local g_slideRoot = Controls.SlideRoot		-- tech tree: fades and slides
local g_slideProgress = 0	-- 0 = hidden, 1 = fully shown
local g_fadeProgress = 0	-- 0 = hidden, 1 = fully shown
local g_animDir = 0		-- 1 = opening, -1 = closing, 0 = idle
local g_lastAlpha, g_lastOffset
local g_warmupFrames = 0	-- frames to wait before the clock starts (see OnUpdate)
local g_shinesHidden = false

local floor = math.floor

-- Easing curves: each maps progress 0..1 to eased 0..1 (0 -> 0, 1 -> 1)
local CURVES = {
	Smoothstep   = function( t ) return t * t * (3 - 2 * t) end,
	Smootherstep = function( t ) return t * t * t * (t * (t * 6 - 15) + 10) end,
	OutCubic     = function( t ) local u = 1 - t return 1 - u * u * u end,
	OutQuint     = function( t ) local u = 1 - t return 1 - u * u * u * u * u end,
	OutExpo      = function( t ) return t <= 0 and 0 or t >= 1 and 1 or 1 - 2 ^ (-10 * t) end,
	InOutQuint   = function( t )
		if t < 0.5 then return 16 * t * t * t * t * t end
		local u = -2 * t + 2
		return 1 - u * u * u * u * u / 2
	end,
}

-- The configuration never changes while the game runs, so it is read once here instead of every frame.
local ANIM = {
	Enabled        = TECH_TREE_ANIMATION.Enabled,
	FadeInTime     = TECH_TREE_ANIMATION.FadeInTime,
	FadeOutTime    = TECH_TREE_ANIMATION.FadeOutTime,
	SlideInTime    = TECH_TREE_ANIMATION.SlideInTime,
	SlideOutTime   = TECH_TREE_ANIMATION.SlideOutTime,
	SlideDistance  = TECH_TREE_ANIMATION.SlideDistance,
	SlideFn        = CURVES[ TECH_TREE_ANIMATION.SlideCurve ] or CURVES.Smootherstep,
	FadeFn         = CURVES[ TECH_TREE_ANIMATION.FadeEase ] or CURVES.Smootherstep,
	FadeCurve      = TECH_TREE_ANIMATION.FadeCurve,
	BackdropSlides = TECH_TREE_ANIMATION.BackdropSlides,
	HideShine      = TECH_TREE_ANIMATION.HideShineWhileAnimating,
	TurnsPerFrame  = max( 1, TECH_TREE_ANIMATION.TurnLabelsPerFrame or 8 ),
}
local MAX_FRAME_TIME = 1/20	-- a frame hitch slows the animation down a little instead of making it jump
local WARMUP_FRAMES = 2

-- The backdrop is a Box whose darkness comes from its Color attribute, which SetAlpha does not scale.
-- So its alpha is driven through the color instead.
local BACKDROP_COLOR = { x = 0, y = 0, z = 0, w = 1 }	-- r,g,b from the XML: Color="0,0,0,220"
local BACKDROP_MAX_ALPHA = 220 / 255	-- keep in sync with the alpha in the XML

local function ApplyAnimation()
	local alpha = ANIM.FadeFn( g_fadeProgress )
	local curve = ANIM.FadeCurve
	if curve and curve ~= 1 and alpha > 0 then
		alpha = alpha ^ curve
	end
	-- 128 steps are indistinguishable from a smooth fade, but they stop the control updates
	-- once the fade is nearly done (the slow tail of the curve)
	alpha = floor( alpha * 128 + 0.5 ) / 128
	local slide = ANIM.SlideFn( g_slideProgress )
	local offset = floor( (1 - slide) * ANIM.SlideDistance + 0.5 )
	if alpha ~= g_lastAlpha then
		g_lastAlpha = alpha
		BACKDROP_COLOR.w = alpha * BACKDROP_MAX_ALPHA
		g_backdrop:SetColor( BACKDROP_COLOR )
		g_slideRoot:SetAlpha( alpha )
	end
	if offset ~= g_lastOffset then
		g_lastOffset = offset
		g_slideRoot:SetOffsetVal( 0, offset )
		g_backdrop:SetOffsetVal( 0, ANIM.BackdropSlides and offset or 0 )
	end
end

local function SetProgress( value )
	g_slideProgress = value
	g_fadeProgress = value
end

-- The gold shine on every researched tech is a masked, scrolling texture that is redrawn every frame.
-- It is paused while the screen moves, when nobody could see it anyway.
local function SetShinesHidden( hide )
	if hide == g_shinesHidden then return end
	g_shinesHidden = hide
	for i = 1, g_techCount do
		local shine = g_techButtons[ g_techIDs[i] ].GoldShine
		if shine then
			shine:SetHide( hide )
		end
	end
end

-- true while something still needs the per-frame update
local function IsUpdateNeeded()
	return g_animDir ~= 0 or g_refreshPending or g_pendingTurnNext <= g_pendingTurnCount
end

-- Release the game side of the popup. Safe to call more than once.
local function ReleasePopup()
	if g_popupInfoType then
		Events.SerialEventGameMessagePopupProcessed.CallImmediate( g_popupInfoType, 0 )
		g_popupInfoType = false
		UI.decTurnTimerSemaphore()
	end
	g_stealingTechTargetPlayerID, g_stealingTechTargetPlayer = -1
end

-- Remove our context from the popup manager once it is fully faded out.
local function FinishClose()
	ContextPtr:ClearUpdate()
	g_animDir = 0
	g_warmupFrames = 0
	g_refreshPending = false
	g_pendingTurnCount, g_pendingTurnNext = 0, 1
	SetProgress( 0 )
	g_isClosing = false
	SetShinesHidden( false )
	ApplyAnimation()
	if g_isShown then
		g_isShown = false
		UIManager:DequeuePopup( ContextPtr )
	end
end

-- move a 0..1 progress value toward target (1 or 0) over 'duration' seconds; 0 duration = instant
local function Step( value, target, dt, duration )
	if not duration or duration <= 0 then return target end
	if target > value then
		value = value + dt / duration
		return value > target and target or value
	else
		value = value - dt / duration
		return value < target and target or value
	end
end

local function OnUpdate( fDTime )
	-- Opening or closing does a lot of work in the very frame it starts (popup queued, screen shown for the
	-- first time, research data refreshed). That frame's long delta must not be spent on the animation, or
	-- the first visible movement would be a big jump. So the clock only starts after a couple of settled frames.
	if g_warmupFrames > 0 then
		g_warmupFrames = g_warmupFrames - 1
		return
	end

	-- research changes are collapsed into one refresh per frame (and skipped completely if we are closing)
	if g_refreshPending then
		g_refreshPending = false
		if g_isShown and not g_isClosing then
			RefreshDisplay( false, g_animDir ~= 0 )
		end
	end

	if g_animDir ~= 0 then
		if fDTime > MAX_FRAME_TIME then fDTime = MAX_FRAME_TIME end
		local target = g_animDir > 0 and 1 or 0
		local fadeTime = g_animDir > 0 and ANIM.FadeInTime or ANIM.FadeOutTime
		local slideTime = g_animDir > 0 and ANIM.SlideInTime or ANIM.SlideOutTime
		g_fadeProgress = Step( g_fadeProgress, target, fDTime, fadeTime )
		g_slideProgress = Step( g_slideProgress, target, fDTime, slideTime )
		if g_fadeProgress == target and g_slideProgress == target then
			if g_animDir < 0 then
				return FinishClose()
			end
			g_animDir = 0
			SetShinesHidden( false )
		end
		ApplyAnimation()
	end

	-- the queued "N turns" labels, a few per frame
	ProcessPendingTurns( ANIM.TurnsPerFrame )

	if not IsUpdateNeeded() then
		ContextPtr:ClearUpdate()	-- nothing runs per frame while the screen is idle
	end
end

-- Returns true if the animation completed immediately (disabled / zero time)
local function StartAnimation( dir )
	local fadeTime = dir > 0 and ANIM.FadeInTime or ANIM.FadeOutTime
	local slideTime = dir > 0 and ANIM.SlideInTime or ANIM.SlideOutTime
	if not ANIM.Enabled or ( (not fadeTime or fadeTime <= 0) and (not slideTime or slideTime <= 0) ) then
		g_animDir = 0
		SetProgress( dir > 0 and 1 or 0 )
		SetShinesHidden( false )
		ApplyAnimation()
		if not IsUpdateNeeded() then
			ContextPtr:ClearUpdate()
		end
		return true
	end
	g_animDir = dir
	g_warmupFrames = WARMUP_FRAMES
	if ANIM.HideShine then
		SetShinesHidden( true )
	end
	ContextPtr:SetUpdate( OnUpdate )
	return false
end

-------------------------------------------------
-- Close Tech Tree
-- The game side (popup processed, turn timer) is released immediately, so a
-- fade-out can never hold up the popup queue or the multiplayer turn timer.
-- instant = true skips the animation (active player change, forced hide)
-------------------------------------------------
CloseTechTree = function( instant )
	if g_isClosing and not instant then return end	-- already closing
	ReleasePopup()
	if not g_isShown then return end
	if instant then
		return FinishClose()
	end
	g_isClosing = true
	if StartAnimation( -1 ) then
		return FinishClose()
	end
end
Controls.CloseButton:RegisterCallback( Mouse.eLClick, function() return CloseTechTree() end )

-- Another popup (e.g. the Civilopedia opened by right clicking a tech) hides this context while the
-- tech tree is still logically open. Keep all state untouched while hidden and restore it on show.
local g_hiddenByOtherPopup = false
ContextPtr:SetShowHideHandler( function( isHide )
	if isHide then
		ContextPtr:ClearUpdate()	-- no per-frame updates while hidden
		g_hiddenByOtherPopup = g_isShown
	elseif g_isShown and g_hiddenByOtherPopup then
		g_hiddenByOtherPopup = false
		if g_isClosing then
			return FinishClose()	-- it was closing when hidden: finish now
		end
		-- shown again: snap to fully visible (an animation may have been interrupted)
		g_animDir = 0
		g_warmupFrames = 0
		SetProgress( 1 )
		SetShinesHidden( false )
		ApplyAnimation()
		-- catch up on anything that arrived while hidden
		if g_refreshPending then
			g_refreshPending = false
			RefreshDisplay( false, false )
		else
			ProcessPendingTurns( g_pendingTurnCount )
		end
	end
end)

-------------------------------------------------
-- Auto research
-- Picks the cheapest tech the active player can research (ties: column, row, ID).
-- The choice is sent with Network.SendResearch, the same command a mouse click sends,
-- so the game replicates it to every machine in multiplayer.
-- It never replaces a current or queued research, and leaves free / stolen techs to you.
local g_autoResearch = {}	-- playerID -> boolean (per player for hot seat; not saved)
local g_autoSent		-- last request, so it is not re-sent while still in transit

local function AutoResearch()
	local playerID = Game.GetActivePlayer()
	if not g_scienceEnabled or not g_autoResearch[ playerID ] then return false end
	local player = Players[ playerID ]
	if not player:IsAlive() or not player:IsTurnActive()
		or player:GetNumFreeTechs() > 0 or player:GetCurrentResearch() ~= -1
	then
		return false
	end

	local bestID, bestCost, bestTech
	for i = 1, g_techCount do
		local techID = g_techIDs[i]
		if player:CanResearch( techID ) then
			local cost = player:GetResearchCost( techID )
			local tech = GameInfoTechnologies[ techID ]
			if not bestID or cost < bestCost
				or ( cost == bestCost and ( tech.GridX < bestTech.GridX
					or ( tech.GridX == bestTech.GridX and ( tech.GridY < bestTech.GridY
						or ( tech.GridY == bestTech.GridY and techID < bestID ) ) ) ) )
			then
				bestID, bestCost, bestTech = techID, cost, tech
			end
		end
	end
	if not bestID then return false end

	local request = playerID .. ":" .. Game.GetGameTurn() .. ":" .. bestID
	if request ~= g_autoSent then
		g_autoSent = request
		Network_SendResearch( bestID, 0, -1, false )
	end
	return true
end

local autoResearchToolTip = "Auto research automatically picks the best techs that you can research."
	.. "[NEWLINE][NEWLINE]It never replaces your current research or queue."
	.. "[NEWLINE]Free and stolen techs are left for you to choose."
Controls.AutoResearchBox:SetToolTipString( autoResearchToolTip )
Controls.AutoResearchCheck:SetToolTipString( autoResearchToolTip )
Controls.AutoResearchCheck:SetHide( not g_scienceEnabled )
Controls.AutoResearchBox:SetHide( not g_scienceEnabled )
Controls.AutoResearchCheck:RegisterCheckHandler( function( isChecked )
	g_autoResearch[ Game.GetActivePlayer() ] = isChecked and true or false
	g_autoSent = nil
	AutoResearch()
end)

Events.ActivePlayerTurnStart.Add( AutoResearch )
Events.SerialEventResearchDirty.Add( AutoResearch )

-------------------------------------------------
-- Close Popups
-- Stops the "technology researched" popup. That popup is a separate screen, so the setting
-- is shared with it through MapModData (visible to every UI script on this machine only:
-- no game state is changed and nothing is sent over the network).
-- Read by TechAwardPopup.lua. Per player for hot seat; not saved.
local function HideAwardKey( playerID )
	return "HideTechAward" .. playerID
end

-- start unticked, even if another game was played earlier in this session
for playerID = 0, GameDefines.MAX_CIV_PLAYERS - 1 do
	MapModData[ HideAwardKey( playerID ) ] = nil
end

local closePopupsBox, closePopupsCheck = Controls.ClosePopupsBox, Controls.ClosePopupsCheck

local function SyncClosePopupsCheck()
	if closePopupsCheck then
		closePopupsCheck:SetCheck( MapModData[ HideAwardKey( Game.GetActivePlayer() ) ] == true )
	end
end

-- guarded, so an outdated TechTree.xml cannot break the rest of the screen
if closePopupsBox and closePopupsCheck then
	local toolTip = "Stops the popup that appears when you finish researching a technology."
	closePopupsBox:SetToolTipString( toolTip )
	closePopupsCheck:SetToolTipString( toolTip )
	closePopupsBox:SetHide( not g_scienceEnabled )
	closePopupsCheck:SetHide( not g_scienceEnabled )
	closePopupsCheck:RegisterCheckHandler( function( isChecked )
		MapModData[ HideAwardKey( Game.GetActivePlayer() ) ] = isChecked and true or false
	end)
end

-------------------------------------------------
-- Open Tech Tree
AddSerialEventGameMessagePopup( function( popupInfo )
	local popupType = popupInfo.Type
	local targetPlayerID
	if popupType == ButtonPopupTypes.BUTTONPOPUP_CHOOSETECH then
		targetPlayerID = -1
	elseif popupType == ButtonPopupTypes.BUTTONPOPUP_TECH_TREE or popupType == ButtonPopupTypes.BUTTONPOPUP_CHOOSE_TECH_TO_STEAL then
		targetPlayerID = gk_mode and popupInfo.Data2 or -1
	else
		return
	end

	Events.SerialEventGameMessagePopupShown( popupInfo )

	-- auto research answers the "choose research" popup without opening the screen
	if popupType == ButtonPopupTypes.BUTTONPOPUP_CHOOSETECH and not g_popupInfoType and AutoResearch() then
		Events.SerialEventGameMessagePopupProcessed.CallImmediate( popupType, 0 )
		return
	end

	if g_popupInfoType and not g_isClosing then
		-- already open: the same hotkey toggles it closed
		return CloseTechTree()
	end

	g_stealingTechTargetPlayerID = targetPlayerID
	g_stealingTechTargetPlayer = targetPlayerID and targetPlayerID >= 0 and Players[ targetPlayerID ] or nil

	g_popupInfoType = popupType
	UI.incTurnTimerSemaphore()

	if g_isShown then
		-- re-opened while fading out: our context is still queued, just fade back in from where we are
		g_isClosing = false
	else
		g_isShown = true
		SetProgress( 0 )
		ApplyAnimation()	-- start fully transparent so there is no one-frame flash
		UIManager:QueuePopup( ContextPtr, PopupPriority_InGameUtmost )
	end
	-- started before anything below can fail, so a Lua error can never leave an invisible screen on top
	StartAnimation( 1 )

	-- initialize scrollbar position
	if Controls.TechTreeScrollPanel:GetScrollValue() == 0 then
		local pPlayer = Players[Game.GetActivePlayer()]
		local techID = pPlayer:GetCurrentResearch()
		local dx = 0
		if techID < 0 then
			techID = Teams[pPlayer:GetTeam()]:GetTeamTechs():GetLastTechAcquired()
			dx = 1
		end
		local tech = GameInfoTechnologies[techID]
		local x = tech and tech.GridX
		if x then
			Controls.TechTreeScrollPanel:SetScrollValue( min(1,max(0,( (x + dx)*g_blockSpacingX/Controls.TechTreeScrollPanel:GetSizeX() - 0.5) / max(1,1/Controls.TechTreeScrollPanel:GetRatio() - 1) ) ) )
		end
	end

	local isFullRefresh = g_needsFullRefresh
	g_needsFullRefresh = false
	g_refreshPending = false
	-- while sliding, the expensive turn labels are filled in a few per frame instead of all at once
	return RefreshDisplay( isFullRefresh, g_animDir ~= 0 )
end, ButtonPopupTypes.BUTTONPOPUP_TECH_TREE, ButtonPopupTypes.BUTTONPOPUP_CHOOSETECH, ButtonPopupTypes.BUTTONPOPUP_CHOOSE_TECH_TO_STEAL )

-- Research changes happen constantly (every turn, every AI/player action that dirties research).
-- Nothing is visible while closed, and the next open does a full refresh anyway.
-- While open, a burst of events (queueing several techs, a tech being picked and the screen closing)
-- is collapsed into a single refresh on the next frame.
Events.SerialEventResearchDirty.Add( function()
	if g_isShown and not g_isClosing then
		g_refreshPending = true
		ContextPtr:SetUpdate( OnUpdate )
	end
end)

-------------------------------------------------
-- Input Processing
do
	local VK_RETURN = Keys.VK_RETURN
	local VK_ESCAPE = Keys.VK_ESCAPE
	local KeyDown = KeyEvents.KeyDown
	local RButtonUp = MouseEvents and MouseEvents.RButtonUp
	local WM_XBUTTONDOWN = 523

	ContextPtr:SetInputHandler( function( uiMsg, wParam )
		local cfg = TECH_TREE_ANIMATION
		if uiMsg == KeyDown then
			if wParam == VK_ESCAPE or wParam == VK_RETURN then
				CloseTechTree()
			end
			return true

		-- right click on empty space closes the tech screen
		-- (right clicking a tech is consumed by the tech button and opens the Pedia instead)
		elseif RButtonUp and uiMsg == RButtonUp then
			if cfg.CloseOnRightClick then
				CloseTechTree()
				return true
			end

		-- mouse side buttons close the tech screen
		elseif uiMsg == WM_XBUTTONDOWN then
			local xButton = floor( wParam / 65536 ) % 256   -- high word
			if xButton == 0 then xButton = wParam end            -- fallback if already unpacked
			if ( xButton == 1 and cfg.CloseOnSideButton1 ) or ( xButton == 2 and cfg.CloseOnSideButton2 ) then
				CloseTechTree()
				return true
			end
		end
	end)
end

-------------------------------------------------
-- Initialize active player data
-- The (expensive) rebuild of every tech's small buttons is deferred until the
-- screen is actually opened, so it does not slow down game load / player switches.
local function InitActivePlayerData()
	-- make TechButtonInclude gather info about this active player's unique units and buldings
	local civ = GameInfo.Civilizations[Players[ Game.GetActivePlayer() ]:GetCivilizationType()]
	GatherInfoAboutUniqueStuff( civ and civ.Type )
	g_needsFullRefresh = true
end
InitActivePlayerData()

Events.GameplaySetActivePlayer.Add( function()
	-- hot seat / observer switch: drop the screen at once (no animation) so the next player never sees it,
	-- and reset every cached control state because they all belong to the previous player
	CloseTechTree( true )
	g_techState, g_techClickable, g_techQueueText, g_techTurnText = {}, {}, {}, {}
	g_refreshPending = false
	g_pendingTurnCount, g_pendingTurnNext = 0, 1
	InitActivePlayerData()
	Controls.AutoResearchCheck:SetCheck( g_autoResearch[ Game.GetActivePlayer() ] == true )
	SyncClosePopupsCheck()
end)

end)