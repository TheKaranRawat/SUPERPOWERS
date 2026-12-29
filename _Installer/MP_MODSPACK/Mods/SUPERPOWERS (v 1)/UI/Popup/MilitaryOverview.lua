-------------------------------------------------
-- Military
-------------------------------------------------
include( "IconSupport" );
include( "InstanceManager" );

local m_bDirty = false;       -- unit data changed while the screen is open
local m_Upgrade = nil;        -- state of a running Upgrade All or auto upgrade

-- Auto Upgrade
local AUTO_INTERVAL    = 5;     -- scan on every turn divisible by this
local AUTO_GOLD_FACTOR = 5;     -- gold on hand must be at least this many times the upgrade price
local AUTO_DELAY       = 0.1;   -- seconds to let the turn settle before the first command

local m_PopupInfo = nil;
local m_PendingAlerts = {};     -- player ID -> IDs of auto upgraded units to put on alert next turn

-- Set true to write unhandled input messages to Lua.log (to find your mouse side button code)
local DEBUG_INPUT = false;

-- Unit tile options: set to true to hide
local HIDE_STATUS_DOT = true;     -- coloured dot showing whether the unit has moves left
local HIDE_MOVES_TEXT = false;    -- "2/2" movement numbers, bottom right


-------------------------------------------------
-- Open / Close Animation Settings
-------------------------------------------------
local FADE_TIME      = 0.25;  -- seconds for the fade (in and out)
local SLIDE_DURATION = 0.30;  -- seconds for the slide (in and out)
local SLIDE_DISTANCE = 40;    -- pixels travelled. Positive = slides up from below,
                              -- negative = slides down from above, 0 = no slide.

-- Resting Y offset of the main panel; ResizeWindow lowers it when the window grows tall.
local PANEL_BASE_Y   = 36;

-- Guard against bad config values
FADE_TIME      = math.max( FADE_TIME or 0, 0 );
SLIDE_DURATION = math.max( SLIDE_DURATION or 0, 0 );
SLIDE_DISTANCE = SLIDE_DISTANCE or 0;

local MAX_FRAME_DT = 0.05;    -- clamp per-frame time step so a lag spike can't skip the animation

-- UI-only state. Nothing here touches game state, so it is safe in multiplayer / hotseat.
local m_Fade       = 1;       -- current fade progress  (0 = hidden, 1 = shown)
local m_Slide      = 1;       -- current slide progress (0 = offset, 1 = at rest)
local m_AnimTarget = 1;       -- 1 = opening, 0 = closing
local m_bClosing   = false;

local function Ease( t )
    return t * t * (3 - 2 * t);   -- smoothstep
end

local function Step( value, target, dt, duration )
    if duration <= 0 then
        return target;
    end
    if value < target then
        return math.min( value + dt / duration, target );
    else
        return math.max( value - dt / duration, target );
    end
end

local function ApplyAnimation()
    local fade = Ease( m_Fade );
    Controls.BGBlock:SetAlpha( fade * 0.6 );
    Controls.MainGrid:SetAlpha( fade );
    if SLIDE_DISTANCE ~= 0 then
        Controls.MainGrid:SetOffsetVal( 0, PANEL_BASE_Y + SLIDE_DISTANCE * (1 - Ease( m_Slide )) );
    end
end

-- Per-frame update. Only registered while an animation is running.
function OnUpdate( fDTime )
    if m_bDirty and not m_Upgrade then
        m_bDirty = false;
        UpdateScreen();          -- many dirty events in one frame = one rebuild
    end

    if m_Upgrade and not m_Upgrade.auto then      -- auto runs have their own tick
        StepUpgrades( math.min( fDTime or 0, MAX_FRAME_DT ) );
    end

    local dt = math.min( math.max( fDTime or 0, 0 ), MAX_FRAME_DT );
    m_Fade  = Step( m_Fade,  m_AnimTarget, dt, FADE_TIME );
    m_Slide = Step( m_Slide, m_AnimTarget, dt, SLIDE_DURATION );
    ApplyAnimation();

    if m_Fade == m_AnimTarget and m_Slide == m_AnimTarget then
        if not m_Upgrade or m_Upgrade.auto then
            ContextPtr:ClearUpdate();        -- idle: no per-frame cost
        end
        if m_bClosing then
            m_bClosing = false;
            UIManager:DequeuePopup( ContextPtr );
        end
    end
end

-- target: 1 = animate in, 0 = animate out. Continues from the current values, so reversing mid-animation is seamless.
local function StartAnimation( target )
    m_AnimTarget = target;
    m_bClosing   = (target == 0);
    ContextPtr:SetUpdate( OnUpdate );
end


-------------------------------------------------
-- On Popup
-------------------------------------------------
function OnPopup( popupInfo )
	if( popupInfo.Type == ButtonPopupTypes.BUTTONPOPUP_MILITARY_OVERVIEW ) then
    	m_PopupInfo = popupInfo;
    	
    	if( m_bClosing ) then
    	    StartAnimation( 1 );
    	    return;
    	end
    	
		if( m_PopupInfo.Data1 == 1 ) then
        	if( ContextPtr:IsHidden() == false ) then
        	    OnClose();
            else
            	UIManager:QueuePopup( ContextPtr, PopupPriority.InGameUtmost );
        	end
    	else
        	UIManager:QueuePopup( ContextPtr, PopupPriority.MilitaryOverview );
    	end
	end
end
Events.SerialEventGameMessagePopup.Add( OnPopup );


-------------------------------------------------------------------------------
-------------------------------------------------------------------------------
-------------------------------------------------------------------------------
-- Close (animated)
-------------------------------------------------------------------------------
function OnClose()
    if m_bClosing or ContextPtr:IsHidden() then
        return;
    end
    CancelManualUpgrades();  -- an auto upgrade run carries on with the screen closed
    if FADE_TIME <= 0 and SLIDE_DURATION <= 0 then
        UIManager:DequeuePopup( ContextPtr );
        return;
    end
    StartAnimation( 0 );
end

-- Close with no animation (e.g. active player changed in hotseat)
function OnCloseImmediate()
    m_bClosing = false;
    ContextPtr:ClearUpdate();
    UIManager:DequeuePopup( ContextPtr );
end

Controls.CloseButton:RegisterCallback( Mouse.eLClick, function() OnClose(); end );

-- Right click on the panel or outside it closes the screen
function OnRightClick() OnClose(); end
Controls.PanelCatcher:RegisterCallback( Mouse.eRClick, OnRightClick );
Controls.OutsideCatcher:RegisterCallback( Mouse.eRClick, OnRightClick );


-------------------------------------------------------------------------------
-------------------------------------------------------------------------------
local eKeyDown     = KeyEvents.KeyDown;
local eMouseMove   = MouseEvents.MouseMove;
local eRButtonUp   = MouseEvents.RButtonUp;
local eXButtonUp   = MouseEvents.XButtonUp;          -- may be nil in this engine
local eBrowserBack = Keys.VK_BROWSER_BACK;           -- may be nil
local eBrowserFwd  = Keys.VK_BROWSER_FORWARD;        -- may be nil

