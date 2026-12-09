-- TopCities_Functions
-- Author: FramedArchitecture
-- DateCreated: 8/1/2014
-- Revision: hardened (deterministic scoring, safe save/load, snapshot entries)
--------------------------------------------------------------------
include("Serializer.lua")
--------------------------------------------------------------------
MapModData.g_Properties	= MapModData.g_Properties or {}
g_Properties			= MapModData.g_Properties;
--------------------------------------------------------------------
bDisablePrint		= false
g_MaxEntries		= 10;	--the number of entries reported in UI
g_MaxScore			= 10;	--the highest score possible in any discretionary category

local function SafeIsActive(guid)
	local ok, result = pcall(function() return ContentManager.IsActive(guid, ContentType.GAMEPLAY) end)
	return (ok and result) and true or false
end
local function OptionEnabled(optionName)
	-- true when the "NO_xxx" game option is NOT set. Defaults to true if the query fails.
	local ok, result = pcall(function() return not Game.IsOption(GameOptionTypes[optionName]) end)
	if ok then return result and true or false end
	return true
end

g_IsGnK				= SafeIsActive("0E3751A1-F840-4e1b-9706-519BF484E59D");
g_IsBNW				= SafeIsActive("6DA07636-4123-4018-B643-6575B4EC336B");
g_IsPlagueMod		= GameInfo.Yields["YIELD_HEALTH"] and true or false 
--------------------------------------------------------------------
local insert		= table.insert
local remove		= table.remove
local sort			= table.sort
local min			= math.min
local maxScore		= g_MaxScore
local bExpansion	= g_IsGnK or g_IsBNW
local bScience		= OptionEnabled("GAMEOPTION_NO_SCIENCE");
local bCulture		= OptionEnabled("GAMEOPTION_NO_POLICIES");
local bFaith		= OptionEnabled("GAMEOPTION_NO_RELIGION");
local bHappy		= OptionEnabled("GAMEOPTION_NO_HAPPINESS");
local bHealth		= g_IsBNW and g_IsPlagueMod;
local wonderKey		= bExpansion and "HOLYCITY" or "WONDERS"
local print			= bDisablePrint and function() end or print

local HOF_KEY		= "g_HoFCities"
local ERA_KEY		= "CurrentTopCitiesEra"

local saveData
do
	local ok, result = pcall(Modding.OpenSaveData)
	if ok then saveData = result else print("TopCities: could not open save data: " .. tostring(result)) end
end
--------------------------------------------------------------------
-- Value getters (take a city object, return a number)
--------------------------------------------------------------------
local healthLookup = {}		-- "x,y" -> health, rebuilt on every scoring pass

local function GetHolyCityCount(x) return (bExpansion and x:IsHolyCityAnyReligion()) and 2 or 0 end
local function GetWonderCount(x) return x:GetNumWorldWonders() + GetHolyCityCount(x) end
local function GetPopulation(x) return x:GetRealPopulation() end
local function YieldGetter(yieldID) return function(x) return x:GetYieldRateTimes100(yieldID) end end
local function GetCulture(x) return x:GetJONSCulturePerTurn() end
local function GetHappiness(x) return not x:IsResistance() and x:GetLocalHappiness() or 0 end
local function GetFaith(x) return x:GetFaithPerTurn() end
local function GetTourism(x) return x:GetBaseTourism() end
local function GetHealth(x) return healthLookup[x:GetX() .. "," .. x:GetY()] or 0 end

local function BuildHealthLookup()
	local lookup = {}
	local t = g_Properties.gCityHealthList
	if type(t) == "table" then
		for i = 1, #t do
			local v = t[i]
			if type(v) == "table" and v.city then
				local ok, x, y = pcall(function() return v.city:GetX(), v.city:GetY() end)
				if ok and x and y then
					local key = x .. "," .. y
					if lookup[key] == nil then lookup[key] = v.health end
				end
			end
		end
	end
	return lookup
end

-- Fixed, ordered list so every client evaluates categories in the same order
local SCORE_OPTIONS = {
	{ key = wonderKey,	func = GetWonderCount,								run = true },
	{ key = "POP",		func = GetPopulation,								run = true },
	{ key = "PROD",		func = YieldGetter(YieldTypes.YIELD_PRODUCTION),	run = true },
	{ key = "GOLD",		func = YieldGetter(YieldTypes.YIELD_GOLD),			run = true },
	{ key = "SCIENCE",	func = YieldGetter(YieldTypes.YIELD_SCIENCE),		run = bScience },
	{ key = "CULTURE",	func = GetCulture,									run = bCulture },
	{ key = "HAPPY",	func = GetHappiness,								run = (bExpansion and bHappy) },
	{ key = "FAITH",	func = GetFaith,									run = (bExpansion and bFaith) },
	{ key = "TOURISM",	func = GetTourism,									run = (g_IsBNW and bCulture) },
	{ key = "HEALTH",	func = GetHealth,									run = bHealth },
}

