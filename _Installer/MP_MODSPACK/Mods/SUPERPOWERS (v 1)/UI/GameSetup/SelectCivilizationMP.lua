-------------------------------------------------
-- Select Civilization (Multiplayer Staging Room)
-- Based on the bc1 SelectCivilization (1.0.3.144 code).
-- Instead of writing to PreGame slot 0, it reports the choice
-- back to the StagingRoom, which applies it to the right slot.
-------------------------------------------------
CivilopediaControl = "/FrontEnd/MainMenu/Other/Civilopedia";-- MUST be before include( "PopulateUniques" ) to enable pedia callback
include( "PopulateUniques" ); local InitializePopulateUniques = InitializePopulateUniques; local PopulateUniquesForSelectCivilization = PopulateUniquesForSelectCivilization;

-- Slot index as used by StagingRoom (0 = local player, 1..N = slot instances)
local g_selectionIndex = nil;

-------------------------------------------------
-- Event processing
-------------------------------------------------
local function OnBack()
	UIManager:PopModal( ContextPtr );
end
Controls.BackButton:RegisterCallback( Mouse.eLClick, OnBack );

ContextPtr:SetInputHandler(
function( uiMsg, wParam, lParam )
	if uiMsg == KeyEvents.KeyDown and wParam == Keys.VK_ESCAPE then
		OnBack();
		return true;
	end
end );

-- Set by StagingRoom right before the popup is shown
LuaEvents.SelectCivilizationMPSetSlot.Add( function( selectionIndex )
	g_selectionIndex = selectionIndex;
end );

----------------------------------------------------------------
-- Civ picked: tell the StagingRoom (civID is -1 for Random), then close
----------------------------------------------------------------
local function CivilizationSelected( civID )
	if g_selectionIndex then
		LuaEvents.SelectCivilizationMPResult( g_selectionIndex, civID );
	end
	OnBack();
end

-------------------------------------------------
-- Main processing
-- The list is rebuilt on every show so DLC / mod changes are always reflected.
-------------------------------------------------
ContextPtr:SetShowHideHandler(
function( bIsHide )

	if not bIsHide then

		Controls.CivStack:DestroyAllChildren();
		InitializePopulateUniques();

		-- Start with random civ slot
		local civEntries = {{""}};

		-- Add playable civilizations
		for row in DB.Query([[ SELECT
					Civilizations.ID,
					Civilizations.Type,
					Civilizations.Description,
					Civilizations.ShortDescription,
					Civilizations.PortraitIndex,
					Civilizations.IconAtlas,
					Leaders.Type AS LeaderType,
					Leaders.Description as LeaderDescription,
					Leaders.PortraitIndex as LeaderPortraitIndex,
					Leaders.IconAtlas as LeaderIconAtlas
					FROM Civilizations, Leaders, Civilization_Leaders WHERE
					Civilizations.Type = Civilization_Leaders.CivilizationType AND
					Leaders.Type = Civilization_Leaders.LeaderheadType AND
					Civilizations.Playable = 1
		]]) do
			table.insert( civEntries, {Locale.Lookup(row.LeaderDescription), row} );
		end

		-- Sort civs by leader description
		table.sort( civEntries, function(a, b) return Locale.Compare(a[1], b[1]) == -1 end );

		-- Populate civ slots
		for i, civEntry in ipairs( civEntries ) do
			local civControls = {};
			ContextPtr:BuildInstanceForControl( "CivInstance", civControls, Controls.CivStack );
			PopulateUniquesForSelectCivilization( civControls, civEntry[2] );
			civControls.Button:RegisterCallback( Mouse.eLClick, CivilizationSelected );
		end

		Controls.CivStack:CalculateSize();
		Controls.CivStack:ReprocessAnchoring();
		Controls.CivPanel:CalculateInternalSize();
		Controls.CivPanel:SetScrollValue( 0 );
	end
end );