function InputHandler( uiMsg, wParam, lParam )
    if uiMsg == eMouseMove then
        return false;
    end

    if uiMsg == eKeyDown then
        if wParam == Keys.VK_ESCAPE or wParam == Keys.VK_RETURN
        or wParam == 5 or wParam == 6                       -- mouse side buttons as VK_XBUTTON1/2
        or (eBrowserBack ~= nil and wParam == eBrowserBack)
        or (eBrowserFwd  ~= nil and wParam == eBrowserFwd) then
            OnClose();
            return true;
        end
    elseif uiMsg == eRButtonUp or (eXButtonUp ~= nil and uiMsg == eXButtonUp) then
        OnClose();
        return true;
    end

    if DEBUG_INPUT then
        print( "MilitaryOverview input: uiMsg=" .. tostring(uiMsg) .. " wParam=" .. tostring(wParam) );
    end
    return false;
end
ContextPtr:SetInputHandler( InputHandler );


-------------------------------------------------------------------------------
-- Layout settings
-------------------------------------------------------------------------------
local WANTED_W  = 960;    -- original window width
local WINDOW_H  = 658;    -- normal height; grows when the unit list needs more
local BASE_Y    = 36;     -- normal vertical offset from the screen centre
local SCREEN_GAP = 80;    -- screen height a grown window leaves free (top bar, emblem, margin)
local LIST_EXTRA = 270;   -- window height minus unit list height (title, chart, buttons)
local TILE_W    = 40;    -- must match the UnitTile size in the XML
local TILE_H    = 40;
local LABEL_H   = 17;     -- height of the title above each sub-section
local SUB_GAP   = 8;      -- space below a sub-section, before the next title
local COLUMN_GAP = 10;    -- space to the right of each category column
local HP_HEIGHT = 23;     -- inner height of the vertical HP bar
local MAX_STARS = 3;

-- shrink on screens too narrow for the full width
local screenW, screenH = UIManager:GetScreenSizeVal();
local WINDOW_W = math.min( WANTED_W, screenW - 40 );
local ROW_W    = WINDOW_W - 64;

-- Fits the window to a unit list of this height, within what the screen can hold
local function ResizeWindow( contentH )
    local maxH  = math.max( WINDOW_H, screenH - SCREEN_GAP );
    local h     = math.max( WINDOW_H, math.min( contentH + LIST_EXTRA, maxH ) );
    local listH = h - LIST_EXTRA;

    Controls.MainGrid:SetSizeVal( WINDOW_W, h );
    Controls.PanelCatcher:SetSizeVal( WINDOW_W, h );
    Controls.ScrollPanel:SetSizeVal( ROW_W, listH );
    Controls.ScrollBar:SetSizeY( listH - 40 );
    Controls.DownButton:SetOffsetVal( -18, listH - 22 );

    -- a tall window moves up so its bottom edge stays on screen
    if h > WINDOW_H then
        PANEL_BASE_Y = math.min( BASE_Y, math.floor( (screenH - h) / 2 ) - 8 );
    else
        PANEL_BASE_Y = BASE_Y;
    end
    Controls.MainGrid:SetOffsetVal( 0, PANEL_BASE_Y );

    Controls.MainGrid:ReprocessAnchoring();
    Controls.ScrollPanel:ReprocessAnchoring();
    Controls.UpgradeButton:ReprocessAnchoring();
    Controls.AutoUpgradeCheck:ReprocessAnchoring();
    Controls.UpkeepBox:ReprocessAnchoring();
end
ResizeWindow( 0 );

local CATEGORIES = {
    { title = "Army", personnel = 9873, icon = "[ICON_GREAT_GENERAL]", subs = {
        { key = "INFANTRY", title = "Infantry", icon = "[ICON_INFANTRY]"  },
        { key = "MOBILE",   title = "Mobile", icon = "[ICON_CAVALRY]"  },
        { key = "RANGED",   title = "Ranged", icon = "[ICON_RANGED]"  },
        { key = "SIEGE",    title = "Siege", icon = "[ICON_ARTILLERY]"  } } },
    { title = "Navy", personnel = 3231, icon = "[ICON_GREAT_ADMIRAL]", subs = {
        { key = "MELEE",    title = "Escort", icon = "[ICON_ANCHOR]"  },
        { key = "NRANGED",  title = "Ranged", icon = "[ICON_ANCHOR]"  },
        { key = "CAPITAL",  title = "Capital", icon = "[ICON_ANCHORS]"  },
        { key = "CARRIER",  title = "Carriers", icon = "[ICON_ANCHORS]"  },
        { key = "SUB",      title = "Subs", icon = "[ICON_ANCHOR]"  } } },
    { title = "Air Force", personnel = 1122, icon = "[ICON_RANGE_STRENGTH]", subs = {
        { key = "FIGHTER",   title = "Fighters", icon = "[ICON_FIGHTER]"  },
        { key = "BOMBER",    title = "Bombers", icon = "[ICON_FIGHTER]"  },
        { key = "STRATEGIC", title = "Strategic", icon = "[ICON_FIGHTER]"  },
        { key = "NUKE",      title = "Nukes", icon = "[ICON_NUKE]"  } } },
};

-- Edit these to move units between sections (useful for modded units).
-- Keys can be a unit type (UNIT_...) or a unit class (UNITCLASS_...).
local OVERRIDES = {
    UNITCLASS_BATTLESHIP      = "CAPITAL",
    UNITCLASS_MISSILE_CRUISER = "CAPITAL",
};

-------------------------------------------------------------------------------
-- Build the fixed section rows once; only the unit tiles are recycled.
-------------------------------------------------------------------------------
for _, category in ipairs( CATEGORIES ) do
    category.column = {};
    ContextPtr:BuildInstanceForControl( "CategoryColumn", category.column, Controls.MainStack );
    category.header = {};
    ContextPtr:BuildInstanceForControl( "CategoryHeader", category.header, category.column.Stack );
    category.header.Title:SetText( category.icon .. " " .. category.title );
    category.stats = {};
    ContextPtr:BuildInstanceForControl( "CategoryStats", category.stats, category.column.Stack );

    for _, sub in ipairs( category.subs ) do
        sub.row = {};
        ContextPtr:BuildInstanceForControl( "SubSection", sub.row, category.column.Stack );
        sub.row.Title:SetText( sub.icon .. " " .. sub.title );
        sub.im = InstanceManager:new( "UnitTile", "Root", sub.row.Grid );
    end
end

-----------------------------------------------------------------------------------------------------------------------------------------------------------
-- Classification. Siege and strategic bombers are identified by promotion.
-------------------------------------------------------------------------------
local PROMO_SIEGE     = GameInfoTypes.PROMOTION_CITY_SIEGE;
local PROMO_STRATEGIC = GameInfoTypes.PROMOTION_STRATEGIC_BOMBER;

local function HasPromotion( unit, iPromotion )
    return iPromotion ~= nil and unit:IsHasPromotion( iPromotion );
end

