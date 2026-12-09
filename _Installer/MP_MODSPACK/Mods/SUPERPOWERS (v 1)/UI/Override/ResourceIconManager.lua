-------------------------------------------------
-- Resource Icon Manager
-------------------------------------------------
include( "InstanceManager" );
include( "ResourceTooltipGenerator" );
include( "IconSupport" );

local g_MaxResource = 200;
local g_SmallIcons = true;

local g_ResourceManager = InstanceManager:new( "ResourceIcon", "Anchor", Controls.ResourceIconContainer );

local g_ResourceIconOffsetX = -25; -- this is in world space and corresponds to the top-left vertex of the hex
local g_ResourceIconOffsetY = 15;  -- this is in world space and corresponds to the top-left vertex of the hex
local g_ResourceIconOffsetZ = 0;   -- this is in world space and corresponds to the top-left vertex of the hex

local g_bHideResourceIcons = not OptionsManager.GetResourceOn();
local g_bIsStrategicView   = false;

local g_ActiveSet = {};
local g_PerPlayerResourceTables = {};

local g_gridWidth, _ = Map.GetGridSize();

-- ADDED: master toggle for natural wonder icons
local g_HideNaturalWonders = true;

--- HIDE RESOURCES

local g_HiddenResources = {
    [GameInfoTypes.RESOURCE_FISH] = true,	
	[GameInfoTypes.RESOURCE_COW] = true,
	[GameInfoTypes.RESOURCE_BISON] = true,	
	[GameInfoTypes.RESOURCE_DEER] = true,

	[GameInfoTypes.RESOURCE_SHEEP] = true,	
	[GameInfoTypes.RESOURCE_STONE] = true,
	[GameInfoTypes.RESOURCE_WHEAT] = true,	
	[GameInfoTypes.RESOURCE_BANANA] = true,
    -- [GameInfoTypes.RESOURCE_WHALE] = true,
    -- [GameInfoTypes.RESOURCE_CRAB]  = true,
};

-- ADDED: hide antiquity sites (artifact / hidden artifact "resources")
-- Looked up safely so a missing type doesn't create a nil table key (which errors).
for _, typeName in ipairs({ "RESOURCE_ARTIFACTS", "RESOURCE_HIDDEN_ARTIFACTS" }) do
	local id = GameInfoTypes[typeName];
	if id ~= nil then
		g_HiddenResources[id] = true;
	end
end

--- HIDE IMPROVED STRATEGIC / LUXURY RESOURCES

-- ResourceUsage: 0 = bonus, 1 = strategic, 2 = luxury
local g_HideWhenImproved = {};
local g_ResourceUsage    = {};
for resource in GameInfo.Resources() do
	g_ResourceUsage[resource.ID] = resource.ResourceUsage;
	if resource.ResourceUsage == 1 or resource.ResourceUsage == 2 then
		g_HideWhenImproved[resource.ID] = true;
	end
end

-- ADDED: In foreign territory (other civs and city-states) only strategic icons are shown.
-- Luxury icons are always hidden there; set this to false to still show foreign bonus icons.
local g_HideForeignBonus = true;

-- [resourceID][improvementID] = true for improvements that actually connect that resource
local g_ResourceImprovements = {};
for row in GameInfo.Improvement_ResourceTypes() do
	local resourceID    = GameInfoTypes[row.ResourceType];
	local improvementID = GameInfoTypes[row.ImprovementType];
	if resourceID and improvementID then
		g_ResourceImprovements[resourceID] = g_ResourceImprovements[resourceID] or {};
		g_ResourceImprovements[resourceID][improvementID] = true;
	end
end

-- true if this is a strategic/luxury resource with a working (non-pillaged) connecting improvement
function ShouldHideImproved( plot, resourceType )
	if resourceType >= g_MaxResource or not g_HideWhenImproved[resourceType] then
		return false;
	end

	local improvementType = plot:GetRevealedImprovementType( Game.GetActiveTeam(), false );
	if improvementType < 0 then
		return false;
	end

	if plot:IsImprovementPillaged() then
		return false;
	end

	local valid = g_ResourceImprovements[resourceType];
	return valid ~= nil and valid[improvementType] == true;
