-- TopCities_Functions
-- Author: FramedArchitecture
-- DateCreated: 8/1/2014
--------------------------------------------------------------------
include("Serializer.lua")
--------------------------------------------------------------------
MapModData.g_Properties	= MapModData.g_Properties or {}
g_Properties			= MapModData.g_Properties;
--------------------------------------------------------------------
bDisablePrint		= false
g_MaxEntries		= 10;	--the number of entries reported in UI
g_MaxScore			= 10;	--the highest score possible in any discretionary category
g_IsGnK				= ContentManager.IsActive("0E3751A1-F840-4e1b-9706-519BF484E59D", ContentType.GAMEPLAY);
g_IsBNW				= ContentManager.IsActive("6DA07636-4123-4018-B643-6575B4EC336B", ContentType.GAMEPLAY);
g_IsPlagueMod		= GameInfo.Yields["YIELD_HEALTH"] and true or false 
--------------------------------------------------------------------
local insert		= table.insert
local remove		= table.remove
local sort			= table.sort
local smaller		= math.min
local maxEntries	= g_MaxEntries
local maxScore		= g_MaxScore
local bExpansion	= g_IsGnK or g_IsBNW
local bScience		= not Game.IsOption(GameOptionTypes.GAMEOPTION_NO_SCIENCE);
local bCulture		= not Game.IsOption(GameOptionTypes.GAMEOPTION_NO_POLICIES);
local bFaith		= not Game.IsOption(GameOptionTypes.GAMEOPTION_NO_RELIGION);
local bHappy		= not Game.IsOption(GameOptionTypes.GAMEOPTION_NO_HAPPINESS);
local bHealth		= g_IsBNW and g_IsPlagueMod;
local wonderKey		= bExpansion and "HOLYCITY" or "WONDERS"
local saveData		= Modding.OpenSaveData();
local print			= bDisablePrint and function() end or print
--------------------------------------------------------------------
--------------------------------------------------------------------
-- Score category getters. Each takes (city, name) and returns a number.
-- Every getter is called exactly ONCE per city per category (see
-- GetCitiesByScore), instead of twice per sort comparison.
--------------------------------------------------------------------
local GetHolyCityCount = function(x) return (bExpansion and x:IsHolyCityAnyReligion()) and 2 or 0 end
local GetWonderCount = function(x) return x:GetNumWorldWonders() + GetHolyCityCount(x) end
local GetPopulation = function(x) return x:GetRealPopulation() end
local GetCulture = function(x) return x:GetJONSCulturePerTurn() end
local GetHappiness = function(x) return not x:IsResistance() and x:GetLocalHappiness() or 0 end
local GetFaith = function(x) return x:GetFaithPerTurn() end
local GetTourism = function(x) return x:GetBaseTourism() end
local function YieldGetter(yieldKey)
	return function(x) return x:GetYieldRateTimes100(YieldTypes[yieldKey]) end
end
local GetProduction = YieldGetter("YIELD_PRODUCTION")
local GetGold = YieldGetter("YIELD_GOLD")
local GetScience = YieldGetter("YIELD_SCIENCE")

-- Health used to be found by scanning the whole health list for every call
-- (O(cities) per lookup, inside a sort comparator = very slow). Build a
-- name -> health map once per scoring pass instead. First match wins, same
-- as the old linear scan.
local function BuildHealthLookup()
	local lookup = {}
	local t = g_Properties.gCityHealthList
	if t then
		for i = 1, #t do
			local v = t[i]
			if v and v.city then
				local name = v.city:GetName()
				if lookup[name] == nil then
					lookup[name] = v.health
				end
			end
		end
	end
	return lookup
end

