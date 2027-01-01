------------------------------------------------------
-- City View (simplified)
-- based on bc1's EUI city view for Brave New World
-- changes: no hex highlighting, no advisor icons, no dead code,
--          fewer per-update lookups, server-authoritative specialist
--          slots and multiplayer-safe UI actions
-- compatible with CSD, JFD's Piety & Prestige, Communitas
--
-- this revision:
--   * dragging items in the production queue only refreshes the queue
--     strip while the mouse button is held, the full refresh (selection
--     lists, buildings, plot buttons...) runs once after the drop
--   * every panel update is isolated, one failing panel can't blank the screen
--   * extra nil / stale-state guards, multiplayer turn guards on all actions
------------------------------------------------------
------------------------------------------------------
-- PUPPET BUTTON: user configuration
------------------------------------------------------
-- Icon of any tech or unit, by its database Type, e.g.
-- "TECH_IRON_WORKING", "TECH_CIVIL_SERVICE", "UNIT_SWORDSMAN", "UNIT_GREAT_GENERAL"
-- (not a local: the city view function is close to Lua's variable limits)
PUPPET_BUTTON_ICON = "TECH_IRON_WORKING"
LIBERATE_BUTTON_ICON = "TECH_PHILOSOPHY"

------------------------------------------------------
-- AUTO-FILL SPECIALISTS: user configuration
------------------------------------------------------
local AUTOFILL_CONFIG = {
	-- every flagged city is checked once per N turns (cities are staggered
	-- by city ID, so only ~1/N of them are processed on any given turn)
	CHECK_EVERY_N_TURNS = 3,
	-- upper limit for specialists of ALL types together, as a percentage of
	-- the city's population (rounded down). Existing specialists count too.
	MAX_POPULATION_PERCENT = 30,
	-- remember the toggles in the savegame (UI-side data, never synced)
	PERSIST = true,
	-- %s = specialist name
	COPY_ICON = "32X32Cityworker.dds",
	-- the copy icon sheet is 4 frames of 32x32 stacked vertically
	COPY_ICON_SIZE = 32,
	COPY_FRAME_NORMAL = 0,
	COPY_FRAME_HOVER = 1,
	COPY_FRAME_DISABLED = 3,
	COPY_TOOLTIP = "Copy this city's current production to every city (Shift: to the front of the queue)",
	TOOLTIP_FORMAT = "Automatically fill %s specialist",
}

-- namespace for the auto-fill feature; lives outside the big closure below
-- because Lua allows at most 200 local variables per function
local AutoFill = {}

-- Automated cities: hand-picked items line up at the front in click order.
-- Kept on the AutoFill table so the big closure gets no extra local variables.
AutoFill.picks = { cityID = -1, turn = -1, count = 0 }

function AutoFill.ResetPicks()
	AutoFill.picks.cityID = -1
end

function AutoFill.PushPick( city, orderID, itemID, toVeryFront )
	-- an item the city can't produce is not pushed, so nothing must be moved or counted
	if ( orderID == OrderTypes.ORDER_TRAIN and not city:CanTrain( itemID ) )
		or ( orderID == OrderTypes.ORDER_CONSTRUCT and not city:CanConstruct( itemID ) )
		or ( orderID == OrderTypes.ORDER_CREATE and not city:CanCreate( itemID ) )
	then
		return
	end
	local picks = AutoFill.picks
	if picks.cityID ~= city:GetID() or picks.turn ~= Game.GetGameTurn() then
		picks.cityID, picks.turn, picks.count = city:GetID(), Game.GetGameTurn(), 0
	end
	local length = city:GetOrderQueueLength()
	local position = toVeryFront and 0 or math.min( picks.count, length )
	-- add at the bottom, then swap upwards into place
	Game.CityPushOrder( city, orderID, itemID, false, false, true )
	for i = length - 1, position, -1 do
		Game.SelectedCitiesGameNetMessage( GameMessageTypes.GAMEMESSAGE_SWAP_ORDER, i )
	end
	picks.count = picks.count + 1
end

include( "EUI_tooltips" )

Events.SequenceGameInitComplete.Add(function()
print( "Loading EUI city view", ContextPtr, os.clock() )

-------------------------------
-- minor lua optimizations
-------------------------------
local ipairs, pairs, tonumber, tostring, unpack, pcall = ipairs, pairs, tonumber, tostring, unpack, pcall
local math_abs, math_ceil, math_floor, math_max, math_min = math.abs, math.ceil, math.floor, math.max, math.min

local civ5_mode = InStrategicView ~= nil
local civBE_mode = not civ5_mode
local gk_mode = civBE_mode or Game.GetReligionName ~= nil
local bnw_mode = civBE_mode or Game.GetActiveLeague ~= nil
local civ5bnw_mode = civ5_mode and bnw_mode
local g_currencyIcon = civ5_mode and "[ICON_GOLD]" or "[ICON_ENERGY]"
local g_maintenanceCurrency = civ5_mode and "GoldMaintenance" or "EnergyMaintenance"
local g_yieldCurrency = civ5_mode and YieldTypes.YIELD_GOLD or YieldTypes.YIELD_ENERGY
local g_focusCurrency = CityAIFocusTypes.CITY_AI_FOCUS_TYPE_GOLD or CityAIFocusTypes.CITY_AI_FOCUS_TYPE_ENERGY

-- Runs func protected. Each distinct error is printed once, so a broken panel
-- neither kills the rest of the screen nor floods the log every update.
local g_errorSeen = {}
local function Try( name, func, ... )
	local ok, err = pcall( func, ... )
	if not ok then
		local msg = tostring( err )
		local key = name .. ":" .. msg
		if not g_errorSeen[ key ] then
			g_errorSeen[ key ] = true
			print( "EUI city view error in " .. name .. ": " .. msg )
		end
	end
	return ok
end

local GreatPeopleIcons = {
	SPECIALIST_CITIZEN = "[ICON_CITIZEN]",
	SPECIALIST_WRITER = "[ICON_GREAT_WRITER]",
	SPECIALIST_ARTIST = "[ICON_GREAT_ARTIST]",
	SPECIALIST_MUSICIAN = "[ICON_GREAT_MUSICIAN]",
	SPECIALIST_SCIENTIST = "[ICON_GREAT_SCIENTIST]",
	SPECIALIST_MERCHANT = "[ICON_GREAT_MERCHANT]",
	SPECIALIST_ENGINEER = "[ICON_GREAT_ENGINEER]",
	SPECIALIST_GREAT_GENERAL = "[ICON_GREAT_GENERAL]",
	SPECIALIST_GREAT_ADMIRAL = "[ICON_GREAT_ADMIRAL]",
	SPECIALIST_PROPHET = "[ICON_PROPHET]",
	UNITCLASS_WRITER = "[ICON_GREAT_WRITER]",
	UNITCLASS_ARTIST = "[ICON_GREAT_ARTIST]",
	UNITCLASS_MUSICIAN = "[ICON_GREAT_MUSICIAN]",
	UNITCLASS_SCIENTIST = "[ICON_GREAT_SCIENTIST]",
	UNITCLASS_MERCHANT = "[ICON_GREAT_MERCHANT]",
	UNITCLASS_ENGINEER = "[ICON_GREAT_ENGINEER]",
	UNITCLASS_GREAT_GENERAL = "[ICON_GREAT_GENERAL]",
	UNITCLASS_GREAT_ADMIRAL = "[ICON_GREAT_ADMIRAL]",
	UNITCLASS_PROPHET = "[ICON_PROPHET]",
}

-- other EUI files use these
function EUI.GreatPeopleIcon( k )
	return bnw_mode and GreatPeopleIcons[k] or "[ICON_GREAT_PEOPLE]"
end
EUI.GreatPeopleIcons = GreatPeopleIcons

--EUI_utilities
local IconHookup = EUI.IconHookup
local CivIconHookup = EUI.CivIconHookup
local RadiusHexArea = EUI.RadiusHexArea
local table = EUI.table
local YieldIcons = EUI.YieldIcons
local GreatPeopleIcon = EUI.GreatPeopleIcon
local GameInfo = EUI.GameInfoCache -- warning! use iterator ONLY with table field conditions, NOT string SQL query

--EUI_tooltips
local GetGoldTooltip = civ5_mode and GetGoldTooltip or GetEnergyTooltip

local g_entryWidth = 56		-- width of one SelectionInstance button + stack padding
local g_entriesPerRow = 5

include( "SupportFunctions" )
if not civ5_mode then
	include( "IntrigueHelper" )
end

local Events_RequestYieldDisplay = Events.RequestYieldDisplay
local L = Locale.ConvertTextKey
local UI_GetHeadSelectedCity = UI.GetHeadSelectedCity
local UI_GetUnitPortraitIcon = UI.GetUnitPortraitIcon
local YieldDisplayTypes_AREA = YieldDisplayTypes.AREA
local InStrategicView = InStrategicView or function() return false end

-------------------------------
-- Globals
-------------------------------
local g_options = Modding.OpenUserData( "Enhanced User Interface Options", 1 )

local g_activePlayerID = Game.GetActivePlayer()
local g_activePlayer = Players[ g_activePlayerID ]
local g_finishedItems = {}

local g_workerHeadingOpen = true

local g_rightTipControls = {}
local g_leftTipControls = {}
TTManager:GetTypeControlTable( "EUI_CityViewRightTooltip", g_rightTipControls )
TTManager:GetTypeControlTable( "EUI_CityViewLeftTooltip", g_leftTipControls )
g_leftTipControls.Box:SetAlpha( 0.88 ) -- lower is more see-through (text fades too)

local g_worldPositionOffset = { x = 0, y = 0, z = 30 }
local g_worldPositionOffset2 = { x = 0, y = 35, z = 0 }
local g_portraitSize = Controls.PQportrait:GetSizeX()
local g_screenHeight = select( 2, UIManager:GetScreenSizeVal() )
local g_leftStackHeight = g_screenHeight - 40 - Controls.CityInfoBG:GetOffsetY() - Controls.CityInfoBG:GetSizeY()

local g_PlotButtonIM = StackInstanceManager( "PlotButtonInstance", "PlotButtonAnchor", Controls.PlotButtonContainer )
local g_BuyPlotButtonIM = StackInstanceManager( "BuyPlotButtonInstance", "BuyPlotButtonAnchor", Controls.PlotButtonContainer )
local g_ProdQueueIM, g_SpecialBuildingsIM, g_GreatWorkIM, g_WondersIM, g_BuildingsIM, g_SlackerIM
local g_UnitSelectIM, g_CivilianSelectIM, g_BuildingSelectIM, g_WonderSelectIM, g_ProcessSelectIM, g_FocusSelectIM
local g_slots = table()
local g_works = table()
local g_heap = Controls.Scrap

local g_queuedItemNumber = false
local g_isViewingMode = true
local g_isPurchaseOnly = false	-- Venice puppet city: viewing mode, but gold purchases allowed
local g_isDebugMode = false
local g_BuyPlotMode = not ( g_options and g_options.GetValue and g_options.GetValue( "CityPlotPurchase" ) == 0 )
local g_isCityViewDirty, g_isPlotButtonsDirty

-- queue drag state
local g_dragDeferred = false		-- a full refresh was postponed because a queue drag is running
local g_skipQueueResize = false		-- true during the light queue-only refresh

local g_isButtonPopupChooseProduction = false
local g_chainVisited = {}
local g_isAutoClose

-- units that have no Combat/RangedCombat but should stay in the military list
local g_forceMilitary = {
	UNIT_ATOMIC_BOMB = true,
	UNIT_NUCLEAR_MISSILE = true,
	UNIT_TSAR_BOMBA = true,
	UNIT_ICBM_MISSILE = true,
}

local function IsCivilianUnit( item )
	if g_forceMilitary[ item.Type ] then
		return false
	end
	return ( tonumber( item.Combat ) or 0 ) <= 0 and ( tonumber( item.RangedCombat ) or 0 ) <= 0
end

local g_slotTexture = {
	SPECIALIST_CITIZEN = "CitizenUnemployed.dds",
	SPECIALIST_SCIENTIST = "CitizenScientist.dds",
	SPECIALIST_MERCHANT = "CitizenMerchant.dds",
	SPECIALIST_ARTIST = "CitizenArtist.dds",
	SPECIALIST_MUSICIAN = "CitizenArtist.dds",
	SPECIALIST_WRITER = "CitizenArtist.dds",
	SPECIALIST_ENGINEER = "CitizenEngineer.dds",
	SPECIALIST_CIVIL_SERVANT = "CitizenCivilServant.dds",	-- CSD
	SPECIALIST_JFD_MONK = "CitizenMonk.dds",				-- JFD's Piety & Prestige
	SPECIALIST_PMMM_ENTERTAINER = "PMMMEntertainmentSpecialist.dds",
}
for specialist in GameInfo.Specialists() do
	if specialist.SlotTexture then
		g_slotTexture[ specialist.Type ] = specialist.SlotTexture
	end
end

local g_slackerTexture = civBE_mode and "UnemployedIndicator.dds"
	or g_slotTexture[ ( GameInfo.Specialists[ GameDefines.DEFAULT_SPECIALIST or -1 ] or {} ).Type ] or "Blank.dds"

local g_gameInfo = {
	[OrderTypes.ORDER_TRAIN] = GameInfo.Units,
	[OrderTypes.ORDER_CONSTRUCT] = GameInfo.Buildings,
	[OrderTypes.ORDER_CREATE] = GameInfo.Projects,
	[OrderTypes.ORDER_MAINTAIN] = GameInfo.Processes,
}

local function SetupCallbacks( controls, toolTips, toolTipType, callBacks )
	for name, callback in pairs( toolTips ) do
		local control = controls[name]
		if control then
			control:SetToolTipCallback( callback )
			control:SetToolTipType( toolTipType )
		end
	end
	for name, eventCallbacks in pairs( callBacks ) do
		local control = controls[name]
		if control then
			for event, callback in pairs( eventCallbacks ) do
				control:RegisterCallback( event, callback )
			end
		end
	end
end

-------------------------------
-- Layout
-------------------------------
-- resize one wrapped selection grid and its background, returns stack height
local function FitSelectionGrid( stack, grid, bg )
	stack:SetWrapWidth( g_entryWidth * g_entriesPerRow )
	stack:CalculateSize()
	local width = math_max( stack:GetSizeX(), 289 )
	local height = stack:GetSizeY()
	grid:SetSizeX( width )
	grid:SetSizeY( height + 4 )
	grid:ReprocessAnchoring()
	bg:SetSizeX( width - 3 )
	bg:SetSizeY( height )
	bg:ReprocessAnchoring()
	return height
end

local function DoResizeProdQueue()
	local queuePanelHeight = math_min( 190, Controls.QueueStack:IsHidden() and 0 or Controls.QueueStack:GetSizeY() )	-- 190 = 5 x 38

	Controls.QueueSlider:SetSizeY( queuePanelHeight + 38 )
	Controls.QueueScrollPanel:SetSizeY( queuePanelHeight )
	Controls.QueueScrollPanel:CalculateInternalSize()
	Controls.QueueBackground:SetSizeY( queuePanelHeight + 152 )

	-- civilian grid: fixed height
	Controls.CivilianButtonStack:CalculateSize()
	local civilianWidth = math_max( Controls.CivilianButtonStack:GetSizeX(), 289 )
	Controls.CivilianGrid:SetSizeX( civilianWidth )
	Controls.CivilianGrid:SetSizeY( 48 )
	Controls.CivilianGrid:ReprocessAnchoring()
	Controls.CivilianBG:SetSizeX( civilianWidth - 3 )
	Controls.CivilianBG:SetSizeY( 48 )
	Controls.CivilianBG:ReprocessAnchoring()

	local unitHeight = FitSelectionGrid( Controls.UnitButtonStack, Controls.UnitGrid, Controls.UnitBG )
	local buildingHeight = FitSelectionGrid( Controls.BuildingButtonStack, Controls.BuildingGrid, Controls.BuildBG )
	local wonderHeight = FitSelectionGrid( Controls.WonderButtonStack, Controls.WonderGrid, Controls.WonderBG )
	local otherHeight = FitSelectionGrid( Controls.OtherButtonStack, Controls.OtherGrid, Controls.OtherBG )

	if not Controls.SelectionScrollPanel:IsHidden() then
		Controls.SelectionStacks:CalculateSize()
		local selectionPanelHeight = math_max( math_min( g_leftStackHeight - queuePanelHeight + wonderHeight + buildingHeight + unitHeight + otherHeight, Controls.SelectionStacks:GetSizeY() ), 260 )
		Controls.SelectionScrollPanel:SetSizeY( selectionPanelHeight )
		Controls.SelectionScrollPanel:ReprocessAnchoring()
	end

	return Controls.QueueBackground:ReprocessAnchoring()
end

local function DoResizeRightStack()
	Controls.BoxOSlackers:SetHide( Controls.SlackerStack:IsHidden() )
	Controls.BoxOSlackers:SetSizeY( Controls.SlackerStack:GetSizeY() )
	Controls.WorkerManagementBox:CalculateSize()
	Controls.WorkerManagementBox:ReprocessAnchoring()
	Controls.RightStack:CalculateSize()
	local rightStackHeight = Controls.RightStack:GetSizeY() + 85
	Controls.BuildingListBackground:SetSizeY( math_max( math_min( g_screenHeight + 48, rightStackHeight ), 160 ) )
	Controls.RightScrollPanel:SetSizeY( math_min( g_screenHeight - 38, rightStackHeight ) )
	Controls.RightScrollPanel:CalculateInternalSize()
	return Controls.RightScrollPanel:ReprocessAnchoring()
end

-- batching: many stack changes in one update only trigger one layout pass
local g_batching = false
local g_queuePending = false
local g_rightPending = false

local function ResizeProdQueue()
	-- the queue length can't change while items are only being swapped, so a drag skips the layout pass
	if g_skipQueueResize then return end
	if g_batching then g_queuePending = true return end
	return DoResizeProdQueue()
end

local function ResizeRightStack()
	if g_batching then g_rightPending = true return end
	return DoResizeRightStack()
end

local function RunBatched( func )
	g_batching = true
	local ok, err = pcall( func )
	g_batching = false
	if g_rightPending then
		g_rightPending = false
		Try( "ResizeRightStack", DoResizeRightStack )
	end
	if g_queuePending then
		g_queuePending = false
		Try( "ResizeProdQueue", DoResizeProdQueue )
	end
	if not ok then error( err, 0 ) end
end

-------------------------------
-- City access (multiplayer safe)
-------------------------------
-- In multiplayer nothing may be sent while it is not our turn.
local function GetSelectedCity()
	return ( not Game.IsNetworkMultiPlayer() or g_activePlayer:IsTurnActive() ) and UI_GetHeadSelectedCity()
end

-- Only our own, non-viewing-mode city can be modified.
local function GetSelectedModifiableCity()
	if g_isViewingMode then
		return false
	end
	local city = GetSelectedCity()
	return city and city:GetOwner() == g_activePlayerID and city
end

-- Venice is the only civilization that may buy things in its puppet cities
local g_veniceID = GameInfoTypes[ "CIVILIZATION_VENICE" ]

-- Venice may buy units and buildings with gold in every one of its cities
local function IsVeniceCity( city )
	return g_veniceID ~= nil and city
		and city:GetOwner() == g_activePlayerID
		and g_activePlayer:GetCivilizationType() == g_veniceID
end

local function IsVenicePuppet( city )
	return g_veniceID ~= nil and city and city:IsPuppet()
		and city:GetOwner() == g_activePlayerID
		and g_activePlayer:GetCivilizationType() == g_veniceID
end

-- own city we may buy in: a normal city, or a Venice puppet in purchase-only mode
local function GetSelectedPurchaseCity()
	local city = GetSelectedCity()
	if city and city:GetOwner() == g_activePlayerID then
		if not g_isViewingMode or ( g_isPurchaseOnly and IsVenicePuppet( city ) ) then
			return city
		end
	end
	return false
end

local cityIsCanPurchase
if gk_mode then
	function cityIsCanPurchase( city, ... )
		return city:IsCanPurchase( ... )
	end
else
	function cityIsCanPurchase( city, bTestPurchaseCost, bTestTrainable, unitID, buildingID, projectID, yieldID )
		if yieldID == g_yieldCurrency then
			return city:IsCanPurchase( not bTestPurchaseCost, unitID, buildingID, projectID )
		else
			return false
		end
	end
end

-- Clear the UI so the next update doesn't show the previous player's values
local function ClearCityUIInfo()
	g_ProdQueueIM.ResetInstances()
	g_ProdQueueIM.Commit()
	Controls.PQremove:SetHide( true )
	Controls.PQrank:SetText( "" )
	Controls.PQname:SetText( "" )
	Controls.PQturns:SetText( "" )
	return Controls.ProductionPortraitButton:SetHide( true )
end

--------------------
-- Selling Buildings
--------------------
local function SellBuilding( buildingID )
	local city = GetSelectedModifiableCity()
	local building = city and buildingID and GameInfo.Buildings[ buildingID ]
	if building and city:IsBuildingSellable( buildingID ) then
		Controls.SellBuildingPopupText:SetText( L( building.Description ) .. ": "
			.. L( "TXT_KEY_SELL_BUILDING_INFO", city:GetSellBuildingRefund( buildingID ), building[ g_maintenanceCurrency ] or 0 ) )
		Controls.YesButton:SetVoids( city:GetID(), buildingID )
		return Controls.SellBuildingConfirm:SetHide( false )
	end
end

local function CancelBuildingSale()
	Controls.SellBuildingConfirm:SetHide( true )
	return Controls.YesButton:SetVoids( -1, -1 )
end

-------------------------------
-- Navigation
-------------------------------
local function ExitCityButNotScreen()
	g_leftTipControls.Box:SetHide( true )
	g_rightTipControls.Box:SetHide( true )
	g_isButtonPopupChooseProduction = false
	g_chainVisited = {}
	g_queuedItemNumber = false
	AutoFill.ResetPicks()
	Controls.RightScrollPanel:SetScrollValue( 0 )
	return CancelBuildingSale()
end

local function GotoNextCity()
	ExitCityButNotScreen()
	return Game.DoControl( GameInfoTypes.CONTROL_NEXTCITY )
end

local function GotoPrevCity()
	ExitCityButNotScreen()
	return Game.DoControl( GameInfoTypes.CONTROL_PREVCITY )
end

-- next city without production that was not yet skipped in this chain
local function FindNextIdleCity( currentCityID )
	if Game.IsNetworkMultiPlayer() and not g_activePlayer:IsTurnActive() then
		return nil
	end
	for city in g_activePlayer:Cities() do
		local id = city:GetID()
		if id ~= currentCityID and not g_chainVisited[ id ] and not city:IsPuppet() and city:GetOrderQueueLength() < 1 then
			return city
		end
	end
end

local function ExitCityScreen()
	local wasProductionPopup = g_isButtonPopupChooseProduction	-- ExitCityButNotScreen() resets it
	local city = UI_GetHeadSelectedCity()
	local cityID = city and city:GetID()
	ExitCityButNotScreen()
	Events.SerialEventExitCityScreen()
	if wasProductionPopup and cityID then
		-- after exit, so the exit handler's own camera move can't override it
		local nextCity = FindNextIdleCity( cityID )
		if nextCity then
			g_isButtonPopupChooseProduction = g_isAutoClose	-- keeps the chain going on the next ESC
			UI.DoSelectCityAtPlot( nextCity:Plot() )
		end
	end
end

-- ESC / right click: go to the next idle city, or leave when there are none left
local function CloseOrAdvanceCityScreen()
	if g_isButtonPopupChooseProduction then
		local city = UI_GetHeadSelectedCity()
		if city then
			g_chainVisited[ city:GetID() ] = true	-- skipped cities are not revisited
		end
		local nextCity = FindNextIdleCity( city and city:GetID() )
		if nextCity then
			g_leftTipControls.Box:SetHide( true )
			g_rightTipControls.Box:SetHide( true )
			Controls.RightScrollPanel:SetScrollValue( 0 )
			CancelBuildingSale()
			AutoFill.ResetPicks()
			UI.SelectCity( nextCity )
			return UI.LookAtSelectionPlot()
		end
	end
	return ExitCityScreen()
end

local function SafeCloseOrAdvance()
	local ok, err = pcall( CloseOrAdvanceCityScreen )
	if not ok then
		print( "EUI city view: close failed: " .. tostring( err ) )
		-- never leave the player stuck in the screen
		pcall( ExitCityScreen )
	end
	return true
end

-- previous / next city, ignored while the arrow buttons are disabled
local function SafeGotoCity( goNext )
	if not ( Controls.NextCityButton:IsDisabled() or Controls.PrevCityButton:IsDisabled() ) then
		local ok, err = pcall( goNext and GotoNextCity or GotoPrevCity )
		if not ok then print( "EUI city view: city switch failed: " .. tostring( err ) ) end
	end
	return true
end

local function HandleInput( uiMsg, wParam )
	if wParam == Keys.VK_ESCAPE then
		if uiMsg == KeyEvents.KeyDown then
			return true             -- swallow; act on key-up
		elseif uiMsg == KeyEvents.KeyUp then
			-- ESC first closes the sell confirmation, if one is open
			if not Controls.SellBuildingConfirm:IsHidden() then
				CancelBuildingSale()
				return true
			end
			return SafeCloseOrAdvance()
		end
	elseif uiMsg == KeyEvents.KeyDown then
		if wParam == Keys.VK_LEFT then
			return SafeGotoCity( false )
		elseif wParam == Keys.VK_RIGHT then
			return SafeGotoCity( true )
		end
	elseif uiMsg == MouseEvents.RButtonUp then
		return SafeCloseOrAdvance()
	-- mouse side buttons (523 = WM_XBUTTONDOWN)
	elseif uiMsg == 523 then
		local xButton = math_floor( ( tonumber( wParam ) or 0 ) / 65536 ) % 256   -- high word
		if xButton == 0 then xButton = wParam end            -- fallback if already unpacked
		if xButton == 1 then
			return SafeCloseOrAdvance()   -- same button as the other screens
		else
			return SafeGotoCity( true )   -- other side button keeps its old behavior
		end
	end
	return false
end

ContextPtr:SetInputHandler(
function( uiMsg, wParam )
	local ok, result = pcall( HandleInput, uiMsg, wParam )
	if ok then
		return result
	end
	print( "EUI city view: input handler error: " .. tostring( result ) )
	return false
end)

-------------------------------
-- Pedia
-------------------------------
local function BuildingPedia( buildingID )
	local building = buildingID and GameInfo.Buildings[ buildingID ]
	if building then
		return Events.SearchForPediaEntry( building.Description )
	end
end

local function SpecialistPedia( buildingID )
	local building = buildingID and GameInfo.Buildings[ buildingID ]
	local specialistType = building and building.SpecialistType
	local specialistID = specialistType and GameInfoTypes[ specialistType ] or GameDefines.DEFAULT_SPECIALIST
	local specialist = specialistID and GameInfo.Specialists[ specialistID ]
	if specialist then
		return Events.SearchForPediaEntry( tostring( specialist.Description ) )
	end
end

local function SelectionPedia( orderID, itemID )
	local item = orderID and g_gameInfo[ orderID ]
	item = item and itemID and item[ itemID ]
	if item then
		return Events.SearchForPediaEntry( item.Description )
	end
end

local function ProductionPedia( queuedItemNumber )
	local city = UI_GetHeadSelectedCity()
	if city and queuedItemNumber then
		return SelectionPedia( city:GetOrderFromQueue( queuedItemNumber ) )
	end
end

-------------------------------
-- Tooltips
-------------------------------
local function GetSpecialistYields( city, specialist )
	local yieldTips = table()
	if city and specialist then
		local specialistID = specialist.ID
		local cityOwner = Players[ city:GetOwner() ]
		local cultureFromSpecialist = city:GetCultureFromSpecialist( specialistID )
		local specialistCultureModifier = city:GetCultureRateModifier()
			+ ( cityOwner and ( cityOwner:GetCultureCityModifier() + ( city:GetNumWorldWonders() > 0 and cityOwner:GetCultureWonderMultiplier() or 0 ) ) or 0 )
		for yieldID = 0, YieldTypes.NUM_YIELD_TYPES - 1 do
			local specialistYield = city:GetSpecialistYield( specialistID, yieldID )
			local specialistYieldModifier = city:GetBaseYieldRateModifier( yieldID )
			if yieldID == YieldTypes.YIELD_CULTURE then
				specialistYield = specialistYield + cultureFromSpecialist
				specialistYieldModifier = specialistYieldModifier + specialistCultureModifier
				cultureFromSpecialist = 0
			end
			yieldTips:insertIf( specialistYield ~= 0 and specialistYield * specialistYieldModifier / 100 .. tostring( YieldIcons[ yieldID ] ) )
		end
		yieldTips:insertIf( cultureFromSpecialist ~= 0 and cultureFromSpecialist .. "[ICON_CULTURE]" )
		yieldTips:insertIf( civ5_mode and ( specialist.GreatPeopleRateChange or 0 ) ~= 0 and specialist.GreatPeopleRateChange .. GreatPeopleIcon( specialist.Type ) )
	end
	return yieldTips:concat( " " )
end

local function SpecialistTooltip( control )
	local buildingID = control:GetVoid1()
	local building = buildingID and GameInfo.Buildings[ buildingID ]
	local specialistType = building and building.SpecialistType
	local specialistID = specialistType and GameInfoTypes[ specialistType ] or GameDefines.DEFAULT_SPECIALIST
	local specialist = specialistID and GameInfo.Specialists[ specialistID ]
	local city = UI_GetHeadSelectedCity()
	if not specialist then
		return g_rightTipControls.Box:SetHide( true )
	end
	local strToolTip = L( specialist.Description ) .. " " .. GetSpecialistYields( city, specialist )
	-- slot state comes straight from the city, never from local UI state
	if building and city and control:GetVoid2() > city:GetNumSpecialistsInBuilding( buildingID ) then
		strToolTip = L"TXT_KEY_CITYVIEW_EMPTY_SLOT" .. "[NEWLINE](" .. strToolTip .. ")"
	end
	g_rightTipControls.Text:SetText( strToolTip )
	IconHookup( specialist.PortraitIndex, g_rightTipControls.Portrait:GetSizeY(), specialist.IconAtlas, g_rightTipControls.Portrait )
	g_rightTipControls.Box:SetHide( false )
	return g_rightTipControls.Box:DoAutoSize()
end

local function BuildingToolTip( control )
	local buildingID = control:GetVoid1()
	local building = buildingID and GameInfo.Buildings[ buildingID ]
	local city = UI_GetHeadSelectedCity()
	if city and building then
		g_rightTipControls.Text:SetText( GetHelpTextForBuilding( buildingID, false, false, city:GetNumFreeBuilding( buildingID ) > 0, city ) )
		IconHookup( building.PortraitIndex, g_rightTipControls.Portrait:GetSizeY(), building.IconAtlas, g_rightTipControls.Portrait )
		g_rightTipControls.Box:SetHide( false )
		return g_rightTipControls.Box:DoAutoSize()
	end
end

-- Compact production tooltip: stats on one line under the name, costs beside the name
local function ShortNumber( n )
	if n >= 1000 then
		return ( ( "%.1f" ):format( n / 1000 ):gsub( "%.0$", "" ) ) .. "K"
	end
	return tostring( n )
end

local function CompactTooltip( text, city, orderID, itemID )
	local statLabels = { L"TXT_KEY_PEDIA_MOVEMENT_LABEL", L"TXT_KEY_PEDIA_COMBAT_LABEL", L"TXT_KEY_PEDIA_RANGEDCOMBAT_LABEL" }
	local hiddenLabels = { L"TXT_KEY_PEDIA_COST_LABEL", L"TXT_KEY_PEDIA_OBSOLETE_TECH_LABEL",
		L"TXT_KEY_PEDIA_PREREQ_TECH_LABEL", L"TXT_KEY_COMMAND_UPGRADE", L"TXT_KEY_GOLD_UPGRADE_UNITS_HEADING3_TITLE" }
	local function startsWith( line, label )
		return line:sub( 1, #label ) == label
	end
	local lines, stats = {}, {}

	-- split off the pre-written description so it can be spaced on its own
	local infoTable = ( orderID == OrderTypes.ORDER_TRAIN and GameInfo.Units )
		or ( orderID == OrderTypes.ORDER_CONSTRUCT and GameInfo.Buildings ) or GameInfo.Projects
	local info = infoTable[ itemID ]
	local description = info.Help and L( info.Help ) or ""
	if description ~= "" and text:sub( -#description ) == description then
		text = text:sub( 1, -#description - 1 ):gsub( "%[NEWLINE%]$", "" )
	else
		description = ""
	end
	for line in ( text .. "[NEWLINE]" ):gmatch( "(.-)%[NEWLINE%]" ) do
		local keep = not line:find( "^%s*%-%-%-[%-%s]*$" )
		for _, label in ipairs( hiddenLabels ) do
			if startsWith( line, label ) then keep = false end
		end
		for i, label in ipairs( statLabels ) do
			if startsWith( line, label ) then
				stats[i] = line:sub( #label + 1 ):gsub( "^%s+", "" ):gsub( "%s+%[ICON", "[ICON" )
				keep = false
			end
		end
		if keep then table.insert( lines, line ) end
	end

	-- no unit type after the name
	local combatClass = orderID == OrderTypes.ORDER_TRAIN and info.CombatClass and GameInfo.UnitCombatInfos[ info.CombatClass ]
	if combatClass and lines[1] then
		local tag = " (" .. L( combatClass.Description ) .. ")"
		local first, last = lines[1]:find( tag, 1, true )
		if first then
			lines[1] = lines[1]:sub( 1, first - 1 ) .. lines[1]:sub( last + 1 )
		end
	end

	-- costs next to the name
	local production, gold, faith = 0, 0, 0
	if orderID == OrderTypes.ORDER_TRAIN then
		if not GameInfo.Units[ itemID ].PurchaseOnly then
			production = city:GetUnitProductionNeeded( itemID )
		end
		gold = city:GetUnitPurchaseCost( itemID )
		faith = city.GetUnitFaithPurchaseCost and city:GetUnitFaithPurchaseCost( itemID, true ) or 0
	elseif orderID == OrderTypes.ORDER_CONSTRUCT then
		production = city:GetBuildingProductionNeeded( itemID )
		gold = city:GetBuildingPurchaseCost( itemID )
		faith = city.GetBuildingFaithPurchaseCost and city:GetBuildingFaithPurchaseCost( itemID, true ) or 0
	elseif orderID == OrderTypes.ORDER_CREATE then
		production = city:GetProjectProductionNeeded( itemID )
	end
	if lines[1] then
		if production > 1 then lines[1] = lines[1] .. "  " .. production .. "[ICON_PRODUCTION]" end
		if gold > 0 then lines[1] = lines[1] .. "  " .. ShortNumber( gold ) .. "[ICON_GOLD]" end
		if faith > 0 then lines[1] = lines[1] .. "  " .. ShortNumber( faith ) .. "[ICON_PEACE]" end
	end

	local statLine = {}
	for i = 1, #statLabels do
		if stats[i] then table.insert( statLine, stats[i] ) end
	end
	if #statLine > 0 then
		table.insert( lines, 2, table.concat( statLine, "  " ) )
	end
	-- under the stats: maintenance, then all resource requirements on one line, then the promotions
	if orderID == OrderTypes.ORDER_TRAIN then
		local position = #statLine > 0 and 3 or 2
		local label = L"TXT_KEY_PEDIA_MAINT_LABEL"
		for i, line in ipairs( lines ) do
			local plain = line:gsub( "^%[ICON_BULLET%]", "" )
			if startsWith( plain, label ) then
				table.remove( lines, i )
				table.insert( lines, position, plain )
				position = position + 1
				break
			end
		end

		local resources = {}
		for resource in GameInfo.Resources() do
			local required = Game.GetNumResourceRequiredForUnit( itemID, resource.ID )
			if required ~= 0 then
				local name = L( resource.Description ) .. ":"
				for i = #lines, 1, -1 do
					if startsWith( lines[i], name ) then table.remove( lines, i ) end
				end
				table.insert( resources, required .. ( resource.IconString or "???" ) )
			end
		end
		if #resources > 0 then
			table.insert( lines, position, "Resources: " .. table.concat( resources, "  " ) )
		end
	end

	-- one blank line before the description, none inside it
	if description ~= "" then
		table.insert( lines, "" )
		for line in ( description .. "[NEWLINE]" ):gmatch( "(.-)%[NEWLINE%]" ) do
			if not line:find( "^%s*$" ) then table.insert( lines, line ) end
		end
	end
	return table.concat( lines, "[NEWLINE]" )
end

local function OrderItemTooltip( city, isDisabled, purchaseYieldID, orderID, itemID, _, isRepeat )
	local itemInfo, strToolTip, strDisabledInfo, portraitOffset, portraitAtlas, isRealRepeat
	if city then
		if orderID == OrderTypes.ORDER_TRAIN then
			itemInfo = GameInfo.Units
			portraitOffset, portraitAtlas = UI_GetUnitPortraitIcon( itemID, city:GetOwner() )
			strToolTip = GetHelpTextForUnit( itemID, true )
			isRealRepeat = isRepeat
			if isDisabled then
				if purchaseYieldID == g_yieldCurrency then
					strDisabledInfo = city:GetPurchaseUnitTooltip( itemID )
				elseif purchaseYieldID == YieldTypes.YIELD_FAITH then
					strDisabledInfo = city:GetFaithPurchaseUnitTooltip( itemID )
				else
					strDisabledInfo = city:CanTrainTooltip( itemID )
				end
			end
		elseif orderID == OrderTypes.ORDER_CONSTRUCT then
			itemInfo = GameInfo.Buildings
			strToolTip = GetHelpTextForBuilding( itemID, false, false, city:GetNumFreeBuilding( itemID ) > 0, city )
			if isDisabled then
				if purchaseYieldID == g_yieldCurrency then
					strDisabledInfo = city:GetPurchaseBuildingTooltip( itemID )
				elseif purchaseYieldID == YieldTypes.YIELD_FAITH then
					strDisabledInfo = city:GetFaithPurchaseBuildingTooltip( itemID )
				else
					strDisabledInfo = city:CanConstructTooltip( itemID )
				end
			end
		elseif orderID == OrderTypes.ORDER_CREATE then
			itemInfo = GameInfo.Projects
			strToolTip = GetHelpTextForProject( itemID, true )
		elseif orderID == OrderTypes.ORDER_MAINTAIN then
			itemInfo = GameInfo.Processes
			strToolTip = GetHelpTextForProcess( itemID, true )
			isRealRepeat = true
		else
			strToolTip = L"TXT_KEY_PRODUCTION_NO_PRODUCTION"
		end
		if strToolTip and ( orderID == OrderTypes.ORDER_TRAIN or orderID == OrderTypes.ORDER_CONSTRUCT or orderID == OrderTypes.ORDER_CREATE ) then
			strToolTip = CompactTooltip( strToolTip, city, orderID, itemID )
		end
		if strToolTip then
			if isRealRepeat then
				strToolTip = "[ICON_TURNS_REMAINING]" .. strToolTip
			end
			if strDisabledInfo and #strDisabledInfo > 0 then
				strDisabledInfo = ( strDisabledInfo:gsub( "^%[NEWLINE%]", "" ) ):gsub( "^%[NEWLINE%]", "" )
				strToolTip = "[COLOR_WARNING_TEXT]" .. strDisabledInfo .. "[ENDCOLOR][NEWLINE][NEWLINE]" .. strToolTip
			elseif purchaseYieldID then
				if not isDisabled then
					strToolTip = "[COLOR_YELLOW]" .. L"TXT_KEY_CITYVIEW_PURCHASE_TT" .. "[ENDCOLOR][NEWLINE][NEWLINE]" .. strToolTip
				end
			end
		end
		local item = itemInfo and itemID and itemInfo[ itemID ]
		item = item and IconHookup( portraitOffset or item.PortraitIndex, g_leftTipControls.Portrait:GetSizeY(), portraitAtlas or item.IconAtlas, g_leftTipControls.Portrait )
		g_leftTipControls.Text:SetText( strToolTip or "" )
		g_leftTipControls.PortraitFrame:SetHide( not item )
		g_leftTipControls.Box:DoAutoSize()
	end
	return g_leftTipControls.Box:SetHide( not strToolTip )
end

local function ProductionToolTip( control )
	local city = UI_GetHeadSelectedCity()
	local queuedItemNumber = control:GetVoid1()
	-- no tooltips while an item is being dragged
	if city and queuedItemNumber and not Controls.QueueSlider:IsTrackingLeftMouseButton() then
		return OrderItemTooltip( city, false, false, city:GetOrderFromQueue( queuedItemNumber ) )
	end
end

local function SelectionToolTip( control )
	return OrderItemTooltip( UI_GetHeadSelectedCity(), true, false, control:GetVoid1(), control:GetVoid2() )
end

-------------------------------
-- Specialist Management
-------------------------------
local function OnSlackersSelected( buildingID, slotID )
	local city = GetSelectedModifiableCity()
	local defaultSpecialist = GameDefines.DEFAULT_SPECIALIST
	if city and defaultSpecialist then
		for i = 1, ( slotID or 0 ) <= 0 and city:GetSpecialistCount( defaultSpecialist ) or 1 do
			Network.SendDoTask( city:GetID(), TaskTypes.TASK_REMOVE_SLACKER, 0, -1, false )
		end
	end
end

-- Slot state is read from the city every time, nothing is predicted locally.
-- The network layer validates every request, so a fast double click is harmless.
local function ToggleSpecialist( buildingID, slotID )
	local city = buildingID and slotID and GetSelectedModifiableCity()
	if not city then
		return
	end

	-- manual assignment is impossible while specialists are automated
	if civ5_mode and not city:IsNoAutoAssignSpecialists() then
		Game.SelectedCitiesGameNetMessage( GameMessageTypes.GAMEMESSAGE_DO_TASK, TaskTypes.TASK_NO_AUTO_ASSIGN_SPECIALISTS, -1, -1, true )
		Controls.NoAutoSpecialistCheckbox:SetCheck( true )
		if bnw_mode then
			Controls.NoAutoSpecialistCheckbox2:SetCheck( true )
		end
	end

	local specialistID = GameInfoTypes[ ( GameInfo.Buildings[ buildingID ] or {} ).SpecialistType ] or -1
	if slotID <= city:GetNumSpecialistsInBuilding( buildingID ) then
		return Game.SelectedCitiesGameNetMessage( GameMessageTypes.GAMEMESSAGE_DO_TASK, TaskTypes.TASK_REMOVE_SPECIALIST, specialistID, buildingID )
	elseif city:IsCanAddSpecialistToBuilding( buildingID ) then
		return Game.SelectedCitiesGameNetMessage( GameMessageTypes.GAMEMESSAGE_DO_TASK, TaskTypes.TASK_ADD_SPECIALIST, specialistID, buildingID )
	end
end

-------------------------------
-- Automatic specialist filling
-------------------------------
-- everything below is scoped in a do-block, so its locals are released afterwards
do
-- Design: nothing here touches game state directly. The only things that ever
-- leave this file are the same network tasks a manual click sends
-- (TASK_ADD_SPECIALIST / TASK_NO_AUTO_ASSIGN_SPECIALISTS). The core validates
-- and executes them identically on every machine, so there is nothing to desync.
-- The toggles themselves are per-client UI preferences and are never synced.

-- every non-default specialist type that at least one building offers slots for
local g_autoSpecialists = {}		-- ordered list of Specialists rows
local g_specialistBuildings = {}	-- [specialistID] = { buildingID, ... }
do
	local defaultID = GameDefines.DEFAULT_SPECIALIST
	for building in GameInfo.Buildings() do
		local specialist = building.SpecialistType and GameInfo.Specialists[ building.SpecialistType ]
		if specialist and specialist.ID ~= defaultID then
			local list = g_specialistBuildings[ specialist.ID ]
			if not list then
				list = {}
				g_specialistBuildings[ specialist.ID ] = list
			end
			list[ #list + 1 ] = building.ID
		end
	end
	for specialist in GameInfo.Specialists() do	-- iterates in ID order
		if g_specialistBuildings[ specialist.ID ] then
			g_autoSpecialists[ #g_autoSpecialists + 1 ] = specialist
		end
	end
end

-- Artist, Writer and Musician share one toggle. Every other type keeps its own.
local g_mergedSpecialists = {
	SPECIALIST_ARTIST = "SPECIALIST_ARTIST",
	SPECIALIST_WRITER = "SPECIALIST_ARTIST",
	SPECIALIST_MUSICIAN = "SPECIALIST_ARTIST",
}

-- ordered list of toggles: { key, specialist (for name/tooltip), ids = { specialistID, ... } }
local g_autoGroups = {}
do
	local byKey = {}
	for _, specialist in ipairs( g_autoSpecialists ) do
		local key = g_mergedSpecialists[ specialist.Type ] or specialist.Type
		local group = byKey[ key ]
		if not group then
			group = { key = key, specialist = specialist, ids = {}, names = {} }
			byKey[ key ] = group
			g_autoGroups[ #g_autoGroups + 1 ] = group
		end
		group.ids[ #group.ids + 1 ] = specialist.ID
		group.names[ #group.names + 1 ] = L( specialist.Description )
		-- the artist row is the one that names / represents the merged toggle
		if specialist.Type == key then
			group.specialist = specialist
		end
	end
end

-- toggles: [playerID][cityID] = { [specialistID] = true }
local g_autoFill = {}
local g_autoFillRows = {}	-- UI rows, built once below

local g_saveData
if AUTOFILL_CONFIG.PERSIST then
	local ok, db = pcall( function() return Modding.OpenSaveData() end )
	if ok and type( db ) == "table" and db.GetValue and db.SetValue then
		g_saveData = db
	end
end

local function AutoFillKey( playerID )
	return "AutoFillSpecialists" .. tostring( playerID )
end

local function LoadAutoFill( playerID )
	local cities = {}
	g_autoFill[ playerID ] = cities
	if g_saveData then
		local ok, text = pcall( g_saveData.GetValue, AutoFillKey( playerID ) )
		if ok and type( text ) == "string" then
			for entry in text:gmatch( "[^;]+" ) do
				local cityID, list = entry:match( "^(%d+):(.*)$" )
				if cityID then
					local flags = {}
					for specialistID in list:gmatch( "%d+" ) do
						flags[ tonumber( specialistID ) ] = true
					end
					if next( flags ) then
						cities[ tonumber( cityID ) ] = flags
					end
				end
			end
		end
	end
	return cities
end

local function SaveAutoFill( playerID )
	if not g_saveData then return end
	local text = ""
	for cityID, flags in pairs( g_autoFill[ playerID ] or {} ) do
		local ids = ""
		for specialistID in pairs( flags ) do
			ids = ids .. ( ids == "" and "" or "," ) .. specialistID
		end
		if ids ~= "" then
			text = text .. ( text == "" and "" or ";" ) .. cityID .. ":" .. ids
		end
	end
	pcall( g_saveData.SetValue, AutoFillKey( playerID ), text )
end

local function GetCityFlags( playerID, cityID, create )
	local cities = g_autoFill[ playerID ] or LoadAutoFill( playerID )
	local flags = cities[ cityID ]
	if not flags and create then
		flags = {}
		cities[ cityID ] = flags
	end
	return flags
end

local function ClearAutoFill( city )
	local cities = g_autoFill[ g_activePlayerID ] or LoadAutoFill( g_activePlayerID )
	if cities[ city:GetID() ] then
		cities[ city:GetID() ] = nil
		SaveAutoFill( g_activePlayerID )
	end
end

local function AutoFillCity( city, flags )
	if city:IsPuppet() or city:IsRazing() then
		return
	end
	local percent = math_max( 0, math_min( 100, AUTOFILL_CONFIG.MAX_POPULATION_PERCENT ) )
	local budget = math_floor( city:GetPopulation() * percent / 100 )
	for i = 1, #g_autoSpecialists do
		budget = budget - city:GetSpecialistCount( g_autoSpecialists[i].ID )
	end
	if budget <= 0 then
		return
	end

	-- plan: one entry per flagged toggle, with every free slot of all its specialist types
	local plan = {}
	for _, group in ipairs( g_autoGroups ) do
		local flagged = false
		for _, specialistID in ipairs( group.ids ) do
			if flags[ specialistID ] then flagged = true end
		end
		if flagged then
			local slots
			for _, specialistID in ipairs( group.ids ) do
				for _, buildingID in ipairs( g_specialistBuildings[ specialistID ] ) do
					if city:IsHasBuilding( buildingID ) then
						local free = city:GetNumSpecialistsAllowedByBuilding( buildingID ) - city:GetNumSpecialistsInBuilding( buildingID )
						if free > 0 and city:IsCanAddSpecialistToBuilding( buildingID ) then
							slots = slots or {}
							slots[ #slots + 1 ] = { specialistID, buildingID, free }
						end
					end
				end
			end
			if slots then
				plan[ #plan + 1 ] = { slots = slots, current = 1 }
			end
		end
	end
	if #plan == 0 then
		return
	end

	local cityID = city:GetID()
	-- the game's own assignment would undo our work, so manual control must be on
	if not city:IsNoAutoAssignSpecialists() then
		Network.SendDoTask( cityID, TaskTypes.TASK_NO_AUTO_ASSIGN_SPECIALISTS, -1, -1, true )
	end

	-- round robin between the flagged toggles so the budget is shared fairly
	local p = 1
	while budget > 0 and #plan > 0 do
		if p > #plan then p = 1 end
		local entry = plan[ p ]
		local slot = entry.slots[ entry.current ]
		Network.SendDoTask( cityID, TaskTypes.TASK_ADD_SPECIALIST, slot[1], slot[2], false )
		budget = budget - 1
		slot[3] = slot[3] - 1
		if slot[3] <= 0 then
			entry.current = entry.current + 1
		end
		if entry.current > #entry.slots then
			plan[ p ] = plan[ #plan ]
			plan[ #plan ] = nil
		else
			p = p + 1
		end
	end
end

-- Runs at the start of every turn of the local player. Only cities that have a
-- toggle are visited, and only one in N of them per turn.
local function RunAutoFill()
	local player = g_activePlayer
	if not civ5_mode or not player or not player:IsAlive() then
		return
	end
	-- in multiplayer nothing may be sent while it is not our turn
	if Game.IsNetworkMultiPlayer() and not player:IsTurnActive() then
		return
	end
	local cities = g_autoFill[ g_activePlayerID ] or LoadAutoFill( g_activePlayerID )
	if next( cities ) == nil then
		return
	end
	local turn = Game.GetGameTurn()
	local interval = math_max( 1, math_floor( AUTOFILL_CONFIG.CHECK_EVERY_N_TURNS ) )
	local changed = false
	for cityID, flags in pairs( cities ) do
		local city = player:GetCityByID( cityID )
		if not city then	-- lost or destroyed
			cities[ cityID ] = nil
			changed = true
		elseif ( turn + cityID ) % interval == 0 then
			Try( "auto fill city", AutoFillCity, city, flags )
		end
	end
	if changed then
		SaveAutoFill( g_activePlayerID )
	end
end

local function IsGroupOn( flags, group )
	if flags then
		for _, specialistID in ipairs( group.ids ) do
			if flags[ specialistID ] then
				return true
			end
		end
	end
	return false
end

-- picks one frame from the copy icon sheet
local function SetCopyFrame( copy )
	local size = AUTOFILL_CONFIG.COPY_ICON_SIZE
	local frame
	if copy.Button:IsDisabled() then
		frame = AUTOFILL_CONFIG.COPY_FRAME_DISABLED
	elseif copy.hover then
		frame = AUTOFILL_CONFIG.COPY_FRAME_HOVER
	else
		frame = AUTOFILL_CONFIG.COPY_FRAME_NORMAL
	end
	copy.Icon:SetTextureOffsetVal( 0, frame * size )
end
-- every toggle is always shown, enabled ones are checked
local function UpdateAutoFillRows( city )
	if #g_autoFillRows == 0 then
		return
	end
	local canUse = not g_isViewingMode and city:GetOwner() == g_activePlayerID
	local flags = canUse and GetCityFlags( g_activePlayerID, city:GetID() )
	for _, row in ipairs( g_autoFillRows ) do
		local show = canUse and not row.controlBox:IsHidden()
		row.box:SetHide( not show )
		if show then
			for i, group in ipairs( g_autoGroups ) do
				row.buttons[ i ].Check:SetCheck( IsGroupOn( flags, group ) )
			end
			if row.copy then
				local hasQueue = city:GetOrderQueueLength() > 0
				row.copy.Button:SetDisabled( not hasQueue )
				if not hasQueue then
					row.copy.hover = false
				end
				SetCopyFrame( row.copy )
			end
			row.stack:CalculateSize()
			row.box:SetSizeY( row.stack:GetSizeY() + 14 )
		end
	end
	Controls.SpecialBuildingsStack:CalculateSize()
	Controls.WondersStack:CalculateSize()
end

local function OnAutoFillClicked( groupIndex )
	local group = groupIndex and g_autoGroups[ groupIndex ]
	local city = group and GetSelectedModifiableCity()
	if not city then
		return
	end
	local cityID = city:GetID()
	local flags = GetCityFlags( g_activePlayerID, cityID, true )
	local enable = not IsGroupOn( flags, group )
	for _, specialistID in ipairs( group.ids ) do
		flags[ specialistID ] = enable or nil
	end
	if next( flags ) == nil then
		g_autoFill[ g_activePlayerID ][ cityID ] = nil
	end
	SaveAutoFill( g_activePlayerID )
	if enable then
		-- fill right away, the periodic check only keeps it topped up
		Try( "auto fill city", AutoFillCity, city, flags )
		Controls.NoAutoSpecialistCheckbox:SetCheck( true )
		if bnw_mode then
			Controls.NoAutoSpecialistCheckbox2:SetCheck( true )
		end
	end
	UpdateAutoFillRows( city )
	return ResizeRightStack()
end

-- the checkboxes are created once, per toggle, and only shown / hidden afterwards
local function BuildAutoFillRows()
	if not civ5_mode then
		return
	end
	local rows = {
		{ Controls.AutoFillBox, Controls.AutoFillStack, Controls.SpecialistControlBox },
		{ Controls.AutoFillBox2, Controls.AutoFillStack2, Controls.SpecialistControlBox2 },
	}
	for _, def in ipairs( rows ) do
		local row = { box = def[1], stack = def[2], controlBox = def[3], buttons = {} }
		for i, group in ipairs( g_autoGroups ) do
			local instance = {}
			ContextPtr:BuildInstanceForControl( "AutoFillSlot", instance, row.stack )
			instance.Icon:SetTexture( g_slotTexture[ group.specialist.Type ] or g_slackerTexture )	-- same icon as the building slots
			local tip = AUTOFILL_CONFIG.TOOLTIP_FORMAT:format( table.concat( group.names, ", " ) )
			-- clicking the icon or the checkbox does the same thing
			for _, control in ipairs{ instance.Button, instance.Check } do
				control:SetToolTipString( tip )
				control:SetVoid1( i )
				control:RegisterCallback( Mouse.eLClick, OnAutoFillClicked )
			end
			row.buttons[ i ] = instance
		end
		-- copy-production button, after the last specialist toggle
				-- copy-production button, after the last specialist toggle
		local copy = {}
		ContextPtr:BuildInstanceForControl( "AutoFillCopySlot", copy, row.stack )
		copy.Icon:SetTexture( AUTOFILL_CONFIG.COPY_ICON )
		copy.Icon:SetSizeVal( AUTOFILL_CONFIG.COPY_ICON_SIZE, AUTOFILL_CONFIG.COPY_ICON_SIZE )	-- show one frame only
		copy.hover = false
		SetCopyFrame( copy )
		copy.Button:SetToolTipString( AUTOFILL_CONFIG.COPY_TOOLTIP )
		copy.Button:RegisterCallback( Mouse.eMouseEnter, function()
			copy.hover = true
			SetCopyFrame( copy )
		end )
		copy.Button:RegisterCallback( Mouse.eMouseExit, function()
			copy.hover = false
			SetCopyFrame( copy )
		end )
		copy.Button:RegisterCallback( Mouse.eLClick, function()
			if AutoFill.CopyQueue then
				return AutoFill.CopyQueue()
			end
		end )
		row.copy = copy
		g_autoFillRows[ #g_autoFillRows + 1 ] = row
	end
end

AutoFill.Clear = ClearAutoFill
AutoFill.Run = RunAutoFill
AutoFill.UpdateRows = UpdateAutoFillRows
AutoFill.BuildRows = BuildAutoFillRows
end	-- auto-fill scope

-------------------------------
-- Great Work Management
-------------------------------
local function GreatWorkPopup( greatWorkID )
	local greatWork = GameInfo.GreatWorks[ Game.GetGreatWorkType( greatWorkID or -1 ) or -1 ]
	if greatWork and greatWork.GreatWorkClassType ~= "GREAT_WORK_ARTIFACT" then
		return Events.SerialEventGameMessagePopup{
			Type = ButtonPopupTypes.BUTTONPOPUP_GREAT_WORK_COMPLETED_ACTIVE_PLAYER,
			Data1 = greatWorkID,
			Priority = PopupPriority.Current
		}
	end
end

local function YourCulturePopup()
	return Events.SerialEventGameMessagePopup{
		Type = ButtonPopupTypes.BUTTONPOPUP_CULTURE_OVERVIEW,
		Data1 = 1,
		Data2 = 1,
	}
end

local function GreatWorkTooltip( greatWorkID, greatWorkSlotID, slot )
	local city = UI_GetHeadSelectedCity()
	if greatWorkID and greatWorkID >= 0 then
		if city then
			return slot:SetToolTipString( Game.GetGreatWorkTooltip( greatWorkID, city:GetOwner() ) )
		end
	else
		return slot:LocalizeAndSetToolTip( tostring( ( GameInfo.GreatWorkSlots[ greatWorkSlotID or -1 ] or {} ).EmptyToolTipText ) )
	end
end

-------------------------------------------------
-- Static data, built once at load
-------------------------------------------------
local function sortBuildings( a, b )
	if a and b then
		if a[4] ~= b[4] then
			return a[4] < b[4]
		elseif a[3] ~= b[3] then
			return a[3] > b[3]
		end
		return a[2] < b[2]
	end
end

-- yieldID -> yield type string
local g_yieldTypes = {}
for yieldID = 0, YieldTypes.NUM_YIELD_TYPES - 1 do
	g_yieldTypes[ yieldID ] = ( GameInfo.Yields[ yieldID ] or {} ).Type or -1
end

-- g_popYield[ BuildingType ][ YieldType ] = summed per-pop yield
local g_popYield = {}
Try( "per-pop yield table", function()
	for row in GameInfo.Building_YieldChangesPerPop() do
		local b, y = row.BuildingType, row.YieldType
		if b and y then
			local t = g_popYield[ b ]
			if not t then
				t = {}
				g_popYield[ b ] = t
			end
			t[ y ] = ( t[ y ] or 0 ) + ( row.Yield or 0 )
		end
	end
end )

-- flat lists and per-building class info
local g_buildingList, g_buildingClass, g_isWonderBuilding = {}, {}, {}
for item in GameInfo.Buildings() do
	g_buildingList[ #g_buildingList + 1 ] = item
	local class = GameInfo.BuildingClasses[ item.BuildingClass ]
	g_buildingClass[ item.ID ] = class
	g_isWonderBuilding[ item.ID ] = ( class and ( class.MaxGlobalInstances > 0 or class.MaxPlayerInstances == 1 or class.MaxTeamInstances > 0 ) ) and true or false
end

local g_unitList, g_isCivilianUnit = {}, {}
for item in GameInfo.Units() do
	g_unitList[ #g_unitList + 1 ] = item
	g_isCivilianUnit[ item.ID ] = IsCivilianUnit( item )
end

local g_projectList = {}
for item in GameInfo.Projects() do
	g_projectList[ #g_projectList + 1 ] = item
end

local g_processList = {}
for item in GameInfo.Processes() do
	g_processList[ #g_processList + 1 ] = item
end

-- localized-name cache (language can't change mid-game)
local g_nameCache = {}
local function LocalName( key )
	if not key then return "" end
	local s = g_nameCache[ key ]
	if not s then
		s = L( key )
		g_nameCache[ key ] = s
	end
	return s
end

-- integer key for "already in queue" lookups
local function QueueKey( orderID, itemID )
	return orderID * 100000 + itemID
end

-------------------------------------------------
-- City Buildings List
-------------------------------------------------
local function SetupBuildingList( city, buildings, buildingIM )
	buildingIM.ResetInstances()
	if #buildings < 1 then
		return buildingIM.Commit()
	end
	buildings:sort( sortBuildings )

	local cityOwnerID = city:GetOwner()
	local cityOwner = Players[ cityOwnerID ]
	local isNotResistance = not city:IsResistance()
	local cityOwnerPerks = civBE_mode and cityOwner:GetAllActivePlayerPerkTypes()

	-- per-city values
	local population = city:GetPopulation()
	local foodPerPop = GameDefines.FOOD_CONSUMPTION_PER_POPULATION
	local isFoodShort = city:FoodConsumption() < foodPerPop * population
	local halfSpecialistUnhappiness = 0
	if civ5_mode and cityOwner:IsHalfSpecialistUnhappiness() then
		halfSpecialistUnhappiness = GameDefines.UNHAPPINESS_PER_POPULATION
			* ( ( city:IsCapital() and cityOwner:GetCapitalUnhappinessMod() or 0 ) + 100 )
			* ( cityOwner:GetUnhappinessMod() + 100 )
			* ( cityOwner:GetTraitPopUnhappinessMod() + 100 ) / 2e6
	end
	local numYields = YieldTypes.NUM_YIELD_TYPES - 1

	for i = 1, #buildings do
		local building, buildingName, greatWorkCount = unpack( buildings[i] )
		local buildingID = building.ID
		local buildingType = building.Type
		local buildingClassID = GameInfoTypes[ building.BuildingClass ] or -1
		local controls, isNewInstance = buildingIM.GetInstance()
		local buildingButton = controls.Button
		local textButton = controls.TextButton
		textButton:SetHide( true )

		if isNewInstance then
			buildingButton:RegisterCallback( Mouse.eRClick, BuildingPedia )
			buildingButton:RegisterCallback( Mouse.eLClick, SellBuilding )
			buildingButton:SetToolTipCallback( BuildingToolTip )
			controls.SellButton:SetHide( true )		-- the sell button is not used in this UI
		else
			-- recycle slot controls
			for _, slot in pairs( controls[1] or {} ) do
				g_slots:insert( slot )
				slot:ChangeParent( g_heap )
			end
			for _, slot in pairs( controls[2] or {} ) do
				g_works:insert( slot )
				slot:ChangeParent( g_heap )
			end
		end
		controls[1] = table()
		controls[2] = table()
		buildingButton:SetVoid1( buildingID )

		local slotStack = controls.SlotStack
		local instance	-- created lazily, only when a new slot control must be built

		controls.Portrait:SetHide( not IconHookup( building.PortraitIndex, 128, building.IconAtlas, controls.Portrait ) )

		-------------------
		-- Great Work Slots
		if greatWorkCount > 0 and buildingClassID >= 0 then
			local buildingGreatWorkSlot = building.GreatWorkSlotType and GameInfo.GreatWorkSlots[ building.GreatWorkSlotType ]
			if buildingGreatWorkSlot then
				if city:IsThemingBonusPossible( buildingClassID ) then
					textButton:SetText( " +" .. city:GetThemingBonus( buildingClassID ) )
					textButton:SetVoid1( buildingClassID )
					textButton:SetHide( false )
				end

				for n = 0, greatWorkCount - 1 do
					local slot = g_works:remove()
					if slot then
						slot:ChangeParent( slotStack )
					else
						instance = instance or {}
						ContextPtr:BuildInstanceForControl( "Work", instance, slotStack )
						slot = instance.Button
						slot:RegisterCallback( Mouse.eLClick, YourCulturePopup )
						slot:RegisterCallback( Mouse.eMouseEnter, GreatWorkTooltip )
					end
					controls[2]:insert( slot )
					local greatWorkID = city:GetBuildingGreatWork( buildingClassID, n )
					slot:SetVoids( greatWorkID, buildingGreatWorkSlot.ID )
					if greatWorkID >= 0 then
						slot:SetTexture( buildingGreatWorkSlot.FilledIcon )
						slot:RegisterCallback( Mouse.eRClick, GreatWorkPopup )
					else
						slot:SetTexture( buildingGreatWorkSlot.EmptyIcon )
						slot:ClearCallback( Mouse.eRClick )
					end
				end
			end
		end

		-------------------
		-- Specialist Slots
		local numSpecialistsInBuilding = city:GetNumSpecialistsInBuilding( buildingID )
		local specialistType = building.SpecialistType
		local specialist = GameInfo.Specialists[ specialistType ]
		if specialist then
			for slotID = 1, city:GetNumSpecialistsAllowedByBuilding( buildingID ) do
				local isFilled = slotID <= numSpecialistsInBuilding
				local slot = g_slots:remove()
				if slot then
					slot:ChangeParent( slotStack )
				else
					instance = instance or {}
					ContextPtr:BuildInstanceForControl( "Slot", instance, slotStack )
					slot = instance.Button
					slot:RegisterCallback( Mouse.eRClick, SpecialistPedia )
					slot:SetToolTipCallback( SpecialistTooltip )
				end
				controls[1]:insert( slot )
				if civ5_mode then
					slot:SetTexture( isFilled and g_slotTexture[ specialistType ] or "CitizenEmpty.dds" )
				elseif instance and instance.Portrait then
					IconHookup( specialist.PortraitIndex, 45, specialist.IconAtlas, instance.Portrait )
					instance.Portrait:SetHide( not isFilled )
				end
				slot:SetVoids( buildingID, slotID )
				if g_isViewingMode then
					slot:ClearCallback( Mouse.eLClick )
				else
					slot:RegisterCallback( Mouse.eLClick, ToggleSpecialist )
				end
			end
		end

		-------------------
		-- Building stats / bonuses
		local maintenanceCost = tonumber( building[ g_maintenanceCurrency ] ) or 0
		local defenseChange = tonumber( building.Defense ) or 0
		local hitPointChange = tonumber( building.ExtraCityHitPoints ) or 0
		local buildingCultureRate = ( not gk_mode and tonumber( building.Culture ) or 0 )
			+ ( specialist and city:GetCultureFromSpecialist( specialist.ID ) or 0 ) * numSpecialistsInBuilding
		local tips = table()

		if civ5_mode then
			local happinessChange = ( tonumber( building.Happiness ) or 0 ) + ( tonumber( building.UnmoddedHappiness ) or 0 )
				+ cityOwner:GetExtraBuildingHappinessFromPolicies( buildingID )
				+ halfSpecialistUnhappiness * numSpecialistsInBuilding
			tips:insertIf( happinessChange ~= 0 and happinessChange .. "[ICON_HAPPINESS_1]" )
		else
			local healthChange = ( tonumber( building.Health ) or 0 ) + ( tonumber( building.UnmoddedHealth ) or 0 ) + cityOwner:GetExtraBuildingHealthFromPolicies( buildingID )
			for _, perkID in ipairs( cityOwnerPerks ) do
				healthChange = healthChange + Game.GetPlayerPerkBuildingClassPercentHealthChange( perkID, buildingClassID )
				defenseChange = defenseChange + Game.GetPlayerPerkBuildingClassCityStrengthChange( perkID, buildingClassID )
				hitPointChange = hitPointChange + Game.GetPlayerPerkBuildingClassCityHPChange( perkID, buildingClassID )
				maintenanceCost = maintenanceCost + Game.GetPlayerPerkBuildingClassEnergyMaintenanceChange( perkID, buildingClassID )
			end
			tips:insertIf( healthChange ~= 0 and healthChange .. "[ICON_HEALTH_1]" )
		end

		-- yields
		local popYieldRow = g_popYield[ buildingType ]
		for yieldID = 0, numYields do
			local isProducing = isNotResistance
			local rate = Game.GetBuildingYieldChange( buildingID, yieldID )
			if gk_mode then
				rate = rate + cityOwner:GetPlayerBuildingClassYieldChange( buildingClassID, yieldID )
					+ city:GetReligionBuildingClassYieldChange( buildingClassID, yieldID )
				if bnw_mode then
					rate = rate + city:GetLeagueBuildingClassYieldChange( buildingClassID, yieldID )
				end
			end
			if civBE_mode then
				for _, perkID in ipairs( cityOwnerPerks ) do
					rate = rate + Game.GetPlayerPerkBuildingClassFlatYieldChange( perkID, buildingClassID, yieldID )
				end
			end
			if specialist then
				rate = rate + numSpecialistsInBuilding * city:GetSpecialistYield( specialist.ID, yieldID )
			end

			if yieldID == YieldTypes.YIELD_CULTURE then
				rate = rate + buildingCultureRate
			elseif yieldID == YieldTypes.YIELD_FOOD then
				if isFoodShort then
					rate = rate + foodPerPop * numSpecialistsInBuilding / 2
				end
				isProducing = true
			end

			local perPop = popYieldRow and popYieldRow[ g_yieldTypes[ yieldID ] ]
			if perPop then
				rate = rate + perPop * population / 100
			end

			if isProducing and rate ~= 0 then
				tips:insert( rate .. tostring( YieldIcons[ yieldID ] ) )
			end
		end

		if civ5_mode and building.IsReligious then
			buildingName = L( "TXT_KEY_RELIGIOUS_BUILDING", buildingName, cityOwner:GetStateReligionKey() )
		end
		if city:GetNumFreeBuilding( buildingID ) > 0 then
			buildingName = buildingName .. " (" .. LocalName( "TXT_KEY_FREE" ) .. ")"
		else
			tips:insertIf( maintenanceCost ~= 0 and -maintenanceCost .. g_currencyIcon )
		end
		controls.Name:SetText( buildingName )

		tips:insertIf( defenseChange ~= 0 and defenseChange / 100 .. "[ICON_STRENGTH]" )
		tips:insertLocalizedIfNonZero( "TXT_KEY_PEDIA_DEFENSE_HITPOINTS", hitPointChange )

		controls.Label:ChangeParent( controls.Stack )
		controls.Label:SetText( tips:concat( " " ) )
		slotStack:CalculateSize()
		if slotStack:GetSizeX() + controls.Label:GetSizeX() < 254 then
			controls.Label:ChangeParent( slotStack )
		end
		controls.Stack:CalculateSize()
		buildingButton:SetSizeY( math_max( 64, controls.Stack:GetSizeY() + 16 ) )
	end
	return buildingIM.Commit()
end

-------------------------------------------
-- Production Selection List Management
-------------------------------------------
local g_lastPurchaseClock = 0

local function SelectionPurchase( orderID, itemID, yieldID, soundKey )
	-- own city, not in viewing mode (except Venice's purchase-only puppets), our turn in multiplayer
	local city = GetSelectedPurchaseCity()
	if not city then
		return
	end
	local now = os.clock()
	if now - g_lastPurchaseClock < 0.3 then	-- ignore double clicks
		return
	end
	local cityOwnerID = city:GetOwner()
	if not city:IsPuppet() or ( IsVenicePuppet( city ) and yieldID == g_yieldCurrency )	-- Venice exception, gold only
	then
		local cityID = city:GetID()
		local isPurchase
		if orderID == OrderTypes.ORDER_TRAIN then
			if cityIsCanPurchase( city, true, true, itemID, -1, -1, yieldID ) then
				Game.CityPurchaseUnit( city, itemID, yieldID )
				isPurchase = true
			end
		elseif orderID == OrderTypes.ORDER_CONSTRUCT then
			if cityIsCanPurchase( city, true, true, -1, itemID, -1, yieldID ) then
				Game.CityPurchaseBuilding( city, itemID, yieldID )
				Network.SendUpdateCityCitizens( cityID )
				isPurchase = true
			end
		elseif orderID == OrderTypes.ORDER_CREATE then
			if cityIsCanPurchase( city, true, true, -1, -1, itemID, yieldID ) then
				Game.CityPurchaseProject( city, itemID, yieldID )
				isPurchase = true
			end
		end
		if isPurchase then
			g_lastPurchaseClock = now
			Events.SpecificCityInfoDirty( cityOwnerID, cityID, CityUpdateTypes.CITY_UPDATE_TYPE_BANNER )
			Events.SpecificCityInfoDirty( cityOwnerID, cityID, CityUpdateTypes.CITY_UPDATE_TYPE_PRODUCTION )
			if soundKey then
				Events.AudioPlay2DSound( soundKey )
			end
		end
	end
end

local function AddSelectionItem( city, item, selectionList, orderID, cityCanProduce,
			unitID, buildingID, projectID,
			cityGetProductionTurnsLeft, cityGetGoldCost, cityGetFaithCost )

	local itemID = item.ID
	local name = item.Description

	local turnsLeft, canProduce = false, false
	if not g_isViewingMode then
		turnsLeft = cityCanProduce( city, itemID, 0, 1 )	-- 0 = /continue, 1 = testvisible
		if turnsLeft or g_isDebugMode then
			canProduce = cityCanProduce( city, itemID )
		end
	end

	local canBuyWithGold, goldCost, canBuyWithFaith, faithCost
	if unitID then
		if civBE_mode then
			local bestUpgradeInfo = GameInfo.UnitUpgrades[ g_activePlayer:GetBestUnitUpgrade( unitID ) ]
			name = bestUpgradeInfo and bestUpgradeInfo.Description or name
		end
		if cityGetGoldCost and cityIsCanPurchase( city, false, false, unitID, buildingID, projectID, g_yieldCurrency ) then
			goldCost = cityGetGoldCost( city, itemID )
			canBuyWithGold = cityIsCanPurchase( city, true, true, unitID, buildingID, projectID, g_yieldCurrency )
		end
		if cityGetFaithCost and cityIsCanPurchase( city, false, false, unitID, buildingID, projectID, YieldTypes.YIELD_FAITH ) then
			faithCost = cityGetFaithCost( city, itemID, true )
			canBuyWithFaith = cityIsCanPurchase( city, true, true, unitID, buildingID, projectID, YieldTypes.YIELD_FAITH )
		end
	end

	local alreadyBuilt = buildingID and buildingID >= 0 and city:IsHasBuilding( buildingID )
	if turnsLeft or goldCost or faithCost or ( g_isDebugMode and not alreadyBuilt ) then
		turnsLeft = turnsLeft and ( cityGetProductionTurnsLeft and cityGetProductionTurnsLeft( city, itemID ) or -1 )
		return selectionList:insert{ item, orderID, LocalName( name ), turnsLeft, canProduce, goldCost, canBuyWithGold, faithCost, canBuyWithFaith }
	end
end

local function SortSelectionList( a, b )
	return a[3] < b[3]
end

local g_maxQueueLength = 7

-- True if the Automate checkbox (AutoCityProduction.lua) is on for this city.
-- That script keeps the flag in the save data; the key format must match its SaveKey().
local function IsCityAutomated( city )
	local ok, value = pcall( function()
		return Modding.OpenSaveData().GetValue( "AutoCity_" .. tostring( city:GetOwner() ) .. "_" .. tostring( city:GetID() ) )
	end )
	return ok and value == 1
end
local g_SelectionListCallBacks = {
	Button = {
		[Mouse.eLClick] = function( orderID, itemID )
			local city = GetSelectedModifiableCity()
			if city and not city:IsPuppet() then
				-- queue full: reject
				if city:GetOrderQueueLength() >= g_maxQueueLength then
					return Events.AudioPlay2DSound( "AS2D_INTERFACE_BUTTON_CLICK_DISABLED" )
				end
				-- Game.CityPushOrder( city, orderID, itemID, repeatBuild, replaceQueue, bottomOfQueue )
				-- Shift -> bottomOfQueue = false -> front of the queue
				-- Automated city -> behind your earlier picks, ahead of everything else,
				-- except processes (they never finish, so would block the queue)
				if orderID ~= OrderTypes.ORDER_MAINTAIN and IsCityAutomated( city ) then
					AutoFill.PushPick( city, orderID, itemID, UI.ShiftKeyDown() )
				else
					Game.CityPushOrder( city, orderID, itemID, false, false, not UI.ShiftKeyDown() )
				end
				local cityOwnerID, cityID = city:GetOwner(), city:GetID()
				Events.SpecificCityInfoDirty( cityOwnerID, cityID, CityUpdateTypes.CITY_UPDATE_TYPE_BANNER )
				Events.SpecificCityInfoDirty( cityOwnerID, cityID, CityUpdateTypes.CITY_UPDATE_TYPE_PRODUCTION )
				Events.SerialEventCityScreenDirty()
			end
		end,
		-- right click buys: units (gold, or faith if only faith works) and buildings
		-- (gold, or faith if only faith works) in all cities, except Venice puppet cities.
		-- Purchasable-but-unaffordable units and buildings play the fail sound and show an alert.
		-- Anything that can't be purchased at all, Ctrl + right click, and everything else opens the Pedia.
		[Mouse.eRClick] = function( orderID, itemID )
			if not UI.CtrlKeyDown() then
				local city = GetSelectedPurchaseCity()
				if city then
					local isVenicePuppet = IsVeniceCity( city ) and city:IsPuppet()
					if not isVenicePuppet then
						if orderID == OrderTypes.ORDER_TRAIN then
							-- Affordable right now with gold?
							if cityIsCanPurchase( city, true, true, itemID, -1, -1, g_yieldCurrency ) then
								return SelectionPurchase( orderID, itemID, g_yieldCurrency, "AS2D_INTERFACE_CITY_SCREEN_PURCHASE" )
							-- Affordable right now with faith?
							elseif cityIsCanPurchase( city, true, true, itemID, -1, -1, YieldTypes.YIELD_FAITH ) then
								return SelectionPurchase( orderID, itemID, YieldTypes.YIELD_FAITH, "AS2D_INTERFACE_FAITH_PURCHASE" )
							-- Trainable here, but not affordable
							else
								Events.AudioPlay2DSound( "AS2D_INTERFACE_COUP_FAIL" )
								local unit = GameInfo.Units[ itemID ]
								local unitName = unit and L( unit.Description ) or "unit"

								-- Civilian units (Settlers, Workers, Great People, etc.) have no combat strength
								local isCivilian = unit and ( unit.Combat or 0 ) == 0 and ( unit.RangedCombat or 0 ) == 0

								if isCivilian then
									Events.GameplayAlertMessage( "Insufficient gold to purchase " .. unitName )
								else
									Events.GameplayAlertMessage( "Insufficient gold to purchase " .. unitName )
								end
								return
							end

						elseif orderID == OrderTypes.ORDER_CONSTRUCT then
							-- Affordable right now with gold?
							if cityIsCanPurchase( city, true, true, -1, itemID, -1, g_yieldCurrency ) then
								return SelectionPurchase( orderID, itemID, g_yieldCurrency, "AS2D_INTERFACE_CITY_SCREEN_PURCHASE" )
							-- Affordable right now with faith?
							elseif cityIsCanPurchase( city, true, true, -1, itemID, -1, YieldTypes.YIELD_FAITH ) then
								return SelectionPurchase( orderID, itemID, YieldTypes.YIELD_FAITH, "AS2D_INTERFACE_FAITH_PURCHASE" )
							-- Purchasable in principle (gold or faith), but not affordable
							elseif cityIsCanPurchase( city, false, false, -1, itemID, -1, g_yieldCurrency )
								or cityIsCanPurchase( city, false, false, -1, itemID, -1, YieldTypes.YIELD_FAITH )
							then
								Events.AudioPlay2DSound( "AS2D_INTERFACE_COUP_FAIL" )
								local building = GameInfo.Buildings[ itemID ]
								local buildingName = building and L( building.Description ) or "building"
								Events.GameplayAlertMessage( "Insufficient gold to purchase " .. buildingName )
								return
							end
						end
					end
				end
			end
			return SelectionPedia( orderID, itemID )
		end,
	},
	GoldButton = {
		[Mouse.eLClick] = function( orderID, itemID )
			return SelectionPurchase( orderID, itemID, g_yieldCurrency, "AS2D_INTERFACE_CITY_SCREEN_PURCHASE" )
		end,
	},
	FaithButton = {
		[Mouse.eLClick] = function( orderID, itemID )
			return SelectionPurchase( orderID, itemID, YieldTypes.YIELD_FAITH, "AS2D_INTERFACE_FAITH_PURCHASE" )
		end,
	},
}
local g_SelectionListTooltips = {
	Button = SelectionToolTip,
	GoldButton = function( control )
		return OrderItemTooltip( UI_GetHeadSelectedCity(), control:IsDisabled(), g_yieldCurrency, control:GetVoid1(), control:GetVoid2() )
	end,
	FaithButton = function( control )
		return OrderItemTooltip( UI_GetHeadSelectedCity(), control:IsDisabled(), YieldTypes.YIELD_FAITH, control:GetVoid1(), control:GetVoid2() )
	end,
}

-- first character of a string, safe for multi-byte UTF-8
local function FirstLetter( text )
	text = tostring( text or "" )
	text = text:gsub( "^%s*%[COLOR_[%w_]+%]", "" )
	local icon = text:match( "^%s*(%[ICON_[%w_]+%])" )
	if icon then
		return icon
	end
	return Locale.ToUpper( text:match( "[%z\1-\127\194-\244][\128-\191]*" ) or text )
end

local g_initialCache = {}
local function CachedInitial( text )
	local s = g_initialCache[ text ]
	if not s then
		s = FirstLetter( text )
		g_initialCache[ text ] = s
	end
	return s
end

local function SetupSelectionList( itemList, selectionIM, cityOwnerID, getUnitPortraitIcon, nameMode )
	itemList:sort( SortSelectionList )
	selectionIM.ResetInstances()
	local cash = g_activePlayer:GetGold()
	local faith = gk_mode and g_activePlayer:GetFaith() or 0
	for i = 1, #itemList do
		local item, orderID, itemDescription, turnsLeft, canProduce, goldCost, canBuyWithGold, faithCost, canBuyWithFaith = unpack( itemList[i] )
		local itemID = item.ID
		if g_isDebugMode then
			goldCost, canBuyWithGold, faithCost, canBuyWithFaith = nil
		end
		local instance, isNewInstance = selectionIM.GetInstance()
		if isNewInstance then
			SetupCallbacks( instance, g_SelectionListTooltips, "EUI_CityViewLeftTooltip", g_SelectionListCallBacks )
		end
		instance.DisabledProduction:SetHide( canProduce or not ( canBuyWithGold or canBuyWithFaith ) )
		instance.Disabled:SetHide( canProduce or canBuyWithGold or canBuyWithFaith )
		if getUnitPortraitIcon then
			local iconIndex, iconAtlas = getUnitPortraitIcon( itemID, cityOwnerID )
			IconHookup( iconIndex, 64, iconAtlas, instance.Portrait )
		else
			IconHookup( item.PortraitIndex, 64, item.IconAtlas, instance.Portrait )
		end

		if nameMode == "none" then
			instance.Name:SetText( "" )
			instance.Name:SetHide( true )
		else
			instance.Name:SetHide( false )	-- instances are reused, so always reset this
			instance.Name:SetText( nameMode == "initial" and CachedInitial( itemDescription ) or itemDescription )
		end

		if turnsLeft then
			if turnsLeft > -1 and turnsLeft <= 999 then
				instance.Turns:LocalizeAndSetText( turnsLeft )
			else
				instance.Turns:LocalizeAndSetText( "TXT_KEY_PRODUCTION_HELP_INFINITE_TURNS" )
			end
		end
		instance.Turns:SetHide( not turnsLeft )
		instance.Button:SetVoids( orderID, itemID )

		instance.GoldButton:SetHide( not goldCost )
		if goldCost then
			instance.GoldButton:SetDisabled( not canBuyWithGold )
			instance.GoldButton:SetAlpha( canBuyWithGold and 1 or 0.5 )
			instance.GoldButton:SetVoids( orderID, itemID )
			instance.GoldButton:SetText( ( cash >= goldCost and goldCost or "[COLOR_WARNING_TEXT]" .. ( goldCost - cash ) .. "[ENDCOLOR]" ) .. g_currencyIcon )
		end
		instance.FaithButton:SetHide( not faithCost )
		if faithCost then
			instance.FaithButton:SetDisabled( not canBuyWithFaith )
			instance.FaithButton:SetAlpha( canBuyWithFaith and 1 or 0.5 )
			instance.FaithButton:SetVoids( orderID, itemID )
			instance.FaithButton:SetText( ( faith >= faithCost and faithCost or "[COLOR_WARNING_TEXT]" .. ( faithCost - faith ) .. "[ENDCOLOR]" ) .. "[ICON_PEACE]" )
		end
	end
	return selectionIM.Commit()
end

-------------------------------
-- Production Queue Management
-------------------------------
local function RemoveQueueItem( queuedItemNumber )
	local city = GetSelectedModifiableCity()
	if city and queuedItemNumber then
		local queueLength = city:GetOrderQueueLength()
		if queueLength > queuedItemNumber then
			Game.SelectedCitiesGameNetMessage( GameMessageTypes.GAMEMESSAGE_POP_ORDER, queuedItemNumber )
			local picks = AutoFill.picks
			if picks.cityID == city:GetID() and queuedItemNumber < picks.count then
				picks.count = picks.count - 1
			end
			-- AddNotification changes game state locally, so never do it in multiplayer
			if queueLength < 2 and not Game.IsNetworkMultiPlayer() then
				local strTooltip = L( "TXT_KEY_NOTIFICATION_NEW_CONSTRUCTION", city:GetNameKey() )
				g_activePlayer:AddNotification( NotificationTypes.NOTIFICATION_PRODUCTION, strTooltip, strTooltip, city:GetX(), city:GetY(), -1, -1 )
			end
		end
	end
end

-- Dragging: entering another queue box while the left button is held swaps the dragged
-- item with it. Indices are validated against the live queue, and nothing is predicted
-- locally; the refresh that follows only redraws the queue strip (see UpdateStuffNow).
local function SwapQueueItem( queuedItemNumber )
	if g_queuedItemNumber and queuedItemNumber and Controls.QueueSlider:IsTrackingLeftMouseButton() then
		local a, b = g_queuedItemNumber, queuedItemNumber
		if a ~= b then
			local city = GetSelectedModifiableCity()
			if a > b then a, b = b, a end
			if city and a >= 0 and b < city:GetOrderQueueLength() then
				g_leftTipControls.Box:SetHide( true )	-- no stale tooltip over the moving items
				for i = a, b - 1 do
					Game.SelectedCitiesGameNetMessage( GameMessageTypes.GAMEMESSAGE_SWAP_ORDER, i )
				end
				for i = b - 2, a, -1 do
					Game.SelectedCitiesGameNetMessage( GameMessageTypes.GAMEMESSAGE_SWAP_ORDER, i )
				end
			end
		end
	end
	g_queuedItemNumber = queuedItemNumber or g_queuedItemNumber
end

-- check project unit prereq
local function IsProjectPrereqMet( item )
	local prereq = item.ProjectPrereq
	if not prereq then
		return true
	end
	local projectID = GameInfoTypes[ prereq ]
	if not projectID then
		return false
	end
	return Teams[ g_activePlayer:GetTeam() ]:GetProjectCount( projectID ) > 0
end

-- unique units that must only show for their civilization
local g_civOnlyUnits = {
	UNIT_SIAMESE_MONK = "CIVILIZATION_SIAM",
	UNIT_HUN_SHAMAN = "CIVILIZATION_HUNS",
}

local function IsUnitAllowedForCiv( item )
	local civ = g_civOnlyUnits[ item.Type ]
	if not civ then
		return true
	end
	local civInfo = GameInfo.Civilizations[ g_activePlayer:GetCivilizationType() ]
	return civInfo and civInfo.Type == civ
end

-------------------------------------------------
-- Copy the current production to every city
-------------------------------------------------
-- Multiplayer: only our own cities, only on our turn (GetSelectedModifiableCity),
-- at most one Game.CityPushOrder per city (the same network call a manual click
-- uses). Eligibility is decided from synced, read-only state, nothing is predicted.
local g_lastCopyClock = 0

local function CanCopyOrderTo( city, orderID, itemID )
	local queueLength = city:GetOrderQueueLength()
	if queueLength >= g_maxQueueLength then
		return false
	end
	for i = 0, queueLength - 1 do
		local queuedOrder, queuedItem = city:GetOrderFromQueue( i )
		if queuedOrder == orderID and queuedItem == itemID then
			return false	-- already queued, so pressing twice is harmless
		end
	end
	if orderID == OrderTypes.ORDER_TRAIN then
		return city:CanTrain( itemID )
	elseif orderID == OrderTypes.ORDER_CONSTRUCT then
		return city:CanConstruct( itemID )
	elseif orderID == OrderTypes.ORDER_MAINTAIN then
		return city:CanMaintain( itemID )
	end
	return false
end

local function CopyProductionToAllCities()
	local source = GetSelectedModifiableCity()	-- own city, not viewing mode, our turn in MP
	if not source or source:GetOrderQueueLength() < 1 then
		return
	end
	local now = os.clock()
	if now - g_lastCopyClock < 0.5 then	-- ignore double clicks
		return
	end

	-- only the FIRST item of the queue (index 0) is copied, never the rest of it
	local orderID, itemID = source:GetOrderFromQueue( 0 )
	-- limited items (wonders, projects) are never copied
	if not orderID or not itemID or orderID < 0 or itemID < 0
		or orderID == OrderTypes.ORDER_CREATE
		or ( orderID == OrderTypes.ORDER_CONSTRUCT and g_isWonderBuilding[ itemID ] )
	then
		return Events.AudioPlay2DSound( "AS2D_INTERFACE_BUTTON_CLICK_DISABLED" )
	end
	g_lastCopyClock = now

	local sourceID = source:GetID()
	local atBottom = not UI.ShiftKeyDown()
	local count = 0
	for city in g_activePlayer:Cities() do
		if city:GetID() ~= sourceID and not city:IsPuppet() and CanCopyOrderTo( city, orderID, itemID ) then
			Game.CityPushOrder( city, orderID, itemID, false, false, atBottom )
			count = count + 1
		end
	end
	Events.GameplayAlertMessage( "Production copied to " .. count .. ( count == 1 and " city" or " cities" ) )
end
AutoFill.CopyQueue = CopyProductionToAllCities
-- Redraws the production queue strip only. This is all a drag needs, because
-- swapping items changes neither the queue length nor which items are queued.
-- Returns the set of queued items (for the selection lists).
local function UpdateQueueStrip( city, cityID, cityOwnerID )
	local queueLength = city:GetOrderQueueLength()
	local currentProductionPerTurnTimes100 = city:GetCurrentProductionDifferenceTimes100( false, false )
	local isGeneratingProduction = not bnw_mode or ( currentProductionPerTurnTimes100 > 0 )
	local isMaintain = false
	local isQueueEmpty = queueLength < 1
	Controls.ProductionFinished:SetHide( true )

	-- production stored and needed
	local storedProduction = city:GetProduction() + city:GetOverflowProduction() + city:GetFeatureProduction()
	local productionNeeded = 1E-99
	if isGeneratingProduction and not isQueueEmpty and not city:IsProductionProcess() then
		productionNeeded = city:GetProductionNeeded()
		if not productionNeeded or productionNeeded <= 0 then
			productionNeeded = 1E-99
		end
	end
	local storedProductionPlusThisTurn = storedProduction + currentProductionPerTurnTimes100 / 100

	Controls.PQmeter:SetPercents( math_min( storedProduction / productionNeeded, 1 ), math_min( storedProductionPlusThisTurn / productionNeeded, 1 ) )
	Controls.ProdPerTurnLabel:LocalizeAndSetText( "TXT_KEY_CITYVIEW_PERTURN_TEXT", currentProductionPerTurnTimes100 / 100 )
	-- round to nearest (1.9 shows as 2)
	Controls.ProdPerTurnLabel2:LocalizeAndSetText( "TXT_KEY_CITYVIEW_PERTURN_TEXT", math_floor( currentProductionPerTurnTimes100 / 100 + 0.5 ) )
	Controls.ProductionPortraitButton:SetHide( false )

	g_ProdQueueIM.ResetInstances()
	local queueItems = {}

	for queuedItemNumber = 0, math_max( queueLength - 1, 0 ) do
		local orderID, itemID, _, isRepeat, isReallyRepeat
		if isQueueEmpty then
			local item = g_finishedItems[ cityID ]
			if item then
				orderID, itemID = unpack( item )
				Controls.ProductionFinished:SetHide( false )
			end
		else
			orderID, itemID, _, isRepeat = city:GetOrderFromQueue( queuedItemNumber )
			if orderID and itemID then
				queueItems[ QueueKey( orderID, itemID ) ] = true
			end
		end

		local instance, portraitSize
		if queuedItemNumber == 0 then
			instance = Controls	-- callbacks for the first entry are registered once at load
			portraitSize = g_portraitSize
		else
			portraitSize = 64	-- was 45; 64px atlas art has about 45px visible
			instance = g_ProdQueueIM.GetInstance()
			if not instance.callbacksReady then
				instance.callbacksReady = true
				instance.PQbox:RegisterCallback( Mouse.eMouseEnter, SwapQueueItem )
				instance.PQbox:RegisterCallback( Mouse.eRClick, RemoveQueueItem )
				instance.PQbox:RegisterCallback( Mouse.eLClick, RemoveQueueItem )
				instance.PQbox:SetToolTipCallback( ProductionToolTip )
				instance.PQremove:RegisterCallback( Mouse.eLClick, RemoveQueueItem )
			end
			instance.PQdisabled:SetHide( not isMaintain )
		end
		instance.PQbox:SetVoid1( queuedItemNumber )
		instance.PQremove:SetHide( true )
		instance.PQremove:SetVoid1( queuedItemNumber )

		local itemInfo, turnsRemaining, portraitOffset, portraitAtlas

		if orderID == OrderTypes.ORDER_TRAIN then
			itemInfo = GameInfo.Units
			turnsRemaining = city:GetUnitProductionTurnsLeft( itemID, queuedItemNumber )
			portraitOffset, portraitAtlas = UI_GetUnitPortraitIcon( itemID, cityOwnerID )
			isReallyRepeat = isRepeat
		elseif orderID == OrderTypes.ORDER_CONSTRUCT then
			itemInfo = GameInfo.Buildings
			turnsRemaining = city:GetBuildingProductionTurnsLeft( itemID, queuedItemNumber )
		elseif orderID == OrderTypes.ORDER_CREATE then
			itemInfo = GameInfo.Projects
			turnsRemaining = city:GetProjectProductionTurnsLeft( itemID, queuedItemNumber )
		elseif orderID == OrderTypes.ORDER_MAINTAIN then
			itemInfo = GameInfo.Processes
			isMaintain = true
			isReallyRepeat = true
		end
		local item = itemInfo and itemID and itemInfo[ itemID ]
		if item then
			IconHookup( portraitOffset or item.PortraitIndex, portraitSize, portraitAtlas or item.IconAtlas, instance.PQportrait )
			instance.PQname:LocalizeAndSetText( item.Description )
			if not ( isMaintain or isQueueEmpty ) then
				if isGeneratingProduction and turnsRemaining then
					instance.PQturns:LocalizeAndSetText( turnsRemaining )
				else
					instance.PQturns:LocalizeAndSetText( "TXT_KEY_PRODUCTION_HELP_INFINITE_TURNS" )
				end
			end
		else
			instance.PQname:LocalizeAndSetText( "TXT_KEY_PRODUCTION_NO_PRODUCTION" )
		end
		instance.PQturns:SetHide( isMaintain or isQueueEmpty or not item )
		instance.PQportrait:SetHide( not item )
		if isReallyRepeat then
			isMaintain = true
			instance.PQrank:SetText( "[ICON_TURNS_REMAINING]" )
		else
			instance.PQrank:SetText( ( not isMaintain and queueLength > 1 and ( queuedItemNumber + 1 ) .. "." ) or "" )
		end
	end

	g_ProdQueueIM.Commit()
	return queueItems
end

-- Rebuilds the selection lists (units, buildings, wonders, projects, processes)
local function UpdateSelectionLists( city, cityOwnerID, isVeniceException, queueItems )
	local isSelectionList = not g_isViewingMode or isVeniceException or g_isDebugMode
	Controls.SelectionScrollPanel:SetHide( not isSelectionList )
	if isSelectionList then
		local civilianSelectList = table()
		local unitSelectList = table()
		local buildingSelectList = table()
		local wonderSelectList = table()
		local processSelectList = table()

		-- buildings & wonders
		local orderID = OrderTypes.ORDER_CONSTRUCT
		for i = 1, #g_buildingList do
			local item = g_buildingList[i]
			local id = item.ID
			-- an existing building is never offered (outside debug mode), skip the expensive checks
			if not queueItems[ QueueKey( orderID, id ) ] and ( g_isDebugMode or not city:IsHasBuilding( id ) ) then
				AddSelectionItem( city, item,
					g_isWonderBuilding[ id ] and wonderSelectList or buildingSelectList,
					orderID, city.CanConstruct,
					-1, id, -1,
					city.GetBuildingProductionTurnsLeft,
					city.GetBuildingPurchaseCost,
					city.GetBuildingFaithPurchaseCost )
			end
		end

		-- units
		orderID = OrderTypes.ORDER_TRAIN
		for i = 1, #g_unitList do
			local item = g_unitList[i]
			if IsProjectPrereqMet( item ) and IsUnitAllowedForCiv( item ) then
				AddSelectionItem( city, item,
					g_isCivilianUnit[ item.ID ] and civilianSelectList or unitSelectList,
					orderID, city.CanTrain,
					item.ID, -1, -1,
					city.GetUnitProductionTurnsLeft,
					city.GetUnitPurchaseCost,
					city.GetUnitFaithPurchaseCost )
			end
		end
		-- projects
		orderID = OrderTypes.ORDER_CREATE
		for i = 1, #g_projectList do
			local item = g_projectList[i]
			if not queueItems[ QueueKey( orderID, item.ID ) ] then
				AddSelectionItem( city, item, processSelectList, orderID, city.CanCreate,
					-1, -1, item.ID,
					city.GetProjectProductionTurnsLeft,
					city.GetProjectPurchaseCost,
					city.GetProjectFaithPurchaseCost )
			end
		end
		-- processes
		orderID = OrderTypes.ORDER_MAINTAIN
		for i = 1, #g_processList do
			local item = g_processList[i]
			if not queueItems[ QueueKey( orderID, item.ID ) ] then
				AddSelectionItem( city, item, processSelectList, orderID, city.CanMaintain )
			end
		end

		SetupSelectionList( unitSelectList, g_UnitSelectIM, cityOwnerID, UI_GetUnitPortraitIcon, "initial" )
		SetupSelectionList( civilianSelectList, g_CivilianSelectIM, cityOwnerID, UI_GetUnitPortraitIcon, "initial" )
		SetupSelectionList( buildingSelectList, g_BuildingSelectIM, nil, nil, "initial" )
		SetupSelectionList( wonderSelectList, g_WonderSelectIM, nil, nil, "none" )
		SetupSelectionList( processSelectList, g_ProcessSelectIM, nil, nil, "none" )
	end
end

local function UpdateCityProductionQueueNow( city, cityID, cityOwnerID, isVeniceException )
	local queueItems = UpdateQueueStrip( city, cityID, cityOwnerID )
	Try( "selection lists", UpdateSelectionLists, city, cityOwnerID, isVeniceException, queueItems )
	return ResizeProdQueue()
end

-- Light refresh used while an item is being dragged
local function UpdateQueueOnly()
	local city = UI_GetHeadSelectedCity()
	if city then
		g_skipQueueResize = true
		local ok, err = pcall( UpdateQueueStrip, city, city:GetID(), city:GetOwner() )
		g_skipQueueResize = false
		if not ok then
			print( "EUI city view error in queue drag refresh: " .. tostring( err ) )
		end
	end
end

-------------------------------------------------
-- Plot buttons (citizen management and tile buying)
-------------------------------------------------
local function PlotButtonClicked( plotIndex )
	local city = GetSelectedModifiableCity()
	local plot = city and plotIndex and city:GetCityIndexPlot( plotIndex )
	if plot then
		local workingCity = plot:GetWorkingCity()
		local outside = not workingCity or workingCity:GetID() ~= city:GetID() or workingCity:GetOwner() ~= city:GetOwner()
		-- plotIndex 0 (the city center) resets all forced tiles
		Network.SendDoTask( city:GetID(), TaskTypes.TASK_CHANGE_WORKING_PLOT, plotIndex, -1, false )
		if outside then
			return Network.SendUpdateCityCitizens( city:GetID() )
		end
	end
end

local function BuyPlotAnchorButtonClicked( plotIndex )
	local city = GetSelectedModifiableCity()
	if city and plotIndex then
		local plot = city:GetCityIndexPlot( plotIndex )
		if plot then
			Network.SendCityBuyPlot( city:GetID(), plot:GetX(), plot:GetY() )
			Network.SendUpdateCityCitizens( city:GetID() )
			UI.UpdateCityScreen()
			Events.AudioPlay2DSound( "AS2D_INTERFACE_BUY_TILE" )
		end
	end
	return true
end

local function UpdatePlotButtonsNow()
	g_isPlotButtonsDirty = false
	local city = UI_GetHeadSelectedCity()
	if not ( city and UI.IsCityScreenUp() ) then
		return
	end

	g_PlotButtonIM.ResetInstances()
	g_BuyPlotButtonIM.ResetInstances()

	local cityArea = city:GetNumCityPlots() - 1
	Events_RequestYieldDisplay( YieldDisplayTypes_AREA, RadiusHexArea( cityArea ), city:GetX(), city:GetY() )

	local cityOwnerID = city:GetOwner()

	-- worked / workable tile buttons
	if g_workerHeadingOpen and not g_isViewingMode then
		for plotIndex = 0, cityArea do
			local plot = city:GetCityIndexPlot( plotIndex )
			if plot and plot:GetOwner() == cityOwnerID then
				local iconID, tipKey, clickable
				if city:IsWorkingPlot( plot ) then
					clickable = true
					if plotIndex == 0 then
						iconID, tipKey = 11, "TXT_KEY_CITYVIEW_CITY_CENTER"
					elseif city:IsForcedWorkingPlot( plot ) then
						iconID, tipKey = 10, "TXT_KEY_CITYVIEW_FORCED_WORK_TILE"
					else
						iconID, tipKey = 0, "TXT_KEY_CITYVIEW_GUVNA_WORK_TILE"
					end
				else
					local workingCity = plot:GetWorkingCity()
					if workingCity and workingCity:IsWorkingPlot( plot ) then
						iconID, tipKey, clickable = 12, "TXT_KEY_CITYVIEW_NUTHA_CITY_TILE", true
					elseif workingCity and workingCity:CanWork( plot ) then
						iconID, tipKey, clickable = 9, "TXT_KEY_CITYVIEW_UNWORKED_CITY_TILE", true
					elseif not ( plot:IsWater() and city:IsPlotBlockaded( plot ) ) and plot:IsVisibleEnemyUnit( cityOwnerID ) then
						iconID, tipKey = 13, "TXT_KEY_CITYVIEW_ENEMY_UNIT_CITY_TILE"
					end
				end
				if iconID then
					local worldPos = HexToWorld( ToHexFromGrid{ x = plot:GetX(), y = plot:GetY() } )
					local instance = g_PlotButtonIM.GetInstance()
					instance.PlotButtonAnchor:SetWorldPositionVal( worldPos.x + g_worldPositionOffset.x, worldPos.y + g_worldPositionOffset.y, worldPos.z + g_worldPositionOffset.z )
					instance.PlotButtonImage:LocalizeAndSetToolTip( tipKey )
					IconHookup( iconID, 45, "CITIZEN_ATLAS", instance.PlotButtonImage )
					local button = instance.PlotButtonImage
					if clickable then
						button:SetVoid1( plotIndex )
						button:RegisterCallback( Mouse.eLClick, PlotButtonClicked )
					else
						button:ClearCallback( Mouse.eLClick )
					end
				end
			end
		end
	end

	-- buy plot buttons
	if g_BuyPlotMode and not g_isViewingMode then
		local cash = g_activePlayer:GetGold()
		for plotIndex = 0, cityArea do
			local plot = city:GetCityIndexPlot( plotIndex )
			if plot then
				local x, y = plot:GetX(), plot:GetY()
				if city:CanBuyPlotAt( x, y, true ) then
					local worldPos = HexToWorld( ToHexFromGrid{ x = x, y = y } )
					local instance = g_BuyPlotButtonIM.GetInstance()
					local button = instance.BuyPlotAnchoredButton
					instance.BuyPlotButtonAnchor:SetWorldPositionVal( worldPos.x + g_worldPositionOffset2.x, worldPos.y + g_worldPositionOffset2.y, worldPos.z + g_worldPositionOffset2.z )
					local plotCost = city:GetBuyPlotCost( x, y )
					local canBuy = city:CanBuyPlotAt( x, y, false )
					local tip, txt, alpha
					if canBuy then
						tip = L( "TXT_KEY_CITYVIEW_CLAIM_NEW_LAND", plotCost )
						txt = plotCost
						alpha = 1
						button:SetVoid1( plotIndex )
						button:RegisterCallback( Mouse.eLClick, BuyPlotAnchorButtonClicked )
					else
						tip = L( "TXT_KEY_CITYVIEW_NEED_MONEY_BUY_TILE", plotCost )
						txt = "[COLOR_WARNING_TEXT]" .. ( plotCost - cash ) .. "[ENDCOLOR]"
						alpha = 0.5
					end
					button:SetDisabled( not canBuy )
					instance.BuyPlotButtonAnchor:SetAlpha( alpha )
					button:SetToolTipString( tip )
					instance.BuyPlotAnchoredButtonLabel:SetText( txt )
				end
			end
		end
	end

	g_PlotButtonIM.Commit()
	g_BuyPlotButtonIM.Commit()
end

-------------------------------------------------
-- City View Update (split into small parts)
-------------------------------------------------
local function FormatNumber( n )
	local absN = math_abs( n )
	if absN >= 1e9 then
		return string.format( "%.1fB", n / 1e9 )
	elseif absN >= 1e6 then
		return string.format( "%.1fM", n / 1e6 )
	elseif absN >= 1e3 then
		return string.format( "%.1fK", n / 1e3 )
	end
	return string.format( "%d", math_floor( n + 0.5 ) )
end

-- focus type -> radio button (entries whose focus type doesn't exist in this game are skipped)
local g_focusButtons = {}
local function AddFocusButton( focus, button )
	if focus ~= nil and button then
		g_focusButtons[ focus ] = button
	end
end
AddFocusButton( CityAIFocusTypes.NO_CITY_AI_FOCUS_TYPE, Controls.BalancedFocusButton )
AddFocusButton( CityAIFocusTypes.CITY_AI_FOCUS_TYPE_FOOD, Controls.FoodFocusButton )
AddFocusButton( CityAIFocusTypes.CITY_AI_FOCUS_TYPE_PRODUCTION, Controls.ProductionFocusButton )
AddFocusButton( g_focusCurrency, Controls.GoldFocusButton )
AddFocusButton( CityAIFocusTypes.CITY_AI_FOCUS_TYPE_SCIENCE, Controls.ResearchFocusButton )
AddFocusButton( CityAIFocusTypes.CITY_AI_FOCUS_TYPE_CULTURE, Controls.CultureFocusButton )
AddFocusButton( CityAIFocusTypes.CITY_AI_FOCUS_TYPE_GREAT_PEOPLE, Controls.GPFocusButton )
if gk_mode then
	AddFocusButton( CityAIFocusTypes.CITY_AI_FOCUS_TYPE_FAITH, Controls.FaithFocusButton )
end
for focus, button in pairs( g_focusButtons ) do
	button:SetVoid1( focus )
end

local function UpdateBanner( city, cityOwnerID, cityOwner, isCapital )
	Controls.CityCapitalIcon:SetHide( not isCapital )
	local isBlockaded = city:IsBlockaded()
	Controls.CityIsConnected:SetHide( isCapital or isBlockaded or not cityOwner:IsCapitalConnectedToCity( city ) or city:GetTeam() ~= Game.GetActiveTeam() )
	Controls.CityIsBlockaded:SetHide( not isBlockaded )

	local isRazing = city:IsRazing()
	Controls.CityIsRazing:SetHide( not isRazing )
	if isRazing then
		Controls.CityIsRazing:LocalizeAndSetToolTip( "TXT_KEY_CITY_BURNING", city:GetRazingTurns() )
	end

	Controls.CityIsPuppet:SetHide( not city:IsPuppet() )

	local isResistance = city:IsResistance()
	Controls.CityIsResistance:SetHide( not isResistance )
	if isResistance then
		Controls.CityIsResistance:LocalizeAndSetToolTip( "TXT_KEY_CITY_RESISTANCE", city:GetResistanceTurns() )
	end

	Controls.CityIsOccupied:SetHide( not ( civ5_mode and city:IsOccupied() and not city:IsNoOccupiedUnhappiness() ) )

	local cityName = Locale.ToUpper( city:GetName() )
	if isRazing then
		cityName = cityName .. " (" .. L"TXT_KEY_BURNING" .. ")"
	end
	local size = isCapital and Controls.CityCapitalIcon:GetSizeX() or 0
	Controls.CityNameTitleBarLabel:SetOffsetX( size / 2 )
	TruncateString( Controls.CityNameTitleBarLabel, math_abs( Controls.NextCityButton:GetOffsetX() ) * 2 - Controls.NextCityButton:GetSizeX() - size, cityName )

	Controls.Defense:SetText( math_floor( city:GetStrengthValue() / 100 ) )
	CivIconHookup( cityOwnerID, 64, Controls.CivIcon, Controls.CivIconBG, Controls.CivIconShadow, false, true )

	-- city damage
	local cityDamage = city:GetDamage()
	if cityDamage > 0 then
		local maxHitPoints = gk_mode and city:GetMaxHitPoints() or GameDefines.MAX_CITY_HIT_POINTS
		local percent = maxHitPoints > 0 and ( 1 - cityDamage / maxHitPoints ) or 0
		Controls.HealthMeter:SetPercent( percent )
		if percent > 0.66 then
			Controls.HealthMeter:SetTexture( "CityNamePanelHealthBarGreen.dds" )
		elseif percent > 0.33 then
			Controls.HealthMeter:SetTexture( "CityNamePanelHealthBarYellow.dds" )
		else
			Controls.HealthMeter:SetTexture( "CityNamePanelHealthBarRed.dds" )
		end
	end
	Controls.HealthFrame:SetHide( cityDamage <= 0 )

	-- growth meter and population
	local population = math_floor( city:GetPopulation() )
	local growthThreshold = city:GrowthThreshold()
	Controls.CityPopulationLabel:SetText( tostring( population ) )
	Controls.PeopleMeter:SetPercent( growthThreshold > 0 and math_min( city:GetFood() / growthThreshold, 1 ) or 0 )
	Controls.CityPopulationLabelSuffix:LocalizeAndSetText( "TXT_KEY_CITYVIEW_CITIZENS_TEXT", population )
	Controls.CityPop:SetText( FormatNumber( math_floor( 1000 * population ^ 2.8 + 0.5 ) ) )
	Controls.CityPopSuffix:LocalizeAndSetText( "TXT_KEY_POPS_MIL", population )
end

local function UpdateFocusAndSlackers( city )
	Controls.AvoidGrowthButton:SetCheck( city:IsForcedAvoidGrowth() )

	local focusButton = g_focusButtons[ city:GetFocusType() ] or Controls.BalancedFocusButton
	focusButton:SetCheck( true )

	local slackerCount = GameDefines.DEFAULT_SPECIALIST and city:GetSpecialistCount( GameDefines.DEFAULT_SPECIALIST ) or 0
	local showReset = city:GetNumForcedWorkingPlots() > 0 or slackerCount > 0
	Controls.ResetButton:SetHide( not showReset )
	Controls.ResetFooter:SetHide( not showReset )

	g_SlackerIM.ResetInstances()
	for i = 1, slackerCount do
		local slot = g_SlackerIM.GetInstance().Button
		slot:SetVoids( -1, i )
		slot:SetToolTipCallback( SpecialistTooltip )
		slot:SetTexture( g_slackerTexture )
		if g_isViewingMode then
			slot:ClearCallback( Mouse.eLClick )
		else
			slot:RegisterCallback( Mouse.eLClick, OnSlackersSelected )
		end
		slot:RegisterCallback( Mouse.eRClick, SpecialistPedia )
	end
	g_SlackerIM.Commit()
end

local function UpdateBuildings( city )
	local greatWorkBuildings = table()
	local specialistBuildings = table()
	local wonders = table()
	local otherBuildings = table()
	local noWondersWithSpecialistInThisCity = true

	for i = 1, #g_buildingList do
		local building = g_buildingList[i]
		local buildingID = building.ID
		if city:IsHasBuilding( buildingID ) then
			local buildingClass = g_buildingClass[ buildingID ]
			local buildings
			local greatWorkCount = civ5bnw_mode and building.GreatWorkCount or 0
			local areSpecialistsAllowed = city:GetNumSpecialistsAllowedByBuilding( buildingID ) > 0

			if buildingClass and ( buildingClass.MaxGlobalInstances > 0
				or buildingClass.MaxTeamInstances > 0
				or ( buildingClass.MaxPlayerInstances == 1 and not areSpecialistsAllowed ) )
			then
				buildings = wonders
				if areSpecialistsAllowed then
					noWondersWithSpecialistInThisCity = false
				end
			elseif areSpecialistsAllowed then
				buildings = specialistBuildings
			elseif greatWorkCount > 0 then
				buildings = greatWorkBuildings
			elseif greatWorkCount == 0 then	-- compatibility with Firaxis code exploit for invisibility
				buildings = otherBuildings
			end
			if buildings then
				buildings:insert{ building, L( building.Description ), greatWorkCount, areSpecialistsAllowed and GameInfoTypes[ building.SpecialistType ] or 999 }
			end
		end
	end

	local strMaintenanceTT = L( "TXT_KEY_BUILDING_MAINTENANCE_TT", city:GetTotalBaseBuildingMaintenance() )
	Controls.SpecialBuildingsHeader:SetToolTipString( strMaintenanceTT )
	Controls.BuildingsHeader:SetToolTipString( strMaintenanceTT )
	Controls.GreatWorkHeader:SetToolTipString( strMaintenanceTT )
	Controls.SpecialistControlBox:SetHide( #specialistBuildings < 1 )
	Controls.SpecialistControlBox2:SetHide( noWondersWithSpecialistInThisCity )

	-- each list is isolated, so one bad building can't hide the others
	Try( "specialist buildings", SetupBuildingList, city, specialistBuildings, g_SpecialBuildingsIM )
	Try( "wonders", SetupBuildingList, city, wonders, g_WondersIM )
	Try( "great work buildings", SetupBuildingList, city, greatWorkBuildings, g_GreatWorkIM )
	Try( "other buildings", SetupBuildingList, city, otherBuildings, g_BuildingsIM )
	Try( "auto fill specialists", AutoFill.UpdateRows, city )
	ResizeRightStack()
end

local function UpdateResourceDemanded( city )
	if city:GetResourceDemanded( true ) ~= -1 then
		local resourceInfo = GameInfo.Resources[ city:GetResourceDemanded() ]
		local weLoveTheKingDayCounter = city:GetWeLoveTheKingDayCounter()
		if resourceInfo and weLoveTheKingDayCounter > 0 then
			Controls.ResourceDemandedString:LocalizeAndSetText( "TXT_KEY_CITYVIEW_WLTKD_COUNTER", weLoveTheKingDayCounter )
			Controls.ResourceDemandedBox:LocalizeAndSetToolTip( "TXT_KEY_CITYVIEW_RESOURCE_FULFILLED_TT" )
		elseif resourceInfo then
			Controls.ResourceDemandedString:LocalizeAndSetText( "TXT_KEY_CITYVIEW_RESOURCE_DEMANDED", resourceInfo.IconString .. " " .. L( resourceInfo.Description ) )
			Controls.ResourceDemandedBox:LocalizeAndSetToolTip( "TXT_KEY_CITYVIEW_RESOURCE_DEMANDED_TT" )
		end
		Controls.ResourceDemandedBox:SetSizeX( Controls.ResourceDemandedString:GetSizeX() + 10 )
		Controls.ResourceDemandedBox:SetHide( not resourceInfo )
	else
		Controls.ResourceDemandedBox:SetHide( true )
	end
	-- city status icons sit right under "Resource Demanded", or take its place when it is hidden
	Controls.IconsStack:SetOffsetY( Controls.ResourceDemandedBox:IsHidden() and 50 or 0 )
	Controls.IconsStack:CalculateSize()
	Controls.IconsStack:ReprocessAnchoring()
	Controls.NotificationStack:CalculateSize()
	Controls.NotificationStack:ReprocessAnchoring()
end

local function UpdateTaskButton( city, cityID, cityOwner, isActivePlayerCity )
	local buttonToolTip, buttonLabel, taskID
	if isActivePlayerCity then
		if city:IsRazing() then
			taskID = TaskTypes.TASK_UNRAZE
			buttonLabel = L"TXT_KEY_CITYVIEW_UNRAZE_BUTTON_TEXT"
			buttonToolTip = L"TXT_KEY_CITYVIEW_UNRAZE_BUTTON_TT"
		elseif city:IsPuppet() and not ( bnw_mode and cityOwner:MayNotAnnex() ) then
			taskID = TaskTypes.TASK_ANNEX_PUPPET
			buttonLabel = L"TXT_KEY_POPUP_ANNEX_CITY"
			if civ5_mode then
				buttonToolTip = L( "TXT_KEY_POPUP_CITY_CAPTURE_INFO_ANNEX", cityOwner:GetUnhappinessForecast( city ) - cityOwner:GetUnhappiness() )
			end
		elseif not g_isViewingMode and cityOwner:CanRaze( city, true ) then
			buttonLabel = L"TXT_KEY_CITYVIEW_RAZE_BUTTON_TEXT"
			if cityOwner:CanRaze( city, false ) then
				taskID = TaskTypes.TASK_RAZE
				buttonToolTip = L"TXT_KEY_CITYVIEW_RAZE_BUTTON_TT"
			else
				-- we could raze this city if it weren't a capital
				buttonToolTip = L"TXT_KEY_CITYVIEW_RAZE_BUTTON_DISABLED_BECAUSE_CAPITAL_TT"
			end
		end
	end
	local button = Controls.CityTaskButton
	button:SetText( buttonLabel or "" )
	button:SetVoids( cityID, taskID or -1 )
	button:SetToolTipString( buttonToolTip or "" )
	button:SetDisabled( not taskID )
	button:SetHide( not buttonLabel )

	-- Puppet button: our own, normal (not viewing mode), non-capital city that isn't being razed.
	-- Civs that can't annex are excluded, as they could never take the city back.
	local puppetButton = Controls.PuppetCityButton
	if puppetButton then
		local canPuppet = isActivePlayerCity and not g_isViewingMode
			and not city:IsRazing() and not city:IsCapital()
			and not ( bnw_mode and cityOwner:MayNotAnnex() )
		puppetButton:SetVoids( cityID, canPuppet and TaskTypes.TASK_CREATE_PUPPET or -1 )
		puppetButton:SetToolTipString( "Make this city a puppet.[NEWLINE]Puppeted cities have reduced [ICON_STABILITY] corruption." )
		puppetButton:SetHide( not canPuppet )
	end

	local liberateButton = Controls.LiberateCityButton
	if liberateButton then
		local originalID = city:GetOriginalOwner()
		local original = Players[ originalID ]
		local canLiberate = isActivePlayerCity and original
			and original:GetTeam() ~= cityOwner:GetTeam() and not original:IsBarbarian()
			and not ( original:IsAlive() and Teams[ cityOwner:GetTeam() ]:IsAtWar( original:GetTeam() ) )
			and not city:IsRazing() and not city:IsCapital() and cityOwner:GetNumCities() > 1
			and not UI.IsPopupTypeOpen( ButtonPopupTypes.BUTTONPOPUP_CITY_CAPTURED )
			and not ( Game.IsNetworkMultiPlayer() and not cityOwner:IsTurnActive() )
		liberateButton:SetVoids( cityID, canLiberate and originalID or -1 )
		liberateButton:SetHide( not canLiberate )
		if canLiberate then
			liberateButton:SetToolTipString( "Liberate this city.[NEWLINE]Returns it to " .. L( original:GetCivilizationShortDescriptionKey() ) .. "." )
			-- sit beside the puppet button, or take its place when that one is hidden
			liberateButton:SetOffsetX( ( puppetButton and not puppetButton:IsHidden() ) and 104 or 10 )
		end
	end
end

local function UpdateYields( city )
	-- round to nearest (1.9 shows as 2)
	local currentGPT = city:GetYieldRateTimes100( g_yieldCurrency ) / 100
	Controls.GoldPerTurnLabel:LocalizeAndSetText( "TXT_KEY_CITYVIEW_PERTURN_TEXT", math_floor( currentGPT + 0.5 ) )

	if Game.IsOption( GameOptionTypes.GAMEOPTION_NO_SCIENCE ) then
		Controls.SciencePerTurnLabel:LocalizeAndSetText( "TXT_KEY_CITYVIEW_OFF" )
	else
		local currentSPT = city:GetYieldRateTimes100( YieldTypes.YIELD_SCIENCE ) / 100
		Controls.SciencePerTurnLabel:LocalizeAndSetText( "TXT_KEY_CITYVIEW_PERTURN_TEXT", math_floor( currentSPT + 0.5 ) )
	end

	local culturePerTurn, cultureStored, cultureNext
	if civ5_mode then
		culturePerTurn = city:GetJONSCulturePerTurn()
		cultureStored = city:GetJONSCultureStored()
		cultureNext = city:GetJONSCultureThreshold()
	else
		culturePerTurn = city:GetCulturePerTurn()
		cultureStored = city:GetCultureStored()
		cultureNext = city:GetCultureThreshold()
	end
	Controls.CulturePerTurnLabel:LocalizeAndSetText( "TXT_KEY_CITYVIEW_PERTURN_TEXT", culturePerTurn )
	if culturePerTurn > 0 then
		Controls.CultureTimeTillGrowthLabel:LocalizeAndSetText( "TXT_KEY_CITYVIEW_TURNS_TILL_TILE_TEXT", math_max( math_ceil( ( cultureNext - cultureStored ) / culturePerTurn ), 1 ) )
	end
	Controls.CultureTimeTillGrowthLabel:SetHide( culturePerTurn <= 0 )
	Controls.CultureMeter:SetPercent( cultureNext > 0 and math_min( cultureStored / cultureNext, 1 ) or 0 )

	if gk_mode then
		if Game.IsOption( GameOptionTypes.GAMEOPTION_NO_RELIGION ) then
			Controls.FaithPerTurnLabel:LocalizeAndSetText( "TXT_KEY_CITYVIEW_OFF" )
		else
			Controls.FaithPerTurnLabel:LocalizeAndSetText( "TXT_KEY_CITYVIEW_PERTURN_TEXT", city:GetFaithPerTurn() )
		end
	end

	local foodPerTurnTimes100 = city:FoodDifferenceTimes100()
	if city:IsFoodProduction() or foodPerTurnTimes100 == 0 then
		Controls.CityGrowthLabel:LocalizeAndSetText( "TXT_KEY_CITYVIEW_STAGNATION_TEXT" )
	elseif foodPerTurnTimes100 < 0 then
		Controls.CityGrowthLabel:LocalizeAndSetText( "TXT_KEY_CITYVIEW_STARVATION_TEXT" )
	else
		Controls.CityGrowthLabel:LocalizeAndSetText( "TXT_KEY_CITYVIEW_TURNS_TILL_CITIZEN_TEXT", city:GetFoodTurnsLeft() )
	end
	local currentFPT = foodPerTurnTimes100 / 100
	Controls.FoodPerTurnLabel:LocalizeAndSetText( foodPerTurnTimes100 >= 0 and "TXT_KEY_CITYVIEW_PERTURN_TEXT" or "TXT_KEY_CITYVIEW_PERTURN_TEXT_NEGATIVE", math_floor( currentFPT + 0.5 ) )
end

local function UpdateButtonStates( cityOwner )
	local isLocked = g_isViewingMode or ( cityOwner:GetNumCities() <= 1 )
	Controls.PrevCityButton:SetDisabled( isLocked )
	Controls.NextCityButton:SetDisabled( isLocked )

	for _, button in pairs( g_focusButtons ) do
		button:SetDisabled( g_isViewingMode )
	end
	Controls.AvoidGrowthButton:SetDisabled( g_isViewingMode )
	Controls.ResetButton:SetDisabled( g_isViewingMode )
	Controls.BoxOSlackers:SetDisabled( g_isViewingMode )
	Controls.EditButton:SetHide( g_isViewingMode )
end

local function UpdateSpecialistCheckboxes( city )
	local isNoAuto = city:IsNoAutoAssignSpecialists()
	Controls.NoAutoSpecialistCheckbox:SetCheck( isNoAuto )
	Controls.NoAutoSpecialistCheckbox:SetDisabled( g_isViewingMode )
	if bnw_mode then
		Controls.NoAutoSpecialistCheckbox2:SetCheck( isNoAuto )
		Controls.NoAutoSpecialistCheckbox2:SetDisabled( g_isViewingMode )
	end
end

local function UpdateCityViewNow()
	g_isCityViewDirty = false
	local city = UI_GetHeadSelectedCity()
	if not city then
		return
	end

	local cityID = city:GetID()
	local cityOwnerID = city:GetOwner()
	local cityOwner = Players[ cityOwnerID ]
	if not cityOwner then
		return
	end
	local isActivePlayerCity = cityOwnerID == g_activePlayerID
	local isCityCaptureViewingMode = UI.IsPopupTypeOpen( ButtonPopupTypes.BUTTONPOPUP_CITY_CAPTURED )
	local isWaitingForTurn = Game.IsNetworkMultiPlayer() and not g_activePlayer:IsTurnActive()
	g_isDebugMode = Game.IsDebugMode()
	g_isViewingMode = city:IsPuppet() or not isActivePlayerCity or isCityCaptureViewingMode or isWaitingForTurn

	local isVenicePuppet = IsVenicePuppet( city ) and not isCityCaptureViewingMode and not isWaitingForTurn
	g_isPurchaseOnly = isVenicePuppet and true or false

	-- every panel is isolated: an error in one of them doesn't stop the others
	if civ5_mode then
		Try( "specialist checkboxes", UpdateSpecialistCheckboxes, city )
	end
	Try( "banner", UpdateBanner, city, cityOwnerID, cityOwner, city:IsCapital() )
	Try( "focus and slackers", UpdateFocusAndSlackers, city )
	Try( "buildings", UpdateBuildings, city )
	Try( "resource demanded", UpdateResourceDemanded, city )
	Try( "task button", UpdateTaskButton, city, cityID, cityOwner, isActivePlayerCity )
	Try( "plot buttons", UpdatePlotButtonsNow )
	Try( "production queue", UpdateCityProductionQueueNow, city, cityID, cityOwnerID, isVenicePuppet )
	Try( "yields", UpdateYields, city )
	Try( "button states", UpdateButtonStates, cityOwner )
end

local function UpdateStuffBody()
	if g_isCityViewDirty then
		UpdateCityViewNow()
	end
	if g_isPlotButtonsDirty then
		Try( "plot buttons", UpdatePlotButtonsNow )
	end
end

-- Updates are coalesced: any number of dirty events within a frame result in one refresh.
-- While a queue item is being dragged, only the queue strip is redrawn (every swap makes the
-- game raise dirty events, and a full rebuild per swap is what made dragging laggy). The
-- update callback stays registered to watch for the mouse release, then does one full refresh.
local function UpdateStuffNow()
	if Controls.QueueSlider:IsTrackingLeftMouseButton() then
		if g_isCityViewDirty then
			g_isCityViewDirty = false
			g_dragDeferred = true
			UpdateQueueOnly()
		end
		return
	end
	ContextPtr:ClearUpdate()
	if g_dragDeferred then
		g_dragDeferred = false
		g_isCityViewDirty = true
	end
	return RunBatched( UpdateStuffBody )
end

local function UpdateCityView()
	g_isCityViewDirty = true
	return ContextPtr:SetUpdate( UpdateStuffNow )
end

local function UpdatePlotButtons()
	g_isPlotButtonsDirty = true
	return ContextPtr:SetUpdate( UpdateStuffNow )
end

local function UpdateOptionsAndCityView()
	g_isAutoClose = not ( g_options and g_options.GetValue and g_options.GetValue( "AutoClose" ) == 0 )
	g_FocusSelectIM.Collapse( false )
	Controls.BuyPlotCheckBox:SetCheck( g_BuyPlotMode )
	return UpdateCityView()
end

g_SpecialBuildingsIM = StackInstanceManager( "BuildingInstance", "Button", Controls.SpecialBuildingsStack, Controls.SpecialBuildingsHeader, ResizeRightStack )
g_GreatWorkIM = StackInstanceManager( "BuildingInstance", "Button", Controls.GreatWorkStack, Controls.GreatWorkHeader, ResizeRightStack )
g_WondersIM = StackInstanceManager( "BuildingInstance", "Button", Controls.WondersStack, Controls.WondersHeader, ResizeRightStack )
g_BuildingsIM = StackInstanceManager( "BuildingInstance", "Button", Controls.BuildingsStack, Controls.BuildingsHeader, ResizeRightStack )
g_SlackerIM = StackInstanceManager( "Slot", "Button", Controls.SlackerStack, Controls.SlackerHeader, ResizeRightStack )
g_ProdQueueIM = StackInstanceManager( "ProductionInstance", "PQbox", Controls.QueueStack, Controls.ProdBox, ResizeProdQueue, true )
g_UnitSelectIM = StackInstanceManager( "SelectionInstance", "Button", Controls.UnitButtonStack, Controls.UnitButton, ResizeProdQueue )
g_CivilianSelectIM = StackInstanceManager( "SelectionInstance", "Button", Controls.CivilianButtonStack, Controls.CivilianButton, ResizeProdQueue )
g_BuildingSelectIM = StackInstanceManager( "SelectionInstance", "Button", Controls.BuildingButtonStack, Controls.BuildingsButton, ResizeProdQueue )
g_WonderSelectIM = StackInstanceManager( "SelectionInstance", "Button", Controls.WonderButtonStack, Controls.WondersButton, ResizeProdQueue )
g_ProcessSelectIM = StackInstanceManager( "SelectionInstance", "Button", Controls.OtherButtonStack, Controls.OtherButton, ResizeProdQueue )
g_FocusSelectIM = StackInstanceManager( "", "", Controls.WorkerManagementBox, Controls.WorkerHeader,
	function( self, collapsed )
		g_workerHeadingOpen = not collapsed
		ResizeRightStack()
		UpdatePlotButtons()
	end, true, false )

local function SetToolTipString( toolTipFunc )
	local city = UI_GetHeadSelectedCity()
	if not city then
		return g_leftTipControls.Box:SetHide( true )
	end
	g_leftTipControls.Text:SetText( toolTipFunc( city ) or "" )
	g_leftTipControls.PortraitFrame:SetHide( true )
	return g_leftTipControls.Box:DoAutoSize()
end

local g_toolTips = {
	ProdBox = function() return SetToolTipString( GetProductionTooltip ) end,
	FoodBox = function() return SetToolTipString( GetFoodTooltip ) end,
	GoldBox = function() return SetToolTipString( GetGoldTooltip ) end,
	ScienceBox = function() return SetToolTipString( GetScienceTooltip ) end,
	CultureBox = function() return SetToolTipString( GetCultureTooltip ) end,
	FaithBox = function() return SetToolTipString( GetFaithTooltip ) end,
	ProductionPortraitButton = ProductionToolTip,
}
g_toolTips.PopulationBox = g_toolTips.FoodBox
Controls.ProductionPortraitButton:SetVoid1( 0 )

--------------
-- Rename City
local function RenameCity()
	-- only our own city, and not while waiting for our turn in multiplayer
	local city = GetSelectedCity()
	if city and city:GetOwner() == g_activePlayerID then
		return Events.SerialEventGameMessagePopup{
			Type = ButtonPopupTypes.BUTTONPOPUP_RENAME_CITY,
			Data1 = city:GetID(),
			Data2 = -1,
			Data3 = -1,
			Option1 = false,
			Option2 = false,
		}
	end
end

----------------
-- Citizen Focus
local FocusButtonBehavior = {
	[Mouse.eLClick] = function( focus )
		local city = GetSelectedModifiableCity()
		if city then
			Network.SendSetCityAIFocus( city:GetID(), focus )
			return Network.SendUpdateCityCitizens( city:GetID() )
		end
	end,
}

local g_callBacks = {
	BalancedFocusButton = FocusButtonBehavior,
	FoodFocusButton = FocusButtonBehavior,
	ProductionFocusButton = FocusButtonBehavior,
	GoldFocusButton = FocusButtonBehavior,
	ResearchFocusButton = FocusButtonBehavior,
	CultureFocusButton = FocusButtonBehavior,
	GPFocusButton = FocusButtonBehavior,
	FaithFocusButton = FocusButtonBehavior,

	AvoidGrowthButton = {
		[Mouse.eLClick] = function()
			local city = GetSelectedModifiableCity()
			if city then
				Network.SendSetCityAvoidGrowth( city:GetID(), not city:IsForcedAvoidGrowth() )
				return Network.SendUpdateCityCitizens( city:GetID() )
			end
		end,
	},
	CityTaskButton = {
		[Mouse.eLClick] = function( cityID, taskID, button )
			local city = GetSelectedCity()
			if city and taskID and taskID >= 0
				and city:GetID() == cityID and city:GetOwner() == g_activePlayerID
			then
				-- annex in one click, no confirmation
				if taskID == TaskTypes.TASK_ANNEX_PUPPET then
					if city:IsPuppet() then
						Network.SendDoTask( cityID, taskID, -1, -1, false )
						Network.SendUpdateCityCitizens( cityID )
					end
					return
				end
				return Events.SerialEventGameMessagePopup{
					Type = ButtonPopupTypes.BUTTONPOPUP_CONFIRM_CITY_TASK,
					Data1 = cityID,
					Data2 = taskID,
					Text = button:GetToolTipString(),
				}
			end
		end,
	},
	YesButton = {
		[Mouse.eLClick] = function( cityID, buildingID )
			Controls.SellBuildingConfirm:SetHide( true )
			-- ids are >= 0 (-1 = nothing pending), and the sale must still be valid for the selected city
			local city = GetSelectedModifiableCity()
			if city and cityID and buildingID and cityID >= 0 and buildingID >= 0
				and city:GetID() == cityID and city:IsBuildingSellable( buildingID )
			then
				Network.SendSellBuilding( cityID, buildingID )
				Network.SendUpdateCityCitizens( cityID )
			end
			return Controls.YesButton:SetVoids( -1, -1 )
		end,
	},
	NoButton = { [Mouse.eLClick] = CancelBuildingSale },
	NextCityButton = { [Mouse.eLClick] = GotoNextCity },
	PrevCityButton = { [Mouse.eLClick] = GotoPrevCity },
	ReturnToMapButton = { [Mouse.eLClick] = ExitCityScreen },
	ProductionPortraitButton = { [Mouse.eRClick] = ProductionPedia },
	-- void 0 / -1: remove all slackers
	BoxOSlackers = { [Mouse.eLClick] = OnSlackersSelected },
	-- void 0 = city center: resets all forced tiles
	ResetButton = { [Mouse.eLClick] = PlotButtonClicked },
	NoAutoSpecialistCheckbox = {
		[Mouse.eLClick] = function()
			local city = GetSelectedModifiableCity()
			if city then
				if city:IsNoAutoAssignSpecialists() then
					AutoFill.Clear( city )	-- game assignment takes over again, auto-fill would only fight it
				end
				return Game.SelectedCitiesGameNetMessage( GameMessageTypes.GAMEMESSAGE_DO_TASK, TaskTypes.TASK_NO_AUTO_ASSIGN_SPECIALISTS, -1, -1, not city:IsNoAutoAssignSpecialists() )
			end
		end,
	},
	EditButton = { [Mouse.eLClick] = RenameCity },
	CityNameTitleBarLabel = { [Mouse.eRClick] = RenameCity },
}
g_callBacks.NoAutoSpecialistCheckbox2 = g_callBacks.NoAutoSpecialistCheckbox
-- no confirmation: one click puppets the city (networked, so multiplayer safe)
g_callBacks.PuppetCityButton = {
	[Mouse.eLClick] = function( cityID, taskID )
		local city = GetSelectedModifiableCity()	-- our turn, our own city, not viewing mode
		if city and taskID == TaskTypes.TASK_CREATE_PUPPET and city:GetID() == cityID
			and not city:IsPuppet() and not city:IsRazing() and not city:IsCapital()
		then
			Network.SendDoTask( cityID, taskID, -1, -1, false )
			return Network.SendUpdateCityCitizens( cityID )
		end
	end,
}

g_callBacks.LiberateCityButton = {
	[Mouse.eLClick] = function( cityID, originalID )
		local city = GetSelectedCity()
		if city and originalID >= 0 and city:GetID() == cityID and city:GetOwner() == g_activePlayerID
			and city:GetOriginalOwner() == originalID and not city:IsRazing()
		then
			Network.SendLiberateMinor( originalID, cityID )	-- used for major civs too
			return ExitCityScreen()
		end
	end,
}

AutoFill.BuildRows()

Controls.GPFocusButton:SetHide( civBE_mode )
Controls.FaithBox:SetHide( civBE_mode or not gk_mode )
Controls.FaithFocusButton:SetHide( civBE_mode or not gk_mode )
Controls.TourismBox:SetHide( true )
Controls.GPHeader:SetHide( true )
Controls.GPStack:SetHide( true )

-- selection headers and grids are always visible, even when a list is empty
for _, name in ipairs{ "BuildingsButton", "BuildingGrid", "UnitButton", "UnitGrid", "WondersButton", "WonderGrid",
		"OtherButton", "OtherGrid", "CivilianButton", "CivilianGrid" } do
	Controls[ name ]:SetHide( false )
end

SetupCallbacks( Controls, g_toolTips, "EUI_CityViewLeftTooltip", g_callBacks )

-- Liberate button icon
do
	local row = GameInfo.Technologies[ LIBERATE_BUTTON_ICON ] or GameInfo.Units[ LIBERATE_BUTTON_ICON ]
		or GameInfo.Technologies.TECH_PHILOSOPHY
	for _, name in ipairs{ "LiberateCityShadow2", "LiberateCityShadow1", "LiberateCityIcon", "LiberateCityHighlight" } do
		if row and Controls[ name ] then
			IconHookup( row.PortraitIndex, 80, row.IconAtlas, Controls[ name ] )
		end
	end
end

-- Puppet button icon; the two shadows are the same icon tinted black in the XML
do
	local row = GameInfo.Technologies[ PUPPET_BUTTON_ICON ] or GameInfo.Units[ PUPPET_BUTTON_ICON ]
	if not row then
		print( "Puppet button: unknown tech or unit", PUPPET_BUTTON_ICON )
		row = GameInfo.Technologies.TECH_IRON_WORKING
	end
	for _, name in ipairs{ "PuppetCityShadow2", "PuppetCityShadow1", "PuppetCityIcon", "PuppetCityHighlight" } do
		if row and Controls[ name ] then
			IconHookup( row.PortraitIndex, 80, row.IconAtlas, Controls[ name ] )
		end
	end
end

Controls.BuyPlotCheckBox:RegisterCheckHandler( function( isChecked )
	g_BuyPlotMode = isChecked
	if g_options and g_options.SetValue then
		g_options.SetValue( "CityPlotPurchase", isChecked and 1 or 0 )
	end
	return UpdateCityView()
end )

Controls.PQbox:SetVoid1( 0 )
Controls.PQbox:RegisterCallback( Mouse.eMouseEnter, SwapQueueItem )
Controls.PQbox:RegisterCallback( Mouse.eRClick, RemoveQueueItem )
Controls.PQbox:RegisterCallback( Mouse.eLClick, RemoveQueueItem )
Controls.PQbox:SetToolTipCallback( ProductionToolTip )
Controls.PQremove:SetVoid1( 0 )
Controls.PQremove:RegisterCallback( Mouse.eLClick, RemoveQueueItem )

----------------------------------------------
-- Register Events
----------------------------------------------
Events.SerialEventCityScreenDirty.Add( UpdateCityView )
Events.SerialEventCityInfoDirty.Add( UpdateCityView )
Events.GameOptionsChanged.Add( UpdateOptionsAndCityView )
Events.SerialEventCityHexHighlightDirty.Add( UpdatePlotButtons )
UpdateOptionsAndCityView()

--------------------------
-- Enter City Screen Event
Events.SerialEventEnterCityScreen.Add(
function()
	local city = UI_GetHeadSelectedCity()
	if not g_isButtonPopupChooseProduction
		and city
		and city:GetOwner() == g_activePlayerID
		and not city:IsPuppet()
		and city:GetOrderQueueLength() < 1
	then
		g_isButtonPopupChooseProduction = true
		g_chainVisited = {}
	end

	LuaEvents.TryQueueTutorial( "CITY_SCREEN", true )

	g_queuedItemNumber = false
	g_dragDeferred = false
	Controls.RightScrollPanel:SetScrollValue( 0 )
end)

-------------------------
-- Exit City Screen Event
Events.SerialEventExitCityScreen.Add(
function()
	Events.ClearHexHighlights()	-- clears anything left over by other contexts

	-- we may get here after a player change, clear the UI if this is not the active player's city
	local city = UI_GetHeadSelectedCity()
	if not city or city:GetOwner() ~= g_activePlayerID then
		ClearCityUIInfo()
	end
	UI.ClearSelectedCities()
	LuaEvents.TryDismissTutorial( "CITY_SCREEN" )

	CancelBuildingSale()
	g_queuedItemNumber = false

	-- try and re-select the last unit selected
	if not UI.GetHeadSelectedUnit() then
		local unit = UI.GetLastSelectedUnit()
		if unit and unit:MovesLeft() > 0 then
			UI.SelectUnit( unit )
			UI.LookAtSelectionPlot()
		end
	end
	g_isViewingMode = true
	g_isPurchaseOnly = false
	return UI.SetCityScreenViewingMode( false )
end)

if civ5_mode then
	------------------------------------
	-- Strategic View State Change Event
	local NormalWorldPositionOffset = g_worldPositionOffset
	local NormalWorldPositionOffset2 = g_worldPositionOffset2
	local StrategicViewWorldPositionOffset = { x = 0, y = 20, z = 0 }
	Events.StrategicViewStateChanged.Add(
	function( bStrategicView )
		if bStrategicView then
			g_worldPositionOffset = StrategicViewWorldPositionOffset
			g_worldPositionOffset2 = StrategicViewWorldPositionOffset
		else
			g_worldPositionOffset = NormalWorldPositionOffset
			g_worldPositionOffset2 = NormalWorldPositionOffset2
		end
		return UpdateCityView()
	end)
end

--------------------------------------------
-- 'Active' (local human) player has changed (hotseat)
Events.GameplaySetActivePlayer.Add(
function( activePlayerID )
	g_activePlayerID = activePlayerID
	g_activePlayer = Players[ g_activePlayerID ]
	g_finishedItems = {}
	g_chainVisited = {}
	g_queuedItemNumber = false
	g_dragDeferred = false
	ClearCityUIInfo()
	if UI.IsCityScreenUp() then
		return ExitCityScreen()
	end
end)

Events.ActivePlayerTurnEnd.Add(
function()
	g_finishedItems = {}
	g_chainVisited = {}
	g_queuedItemNumber = false
	if Game.IsNetworkMultiPlayer() and UI.IsCityScreenUp() then
		g_isButtonPopupChooseProduction = false	-- don't let the exit chain open another city
		ExitCityScreen()
	end
end)

Events.ActivePlayerTurnStart.Add( UpdateCityView )
Events.ActivePlayerTurnStart.Add( function() Try( "auto fill specialists", AutoFill.Run ) end )

Events.SerialEventGameMessagePopup.Add(
function( popupInfo )
	if popupInfo.Type == ButtonPopupTypes.BUTTONPOPUP_CHOOSEPRODUCTION then
		Events.SerialEventGameMessagePopupProcessed.CallImmediate( ButtonPopupTypes.BUTTONPOPUP_CHOOSEPRODUCTION, 0 )
		Events.SerialEventGameMessagePopupShown( popupInfo )

		local cityID = popupInfo.Data1		-- city id
		local orderID = popupInfo.Data2		-- finished order id
		local itemID = popupInfo.Data3		-- finished item id
		local city = cityID and g_activePlayer:GetCityByID( cityID )

		if city and not UI.IsCityScreenUp() then
			if orderID and itemID and orderID >= 0 and itemID >= 0 then
				g_finishedItems[ cityID ] = { orderID, itemID }
			end
			g_isButtonPopupChooseProduction = true
			return UI.DoSelectCityAtPlot( city:Plot() )	-- open city screen
		end
	end
end)

Events.NotificationAdded.Add(
function( notificationID, notificationType, toolTip, strSummary, data1, data2, playerID )
	if notificationType == NotificationTypes.NOTIFICATION_PRODUCTION and playerID == g_activePlayerID then
		-- find the city this notification belongs to
		for city in g_activePlayer:Cities() do
			if strSummary == L( "TXT_KEY_NOTIFICATION_NEW_CONSTRUCTION", city:GetNameKey() ) then
				if data1 and data2 and data1 >= 0 and data2 >= 0 then
					g_finishedItems[ city:GetID() ] = { data1, data2 }
				end
				if city:GetGameTurnFounded() == Game.GetGameTurn() and not UI.IsCityScreenUp() then
					return UI.DoSelectCityAtPlot( city:Plot() )	-- open city screen
				end
				return
			end
		end
	end
end)

print( "Finished loading EUI city view", os.clock() )
end)

---------------------------------
-- Support for Modded Add-in UI's
---------------------------------
local g_uiAddins = {}
for addin in Modding.GetActivatedModEntryPoints( "CityViewUIAddin" ) do
	local addinFile = Modding.GetEvaluatedFilePath( addin.ModID, addin.Version, addin.File )
	local addinPath = addinFile.EvaluatedPath

	-- absolute path and filename without extension
	local extension = Path.GetExtension( addinPath )
	local ok, result = pcall( ContextPtr.LoadNewContext, ContextPtr, addinPath:sub( 1, #addinPath - #extension ) )
	if ok then
		table.insert( g_uiAddins, result )
	else
		print( addinPath, result )
	end
end

Controls.WorkerHeader:SetHide( true )