end

-- ADDED: true if the plot is owned by another player (major civ or city-state)
-- and the resource is not strategic
function ShouldHideForeign( plot, resourceType )
	if resourceType >= g_MaxResource then
		return false;
	end

	local owner = plot:GetOwner();
	if owner < 0 or owner == Game.GetActivePlayer() then
		return false;
	end

	local usage = g_ResourceUsage[resourceType];
	if usage == 1 then
		return false;               -- strategic: always shown
	elseif usage == 2 then
		return true;                -- luxury: hidden in foreign land
	end
	return g_HideForeignBonus;      -- bonus
end

-- ADDED: combined check used by BuildResource and the refresh
function ShouldHideResource( plot, resourceType )
	return ShouldHideImproved( plot, resourceType ) or ShouldHideForeign( plot, resourceType );
end

------------------------------------------------------------------
------------------------------------------------------------------
function IndexFromGrid( x, y )
    return x + (y * g_gridWidth);
end

------------------------------------------------------------------
------------------------------------------------------------------
function GridFromIndex( index )
	local y = math.floor(index / g_gridWidth);
    return (index - (y * g_gridWidth)), y;
end

------------------------------------------------------------------
------------------------------------------------------------------
function DestroyResource( index )
    local instance = g_ActiveSet[ index ];
    if ( instance ~= nil ) then
		g_ResourceManager:ReleaseInstance( instance );
        g_ActiveSet[ index ] = nil;
	end
end

-------------------------------------------------
-- Show the right control (texture/text, big/small) for an instance
-------------------------------------------------
function ApplyIconSize( instance )
	local isText = instance.IsText == true;
	instance.ResourceFrame:SetHide( isText or g_SmallIcons == true );
	instance.ResourceFrameSmall:SetHide( isText or g_SmallIcons == false );
	instance.ResourceText:SetHide( not isText or g_SmallIcons == true );
	instance.ResourceTextSmall:SetHide( not isText or g_SmallIcons == false );
end

-------------------------------------------------
-------------------------------------------------
function BuildResource( index, gridX, gridY, resourceType )

	DestroyResource(index);

	-- ADDED: skip natural wonders (offset by g_MaxResource)
	if g_HideNaturalWonders and resourceType >= g_MaxResource then
		return;
	end

	-- Skip hidden resources (only real resources, not natural wonders,
	-- which are offset by g_MaxResource). Includes antiquity sites.
	if resourceType < g_MaxResource and g_HiddenResources[resourceType] then
		return;
	end

	-- Skip improved strategic/luxury icons, and non-strategic icons in foreign territory
	if resourceType < g_MaxResource then
		if ShouldHideResource( Map.GetPlot( gridX, gridY ), resourceType ) then
			return;
		end
	end

	local instance = g_ResourceManager:GetInstance();
    	
	g_ActiveSet[ index ] = instance;
		
	local x, y, z = GridToWorld( gridX, gridY );
	instance.Anchor:SetWorldPositionVal( x + g_ResourceIconOffsetX,
										 y + g_ResourceIconOffsetY,
										 z + g_ResourceIconOffsetZ );
										 										 
	local resourceInfo;
	if (resourceType < g_MaxResource) then
		resourceInfo= GameInfo.Resources[resourceType];
	else
		resourceInfo = GameInfo.Features[resourceType - g_MaxResource];
	end

	-- Resources use their text icon ([ICON_RES_xxx]); natural wonders (features) have
	-- no IconString, so they keep the texture icon.
	local iconString = nil;
	if (resourceType < g_MaxResource) then
		iconString = resourceInfo.IconString;
	end
	instance.IsText = (iconString ~= nil and iconString ~= "");

	if instance.IsText then
		instance.ResourceText:SetText( iconString );
		instance.ResourceTextSmall:SetText( iconString );
	else
		IconHookup(resourceInfo.PortraitIndex, 64, resourceInfo.IconAtlas, instance.ResourceIcon);
		IconHookup(resourceInfo.PortraitIndex, 45, resourceInfo.IconAtlas, instance.ResourceIconSmall);
	end
	ApplyIconSize( instance );

	-- Tool Tip
	local plot = Map.GetPlot( gridX, gridY );
	local strToolTip = GenerateResourceToolTip(plot);
	if( strToolTip ~= nil ) then
		instance.ResourceIcon:SetToolTipString(strToolTip);
		instance.ResourceIconSmall:SetToolTipString(strToolTip);
		instance.ResourceText:SetToolTipString(strToolTip);
		instance.ResourceTextSmall:SetToolTipString(strToolTip);
	end
