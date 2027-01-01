--==========================================================
-- UnitFlagManager (Optimized & Bug-Fixed for Multiplayer)
-- Fix: no cached unit userdata is kept; units are always re-fetched by ID
--==========================================================

--==========================================================
-- SETTINGS: true = on, false = off
--==========================================================
local g_Settings = {
	-- status badges (bottom right)
	Status = {
		heal		= true,
		alert		= true,
		fortify		= true,
		sleep		= true,
		auto		= true,
		setup		= true,
		intercept	= true,
		move		= true,
		flanked		= true,	-- enemy units flanked by two of yours
	},
	-- level badges (bottom left), military units only
	LevelHuman	= true,	-- human players, including you
	LevelAI		= true,	-- AI players, city states and barbarians
	-- other badges
	AttackReady	= true,	-- your aircraft that can still attack
	Cloud		= true,	-- units under a cloud (Dynamic Weather mod)
	CloudAlpha		= 0.55,	-- your own flags under a cloud, 0 to 1 (1 = no fading)
	CloudAlphaEnemy	= 0.00,	-- every other player's flags: all civs, city states, barbarians
	CargoCount	= true,	-- carried unit count (clicking it selects cargo)
	-- civilian units: hide their status badges
	HideTradeStatus	= true,	-- caravans, cargo ships and other trade units
	HideStatusUnits	= {		-- other unit types: remove the leading -- to hide
		--"UNIT_WORKER",
		--"UNIT_WORKBOAT",
		--"UNIT_SETTLER",
	},
	-- hover tooltip with unit name and quote
	Quotes			= true,
	QuoteOtherPlayers	= true,	-- enemy and neutral units too
	QuoteProfanity		= true,	-- expletives in enemy lines
	QuoteDelay			= 0.5,	-- seconds before the tooltip appears
	-- quotes which pop up over your units (selected, moved or attacking)
	PopupQuotes		= true,
	PopupChance		= 25,	-- percent per selection or order, 0 to 100
	PopupTime		= 4,	-- seconds fully visible
	PopupFadeIn		= 0.4,	-- seconds
	PopupFadeOut	= 0.8,	-- seconds
	PopupCooldown	= 8,	-- minimum seconds between popups
	-- other civs, city states and barbarians: when they move or attack nearby
	PopupOthers			= true,
	PopupChanceOthers	= 15,	-- percent per move or attack, 0 to 100
	PopupCooldownOthers	= 10,	-- minimum seconds between their popups
	PopupRange			= 4,	-- tiles from your units or cities
}

local math_max = math.max
local math_min = math.min
local math_pi = math.pi
local math_cos = math.cos
local math_sin = math.sin
local pairs = pairs
local pcall = pcall
local table_insert = table.insert
local table_remove = table.remove

include( "EUI_utilities" )
local IconLookup = EUI.IconLookup
local IconHookup = EUI.IconHookup
local CivIconHookup = EUI.CivIconHookup
local Color = EUI.Color
local GameInfo = EUI.GameInfoCache
local PrimaryColors = EUI.PrimaryColors
local BackgroundColors = EUI.BackgroundColors
include( "EUI_unit_include" )
local ShortUnitTip = EUI.ShortUnitTip
include( "UnitFlagQuotes" )

local ContextPtr = ContextPtr
local DomainTypes_DOMAIN_AIR = DomainTypes.DOMAIN_AIR
local Events = Events
local Game = Game
local GridToWorld = GridToWorld
local InStrategicView = InStrategicView
local Map_GetPlot = Map.GetPlot
local Map_GetPlotByIndex = Map.GetPlotByIndex
local Mouse = Mouse
local Players = Players
local Teams = Teams
local ToGridFromHex = ToGridFromHex
local UI_GetUnitFlagIcon = UI.GetUnitFlagIcon
local UI_GetUnitPortraitIcon = UI.GetUnitPortraitIcon
local UnitMoving = UnitMoving

local GetPlotNumUnits = Map_GetPlot(0,0).GetNumLayerUnits or Map_GetPlot(0,0).GetNumUnits
local GetPlotUnit = Map_GetPlot(0,0).GetLayerUnit or Map_GetPlot(0,0).GetUnit

local g_ScrapControls = Controls.AirCraftFlags --!!! TODO
local g_AirCraftFlags = Controls.AirCraftFlags
local g_CivilianFlags = Controls.CivilianFlags
local g_MilitaryFlags = Controls.MilitaryFlags
local g_GarrisonFlags = Controls.GarrisonFlags
local g_AirbaseControls = Controls.AirbaseFlags
local g_SelectedFlags = Controls.SelectedFlags
g_SelectedFlags:ChangeParent( ContextPtr:LookUpControl( "../SelectedUnitContainer" ) or ContextPtr )

local g_toolTipControls = {}
TTManager:GetTypeControlTable( "EUI_UnitTooltip", g_toolTipControls )
local g_VoiceTip = {}
TTManager:GetTypeControlTable( "UnitVoiceTooltip", g_VoiceTip )
local g_QuotesEnabled = g_Settings.Quotes and UnitVoice ~= nil
if g_Settings.Quotes and not UnitVoice then
	print( "UnitFlagQuotes.lua not found: unit quotes are off" )
end

local g_SelectedFlag
local g_SelectedCargo = {}
local g_AirbaseFlags = {}
local g_UnitFlags = {}
for i = -1, #Players do
	g_UnitFlags[i] = {}
end
local g_spareNewUnitFlags = {}
local g_spareAirbaseFlags = {}

-- Dirty-plot batching queue: stores plot INDEXES only (numbers), never plot objects
local g_DirtyPlots = {}
local g_HasDirtyPlots = false
-- Badge refresh queue: only flags that may have changed are refreshed
local g_DirtyFlags = {}		-- set of flags
local g_DirtyFlankPlots = {}	-- plot indexes whose surroundings need a flanking check
local g_RefreshOwn = false	-- all of the active player's flags
local g_RefreshAll = false	-- every flag (turn start, war, player change)

-- Reusable scratch tables to avoid per-plot GC allocations during AI turns
local g_TempFlags = {}
local g_TempAFlags = {}
local g_TempGFlags = {}
local g_TempAirbase = {}

local g_activePlayerID = Game.GetActivePlayer()
local g_activeTeamID = Game.GetActiveTeam()

local g_colorGreen = Color( 0, 1, 0, 1 )
local g_colorYellow = Color( 1, 1, 0, 1 )
local g_colorRed = Color( 1, 0, 0, 1 )
local g_colorWhite = Color( 1, 1, 1, 1 )

local DebugPrint = print

--==========================================================
-- Always fetch a fresh unit; never trust a cached userdata
--==========================================================
local function GetUnitSafe( playerID, unitID )
	if not playerID or not unitID then return nil end
	local player = Players[ playerID ]
	if not player then return nil end
	local unit = player:GetUnitByID( unitID )
	if unit and not unit:IsDead() then
		return unit
	end
	return nil
end

local function GetFlagUnit( flag )
	return GetUnitSafe( flag.m_PlayerID, flag.m_UnitID )
end

--==========================================================
-- Manage flag interactions with user
--==========================================================
local function UnitFlagClicked( playerID, unitID )
	Events.SerialEventUnitFlagSelected( playerID, unitID )
end

local function CargoFlagClicked( playerID, unitID )
	local unit = GetUnitSafe( playerID, unitID )
	if unit then
		local plot = unit:GetPlot()
		if plot then
			for i = 0, GetPlotNumUnits( plot ) - 1 do
				local cargoUnit = GetPlotUnit( plot, i )
				if cargoUnit and cargoUnit:GetTransportUnit() == unit then
					playerID, unitID = cargoUnit:GetOwner(), cargoUnit:GetID()
					if cargoUnit:CanMove() then break end
				end
			end
		end
	end
	Events.SerialEventUnitFlagSelected( playerID, unitID )
end

local function AirbaseFlagClicked( plotIndex )
	local plot = Map_GetPlotByIndex( plotIndex )
	if plot then
		local playerID, unitID
		for i = 0, GetPlotNumUnits( plot ) - 1 do
			local unit = GetPlotUnit( plot, i )
			if unit and not unit:IsCargo() and unit:GetDomainType() == DomainTypes_DOMAIN_AIR then
				playerID, unitID = unit:GetOwner(), unit:GetID()
				if unit:CanMove() then break end
			end
		end
		if playerID and unitID then
			Events.SerialEventUnitFlagSelected( playerID, unitID )
		end
	end
end

--==========================================================
local function SetFlagParent( flag )
	local targetParent
	if flag.m_IsSelected then
		targetParent = g_SelectedFlags
	elseif flag.m_TransportUnitID or flag.m_IsAirCraft then
		targetParent = g_AirCraftFlags
	elseif flag.m_IsCivilian then
		targetParent = g_CivilianFlags
	elseif flag.m_IsGarrisoned then
		targetParent = g_GarrisonFlags
	else
		targetParent = g_MilitaryFlags
	end

	-- Only reparent when the parent actually changes (avoids expensive C++ UI hierarchy churn)
	if flag.m_Parent ~= targetParent then
		flag.m_Parent = targetParent
		flag.Anchor:ChangeParent( targetParent )
	end