local function SafeValue(func, city)
	local ok, v = pcall(func, city)
	if ok and type(v) == "number" then return v end
	return 0
end
--------------------------------------------------------------------
-- Plain-data snapshot of a city so the UI never holds on to city objects
-- (which can become invalid if the city is razed/captured while a popup is open)
--------------------------------------------------------------------
local function SnapshotCity(city, ownerID)
	local ok, entry = pcall(function()
		return {
			city		= city,
			owner		= ownerID,
			id			= city:GetID(),
			x			= city:GetX(),
			y			= city:GetY(),
			name		= city:GetName(),
			nameKey		= city:GetNameKey(),
			civ			= city:GetCivilizationType(),
			pop			= city:GetRealPopulation(),
			razing		= city:IsRazing() and true or false,
			resistance	= city:IsResistance() and true or false,
			puppet		= city:IsPuppet() and true or false,
			capital		= city:IsCapital() and true or false,
			holy		= (bExpansion and city:IsHolyCityAnyReligion()) and true or false,
			score		= 0,
			details		= {},
		}
	end)
	if ok then return entry end
	return nil
end

-- Strict total ordering (owner, id) used as the final tie-breaker everywhere
local function TieBreak(a, b)
	if a.owner ~= b.owner then return a.owner < b.owner end
	return a.id < b.id
end

local function ScoreCategory(list, n, opt)
	-- evaluate each city ONCE, then sort the cached numbers
	local values = {}
	local order = {}
	for i = 1, n do
		local entry = list[i]
		values[entry] = SafeValue(opt.func, entry.city)
		order[i] = entry
	end

	sort(order, function(a, b)
		local va, vb = values[a], values[b]
		if va ~= vb then return va > vb end
		return TieBreak(a, b)
	end)

	local score = maxScore
	local prev = nil
	for i = 1, n do
		local entry = order[i]
		local v = values[entry]
		if v <= 0 then break end
		if prev and v < prev then score = score - 1 end
		if score <= 0 then break end
		prev = v
		entry.details[opt.key] = score
		entry.score = entry.score + score
	end
end
--------------------------------------------------------------------
function GetCitiesByScore()
	local sortList = {}
	
	for i = 0, GameDefines.MAX_MAJOR_CIVS - 1, 1 do
		local player = Players[i]
		if player and player:IsAlive() then
			for city in player:Cities() do
				local entry = SnapshotCity(city, i)
				if entry then insert(sortList, entry) end
			end
		end
	end
	
	local n = #sortList
	if n > 0 then 
		healthLookup = bHealth and BuildHealthLookup() or {}

		for _, opt in ipairs(SCORE_OPTIONS) do
			if opt.run then
				ScoreCategory(sortList, n, opt)
			end
		end
		healthLookup = {}
		
		sort(sortList, function(x, y)
			if x.score ~= y.score then return x.score > y.score end
			if x.name ~= y.name then return x.name < y.name end
			return TieBreak(x, y)
		end)
	end

	return sortList
end
--------------------------------------------------------------------
local function SortHallOfFame(t)
	local idx = {}
	for i, v in ipairs(t) do idx[v] = i end
	sort(t, function(a, b)
		if a.era ~= b.era then return a.era > b.era end
		return idx[a] < idx[b]
	end)
end
--------------------------------------------------------------------
function DoGreatestCityWinner(eraID)
	local cities = GetCitiesByScore();
	local first = cities[1]
	if not first or first.score <= 0 then return end

	local bestScore = first.score
	local winners = 0
	for _,v in ipairs(cities) do
		if v.score == bestScore then
			winners = winners + 1
		else
			break;
		end
	end

	-- Deterministic "random" pick among tied cities: same result on every client.
	-- (math.random is NOT synchronised between clients.)
	local pick = 1
	if winners > 1 then
		local turn = Game.GetGameTurn() or 0
		pick = ((turn * 31 + (eraID or 0) * 17) % winners) + 1
	end

	local winner = cities[pick]
	local x, y = winner.x, winner.y
	local t = GetHallOfFameCities()

	insert(t, {era=eraID, civ=winner.civ, name=(winner.nameKey or winner.name), pop=winner.pop, score=bestScore, x=x, y=y})
	SortHallOfFame(t)
	SaveHallOfFameCities(t)

	--Notification (text keys must be localised before being passed as parameters)
	local eraInfo = GameInfo.Eras[eraID]
	local strEra = eraInfo and Locale.ConvertTextKey(eraInfo.Description) or ""
	local text
	if winner.owner == Game.GetActivePlayer() then
		text = Locale.ConvertTextKey("TXT_KEY_TC_HOF_POPUP_WINNER", winner.name, strEra)
	else
		local civInfo = GameInfo.Civilizations[winner.civ]
		local civName = civInfo and Locale.ConvertTextKey(civInfo.Adjective) or ""
		text = Locale.ConvertTextKey("TXT_KEY_TC_HOF_POPUP_LOSER", civName, winner.name, strEra)
	end
	local ok, err = pcall(LuaEvents.TC_ShowGreatestCityPopup, text)
	if not ok then print("TopCities: popup event failed: " .. tostring(err)) end