end

-------------------------------------------------
-- Re-evaluate icon visibility whose state may have changed
-- (improvement built/pillaged, or tile ownership changed)
-------------------------------------------------
function RefreshImprovedResources()
	local playerResourceTable = g_PerPlayerResourceTables[ Game.GetActivePlayer() ];
	if playerResourceTable == nil then
		return;
	end

	for index, resourceType in pairs( playerResourceTable ) do
		if resourceType < g_MaxResource and not g_HiddenResources[resourceType] then
			local gridX, gridY = GridFromIndex( index );
			local plot = Map.GetPlot( gridX, gridY );
			local shouldHide = ShouldHideResource( plot, resourceType );
			local isShown = (g_ActiveSet[ index ] ~= nil);

			if shouldHide == isShown then
				BuildResource( index, gridX, gridY, resourceType );
			end
		end
	end
end

function OnImprovementChanged()
	RefreshImprovedResources();
end
Events.SerialEventImprovementCreated.Add( OnImprovementChanged );
Events.SerialEventImprovementDestroyed.Add( OnImprovementChanged );

-- Catches pillaging/repairing (including by AI) that doesn't fire the events above
Events.SerialEventUnitInfoDirty.Add( RefreshImprovedResources );
Events.ActivePlayerTurnStart.Add( RefreshImprovedResources );

-- ADDED: border changes (culture growth, conquest, flips) change who owns a tile
Events.SerialEventHexCultureChanged.Add( RefreshImprovedResources );

-------------------------------------------------
-------------------------------------------------
function OnResourceAdded( hexPosX, hexPosY, ImprovementType, ResourceType )
	if ResourceType > -1 then
		local gridX, gridY  = ToGridFromHex( hexPosX, hexPosY );
        local plot = Map.GetPlot( gridX, gridY );
		
		----------------SP Hide fish and natrual gas icon, there are too many!!!!!!!-------- 
		if plot:GetImprovementType() >= 0 then
			if ResourceType == GameInfoTypes.RESOURCE_FISH or ResourceType == GameInfoTypes.RESOURCE_NATRUALGAS then
				return
			end	
		end	
		----------------SP Hide fish and natrual gas icon, there are too many!!!!!!  END-------- 

		-- Because we will get this message at load time as well as while the game is
		-- in progress, if this is a hotseat game, add the resource icons for all players
		-- This should be safe to do for a game with a single human, but its a bit slower so we'll keep it separate.
		if ( PreGame.IsHotSeatGame() ) then
			local bIsBuilt = false;
			for iPlayerID = 0, GameDefines.MAX_PLAYERS do
				local pPlayer = Players[iPlayerID];
				if( pPlayer ~= nil and pPlayer:IsHuman() ) then
					if( plot:IsRevealed( pPlayer:GetTeam(), false ) ) then
						-- Build the icon
						local index = IndexFromGrid( gridX, gridY );
						-- Only need to build the resource if the active team can see this
						if( not bIsBuilt and pPlayer:GetTeam() == Game.GetActiveTeam() ) then
							BuildResource( index, gridX, gridY, ResourceType );
							bIsBuilt = true;
						end
						
						-- Store the resource for the player
						if (g_PerPlayerResourceTables[ iPlayerID ] == nil) then
							g_PerPlayerResourceTables[ iPlayerID ] = {};
						end
						
						local playerResourceTable = g_PerPlayerResourceTables[ iPlayerID ];		
						playerResourceTable[index] = ResourceType;
					end
				end
			end
		else
			if( not plot:IsRevealed( Game.GetActiveTeam(), false ) ) then
				return;
			end

			-- Build the icon
			local index = IndexFromGrid( gridX, gridY );
			BuildResource( index, gridX, gridY, ResourceType );
			
			-- Store the resource for the current player
			local iPlayerID = Game.GetActivePlayer();		
			if (g_PerPlayerResourceTables[ iPlayerID ] == nil) then
				g_PerPlayerResourceTables[ iPlayerID ] = {};
			end
			
			local playerResourceTable = g_PerPlayerResourceTables[ iPlayerID ];		
			playerResourceTable[index] = ResourceType;			
		end
    end