local function GetSection( unit )
    local info = GameInfo.Units[ unit:GetUnitType() ];

    local override = OVERRIDES[ info.Type ] or OVERRIDES[ info.Class ];
    if override then return override; end
    if unit:CanNuke() then return "NUKE"; end

    local ranged = (info.RangedCombat or 0) > 0;
    local class  = info.CombatClass;

    if info.Domain == "DOMAIN_AIR" then
        if HasPromotion( unit, PROMO_STRATEGIC ) then return "STRATEGIC"; end
        -- fighters can intercept, bombers (and guided missiles) cannot
        return ((info.AirInterceptRange or 0) > 0) and "FIGHTER" or "BOMBER";
    end

    if info.Domain == "DOMAIN_SEA" then
        if class == "UNITCOMBAT_CARRIER" or info.DefaultUnitAI == "UNITAI_CARRIER_SEA" then
            return "CARRIER";
        elseif class == "UNITCOMBAT_SUBMARINE" or info.Invisible == "INVISIBLE_SUBMARINE" then
            return "SUB";
        end
        return ranged and "NRANGED" or "MELEE";
    end

    if HasPromotion( unit, PROMO_SIEGE ) then return "SIEGE"; end
    if class == "UNITCOMBAT_MOUNTED" or class == "UNITCOMBAT_ARMOR"
        or class == "UNITCOMBAT_HELICOPTER" then
        return "MOBILE";
    end
    return ranged and "RANGED" or "INFANTRY";
end

local function IsMilitary( unit )
    return unit:GetBaseCombatStrength() > 0
        or unit:GetBaseRangedCombatStrength() > 0
        or unit:CanNuke();
end

-------------------------------------------------------------------------------
-- Read-only helpers
-------------------------------------------------------------------------------
local function GetStatus( unit )
    local activity  = unit:GetActivityType();
    local buildType = unit:GetBuildType();
    local key;

    if unit:IsEmbarked() then                               key = "TXT_KEY_UNIT_STATUS_EMBARKED";
    elseif unit:IsGarrisoned() then                         key = "TXT_KEY_MISSION_GARRISON";
    elseif unit:IsAutomated() then
        key = unit:IsWork() and "TXT_KEY_ACTION_AUTOMATE_BUILD" or "TXT_KEY_ACTION_AUTOMATE_EXPLORE";
    elseif activity == ActivityTypes.ACTIVITY_HEAL then     key = "TXT_KEY_MISSION_HEAL";
    elseif activity == ActivityTypes.ACTIVITY_SENTRY then   key = "TXT_KEY_MISSION_ALERT";
    elseif unit:GetFortifyTurns() > 0 then                  key = "TXT_KEY_UNIT_STATUS_FORTIFIED";
    elseif activity == ActivityTypes.ACTIVITY_SLEEP then    key = "TXT_KEY_MISSION_SLEEP";
    elseif buildType ~= -1 then
        local text  = Locale.ConvertTextKey( GameInfo.Builds[ buildType ].Description );
        local turns = unit:GetPlot():GetBuildTurnsLeft( buildType, Game.GetActivePlayer(), 0, 0 );
        if turns > 0 and turns < 4000 then
            text = text .. " (" .. turns .. ")";
        end
        return text;
    end

    return key and Locale.ConvertTextKey( key ) or nil;
end

-------------------------------------------------------------------------------
-- Selecting a unit is a local UI action, exactly as in the old screen
-------------------------------------------------------------------------------
function UnitClicked( unitID )
    local iPlayer = Game.GetActivePlayer();
    if Players[ iPlayer ]:GetUnitByID( unitID ) == nil then
        UpdateScreen();      -- it died while the screen was open (simultaneous turns)
        return;
    end

    local pSelected = UI.GetHeadSelectedUnit();
    if pSelected ~= nil and pSelected:GetID() == unitID then
        UI.LookAtSelectionPlot( 0 );
    else
        Events.SerialEventUnitFlagSelected( iPlayer, unitID );
    end
end

-------------------------------------------------------------------------------
-- One grid tile
-------------------------------------------------------------------------------
local function FillTile( tile, unit, iSelected )
    local unitID = unit:GetID();

    local portrait, atlas = UI.GetUnitPortraitIcon( unit );
    IconHookup( portrait, 45, atlas, tile.Portrait );

    -- HP bar: fills from the bottom up
    local maxHP = unit:GetMaxHitPoints();
    local hp    = maxHP - unit:GetDamage();
    local ratio = math.max( 0, math.min( 1, hp / maxHP ) );
    local h     = math.max( 1, math.floor( HP_HEIGHT * ratio + 0.5 ) );
    local bar   = (ratio > 0.66 and tile.HPGreen) or (ratio > 0.33 and tile.HPOrange) or tile.HPRed;
    tile.HPGreen:SetHide( bar ~= tile.HPGreen );
    tile.HPOrange:SetHide( bar ~= tile.HPOrange );
    tile.HPRed:SetHide( bar ~= tile.HPRed );
    bar:SetSizeVal( 3, h );
    bar:SetOffsetVal( 1, 1 + HP_HEIGHT - h );

    -- Movement pip and count
    local denom = GameDefines.MOVE_DENOMINATOR;
    local left  = math.floor( unit:MovesLeft() / denom );
    local max   = math.floor( unit:MaxMoves() / denom );
    local pipY  = (left == max and 0) or (left == 0 and 96) or 32;
    tile.MovementPip:SetTextureOffsetVal( 0, pipY );
    tile.MovementPip:SetHide( HIDE_STATUS_DOT );
    tile.Moves:SetHide( HIDE_MOVES_TEXT );
    tile.Moves:SetText( left .. "/" .. max );
    tile.Portrait:SetAlpha( unit:MovesLeft() > 0 and 1.0 or 0.5 );

    -- One star per level gained
    local stars = math.max( 0, unit:GetLevel() - 1 );
    local text = (stars > MAX_STARS) and ("*x" .. stars) or string.rep( "*", stars );
    if stars > 0 then
        text = "[COLOR:255:200:40:255]" .. text .. "[ENDCOLOR]";
    end
    tile.Stars:SetText( text );

    tile.PromotionReady:SetHide( not unit:CanPromote() );
    tile.SelectionFrame:SetHide( unitID ~= iSelected );

    local status = GetStatus( unit );      -- shown in the tooltip only

    -- Names no longer appear on screen, so they go in the tooltip
    local tip = Locale.Lookup( unit:GetNameKey() ) .. "[NEWLINE]HP " .. hp .. "/" .. maxHP;
    if unit:GetBaseCombatStrength() > 0 then
        tip = tip .. "[NEWLINE][ICON_STRENGTH] " .. unit:GetBaseCombatStrength();
    end
    if unit:GetBaseRangedCombatStrength() > 0 then
        tip = tip .. "[NEWLINE][ICON_RANGE_STRENGTH] " .. unit:GetBaseRangedCombatStrength();
    end
    tip = tip .. "[NEWLINE][ICON_MOVES] " .. left .. "/" .. max;
    if status then tip = tip .. "[NEWLINE]" .. status; end
    tile.Button:SetToolTipString( tip );

    tile.Button:SetVoid1( unitID );
    tile.Button:RegisterCallback( Mouse.eLClick, UnitClicked );
    tile.Button:RegisterCallback( Mouse.eRClick, OnRightClick );
end

