-------------------------------------------------
-- Plot Help Text
-------------------------------------------------

include( "PlotMouseoverInclude" );

-- Position of the distance label relative to the mouse cursor (pixels).
-- Increase X to move it further right, decrease Y to move it higher.
DIST_OFFSET_X = 55;
DIST_OFFSET_Y = -15;

-- Returns the city-level icon for a given distance from the capital.
-- WorldSizeLength is assumed to be the map's grid width; change it here if your
-- mod defines it differently (e.g. the larger of width and height).
function GetDistanceIcon( iDist )
	local WorldSizeLength = Map.GetGridSize();   -- first return value = width

	local DistanceLV1 = 7;

	local DistanceLV2 = WorldSizeLength / 8;
	if DistanceLV2 > 18 then
		DistanceLV2 = 18;
	elseif DistanceLV2 < 14 then
		DistanceLV2 = 14;
	end

	local DistanceLV3 = WorldSizeLength / 5;
	if DistanceLV3 > 30 then
		DistanceLV3 = 30;
	elseif DistanceLV3 < 26 then
		DistanceLV3 = 26;
	end

	local DistanceLV4 = WorldSizeLength / 3;
	if DistanceLV4 > 44 then
		DistanceLV4 = 44;
	elseif DistanceLV4 < 36 then
		DistanceLV4 = 36;
	end

	if iDist <= DistanceLV1 then
		return "[ICON_CITYBANNER_CITY_LV1]";
	elseif iDist < DistanceLV2 then
		return "[ICON_CITYBANNER_CITY_LV2]";
	elseif iDist < DistanceLV3 then
		return "[ICON_CITYBANNER_CITY_LV3]";
	elseif iDist < DistanceLV4 then
		return "[ICON_CITYBANNER_CITY_LV4]";
	else
		return "[ICON_CITYBANNER_CITY_LV5]";
	end
end

-- Returns the distance (in tiles) from the given plot to the nearest known city,
-- or nil if there is none.
-- To count only your own cities, loop over just Game.GetActivePlayer() instead of all players.
function GetNearestCityDistance( plot )
	local iActiveTeam = Game.GetActiveTeam();
	local iNearest = nil;

	for iPlayer = 0, GameDefines.MAX_CIV_PLAYERS - 1 do
		local pPlayer = Players[iPlayer];
		if (pPlayer ~= nil and pPlayer:IsAlive()) then
			for pCity in pPlayer:Cities() do
				local cityPlot = pCity:Plot();
				if (cityPlot ~= nil and cityPlot:IsRevealed(iActiveTeam, false)) then
					local d = Map.PlotDistance(pCity:GetX(), pCity:GetY(), plot:GetX(), plot:GetY());
					if (iNearest == nil or d < iNearest) then
						iNearest = d;
					end
				end
			end
		end
	end

	return iNearest;
end

-- "1 tile" / "4 tiles"
function TileString( n )
	if (n == 1) then
		return "1 tile";
	end
	return tostring(n) .. " tiles";
end

function OnMouseOverHex( hexX, hexY )
	local TextString = "";
	local bShowDist = false;

	local plot = Map.GetPlot( hexX, hexY );

	local iActiveTeam = Game.GetActiveTeam();

	local bIsDebug = Game.IsDebugMode();

	if (plot and plot:IsRevealed(iActiveTeam, bIsDebug)) then

		local strQuest = GetCivStateQuestString(plot, true);
		if (strQuest ~= "") then
			TextString = TextString .. strQuest;
			TextString = TextString .. "[NEWLINE]";
		end

		-- Resource
		local strResourceAndImprovement = GetResourceString(plot, false);
		if (strResourceAndImprovement == nil) then
			strResourceAndImprovement = "";
		end

		local strImprovement = GetImprovementString(plot);

		if (strResourceAndImprovement ~= "" and strImprovement ~= "") then
			strResourceAndImprovement = strResourceAndImprovement .. ", ";
		end

		-- Improvment, Route
		strResourceAndImprovement = strResourceAndImprovement .. strImprovement;
		if (strResourceAndImprovement ~= "") then

			TextString = TextString .. strResourceAndImprovement;
			TextString = TextString .. "[NEWLINE]";
		end

		-- Terrain, Feature, etc.
		local natureStr = GetNatureString(plot);
		if (natureStr ~= "") then
			TextString = TextString .. natureStr;
		end

		-- Yield (in advanced tooltip mode)
		local strYield = GetYieldString(plot);
		if (strYield ~= "") then
			TextString = TextString .. "[NEWLINE]" .. strYield;
		end

		-- International trade routes
		local strInternationalTradeRoutes = GetInternationalTradeRouteString(plot);
		--print("strStuff: " .. strInternationalTradeRoutes);
		if (strInternationalTradeRoutes ~= "") then
			TextString = TextString .. "[NEWLINE]" .. strInternationalTradeRoutes;
		end

		-- Distance from capital and nearest city, shown in a small label next to the cursor
		-- (only while a settler-type unit is selected)
		local pUnit = UI.GetHeadSelectedUnit();
		if (pUnit ~= nil and pUnit:IsFound()) then
			local pCapital = Players[Game.GetActivePlayer()]:GetCapitalCity();
			local iNearest = GetNearestCityDistance(plot);

			if (pCapital ~= nil or iNearest ~= nil) then
				local parts = {};
				local strIcon = "";

				if (pCapital ~= nil) then
					local iDist = Map.PlotDistance(pCapital:GetX(), pCapital:GetY(), plot:GetX(), plot:GetY());
					strIcon = GetDistanceIcon(iDist) .. " ";
					table.insert(parts, "Capital: " .. TileString(iDist));
				end

				if (iNearest ~= nil) then
					table.insert(parts, "Nearest City: " .. TileString(iNearest));
				end

				local strLabel = strIcon .. "[COLOR_YELLOW]" .. table.concat(parts, "   ") .. "[ENDCOLOR]";

				-- Floating label next to the cursor (protected so an error can't break the tooltip)
				local ok, err = pcall(function()
					local mouseX, mouseY = UIManager:GetMousePos();
					Controls.DistText:SetText( strLabel );
					Controls.DistBox:DoAutoSize();
					Controls.DistBox:SetOffsetVal( mouseX + DIST_OFFSET_X, mouseY + DIST_OFFSET_Y );
					Controls.DistBox:SetHide(false);
				end);
				if (ok) then
					bShowDist = true;
				else
					print("PlotHelpText distance label error: " .. tostring(err));
				end
			end
		end

		if (OptionsManager:IsDebugMode()) then
			-- X Y - in debug
			TextString = TextString .. "[NEWLINE]";
			TextString = TextString .. tostring(plot:GetX());
			TextString = TextString .. "x ";
			TextString = TextString .. tostring(plot:GetY());
			TextString = TextString .. "y    ";
			TextString = TextString .. tostring(hexX);
			TextString = TextString .. "i ";
			TextString = TextString .. tostring(hexY);
			TextString = TextString .. "j";
		end
	end

	if (not bShowDist and Controls.DistBox ~= nil) then
		Controls.DistBox:SetHide(true);
	end

	if (TextString ~= "") then
		Controls.TextBox:SetHide(false);
		Controls.Text:SetText( TextString );
		Controls.TextBox:DoAutoSize();
		Controls.TextBox:ReprocessAnchoring();
	else
		Controls.TextBox:SetHide(true);
	end

end
Events.SerialEventMouseOverHex.Add( OnMouseOverHex );