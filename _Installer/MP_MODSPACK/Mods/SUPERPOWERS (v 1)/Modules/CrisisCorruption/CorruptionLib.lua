-- CorruptionLib.lua
-- Shared by the gameplay script and your TopPanel.lua. Pure functions only: no state, no randomness.
-- Keep every config table as an ARRAY (ipairs) so iteration order is identical on all machines.

CorruptionLib = {}
local L = CorruptionLib

------------------------------------------------------------------
-- CONFIG
------------------------------------------------------------------
L.FREE_CITIES       = 4     -- fallback for map sizes not listed below (e.g. modded sizes)

-- Cities that cause no corruption, by map size.
L.FREE_CITIES_BY_MAP = {
	{ Type = "WORLDSIZE_DUEL",     Cities = 3 },
	{ Type = "WORLDSIZE_TINY",     Cities = 3 },
	{ Type = "WORLDSIZE_SMALL",    Cities = 3 },
	{ Type = "WORLDSIZE_STANDARD", Cities = 3 },
	{ Type = "WORLDSIZE_LARGE",    Cities = 4 },
	{ Type = "WORLDSIZE_HUGE",     Cities = 5 },
}

L.PER_CITY          = 10     -- corruption per city beyond the free ones
L.PER_PUPPET        = 5      -- same, for puppeted cities (integer >= 0). Free slots go to non-puppets first.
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
	{ Type = "TECH_ADMINISTRATION",     Amount = 10 },
	{ Type = "TECH_TELEGRAPH",     Amount = 10 },
	{ Type = "TECH_RADIO",     Amount = 10 },
	--{ Type = "TECH_COMPUTERS",     Amount = 10 },
	{ Type = "TECH_INTERNET",     Amount = 10 },
	{ Type = "TECH_ARTIFICIAL_INTELLIGENCE",     Amount = 10 },
}

-- Corruption removed per building (Amount is POSITIVE = corruption removed).
--   PerCity = true : Amount for EVERY city that has it     PerCity = false : Amount once if ANY city has it
--   Cap (optional) : maximum total this entry can remove
L.REDUCTION_BUILDINGS = {
	-- { Type = "BUILDING_COURTHOUSE", Amount = 2, PerCity = true, Cap = 30 },
	{ Type = "BUILDING_KREMLIN",  Amount = 10, PerCity = false, Cap = 20 },
	{ Type = "BUILDING_PENTAGON", Amount = 10, PerCity = false, Cap = 20 },
	{ Type = "BUILDING_BIG_BEN", Amount = 10, PerCity = false, Cap = 20 },
	{ Type = "BUILDING_COLOSSEUM", Amount = 10, PerCity = false, Cap = 20 },
	--{ Type = "BUILDING_PRORA_RESORT", Amount = 10, PerCity = false, Cap = 20 },
	--{ Type = "BUILDING_MOTHERLAND_CALLS", Amount = 10, PerCity = false, Cap = 20 },
	{ Type = "BUILDING_TOPKAPI", Amount = 10, PerCity = false, Cap = 20 },
}
L.MAX_REDUCTION = 100       -- cap on total reduction from all sources

-- Corruption removed per social policy adopted (Amount is POSITIVE = corruption removed).
-- Use the policy Type, not the branch. Branch openers/finishers are policies too if you want them.
L.REDUCTION_POLICIES = {
	{ Type = "POLICY_CITIZENSHIP", Amount = 10 },	--Empire- Indentured Labor
	-- { Type = "POLICY_BUREAUCRACY",    Amount = 5 },
}

-- Corruption ADDED per building (Amount is POSITIVE = corruption added). Same format as above.
-- This is added to the city-based corruption BEFORE reductions are subtracted, so techs,
-- buildings and civ bonuses can offset it.
--   PerCity = true : Amount for EVERY city that has it     PerCity = false : Amount once if ANY city has it
--   Cap (optional) : maximum total this entry can add
L.INCREASE_BUILDINGS = {
	-- { Type = "BUILDING_COURTHOUSE", Amount = 5, PerCity = true, Cap = 100 },
	-- { Type = "BUILDING_PALACE",     Amount = 5, PerCity = false },
}

