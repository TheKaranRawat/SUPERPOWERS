-- NewBuildingEffects.lua
-- Gameplay half: GameEvents.CityConstructed (runs identically on every client -> must be deterministic).
-- UI half: local-only notification filter (never touches game state).
--
-- DETERMINISM RULES FOLLOWED IN THE GAMEPLAY HALF:
--   * No math.random / os.time / os.clock / UI state / Game.GetActivePlayer().
--   * Only synced game state is read (player/city/building data, game speed).
--   * Iteration is over Player:Cities() (engine-ordered) or ipairs() arrays, never pairs() over
--     data whose order affects the outcome.

local DEBUG = false
local function dprint(...)
	if DEBUG then print(...) end
end

local TAG = "[NewBuildingEffects] "

--------------------------------------------------------------
-- Helpers (all IDs resolved once at load time)
--------------------------------------------------------------
local function ResolveList(names)
	local ids = {}
	for _, name in ipairs(names) do
		local id = GameInfoTypes[name]
		if id ~= nil then
			ids[#ids + 1] = id
		else
			print(TAG .. "WARNING: unknown type " .. tostring(name))
		end
	end
	return ids
end

local function ClearBuildings(city, ids)
	if city == nil then return end
	for i = 1, #ids do
		local id = ids[i]
		if city:GetNumRealBuilding(id) > 0 then
			city:SetNumRealBuilding(id, 0)
		end
	end
end

-- Game speed amounts are keyed by GAMESPEED_* type name and converted to DB ids at load time,
-- so this no longer depends on the row order of the GameSpeeds table.
local function MakeSpeedTable(byName, default)
	local t = { byId = {}, default = default }
	for name, amount in pairs(byName) do -- order irrelevant: each key maps to its own id
		local id = GameInfoTypes[name]
		if id ~= nil then
			t.byId[id] = amount
		else
			print(TAG .. "WARNING: unknown game speed " .. tostring(name))
		end
	end
	return t
end

local function GiveSpeedScaledGold(player, speedTable)
	local amount = speedTable.byId[Game.GetGameSpeedType()] or speedTable.default
	player:ChangeGold(amount)
	dprint("Gold granted: " .. tostring(amount))
end

--------------------------------------------------------------
-- Cached IDs
--------------------------------------------------------------
local PALACE_ID           = GameInfoTypes["BUILDING_PALACE"]
local NEW_PALACE_ID       = GameInfoTypes["BUILDING_NEW_PALACE"]
local MILITARY_ACADEMY_ID = GameInfoTypes["BUILDING_MILITARY_ACADEMY"]
local CAPITAL_LOCATOR_ID  = GameInfoTypes["BUILDING_CAPITAL_LOCATOR"]

-- Removed from the OLD capital when the palace moves
local OLD_CAPITAL_CLEAR = ResolveList({
	"BUILDING_ELECTRICITY_BONUS",
	"BUILDING_ELECTRICITY_PENALTY",
	"BUILDING_MANPOWER_BONUS",
	"BUILDING_CONSUMER_BONUS",
	"BUILDING_CONSUMER_PENALTY_WARNING",
	"BUILDING_CONSUMER_PENALTY",
	"BUILDING_TB_ART_OF_WAR",
	"BUILDING_HAPPINESS_TOURISMBOOST",
	"BUILDING_TRADE_TO_SCIENCE",
	"BUILDING_RATIONALISM_HAPPINESS",
	"BUILDING_CAPITAL_LOCATOR",
})

-- Removed from the NEW capital (replaced by the palace)
local NEW_CAPITAL_CLEAR = ResolveList({
	"BUILDING_CITY_HALL_LV1",
	"BUILDING_CITY_HALL_LV2",
	"BUILDING_CITY_HALL_LV3",
	"BUILDING_CITY_HALL_LV4",
	"BUILDING_CITY_HALL_LV5",
	"BUILDING_PUPPET_GOVERNEMENT",
	"BUILDING_PUPPET_GOVERNEMENT_FULL",
	"BUILDING_CONSTABLE",
	"BUILDING_SHERIFF_OFFICE",
	"BUILDING_POLICE_STATION",
	"BUILDING_PROCURATORATE",
	"BUILDING_NEW_PALACE", -- the trigger building itself
})

local BURJ_GOLD = MakeSpeedTable({
	GAMESPEED_MARATHON = 99999,
	GAMESPEED_EPIC     = 66666,
	GAMESPEED_STANDARD = 44444,
	GAMESPEED_QUICK    = 22222,
}, 44444)

local MUSIC_SCHOOL_GOLD = MakeSpeedTable({
	GAMESPEED_MARATHON = 1000,
	GAMESPEED_EPIC     = 750,
	GAMESPEED_STANDARD = 500,
	GAMESPEED_QUICK    = 300,
}, 500)

--------------------------------------------------------------
-- Handlers: handler(player, city)
--------------------------------------------------------------
local Handlers = {}

local function Register(typeName, fn)
	local id = GameInfoTypes[typeName]
	if id == nil then
		print(TAG .. "WARNING: cannot register, unknown type " .. tostring(typeName))
		return
	end
	Handlers[id] = fn
end

-- AI bonus: free Military Academy with Market / Bazaar
local function AIBonus(player, city)
	if player:IsHuman() or MILITARY_ACADEMY_ID == nil then return end
	if not city:IsHasBuilding(MILITARY_ACADEMY_ID) then
		city:SetNumRealBuilding(MILITARY_ACADEMY_ID, 1)
		dprint("AI Free Military Academy!")
	end
end
Register("BUILDING_MARKET", AIBonus)
Register("BUILDING_BAZAAR", AIBonus)

-- One-time gold
Register("BUILDING_BURJ_TOWER", function(player)
	GiveSpeedScaledGold(player, BURJ_GOLD)
end)

Register("BUILDING_AUSTRIA_MUSIC_SCHOOL", function(player)
	GiveSpeedScaledGold(player, MUSIC_SCHOOL_GOLD)
end)

-- One-time population
Register("BUILDING_MEGACITY_PYRAMID", function(player, city)
	city:ChangePopulation(30, true)
end)

-- Move capital (human players only)
Register("BUILDING_NEW_PALACE", function(player, newCity)
	-- The trigger building is always consumed, even when the move is not allowed or
	-- not possible, so it never lingers in the city.
	local function ConsumeTrigger()
		if NEW_PALACE_ID ~= nil and newCity:GetNumRealBuilding(NEW_PALACE_ID) > 0 then
			newCity:SetNumRealBuilding(NEW_PALACE_ID, 0)
		end
	end

	if not player:IsHuman() or PALACE_ID == nil then
		ConsumeTrigger()
		return
	end

	-- Already the capital: just consume the trigger building
	if newCity:IsHasBuilding(PALACE_ID) then
		ConsumeTrigger()
		return
	end

	local newCityID = newCity:GetID()
	local oldCapitalFound = false

	-- Single pass: strip the palace + capital-only buildings from the old capital, and make
	-- sure no other city keeps a stale capital locator.
	for city in player:Cities() do
		if city:GetID() ~= newCityID then
			if not oldCapitalFound and city:IsHasBuilding(PALACE_ID) then
				oldCapitalFound = true
				dprint("Old Capital Found!")
				city:SetNumRealBuilding(PALACE_ID, 0)
				ClearBuildings(city, OLD_CAPITAL_CLEAR)
			elseif CAPITAL_LOCATOR_ID ~= nil and city:GetNumRealBuilding(CAPITAL_LOCATOR_ID) > 0 then
				city:SetNumRealBuilding(CAPITAL_LOCATOR_ID, 0)
			end
		end
	end

	-- Clear first, then place the palace/locator on the new capital
	ClearBuildings(newCity, NEW_CAPITAL_CLEAR)
	newCity:SetNumRealBuilding(PALACE_ID, 1)
	if CAPITAL_LOCATOR_ID ~= nil then
		newCity:SetNumRealBuilding(CAPITAL_LOCATOR_ID, 1)
	end
	dprint("Capital Moved!")
end)

--------------------------------------------------------------
-- Event entry point
--------------------------------------------------------------
local function OnCityConstructed(iPlayer, iCity, iBuilding, bGold, bFaith)
	local handler = Handlers[iBuilding]
	if handler == nil then return end -- fast exit for the 99% of buildings we don't care about

	local player = Players[iPlayer]
	if player == nil or player:IsBarbarian() or player:IsMinorCiv() then return end
	if not player:IsAlive() or player:GetNumCities() <= 0 then return end

	local city = player:GetCityByID(iCity)
	if city == nil then return end

	-- pcall so a bug in one handler can never break other mods' listeners.
	-- An error is deterministic (same on every client), so this cannot cause a desync.
	local ok, err = pcall(handler, player, city)
	if not ok then
		print(TAG .. "ERROR in handler for building " .. tostring(iBuilding) .. ": " .. tostring(err))
	end
end

if GameEvents ~= nil and GameEvents.CityConstructed ~= nil then
	GameEvents.CityConstructed.Add(OnCityConstructed)
else
	print(TAG .. "WARNING: GameEvents.CityConstructed unavailable in this context")
end

--------------------------------------------------------------
-- UI-only part: purely local, removes a notification for this client.
-- Never touches game state, so it cannot desync multiplayer.
--------------------------------------------------------------
local FILTER_KEYWORD = "OVER_RESOURCE"

local function TextMatches(text)
	-- plain find (4th arg true) = no Lua pattern surprises
	return type(text) == "string" and string.find(text, FILTER_KEYWORD, 1, true) ~= nil
end

local function OnNotificationAdded(notificationId, notificationType, toolTip, summary, gameValue, extraGameData, playerID)
	-- Only touch notifications for the local player
	if playerID ~= nil and playerID ~= Game.GetActivePlayer() then return end

	if TextMatches(summary) or TextMatches(toolTip) then
		local ok, err = pcall(UI.RemoveNotification, notificationId)
		if not ok then
			print(TAG .. "WARNING: could not remove notification: " .. tostring(err))
		end
	end
end

if Events ~= nil and Events.NotificationAdded ~= nil and UI ~= nil and UI.RemoveNotification ~= nil then
	Events.NotificationAdded.Add(OnNotificationAdded)
end

print("New Building Effects Check Pass!")