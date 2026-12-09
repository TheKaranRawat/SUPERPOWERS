-- Policy_FreeBuildingClass
-- Author: Machiavelli
-- DateCreated: 5/23/2012 6:10:34 PM
-- Revised: hardened for crashes / multiplayer determinism / performance
--------------------------------------------------------------
-------------
-- Purpose: -
-------------
-- This lua supports the new Policy_FreeBuildingClass* tables
--
------------
-- Design: -
------------
-- Buildings are added when:
-- Whenever a new policy is adopted every city gets all policy buildings.
-- When a new city is founded or captured, it gets all policy buildings.
-- There is special code for handling capital only buildings,
--
-- Buildings are removed when:
-- Each turn at the start of the turn all buildings which are granted by
-- blocked policies and do not have IsRemovedWhenPolicyBlocked == false
-- are removed.
--
-------------------
-- How to expand: -
-------------------
-- If you want to support new xml tables (such as adding a building in
-- coastal cities) you will need to touch three spots:
--
-- 1) g_TableNames: add the new table name (data is cached once, lazily).
-- 2) "Add new Policy_FreeBuilding tables here" in AddPolicyBuildingsToCity.
-- 3) "Remove new Policy_FreeBuilding tables here" in
--    RemoveAllBlockedPolicyBuildings.
--
------------------------------
-- Multiplayer / determinism: -
------------------------------
-- * No random numbers, no os/time calls, no pairs()/next() iteration over
--   hash tables. All iteration is over DB rows (fixed order) or arrays.
-- * Caches are rebuilt from the (identical on every client) database, never
--   from mutable game state, so a reload / rejoin cannot desync.
-- * No Lua state is kept that depends on game history.
--
------------------------------
-- Known bugs / limitations: -
------------------------------
-- 1) Switching back and forth between mutually exclusive policy branches
-- without adopting a new policy will not enable the newly unblocked policy
-- buildings. Set CONFIG.RESTORE_UNBLOCKED_EACH_TURN = true to re-grant them
-- at the start of each turn (side effect: a free building the player sold
-- will come back).
--
-- 2) A capital-only building left in a captured former capital stays there.
--------------------------------------------------------------

--------------------
-- Configuration
--------------------
local CONFIG = {
	-- true  = AI players (and city-state captures) are processed like humans.
	-- false = old "SP" behaviour: capture handling and blocked-building
	--         removal are skipped for non-human players.
	PROCESS_AI = false,

	-- See known limitation 1 above.
	RESTORE_UNBLOCKED_EACH_TURN = false,
};

local g_TableNames = {
	Normal      = "Policy_FreeBuildingClass",
	CityStates  = "Policy_FreeBuildingClassCityStates",
	Capital     = "Policy_FreeBuildingClassCapital",
};

--------------------
-- Cached database data (built once, lazily)
--------------------
local g_Data = nil;

local function HasColumn(tableName, columnName)
	for column in DB.Query("PRAGMA table_info(" .. tableName .. ")") do
		if column.name == columnName then return true end
	end
	return false;
end

local function ReadPolicyTable(tableName)
	local list = {};
	local ok, err = pcall(function()
		local tbl = GameInfo[tableName];
		if tbl == nil then return end

		-- Check once per table, so a missing column is never accessed
		local hasFlag = HasColumn(tableName, "IsRemovedWhenPolicyBlocked");

		for row in tbl() do
			local policyID = GameInfoTypes[row.PolicyType];
			if policyID ~= nil and GameInfo.BuildingClasses[row.BuildingClassType] ~= nil then
				-- Default: remove the building when its policy is blocked
				local removeWhenBlocked = true;
				if hasFlag then
					local value = row.IsRemovedWhenPolicyBlocked;
					removeWhenBlocked = (value ~= false and value ~= 0);
				end

				list[#list + 1] = {
					PolicyID = policyID,
					BuildingClass = row.BuildingClassType,
					RemoveWhenBlocked = removeWhenBlocked,
				};
			end
		end
	end);
	if not ok then
		print("[PolicyFreeBuilding] Could not read " .. tostring(tableName) .. ": " .. tostring(err));
	end
	return list;
end