end
--------------------------------------------------------------------
function IsCurrentGreatestCityAt(x, y)
	local t = GetHallOfFameCities()
	local top = t[1]
	if top then
		return (top.x == x) and (top.y == y)
	end
	return false;
end
--------------------------------------------------------------------
function IsCurrentGreatestCity(city)
	local ok, result = pcall(function() return IsCurrentGreatestCityAt(city:GetX(), city:GetY()) end)
	return ok and result or false
end
--------------------------------------------------------------------
function IsEverGreatestCityAt(x, y)
	local t = GetHallOfFameCities()
	for _,v in ipairs(t) do
		if (v.x == x) and (v.y == y) then
			return true;
		end
	end
	return false;
end
--------------------------------------------------------------------
function IsEverGreatestCity(city)
	local ok, result = pcall(function() return IsEverGreatestCityAt(city:GetX(), city:GetY()) end)
	return ok and result or false
end
--------------------------------------------------------------------
function TableReduce(t, n)
	local r = {}
	n = min(n or #t, #t)
	for i = 1, n do
		insert(r, t[i])
	end
	return r
end
--------------------------------------------------------------------
function CommaFormat(n)
	local s = tostring(n or 0)
	local left, num, right = string.match(s, '^([^%d]*%d)(%d*)(.-)$')
	if not left then return s end
	return left..(num:reverse():gsub('(%d%d%d)','%1,'):reverse())..right
end
--------------------------------------------------------------------
-- Persistence
--------------------------------------------------------------------
-- MapModData lives for the whole application session, NOT just one game, so the
-- cache must be cleared when a new game/save is loaded (called from TopCities_Main).
function ResetTopCitiesCache()
	g_Properties[HOF_KEY] = nil
	g_Properties[ERA_KEY] = nil
end
--------------------------------------------------------------------
local function SafeLoadTable(code)
	if type(code) ~= "string" or code == "" then return nil end
	local fn = loadstring(code, "=TopCitiesSave")
	if not fn then return nil end
	if setfenv then pcall(setfenv, fn, {}) end	-- saved chunk needs no globals
	local ok, result = pcall(fn)
	if ok and type(result) == "table" then return result end
	return nil
end
--------------------------------------------------------------------
function GetPersistentTable(name)
	local cached = g_Properties[name]
	if type(cached) ~= "table" then
		local t = nil
		if saveData then
			local ok, code = pcall(saveData.GetValue, name)
			if ok and code then
				t = SafeLoadTable(code)
				if not t then print("TopCities: saved data '" .. tostring(name) .. "' is unreadable, starting empty") end
			end
		end
		cached = t or {}
		g_Properties[name] = cached
	end
	return cached
end
--------------------------------------------------------------------
function SetPersistentTable(name, t)
	g_Properties[name] = t;
	if not saveData then return false end
	if type(serialize) ~= "function" then return false end
	local ok, code = pcall(serialize, t)
	if not ok then
		print("TopCities: serialize failed: " .. tostring(code))
		return false
	end
	local ok2, err = pcall(saveData.SetValue, name, code)
	if not ok2 then
		print("TopCities: save failed: " .. tostring(err))
		return false
	end
	return true
end
--------------------------------------------------------------------
function GetPersistentProperty(name)
	if (g_Properties[name] == nil) and saveData then
		local ok, value = pcall(saveData.GetValue, name)
		if ok then g_Properties[name] = value end
	end
	return g_Properties[name]
end
--------------------------------------------------------------------
function SetPersistentProperty(name, value)
	g_Properties[name] = value;
	if saveData then
		local ok, err = pcall(saveData.SetValue, name, value)
		if not ok then print("TopCities: save failed: " .. tostring(err)) end
	end
end
--------------------------------------------------------------------
local g_Sanitized = setmetatable({}, { __mode = "k" })

function SaveHallOfFameCities(t)
	return SetPersistentTable(HOF_KEY, t);
end
--------------------------------------------------------------------
function GetHallOfFameCities()
	local t = GetPersistentTable(HOF_KEY)
	if not g_Sanitized[t] then
		g_Sanitized[t] = true
		for i = #t, 1, -1 do	-- drop corrupt entries so the UI can't crash on them
			local v = t[i]
			if type(v) ~= "table" or type(v.era) ~= "number" or type(v.x) ~= "number" or type(v.y) ~= "number" then
				remove(t, i)
			end
		end
	end
	return t
end
--------------------------------------------------------------------
function SetCurrentEra(eraType)
	SetPersistentProperty(ERA_KEY, eraType);
end
--------------------------------------------------------------------
function GetCurrentEra()
	return GetPersistentProperty(ERA_KEY)
end
--------------------------------------------------------------------