L.MAX_INCREASE = 100        -- cap on total increase from all buildings

-- Corruption level (as % of L.MAX) at which cities revolt. Used for the tooltip warning only;
-- the revolt itself must be implemented in your gameplay script. Set to 0 to hide the warning.
L.REVOLT_THRESHOLD = 60

-- Per-civilization bonuses. Array of entries, so iteration order is identical on all machines.
-- Several entries may match one civ; they stack.
--   FlatReduction    : corruption removed, added after everything else (integer >= 0)
--   ReductionPercent : % extra on the reduction from techs and buildings (integer >= 0).
--                      50 means techs/buildings remove 1.5x as much.
--   FreeCities       : extra cities that cause no corruption (integer >= 0)
-- Any field can be left out. Unknown civ types (e.g. mod not loaded) are skipped.
L.CIV_BONUSES = {
	{ Type = "CIVILIZATION_ROME",    FreeCities = 1 },
	{ Type = "CIVILIZATION_RUSSIA",    FreeCities = 2 },
	{ Type = "CIVILIZATION_ENGLAND",   ReductionPercent = 25 },
	{ Type = "CIVILIZATION_OTTOMAN",   ReductionPercent = 20 },
	{ Type = "CIVILIZATION_AMERICA", FlatReduction = 10 },
	{ Type = "CIVILIZATION_MONGOL", FlatReduction = 30 },
}


------------------------------------------------------------------
-- CONFIG SAFETY: a typo (missing, text, negative or fractional value) falls back to a safe integer.
------------------------------------------------------------------
local function Int(v, default, lo)
	if type(v) ~= "number" or v ~= v or v >= 1000000 then return default end
	return math.max(lo or 0, math.floor(v))
end

L.FREE_CITIES       = Int(L.FREE_CITIES, 4)
L.PER_CITY          = Int(L.PER_CITY, 10)
L.PER_PUPPET        = Int(L.PER_PUPPET, 5)
L.STEP              = Int(L.STEP, 5, 1)
L.MAX               = Int(L.MAX, 100, 1)
L.MAX_YIELD_PENALTY = math.min(63, Int(L.MAX_YIELD_PENALTY, 50))
L.MAX_HAPPY_PENALTY = math.min(7, Int(L.MAX_HAPPY_PENALTY, 5))
L.MAX_REDUCTION     = Int(L.MAX_REDUCTION, 100)
L.MAX_INCREASE      = Int(L.MAX_INCREASE, 100)
L.REVOLT_THRESHOLD  = Int(L.REVOLT_THRESHOLD, 0)

for i, e in ipairs(L.FREE_CITIES_BY_MAP) do e.Cities = Int(e.Cities, L.FREE_CITIES) end
for _, list in ipairs({ L.REDUCTION_TECHS, L.REDUCTION_BUILDINGS, L.REDUCTION_POLICIES, L.INCREASE_BUILDINGS }) do
	for i, e in ipairs(list) do
		e.Type = tostring(e.Type)
		e.Amount = Int(e.Amount, 0)
		if e.Cap ~= nil then e.Cap = Int(e.Cap, 0) end
	end
end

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
	if player:IsMinorCiv() then return false end    -- city-states
	if player:IsBarbarian() then return false end   -- barbarians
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

-- Sums all bonuses for this player's civilization. Integers only, config-driven, no randomness.
-- Returns flat reduction, percent bonus, extra free cities.
function L.GetCivBonus(player)
	local flat, pct, free = 0, 0, 0
	if player == nil then return flat, pct, free end
	local civ = player:GetCivilizationType()
	for i, e in ipairs(L.CIV_BONUSES) do
		local id = GameInfoTypes[e.Type]
		if id ~= nil and id == civ then
			flat = flat + math.max(0, math.floor(e.FlatReduction or 0))
			pct  = pct  + math.max(0, math.floor(e.ReductionPercent or 0))
			free = free + math.max(0, math.floor(e.FreeCities or 0))
		end
	end
	return flat, pct, free