-------------------------------------------------------------------------------
-------------------------------------------------------------------------------
local function UpdateSupply( pPlayer )
    local used    = pPlayer:GetNumUnits();
    local total   = pPlayer:GetNumUnitsSupplied();
    local deficit = pPlayer:GetNumUnitsOutOfSupply();

    local text = used .. "/" .. total;
    if deficit > 0 then
        text = "[COLOR_NEGATIVE_TEXT]" .. text .. "[ENDCOLOR]";
    end
    Controls.SupplyLabel:SetText( "[ICON_WAR] " .. text );

    local function Line( key, value )
        return "[NEWLINE]" .. Locale.ConvertTextKey( key ) .. ": " .. value;
    end
    local tip = Locale.ConvertTextKey( "TXT_KEY_SUPPLY_TITLE" )
        .. Line( "TXT_KEY_HANDICAP_SUPPLY",   pPlayer:GetNumUnitsSuppliedByHandicap() )
        .. Line( "TXT_KEY_CITIES_SUPPLY",     pPlayer:GetNumUnitsSuppliedByCities() )
        .. Line( "TXT_KEY_POPULATION_SUPPLY", pPlayer:GetNumUnitsSuppliedByPopulation() )
        .. Line( "TXT_KEY_SUPPLY_CAP",        total )
        .. Line( "TXT_KEY_SUPPLY_USE",        used );
    if deficit > 0 then
        tip = tip .. Line( "TXT_KEY_SUPPLY_DEFICIT", deficit )
                  .. Line( "TXT_KEY_SUPPLY_DEFICIT_PENALTY", pPlayer:GetUnitProductionMaintenanceMod() .. "%" );
    end
    Controls.SupplyBox:SetToolTipString( tip );
end

-------------------------------------------------------------------------------
-------------------------------------------------------------------------------
local function FormatNumber( n )
    local s, found = tostring( math.floor( n + 0.5 ) ), 1;
    while found > 0 do
        s, found = s:gsub( "^(%d+)(%d%d%d)", "%1,%2" );
    end
    return s;
end

local function UpdateStats( pPlayer, category, buckets )
    local count = 0;
    for _, sub in ipairs( category.subs ) do
        for _, unit in ipairs( buckets[ sub.key ] or {} ) do
            count = count + 1;
        end
    end

    -- the game only reports total maintenance, so give each category its share
    local upkeep = pPlayer:CalculateUnitCost() * count / math.max( 1, pPlayer:GetNumUnits() );

    category.stats.Text:SetText(
           "Maintenance: ~" .. FormatNumber( upkeep ) .. " [ICON_GOLD]"
        .. "[NEWLINE]Personnel: " .. FormatNumber( count * category.personnel ) );
end

local function SortUnits( a, b )
    local typeA, typeB = a:GetUnitType(), b:GetUnitType();
    if typeA ~= typeB then return typeA < typeB; end
    return a:GetID() < b:GetID();
end

