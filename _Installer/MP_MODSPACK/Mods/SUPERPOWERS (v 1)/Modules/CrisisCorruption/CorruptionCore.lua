-- CorruptionCore.lua  (gameplay; runs identically on every client)
-- Stateless: corruption is recomputed from game state and the hidden buildings are forced to the
-- desired value. No saved data, no randomness, no pairs() iteration, no local-player queries.
-- Only major civs are ever touched; city-states and barbarians are rejected by ID before any query.

include("CorruptionLib")
local C = CorruptionLib

local YIELD_BITS = { 1, 2, 4, 8, 16, 32 }   -- binary encoding of the % yield penalty (max 63)
local HAPPY_BITS = { 1, 2, 4 }              -- binary encoding of the happiness penalty (max 7)
local yieldIDs, happyIDs = {}, {}
local enabled = true

for i, bit in ipairs(YIELD_BITS) do
	yieldIDs[i] = GameInfoTypes["BUILDING_CORRUPTION_YIELD_" .. bit]
	if yieldIDs[i] == nil then enabled = false end
end
for i, bit in ipairs(HAPPY_BITS) do
	happyIDs[i] = GameInfoTypes["BUILDING_CORRUPTION_HAPPY_" .. bit]
	if happyIDs[i] == nil then enabled = false end
end
if not enabled then
	print("Corruption: dummy buildings missing from the database - script disabled.")
end

-- Sets of tech/building IDs that can change corruption. Used only as key lookups (never iterated),
-- so events for irrelevant techs/buildings are ignored without any work.
local relevantTech, relevantBuilding = {}, {}
for i, e in ipairs(C.REDUCTION_TECHS) do
	local id = GameInfoTypes[e.Type]
	if id == nil then print("Corruption: unknown tech in config: " .. e.Type)
	else relevantTech[id] = true end
end
for i, e in ipairs(C.REDUCTION_BUILDINGS) do
	local id = GameInfoTypes[e.Type]
	if id == nil then print("Corruption: unknown building in config: " .. e.Type)
	else relevantBuilding[id] = true end
end

local MAX_MAJOR = C.MAX_MAJOR

local function BitIsSet(value, bit)
	return (math.floor(value / bit) % 2) == 1
end

local function Apply(city, buildingID, want)
	if city:GetNumRealBuilding(buildingID) ~= want then
		city:SetNumRealBuilding(buildingID, want)
	end
end

-- Happiness is empire-wide, so it lives on exactly one city: the capital, else the lowest city ID.
local function FindHostCityID(player)
	local capital = player:GetCapitalCity()
	if capital ~= nil then return capital:GetID() end
	local lowest = nil
	for city in player:Cities() do
		local id = city:GetID()
		if lowest == nil or id < lowest then lowest = id end
	end
	return lowest
end

-- strip = also clean up majors whose class (human/AI) is disabled. Only used at turn start.
local function SyncPlayer(playerID, strip)
	if not enabled then return end
	if not C.IsMajorSlot(playerID) then return end   -- minors/barbarians: rejected before any query
	local player = Players[playerID]
	if player == nil then return end

	local yieldPenalty, happyPenalty = 0, 0
	if C.IsAffected(player) then
		local corruption = C.GetCorruptionForPlayer(player)
		yieldPenalty = C.GetYieldPenalty(corruption)
		happyPenalty = C.GetHappinessPenalty(corruption)
	elseif not strip then
		return
	end

	-- Decode the bit patterns once per player rather than once per city.
	local wantYield, wantHappy = {}, {}
	for i, bit in ipairs(YIELD_BITS) do wantYield[i] = BitIsSet(yieldPenalty, bit) and 1 or 0 end
	for i, bit in ipairs(HAPPY_BITS) do wantHappy[i] = BitIsSet(happyPenalty, bit) and 1 or 0 end

	local hostID = (happyPenalty > 0) and FindHostCityID(player) or nil

	for city in player:Cities() do
		for i = 1, #YIELD_BITS do
			Apply(city, yieldIDs[i], wantYield[i])
		end
		local isHost = (hostID ~= nil and city:GetID() == hostID)
		for i = 1, #HAPPY_BITS do
			Apply(city, happyIDs[i], isHost and wantHappy[i] or 0)
		end
	end
end

-- Safety net: every major re-syncs at the start of its own turn. Catches anything events miss
-- (razed/destroyed cities, sold or lost buildings, wonder ownership changes, etc.).
local function OnPlayerDoTurn(playerID)
	SyncPlayer(playerID, C.STRIP_UNAFFECTED)
end

-- Immediate updates (best effort; the per-turn sync fixes anything these miss).
local function OnCityFounded(playerID, x, y)
	SyncPlayer(playerID, false)
end

local function OnCityCaptured(oldOwnerID, isCapital, x, y, newOwnerID)
	SyncPlayer(oldOwnerID, false)
	SyncPlayer(newOwnerID, false)
end

local function OnCityConstructed(playerID, cityID, buildingID)
	if not relevantBuilding[buildingID] then return end   -- also prevents reacting to our dummies
	SyncPlayer(playerID, false)
end

local function OnTechResearched(teamID, techID, change)
	if teamID >= MAX_MAJOR then return end      -- minor/barbarian teams
	if not relevantTech[techID] then return end
	for i = 0, MAX_MAJOR - 1 do
		local p = Players[i]
		if p ~= nil and p:GetTeam() == teamID then SyncPlayer(i, false) end
	end
end

local function TryHook(eventName, fn)
	local ok, ev = pcall(function() return GameEvents[eventName] end)
	if ok and ev ~= nil and ev.Add ~= nil then
		ev.Add(fn)
	else
		print("Corruption: event not available: " .. eventName)
	end
end

TryHook("PlayerDoTurn", OnPlayerDoTurn)
TryHook("PlayerCityFounded", OnCityFounded)
TryHook("CityCaptureComplete", OnCityCaptured)
TryHook("CityConstructed", OnCityConstructed)
TryHook("TeamTechResearched", OnTechResearched)