end

-- Free cities for the current map size, plus any civ bonus. Player is optional, so old calls still work.
-- The map size is the same on every machine.
function L.GetFreeCities(player)
	local result = L.FREE_CITIES
	local world = GameInfo.Worlds[Map.GetWorldSize()]
	if world ~= nil then
		for i, e in ipairs(L.FREE_CITIES_BY_MAP) do
			if e.Type == world.Type then result = e.Cities; break end
		end
	end
	if player ~= nil then
		local _, _, free = L.GetCivBonus(player)
		result = result + free
	end
	return result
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

	for i, e in ipairs(L.REDUCTION_POLICIES) do
		local id = GameInfoTypes[e.Type]
		if id ~= nil then
			local unit = math.max(0, math.floor(e.Amount or 0))
			local active = player:HasPolicy(id)
			local amount = active and unit or 0
			total = total + amount
			if withNames then
				details[#details + 1] = {
					Kind = "POLICY", Name = NameOf("Policies", e.Type),
					Unit = unit, Count = active and 1 or 0, Amount = amount, PerCity = false,
				}
			end
		end
	end

	-- Civ bonus: percent applies to tech/building/policy reduction only, then flat is added.
	local flat, pct = L.GetCivBonus(player)
	local pctAmount = 0
	if pct > 0 and total > 0 then
		pctAmount = math.floor(total * pct / 100)
	end
	total = total + pctAmount
	if withNames then
		if pctAmount > 0 then
			details[#details + 1] = {
				Kind = "CIV", Name = Locale.ConvertTextKey("TXT_KEY_CORRUPTION_TT_CIV_BONUS") .. " (+" .. pct .. "%)",
				Unit = pctAmount, Count = 1, Amount = pctAmount, PerCity = false,
			}
		end
		if flat > 0 then
			details[#details + 1] = {
				Kind = "CIV", Name = Locale.ConvertTextKey("TXT_KEY_CORRUPTION_TT_CIV_BONUS"),
				Unit = flat, Count = 1, Amount = flat, PerCity = false,
			}
		end
	end
	total = total + flat

	local capped = false
	if total > L.MAX_REDUCTION then total = L.MAX_REDUCTION; capped = true end
	return total, details, capped
end

function L.GetReduction(player)
	local total = L.GetReductionDetails(player, false)
	return total
end

-- Corruption added by buildings. Integers only, config-driven, no randomness.
-- withNames=true also builds display details (UI only).
-- Returns total (capped by MAX_INCREASE), details (array).
function L.GetIncreaseDetails(player, withNames)
	local total = 0
	local details = {}

	for i, e in ipairs(L.INCREASE_BUILDINGS) do
		local id = GameInfoTypes[e.Type]
		if id ~= nil then
			local unit = math.max(0, math.floor(e.Amount or 0))
			local count = 0
			for city in player:Cities() do
				if city:IsHasBuilding(id) then
					count = count + 1
					if not e.PerCity then break end
				end
			end
			local amount = count * unit
			if e.Cap ~= nil and amount > e.Cap then amount = e.Cap end
			total = total + amount
			if withNames then
				details[#details + 1] = {
					Kind = "BUILDING", Name = NameOf("Buildings", e.Type),
					Unit = unit, Count = count, Amount = amount, PerCity = e.PerCity, Cap = e.Cap,
				}
			end
		end
	end

	if total > L.MAX_INCREASE then total = L.MAX_INCREASE end
	return total, details
end

function L.GetIncrease(player)
	local total = L.GetIncreaseDetails(player, false)
	return total
end

-- Corruption from city count. Non-puppets use up the free slots first; leftovers cover puppets.
-- Returns total, non-puppets charged, puppet count, puppets charged.
function L.GetCityCorruption(player)
	local full, puppets = 0, 0
	for city in player:Cities() do
		if city:IsPuppet() then puppets = puppets + 1 else full = full + 1 end
	end
	local free = L.GetFreeCities(player)
	local fullCounted = math.max(0, full - free)
	local puppetsCounted = math.max(0, puppets - math.max(0, free - full))
	local total = fullCounted * L.PER_CITY + puppetsCounted * math.max(0, math.floor(L.PER_PUPPET))
	return total, fullCounted, puppets, puppetsCounted