local function BuildUnitGrid( pPlayer )
    local buckets = {};
    for unit in pPlayer:Units() do
        if IsMilitary( unit ) and not unit:IsDelayedDeath() then
            local key = GetSection( unit );
            buckets[ key ] = buckets[ key ] or {};
            table.insert( buckets[ key ], unit );
        end
    end

    local pSelected = UI.GetHeadSelectedUnit();
    local iSelected = pSelected and pSelected:GetID() or -1;
    local bAny = false;

    -- only categories with units get a column; they share the width equally
    local nVisible = 0;
    for _, category in ipairs( CATEGORIES ) do
        category.visible = false;
        for _, sub in ipairs( category.subs ) do
            if buckets[ sub.key ] then category.visible = true; end
        end
        if category.visible then nVisible = nVisible + 1; end
    end
    local contentH = 0;    -- height of the tallest column
    local colW = math.floor( (ROW_W - 22) / math.max( nVisible, 1 ) );   -- 22 = scrollbar

    for _, category in ipairs( CATEGORIES ) do
        category.column.Stack:SetHide( not category.visible );
        category.header.Root:SetSizeX( colW );
        category.header.Line:SetSizeX( math.min( colW - COLUMN_GAP, 500 ) );
        category.header.Root:ReprocessAnchoring();   -- re-center after resizing
        if category.visible then
            UpdateStats( pPlayer, category, buckets );
            category.stats.Root:SetSizeX( colW );
            category.stats.Root:ReprocessAnchoring();
        end

        local columns = math.max( 1, math.floor( (colW - COLUMN_GAP) / TILE_W ) );

        for _, sub in ipairs( category.subs ) do
            sub.im:ResetInstances();
            local units = buckets[ sub.key ];
            sub.row.Root:SetHide( units == nil );
            if units then
                bAny = true;
                table.sort( units, SortUnits );
                for i, unit in ipairs( units ) do
                    local tile = sub.im:GetInstance();
                    tile.Root:SetOffsetVal( ((i - 1) % columns) * TILE_W,
                                            math.floor( (i - 1) / columns ) * TILE_H );
                    FillTile( tile, unit, iSelected );
                end
                -- title on top; the block of units is centered underneath it
                local height = math.ceil( #units / columns ) * TILE_H;
                local width  = math.min( #units, columns ) * TILE_W;
                sub.row.Grid:SetOffsetVal( math.floor( (colW - width) / 2 ), LABEL_H );
                sub.row.Grid:SetSizeVal( width, height );
                sub.row.Root:SetSizeVal( colW, LABEL_H + height + SUB_GAP );
                sub.row.Root:ReprocessAnchoring();
            end
        end
        category.column.Stack:CalculateSize();
        category.column.Stack:ReprocessAnchoring();
        if category.visible then
            contentH = math.max( contentH, category.column.Stack:GetSizeY() );
        end
    end

    Controls.EmptyLabel:SetHide( bAny );
    Controls.MainStack:CalculateSize();
    Controls.MainStack:ReprocessAnchoring();
    ResizeWindow( contentH );
    Controls.ScrollPanel:CalculateInternalSize();
end

-------------------------------------------------------------------------------
-- Upgrade All
-- Upgrades go through Game.HandleAction, the same networked command the unit
-- panel uses, so every machine applies them. It acts on the selected unit only,
-- so units are done one at a time, each confirmed before the next is sent.
--
-- The order is fixed: army, navy, air; then strongest first; then most XP;
-- unit ID breaks ties. Gold and resources are handed out in that order, so the
-- same game state always upgrades the same units.
-------------------------------------------------------------------------------
local CONFIRM_TIMEOUT = 8;   -- seconds to wait for a command before skipping the unit
local TIP_LINES       = 8;   -- most lines listed per tooltip section

local SECTION_ORDER = {};    -- section key -> 1 army, 2 navy, 3 air
for i, category in ipairs( CATEGORIES ) do
    for _, sub in ipairs( category.subs ) do SECTION_ORDER[ sub.key ] = i; end
end

local UPGRADE_ACTION = nil;
local ALERT_ACTION, SLEEP_ACTION = nil, nil;   -- orders given after an auto upgrade
for iAction = 0, #GameInfoActions do
    local action = GameInfoActions[ iAction ];
    if action then
        if action.Type == "COMMAND_UPGRADE" then UPGRADE_ACTION = iAction;
        elseif action.Type == "MISSION_ALERT" then ALERT_ACTION = iAction;
        elseif action.Type == "MISSION_SLEEP" then SLEEP_ACTION = iAction;
        end
    end
end

local function TextOf( row )
    return row and Locale.ConvertTextKey( row.Description ) or "?";
end

-- Extra strategic resources the new unit needs on top of what the old one holds
local RESOURCES = {};
for resource in GameInfo.Resources() do table.insert( RESOURCES, resource ); end
local m_ResourceCosts = {};

local function ResourceCost( oldType, newType )
    local key = oldType .. ":" .. newType;
    if m_ResourceCosts[ key ] then return m_ResourceCosts[ key ]; end

    local list = {};
    for _, resource in ipairs( RESOURCES ) do
        local need = Game.GetNumResourceRequiredForUnit( newType, resource.ID )
                   - Game.GetNumResourceRequiredForUnit( oldType, resource.ID );
        if need ~= 0 then
            table.insert( list, { id = resource.ID, need = need, row = resource } );
        end
    end
    m_ResourceCosts[ key ] = list;
    return list;
end

-- Every reason the game is refusing this upgrade (explanation only; the game's
-- CanUpgradeRightNow is what actually decides)
local function BlockReasons( pPlayer, unit, newType, price, resources )
    local reasons = {};
    local function Add( text ) table.insert( reasons, text ); end

    local info = GameInfo.Units[ newType ];
    local team = Teams[ pPlayer:GetTeam() ];
    local plot = unit:GetPlot();

    if info.PrereqTech and not team:IsHasTech( GameInfoTypes[ info.PrereqTech ] ) then
        Add( "research " .. TextOf( GameInfo.Technologies[ info.PrereqTech ] ) );
    end
    if info.ProjectPrereq and team:GetProjectCount( GameInfoTypes[ info.ProjectPrereq ] ) == 0 then
        Add( "build " .. TextOf( GameInfo.Projects[ info.ProjectPrereq ] ) );
    end

    local inTerritory;
    if unit.CanUpgradeInTerritory then
        inTerritory = unit:CanUpgradeInTerritory();
    else
        inTerritory = plot:GetOwner() == unit:GetOwner();
    end
    if not inTerritory then Add( "move into your territory" ); end

    if unit:IsEmbarked() then Add( "disembark first" ); end
    if unit:GetDomainType() == DomainTypes.DOMAIN_AIR and not plot:IsCity() then
        Add( "rebase to a city" );
    end
    if unit:HasCargo() then Add( "unload its cargo" ); end
    if unit:MovesLeft() <= 0 then Add( "no moves left this turn" ); end

    if price > pPlayer:GetGold() then
        Add( "needs " .. price .. " [ICON_GOLD] (you have " .. pPlayer:GetGold() .. ")" );
    end
    for _, r in ipairs( resources ) do
        local have = pPlayer:GetNumResourceAvailable( r.id, true );
        if r.need > 0 and r.need > have then
            Add( "needs " .. r.need .. " " .. (r.row.IconString or "") .. " " .. TextOf( r.row )
                .. " (you have " .. math.max( have, 0 ) .. ")" );
        end
    end

    if #reasons == 0 then
        Add( "the game does not allow it here (unit limit, stacking or a mod rule)" );
    end
    return table.concat( reasons, ", " );
end

-- At war with any living major civ or city-state (barbarians don't count)
local function IsAtWar( pPlayer )
    local team = Teams[ pPlayer:GetTeam() ];
    for iTeam = 0, GameDefines.MAX_CIV_TEAMS - 1 do
        local other = Teams[ iTeam ];
        if other and other:IsAlive() and not other:IsBarbarian() and team:IsAtWar( iTeam ) then
            return true;
        end
    end
    return false;
end

-- In our own borders and not busy. Fortify, sleep and alert are stances, not pending orders.
local function IsAutoEligible( unit )
    local activity = unit:GetActivityType();
    return unit:GetPlot():GetOwner() == unit:GetOwner()
        and not unit:IsAutomated()
        and unit:GetBuildType() == -1
        and activity ~= ActivityTypes.ACTIVITY_MISSION     -- queued / multi-turn move
        and activity ~= ActivityTypes.ACTIVITY_HEAL;       -- heal until full
end

-- Works out, without changing anything, what a run would do right now
local function BuildUpgradePlan( pPlayer, bAuto )
    local candidates = {};
    local plan = { queue = {}, blocked = {}, cost = 0, units = 0, maxed = 0 };

    for unit in pPlayer:Units() do
        if IsMilitary( unit ) and not unit:IsDelayedDeath()
           and (not bAuto or IsAutoEligible( unit )) then
            plan.units = plan.units + 1;
            local newType = unit:GetUpgradeUnitType();
            if newType == nil or newType < 0 then
                plan.maxed = plan.maxed + 1;
            else
                table.insert( candidates, {
                    unit     = unit,
                    id       = unit:GetID(),
                    newType  = newType,
                    order    = SECTION_ORDER[ GetSection( unit ) ] or 4,
                    strength = math.max( unit:GetBaseCombatStrength(), unit:GetBaseRangedCombatStrength() ),
                    xp       = unit:GetExperience() } );
            end
        end
    end

    table.sort( candidates, function( a, b )
        if a.order    ~= b.order    then return a.order < b.order; end
        if a.strength ~= b.strength then return a.strength > b.strength; end
        if a.xp       ~= b.xp       then return a.xp > b.xp; end
        return a.id < b.id;
    end );

    local gold  = pPlayer:GetGold();
    local stock = {};     -- resource ID -> amount still unspent by this plan

    for _, c in ipairs( candidates ) do
        local unit      = c.unit;
        local price     = unit:UpgradePrice( c.newType );
        local resources = ResourceCost( unit:GetUnitType(), c.newType );
        local label     = Locale.Lookup( unit:GetNameKey() ) .. " -> " .. TextOf( GameInfo.Units[ c.newType ] );
        local reason    = nil;

        if bAuto and gold < price * AUTO_GOLD_FACTOR then
            reason = "waiting for gold";
        elseif not unit:CanUpgradeRightNow() then
            reason = BlockReasons( pPlayer, unit, c.newType, price, resources );
        elseif price > gold then
            reason = "needs " .. price .. " [ICON_GOLD], only " .. gold .. " left after the units ahead of it";
        else
            for _, r in ipairs( resources ) do
                stock[ r.id ] = stock[ r.id ] or pPlayer:GetNumResourceAvailable( r.id, true );
                if r.need > 0 and r.need > stock[ r.id ] then
                    reason = "not enough " .. TextOf( r.row ) .. " left after the units ahead of it";
                    break;
                end
            end
        end

        if reason then
            table.insert( plan.blocked, label .. ": " .. reason );
        else
            gold      = gold - price;
            plan.cost = plan.cost + price;
            for _, r in ipairs( resources ) do
                stock[ r.id ] = (stock[ r.id ] or pPlayer:GetNumResourceAvailable( r.id, true )) - r.need;
            end
            table.insert( plan.queue, { id = c.id, newType = c.newType, label = label, price = price } );
        end
    end
    return plan;
end

-- Joins lines for a tooltip, merging duplicates ("x3") and capping the length
local function ListLines( lines )
    local order, count = {}, {};
    for _, line in ipairs( lines ) do
        if not count[ line ] then table.insert( order, line ); end
        count[ line ] = (count[ line ] or 0) + 1;
    end
    local text = "";
    for i = 1, math.min( #order, TIP_LINES ) do
        local n = count[ order[ i ] ];
        text = text .. "[NEWLINE][ICON_BULLET] " .. order[ i ] .. (n > 1 and (" (x" .. n .. ")") or "");
    end
    local hidden = 0;
    for i = TIP_LINES + 1, #order do hidden = hidden + count[ order[ i ] ]; end
    if hidden > 0 then
        text = text .. "[NEWLINE]...and " .. hidden .. " more.";
    end
    return text;
end

-- The button is greyed rather than disabled so that its tooltip always shows;
-- OnUpgradeAll ignores clicks when there is nothing to do.
local function UpdateUpgradeButton( pPlayer )
    local label, tip, ready = "Upgrade All", nil, false;

    if m_Upgrade then
        label, tip = "Upgrading...", "Upgrades are in progress. Close this screen to cancel the rest.";
    else
        local plan  = BuildUpgradePlan( pPlayer );
        local count = #plan.queue;

        if plan.units == 0 then
            tip = "You have no military units.";
        elseif not pPlayer:IsTurnActive() then
            tip = "You can only upgrade units during your turn.";
        elseif count > 0 then
            label, ready = "Upgrade All (" .. count .. ")", true;
            local lines = {};
            for _, e in ipairs( plan.queue ) do
                table.insert( lines, e.label .. ": " .. e.price .. " [ICON_GOLD]" );
            end
            tip = "Upgrade " .. count .. " unit(s) for " .. plan.cost .. " [ICON_GOLD]:" .. ListLines( lines )
                .. "[NEWLINE]Upgrades cannot be undone.";
            if #plan.blocked > 0 then
                tip = tip .. "[NEWLINE][NEWLINE]Will not be upgraded:" .. ListLines( plan.blocked );
            end
        elseif #plan.blocked > 0 then
            tip = "No unit can be upgraded right now:" .. ListLines( plan.blocked );
        else
            tip = "No unit can be upgraded: none of your units has a newer version to upgrade to.";
        end

        if plan.maxed > 0 and #plan.blocked + count > 0 then
            tip = tip .. "[NEWLINE]" .. plan.maxed .. " unit(s) have no upgrade path.";
        end
    end

    if not ready then
        label = "[COLOR:140:140:140:255]" .. label .. "[ENDCOLOR]";
    end
    Controls.UpgradeLabel:SetText( label );
    Controls.UpgradeButton:SetToolTipString( tip );
end

-- A hidden screen gets no SetUpdate calls, so auto runs use the app tick.
-- It is only hooked while a run is in progress.
local m_LastClock = 0;
local function OnAutoTick()
    local now = os.clock();
    local dt  = math.min( math.max( now - m_LastClock, 0 ), 0.5 );
    m_LastClock = now;
    if m_Upgrade and m_Upgrade.auto then StepUpgrades( dt ); end
end

-- Ends a run (finished or cancelled) and puts the player's selection back
function CancelUpgrades()
    local run = m_Upgrade;
    if not run then return; end
    m_Upgrade = nil;
    if run.auto then Events.LocalMachineAppUpdate.Remove( OnAutoTick ); end
    if run.player ~= Game.GetActivePlayer() then return; end    -- hotseat hand-over
    local original = run.selected and Players[ run.player ]:GetUnitByID( run.selected );
    if original then UI.SelectUnit( original ); end
end

function CancelManualUpgrades()
    if m_Upgrade and not m_Upgrade.auto then CancelUpgrades(); end
end

local function FinishUpgrades()
    CancelUpgrades();
    m_bDirty = false;
    if not ContextPtr:IsHidden() then UpdateScreen(); end
end

-- IDs of this player's units of one type on one plot
local function UnitsAt( pPlayer, unitType, x, y )
    local ids = {};
    for unit in pPlayer:Units() do
        if unit:GetUnitType() == unitType and unit:GetX() == x and unit:GetY() == y
           and not unit:IsDelayedDeath() then
            ids[ unit:GetID() ] = true;
        end
    end
    return ids;
end

-- Puts an auto upgraded unit on alert (sleep if it can't, e.g. aircraft) so it
-- doesn't ask for orders. Select on one frame, give the order on a later one,
-- and try again if it hasn't taken. Repeating an alert or sleep order is harmless.
local ALERT_RETRY = 1;      -- seconds before trying an order again
local ALERT_TRIES = 3;

local function IsResting( unit )
    local activity = unit:GetActivityType();
    return activity == ActivityTypes.ACTIVITY_SENTRY or activity == ActivityTypes.ACTIVITY_SLEEP;
end

-- Sends the order and moves straight on; CheckSent confirms it later
local function StepAlert( run, pPlayer, dt )
    local alert = run.alert;
    local unit  = pPlayer:GetUnitByID( alert.id );
    run.wait = run.wait + dt;
    if not unit or unit:IsDelayedDeath() or IsResting( unit ) or run.wait > CONFIRM_TIMEOUT then
        run.alert, run.wait = nil, 0;
        return;
    end

    local selected = UI.GetHeadSelectedUnit();
    if alert.selecting and selected and selected:GetID() == alert.id then
        for _, action in ipairs( { ALERT_ACTION, SLEEP_ACTION } ) do
            if Game.CanHandleAction( action ) then
                Game.HandleAction( action );
                table.insert( run.waiting, { alert = true, id = alert.id, age = 0 } );
                run.alert, run.wait = nil, 0;
                return;
            end
        end
        alert.selecting = false;
    else
        alert.selecting = true;
        UI.SelectUnit( unit );
    end
end

-- Confirms commands already sent. Alerts are retried; upgrades are never resent.
local function CheckSent( run, pPlayer, dt )
    for i = #run.waiting, 1, -1 do
        local w    = run.waiting[ i ];
        local unit = pPlayer:GetUnitByID( w.id );
        local gone = not unit or unit:IsDelayedDeath();
        w.age = w.age + dt;

        if w.alert then
            if gone or IsResting( unit ) then
                table.remove( run.waiting, i );
            elseif w.age > ALERT_RETRY then
                table.remove( run.waiting, i );
                run.tries[ w.id ] = (run.tries[ w.id ] or 0) + 1;
                if run.tries[ w.id ] < ALERT_TRIES then
                    table.insert( run.alerts, w.id );
                else
                    print( "Auto upgrade: unit " .. w.id .. " was NOT put on alert" );
                end
            end
        elseif gone then     -- upgraded: remember the new unit for next turn
            for id in pairs( UnitsAt( pPlayer, w.newType, w.x, w.y ) ) do
                if not w.before[ id ] then
                    if w.selected then run.selected = id; end
                    m_PendingAlerts[ run.player ] = m_PendingAlerts[ run.player ] or {};
                    table.insert( m_PendingAlerts[ run.player ], id );
                end
            end
            table.remove( run.waiting, i );
        elseif w.age > CONFIRM_TIMEOUT then
            print( "Auto upgrade: upgrade of unit " .. w.id .. " was not confirmed" );
            table.remove( run.waiting, i );
        end
    end
end

-- Called once per frame while a run is in progress
function StepUpgrades( dt )
    local run     = m_Upgrade;
    local pPlayer = Players[ Game.GetActivePlayer() ];
    local entry   = run.queue[ run.index ];
    run.waiting, run.alerts, run.tries = run.waiting or {}, run.alerts or {}, run.tries or {};
    if not (entry or run.alert or #run.alerts > 0 or #run.waiting > 0) or not pPlayer:IsTurnActive() then
        FinishUpgrades();
        return;
    end

    if run.delay and run.delay > 0 then
        run.delay = run.delay - dt;
        return;
    end

    CheckSent( run, pPlayer, dt );

    -- last turn's upgrades first, skipping any that can't move or already have orders
    while not run.alert and run.alerts and #run.alerts > 0 do
        local id = table.remove( run.alerts, 1 );
        local u  = pPlayer:GetUnitByID( id );
        if u and not u:IsDelayedDeath() and u:MovesLeft() > 0 and not u:IsAutomated()
           and u:GetBuildType() == -1 and u:GetActivityType() == ActivityTypes.ACTIVITY_AWAKE then
            run.alert, run.wait = { id = id }, 0;
        else
            print( "Auto upgrade: skipping alert for unit " .. id
                   .. (u and (" (moves " .. u:MovesLeft() .. ", activity " .. u:GetActivityType() .. ")") or " (not found)") );
        end
    end
    if run.alert then
        StepAlert( run, pPlayer, dt );
        return;
    end
    if not entry then return; end      -- only confirmations left

    local unit = pPlayer:GetUnitByID( entry.id );
    local function NextUnit()
        run.index, run.sent, run.selecting, run.wait = run.index + 1, false, false, 0;
        run.follow = nil;
    end

    if not unit or unit:IsDelayedDeath() then
        -- upgrading replaces the unit; if it was the selected one, follow the new unit
        if run.sent and run.follow then
            for id in pairs( UnitsAt( pPlayer, entry.newType, run.follow.x, run.follow.y ) ) do
                if not run.follow.before[ id ] then
                    if run.follow.selected then run.selected = id; end
                end
            end
        end
        NextUnit();
    elseif run.sent then
        -- never resend: wait for the old unit to disappear, or give up on it
        run.wait = run.wait + dt;
        if run.wait > CONFIRM_TIMEOUT then NextUnit(); end
    elseif not unit:CanUpgradeRightNow() or unit:GetUpgradeUnitType() ~= entry.newType
        or unit:UpgradePrice( entry.newType ) > entry.price
        or (run.auto and (IsAtWar( pPlayer ) or not IsAutoEligible( unit )
            or pPlayer:GetGold() < unit:UpgradePrice( entry.newType ) * AUTO_GOLD_FACTOR)) then
        NextUnit();      -- something changed since the button was pressed
    else
        run.wait = run.wait + dt;
        local selected = UI.GetHeadSelectedUnit();
        if run.selecting and selected and selected:GetID() == entry.id
           and Game.CanHandleAction( UPGRADE_ACTION ) then
            run.sent, run.wait = true, 0;
            local x, y = unit:GetX(), unit:GetY();
            run.follow = { x = x, y = y, before = UnitsAt( pPlayer, entry.newType, x, y ),
                           selected = run.selected == entry.id };
            Game.HandleAction( UPGRADE_ACTION );
            if run.auto then      -- don't wait: CheckSent follows up
                local f = run.follow or {};
                f.id, f.newType, f.age = entry.id, entry.newType, 0;
                table.insert( run.waiting, f );
                NextUnit();
            end
        elseif run.wait > CONFIRM_TIMEOUT then
            NextUnit();
        else
            run.selecting = true;
            UI.SelectUnit( unit );   -- act on it next frame
        end
    end
end

local function OnUpgradeAll()
    if m_Upgrade or m_bClosing or UPGRADE_ACTION == nil then return; end
    local pPlayer = Players[ Game.GetActivePlayer() ];
    if not pPlayer:IsTurnActive() then return; end
    local queue = BuildUpgradePlan( pPlayer ).queue;
    if #queue == 0 then UpdateScreen(); return; end    -- tooltip was out of date
    local selected = UI.GetHeadSelectedUnit();
    m_Upgrade = { queue = queue, index = 1, wait = 0, player = Game.GetActivePlayer(), selected = selected and selected:GetID() };
    UpdateUpgradeButton( pPlayer );
    ContextPtr:SetUpdate( OnUpdate );
end
Controls.UpgradeButton:RegisterCallback( Mouse.eLClick, OnUpgradeAll );

-------------------------------------------------------------------------------
-- Auto Upgrade. The on/off choice is a local preference (on unless switched off).
-------------------------------------------------------------------------------
local m_UserData    = Modding.OpenUserData( "MilitaryOverviewAutoUpgrade", 1 );
local m_bAutoEnabled = m_UserData.GetValue( "Enabled" ) ~= 0;

local function UpdateAutoButton()
    local turn = Game.GetGameTurn();
    local tip = "Every " .. AUTO_INTERVAL .. " turns, upgrades units in your territory that have no pending orders,"
        .. " while you are at peace and have at least " .. AUTO_GOLD_FACTOR .. "x the upgrade price in [ICON_GOLD]."
        .. " Upgraded units are put on alert next turn.";
    if m_bAutoEnabled then
        tip = tip .. "[NEWLINE]Next scan: turn " .. (turn - turn % AUTO_INTERVAL + AUTO_INTERVAL) .. ".";
    end
    Controls.AutoUpgradeCheck:SetCheck( m_bAutoEnabled );
    Controls.AutoUpgradeCheck:SetToolTipString( tip );
end

local function OnToggleAuto( bChecked )
    if bChecked == m_bAutoEnabled then return; end
    m_bAutoEnabled = bChecked;
    m_UserData.SetValue( "Enabled", m_bAutoEnabled and 1 or 0 );
    if not m_bAutoEnabled and m_Upgrade and m_Upgrade.auto then
        CancelUpgrades();
        UpdateScreen();
    end
    UpdateAutoButton();
end
Controls.AutoUpgradeCheck:RegisterCheckHandler( OnToggleAuto );

-- Orders every pending unit at once, with no selecting or camera movement.
-- PushMission only changes this machine's game, so network games can't use it.
-- Returns the IDs that still need the slower, networked route.
local function AlertAtOnce( pPlayer, ids )
    if Game.IsNetworkMultiPlayer() then return ids; end
    local left = {};
    for _, id in ipairs( ids ) do
        local unit = pPlayer:GetUnitByID( id );
        if unit and not unit:IsDelayedDeath() and not unit:IsAutomated() and unit:GetBuildType() == -1
           and unit:GetActivityType() == ActivityTypes.ACTIVITY_AWAKE then
            for _, mission in ipairs( { MissionTypes.MISSION_ALERT, MissionTypes.MISSION_SLEEP } ) do
                if unit:GetActivityType() == ActivityTypes.ACTIVITY_AWAKE
                   and unit:CanStartMission( mission, -1, -1 ) then
                    unit:PushMission( mission, -1, -1, 0 );
                end
            end
            if unit:GetActivityType() == ActivityTypes.ACTIVITY_AWAKE then
                print( "Auto upgrade: couldn't order unit " .. id .. " directly, using selection" );
                table.insert( left, id );
            end
        end
    end
    return left;
end

local function OnAutoTurnStart()
    if m_Upgrade then return; end
    local iPlayer = Game.GetActivePlayer();
    local pPlayer = Players[ iPlayer ];
    if not pPlayer or not pPlayer:IsTurnActive() then return; end

    local alerts = m_PendingAlerts[ iPlayer ] or {};
    m_PendingAlerts[ iPlayer ] = nil;
    alerts = AlertAtOnce( pPlayer, alerts );

    local queue = {};
    if m_bAutoEnabled and UPGRADE_ACTION ~= nil and Game.GetGameTurn() % AUTO_INTERVAL == 0
       and not IsAtWar( pPlayer ) then
        queue = BuildUpgradePlan( pPlayer, true ).queue;
    end
    if #queue == 0 and #alerts == 0 then return; end

    local selected = UI.GetHeadSelectedUnit();
    m_Upgrade = { auto = true, delay = AUTO_DELAY, queue = queue, alerts = alerts, index = 1, wait = 0,
                  player = iPlayer, selected = selected and selected:GetID() };
    m_LastClock = os.clock();
    Events.LocalMachineAppUpdate.Add( OnAutoTick );
end
Events.ActivePlayerTurnStart.Add( OnAutoTurnStart );

local function StopAutoRun()
    if m_Upgrade and m_Upgrade.auto then CancelUpgrades(); end
end
Events.ActivePlayerTurnEnd.Add( StopAutoRun );
Events.GameplaySetActivePlayer.Add( StopAutoRun );

-------------------------------------------------------------------------------
-- Military upkeep pie. Same figures and colours as the Budget Overview screen.
-------------------------------------------------------------------------------
local PIE_SIZE  = 120;
local PIE_STRIP = 2;      -- row height; must match the PieStrip size in the XML
local PIE_EMPTY = { color = { 70, 70, 70 } };
local PIE_SLICES = {
    { name = "Land", color = {  90, 190, 100 } },
    { name = "Sea",  color = {  70, 150, 230 } },
    { name = "Air",  color = { 220,  90,  80 } },
};

local m_PieStrips  = InstanceManager:new( "PieStrip",  "Root", Controls.PieArea );
local m_PieLegends = InstanceManager:new( "PieLegend", "Root", Controls.LegendArea );
local m_PieDrawn   = nil;     -- values currently on screen

local function Paint( box, c )
    box:SetColor( { x = c[1] / 255, y = c[2] / 255, z = c[3] / 255, w = 1 } );
end

-- the game only reports a total unit cost, so it is split by unit count
local function UpkeepByDomain( pPlayer )
    local cost = pPlayer:CalculateUnitCost() + pPlayer:CalculateUnitSupply();
    local counts, total = { 0, 0, 0 }, 0;
    for unit in pPlayer:Units() do
        total = total + 1;
        local info = GameInfo.Units[ unit:GetUnitType() ];
        if unit:IsCombatUnit() or unit:GetBaseRangedCombatStrength() > 0
           or (info.NukeDamageLevel or -1) > 0 then
            local domain = unit:GetDomainType();
            local i = (domain == DomainTypes.DOMAIN_SEA and 2) or (domain == DomainTypes.DOMAIN_AIR and 3) or 1;
            counts[ i ] = counts[ i ] + 1;
        end
    end
    local per = total > 0 and cost / total or 0;
    return { counts[1] * per, counts[2] * per, counts[3] * per };
end

local function AddStrip( x, y, w, slice )
    local s = m_PieStrips:GetInstance();
    s.Root:SetOffsetVal( x, y );
    s.Root:SetSizeVal( w, PIE_STRIP );
    s.Box:SetSizeVal( w, PIE_STRIP );
    Paint( s.Box, slice.color );
    s.Root:SetToolTipString( slice.tip or "" );
    s.Root:RegisterCallback( Mouse.eRClick, OnRightClick );
end

local function UpdateUpkeepPie( pPlayer )
    local values = UpkeepByDomain( pPlayer );
    local signature = table.concat( values, ";" );
    if signature == m_PieDrawn then return; end
    m_PieDrawn = signature;

    local total = values[1] + values[2] + values[3];
    m_PieStrips:ResetInstances();
    m_PieLegends:ResetInstances();

    -- legend, and where each slice ends (clockwise from 12 o'clock)
    local bounds, acc = {}, 0;
    for i, slice in ipairs( PIE_SLICES ) do
        local share = total > 0 and values[ i ] / total or 0;
        if share > 0 then
            acc = acc + share;
            table.insert( bounds, { upto = acc, color = slice.color,
                tip = string.format( "%s: %.1f [ICON_GOLD] per turn (%.1f%%)  (estimated split)",
                                     slice.name, values[ i ], share * 100 ) } );
        end
        local item = m_PieLegends:GetInstance();
        item.Root:SetOffsetVal( 0, (i - 1) * 15 );
        Paint( item.Swatch, slice.color );
        item.Text:SetText( string.format( "%s %d (%.0f%%)", slice.name, math.floor( values[ i ] + 0.5 ), share * 100 ) );
    end

    local r = PIE_SIZE / 2;
    local function SliceAt( dx, dy )
        if #bounds == 0 then return PIE_EMPTY; end
        local a = (math.atan2( dx, -dy ) / (2 * math.pi)) % 1;
        for _, b in ipairs( bounds ) do
            if a <= b.upto then return b; end
        end
        return bounds[ #bounds ];
    end

    for row = 0, PIE_SIZE - PIE_STRIP, PIE_STRIP do
        local dy = row + PIE_STRIP / 2 - r;
        local half = math.floor( math.sqrt( r * r - dy * dy ) + 0.5 );
        local start, current = -half, nil;
        for dx = -half, half - 1 do
            local slice = SliceAt( dx + 0.5, dy );
            if current and slice ~= current then
                AddStrip( r + start, row, dx - start, current );
                start = dx;
            end
            current = slice;
        end
        if current then AddStrip( r + start, row, half - start, current ); end
    end

    Controls.UpkeepTotal:SetText( "Total military: " .. math.floor( total + 0.5 ) .. " [ICON_GOLD]" );
end

function UpdateScreen()
    local pPlayer = Players[ Game.GetActivePlayer() ];
    UpdateSupply( pPlayer );
    BuildUnitGrid( pPlayer );
    UpdateUpkeepPie( pPlayer );
    UpdateUpgradeButton( pPlayer );
    UpdateAutoButton();
end

-------------------------------------------------------------------------------
-- Refresh while open. Hidden screen = these handlers return immediately.
-------------------------------------------------------------------------------
local function MarkDirty()
    if ContextPtr:IsHidden() or m_bClosing then return; end
    m_bDirty = true;
    ContextPtr:SetUpdate( OnUpdate );
end
Events.SerialEventUnitInfoDirty.Add( MarkDirty );
Events.SerialEventUnitDestroyed.Add( MarkDirty );
Events.ActivePlayerTurnStart.Add( MarkDirty );
Events.ActivePlayerTurnEnd.Add( MarkDirty );

-------------------------------------------------------------------------------
-------------------------------------------------------------------------------
function ShowHideHandler( bIsHide, bInitState )
    if bInitState then return; end

    if not bIsHide then
        CivIconHookup( Game.GetActivePlayer(), 64, Controls.Icon, Controls.CivIconBG, Controls.CivIconShadow, false, true );
        UpdateScreen();
        Controls.ScrollPanel:SetScrollValue( 0 );
        m_Fade = 0; m_Slide = 0;
        ApplyAnimation();
        StartAnimation( 1 );
        UI.incTurnTimerSemaphore();
        Events.SerialEventGameMessagePopupShown( m_PopupInfo );
    else
        m_bClosing = false;
        m_bDirty   = false;
        CancelManualUpgrades();                 -- hidden by any other route
        ContextPtr:ClearUpdate();
        m_Fade = 1; m_Slide = 1;
        ApplyAnimation();
        UI.decTurnTimerSemaphore();
        Events.SerialEventGameMessagePopupProcessed.CallImmediate( ButtonPopupTypes.BUTTONPOPUP_MILITARY_OVERVIEW, 0 );
    end
end
ContextPtr:SetShowHideHandler( ShowHideHandler );

----------------------------------------------------------------
-- 'Active' (local human) player has changed
----------------------------------------------------------------
Events.GameplaySetActivePlayer.Add( OnCloseImmediate );