-- Fixed, ordered category list (pairs() order is not guaranteed).
local function GetScoreOptions(healthLookup)
	return {
		{ key = wonderKey,	func = GetWonderCount,	run = true },
		{ key = "POP",		func = GetPopulation,	run = true },
		{ key = "PROD",		func = GetProduction,	run = true },
		{ key = "GOLD",		func = GetGold,			run = true },
		{ key = "SCIENCE",	func = GetScience,		run = bScience },
		{ key = "CULTURE",	func = GetCulture,		run = bCulture },
		{ key = "HAPPY",	func = GetHappiness,	run = (bExpansion and bHappy) },
		{ key = "FAITH",	func = GetFaith,		run = (bExpansion and bFaith) },
		{ key = "TOURISM",	func = GetTourism,		run = (g_IsBNW and bCulture) },
		{ key = "HEALTH",	run = bHealth, func = function(x, name) return healthLookup[name] or 0 end },
	}
end
--------------------------------------------------------------------
-- Score one category. Values are read once per city and cached, only
-- cities with a value > 0 are sorted, and the sort compares plain numbers.
local function ScoreCategory(entries, n, key, func)
	local ranked, vals, count = {}, {}, 0
	for i = 1, n do
		local e = entries[i]
		local v = func(e.city, e.name)
		if v and v > 0 then
			count = count + 1
			ranked[count] = e
			vals[e] = v
		end
	end

	sort(ranked, function(a, b) return vals[a] > vals[b] end)

	local score = maxScore
	local p_value = 0
	for i = 1, count do
		if score <= 0 then break end
		local entry = ranked[i]
		local c_value = vals[entry]
		if i > 1 and c_value < p_value then
			score = score - 1
		end
		p_value = c_value
		entry.details[key] = score
		entry.score = entry.score + score
	end
end
--------------------------------------------------------------------
function GetCitiesByScore()
	local sortList = {}
	local n = 0

	for i = 0, GameDefines.MAX_MAJOR_CIVS - 1, 1 do
		local player = Players[i]
		if player and player:IsAlive() then
			for city in player:Cities() do
				n = n + 1
				-- name/owner/id are cached for the final tie-break sort
				sortList[n] = { city=city, score=0, details={}, name=city:GetName(), owner=i, id=city:GetID() };
			end
		end
	end

	if n > 0 then
		local options = GetScoreOptions(bHealth and BuildHealthLookup() or {})
		for _, opt in ipairs(options) do
			if opt.run then
				ScoreCategory(sortList, n, opt.key, opt.func)
			end
		end

		-- Fully deterministic ordering: identical on every machine in multiplayer
		sort(sortList, function(x, y)
			if x.score ~= y.score then return x.score > y.score end
			if x.name ~= y.name then return x.name < y.name end
			if x.owner ~= y.owner then return x.owner < y.owner end
			return x.id < y.id
		end)
	end

	return sortList