local function GetData()
	if g_Data ~= nil then return g_Data end

	local data = {
		Normal = ReadPolicyTable(g_TableNames.Normal),
		CityStates = ReadPolicyTable(g_TableNames.CityStates),
		Capital = ReadPolicyTable(g_TableNames.Capital),
		Overrides = {},      -- [civTypeID][buildingClass] = buildingType (first row wins)
		BuildingTypes = {},  -- [civTypeID][buildingClass] = buildingType string, or false
	};

	local ok, err = pcall(function()
		for row in GameInfo.Civilization_BuildingClassOverrides() do
			local civID = GameInfoTypes[row.CivilizationType];
			if civID ~= nil then
				local civOverrides = data.Overrides[civID];
				if civOverrides == nil then
					civOverrides = {};
					data.Overrides[civID] = civOverrides;
				end
				if civOverrides[row.BuildingClassType] == nil then
					civOverrides[row.BuildingClassType] = row.BuildingType;
				end
			end
		end
	end);
	if not ok then
		print("[PolicyFreeBuilding] Could not read building overrides: " .. tostring(err));
	end

	g_Data = data;
	return g_Data;
end

--------------------
-- Private helper functions
--------------------

-- Returns the building type string for this class/civ, or nil if none exists
function GetBuildingTypeFromClass(buildingClass, civilizationTypeID)
	if buildingClass == nil or civilizationTypeID == nil then return nil end
	local data = GetData();

	local civCache = data.BuildingTypes[civilizationTypeID];
	if civCache == nil then
		civCache = {};
		data.BuildingTypes[civilizationTypeID] = civCache;
	end

	local cached = civCache[buildingClass];
	if cached ~= nil then
		if cached == false then return nil end
		return cached;
	end

	local buildingType = nil;
	local civOverrides = data.Overrides[civilizationTypeID];
	if civOverrides ~= nil then
		buildingType = civOverrides[buildingClass];
	end
	if buildingType == nil then
		local classInfo = GameInfo.BuildingClasses[buildingClass];
		if classInfo ~= nil then
			buildingType = classInfo.DefaultBuilding;
		end
	end

	if buildingType ~= nil and GameInfoTypes[buildingType] == nil then
		buildingType = nil;
	end

	civCache[buildingClass] = buildingType or false;
	return buildingType;
end

local function GetBuildingID(buildingClass, civilizationTypeID)
	local buildingType = GetBuildingTypeFromClass(buildingClass, civilizationTypeID);
	if buildingType == nil then return nil end
	return GameInfoTypes[buildingType];
end

-- Real players that can own policies
local function IsValidPolicyPlayer(player)
	if player == nil then return false end
	if player:IsBarbarian() or player:IsMinorCiv() then return false end
	return true;
end

-- Valid player, and allowed by the AI switch
local function ShouldProcessPlayer(player)
	if not IsValidPolicyPlayer(player) then return false end
	if not player:IsAlive() then return false end
	if not CONFIG.PROCESS_AI and not player:IsHuman() then return false end
	return true;
end

local function GiveBuilding(city, buildingTypeID)
	if buildingTypeID ~= nil and city:GetNumRealBuilding(buildingTypeID) < 1 then
		city:SetNumRealBuilding(buildingTypeID, 1);
	end
end

local function RemoveBuilding(city, buildingTypeID, playerID)
	if buildingTypeID == nil or not city:IsHasBuilding(buildingTypeID) then return end

	-- Remove any specialists from the building (bounded so it can never loop forever)
	local numSpecialists = city:GetNumSpecialistsInBuilding(buildingTypeID);
	for i = 1, numSpecialists do
		if city:GetNumSpecialistsInBuilding(buildingTypeID) <= 0 then break end
		city:DoTask(TaskTypes.TASK_REMOVE_SPECIALIST, 1, buildingTypeID, playerID);
	end

	city:SetNumRealBuilding(buildingTypeID, 0);
end

