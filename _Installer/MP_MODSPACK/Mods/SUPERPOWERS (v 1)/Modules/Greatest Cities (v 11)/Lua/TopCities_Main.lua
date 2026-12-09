-- Top_Cities_Main
-- Author: FramedArchitecture
-- DateCreated: 8/1/2014
-- Revision: hardened
--------------------------------------------------------------------
include("TopCities_Functions.lua")
--------------------------------------------------------------------
-- MapModData survives between games in one session; drop anything cached
-- from a previous game before we read this game's save data.
ResetTopCitiesCache()
--------------------------------------------------------------------
function OnTopCitiesEraChanged(eraID, playerID)
	if type(eraID) ~= "number" then return end
	local eraInfo = GameInfo.Eras[eraID]
	if not eraInfo then return end

	local stored = GetCurrentEra()
	local currentEraID = stored and GameInfoTypes[stored] or -1
	if type(currentEraID) ~= "number" then currentEraID = -1 end

	if currentEraID < eraID then
		-- Record the era FIRST so an error below can never cause a repeat award
		SetCurrentEra(eraInfo.Type)
		local ok, err = pcall(DoGreatestCityWinner, eraID)
		if not ok then print("TopCities: DoGreatestCityWinner failed: " .. tostring(err)) end
	end
end
Events.SerialEventEraChanged.Add( OnTopCitiesEraChanged );
--------------------------------------------------------------------
local function InitCurrentEra()
	local eraID = 0
	for i = 0, GameDefines.MAX_MAJOR_CIVS - 1, 1 do
		local player = Players[i]
		if player then
			local e = player:GetCurrentEra()
			if e and e > eraID then eraID = e end
		end
	end

	-- never move the stored era backwards (e.g. if the most advanced civ died)
	local stored = GetCurrentEra()
	local storedID = stored and GameInfoTypes[stored]
	if type(storedID) == "number" and storedID > eraID then eraID = storedID end

	local eraInfo = GameInfo.Eras[eraID]
	if eraInfo then SetCurrentEra(eraInfo.Type) end
end

local ok, err = pcall(InitCurrentEra)
if not ok then print("TopCities: init failed: " .. tostring(err)) end
--------------------------------------------------------------------
print("Top Cities Initialized...")