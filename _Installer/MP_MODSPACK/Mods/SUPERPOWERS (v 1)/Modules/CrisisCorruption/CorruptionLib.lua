-- CorruptionLib.lua
-- Shared by the gameplay script and your TopPanel.lua. Pure functions only: no state, no randomness.
-- Keep every config table as an ARRAY (ipairs) so iteration order is identical on all machines.

CorruptionLib = {}
local L = CorruptionLib

------------------------------------------------------------------
-- CONFIG
------------------------------------------------------------------
L.FREE_CITIES       = 3     -- cities that cause no corruption
L.PER_CITY          = 10     -- corruption per city beyond the free ones
L.STEP              = 5     -- corruption is rounded DOWN to multiples of this (min 1)
L.MAX               = 100   -- corruption ceiling (min 1)

L.MAX_YIELD_PENALTY = 50    -- % penalty to food/production/science at corruption = MAX (linear). Hard limit 63.
L.MAX_HAPPY_PENALTY = 5     -- happiness penalty at corruption = MAX (linear). Hard limit 7.

-- Who is affected. City-states and barbarians are NEVER affected or queried, whatever these say.
L.AFFECT_HUMANS     = true
L.AFFECT_AI         = false -- set true to also apply corruption to AI major civs

-- When a class above is switched OFF (e.g. loading an old save that had AI corruption), leftover
-- dummy buildings stay until stripped. Set true for one session to clean them up each turn;
-- leave false normally so unaffected players cost nothing.
L.STRIP_UNAFFECTED  = false

-- Corruption removed per tech owned.
L.REDUCTION_TECHS = {
	{ Type = "TECH_CIVIL_SERVICE", Amount = 10 },
	{ Type = "TECH_ECONOMICS",     Amount = 10 },
	{ Type = "TECH_COMPUTERS",     Amount = 10 },
	{ Type = "TECH_INTERNET",     Amount = 10 },
}

-- Corruption removed per building (Amount is POSITIVE = corruption removed).
--   PerCity = true : Amount for EVERY city that has it     PerCity = false : Amount once if ANY city has it
--   Cap (optional) : maximum total this entry can remove
L.REDUCTION_BUILDINGS = {
	-- { Type = "BUILDING_COURTHOUSE", Amount = 2, PerCity = true, Cap = 30 },
	{ Type = "BUILDING_KREMLIN",  Amount = 10, PerCity = false, Cap = 20 },
	{ Type = "BUILDING_PENTAGON", Amount = 10, PerCity = false, Cap = 20 },
}

L.MAX_REDUCTION = 100       -- cap on total reduction from all sources

------------------------------------------------------------------
-- PLAYER FILTERING
------------------------------------------------------------------

-- Major civ player IDs are exactly 0 .. MAX_MAJOR_CIVS-1. City-states and the barbarian player
-- have higher IDs, so this check rejects them without ever touching the Players[] table.
L.MAX_MAJOR = (GameDefines ~= nil and GameDefines.MAX_MAJOR_CIVS) or 22

function L.IsMajorSlot(playerID)
	return type(playerID) == "number" and playerID >= 0 and playerID < L.MAX_MAJOR
end

-- True if corruption applies to this player (alive major civ of an enabled class).
function L.IsAffected(player)
	if player == nil then return false end
	if not player:IsMajorCiv() then return false end     -- excludes minors and barbarians
	if not player:IsAlive() then return false end
	if player:IsHuman() then return L.AFFECT_HUMANS == true end
	return L.AFFECT_AI == true
end

------------------------------------------------------------------
-- FUNCTIONS
------------------------------------------------------------------

local function Clamp(v, lo, hi)
	if v < lo then return lo end
	if v > hi then return hi end
	return v
end

-- UI only: localized display name for a tech/building type, falling back to the raw type string.
local function NameOf(tableName, typeString)
	local ok, row = pcall(function() return GameInfo[tableName][typeString] end)
	if ok and row ~= nil and row.Description ~= nil then
		return Locale.ConvertTextKey(row.Description)
	end
	return typeString
end

-- Single source of truth for reductions. withNames=true also resolves display names (UI only:
-- Locale/GameInfo text is never touched by the gameplay script).
-- Returns total (capped), details (array), wasCapped.
function L.GetReductionDetails(player, withNames)
	local total = 0
	local details = {}
	local team = Teams[player:GetTeam()]

	for i, e in ipairs(L.REDUCTION_TECHS) do
		local id = GameInfoTypes[e.Type]
		if id ~= nil then
			local active = team:IsHasTech(id)
			local amount = active and e.Amount or 0
			total = total + amount
			if withNames then
				details[#details + 1] = {
					Kind = "TECH", Name = NameOf("Technologies", e.Type),
					Unit = e.Amount, Count = active and 1 or 0, Amount = amount, PerCity = false,
				}
			end
		end
	end

	for i, e in ipairs(L.REDUCTION_BUILDINGS) do
		local id = GameInfoTypes[e.Type]
		if id ~= nil then
			local count = 0
			for city in player:Cities() do
				if city:IsHasBuilding(id) then
					count = count + 1
					if not e.PerCity then break end
				end
			end
			local amount = count * e.Amount
			if e.Cap ~= nil and amount > e.Cap then amount = e.Cap end
			total = total + amount
			if withNames then
				details[#details + 1] = {
					Kind = "BUILDING", Name = NameOf("Buildings", e.Type),
					Unit = e.Amount, Count = count, Amount = amount, PerCity = e.PerCity, Cap = e.Cap,
				}
			end
		end
	end

	local capped = false
	if total > L.MAX_REDUCTION then total = L.MAX_REDUCTION; capped = true end
	return total, details, capped