end

-- Only touch the control when the offset really changes (cache is reset when a flag is recycled)
local function SetFlagOffset( flag, x, y )
	if flag.m_OffX ~= x or flag.m_OffY ~= y then
		flag.m_OffX, flag.m_OffY = x, y
		flag.Container:SetOffsetVal( x, y )
	end
end

--==========================================================
local function UpdatePlotFlags( plotIndex )
	local plot = plotIndex and Map_GetPlotByIndex( plotIndex )
	if not plot then return end

	-- Clear reusable scratch arrays
	for i = #g_TempFlags, 1, -1 do g_TempFlags[i] = nil end
	for i = #g_TempAFlags, 1, -1 do g_TempAFlags[i] = nil end

	local flags = g_TempFlags
	local aflags = g_TempAFlags
	local unit, flag, n
	local numUnits = GetPlotNumUnits( plot )
	local city = plot:GetPlotCity()

	if city then
		for i = #g_TempGFlags, 1, -1 do g_TempGFlags[i] = nil end
		local gflags = g_TempGFlags
		local l, r, y = -43, 43, g_activeTeamID == city:GetTeam() and -39 or -36

		for i = 0, numUnits - 1 do
			unit = GetPlotUnit( plot, i )
			if unit then
				local playerFlags = g_UnitFlags[ unit:GetOwner() ]
				flag = playerFlags and playerFlags[ unit:GetID() ]
				if flag and flag.m_PlotIndex then
					if unit:IsCargo() then
						-- Cargo flags are positioned relative to their transport when selected
					elseif flag.m_IsAirCraft then
						aflags[ #aflags + 1 ] = flag
					elseif unit:IsGarrisoned() then
						gflags[ #gflags + 1 ] = flag
					else
						flags[ #flags + 1 ] = flag
					end
				end
			end
		end

		n = #flags
		if n == 1 then
			SetFlagOffset( flags[1], r, y )
			SetFlagParent( flags[1] )
		elseif n > 1 then
			local a = -math_min( 35 / (n - 1), 20 )
			local b = y - a
			for i = n, 1, -1 do
				SetFlagOffset( flags[i], r, a * i + b )
				SetFlagParent( flags[i] )
			end
		end

		n = #gflags
		if n == 1 then
			SetFlagOffset( gflags[1], l, y )
			SetFlagParent( gflags[1] )
		elseif n > 1 then
			local a = -math_min( 35 / (n - 1), 20 )
			local b = y - a
			for i = n, 1, -1 do
				SetFlagOffset( gflags[i], l, a * i + b )
				SetFlagParent( gflags[i] )
			end
		end
	else
		for i = 0, numUnits - 1 do
			unit = GetPlotUnit( plot, i )
			if unit then
				local playerFlags = g_UnitFlags[ unit:GetOwner() ]
				flag = playerFlags and playerFlags[ unit:GetID() ]
				if flag and flag.m_PlotIndex then
					if unit:IsCargo() then
						-- Cargo flags handled on selection
					elseif flag.m_IsAirCraft then
						aflags[ #aflags + 1 ] = flag
					else
						flags[ #flags + 1 ] = flag
					end
				end
			end
		end

		n = #flags
		if n == 1 then
			SetFlagOffset( flags[1], 0, 0 )
			SetFlagParent( flags[1] )
		elseif n > 1 then
			local a = -math_min( 35 / (n - 1), 20 )
			for i = n, 1, -1 do
				SetFlagOffset( flags[i], 0, (i - 1) * a )
				SetFlagParent( flags[i] )
			end
		end
	end

	n = #aflags
	flag = g_AirbaseFlags[ plotIndex ]
	if n > 0 then
		if not flag then
			flag = table_remove( g_spareAirbaseFlags )
			if flag then
				flag.Anchor:ChangeParent( g_AirbaseControls )
				flag.m_Count = nil
			else
				flag = {}
				ContextPtr:BuildInstanceForControl( "AirbaseFlag", flag, g_AirbaseControls )
				flag.Button:RegisterCallback( Mouse.eLClick, AirbaseFlagClicked )
			end
			g_AirbaseFlags[ plotIndex ] = flag
			local x, y, z = GridToWorld( plot:GetX(), plot:GetY() )
			flag.Anchor:SetWorldPositionVal( x, y, z + 35 )
			flag.Button:SetVoid1( plotIndex )
		end
		flag.Anchor:SetHide( not plot:IsVisible( g_activeTeamID, true ) )
		if flag.m_Count ~= n then
			flag.m_Count = n
			flag.Button:SetText( n )
			flag.Button:LocalizeAndSetToolTip( "TXT_KEY_STATIONED_AIRCRAFT", n )
		end
	elseif flag then
		g_AirbaseFlags[ plotIndex ] = nil
		flag.m_Count = nil
		flag.Anchor:ChangeParent( g_ScrapControls )
		table_insert( g_spareAirbaseFlags, flag )
	end

	-- Don't keep references to anything between calls
	for i = #aflags, 1, -1 do aflags[i] = nil end
end

--==========================================================
-- Status badge, one per flag (display only, safe in MP)
-- own units: unit orders (enemy orders are not revealed)
-- enemy units: flanked by two or more of my units
--==========================================================
local g_StatusIcons = {
	heal	= { atlas = "ABILITY_ATLAS", index = 32 },
	alert	= { atlas = "ABILITY_ATLAS", index = 14 },
	--fortify	= { atlas = "KRIS_SWORDSMAN_PROMOTION_ATLAS", index = 2 },
	fortify	= { atlas = "ABILITY_ATLAS", index = 15 },
	sleep	= { atlas = "ABILITY_ATLAS", index = 59 },
	auto	= { atlas = "ABILITY_ATLAS", index = 37 },
	setup	= { atlas = "ABILITY_ATLAS", index = 34 },
	intercept	= { atlas = "ABILITY_ATLAS", index = 27 },
	move	= { atlas = "ABILITY_ATLAS", index = 33 },
	flanked	= { atlas = "KRIS_SWORDSMAN_PROMOTION_ATLAS", index = 6 },
}
local g_StatusIconSize = 16 -- preferred size in pixels

-- Level badge, military units only. Levels above the last entry reuse it
local g_LevelIcons = {
	[2]	= { atlas = "PROMOTION_ATLAS", index = 44 },
	[3]	= { atlas = "PROMOTION_ATLAS", index = 45 },
	[4]	= { atlas = "PROMOTION_ATLAS", index = 46 },
	[5]	= { atlas = "PROMOTION_ATLAS", index = 21 },
	[6]	= { atlas = "KRIS_SWORDSMAN_PROMOTION_ATLAS", index = 3 },
}
local g_MaxLevelIcon = 6

-- Unit type names to IDs, so the test per flag is a single table lookup
local g_HideStatusUnitIDs = {}
for _, unitType in ipairs( g_Settings.HideStatusUnits ) do
	local unitID = GameInfoTypes[ unitType ]
	if unitID then
		g_HideStatusUnitIDs[ unitID ] = true
	else
		print( "Unit type not found:", unitType )
	end
end

-- Cloud badge: shown while a unit has the Dynamic Weather penalty
local g_CloudIcon = { atlas = "PROMOTION_ATLAS", index = 35 }
local g_CloudPromotion = GameInfoTypes["PROMOTION_DW_CLOUD"]	-- nil without that mod

-- Read each atlas once: use the smallest size that is at least the preferred one
local function LoadBadgeIcon( icon )
	for row in DB.Query( "SELECT IconSize, Filename, IconsPerRow FROM IconTextureAtlases WHERE Atlas = ? ORDER BY IconSize", icon.atlas ) do
		local size, perRow = row.IconSize, tonumber( row.IconsPerRow )
		icon.size = size
		icon.texture = row.Filename
		icon.x = ( icon.index % perRow ) * size
		icon.y = math.floor( icon.index / perRow ) * size
		if size >= g_StatusIconSize then break end
	end
	if not icon.texture then
		print( "Badge icon atlas not found:", icon.atlas )
	end
end

for _, icon in pairs( g_StatusIcons ) do
	LoadBadgeIcon( icon )
end
for _, icon in pairs( g_LevelIcons ) do
	LoadBadgeIcon( icon )
end
LoadBadgeIcon( g_CloudIcon )

-- Order is priority: the first status that applies is shown.
-- Healing and alert units can also have fortify turns, fortified units report
-- the sleep activity, and workers that are building report a mission
local function GetUnitStatus( unit )
	local activity = unit:GetActivityType()
	if activity == ActivityTypes.ACTIVITY_HEAL then
		return "heal"
	elseif unit:IsAutomated() then
		return "auto"
	elseif activity == ActivityTypes.ACTIVITY_INTERCEPT then
		return "intercept"
	elseif unit:IsSetUpForRangedAttack() then
		return "setup"
	elseif activity == ActivityTypes.ACTIVITY_SENTRY then
		return "alert"
	elseif unit:GetFortifyTurns() > 0 then
		return "fortify"
	elseif activity == ActivityTypes.ACTIVITY_SLEEP then
		return "sleep"
	elseif activity == ActivityTypes.ACTIVITY_MISSION and unit:GetBuildType() == -1 then
		return "move"
	end
end

-- Enemy military unit with at least two of my military units next to it
local function IsFlanked( unit )
	if not unit:IsCombatUnit() or unit:IsGarrisoned()
		or not Teams[ g_activeTeamID ]:IsAtWar( unit:GetTeam() )
	then
		return false
	end
	local plot = unit:GetPlot()
	if not plot then return false end
	local x, y = plot:GetX(), plot:GetY()
	local count = 0
	for direction = 0, DirectionTypes.NUM_DIRECTION_TYPES - 1 do
		local adjacentPlot = Map.PlotDirection( x, y, direction )
		if adjacentPlot then
			for i = 0, GetPlotNumUnits( adjacentPlot ) - 1 do
				local other = GetPlotUnit( adjacentPlot, i )
				if other and other:GetOwner() == g_activePlayerID
					and other:IsCombatUnit()
					and not other:IsEmbarked()
					and other:GetDomainType() ~= DomainTypes_DOMAIN_AIR
				then
					count = count + 1
					if count >= 2 then return true end
				end
			end
		end
	end
	return false
end

-- Show a badge texture on a flag control, or hide the control
local function SetBadgeIcon( control, icon )
	if icon and icon.texture then
		control:SetSizeVal( icon.size, icon.size )
		control:SetTexture( icon.texture )
		control:SetTextureOffsetVal( icon.x, icon.y )
		control:ReprocessAnchoring()
		control:SetHide( false )
	else
		control:SetHide( true )
	end
end

local function UpdateStatusIcon( flag, unit )
	local status = false
	if unit and not flag.m_HideStatus then
		if flag.m_PlayerID == g_activePlayerID then
			status = GetUnitStatus( unit ) or false
		elseif IsFlanked( unit ) then
			status = "flanked"
		end
	end
	if status and not g_Settings.Status[ status ] then
		status = false
	end
	if flag.m_Status == status then return end
	flag.m_Status = status

	SetBadgeIcon( flag.StatusIcon, status and g_StatusIcons[ status ] )
end

--==========================================================
-- Level badge, military units only, switched separately for humans and AI
--==========================================================
local function UpdateLevelIcon( flag, unit )
	local level = false
	if unit and flag.m_IsMilitary then
		-- tested on each refresh: in multiplayer the AI can take over a human's slot
		local show
		if Players[ flag.m_PlayerID ]:IsHuman() then
			show = g_Settings.LevelHuman
		else
			show = g_Settings.LevelAI
		end
		local unitLevel = show and unit:GetLevel() or 0
		if unitLevel >= 2 then
			level = math_min( unitLevel, g_MaxLevelIcon )
		end
	end
	if flag.m_Level == level then return end
	flag.m_Level = level

	SetBadgeIcon( flag.LevelIcon, level and g_LevelIcons[ level ] )
end

local function UpdateCloudIcon( flag, unit )
	local clouded = ( g_Settings.Cloud and g_CloudPromotion and unit
		and unit:IsHasPromotion( g_CloudPromotion ) ) and true or false
	-- alpha is checked first: the flag's side can change (hotseat, observer)
	local alpha = 1
	if clouded then
		alpha = flag.m_PlayerID == g_activePlayerID
			and g_Settings.CloudAlpha or g_Settings.CloudAlphaEnemy
	end
	if flag.m_Alpha ~= alpha then
		flag.m_Alpha = alpha
		flag.Container:SetAlpha( alpha )
	end
	if flag.m_Cloud == clouded then return end
	flag.m_Cloud = clouded

	SetBadgeIcon( flag.CloudIcon, clouded and g_CloudIcon )
end

--==========================================================
-- Group number from GroupMove, own units only (display only, safe in MP)
--==========================================================
local g_GroupPlayerID = -1
local g_GroupSlots = {}	-- unitID -> group number

local function UpdateGroupNumber( flag )
	local slot = flag.m_PlayerID == g_activePlayerID
		and g_GroupPlayerID == g_activePlayerID
		and g_GroupSlots[ flag.m_UnitID ] or false
	if flag.m_Group == slot then return end
	flag.m_Group = slot

	if slot then
		flag.GroupNumber:SetText( tostring( slot ) )
	end
	flag.GroupNumber:SetHide( not slot )
end

-- All badges share one unit lookup
local function UpdateBadges( flag )
	local unit = GetFlagUnit( flag )
	UpdateStatusIcon( flag, unit )
	UpdateLevelIcon( flag, unit )
	UpdateCloudIcon( flag, unit )
	UpdateGroupNumber( flag )
end

--==========================================================
-- "Can still attack / sweep" icon, own aircraft only (display only, safe in MP)
--==========================================================
local function UpdateAttackReady( flag )
	local isReady = false
	if g_Settings.AttackReady and flag.m_IsAirCraft and flag.m_PlayerID == g_activePlayerID then
		local unit = GetFlagUnit( flag )
		isReady = unit ~= nil
			and unit:GetBaseRangedCombatStrength() > 0
			and unit:CanMove()
			and not unit:IsOutOfAttacks()
	end
	flag.AttackReady:SetHide( not isReady )
end

local function RefreshFlag( flag )
	UpdateBadges( flag )
	if flag.m_IsAirCraft then
		UpdateAttackReady( flag )
	end
end

-- Flanking depends on neighbours: mark the flags on a plot and the six around it
local function MarkFlagsAround( plotIndex )
	local plot = Map_GetPlotByIndex( plotIndex )
	if not plot then return end
	local x, y = plot:GetX(), plot:GetY()
	for direction = -1, DirectionTypes.NUM_DIRECTION_TYPES - 1 do
		local p = plot
		if direction >= 0 then
			p = Map.PlotDirection( x, y, direction )
		end
		if p then
			for i = 0, GetPlotNumUnits( p ) - 1 do
				local unit = GetPlotUnit( p, i )
				local playerFlags = unit and g_UnitFlags[ unit:GetOwner() ]
				local flag = playerFlags and playerFlags[ unit:GetID() ]
				if flag then
					g_DirtyFlags[ flag ] = true
				end
			end
		end
	end
end

local function RefreshDirtyBadges()
	for plotIndex in pairs( g_DirtyFlankPlots ) do
		g_DirtyFlankPlots[ plotIndex ] = nil
		MarkFlagsAround( plotIndex )
	end
	if g_RefreshAll then
		for _, playerFlags in pairs( g_UnitFlags ) do
			for _, flag in pairs( playerFlags ) do
				g_DirtyFlags[ flag ] = true
			end
		end
	elseif g_RefreshOwn then
		for _, flag in pairs( g_UnitFlags[ g_activePlayerID ] or {} ) do
			g_DirtyFlags[ flag ] = true
		end
	end
	g_RefreshAll, g_RefreshOwn = false, false

	for flag in pairs( g_DirtyFlags ) do
		g_DirtyFlags[ flag ] = nil
		RefreshFlag( flag )
	end
end

--==========================================================
-- Smooth movement of AI flags (display only, safe in MP)
-- Quick movement makes units jump: their flags glide instead
--==========================================================
local SLIDE_TIME = 0.2	-- seconds, raise for a slower glide

-- Distances are measured in tiles, so no world unit sizes are assumed
local g_TileWidth = math.abs( GridToWorld( 1, 0 ) - GridToWorld( 0, 0 ) )
local g_MinSlideSq = ( g_TileWidth * 0.5 )^2	-- smaller steps are the engine walking the unit
local g_MaxSlideSq = ( g_TileWidth * 8 )^2	-- longer jumps snap (map wrap, airlift, paradrop)

local g_Slides = {}	-- set of flags which are gliding

-- Put a flag at its destination at once
local function StopSlide( flag )
	if g_Slides[ flag ] then
		g_Slides[ flag ] = nil
		flag.m_X, flag.m_Y, flag.m_Z = flag.m_ToX, flag.m_ToY, flag.m_ToZ
		flag.Anchor:SetWorldPositionVal( flag.m_X, flag.m_Y, flag.m_Z )
	end
end

local function StopAllSlides()
	for flag in pairs( g_Slides ) do
		StopSlide( flag )
	end
end

local function AdvanceSlides( dt )
	for flag in pairs( g_Slides ) do
		local t = flag.m_SlideT + dt / SLIDE_TIME
		if t >= 1 then
			StopSlide( flag )
		else
			flag.m_SlideT = t
			local k = t * ( 2 - t )	-- ease out
			local x = flag.m_FromX + ( flag.m_ToX - flag.m_FromX ) * k
			local y = flag.m_FromY + ( flag.m_ToY - flag.m_FromY ) * k
			local z = flag.m_FromZ + ( flag.m_ToZ - flag.m_FromZ ) * k
			flag.m_X, flag.m_Y, flag.m_Z = x, y, z
			flag.Anchor:SetWorldPositionVal( x, y, z )
		end
	end
end

--==========================================================
-- Deferred Plot Flag Batching (Eliminates redundant layout passes during AI turns)
--==========================================================
local function FlushDirtyPlots()
	if not g_HasDirtyPlots then return end
	g_HasDirtyPlots = false

	for plotIndex in pairs( g_DirtyPlots ) do
		g_DirtyPlots[ plotIndex ] = nil
		local ok, err = pcall( UpdatePlotFlags, plotIndex )
		if not ok then
			DebugPrint( "UpdatePlotFlags failed:", err )
		end
	end

	local ok, err = pcall( RefreshDirtyBadges )
	if not ok then
		DebugPrint( "RefreshDirtyBadges failed:", err )
	end
end

--==========================================================
-- Popup quotes: one at a time, over your own units only
--==========================================================
local g_Popup = {}	-- the UnitQuote instance, built when first needed
local g_PopupFlag	-- flag being quoted
local g_PopupAge = 0
local g_Cooldown = 0
local g_CooldownOthers = 0
local g_Watch = {}	-- last selected unit of yours, to notice its orders
local g_CheckOrder = false

local function HideQuote()
	if g_PopupFlag then
		g_PopupFlag = nil
		g_Popup.Anchor:SetHide( true )
	end
end

local function PlaceQuote()
	local flag = g_PopupFlag
	g_Popup.Anchor:SetWorldPositionVal( flag.m_X, flag.m_Y, flag.m_Z )
end

local function ShowQuote( flag, unit )
	local ok, quote = pcall( UnitVoice.GetQuote, unit, g_activePlayerID, g_Settings.QuoteProfanity )
	if not ok or not quote then return false end

	if not g_Popup.Anchor then
		ContextPtr:BuildInstanceForControl( "UnitQuote", g_Popup, g_SelectedFlags )
		if not g_Popup.Anchor then
			print( "UnitQuote instance missing from UnitFlagManager.xml" )
			g_Settings.PopupQuotes = false
			return false
		end
	end
	g_PopupFlag, g_PopupAge = flag, 0
	g_Popup.Text:SetText( '"' .. quote .. '"' )
	g_Popup.Text:SetAlpha( 0 )
	g_Popup.Anchor:SetHide( false )
	PlaceQuote()
	return true
end

local function CanQuote( flag )
	return g_QuotesEnabled and g_Settings.PopupQuotes
		and not flag.m_HideCache and flag.m_X and not InStrategicView()
end

-- Your units: they may replace another civ's quote
local function TryQuote( flag )
	if g_Cooldown > 0 or flag.m_PlayerID ~= g_activePlayerID
		or ( g_PopupFlag and g_PopupFlag.m_PlayerID == g_activePlayerID )
		or not CanQuote( flag ) or math.random( 100 ) > g_Settings.PopupChance
	then return end
	local unit = GetFlagUnit( flag )
	if unit and ShowQuote( flag, unit ) then
		g_Cooldown = g_Settings.PopupCooldown
	end
end

local function IsNearMine( plot )
	local x, y, range = plot:GetX(), plot:GetY(), g_Settings.PopupRange
	for dx = -range, range do
		for dy = -range, range do
			local other = Map.PlotXYWithRangeCheck( x, y, dx, dy, range )
			if other then
				local city = other:GetPlotCity()
				if city and city:GetOwner() == g_activePlayerID then
					return true
				end
				for i = 0, GetPlotNumUnits( other ) - 1 do
					local unit = GetPlotUnit( other, i )
					if unit and unit:GetOwner() == g_activePlayerID then
						return true
					end
				end
			end
		end
	end
	return false
end

-- Other civs: only what you can actually see
local function TryOtherQuote( flag )
	if not g_Settings.PopupOthers or g_CooldownOthers > 0 or g_PopupFlag
		or flag.m_PlayerID == g_activePlayerID
		or not CanQuote( flag ) or math.random( 100 ) > g_Settings.PopupChanceOthers
	then return end
	local unit = GetFlagUnit( flag )
	local plot = unit and unit:GetPlot()
	if plot and plot:IsVisible( g_activeTeamID, false )
		and not unit:IsInvisible( g_activeTeamID, false )
		and IsNearMine( plot ) and ShowQuote( flag, unit )
	then
		g_CooldownOthers = g_Settings.PopupCooldownOthers
	end
end

local function SaveWatch( unit )
	local plot = unit:GetPlot()
	g_Watch.plot = plot and plot:GetPlotIndex()
	g_Watch.spent = unit:IsOutOfAttacks()
	g_Watch.damage = unit:GetDamage()
end

-- Did the watched unit just attack, or move and still has moves left?
local function CheckOrder()
	g_CheckOrder = false
	local flag = g_Watch.flag
	local unit = flag and GetFlagUnit( flag )
	if not unit then return end
	local plot, spent, damage = g_Watch.plot, g_Watch.spent, g_Watch.damage
	SaveWatch( unit )
	local player = Players[ g_activePlayerID ]
	if not player:IsTurnActive() then return end

	if ( g_Watch.spent and not spent ) or g_Watch.damage > damage
		or ( g_Watch.plot ~= plot and unit:MovesLeft() > 0 )
	then
		TryQuote( flag )
	end
end

local function WatchFlag( flag )
	if flag.m_PlayerID ~= g_activePlayerID then return end
	CheckOrder()	-- settle the previous unit first
	local unit = GetFlagUnit( flag )
	if unit then
		g_Watch.flag = flag
		SaveWatch( unit )
		TryQuote( flag )
	end
end

local function AdvanceQuote( dt )
	if g_Cooldown > 0 then
		g_Cooldown = g_Cooldown - dt
	end
	if g_CooldownOthers > 0 then
		g_CooldownOthers = g_CooldownOthers - dt
	end
	if not g_PopupFlag then return end
	g_PopupAge = g_PopupAge + dt
	local fadeIn, fadeOut = g_Settings.PopupFadeIn, g_Settings.PopupFadeOut
	local left = fadeIn + g_Settings.PopupTime + fadeOut - g_PopupAge
	if left <= 0 then
		HideQuote()
		return
	end
	local alpha = 1
	if g_PopupAge < fadeIn then
		alpha = g_PopupAge / fadeIn
	elseif left < fadeOut then
		alpha = left / fadeOut
	end
	g_Popup.Text:SetAlpha( alpha )
	PlaceQuote()	-- follow the flag
end

-- One update handler serves all jobs, and only runs while there is work
local g_IsUpdating = false

local function OnUpdate( dt )
	AdvanceSlides( dt )
	FlushDirtyPlots()
	AdvanceQuote( dt )
	if g_CheckOrder then
		CheckOrder()
	end
	if not ( g_HasDirtyPlots or g_PopupFlag or g_Cooldown > 0 or g_CooldownOthers > 0 or next( g_Slides ) ) then
		g_IsUpdating = false
		ContextPtr:ClearUpdate()
	end
end

local function StartUpdate()
	if not g_IsUpdating then
		g_IsUpdating = true
		ContextPtr:SetUpdate( OnUpdate )
	end
end

-- Several events can fire at once: refresh only once, on the next frame
local function QueueFlush()
	g_HasDirtyPlots = true
	StartUpdate()
end

-- All flag movement goes through here
local function MoveFlag( flag, x, y, z )
	local oldX, oldY = flag.m_ToX, flag.m_ToY
	if oldX == x and oldY == y and flag.m_ToZ == z then return end
	flag.m_ToX, flag.m_ToY, flag.m_ToZ = x, y, z

	local player = Players[ flag.m_PlayerID ]
	if oldX and player and not player:IsHuman()
		and not ( flag.m_HideCache or flag.m_IsAirCraft or flag.m_IsSelected or InStrategicView() )
	then
		local jumpSq = ( x - oldX )^2 + ( y - oldY )^2
		local dx, dy = x - flag.m_X, y - flag.m_Y
		if ( jumpSq > g_MinSlideSq or g_Slides[ flag ] ) and dx*dx + dy*dy <= g_MaxSlideSq then
			-- glide from where the flag is now, even if it was already moving
			flag.m_FromX, flag.m_FromY, flag.m_FromZ = flag.m_X, flag.m_Y, flag.m_Z
			flag.m_SlideT = 0
			g_Slides[ flag ] = true
			StartUpdate()
			return
		end
	end

	g_Slides[ flag ] = nil
	flag.m_X, flag.m_Y, flag.m_Z = x, y, z
	flag.Anchor:SetWorldPositionVal( x, y, z )
end

local function QueueOrderCheck()
	g_CheckOrder = true
	StartUpdate()
end

local function QueuePlotUpdate( plotIndex )
	if not plotIndex then return end
	g_DirtyPlots[ plotIndex ] = true
	g_DirtyFlankPlots[ plotIndex ] = true -- units moved, appeared or died
	QueueFlush()
end

local function QueueFlagRefresh( playerID, unitID )
	local playerFlags = g_UnitFlags[ playerID ]
	local flag = playerFlags and playerFlags[ unitID ]
	if flag then
		g_DirtyFlags[ flag ] = true
		QueueFlush()
	end
end

local function QueueOwnRefresh()
	g_RefreshOwn = true
	QueueFlush()
end

local function QueueFullRefresh()
	g_RefreshAll = true
	QueueFlush()
end

--==========================================================
local function SetFlagSelected( flag, isSelected )
	flag.m_IsSelected = isSelected
	flag.FlagHighlight:SetHide( not isSelected )
	-- RestoreCargoFlagParents
	for i = 1, #g_SelectedCargo do
		SetFlagParent( g_SelectedCargo[i] )
		g_SelectedCargo[i] = nil
	end
	if isSelected then
		local selectedUnit = GetFlagUnit( flag )
		local plot = selectedUnit and selectedUnit:GetPlot()
		if plot then
			local transportUnit = selectedUnit:GetTransportUnit()
			local cargoUnit, cargoFlag
			if transportUnit then
				local x, y
				local transportPlayerFlags = g_UnitFlags[ transportUnit:GetOwner() ]
				local transportFlag = transportPlayerFlags and transportPlayerFlags[ transportUnit:GetID() ]
				if transportFlag then
					x, y = transportFlag.Container:GetOffsetVal()
				else
					x, y = 0, 0
				end
				local cargo = transportUnit:GetCargo()
				if cargo > 0 then
					local a = math_min( math_pi / 3, 5.7 / cargo )
					local a0 = -a * (cargo - 1) / 2 - math_pi
					local j = 0
					for i = 0, GetPlotNumUnits( plot ) - 1 do
						cargoUnit = GetPlotUnit( plot, i )
						if cargoUnit and cargoUnit:GetTransportUnit() == transportUnit then
							local cPlayerFlags = g_UnitFlags[ cargoUnit:GetOwner() ]
							cargoFlag = cPlayerFlags and cPlayerFlags[ cargoUnit:GetID() ]
							if cargoFlag then
								g_SelectedCargo[ #g_SelectedCargo + 1 ] = cargoFlag
								SetFlagOffset( cargoFlag, math_cos( a * j + a0 ) * 38 + x, math_sin( a * j + a0 ) * 38 + y )
								cargoFlag.m_Parent = g_SelectedFlags
								cargoFlag.Anchor:ChangeParent( g_SelectedFlags )
							end
							j = j + 1
						end
					end
				end
			elseif flag.m_IsAirCraft then
				local airbase = g_TempAirbase
				for i = #airbase, 1, -1 do airbase[i] = nil end
				for i = 0, GetPlotNumUnits( plot ) - 1 do
					cargoUnit = GetPlotUnit( plot, i )
					if cargoUnit then
						local cPlayerFlags = g_UnitFlags[ cargoUnit:GetOwner() ]
						cargoFlag = cPlayerFlags and cPlayerFlags[ cargoUnit:GetID() ]
						if cargoFlag and cargoFlag.m_IsAirCraft and not cargoUnit:GetTransportUnit() then
							airbase[ #airbase + 1 ] = cargoFlag
						end
					end
				end
				local n = #airbase
				if n > 0 then
					local a = math_min( 0.5, 2.7 / n )
					local a0 = -a * (n + 1) / 2 - math_pi / 2
					for i = 1, n do
						cargoFlag = airbase[i]
						g_SelectedCargo[ #g_SelectedCargo + 1 ] = cargoFlag
						cargoFlag.m_Parent = g_SelectedFlags
						cargoFlag.Anchor:ChangeParent( g_SelectedFlags )
						SetFlagOffset( cargoFlag, math_cos( a * i + a0 ) * 80, math_sin( a * i + a0 ) * 80 )
					end
				end
			end
		end
		g_SelectedFlag = flag
	elseif g_SelectedFlag == flag then
		g_SelectedFlag = nil
	end
	SetFlagParent( flag )
end

--==========================================================
-- Carrier lookups are done by owner/ID so no stale unit is ever held
--==========================================================
local function UpdateCarrierCargoBadge( carrierPlayerID, carrierUnitID )
	if not carrierPlayerID or not carrierUnitID then return end
	local carrierUnit = GetUnitSafe( carrierPlayerID, carrierUnitID )
	if not carrierUnit then return end
	local playerFlags = g_UnitFlags[ carrierPlayerID ]
	local carrierFlag = playerFlags and playerFlags[ carrierUnitID ]
	if carrierFlag then
		local cargo = carrierUnit:GetCargo()
		carrierFlag.CargoBG:SetHide( not g_Settings.CargoCount or cargo < 1 )
		carrierFlag.Cargo:SetText( cargo )
	end
end

local function FinishMove( flag )
	local unit = GetFlagUnit( flag )
	if not unit then return end

	-- Have we changed carrier?
	local transportUnit = unit:GetTransportUnit()
	local newTransportPlayerID = transportUnit and transportUnit:GetOwner() or nil
	local newTransportUnitID = transportUnit and transportUnit:GetID() or nil
	if flag.m_TransportUnitID ~= newTransportUnitID or flag.m_TransportPlayerID ~= newTransportPlayerID then
		UpdateCarrierCargoBadge( flag.m_TransportPlayerID, flag.m_TransportUnitID )
		flag.m_TransportPlayerID = newTransportPlayerID
		flag.m_TransportUnitID = newTransportUnitID
		UpdateCarrierCargoBadge( newTransportPlayerID, newTransportUnitID )
		SetFlagParent( flag )
	end

	-- Have we changed location?
	local oldPlotIndex = flag.m_PlotIndex
	local newPlot = unit:GetPlot()
	local newPlotIndex = newPlot and newPlot:GetPlotIndex() or nil
	if oldPlotIndex ~= newPlotIndex then
		flag.m_PlotIndex = newPlotIndex
		if oldPlotIndex then
			QueuePlotUpdate( oldPlotIndex )
		end
		if newPlot then
			local x, y, z = GridToWorld( newPlot:GetX(), newPlot:GetY() )
			MoveFlag( flag, x, y, z + 35 )
			QueuePlotUpdate( newPlotIndex )
		end
	end
end

--==========================================================
local function UpdateFlagType( flag )
	local unit = GetFlagUnit( flag )
	if not unit then return end

	-- Determine visual state key so we skip redundant texture/mask/anchoring calls
	local stateKey
	local textureName, maskName, shadowX, shadowY

	if unit:IsEmbarked() then
		stateKey = 1
		textureName = "UnitFlagEmbark.dds"
		maskName = "UnitFlagEmbarkMask.dds"
		shadowX, shadowY = -1, -2
	elseif unit:IsGarrisoned() then
		stateKey = 2
		textureName = "UnitFlagBase.dds"
		maskName = "UnitFlagMask.dds"
		shadowX, shadowY = -1, 1
	elseif unit:GetFortifyTurns() > 0 then
		stateKey = 3
		textureName = "UnitFlagFortify.dds"
		maskName = "UnitFlagFortifyMask.dds"
		shadowX, shadowY = -1, 0
	elseif flag.m_IsTrade then
		stateKey = 4
		textureName = "UnitFlagTrade.dds"
		maskName = "UnitFlagTradeMask.dds"
		shadowX, shadowY = -1, 0
	elseif not flag.m_IsCivilian then
		stateKey = 5
		textureName = "UnitFlagBase.dds"
		maskName = "UnitFlagMask.dds"
		shadowX, shadowY = -1, 0
	else
		stateKey = 6
		textureName = "UnitFlagCiv.dds"
		maskName = "UnitFlagCivMask.dds"
		shadowX, shadowY = -1, -3
	end

	if flag.m_VisualState == stateKey then
		return
	end
	flag.m_VisualState = stateKey

	flag.UnitIconShadow:SetOffsetVal( shadowX, shadowY )
	flag.UnitIconShadow:ReprocessAnchoring()

	flag.FlagShadow:SetTexture( textureName )
	flag.FlagBase:SetTexture( textureName )
	flag.FlagBaseOutline:SetTexture( textureName )
	flag.LightEffect:SetTexture( textureName )
	flag.HealthBarBG:SetTexture( textureName )
	flag.AlphaAnim:SetTexture( textureName )
	flag.FlagHighlight:SetTexture( textureName )
	flag.ScrollAnim:SetMask( maskName )
end

--==========================================================
local function UpdateFlagHealth( flag, damage )
	if flag.m_LastDamage == damage then
		return
	end
	flag.m_LastDamage = damage

	if damage > 0 then
		local unit = GetFlagUnit( flag )
		if unit then
			flag.m_MaxHitPoints = unit:GetMaxHitPoints()
		end
		local healthPercent = 1 - damage / math_max( flag.m_MaxHitPoints or 1, 1 )
		if healthPercent > 0.66 then
			flag.HealthBar:SetFGColor( g_colorGreen )
		elseif healthPercent > 0.33 then
			flag.HealthBar:SetFGColor( g_colorYellow )
		elseif healthPercent > 0 then
			flag.HealthBar:SetFGColor( g_colorRed )
		else
			healthPercent = 0
		end
		flag.HealthBar:SetPercent( healthPercent )
		flag.HealthBarBG:SetHide( false )
		flag.HealthBar:SetHide( false )
		flag.AlphaAnim:SetTextureOffsetVal( 64, 64 )
		flag.FlagHighlight:SetTextureOffsetVal( 64, 128 )
	else
		flag.HealthBarBG:SetHide( true )
		flag.HealthBar:SetHide( true )
		flag.AlphaAnim:SetTextureOffsetVal( 0, 64 )
		flag.FlagHighlight:SetTextureOffsetVal( 0, 128 )
	end
end

--==========================================================
-- Helper: Centralize flag visibility updates to eliminate flag-desync bugs
--==========================================================
local function RefreshFlagVisibility( flag )
	local hide = ( flag.m_IsForceHidden or flag.m_IsHiddenByFog or flag.m_IsInvisibleToActiveTeam ) and true or false
	if flag.m_HideCache ~= hide then
		flag.m_HideCache = hide
		StopSlide( flag )	-- never glide in or out of view
		if hide and g_PopupFlag == flag then
			HideQuote()
		end
		flag.Anchor:SetHide( hide )
	end
end

--==========================================================
-- Hover tooltip: built only when the mouse is over a flag
--==========================================================
local function OnUnitVoiceToolTip( control )
	local playerID, unitID = control:GetVoid1(), control:GetVoid2()
	local unit = GetUnitSafe( playerID, unitID )
	if not unit or ( playerID ~= g_activePlayerID and not g_Settings.QuoteOtherPlayers ) then
		g_VoiceTip.Box:SetHide( true )
		return
	end

	local name = unit:GetName()
	local ok, quote = pcall( UnitVoice.GetQuote, unit, g_activePlayerID, g_Settings.QuoteProfanity )
	if not ok then
		DebugPrint( "UnitVoice.GetQuote failed:", quote )
		quote = nil
	end

	local text = "[COLOR_POSITIVE_TEXT]" .. name .. "[ENDCOLOR]"
	if quote then
		text = text .. '[NEWLINE]"' .. quote .. '"'
	end
	g_VoiceTip.Text:SetText( text )
	g_VoiceTip.Box:SetHide( false )
	g_VoiceTip.Box:DoAutoSize()
	g_VoiceTip.Fade:SetSizeVal( g_VoiceTip.Box:GetSizeX(), g_VoiceTip.Box:GetSizeY() )
	-- restart the delay before the box fades in
	g_VoiceTip.Fade:SetPauseTime( g_Settings.QuoteDelay )
	g_VoiceTip.Fade:SetToBeginning()
	g_VoiceTip.Fade:Play()
end

-- Enemy flags need mouse-over to show a tooltip
local function FlagTakesMouseOver( teamID )
	return teamID == g_activeTeamID or ( g_QuotesEnabled and g_Settings.QuoteOtherPlayers )
end

--==========================================================
-- constructor
--==========================================================
local function CreateNewFlag( playerID, unitID, isSelected, isHiddenByFog, isInvisibleToActiveTeam )
	local player = Players[ playerID ]
	local unit = player and player:GetUnitByID( unitID )
	if unit and not unit:IsDead() then
		-- Prevent duplicate flags if SerialEventUnitCreated fires twice for the same unit
		local existingFlag = g_UnitFlags[ playerID ] and g_UnitFlags[ playerID ][ unitID ]
		if existingFlag then
			existingFlag.m_IsHiddenByFog = isHiddenByFog
			existingFlag.m_IsInvisibleToActiveTeam = isInvisibleToActiveTeam
			RefreshFlagVisibility( existingFlag )
			FinishMove( existingFlag )
			return existingFlag
		end

		local teamID = player:GetTeam()
		local isAircraft = false
		local isCivilian = false
		local parentContainer
		local isGarrisoned = unit:IsGarrisoned()
		if unit:IsCombatUnit() and not unit:IsEmbarked() then
			-- same result SetFlagParent would pick later, without a second reparent
			parentContainer = isGarrisoned and g_GarrisonFlags or g_MilitaryFlags
		elseif unit:GetDomainType() == DomainTypes_DOMAIN_AIR then
			parentContainer = g_AirCraftFlags
			isAircraft = true
		else
			parentContainer = g_CivilianFlags
			isCivilian = true
		end

		local flag = table_remove( g_spareNewUnitFlags )
		if flag then
			flag.Anchor:ChangeParent( parentContainer )
			flag.FlagHighlight:SetColor( g_colorWhite )
		else
			flag = {}
			ContextPtr:BuildInstanceForControl( "UnitFlag", flag, parentContainer )
			flag.Button:RegisterCallback( Mouse.eLClick, UnitFlagClicked )
			if g_QuotesEnabled then
				flag.Button:SetToolTipType( "UnitVoiceTooltip" )
				flag.Button:SetToolTipCallback( OnUnitVoiceToolTip )
			end
			flag.Cargo:RegisterCallback( Mouse.eLClick, CargoFlagClicked )
			flag.CargoBG:SetOffsetX( 35 )	-- constant, only needs setting once per instance
			flag.m_VisualState = nil
		end

		---------------------------------------------------------
		-- Hook up the button
		flag.Cargo:SetVoids( playerID, unitID )
		flag.Button:SetVoids( playerID, unitID )

		---------------------------------------------------------
		-- Store the flag and reset cached state fields
		-- NOTE: the unit object itself is deliberately NOT cached
		g_UnitFlags[ playerID ][ unitID ] = flag
		flag.m_Parent = parentContainer
		flag.m_TransportPlayerID = nil
		flag.m_TransportUnitID = nil
		flag.m_IsAirCraft = isAircraft
		flag.m_IsCivilian = isCivilian
		-- fixed for the life of a unit, so tested once. Aircraft have no melee strength
		flag.m_IsMilitary = unit:IsCombatUnit() or unit:GetDomainType() == DomainTypes_DOMAIN_AIR
		flag.m_IsGarrisoned = isGarrisoned
		flag.m_IsHiddenByFog = isHiddenByFog
		flag.m_IsInvisibleToActiveTeam = isInvisibleToActiveTeam
		flag.m_IsForceHidden = false
		flag.m_PlotIndex = nil
		flag.m_IsSelected = isSelected
		flag.m_IsTrade = unit.IsTrade and unit:IsTrade()
		flag.m_HideStatus = ( g_Settings.HideTradeStatus and flag.m_IsTrade )
			or g_HideStatusUnitIDs[ unit:GetUnitType() ] or false
		flag.m_MaxHitPoints = unit:GetMaxHitPoints()
		flag.m_PlayerID = playerID
		flag.m_UnitID = unitID
		-- NOTE: m_VisualState is deliberately kept on recycled flags: their textures still match it
		flag.m_LastDamage = nil
		-- reset UI-call caches so the first update after (re)use always writes
		flag.m_HideCache = nil
		flag.m_Status = nil
		flag.m_Level = nil
		flag.m_Group = nil
		flag.m_Cloud = nil
		flag.m_Alpha = nil
		flag.m_OffX = nil
		flag.m_OffY = nil
		flag.m_ToX = nil	-- a new flag is placed, not slid

		---------------------------------------------------------
		-- Set Colors
		flag.FlagBase:SetColor( BackgroundColors[ playerID ] )
		local color = PrimaryColors[ playerID ]
		flag.UnitIcon:SetColor( color )
		flag.FlagBaseOutline:SetColor( color )

		---------------------------------------------------------
		-- Set Textures
		local flagOffset, flagAtlas = UI_GetUnitFlagIcon( unit )
		local textureOffset, textureSheet = IconLookup( flagOffset, 32, flagAtlas )
		flag.UnitIcon:SetTexture( textureSheet )
		flag.UnitIconShadow:SetTexture( textureSheet )
		flag.UnitIcon:SetTextureOffset( textureOffset )
		flag.UnitIconShadow:SetTextureOffset( textureOffset )

		---------------------------------------------------------
		-- Can carry units
		local cargo = unit:GetCargo()
		flag.CargoBG:SetHide( not g_Settings.CargoCount or cargo < 1 )
		flag.Cargo:SetText( cargo )

		---------------------------------------------------------
		-- Update all other info
		RefreshFlagVisibility( flag )
		flag.FlagShadow:SetAlpha( unit:CanMove() and 1 or 0.5 )
		flag.Button:SetDisabled( g_activeTeamID ~= teamID )
		flag.Button:SetConsumeMouseOver( FlagTakesMouseOver( teamID ) )
		UpdateFlagType( flag )
		UpdateFlagHealth( flag, unit:GetDamage() )
		SetFlagSelected( flag, isSelected )
		if not isSelected and Teams[ g_activeTeamID ]:IsAtWar( teamID ) then
			flag.FlagHighlight:SetHide( false )
			flag.FlagHighlight:SetColor( g_colorRed )
		end
		FinishMove( flag )
		flag.m_QuotePlot = flag.m_PlotIndex	-- appearing is not moving
		flag.m_QuoteDamage = unit:GetDamage()
		UpdateAttackReady( flag ) -- also resets the icon on recycled flags
		UpdateBadges( flag )

		return flag
	end
end

--==========================================================
local function DestroyFlag( flag )
	if g_SelectedFlag == flag then
		g_SelectedFlag = nil
	end
	-- Remove from selected cargo list if present
	for i = #g_SelectedCargo, 1, -1 do
		if g_SelectedCargo[i] == flag then
			table_remove( g_SelectedCargo, i )
		end
	end

	-- Update former carrier cargo badge if destroyed while loaded
	if flag.m_TransportUnitID then
		UpdateCarrierCargoBadge( flag.m_TransportPlayerID, flag.m_TransportUnitID )
		flag.m_TransportPlayerID = nil
		flag.m_TransportUnitID = nil
	end

	g_Slides[ flag ] = nil
	if g_PopupFlag == flag then
		HideQuote()
	end
	if g_Watch.flag == flag then
		g_Watch.flag = nil
	end
	flag.m_Parent = g_ScrapControls
	flag.Anchor:ChangeParent( g_ScrapControls )
	table_insert( g_spareNewUnitFlags, flag )
	g_UnitFlags[ flag.m_PlayerID ][ flag.m_UnitID ] = nil
	g_DirtyFlags[ flag ] = nil

	local oldPlotIndex = flag.m_PlotIndex
	flag.m_PlotIndex = nil
	if oldPlotIndex then
		QueuePlotUpdate( oldPlotIndex )
	end
end

--==========================================================
local function ForceHide( playerID, unitID, isForceHide )
	local playerFlags = g_UnitFlags[ playerID ]
	local flag = playerFlags and playerFlags[ unitID ]
	if flag then
		flag.m_IsForceHidden = isForceHide
		RefreshFlagVisibility( flag )
	end
end

--==========================================================
-- On Unit Created
--==========================================================
Events.SerialEventUnitCreated.Add(
function( playerID, unitID, hexPos, unitType, cultureType, civID, primaryColor, secondaryColor, unitFlagIndex, fogState, isSelected, isMilitary, isVisible )
	CreateNewFlag( playerID, unitID, isSelected, fogState ~= 2, not isVisible )
end)

--==========================================================
-- On Unit Position Changed
-- sent by the engine while it walks a unit around
--==========================================================
Events.LocalMachineUnitPositionChanged.Add(
function( playerID, unitID, unitPosition )
	local playerFlags = g_UnitFlags[ playerID ]
	local flag = playerFlags and playerFlags[ unitID ]
	if flag then
		MoveFlag( flag, unitPosition.x, unitPosition.y, unitPosition.z + 35 )
		local plotIndex = flag.m_PlotIndex
		if plotIndex then
			if UnitMoving( playerID, unitID ) then
				flag.m_PlotIndex = nil
			end
			local unit = GetFlagUnit( flag )
			local targetPlot = unit and unit:GetPlot()
			local targetPlotIndex = targetPlot and targetPlot:GetPlotIndex() or nil
			if targetPlotIndex ~= plotIndex then
				QueuePlotUpdate( plotIndex )
				SetFlagOffset( flag, 0, 0 )
				return
			end
		end
	end
end)

--==========================================================
-- On Flag Type Change
--==========================================================
local function OnFlagTypeChange( playerID, unitID )
	local playerFlags = g_UnitFlags[ playerID ]
	local flag = playerFlags and playerFlags[ unitID ]
	if flag then
		UpdateFlagType( flag )
	end
end
Events.UnitActionChanged.Add( OnFlagTypeChange )
Events.UnitEmbark.Add( OnFlagTypeChange )

--==========================================================
-- On Unit Move Queue Changed
--==========================================================
local function OnUnitMoveQueueChanged( playerID, unitID, hasRemainingMoves )
	local playerFlags = g_UnitFlags[ playerID ]
	local flag = playerFlags and playerFlags[ unitID ]
	if flag then
		FinishMove( flag )
		if flag.m_QuotePlot ~= flag.m_PlotIndex then
			flag.m_QuotePlot = flag.m_PlotIndex
			TryOtherQuote( flag )
			if g_PopupFlag then
				StartUpdate()
			end
		end
	end
end
Events.UnitMoveQueueChanged.Add( OnUnitMoveQueueChanged )

Events.SerialEventUnitTeleportedToHex.Add(
function( hexX, hexY, playerID, unitID )
	OnUnitMoveQueueChanged( playerID, unitID )
end)

--==========================================================
-- On Unit Visibility Changed (GameplayUnitVisibility)
--==========================================================
Events.UnitVisibilityChanged.Add(
function( playerID, unitID, isVisible, checkFlag )
	if checkFlag then
		local playerFlags = g_UnitFlags[ playerID ]
		local flag = playerFlags and playerFlags[ unitID ]
		if flag then
			flag.m_IsInvisibleToActiveTeam = not isVisible
			RefreshFlagVisibility( flag )
		end
	end
end)

--==========================================================
-- On Unit Destroyed (GameplayUnitDestroyed)
--==========================================================
Events.SerialEventUnitDestroyed.Add(
function( playerID, unitID )
	local playerFlags = g_UnitFlags[ playerID ]
	local flag = playerFlags and playerFlags[ unitID ]
	if flag then
		DestroyFlag( flag )
	end
end)

--==========================================================
-- On Unit Selection Change
--==========================================================
Events.UnitSelectionChanged.Add(
function( playerID, unitID, _, _, _, isSelected )
	local playerFlags = g_UnitFlags[ playerID ]
	local flag = playerFlags and playerFlags[ unitID ]
	if flag then
		SetFlagSelected( flag, isSelected )
		if isSelected then
			WatchFlag( flag )
			StartUpdate()
		end
	end
end)

--==========================================================
-- GameplayUnitSetDamage is called only if
-- the amount of damage actually changed
--==========================================================
Events.SerialEventUnitSetDamage.Add(
function( playerID, unitID, damage )
	local playerFlags = g_UnitFlags[ playerID ]
	local flag = playerFlags and playerFlags[ unitID ]
	if flag then
		UpdateFlagHealth( flag, damage )
	end
end)

--==========================================================
-- this goes off when a hex is seen or unseen
--==========================================================
Events.HexFOWStateChanged.Add(
function( hexPos, fogState, isWholeMap )
	local isInvisible = fogState ~= 2
	if isWholeMap then
		for playerID = 0, #Players do
			local playerFlags = g_UnitFlags[ playerID ]
			if playerFlags then
				for unitID, flag in pairs( playerFlags ) do
					flag.m_IsHiddenByFog = isInvisible
					RefreshFlagVisibility( flag )
				end
			end
		end
		for plotIndex, flag in pairs( g_AirbaseFlags ) do
			flag.Anchor:SetHide( isInvisible )
		end
	else
		local plot = Map_GetPlot( ToGridFromHex( hexPos.x, hexPos.y ) )
		if plot then
			local numUnits = GetPlotNumUnits( plot )
			for i = 0, numUnits - 1 do
				local unit = GetPlotUnit( plot, i )
				if unit then
					local playerFlags = g_UnitFlags[ unit:GetOwner() ]
					local flag = playerFlags and playerFlags[ unit:GetID() ]
					if flag then
						flag.m_IsHiddenByFog = isInvisible
						RefreshFlagVisibility( flag )
					end
				end
			end
			local flag = g_AirbaseFlags[ plot:GetPlotIndex() ]
			if flag then
				flag.Anchor:SetHide( isInvisible )
			end
		end
	end
end)

--==========================================================
-- this goes off when a unit moves into or out of the fog
--==========================================================
Events.UnitStateChangeDetected.Add(
function( playerID, unitID, fogState )
	local playerFlags = g_UnitFlags[ playerID ]
	local flag = playerFlags and playerFlags[ unitID ]
	if flag then
		local isHidden = fogState ~= 2
		flag.m_IsHiddenByFog = isHidden
		RefreshFlagVisibility( flag )
	end
end)

--==========================================================
-- this goes off when GameplayUnitShouldDimFlag
-- decides a unit's flag dimming should change
--==========================================================
Events.UnitShouldDimFlag.Add(
function( playerID, unitID, isDimmed )
	local playerFlags = g_UnitFlags[ playerID ]
	local flag = playerFlags and playerFlags[ unitID ]
	if flag then
		flag.FlagShadow:SetAlpha( isDimmed and 0.5 or 1.0 )
	end
end)

--==========================================================
-- On Unit Garrison
--==========================================================
Events.UnitGarrison.Add(
function( playerID, unitID, isGarrisoned )
	local playerFlags = g_UnitFlags[ playerID ]
	local flag = playerFlags and playerFlags[ unitID ]
	if flag then
		flag.m_IsGarrisoned = isGarrisoned
		SetFlagParent( flag )
		UpdateFlagType( flag )
		if flag.m_PlotIndex then
			QueuePlotUpdate( flag.m_PlotIndex )
		end
	end
end)

--==========================================================
-- On City Created / Destroyed / Captured
--==========================================================
local function OnCity( hexPos )
	local plot = Map_GetPlot( ToGridFromHex( hexPos.x, hexPos.y ) )
	if plot then
		QueuePlotUpdate( plot:GetPlotIndex() )
	end
end
Events.SerialEventCityDestroyed.Add( OnCity )
Events.SerialEventCityCaptured.Add( OnCity )
Events.SerialEventCityCreated.Add( OnCity )

Events.SerialEventEnterCityScreen.Add(
function()
	g_SelectedFlags:SetHide( true )
end)
Events.SerialEventExitCityScreen.Add(
function()
	g_SelectedFlags:SetHide( InStrategicView() )
end)

--==========================================================
Events.StrategicViewStateChanged.Add( function( isStrategicView, isCityBanners )
	StopAllSlides()
	g_CivilianFlags:SetHide( isStrategicView )
	g_MilitaryFlags:SetHide( isStrategicView )
	g_GarrisonFlags:SetHide( isStrategicView and not isCityBanners )
	g_AirbaseControls:SetHide( isStrategicView )
	g_SelectedFlags:SetHide( isStrategicView )
end)

--==========================================================
-- Hide flag during combat
--==========================================================
Events.RunCombatSim.Add(
function( m_AttackerPlayerID,
		m_AttackerUnitID,
		m_AttackerUnitDamage,
		m_AttackerFinalUnitDamage,
		m_AttackerMaxHitPoints,
		m_DefenderPlayerID,
		m_DefenderUnitID,
		m_DefenderUnitDamage,
		m_DefenderFinalUnitDamage,
		m_DefenderMaxHitPoints,
		m_bContinuation )
	ForceHide( m_AttackerPlayerID, m_AttackerUnitID, true )
	ForceHide( m_DefenderPlayerID, m_DefenderUnitID, true )
end)

--==========================================================
-- Show flag after combat
--==========================================================
Events.EndCombatSim.Add(
function( m_AttackerPlayerID,
		m_AttackerUnitID,
		m_AttackerUnitDamage,
		m_AttackerFinalUnitDamage,
		m_AttackerMaxHitPoints,
		m_DefenderPlayerID,
		m_DefenderUnitID,
		m_DefenderUnitDamage,
		m_DefenderFinalUnitDamage,
		m_DefenderMaxHitPoints )
	ForceHide( m_AttackerPlayerID, m_AttackerUnitID, false )
	ForceHide( m_DefenderPlayerID, m_DefenderUnitID, false )
	QueueOrderCheck()	-- your attack is over: the flag is visible again
end)

--==========================================================
-- War Declared
--==========================================================
Events.WarStateChanged.Add(
function( teamID1, teamID2, isAtWar )
	if teamID1 == g_activeTeamID then
		teamID1 = teamID2
	elseif teamID2 ~= g_activeTeamID then
		return
	end
	local isAtPeace = not isAtWar
	for playerID = 0, #Players do
		local player = Players[playerID]
		if player and player:IsAlive() and player:GetTeam() == teamID1 then
			local playerFlags = g_UnitFlags[playerID]
			if playerFlags then
				for unitID, flag in pairs( playerFlags ) do
					flag.FlagHighlight:SetHide( isAtPeace )
					flag.FlagHighlight:SetColor( isAtPeace and g_colorWhite or g_colorRed )
				end
			end
		end
	end
end)

--==========================================================
-- 'Active' (local human) player has changed (Hotseat / MP / Observer)
--==========================================================
Events.GameplaySetActivePlayer.Add( function( activePlayerID )
	StopAllSlides()
	HideQuote()
	g_Watch.flag = nil
	FlushDirtyPlots()
	g_activePlayerID = activePlayerID
	g_activeTeamID = Game.GetActiveTeam()
	local activeTeam = Teams[ g_activeTeamID ]
	if g_SelectedFlag then
		SetFlagSelected( g_SelectedFlag, false )
	end
	for playerID = 0, #Players do
		local player = Players[ playerID ]
		if player and player:IsAlive() then
			local teamID = player:GetTeam()
			local isActiveTeam = teamID == g_activeTeamID
			local isAtPeace = not activeTeam:IsAtWar( teamID )
			local playerFlags = g_UnitFlags[playerID]
			if playerFlags then
				for unitID, flag in pairs( playerFlags ) do
					flag.Button:SetDisabled( not isActiveTeam )
					flag.Button:SetConsumeMouseOver( FlagTakesMouseOver( teamID ) )
					flag.FlagHighlight:SetHide( isAtPeace )
					flag.FlagHighlight:SetColor( isAtPeace and g_colorWhite or g_colorRed )
					UpdateBadges( flag ) -- hides the badges of the previous player
				end
			end
		end
	end
end)

--==========================================================
-- Attacks / moves / unit orders may have changed
--==========================================================
Events.UnitActionChanged.Add( QueueFlagRefresh )
Events.UnitMoveQueueChanged.Add( QueueFlagRefresh )
Events.SerialEventUnitSetDamage.Add( QueueFlagRefresh )
Events.UnitShouldDimFlag.Add( QueueFlagRefresh )
Events.UnitEmbark.Add( function( playerID, unitID )
	local playerFlags = g_UnitFlags[ playerID ]
	local flag = playerFlags and playerFlags[ unitID ]
	if flag and flag.m_PlotIndex then
		QueuePlotUpdate( flag.m_PlotIndex )
	end
end)
Events.EndCombatSim.Add( function( attackerPlayerID, attackerUnitID, _, _, _, defenderPlayerID, defenderUnitID )
	QueueFlagRefresh( attackerPlayerID, attackerUnitID )
	QueueFlagRefresh( defenderPlayerID, defenderUnitID )
end)
-- Attacks by other civs, also with quick combat: on their turn the unit
-- either used up its attacks or took damage
local function CheckOtherAttack( playerID, unitID )
	local playerFlags = g_UnitFlags[ playerID ]
	local flag = playerFlags and playerFlags[ unitID ]
	if not flag or playerID == g_activePlayerID then return end
	local unit = GetFlagUnit( flag )
	if not unit then return end
	local damage = unit:GetDamage()
	local hurt = damage > ( flag.m_QuoteDamage or damage )
	flag.m_QuoteDamage = damage
	if Players[ playerID ]:IsTurnActive() and ( hurt or unit:IsOutOfAttacks() ) then
		TryOtherQuote( flag )
		if g_PopupFlag then
			StartUpdate()
		end
	end
end
Events.UnitShouldDimFlag.Add( CheckOtherAttack )
Events.SerialEventUnitSetDamage.Add( CheckOtherAttack )
Events.EndCombatSim.Add( function( attackerPlayerID, attackerUnitID )
	CheckOtherAttack( attackerPlayerID, attackerUnitID )
end )
Events.SerialEventUnitInfoDirty.Add( QueueOwnRefresh )
Events.SerialEventUnitInfoDirty.Add( QueueOrderCheck )
Events.UnitMoveQueueChanged.Add( QueueOrderCheck )
Events.WarStateChanged.Add( QueueFullRefresh )
Events.ActivePlayerTurnStart.Add( QueueFullRefresh )
Events.GameplaySetActivePlayer.Add( QueueFullRefresh )

--==========================================================
-- GroupMove groups changed
--==========================================================
LuaEvents.GroupMove_GroupsChanged.Add( function( playerID, slots )
	g_GroupPlayerID, g_GroupSlots = playerID, slots
	for _, flag in pairs( g_UnitFlags[ playerID ] or {} ) do
		UpdateGroupNumber( flag )
	end
end)

--==========================================================
-- Shutdown & Hotload Cleanup
--==========================================================
ContextPtr:SetShutdown( function()
	StopAllSlides()
	FlushDirtyPlots()
	ContextPtr:ClearUpdate()
	g_SelectedFlags:ChangeParent( ContextPtr )
end)

if ContextPtr:IsHotLoad() then
	for playerID = 0, #Players do
		local playerFlags = g_UnitFlags[playerID]
		if playerFlags then
			for unitID, flag in pairs( playerFlags ) do
				DestroyFlag( flag )
			end
		end
	end
	FlushDirtyPlots()
	for playerID = 0, #Players do
		local player = Players[playerID]
		if player and player:IsAlive() then
			for unit in player:Units() do
				local plot = unit:GetPlot()
				CreateNewFlag( playerID, unit:GetID(), unit:IsSelected(), plot and not plot:IsVisible( g_activeTeamID, true ), unit:IsInvisible( g_activeTeamID, true ) )
			end
		end
	end
	FlushDirtyPlots()
end
-- in case GroupMove loaded first
LuaEvents.GroupMove_GroupsRequest()