end
Events.SerialEventRawResourceIconCreated.Add( OnResourceAdded )

-------------------------------------------------
-------------------------------------------------
function OnResourceRemoved( hexPosX, hexPosY )
	local gridX, gridY  = ToGridFromHex( hexPosX, hexPosY );
    local plot = Map.GetPlot( gridX, gridY );

	if( not plot:IsRevealed( Game.GetActiveTeam(), false ) ) then
		return;
	end

	-- Remove the icon
	local index = IndexFromGrid( gridX, gridY );
	DestroyResource(index);
	
	-- Remove the resource from the current player
	local iPlayerID = Game.GetActivePlayer();		
	
	local playerResourceTable = g_PerPlayerResourceTables[ iPlayerID ];		
	if (g_PerPlayerResourceTables[ iPlayerID ] ~= nil) then
		playerResourceTable[index] = nil;
	end
		
end
Events.SerialEventRawResourceIconDestroyed.Add( OnResourceRemoved )
LuaEvents.SerialEventRawResourceIconDestroyed.Add(OnResourceRemoved)

-------------------------------------------------
-------------------------------------------------
function OnWonderAdded( gridX, gridY, WonderType, bAllPlayers )
	print(string.format("Natural Wonder %d added at (%d, %d)", WonderType, gridX, gridY))

	-- ADDED: don't register or build natural wonder icons when hidden
	if g_HideNaturalWonders then
		return;
	end

	if WonderType > -1 then
        local plot = Map.GetPlot( gridX, gridY );

		if ( PreGame.IsHotSeatGame() or bAllPlayers ) then
			local bIsBuilt = false;
			for iPlayerID = 0, GameDefines.MAX_PLAYERS do
				local pPlayer = Players[iPlayerID];
				if( pPlayer ~= nil and pPlayer:IsHuman() ) then
					if( plot:IsRevealed( pPlayer:GetTeam(), false ) ) then
						-- Build the icon
						local index = IndexFromGrid( gridX, gridY );
						-- Only need to build the wonder if the active team can see this
						if( not bIsBuilt and pPlayer:GetTeam() == Game.GetActiveTeam() ) then
							BuildResource( index, gridX, gridY, WonderType + g_MaxResource);
							bIsBuilt = true;
						end
						
						-- Store the wonder for the player
						if (g_PerPlayerResourceTables[ iPlayerID ] == nil) then
							g_PerPlayerResourceTables[ iPlayerID ] = {};
						end
						
						local playerResourceTable = g_PerPlayerResourceTables[ iPlayerID ];		
						playerResourceTable[index] = WonderType + g_MaxResource;
					end
				end
			end
		else
			if( not plot:IsRevealed( Game.GetActiveTeam(), false ) ) then
				return;
			end

			-- Build the icon
			local index = IndexFromGrid( gridX, gridY );
			BuildResource( index, gridX, gridY, WonderType + g_MaxResource);
			
			-- Store the wonder for the current player
			local iPlayerID = Game.GetActivePlayer();		
			if (g_PerPlayerResourceTables[ iPlayerID ] == nil) then
				g_PerPlayerResourceTables[ iPlayerID ] = {};
			end
			
			local playerResourceTable = g_PerPlayerResourceTables[ iPlayerID ];		
			playerResourceTable[index] = WonderType + g_MaxResource;			
		end
    end