end

function L.GetReduction(player)
	local total = L.GetReductionDetails(player, false)
	return total
end

-- Returns corruption (0..MAX, multiple of STEP), city count, total reduction, base (from cities).
function L.GetCorruptionForPlayer(player)
	local cities = player:GetNumCities()
	local base = (cities - L.FREE_CITIES) * L.PER_CITY
	if base < 0 then base = 0 end
	local reduction = L.GetReduction(player)

	local max = L.MAX
	if max < 1 then max = 1 end
	local step = L.STEP
	if step < 1 then step = 1 end

	local raw = Clamp(base - reduction, 0, max)
	return math.floor(raw / step) * step, cities, reduction, base
end

function L.GetYieldPenalty(corruption)
	local max = L.MAX
	if max < 1 then max = 1 end
	-- Round to nearest using a single division (integer inputs give identical results everywhere).
	local p = math.floor((corruption * L.MAX_YIELD_PENALTY * 2 + max) / (2 * max))
	return Clamp(p, 0, 63)
end

function L.GetHappinessPenalty(corruption)
	local max = L.MAX
	if max < 1 then max = 1 end
	local p = math.floor(corruption * L.MAX_HAPPY_PENALTY / max)
	return Clamp(p, 0, 7)
end

-- UI only. Builds the full hover tooltip: sources, reductions, current effects.
function L.BuildTooltip(player)
	local T = Locale.ConvertTextKey
	local corruption, cities, reduction, base = L.GetCorruptionForPlayer(player)
	local _, details, capped = L.GetReductionDetails(player, true)
	local lines = {}
	local function add(s) lines[#lines + 1] = s end
	local function head(key) add("[COLOR_YELLOW]" .. T(key) .. "[ENDCOLOR]") end

	add(T("TXT_KEY_CORRUPTION_TT_HEADER", corruption, L.MAX))
	add("")

	-- Sources
	head("TXT_KEY_CORRUPTION_TT_SOURCES")
	local counted = cities - L.FREE_CITIES
	if counted < 0 then counted = 0 end
	add("[ICON_BULLET] " .. T("TXT_KEY_CORRUPTION_TT_CITIES", cities, L.FREE_CITIES, counted, L.PER_CITY)
		.. " [COLOR_NEGATIVE_TEXT]+" .. base .. "[ENDCOLOR]")
	add("")

	-- Reductions (owned ones in green, not-yet-available ones listed so the player can plan)
	head("TXT_KEY_CORRUPTION_TT_REDUCTIONS")
	if #details == 0 then
		add("[ICON_BULLET] " .. T("TXT_KEY_CORRUPTION_TT_NONE"))
	end
	for i, d in ipairs(details) do
		if d.Count > 0 then
			local name = d.Name
			if d.PerCity then name = name .. " x" .. d.Count end
			local line = "[ICON_BULLET] " .. name .. ": [COLOR_POSITIVE_TEXT]-" .. d.Amount .. "[ENDCOLOR]"
			if d.Cap ~= nil and d.Amount >= d.Cap then line = line .. " " .. T("TXT_KEY_CORRUPTION_TT_MAXED") end
			add(line)
		else
			local per = d.PerCity and T("TXT_KEY_CORRUPTION_TT_PER_CITY") or ""
			add("[ICON_BULLET] " .. d.Name .. ": -" .. d.Unit .. per .. " (" .. T("TXT_KEY_CORRUPTION_TT_INACTIVE") .. ")")
		end
	end
	if reduction > 0 then
		local line = T("TXT_KEY_CORRUPTION_TT_TOTAL_REDUCTION", reduction)
		if capped then line = line .. " " .. T("TXT_KEY_CORRUPTION_TT_MAXED") end
		add(line)
	end
	add("")

	-- Effects at the current level
	head("TXT_KEY_CORRUPTION_TT_EFFECTS")
	local yp = L.GetYieldPenalty(corruption)
	local hp = L.GetHappinessPenalty(corruption)
	if yp == 0 and hp == 0 then
		add("[ICON_BULLET] " .. T("TXT_KEY_CORRUPTION_TT_NO_EFFECTS"))
	else
		add("[ICON_BULLET] [ICON_FOOD] [ICON_PRODUCTION] [ICON_RESEARCH] " .. T("TXT_KEY_CORRUPTION_TT_YIELDS")
			.. ": [COLOR_NEGATIVE_TEXT]-" .. yp .. "%[ENDCOLOR]")
		if hp > 0 then
			add("[ICON_BULLET] [ICON_HAPPINESS_1] " .. T("TXT_KEY_CORRUPTION_TT_HAPPINESS")
				.. ": [COLOR_NEGATIVE_TEXT]-" .. hp .. "[ENDCOLOR]")
		end
	end

	return table.concat(lines, "[NEWLINE]")
end