-- Building IDs of entries whose policy is adopted and blocked (and removable)
local function CollectBlockedIDs(player, civID, entries)
	local ids = {};
	for i = 1, #entries do
		local e = entries[i];
		if e.RemoveWhenBlocked and player:HasPolicy(e.PolicyID) and player:IsPolicyBlocked(e.PolicyID) then
			local id = GetBuildingID(e.BuildingClass, civID);
			if id ~= nil then ids[#ids + 1] = id end
		end
	end
	return ids;
end

--------------------
-- functions that add buildings
--------------------
function AddPolicyBuildingsToCity(playerID, cityID)
	local player = Players[playerID];
	if not IsValidPolicyPlayer(player) then return end
	local city = player:GetCityByID(cityID);
	if city == nil then return end

	local data = GetData();
	local civID = player:GetCivilizationType();

	------------------------------------------------
	-- Add buildings for Policy_FreeBuildingClass --
	------------------------------------------------
	for i = 1, #data.Normal do
		local e = data.Normal[i];
		if player:HasPolicy(e.PolicyID) and not player:IsPolicyBlocked(e.PolicyID) then
			GiveBuilding(city, GetBuildingID(e.BuildingClass, civID));
		end
	end

	----------------------------------------------------------
	-- Add buildings for Policy_FreeBuildingClassCityStates --
	----------------------------------------------------------
	local originalOwnerID = city:GetOriginalOwner();
	local originalOwner = nil;
	if originalOwnerID ~= nil and originalOwnerID >= 0 then
		originalOwner = Players[originalOwnerID];
	end
	if originalOwner ~= nil and originalOwner:IsMinorCiv() then
		for i = 1, #data.CityStates do
			local e = data.CityStates[i];
			if player:HasPolicy(e.PolicyID) and not player:IsPolicyBlocked(e.PolicyID) then
				GiveBuilding(city, GetBuildingID(e.BuildingClass, civID));
			end
		end
	end

	---------------------------------------------
	-- Add new Policy_FreeBuilding tables here --
	---------------------------------------------
end

function AddPolicyBuildingsToCapital(playerID)
	local player = Players[playerID];
	if not IsValidPolicyPlayer(player) then return end
	local capital = player:GetCapitalCity();
	if capital == nil then return end

	local data = GetData();
	local civID = player:GetCivilizationType();

	for i = 1, #data.Capital do
		local e = data.Capital[i];
		if player:HasPolicy(e.PolicyID) and not player:IsPolicyBlocked(e.PolicyID) then
			GiveBuilding(capital, GetBuildingID(e.BuildingClass, civID));
		end
	end
end

--------------------
-- functions that call the building adders
--------------------
function PolicyBuildingOnCityFound(playerID, iX, iY)
	local plot = Map.GetPlot(iX, iY);
	if plot == nil then return end
	local city = plot:GetPlotCity();
	if city == nil then return end
	AddPolicyBuildingsToCity(playerID, city:GetID());
end

function PolicyBuildingOnCityCapture(oldPlayerID, bCapital, iX, iY, newPlayerID, conquest, conquest2)
	local oldPlayer = Players[oldPlayerID];
	local newPlayer = Players[newPlayerID];
	if oldPlayer == nil or newPlayer == nil then return end

	-- If the old player just lost their capital, they will need to have their capital-only policy buildings replaced
	if bCapital and ShouldProcessPlayer(oldPlayer) then
		AddPolicyBuildingsToCapital(oldPlayerID);
	end

	if not ShouldProcessPlayer(newPlayer) then return end

	local plot = Map.GetPlot(iX, iY);
	if plot == nil then return end
	local city = plot:GetPlotCity();
	if city == nil then return end -- city was razed / destroyed

	-- If the new player just recovered their capital, they will need to have their capital-only policy buildings moved
	local newCapital = newPlayer:GetCapitalCity();
	if newCapital ~= nil and newCapital:GetID() == city:GetID() then
		local data = GetData();
		local civID = newPlayer:GetCivilizationType();

		-- Capital-only buildings (policy adopted, blocked or not) that must leave the non-capital cities
		local ids = {};
		for i = 1, #data.Capital do
			local e = data.Capital[i];
			if newPlayer:HasPolicy(e.PolicyID) then
				local id = GetBuildingID(e.BuildingClass, civID);
				if id ~= nil then ids[#ids + 1] = id end
			end
		end

		if #ids > 0 then
			local capitalID = newCapital:GetID();
			for cityToRemove in newPlayer:Cities() do
				if cityToRemove:GetID() ~= capitalID then
					for i = 1, #ids do
						RemoveBuilding(cityToRemove, ids[i], newPlayerID);
					end
				end
			end
		end

		-- Add back the capital-only policy buildings
		AddPolicyBuildingsToCapital(newPlayerID);
	end

	-- Add the new player's policy buildings to the city they just captured
	AddPolicyBuildingsToCity(newPlayerID, city:GetID());
end

function PolicyBuildingOnAdoptPolicy(playerID, policyTypeID)
	local player = Players[playerID];
	if not IsValidPolicyPlayer(player) then return end

	AddPolicyBuildingsToCapital(playerID);

	for city in player:Cities() do
		AddPolicyBuildingsToCity(playerID, city:GetID());
	end
end

--------------------
-- functions for removing buildings
--------------------
function RemoveAllBlockedPolicyBuildings(playerID)
	local player = Players[playerID];
	if not ShouldProcessPlayer(player) then return end

	local data = GetData();
	local civID = player:GetCivilizationType();

	-- Work out once per player (not once per city) which buildings must go
	local capitalIDs = CollectBlockedIDs(player, civID, data.Capital);
	local normalIDs = CollectBlockedIDs(player, civID, data.Normal);
	local cityStateIDs = CollectBlockedIDs(player, civID, data.CityStates);

	--------------------------------------------------------
	-- Remove any blocked Policy_FreeBuildingClassCapital --
	--------------------------------------------------------
	if #capitalIDs > 0 then
		local capital = player:GetCapitalCity();
		if capital ~= nil then
			for i = 1, #capitalIDs do
				RemoveBuilding(capital, capitalIDs[i], playerID);
			end
		end
	end

	if #normalIDs > 0 or #cityStateIDs > 0 then
		for city in player:Cities() do
			-------------------------------------------------
			-- Remove any blocked Policy_FreeBuildingClass --
			-------------------------------------------------
			for i = 1, #normalIDs do
				RemoveBuilding(city, normalIDs[i], playerID);
			end

			-----------------------------------------------------------
			-- Remove any blocked Policy_FreeBuildingClassCityStates --
			-----------------------------------------------------------
			if #cityStateIDs > 0 then
				local originalOwnerID = city:GetOriginalOwner();
				local originalOwner = nil;
				if originalOwnerID ~= nil and originalOwnerID >= 0 then
					originalOwner = Players[originalOwnerID];
				end
				if originalOwner ~= nil and originalOwner:IsMinorCiv() then
					for i = 1, #cityStateIDs do
						RemoveBuilding(city, cityStateIDs[i], playerID);
					end
				end
			end

			------------------------------------------------
			-- Remove new Policy_FreeBuilding tables here --
			------------------------------------------------
		end
	end

	-- Optional: re-grant buildings of policies that have become unblocked
	if CONFIG.RESTORE_UNBLOCKED_EACH_TURN then
		PolicyBuildingOnAdoptPolicy(playerID, nil);
	end
end

--------------------
-- Event registration (each handler is isolated so one error can't cascade)
--------------------
local function Guard(name, fn)
	return function(...)
		local ok, err = pcall(fn, ...);
		if not ok then
			print("[PolicyFreeBuilding] Error in " .. name .. ": " .. tostring(err));
		end
	end
end

GameEvents.PlayerCityFounded.Add(Guard("PolicyBuildingOnCityFound", PolicyBuildingOnCityFound));
GameEvents.CityCaptureComplete.Add(Guard("PolicyBuildingOnCityCapture", PolicyBuildingOnCityCapture));
GameEvents.PlayerAdoptPolicy.Add(Guard("PolicyBuildingOnAdoptPolicy", PolicyBuildingOnAdoptPolicy));
GameEvents.PlayerAdoptPolicyBranch.Add(Guard("PolicyBuildingOnAdoptPolicyBranch", PolicyBuildingOnAdoptPolicy));
GameEvents.PlayerDoTurn.Add(Guard("RemoveAllBlockedPolicyBuildings", RemoveAllBlockedPolicyBuildings));