end
LuaEvents.RIM_WonderAdded.Add(OnWonderAdded)

-------------------------------------------------
-------------------------------------------------
function OnRequestYieldDisplay( type )

    if( type == YieldDisplayTypes.USER_ALL_RESOURCE_ON ) then
        g_bHideResourceIcons = false;
    elseif( type == YieldDisplayTypes.USER_ALL_RESOURCE_OFF ) then
        g_bHideResourceIcons = true;
    end
    
    if( not g_bIsStrategicView ) then
        Controls.ResourceIconContainer:SetHide( g_bHideResourceIcons );
    end
end
Events.RequestYieldDisplay.Add( OnRequestYieldDisplay );


-------------------------------------------------
-------------------------------------------------
function OnStrategicViewStateChanged( bStrategicView )
    g_bIsStrategicView = bStrategicView;
    if( bStrategicView ) then
        Controls.ResourceIconContainer:SetHide( true );
    else
        Controls.ResourceIconContainer:SetHide( g_bHideResourceIcons );
    end
end
Events.StrategicViewStateChanged.Add(OnStrategicViewStateChanged);

----------------------------------------------------------------
-- 'Active' (local human) player has changed
----------------------------------------------------------------
function OnActivePlayerChanged(iActivePlayer, iPrevActivePlayer)
	
	-- Reset the resource data.
	for index, pResource in pairs( g_ActiveSet ) do
        DestroyResource( index );
   	end

	-- Rebuild with the current player's stored data.
	local playerResourceTable = g_PerPlayerResourceTables[ iActivePlayer ];
	if (playerResourceTable ~= nil) then
		for index, resource in pairs( playerResourceTable ) do
			local gridX, gridY = GridFromIndex(index);
			BuildResource( index, gridX, gridY, resource );
   		end
	else
		g_PerPlayerResourceTables[ iActivePlayer ] = {}
		AddWonderIcons()
   	end
end
Events.GameplaySetActivePlayer.Add(OnActivePlayerChanged);

-------------------------------------------------
-------------------------------------------------
function ResetPlayerResources(iActivePlayer)
  for index, pResource in pairs(g_ActiveSet) do
    DestroyResource(index)
  end

  g_PerPlayerResourceTables[iActivePlayer] = nil
end
LuaEvents.RIM_ResetPlayerResources.Add(ResetPlayerResources)

-------------------------------------------------
-------------------------------------------------
function AddWonderIcons()
  -- ADDED: nothing to add when wonder icons are hidden
  if g_HideNaturalWonders then
    return;
  end

  local mapWidth, mapHeight = Map.GetGridSize()
  for x = 0, mapWidth-1 do
    for y = 0, mapHeight-1 do
      local pPlot = Map.GetPlot(x, y)
	  local iFeature = pPlot:GetFeatureType()

	  if (iFeature ~= -1 and GameInfo.Features[iFeature].NaturalWonder) then
        OnWonderAdded(x, y, iFeature, true)
      end
    end
  end
end

-------------------------------------------------
-------------------------------------------------
function OnSetSize(small)
  g_SmallIcons = small;

  if (g_ActiveSet) then
    for index, instance in pairs( g_ActiveSet ) do
      if (instance) then
        ApplyIconSize( instance );
      end
	end
  end
end
LuaEvents.RIM_SetSize.Add(OnSetSize)