end
--------------------------------------------------------------------
function DoGreatestCityWinner(eraID)
	local cities = GetCitiesByScore();
	if #cities == 0 then return end	-- no living cities, nothing to crown
	local bestScore = cities[1].score
	if bestScore > 0 then
		local winners = 0
		for _,v in ipairs(cities) do
			if v.score == bestScore then
			    winners = winners + 1
			else
				break;
			end
        end

		-- Deterministic tie-break (was math.random, which differs per client and
		-- can desync multiplayer). The list is already in a fixed order, and
		-- era + game turn are identical for every player.
		local pick = ((eraID * 31 + Game.GetGameTurn()) % winners) + 1
		local city = cities[pick].city
		local x, y = city:GetX(), city:GetY()
		local t = GetHallOfFameCities()
		
		if city:IsHasBuilding(GameInfoTypes.BUILDING_TC_TRIUMPHARCH) then
			local bonus = 0
			for _,v in ipairs(t) do
				if (v.x == x) and (v.y == y) then
					bonus = bonus + 2
				end
			end
			print("DoGreatestCityWinner bonus", bonus)
			city:SetBuildingYieldChange(GameInfoTypes.BUILDINGCLASS_TC_TRIUMPHARCH, GameInfoTypes.YIELD_GOLD, bonus)
		end

		insert(t, {era=eraID, civ=city:GetCivilizationType(), name=city:GetNameKey(), pop=city:GetRealPopulation(), score=bestScore, x=x, y=y})
		sort(t, function(x, y) return x.era > y.era end)
		SaveHallOfFameCities(t)

		--Notification
		local strEra = GameInfo.Eras[eraID].Description
		local popupInfo = {Data1 = 500,Type = ButtonPopupTypes.BUTTONPOPUP_TEXT}
		if city:GetOwner() == Game.GetActivePlayer() then
			popupInfo.Text = Locale.ConvertTextKey("TXT_KEY_TC_HOF_POPUP_WINNER", city:GetName(), strEra)
		else
			local civName = GameInfo.Civilizations[city:GetCivilizationType()].Adjective
			popupInfo.Text = Locale.ConvertTextKey("TXT_KEY_TC_HOF_POPUP_LOSER", civName, city:GetName(), strEra)
		end
		
		local text
		if city:GetOwner() == Game.GetActivePlayer() then
			text = Locale.ConvertTextKey("TXT_KEY_TC_HOF_POPUP_WINNER", city:GetName(), strEra)
		else
			local civName = GameInfo.Civilizations[city:GetCivilizationType()].Adjective
			text = Locale.ConvertTextKey("TXT_KEY_TC_HOF_POPUP_LOSER", civName, city:GetName(), strEra)
		end
		LuaEvents.TC_ShowGreatestCityPopup(text)

	end
end
--------------------------------------------------------------------
function IsCurrentGreatestCity(city)
	local t = GetHallOfFameCities()
	if #t > 0 then
		local x, y = city:GetX(), city:GetY()
		return (t[1].x == x) and (t[1].y == y)
	end
	return false;
end
--------------------------------------------------------------------
function IsEverGreatestCity(city)
	local t = GetHallOfFameCities()
	if #t > 0 then
		local x, y = city:GetX(), city:GetY()
		for _,v in ipairs(t) do
			if (v.x == x) and (v.y == y) then
				return true;
			end
		end
	end
	return false;
end
--------------------------------------------------------------------
function TableReduce(t, n)
	local r = {}
	for i = 1, n do
		insert(r,t[i])
	end
	return r
end
--------------------------------------------------------------------
function CommaFormat(n)
	local left,num,right = string.match(n,'^([^%d]*%d)(%d*)(.-)$')
	return left..(num:reverse():gsub('(%d%d%d)','%1,'):reverse())..right
end
--------------------------------------------------------------------
function SaveHallOfFameCities(t)
	SetPersistentTable("g_HoFCities", t);
end
--------------------------------------------------------------------
function GetHallOfFameCities()
	return GetPersistentTable("g_HoFCities");
end
--------------------------------------------------------------------
function SetCurrentEra(eraType)
	SetPersistentProperty("CurrentTopCitiesEra", eraType);
end
--------------------------------------------------------------------
function GetCurrentEra()
	return GetPersistentProperty("CurrentTopCitiesEra")
end
--------------------------------------------------------------------
function GetPersistentTable(name)
	if (g_Properties[name] == nil) then
		local code = saveData.GetValue(name);
		if code then
			g_Properties[name] = loadstring(code)();
		else
			g_Properties[name] = {}
		end
	end
	return g_Properties[name];
end
--------------------------------------------------------------------
function SetPersistentTable(name, t)
    saveData.SetValue(name, serialize(t))
	g_Properties[name] = t;
end
--------------------------------------------------------------------
function GetPersistentProperty(name)
	if (g_Properties[name] == nil) then
		g_Properties[name] = saveData.GetValue(name);
	end
	return g_Properties[name];
end
--------------------------------------------------------------------
function SetPersistentProperty(name, value)
	saveData.SetValue(name, value);
	g_Properties[name] = value;
end
--------------------------------------------------------------------