end

-- Returns corruption (0..MAX, multiple of STEP), city count, total reduction,
-- base (city corruption + building increase), increase (building part of base).
function L.GetCorruptionForPlayer(player)
	local cities = player:GetNumCities()
	local cityBase = L.GetCityCorruption(player)
	local increase = L.GetIncrease(player)
	local base = cityBase + increase
	local reduction = L.GetReduction(player)

	local max = L.MAX
	if max < 1 then max = 1 end
	local step = L.STEP
	if step < 1 then step = 1 end

	local raw = Clamp(base - reduction, 0, max)
	return math.floor(raw / step) * step, cities, reduction, base, increase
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
-- UI only. UI.ShiftKeyDown may return a number, and 0 counts as true in Lua, so test it explicitly.
function L.IsShiftHeld()
	if UI ~= nil and UI.ShiftKeyDown ~= nil then
		local down = UI.ShiftKeyDown()
		return down == true or (type(down) == "number" and down ~= 0)
	end
	return UIManager ~= nil and UIManager:GetShift() == true
end

-- Inactive entries are listed only while Shift is held (or when showAll is true).
function L.BuildTooltip(player, showAll)
	if showAll == nil then showAll = L.IsShiftHeld() end
	local T = Locale.ConvertTextKey
	local corruption, cities, reduction, base, increase = L.GetCorruptionForPlayer(player)
	local _, details, capped = L.GetReductionDetails(player, true)
	local _, incDetails = L.GetIncreaseDetails(player, true)
	local lines = {}
	local function add(s) lines[#lines + 1] = s end
	local function head(key) add("[COLOR_YELLOW]" .. T(key) .. "[ENDCOLOR]") end
	-- One color tag per line: Civ 5 color tags do not nest reliably.
	local function red(s) add("[COLOR_NEGATIVE_TEXT]" .. s .. "[ENDCOLOR]") end
	local function green(s) add("[COLOR_POSITIVE_TEXT]" .. s .. "[ENDCOLOR]") end

	-- The gsub drops the "(max 100%)" part of the header text.
	local header = T("TXT_KEY_CORRUPTION_TT_HEADER", corruption, L.MAX):gsub("%s*%b()", "")
	add("[ICON_STABILITY] " .. header)
	add("")

	-- Civilization bonus (only shown if this civ has an entry in CIV_BONUSES)
	local cFlat, cPct, cFree = L.GetCivBonus(player)
	if cFlat > 0 or cPct > 0 or cFree > 0 then
		local civName = ""
		local civRow = GameInfo.Civilizations[player:GetCivilizationType()]
		if civRow ~= nil and civRow.ShortDescription ~= nil then
			civName = T(civRow.ShortDescription)
		end
		add("[COLOR_YELLOW]" .. T("TXT_KEY_CORRUPTION_TT_CIV_HEADER", civName) .. "[ENDCOLOR]")
		if cFree > 0 then
			add("[ICON_BULLET] " .. T("TXT_KEY_CORRUPTION_TT_CIV_FREE", cFree))
		end
		if cPct > 0 then
			add("[ICON_BULLET] " .. T("TXT_KEY_CORRUPTION_TT_CIV_PERCENT", cPct))
		end
		if cFlat > 0 then
			add("[ICON_BULLET] " .. T("TXT_KEY_CORRUPTION_TT_CIV_FLAT", cFlat))
		end
		add("")
	end

	-- Sources (red)
	red(T("TXT_KEY_CORRUPTION_TT_SOURCES"))
	local free = L.GetFreeCities(player)
	local _, counted, puppets, puppetsCounted = L.GetCityCorruption(player)
	local perPuppet = math.max(0, math.floor(L.PER_PUPPET))
	red("[ICON_CITY_STATE] " .. T("TXT_KEY_CORRUPTION_TT_CITIES", cities, free, counted, L.PER_CITY)
		.. " +" .. (counted * L.PER_CITY))
	if puppets > 0 or showAll then
		red("[ICON_PUPPET] " .. "Puppeted cities: " .. puppets .. " (" .. puppetsCounted .. " x " .. perPuppet .. ")"
			.. " +" .. (puppetsCounted * perPuppet))
	end
	for i, d in ipairs(incDetails) do
		if d.Count > 0 then
			local name = d.Name
			if d.PerCity then name = name .. " x" .. d.Count end
			local line = "[ICON_BULLET] " .. name .. ": +" .. d.Amount
			if d.Cap ~= nil and d.Amount >= d.Cap then line = line .. " " .. T("TXT_KEY_CORRUPTION_TT_MAXED") end
			red(line)
		elseif showAll then
			local per = d.PerCity and T("TXT_KEY_CORRUPTION_TT_PER_CITY") or ""
			red("[ICON_BULLET] " .. d.Name .. ": +" .. d.Unit .. per)
		end
	end
	add("")

	-- Reductions (green)
	green(T("TXT_KEY_CORRUPTION_TT_REDUCTIONS"))
	local shown = 0
	for i, d in ipairs(details) do
		if d.Count > 0 or showAll then
			shown = shown + 1
			local icon = "[ICON_BULLET]"
			if d.Kind == "TECH" then
				icon = "[ICON_RESEARCH]"
			elseif d.Kind == "BUILDING" and not d.PerCity then
				icon = "[ICON_WONDER]"
			end
			local line
			if d.Count > 0 then
				local name = d.Name
				if d.PerCity then name = name .. " x" .. d.Count end
				line = icon .. " " .. name .. ": -" .. d.Amount
				if d.Cap ~= nil and d.Amount >= d.Cap then line = line .. " " .. T("TXT_KEY_CORRUPTION_TT_MAXED") end
			else
				local per = d.PerCity and T("TXT_KEY_CORRUPTION_TT_PER_CITY") or ""
				line = icon .. " " .. d.Name .. ": -" .. d.Unit .. per
			end
			green(line)
		end
	end
	if shown == 0 then
		green("[ICON_BULLET] " .. T("TXT_KEY_CORRUPTION_TT_NONE"))
	end
	if reduction > 0 then
		local line = T("TXT_KEY_CORRUPTION_TT_TOTAL_REDUCTION", reduction)
		if capped then line = line .. " " .. T("TXT_KEY_CORRUPTION_TT_MAXED") end
		green(line)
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

	-- Revolt warning (bottom of tooltip)
	if L.REVOLT_THRESHOLD ~= nil and L.REVOLT_THRESHOLD > 0 then
		local maxC = L.MAX
		if maxC < 1 then maxC = 1 end
		local pct = math.floor(corruption * 100 / maxC)
		add("")
		if pct >= L.REVOLT_THRESHOLD then
			add("[COLOR_NEGATIVE_TEXT]" .. T("TXT_KEY_CORRUPTION_TT_REVOLT_ACTIVE", L.REVOLT_THRESHOLD) .. "[ENDCOLOR]")
		else
			add("[COLOR_NEGATIVE_TEXT]" .. T("TXT_KEY_CORRUPTION_TT_REVOLT", L.REVOLT_THRESHOLD) .. "[ENDCOLOR]")
		end
	end

	if not showAll then
		add("")
		add("Hold Shift to see All Reductions")
	end

	return table.concat(lines, "[NEWLINE]")
end

-- A tooltip error is logged instead of breaking the top panel.
local BuildTooltipUnsafe = L.BuildTooltip
function L.BuildTooltip(player, showAll)
	local ok, result = pcall(BuildTooltipUnsafe, player, showAll)
	if ok then return result end
	print("Corruption: tooltip error: " .. tostring(result))
	return "Corruption: tooltip error (see Lua.log)"
end