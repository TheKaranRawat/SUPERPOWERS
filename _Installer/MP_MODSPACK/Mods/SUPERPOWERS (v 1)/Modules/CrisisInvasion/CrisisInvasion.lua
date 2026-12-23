--=============================================================================
--  THE CONQUEROR  -  barbarian Great General event (Civ 5 / BNW)
--
--  A barbarian Great General ("the Conqueror") and an escort (mounted units
--  plus artillery) appears on the outskirts of the victim's city furthest from
--  its capital. Candidates are the top ranked civs (by score) AND every human
--  player, each only once, and only the configured number of Conquerors can
--  exist in the world at a time. Nothing new can start until every Conqueror
--  of the current invasion is dead, and then not until INVASION_COOLDOWN_TURNS
--  turns have passed since the invasion was defeated.
--
--  An empire becomes a target after being unhappy (excess happiness below the
--  threshold) for UNHAPPY_TURNS_REQUIRED turns in a row. The player is warned
--  when the countdown starts and again halfway through.
--
--  Install: add as an InGameUIAddin / gameplay Lua file, like your other
--  GameEvents based scripts. Also load CrisisInvasion.sql through
--  OnModActivated > UpdateDatabase (it defines the command bonus promotion).
--
--  Multiplayer safety / determinism:
--    * everything runs from GameEvents.PlayerDoTurn, so every client executes
--      the exact same logic at the same moment
--    * no randomness at all: cities, plots, names and unit types are chosen by
--      fixed rules, and every sort has a total order (ties are broken by
--      player ID / plot position / list order)
--    * no pairs() on hash tables (iteration order must be identical everywhere)
--    * the only local-only call is the on-screen banner (display only, it never
--      changes game state); notifications are added for each player by ID
--    * state is stored in the save file, so reloading does not reset it
--
--  Performance:
--    * the turn logic runs ONCE per game turn (guarded by turn number)
--    * the unit-move hook returns immediately for non-barbarian units
--
--  CHANGES IN THIS VERSION (rush fixes + diagnostics), search for "FIX:" and "DIAG:"
--    * AI types are now read from the UnitAITypes enum (the old lookup could return nil,
--      which makes InitUnit fall back to the unit's default AI)
--    * PushMission now gets real booleans. Lua treats 0 as TRUE, so the old "0" for bAppend
--      queued every order BEHIND stale ones instead of replacing them
--    * melee units attack cities with MOVEFLAG_ATTACK (a plain move into an enemy city is refused)
--    * the MovesLeft() gate in RushUnit is gone (moves may not be restored yet at that point)
--    * fallback: if PlayerDoTurn never fires for the barbarian player, the rush runs from the
--      normal turn tick instead (RUSH_FALLBACK)
--    * lots of logging in Lua.log, all prefixed [Conqueror]. Turn it off with DEBUG = false
--=============================================================================

---------------------------------------------------------------------------
-- CONFIG
---------------------------------------------------------------------------
local Config = {
	DEBUG                  = true,   -- prints to Lua.log
	DEBUG_RUSH_UNITS       = true,   -- DIAG: also log every single horde unit every turn (verbose)

	-- false = the event still happens when the "No Barbarians" game option is on
	-- true  = do nothing when the "No Barbarians" game option is on
	RESPECT_NO_BARBARIANS  = false,

	-- ===== Trigger conditions =====
	TOP_RANK_LIMIT         = 3,       -- civs ranked this high (by score) can be targeted ...
	INCLUDE_HUMANS         = true,    -- ... and so can every human player, whatever their rank
	ANY_ERA                = false,    -- true = any era; false = only the eras in ELIGIBLE_ERAS
	ELIGIBLE_ERAS          = { "ERA_MEDIEVAL", "ERA_RENAISSANCE", "ERA_INDUSTRIAL", "ERA_MODERN", "ERA_WORLDWAR", "ERA_POSTMODERN" },
	MIN_CITIES             = 3,       -- at least this many cities (human or AI)
	UNHAPPY_TURNS_REQUIRED = 10,      -- consecutive turns below the threshold (the countdown)
	HAPPINESS_THRESHOLD    = -15,       -- excess happiness BELOW this counts as unhappy
	MAX_ACTIVE_CONQUERORS  = 3,       -- never more than this many alive at once
	INVASION_COOLDOWN_TURNS = 30,    -- after an invasion is defeated (its last Conqueror dies), no new
	                                  -- invasion can start for at least this many turns. The unhappiness
	                                  -- countdown does not run during the cooldown. 0 = no cooldown.

	-- ===== Command bonus (see CrisisInvasion.sql) =====
	COMMAND_PROMOTION      = "PROMOTION_CONQUEROR_COMMAND",
	COMMAND_RADIUS         = 2,       -- same reach as a Great General

	-- ===== Horde promotions (see CrisisInvasion.sql) =====
	-- Given to every escort the script spawns (initial escort AND reinforcements), not to the general.
	-- HORDE  = +100% combat strength, and it is also the marker that says "this unit belongs to the horde".
	-- SIEGE  = improved city attack.
	HORDE_PROMOTION        = "PROMOTION_CONQUEROR_HORDE",
	SIEGE_PROMOTION        = "PROMOTION_CONQUEROR_SIEGE",

	-- ===== Rush =====
	-- Every turn each horde unit is ordered to march on the nearest city (same landmass) and attack it.
	-- Ranged units walk to a tile at their firing range and shoot, melee units walk next to the city and attack.
	RUSH_ENABLED           = true,
	RUSH_SCOPE             = "INVADED",   -- "INVADED" = cities of every empire a Conqueror has ever targeted
	                                      -- "ALL"     = every city in the world (incl. city-states)
	-- FIX: if PlayerDoTurn does not fire for the barbarian player, run the rush from the normal
	-- turn tick instead (after this many ticks without a barbarian turn)
	RUSH_FALLBACK          = true,
	RUSH_FALLBACK_TICKS    = 2,
	-- value of MOVEFLAG_ATTACK in the game DLL (CvEnums.h: 0x00000001). Only change if a test proves otherwise.
	MOVEFLAG_ATTACK        = 1,

	-- ===== Successors (more generals in the same empire) =====
	SUCCESSOR_ENABLED      = true,
	SUCCESSOR_AFTER_TURNS  = 10,      -- general alive for MORE than this many turns -> another one

	-- ===== City capture =====
	-- A city that is at or below CITY_CAPTURE_HP hit points with a barbarian land unit
	-- standing next to it is captured by the barbarians.
	-- Note: in Civ 5 a city normally cannot be shot below 1 HP, so 1 = "worn down to the
	-- last hit point". Use 0 for a strict "exactly zero".
	CITY_CAPTURE_ENABLED       = true,
	CITY_CAPTURE_HP            = 20,
	CITY_CAPTURE_SCOPE         = "INVADED",  -- "INVADED" = only the empires being invaded right now
	                                         -- "ALL"     = every city in the world (incl. city-states)
	CITY_CAPTURE_KILLS_GARRISON = true,      -- units inside the city die when it falls;
	                                         -- false = a garrisoned city can not be captured this way
	CITY_DAMAGE_PERCENT_HUMAN  = 10,
	CITY_DAMAGE_PERCENT_AI     = 5,

	-- ===== Units =====
	GENERAL_UNIT           = "UNIT_GREAT_GENERAL",

	-- The initial escort. 3 + 1 + 2 = 6 escorts, two of them artillery.
	INITIAL_CAVALRY        = 3,
	INITIAL_CAVALRY_ARCHER = 2,
	INITIAL_ARTILLERY      = 1,

	REINFORCE_INTERVAL         = 5,   -- every N turns after the spawn turn
	REINFORCE_CAVALRY          = 2,
	REINFORCE_CAVALRY_ARCHER   = 1,
	REINFORCE_ARTILLERY        = 0,
	REINFORCE_BELOW            = 20,  -- only reinforce if fewer than this many barbarian units ...
	REINFORCE_RADIUS           = 10,  -- ... within this many tiles of the general Does he need more troops?
	REINFORCE_SPAWN_RADIUS     = 3,   -- reinforcements appear within this many tiles of the general

		-- ===== Top bar icons (shown next to the happiness icon) =====
	-- Icons are Civ 5 text icons: any [ICON_...] works, also plain text or a mod icon. "" = never show.
	TOPBAR_ENABLED             = true,

	COUNTDOWN_ICON             = "[ICON_WAR]",         -- shown while the Conqueror countdown runs
	COUNTDOWN_ICON_COLOR       = "",                   -- e.g. "[COLOR_NEGATIVE_TEXT]", "" = none

	SUPER_UNHAPPY_ICON         = "[ICON_RESISTANCE]",  -- shown while super unhappy
	SUPER_UNHAPPY_ICON_COLOR   = "",
	SUPER_UNHAPPY_REVOLT_TURNS = 10,                   -- only used in the tooltip text

	-- Placeholders: {TURNS} turns until the invasion, {THRESHOLD} the happiness you need to reach,
	-- {REVOLT} revolt turns, {SUPER} the super unhappy threshold
	TOOLTIP_COUNTDOWN      = "[COLOR_NEGATIVE_TEXT]A Conqueror will invade your empire in {TURNS} turns unless your happiness is raised to {THRESHOLD} or higher.[ENDCOLOR]",
	TOOLTIP_SUPER_UNHAPPY  = "[COLOR_NEGATIVE_TEXT]Your empire is super unhappy (at or below {SUPER}). A revolt will break out in {REVOLT} turns unless happiness is raised above {SUPER}.[ENDCOLOR]",

	-- ===== Tech level of the spawned units =====
	-- Each pool is sorted by the cost of the tech that unlocks the unit. The script finds the
	-- best unit of the pool the victim can already build and spawns the NEXT tier above it
	-- (so a player with Knights gets Lancers, a player with Catapults gets Trebuchets ...).
	-- If the victim is already past the best unit of a pool, that best unit is used.
	-- Unknown unit names are skipped, so mod units can simply be added to a pool.
	TECH_TIERS_ABOVE       = 1,       -- 1 = next upgrade, 2 = two tiers above the player, ...
	UNIT_POOLS = {
		CAVALRY        = { "UNIT_HORSEMAN", "UNIT_KNIGHT", "UNIT_LANCER", "UNIT_CAVALRY", "UNIT_TANK", "UNIT_MODERN_ARMOR" },
		CAVALRY_ARCHER = { "UNIT_CHARIOT_ARCHER", "UNIT_MONGOLIAN_KESHIK", "UNIT_IROQUOIAN_MUSKETEER", "UNIT_SWEDISH_CAROLEAN", "UNIT_FRENCH_FOREIGNLEGION" },
		ARTILLERY      = { "UNIT_CATAPULT", "UNIT_TREBUCHET", "UNIT_CANNON", "UNIT_ARTILLERY", "UNIT_ROCKET_ARTILLERY" },
	},

	-- ===== Spawn location (outskirts of the city furthest from the capital) =====
	-- If the furthest city has no room, the next furthest city is tried, and so on.
	-- If no city of the empire has room, the attempt is retried next turn, at most this many turns
	-- in a row. Then the script gives up: a new invasion has to rebuild its full unhappiness
	-- countdown, a successor is simply skipped.
	SPAWN_MAX_RETRIES        = 3,
	SPAWN_MIN_DIST_FROM_CITY = 3,     -- preferred distance from the city
	SPAWN_MAX_DIST_FROM_CITY = 6,     -- only used if the closer rings are full
	ESCORT_RADIUS            = 3,     -- escorts start within this many tiles of the general

	-- ===== Alerts =====
	-- Who receives the warning alerts (countdown, reinforcements, successor):
	--   "VICTIM" = only the human whose empire is affected
	--   "ALL"    = every human player
	-- (the spawn / defeat / city-captured messages always go to every human)
	ALERT_SCOPE             = "VICTIM",
	WARN_TURNS_AHEAD        = 1,      -- reinforcement / successor warnings arrive this many turns early

	-- Countdown alerts are forced to ALL CAPS and wrapped in a colour tag.
	COUNTDOWN_ALL_CAPS      = true,
	COUNTDOWN_COLOR         = "[COLOR_NEGATIVE_TEXT]",   -- red; "" = no colour

	-- Message texts. Placeholders: {CIV} victim civ, {NAME} general's name, {TURNS} turns left,
	-- {CITY} city name. Set a message to "" to disable it.
	MESSAGE_COUNTDOWN_START    = "Unrest in {CIV}! If happiness is not restored, a Conqueror will invade soon.",
	MESSAGE_COUNTDOWN_MIDWAY   = "The unrest in {CIV} continues! Rumors speak of a Conqueror arriving shortly unless happiness is restored.",
	MESSAGE_COUNTDOWN_SUMMARY  = "Great Invasion approaching",

	MESSAGE_SPAWN              = "A Conqueror has appeared in {CIV} lands. He will rage across the empire until he is subdued.",
	MESSAGE_SPAWN_SUMMARY      = "A Conqueror has appeared!",

	-- Event banner (LuaEvents.EventBanner_Post), posted for every player when an invasion starts
	-- (the first Conqueror only, not successors). {CIV}, {NAME} and {CITY} are filled in by this
	-- script. Set BANNER_TITLE to "" to disable the banner.
	BANNER_TITLE               = "Scourge of God",
	BANNER_DESC                = "The Conqueror {NAME} has appeared in {CIV} lands near {CITY}. There are rumors of numerous incoming reinforcements unless stopped.",
	CAPTURE_BANNER_TITLE = "A Thousand Cries",
	CAPTURE_BANNER_DESC  = "The city of {CITY} has fallen to the Conqueror's brutal horde! When will this barbarism end?!",
	MESSAGE_SUCCESSOR          = "Another Conqueror has appeared in {CIV} lands. When will this scourge finally end?",

	MESSAGE_REINFORCE_WARNING  = "The Conqueror {NAME} is rallying more reinforcements who will arrive shortly",
	MESSAGE_REINFORCE_SUMMARY  = "Invasion reinforcements incoming",
	MESSAGE_SUCCESSOR_WARNING  = "Rumors spreads of another Conqueror approaching the lands of {CIV} soon",
	MESSAGE_SUCCESSOR_SUMMARY  = "Another Conqueror is coming",

	MESSAGE_CITY_CAPTURED      = "{CITY} has fallen to the Conqueror's horde!",
	MESSAGE_CITY_CAPTURED_SUMMARY = "City captured by barbarians",

	MESSAGE_DEFEAT          = "The Conqueror {NAME} has been subdued in {CIV} lands.",
	MESSAGE_DEFEAT_SUMMARY  = "A Conqueror has been subdued",

	-- ===== Names, used in list order (avoid the characters  | ~ , :  in names) =====
	GENERAL_NAMES = {
		"Attila the Scourge",
		"Genghis Khan",
		"Timur the Lame",
		"Vlad the Impaler",
		"Ivan the Terrible",
		"Alaric the Goth",
		"Genseric the Vandal",
		"Brennus of the Senones",
		"Hannibal Barca",
		"Hernán Cortés",
		"Francisco Pizarro",
		"Spartacus the Brave",
		"Subutai the Valiant",
		"Arminus of Cherusci ",
	},

	UNIT_NAMES = {
		"The Traitor",
		"The Avenger",
		"The Betrayer",
		"The Forsaken",
		"The Unforgiven",
		"The Reaper",
		"The Hollow One",
		"The Oathbreaker",
		"The Silent Death",
		"The Dread Rider",
		"The Ashen",
		"The Scourge",
		"The Pale Horseman",
		"The Wrathful",
		"The Faceless",
		"The Nameless",
		"The Ruin",
		"The Dusk Walker",
	},
}

---------------------------------------------------------------------------
-- STATE (persisted in the save file)
---------------------------------------------------------------------------
local SAVE_KEY = "THE_CONQUEROR_STATE_V1"

local State = {
	lastTurn   = -1,   -- last turn the script ran
	unhappy    = {},   -- [playerID] = consecutive unhappy turns (the countdown)
	targeted   = {},   -- [playerID] = true once a conqueror has ever spawned there
	conquerors = {},   -- array of { id, target, turn, succ, warnSucc, name }
	usedNames  = {},   -- array of general names already used
	spawnFails = {},   -- [playerID] = consecutive turns a spawn found no room
	cooldownUntil = -1, -- no new invasion may start before this turn (set when an invasion is defeated)
}

local Cache = {
	ready         = false,
	barbId        = nil,
	maxMajor      = nil,
	maxCiv        = nil,
	generalType   = nil,
	promotion     = nil,
	horde         = nil,
	siege         = nil,
	eligibleEras  = {},
	pools         = {},
}

-- FIX: use the UnitAITypes enum first. The old lookup (GameInfoTypes.UNITAI_ATTACK / rawget(_G, ...))
-- can come back nil, and InitUnit then silently falls back to the unit's default AI.
local AI_ATTACK    = (UnitAITypes and UnitAITypes.UNITAI_ATTACK) or GameInfoTypes.UNITAI_ATTACK
local AI_ARTILLERY = (UnitAITypes and UnitAITypes.UNITAI_CITY_BOMBARD) or GameInfoTypes.UNITAI_CITY_BOMBARD or AI_ATTACK
print("[Conqueror] AI types resolved: ATTACK=" .. tostring(AI_ATTACK) .. " CITY_BOMBARD/ARTILLERY=" .. tostring(AI_ARTILLERY))

local POOL_ROLES   = { "CAVALRY", "CAVALRY_ARCHER", "ARTILLERY" }
local PLACEHOLDERS = { "CIV", "NAME", "TURNS", "CITY", "THRESHOLD", "REVOLT", "SUPER" }

---------------------------------------------------------------------------
-- SMALL HELPERS
---------------------------------------------------------------------------
local function Log(msg)
	if Config.DEBUG then print("[Conqueror] " .. tostring(msg)) end
end

local function Clean(s)
	return (string.gsub(tostring(s), "[|~,:]", ""))
end

local function Split(s, sep)
	local out, pos = {}, 1
	while true do
		local i = string.find(s, sep, pos, true)
		if not i then
			out[#out + 1] = string.sub(s, pos)
			break
		end
		out[#out + 1] = string.sub(s, pos, i - 1)
		pos = i + #sep
	end
	return out
end

-- vars = { CIV = "...", NAME = "...", TURNS = n, CITY = "..." }  (fixed key list, no pairs)
local function Fill(template, vars)
	local s = template
	for i = 1, #PLACEHOLDERS do
		local key = PLACEHOLDERS[i]
		local value = vars and vars[key]
		s = string.gsub(s, "{" .. key .. "}", function() return tostring(value or "") end)
	end
	return s
end

local function CivName(player)
	local ok, key = pcall(player.GetCivilizationShortDescriptionKey, player)
	if not ok or not key then
		ok, key = pcall(player.GetCivilizationShortDescription, player)
	end
	if ok and key then return Locale.ConvertTextKey(key) end
	return "unknown"
end

local function CityName(city)
	local ok, key = pcall(city.GetNameKey, city)
	if ok and key then return Locale.ConvertTextKey(key) end
	return "A city"
end

-- Banner alert shown on screen. Purely a local display, it never touches game state.
-- With victimOnly the banner is only shown on the victim's own screen.
local function ShowBanner(message, victimId, victimOnly)
	local ok, err = pcall(function()
		if victimOnly and Game.GetActivePlayer() ~= victimId then return end
		Events.GameplayAlertMessage(message)
	end)
	if not ok then print("[Conqueror] Banner failed: " .. tostring(err)) end
end

-- Notification (+ banner) for living humans. Only the victim gets a map location
-- (so nobody else is teleported to fogged territory by clicking it).
-- victimOnly = true: only the victim (if human) is told.
local function Broadcast(message, summary, victimId, x, y, victimOnly)
	local sent = false

	for pid = 0, Cache.maxMajor - 1 do
		local p = Players[pid]
		if p and p:IsAlive() and p:IsHuman() and (not victimOnly or pid == victimId) then
			sent = true
			local px, py = -1, -1
			if pid == victimId and x then px, py = x, y end

			local ok, err = pcall(function()
				p:AddNotification(NotificationTypes.NOTIFICATION_GENERIC, message, summary, px, py)
			end)
			if not ok then
				print("[Conqueror] AddNotification failed: " .. tostring(err))
				ok, err = pcall(function()
					p:AddNotification(NotificationTypes.NOTIFICATION_GENERIC, message, summary)
				end)
				if not ok then print("[Conqueror] AddNotification (plain) failed: " .. tostring(err)) end
			end
		end
	end

	if sent then ShowBanner(message, victimId, victimOnly) end
end

local function WarnVictimOnly()
	return Config.ALERT_SCOPE ~= "ALL"
end

---------------------------------------------------------------------------
-- SAVE / LOAD
---------------------------------------------------------------------------
local function Serialize()
	local u, t, sf = {}, {}, {}
	for pid = 0, Cache.maxMajor - 1 do
		sf[#sf + 1] = State.spawnFails[pid] or 0
		u[#u + 1] = State.unhappy[pid] or 0
		t[#t + 1] = State.targeted[pid] and 1 or 0
	end
	local c = {}
	for i = 1, #State.conquerors do
		local r = State.conquerors[i]
		c[#c + 1] = r.id .. ":" .. r.target .. ":" .. r.turn .. ":" .. (r.succ and 1 or 0)
			.. ":" .. (r.warnSucc and 1 or 0) .. ":" .. r.name
	end
	return table.concat({
		"V4",
		State.lastTurn,
		table.concat(u, ","),
		table.concat(t, ","),
		table.concat(c, ","),
		table.concat(State.usedNames, "~"),
		State.cooldownUntil,
		table.concat(sf, ","),
	}, "|")
end

local function SaveState()
	local str = Serialize()
	pcall(function()
		local db = Modding.OpenSaveData()
		db.SetValue(SAVE_KEY, str)
	end)
end

local function LoadState()
	local ok, raw = pcall(function()
		local db = Modding.OpenSaveData()
		return db.GetValue(SAVE_KEY)
	end)
	if not ok or type(raw) ~= "string" or raw == "" then return end

	local f = Split(raw, "|")
	local version = f[1]
	if version ~= "V1" and version ~= "V2" and version ~= "V3" and version ~= "V4" then return end

	State.lastTurn = tonumber(f[2]) or -1

	local u = Split(f[3] or "", ",")
	for i = 1, #u do State.unhappy[i - 1] = tonumber(u[i]) or 0 end

	local t = Split(f[4] or "", ",")
	for i = 1, #t do
		if t[i] == "1" then State.targeted[i - 1] = true end
	end

	if f[5] and f[5] ~= "" then
		local recs = Split(f[5], ",")
		for i = 1, #recs do
			local r = Split(recs[i], ":")
			if (version == "V2" or version == "V3" or version == "V4") and #r >= 6 then
				State.conquerors[#State.conquerors + 1] = {
					id = tonumber(r[1]), target = tonumber(r[2]), turn = tonumber(r[3]),
					succ = (r[4] == "1"), warnSucc = (r[5] == "1"), name = r[6],
				}
			elseif version == "V1" and #r >= 5 then   -- save written by the previous script version
				State.conquerors[#State.conquerors + 1] = {
					id = tonumber(r[1]), target = tonumber(r[2]), turn = tonumber(r[3]),
					succ = (r[4] == "1"), warnSucc = false, name = r[5],
				}
			end
		end
	end

	if f[6] and f[6] ~= "" then State.usedNames = Split(f[6], "~") end

	State.cooldownUntil = tonumber(f[7]) or -1   -- absent in V1/V2 saves

	local sf = Split(f[8] or "", ",")            -- absent before V4
	for i = 1, #sf do State.spawnFails[i - 1] = tonumber(sf[i]) or 0 end
end

---------------------------------------------------------------------------
-- UNIT POOLS  (tech tiers)
---------------------------------------------------------------------------
-- pool entry: { id = unit type id, tech = tech id or nil, cost = tech cost, order = config order }
local function BuildPool(keys)
	local list = {}
	for i = 1, #keys do
		local unit = GameInfo.Units[keys[i]]
		if unit then
			local cost, techId = 0, nil
			if unit.PrereqTech then
				local tech = GameInfo.Technologies[unit.PrereqTech]
				if tech then cost, techId = tech.Cost or 0, tech.ID end
			end
			list[#list + 1] = { id = unit.ID, tech = techId, cost = cost, order = i }
		end
	end
	table.sort(list, function(a, b)
		if a.cost ~= b.cost then return a.cost < b.cost end
		return a.order < b.order
	end)
	return list
end

-- Best unit of the pool the team can already build -> return the unit one tier above it.
local function PickUnit(pool, team)
	if not pool or #pool == 0 then return nil end

	local techs = team:GetTeamTechs()
	local owned = -1
	for i = 1, #pool do
		local e = pool[i]
		if (e.tech == nil or techs:HasTech(e.tech)) and e.cost > owned then owned = e.cost end
	end

	local wanted = math.max(1, Config.TECH_TIERS_ABOVE)
	local tier, lastCost = 0, nil
	for i = 1, #pool do
		local e = pool[i]
		if e.cost > owned then
			if e.cost ~= lastCost then
				tier = tier + 1
				lastCost = e.cost
			end
			if tier == wanted then return e.id end
		end
	end

	-- the victim already has (or is past) the best unit of this pool: use the best one
	local topCost = pool[#pool].cost
	for i = 1, #pool do
		if pool[i].cost == topCost then return pool[i].id end
	end
	return pool[#pool].id
end

local function GetEscortTypes(target)
	local team = Teams[target:GetTeam()]
	return PickUnit(Cache.pools.CAVALRY, team),
	       PickUnit(Cache.pools.CAVALRY_ARCHER, team),
	       PickUnit(Cache.pools.ARTILLERY, team)
end

---------------------------------------------------------------------------
-- INIT (lazy, first tick)
---------------------------------------------------------------------------
local function Init()
	if Cache.ready then return end
	Cache.barbId      = GameDefines.BARBARIAN_PLAYER
	Cache.maxMajor    = GameDefines.MAX_MAJOR_CIVS
	Cache.maxCiv      = GameDefines.MAX_CIV_PLAYERS or Cache.maxMajor
	Cache.generalType = GameInfoTypes[Config.GENERAL_UNIT]
	Cache.promotion   = GameInfoTypes[Config.COMMAND_PROMOTION]
	Cache.horde       = GameInfoTypes[Config.HORDE_PROMOTION]
	Cache.siege       = GameInfoTypes[Config.SIEGE_PROMOTION]
	for _, key in ipairs(Config.ELIGIBLE_ERAS) do
		local id = GameInfoTypes[key]
		if id then Cache.eligibleEras[id] = true end
	end
	for i = 1, #POOL_ROLES do
		local role = POOL_ROLES[i]
		Cache.pools[role] = BuildPool(Config.UNIT_POOLS[role] or {})
	end
	LoadState()
	Cache.ready = true
	if not Cache.generalType then Log("Unknown general unit type: " .. tostring(Config.GENERAL_UNIT)) end
	if not Cache.promotion then print("[Conqueror] WARNING: " .. Config.COMMAND_PROMOTION .. " not found, is CrisisInvasion.sql loaded?") end
	if not Cache.horde then print("[Conqueror] WARNING: " .. Config.HORDE_PROMOTION .. " not found, is CrisisInvasion.sql loaded?") end
	if not Cache.siege then print("[Conqueror] WARNING: " .. Config.SIEGE_PROMOTION .. " not found, is CrisisInvasion.sql loaded?") end

	-- DIAG: one summary line of everything the rush depends on
	Log("Init done. barbId=" .. tostring(Cache.barbId) .. " maxMajor=" .. tostring(Cache.maxMajor)
		.. " maxCiv=" .. tostring(Cache.maxCiv) .. " horde=" .. tostring(Cache.horde)
		.. " siege=" .. tostring(Cache.siege) .. " command=" .. tostring(Cache.promotion)
		.. " rushEnabled=" .. tostring(Config.RUSH_ENABLED) .. " scope=" .. tostring(Config.RUSH_SCOPE)
		.. " savedConquerors=" .. #State.conquerors)
	for i = 1, #POOL_ROLES do
		local role = POOL_ROLES[i]
		Log("Pool " .. role .. ": " .. #Cache.pools[role] .. " known units")
	end
end

---------------------------------------------------------------------------
-- NAMES
---------------------------------------------------------------------------
local function ChooseGeneralName()
	local pool = Config.GENERAL_NAMES
	if #pool == 0 then return nil end

	local used = {}
	for i = 1, #State.usedNames do used[State.usedNames[i]] = true end

	local avail = {}
	for i = 1, #pool do
		local n = Clean(pool[i])
		if not used[n] then avail[#avail + 1] = n end
	end
	if #avail == 0 then   -- every name used once: start over
		State.usedNames = {}
		for i = 1, #pool do avail[i] = Clean(pool[i]) end
	end

	local name = avail[1]
	State.usedNames[#State.usedNames + 1] = name
	return name
end

local function NameEscort(unit, number)
	local pool = Config.UNIT_NAMES
	if #pool == 0 then return end
	unit:SetName(pool[(number % #pool) + 1])
end

---------------------------------------------------------------------------
-- PLOT SEARCH  (every list has a total order, so results never vary)
---------------------------------------------------------------------------
local function IsValidSpawnPlot(plot, area)
	if plot == nil then return false end
	if plot:IsWater() or plot:IsMountain() or plot:IsImpassable() or plot:IsCity() then return false end
	if plot:GetArea() ~= area then return false end   -- same landmass, nobody gets stranded
	if plot:GetNumUnits() > 0 then return false end
	return true
end

local function PlotBefore(a, b)
	if a:GetY() ~= b:GetY() then return a:GetY() < b:GetY() end
	return a:GetX() < b:GetX()
end

-- free plots within maxR of (cx, cy), nearest first, then by row and column
local function CollectPlots(cx, cy, maxR, area)
	local out, seen = {}, {}
	for dx = -maxR, maxR do
		for dy = -maxR, maxR do
			local p = Map.PlotXYWithRangeCheck(cx, cy, dx, dy, maxR)
			if p then
				local key = p:GetX() .. "," .. p:GetY()   -- small wrapping maps can repeat a plot
				if not seen[key] and IsValidSpawnPlot(p, area) then
					seen[key] = true
					out[#out + 1] = p
				end
			end
		end
	end
	table.sort(out, function(a, b)
		local da = Map.PlotDistance(cx, cy, a:GetX(), a:GetY())
		local db = Map.PlotDistance(cx, cy, b:GetX(), b:GetY())
		if da ~= db then return da < db end
		return PlotBefore(a, b)
	end)
	return out
end

-- the target's cities ordered from furthest to closest to its capital (ties: row, then column).
-- The capital itself is last, or the only entry if it is the only city.
local function CitiesByDistance(target)
	local capital = target:GetCapitalCity()
	if not capital then return nil end
	local list = {}
	for city in target:Cities() do
		list[#list + 1] = {
			city = city,
			dist = Map.PlotDistance(capital:GetX(), capital:GetY(), city:GetX(), city:GetY()),
		}
	end
	table.sort(list, function(a, b)
		if a.dist ~= b.dist then return a.dist > b.dist end
		return PlotBefore(a.city:Plot(), b.city:Plot())
	end)
	return list, capital
end

-- Looks for a spawn site around one city. Returns an ordered list of free plots
-- (first one = general's tile) or nil.
-- General: closest outskirt ring to the city, on the side facing away from the capital.
local function FindSiteAroundCity(city, capital, needed)
	local cx, cy = city:GetX(), city:GetY()
	local ax, ay = capital:GetX(), capital:GetY()
	local area = city:Plot():GetArea()

	local outskirts = {}
	for _, p in ipairs(CollectPlots(cx, cy, Config.SPAWN_MAX_DIST_FROM_CITY, area)) do
		local ring = Map.PlotDistance(cx, cy, p:GetX(), p:GetY())
		if ring >= Config.SPAWN_MIN_DIST_FROM_CITY then
			outskirts[#outskirts + 1] = { p = p, ring = ring, away = Map.PlotDistance(ax, ay, p:GetX(), p:GetY()) }
		end
	end
	table.sort(outskirts, function(a, b)
		if a.ring ~= b.ring then return a.ring < b.ring end
		if a.away ~= b.away then return a.away > b.away end
		return PlotBefore(a.p, b.p)
	end)

	for i = 1, #outskirts do
		local g = outskirts[i].p
		-- the general's own plot sorts first (distance 0)
		local plots = CollectPlots(g:GetX(), g:GetY(), Config.ESCORT_RADIUS, area)
		if #plots >= needed then return plots end
	end
	return nil
end

-- Tries the furthest city first; if it has no room (island city, boxed in by units ...) the next
-- furthest city is tried, and so on. Returns plots, city or nil.
local function FindSite(target, needed)
	local list, capital = CitiesByDistance(target)
	if not list then return nil end
	for i = 1, #list do
		local plots = FindSiteAroundCity(list[i].city, capital, needed)
		if plots then
			if i > 1 then Log("Furthest city had no room, using city #" .. i .. " by distance") end
			return plots, list[i].city
		end
	end
	return nil
end

---------------------------------------------------------------------------
-- COMMAND BONUS
---------------------------------------------------------------------------
local function IsNearConqueror(barb, unit)
	for i = 1, #State.conquerors do
		local general = barb:GetUnitByID(State.conquerors[i].id)
		if general and Map.PlotDistance(general:GetX(), general:GetY(), unit:GetX(), unit:GetY()) <= Config.COMMAND_RADIUS then
			return true
		end
	end
	return false
end

-- give or remove the command bonus according to where the unit stands now
local function UpdateBonus(barb, unit)
	if not Cache.promotion or not unit:IsCombatUnit() then return end
	unit:SetHasPromotion(Cache.promotion, IsNearConqueror(barb, unit))
end

local function UpdateAllBonuses(barb)
	for unit in barb:Units() do UpdateBonus(barb, unit) end
end

---------------------------------------------------------------------------
-- SPAWNING
---------------------------------------------------------------------------
-- permanent promotions of the horde (+100% strength, improved city attack). The general does not get them.
local function GiveHordePromotions(unit)
	if Cache.horde then unit:SetHasPromotion(Cache.horde, true) end
	if Cache.siege then unit:SetHasPromotion(Cache.siege, true) end
end

-- spawns up to `count` units on consecutive plots of the list, returns the next free index
local function SpawnEscorts(barb, unitType, count, plots, nextIdx, nameOffset, aiType)
	if not unitType then return nextIdx end
	for _ = 1, count do
		local plot = plots[nextIdx]
		if not plot then break end
		local unit = barb:InitUnit(unitType, plot:GetX(), plot:GetY(), aiType or AI_ATTACK)
		if unit then
			NameEscort(unit, nameOffset + nextIdx)
			GiveHordePromotions(unit)
			-- DIAG: compare the AI type we asked for with the one the unit really got,
			-- and confirm the horde marker stuck (the rush only moves units that have it)
			Log(string.format("Spawned unit id=%d type=%s aiRequested=%s aiActual=%s hordeMarker=%s at %d,%d",
				unit:GetID(), tostring(unitType), tostring(aiType or AI_ATTACK),
				tostring(unit:GetUnitAIType()),
				tostring(Cache.horde ~= nil and unit:IsHasPromotion(Cache.horde)),
				plot:GetX(), plot:GetY()))
		else
			Log("InitUnit returned nil for unit type " .. tostring(unitType) .. " at " .. plot:GetX() .. "," .. plot:GetY())
		end
		nextIdx = nextIdx + 1
	end
	return nextIdx
end

-- Event banner shown to everyone. LuaEvents only reaches listeners in the local Lua state, so every
-- client posts it for itself from this same deterministic code path (display only, no game state).
local function PostSpawnBanner(pid, target, name, city, x, y)
	if Config.BANNER_TITLE == "" then return end
	local ok, err = pcall(function()
		LuaEvents.EventBanner_Post({
			title   = Config.BANNER_TITLE,
			desc    = Fill(Config.BANNER_DESC, { CIV = CivName(target), NAME = name, CITY = city and CityName(city) or "" }),
			icon    = { unit = Config.GENERAL_UNIT },
			leftCiv = pid,
			plot    = { x = x, y = y },
		})
	end)
	if not ok then print("[Conqueror] EventBanner_Post failed: " .. tostring(err)) end
end

local function PostCaptureBanner(victimId, civ, cityName, x, y)
	if Config.CAPTURE_BANNER_TITLE == "" then return end
	local ok, err = pcall(function()
		LuaEvents.EventBanner_Post({
			title   = Config.CAPTURE_BANNER_TITLE,
			desc    = Fill(Config.CAPTURE_BANNER_DESC, { CIV = civ, CITY = cityName }),
			icon    = { unit = Config.GENERAL_UNIT },
			leftCiv = victimId,
			plot    = { x = x, y = y },
		})
	end)
	if not ok then print("[Conqueror] Capture banner failed: " .. tostring(err)) end
end

-- Call after a failed spawn. Counts the failed turn and returns true once the retry cap is
-- reached (the counter is reset then, so the next attempt cycle starts fresh).
local function SpawnRetriesExhausted(pid)
	local fails = (State.spawnFails[pid] or 0) + 1
	if fails >= math.max(1, Config.SPAWN_MAX_RETRIES) then
		State.spawnFails[pid] = 0
		Log("Giving up spawning a conqueror in player " .. pid .. " after " .. fails .. " failed turns")
		return true
	end
	State.spawnFails[pid] = fails
	return false
end

local function SpawnConqueror(pid, isSuccessor)
	local target, barb = Players[pid], Players[Cache.barbId]
	if not target or not barb or not Cache.generalType then return false end

	local cavalry, archer, artillery = GetEscortTypes(target)
	local needed = 1 + Config.INITIAL_CAVALRY + Config.INITIAL_CAVALRY_ARCHER + Config.INITIAL_ARTILLERY

	local plots, siteCity = FindSite(target, needed)
	if not plots then
		Log("No room to spawn a conqueror in player " .. pid)
		return false
	end

	local gx, gy = plots[1]:GetX(), plots[1]:GetY()
	local general = barb:InitUnit(Cache.generalType, gx, gy)
	if not general then return false end

	local name = ChooseGeneralName() or "Conqueror"
	general:SetName(name)

	local turn = Game.GetGameTurn()
	local idx = 2
	idx = SpawnEscorts(barb, cavalry,   Config.INITIAL_CAVALRY,        plots, idx, turn, AI_ATTACK)
	idx = SpawnEscorts(barb, archer,    Config.INITIAL_CAVALRY_ARCHER, plots, idx, turn, AI_ATTACK)
	SpawnEscorts(barb, artillery,       Config.INITIAL_ARTILLERY,      plots, idx, turn, AI_ARTILLERY)

	State.conquerors[#State.conquerors + 1] = {
		id = general:GetID(), target = pid, turn = turn, succ = false, warnSucc = false, name = name,
	}
	State.targeted[pid] = true
	State.spawnFails[pid] = 0
	UpdateAllBonuses(barb)

	local template = isSuccessor and Config.MESSAGE_SUCCESSOR or Config.MESSAGE_SPAWN
	Broadcast(Fill(template, { CIV = CivName(target), NAME = name }), Config.MESSAGE_SPAWN_SUMMARY, pid, gx, gy, false)
	if not isSuccessor then PostSpawnBanner(pid, target, name, siteCity, gx, gy) end
	Log("Conqueror '" .. name .. "' spawned in player " .. pid .. " at " .. gx .. "," .. gy)
	return true
end

local function CountNearbyBarbarians(barb, general)
	local gx, gy, gid = general:GetX(), general:GetY(), general:GetID()
	local n = 0
	for unit in barb:Units() do
		if unit:GetID() ~= gid and unit:IsCombatUnit() then
			if Map.PlotDistance(gx, gy, unit:GetX(), unit:GetY()) <= Config.REINFORCE_RADIUS then
				n = n + 1
			end
		end
	end
	return n
end

local function Reinforce(barb, general, target)
	if CountNearbyBarbarians(barb, general) >= Config.REINFORCE_BELOW then return end

	local gx, gy = general:GetX(), general:GetY()
	local plots = CollectPlots(gx, gy, Config.REINFORCE_SPAWN_RADIUS, general:GetPlot():GetArea())
	if #plots == 0 then return end

	local cavalry, archer, artillery = GetEscortTypes(target)
	local turn = Game.GetGameTurn()
	local idx = 1
	idx = SpawnEscorts(barb, cavalry,   Config.REINFORCE_CAVALRY,        plots, idx, turn, AI_ATTACK)
	idx = SpawnEscorts(barb, archer,    Config.REINFORCE_CAVALRY_ARCHER, plots, idx, turn, AI_ATTACK)
	SpawnEscorts(barb, artillery,       Config.REINFORCE_ARTILLERY,      plots, idx, turn, AI_ARTILLERY)
	Log("Reinforced conqueror near " .. gx .. "," .. gy)
end

---------------------------------------------------------------------------
-- CITY CAPTURE
---------------------------------------------------------------------------
local function HasAdjacentBarbarian(city)
	local cx, cy = city:GetX(), city:GetY()
	for dx = -1, 1 do
		for dy = -1, 1 do
			if dx ~= 0 or dy ~= 0 then
				local p = Map.PlotXYWithRangeCheck(cx, cy, dx, dy, 1)
				if p then
					for i = 0, p:GetNumUnits() - 1 do
						local u = p:GetUnit(i)
						if u and u:GetOwner() == Cache.barbId and u:IsCombatUnit()
							and u:GetDomainType() == DomainTypes.DOMAIN_LAND then
							return true
						end
					end
				end
			end
		end
	end
	return false
end

local function StopRazing(barb)
	for city in barb:Cities() do
		if city:IsRazing() then
			city:DoTask(TaskTypes.TASK_UNRAZE, -1, -1, -1)
			Log("Stopped razing " .. CityName(city))
		end
	end
end

local function CaptureCity(barb, t)
	local city = t.plot:GetPlotCity()
	if not city or city:GetOwner() ~= t.owner then return false end

	local n = t.plot:GetNumUnits()
	if n > 0 then
		if not Config.CITY_CAPTURE_KILLS_GARRISON then return false end
		local units = {}
		for i = 0, n - 1 do units[#units + 1] = t.plot:GetUnit(i) end
		for i = 1, #units do pcall(units[i].Kill, units[i], false, Cache.barbId) end
	end

	local ok, err = pcall(barb.AcquireCity, barb, city, true, false)
	if not ok then
		print("[Conqueror] AcquireCity failed: " .. tostring(err))
		return false
	end
	local taken = t.plot:GetPlotCity()
	if taken and taken:GetOwner() == Cache.barbId then
		taken:SetPuppet(false)    -- annexed, not a puppet
		taken:SetOccupied(true)   -- conquered city, which the courthouse then offsets

		local courthouse = GameInfoTypes.BUILDING_COURTHOUSE
		if courthouse then taken:SetNumRealBuilding(courthouse, 1) end

		local order = GameInfoTypes.BUILDING_CONQUEROR_ORDER
		if order then taken:SetNumRealBuilding(order, 1) end

		taken:ChangeResistanceTurns(-taken:GetResistanceTurns())
	end
	--prevents razing
	StopRazing(barb)

	local now = t.plot:GetPlotCity()
	return now ~= nil and now:GetOwner() == Cache.barbId
end

-- Cities at (or below) the configured HP with a barbarian land unit next to them fall.
-- Runs at the start of the turn, before the cities heal.
local function ScanCityCaptures(barb)
	if not Config.CITY_CAPTURE_ENABLED then return end

	local owners = {}
	if Config.CITY_CAPTURE_SCOPE == "ALL" then
		for pid = 0, Cache.maxCiv - 1 do
			if pid ~= Cache.barbId then owners[#owners + 1] = pid end
		end
	else
		local seen = {}
		for i = 1, #State.conquerors do
			local pid = State.conquerors[i].target
			if not seen[pid] then
				seen[pid] = true
				owners[#owners + 1] = pid
			end
		end
		table.sort(owners)
	end

	local targets = {}
	for i = 1, #owners do
		local p = Players[owners[i]]
		if p and p:IsAlive() then
			local civ = CivName(p)
			for city in p:Cities() do
				local hp = city:GetMaxHitPoints() - city:GetDamage()
				if hp <= Config.CITY_CAPTURE_HP and HasAdjacentBarbarian(city) then
					targets[#targets + 1] = {
						owner = owners[i], plot = city:Plot(), name = CityName(city), civ = civ,
						x = city:GetX(), y = city:GetY(),
					}
				end
			end
		end
	end

	table.sort(targets, function(a, b)
		if a.owner ~= b.owner then return a.owner < b.owner end
		return PlotBefore(a.plot, b.plot)
	end)

	for i = 1, #targets do
		local t = targets[i]
		if CaptureCity(barb, t) then
			Log("City " .. t.name .. " of player " .. t.owner .. " captured by barbarians")
			PostCaptureBanner(t.owner, t.civ, t.name, t.x, t.y)
			if Config.MESSAGE_CITY_CAPTURED ~= "" then
				Broadcast(Fill(Config.MESSAGE_CITY_CAPTURED, { CIV = t.civ, CITY = t.name }),
					Config.MESSAGE_CITY_CAPTURED_SUMMARY, t.owner, t.x, t.y, false)
			end
		end
	end
end

---------------------------------------------------------------------------
-- ALERTS
---------------------------------------------------------------------------
-- Countdown alert: when the countdown starts and halfway through.
-- c = consecutive unhappy turns so far (1 on the first turn).
local function AnnounceCountdown(p, pid, c)
	local need = Config.UNHAPPY_TURNS_REQUIRED
	local mid = math.floor(need / 2)

	local template
	if c == 1 then
		template = Config.MESSAGE_COUNTDOWN_START
	elseif c == mid and mid > 1 and mid < need then
		template = Config.MESSAGE_COUNTDOWN_MIDWAY
	end
	if not template or template == "" then return end

	local message = Fill(template, { CIV = CivName(p), TURNS = need - c })
	local summary = Config.MESSAGE_COUNTDOWN_SUMMARY
	if Config.COUNTDOWN_ALL_CAPS then
		message = string.upper(message)
		summary = string.upper(summary)
	end
	if Config.COUNTDOWN_COLOR ~= "" then
		message = Config.COUNTDOWN_COLOR .. message .. "[ENDCOLOR]"
	end
	Broadcast(message, summary, pid, nil, nil, WarnVictimOnly())
end

---------------------------------------------------------------------------
-- RUSH  (the horde marches on the nearest city and is forced to attack)
---------------------------------------------------------------------------
-- A unit belongs to the horde when it carries the horde promotion. That marker lives in the save
-- file with the unit, so no extra state is needed and a reload changes nothing.
local function IsHorde(unit)
	return Cache.horde ~= nil and unit:IsHasPromotion(Cache.horde)
end

local function IsRangedUnit(unit)
	return unit:GetBaseRangedCombatStrength() > 0
end

local function GetUnitRange(unit)
	local ok, r = pcall(unit.Range, unit)
	if ok and type(r) == "number" and r > 0 then return r end
	return 2
end

-- DIAG: where each horde unit stood when we last ordered it. Not saved (diagnostics only).
-- Used to tell "orders given but the unit never moved" from "orders never given".
local lastPos = {}

local function SafeCall(fn, unit, default)
	local ok, v = pcall(fn, unit)
	if ok and v ~= nil then return v end
	return default
end

-- cities to attack, in a fixed order: owner ID, then row, then column
local function BuildRushTargets()
	local owners = {}
	if Config.RUSH_SCOPE == "ALL" then
		for pid = 0, Cache.maxCiv - 1 do
			if pid ~= Cache.barbId then owners[#owners + 1] = pid end
		end
	else
		for pid = 0, Cache.maxMajor - 1 do
			if State.targeted[pid] then owners[#owners + 1] = pid end
		end
	end

	local list = {}
	for i = 1, #owners do
		local p = Players[owners[i]]
		if p and p:IsAlive() then
			for city in p:Cities() do
				local plot = city:Plot()
				list[#list + 1] = { plot = plot, x = city:GetX(), y = city:GetY(), area = plot:GetArea(), owner = owners[i] }
			end
		end
	end
	table.sort(list, function(a, b)
		if a.owner ~= b.owner then return a.owner < b.owner end
		return PlotBefore(a.plot, b.plot)
	end)
	Log("Rush targets: scope=" .. tostring(Config.RUSH_SCOPE) .. " owners=" .. #owners .. " cities=" .. #list)
	return list
end

-- nearest city on the unit's landmass. Strict "<" on a sorted list: ties go to the first city, always.
local function NearestTarget(unit, targets)
	local ux, uy = unit:GetX(), unit:GetY()
	local area = unit:GetPlot():GetArea()
	local best, bestDist
	for i = 1, #targets do
		local t = targets[i]
		if t.area == area then
			local city = t.plot:GetPlotCity()
			if city and city:GetOwner() ~= Cache.barbId then   -- skip cities that already fell to us
				local d = Map.PlotDistance(ux, uy, t.x, t.y)
				if not bestDist or d < bestDist then best, bestDist = t, d end
			end
		end
	end
	return best, bestDist
end

local claimed = {}   -- tiles already assigned during this rush
-- free land tile exactly `ring` tiles from the city, closest to the unit (ties: row, then column)
local function FindApproachPlot(unit, cx, cy, ring, area)
	local ux, uy = unit:GetX(), unit:GetY()
	local own = unit:GetPlot()
	local best, bestDist
	for dx = -ring, ring do
		for dy = -ring, ring do
			local p = Map.PlotXYWithRangeCheck(cx, cy, dx, dy, ring)
			if p and Map.PlotDistance(cx, cy, p:GetX(), p:GetY()) == ring and not claimed[p:GetX() .. "," .. p:GetY()]
				and not p:IsWater() and not p:IsMountain() and not p:IsImpassable() and not p:IsCity()
				and p:GetArea() == area
				and (p:GetNumUnits() == 0 or p == own) then
				local d = Map.PlotDistance(ux, uy, p:GetX(), p:GetY())
				if not best or d < bestDist or (d == bestDist and PlotBefore(p, best)) then
					best, bestDist = p, d
				end
			end
		end
	end
	if best then claimed[best:GetX() .. "," .. best:GetY()] = true end
	return best
end

-- FIX: PushMission(mission, data1, data2, flags, bAppend, bManual).
-- bAppend and bManual are BOOLEANS. The old code passed 0, which Lua treats as TRUE, so orders were
-- appended behind stale ones. false = replace the whole queue with this order.
-- attack = true adds MOVEFLAG_ATTACK so that moving onto an enemy city plot is an attack.
-- Returns true when the call itself did not error.
local function PushMoveTo(unit, x, y, attack)
	local flags = attack and Config.MOVEFLAG_ATTACK or 0
	local ok, err = pcall(function()
		unit:PushMission(MissionTypes.MISSION_MOVE_TO, x, y, flags, 0, 1)
	end)
	if not ok then print("[Conqueror] PushMission MOVE_TO failed: " .. tostring(err)) end
	return ok
end

--local RANGED_DAMAGE, MELEE_DAMAGE = 15, 10   -- city damage per unit per turn
--local CITY_DAMAGE_PERCENT = 10   -- % of the city's max HP, per unit per turn
-- % of a city's max HP removed per horde unit per turn

local function RushUnit(unit, targets)
	local t, dist = NearestTarget(unit, targets)
	if not t then return end

	local ranged = IsRangedUnit(unit)
	local want = ranged and GetUnitRange(unit) or 1

	-- already in position: attack the city
	if dist <= want then
		local city = t.plot:GetPlotCity()
		--local dmg = ranged and RANGED_DAMAGE or MELEE_DAMAGE
		--local dmg = math.floor(city:GetMaxHitPoints() * CITY_DAMAGE_PERCENT / 100)
		local owner = Players[city:GetOwner()]
		local percent = owner:IsHuman() and Config.CITY_DAMAGE_PERCENT_HUMAN
			or Config.CITY_DAMAGE_PERCENT_AI
		local dmg = math.floor(city:GetMaxHitPoints() * percent / 100)
		city:SetDamage(math.min(city:GetMaxHitPoints() - 1, city:GetDamage() + dmg))
		Log("Unit " .. unit:GetID() .. " ATTACKS " .. t.x .. "," .. t.y .. ", city damage now " .. city:GetDamage())

		local hp = city:GetMaxHitPoints() - city:GetDamage()
		if Config.CITY_CAPTURE_ENABLED and hp <= Config.CITY_CAPTURE_HP and HasAdjacentBarbarian(city) then
			local name, civ = CityName(city), CivName(Players[t.owner])
			if CaptureCity(Players[Cache.barbId], t) then
				Log("City " .. name .. " captured by barbarians")
				PostCaptureBanner(t.owner, civ, name, t.x, t.y)
				if Config.MESSAGE_CITY_CAPTURED ~= "" then
					Broadcast(Fill(Config.MESSAGE_CITY_CAPTURED, { CIV = civ, CITY = name }),
						Config.MESSAGE_CITY_CAPTURED_SUMMARY, t.owner, t.plot:GetX(), t.plot:GetY(), false)
				end
			end
		end

		return
	end

	-- otherwise jump up to one turn's movement toward the city
	local ux, uy = unit:GetX(), unit:GetY()
	local steps = math.floor(unit:MaxMoves() / GameDefines.MOVE_DENOMINATOR)
	local best, bestScore, bestWalk
	for dx = -steps, steps do
		for dy = -steps, steps do
			local p = Map.PlotXYWithRangeCheck(ux, uy, dx, dy, steps)
			if p and not p:IsWater() and not p:IsMountain() and not p:IsImpassable()
				and not p:IsCity() and p:GetArea() == t.area and p:GetNumUnits() == 0 then
				local score = math.abs(Map.PlotDistance(t.x, t.y, p:GetX(), p:GetY()) - want)
				local walk = Map.PlotDistance(ux, uy, p:GetX(), p:GetY())
				if not best or score < bestScore
					or (score == bestScore and (walk < bestWalk or (walk == bestWalk and PlotBefore(p, best)))) then
					best, bestScore, bestWalk = p, score, walk
				end
			end
		end
	end

	if best and bestScore < math.abs(dist - want) then
		unit:SetXY(best:GetX(), best:GetY())
		Log("Unit " .. unit:GetID() .. " moved " .. ux .. "," .. uy .. " -> " .. best:GetX() .. "," .. best:GetY())

		if Map.PlotDistance(t.x, t.y, best:GetX(), best:GetY()) <= want then
			RushUnit(unit, targets)   -- now in range, so this call attacks
		end

	else
		Log("Unit " .. unit:GetID() .. " has no better tile from " .. ux .. "," .. uy)
	end
end

-- Ranged units go first so the city is already worn down when the melee units arrive.
-- Unit IDs are collected first and sorted; units are looked up again by ID because combat can kill them.
local function RushCities(barb, source)
	Log("RushCities called from " .. tostring(source) .. " on turn " .. tostring(Game.GetGameTurn()))

	if not Config.RUSH_ENABLED then Log("Rush: RUSH_ENABLED is false") return end
	if not Cache.horde then Log("Rush: horde promotion is nil (CrisisInvasion.sql not loaded?), nothing will move") return end

	local targets = BuildRushTargets()
	if #targets == 0 then
		Log("Rush: no target cities (no empire targeted yet, or RUSH_SCOPE excludes everything)")
		return
	end

	-- DIAG: census of the whole barbarian army, so we can see units that are NOT in the horde
	local total, combat, land, hordeCount = 0, 0, 0, 0
	local ranged, melee = {}, {}
	for unit in barb:Units() do
		total = total + 1
		if unit:IsCombatUnit() then
			combat = combat + 1
			if unit:GetDomainType() == DomainTypes.DOMAIN_LAND then
				land = land + 1
				if IsHorde(unit) then
					hordeCount = hordeCount + 1
					if IsRangedUnit(unit) then
						ranged[#ranged + 1] = unit:GetID()
					else
						melee[#melee + 1] = unit:GetID()
					end
				end
			end
		end
	end
	table.sort(ranged)
	table.sort(melee)
	Log("Rush: barbarian units total=" .. total .. " combat=" .. combat .. " land=" .. land
		.. " horde=" .. hordeCount .. " (ranged=" .. #ranged .. " melee=" .. #melee .. ")")
	if hordeCount == 0 and land > 0 then
		Log("Rush: WARNING land combat units exist but none carry the horde promotion " .. tostring(Config.HORDE_PROMOTION))
	end

	claimed = {}
	for pass = 1, 2 do
		local ids = (pass == 1) and ranged or melee
		for i = 1, #ids do
			local unit = barb:GetUnitByID(ids[i])
			if unit and not unit:IsDead() then
				local ok, err = pcall(RushUnit, unit, targets)
				if not ok then print("[Conqueror] Rush ERROR: " .. tostring(err)) end
			end
		end
	end
end

---------------------------------------------------------------------------
-- MAIN TICK  (once per game turn)
---------------------------------------------------------------------------
local function OnTick(turn)
	if Config.RESPECT_NO_BARBARIANS and Game.IsOption(GameOptionTypes.GAMEOPTION_NO_BARBARIANS) then return end
	local barb = Players[Cache.barbId]
	if not barb then return end
	--prevents razing
	StopRazing(barb)

	-- 1) which conquerors are still alive?  (killed OR captured counts as defeated)
	local alive = {}
	for i = 1, #State.conquerors do
		local rec = State.conquerors[i]
		local general = barb:GetUnitByID(rec.id)
		if general and not general:IsDead() then
			alive[#alive + 1] = rec
		elseif Config.MESSAGE_DEFEAT ~= "" then
			local victim = Players[rec.target]
			if victim then
				Broadcast(Fill(Config.MESSAGE_DEFEAT, { CIV = CivName(victim), NAME = rec.name }),
					Config.MESSAGE_DEFEAT_SUMMARY, rec.target, nil, nil, false)
			end
		end
	end
	-- the invasion has just been defeated (its last Conqueror died): start the cooldown
	if #State.conquerors > 0 and #alive == 0 and Config.INVASION_COOLDOWN_TURNS > 0 then
		State.cooldownUntil = turn + Config.INVASION_COOLDOWN_TURNS
		Log("Invasion defeated, no new invasion before turn " .. State.cooldownUntil)
	end
	State.conquerors = alive

	-- 2) cities that were worn down and have barbarians at the gate fall
	local okCap, errCap = pcall(ScanCityCaptures, barb)
	if not okCap then print("[Conqueror] City capture ERROR: " .. tostring(errCap)) end

	-- 3) warnings, reinforcements and successors for living conquerors
	local ahead = math.max(0, Config.WARN_TURNS_AHEAD)
	local interval = math.max(1, Config.REINFORCE_INTERVAL)
	local count = #State.conquerors            -- snapshot: new spawns are appended below
	for i = 1, count do
		local rec = State.conquerors[i]
		local general = barb:GetUnitByID(rec.id)
		local target = Players[rec.target]
		local age = turn - rec.turn

		if general and target then
			-- advance warning: reinforcements are coming
			if Config.MESSAGE_REINFORCE_WARNING ~= "" and (age + ahead) > 0 and (age + ahead) % interval == 0
				and CountNearbyBarbarians(barb, general) < Config.REINFORCE_BELOW then
				Broadcast(Fill(Config.MESSAGE_REINFORCE_WARNING, { CIV = CivName(target), NAME = rec.name, TURNS = ahead }),
					Config.MESSAGE_REINFORCE_SUMMARY, rec.target, nil, nil, WarnVictimOnly())
			end

			-- advance warning: another general is coming (once per general)
			if Config.SUCCESSOR_ENABLED and Config.MESSAGE_SUCCESSOR_WARNING ~= ""
				and not rec.succ and not rec.warnSucc
				and (age + ahead) > Config.SUCCESSOR_AFTER_TURNS
				and target:IsAlive() and target:GetNumCities() > 0
				and #State.conquerors < Config.MAX_ACTIVE_CONQUERORS then
				rec.warnSucc = true
				Broadcast(Fill(Config.MESSAGE_SUCCESSOR_WARNING, { CIV = CivName(target), NAME = rec.name, TURNS = ahead }),
					Config.MESSAGE_SUCCESSOR_SUMMARY, rec.target, nil, nil, WarnVictimOnly())
			end

			if age > 0 and age % interval == 0 then
				Reinforce(barb, general, target)
			end

			if Config.SUCCESSOR_ENABLED and not rec.succ and age > Config.SUCCESSOR_AFTER_TURNS then
				if not target:IsAlive() or target:GetNumCities() == 0 then
					rec.succ = true            -- nothing left to conquer
				elseif #State.conquerors < Config.MAX_ACTIVE_CONQUERORS then
					if SpawnConqueror(rec.target, true) then
						rec.succ = true
					elseif SpawnRetriesExhausted(rec.target) then
						rec.succ = true            -- no room anywhere: give up on this successor
					end
				end
			end
		end
	end

	-- 4) refresh the command bonus (this also strips it once the last Conqueror dies)
	UpdateAllBonuses(barb)

	-- 5) brand new target: only when no invasion is running anywhere
	-- (also blocked while the post-invasion cooldown runs; the countdown stays at 0 until it ends)
	if #State.conquerors > 0 or turn < State.cooldownUntil then
		for pid = 0, Cache.maxMajor - 1 do State.unhappy[pid] = 0 end
		return
	end

	local ranked, score = {}, {}
	for pid = 0, Cache.maxMajor - 1 do
		local p = Players[pid]
		if p and p:IsAlive() then
			ranked[#ranked + 1] = pid
			score[pid] = p:GetScore()
		end
	end
	table.sort(ranked, function(a, b)
		if score[a] ~= score[b] then return score[a] > score[b] end
		return a < b
	end)

	local isTop = {}
	for i = 1, math.min(Config.TOP_RANK_LIMIT, #ranked) do isTop[ranked[i]] = true end

	local candidates = {}
	for pid = 0, Cache.maxMajor - 1 do
		local p = Players[pid]
		local eligible = p and p:IsAlive()
			and not State.targeted[pid]
			and (isTop[pid] or (Config.INCLUDE_HUMANS and p:IsHuman()))
			and (Config.ANY_ERA or Cache.eligibleEras[p:GetCurrentEra()])
			and p:GetNumCities() >= Config.MIN_CITIES

		if eligible and p:GetExcessHappiness() < Config.HAPPINESS_THRESHOLD then
			local c = (State.unhappy[pid] or 0) + 1
			State.unhappy[pid] = c
			AnnounceCountdown(p, pid, c)
			if c >= Config.UNHAPPY_TURNS_REQUIRED then
				candidates[#candidates + 1] = pid
			end
		else
			State.unhappy[pid] = 0   -- recovered, or no longer eligible: countdown resets
		end
	end

	-- most miserable empire first, ties by player ID (deterministic)
	table.sort(candidates, function(a, b)
		local ua, ub = State.unhappy[a], State.unhappy[b]
		if ua ~= ub then return ua > ub end
		return a < b
	end)
	for i = 1, #candidates do
		if SpawnConqueror(candidates[i], false) then break end   -- one invasion only
		if SpawnRetriesExhausted(candidates[i]) then
			State.unhappy[candidates[i]] = 0   -- gave up: the countdown has to start over
		end
	end
end

---------------------------------------------------------------------------
-- TOP BAR STATUS  (icons next to the happiness icon, display only)
---------------------------------------------------------------------------
-- Works out what the LOCAL player should see and hands it to the TopPanel through
-- LuaEvents.ConquerorTopBarStatus(iconText, tooltipText). Both are "" when nothing applies,
-- so the icons only exist while their condition is true. It never changes game state.
local lastStatusKey = nil

local function WrapColor(color, text)
	if color and color ~= "" then return color .. text .. "[ENDCOLOR]" end
	return text
end

local function BuildTopBarStatus()
	local pid = Game.GetActivePlayer()
	local p = Players[pid]
	if not p or not p:IsAlive() or pid >= Cache.maxMajor then return "", "" end
	if Game.IsOption(GameOptionTypes.GAMEOPTION_NO_HAPPINESS) then return "", "" end

	local excess = p:GetExcessHappiness()
	local superThreshold = GameDefines.SUPER_UNHAPPY_THRESHOLD or -20
	local icons, tips = "", {}

	-- 1) Conqueror countdown running (and happiness still below the threshold right now)
	local c = State.unhappy[pid] or 0
	if c > 0 and excess < Config.HAPPINESS_THRESHOLD and Config.COUNTDOWN_ICON ~= "" then
		icons = icons .. " " .. WrapColor(Config.COUNTDOWN_ICON_COLOR, Config.COUNTDOWN_ICON)
		tips[#tips + 1] = Fill(Config.TOOLTIP_COUNTDOWN, {
			TURNS = math.max(0, Config.UNHAPPY_TURNS_REQUIRED - c),
			THRESHOLD = Config.HAPPINESS_THRESHOLD,
		})
	end

	-- 2) Super unhappy threshold crossed
	if excess <= superThreshold and Config.SUPER_UNHAPPY_ICON ~= "" then
		icons = icons .. " " .. WrapColor(Config.SUPER_UNHAPPY_ICON_COLOR, Config.SUPER_UNHAPPY_ICON)
		tips[#tips + 1] = Fill(Config.TOOLTIP_SUPER_UNHAPPY, {
			REVOLT = Config.SUPER_UNHAPPY_REVOLT_TURNS,
			SUPER = superThreshold,
		})
	end

	return icons, table.concat(tips, "[NEWLINE][NEWLINE]")
end

local function PublishTopBarStatus(force)
	if not Config.TOPBAR_ENABLED then return end
	if not Cache.ready then return end   -- wait for the turn tick to initialise; never Init() from a UI event
	local ok, icon, tip = pcall(BuildTopBarStatus)
	if not ok then print("[Conqueror] TopBar status ERROR: " .. tostring(icon)) return end
	local key = icon .. "|" .. tip
	if not force and key == lastStatusKey then return end
	lastStatusKey = key
	local ok2, err = pcall(function() LuaEvents.ConquerorTopBarStatus(icon, tip) end)
	if not ok2 then print("[Conqueror] ConquerorTopBarStatus failed: " .. tostring(err)) end
end

local lastRushTurn = -1       -- not saved: re-issuing the orders after a reload is harmless
local ticksSinceBarbTurn = 0  -- FIX/DIAG: game turns that started without PlayerDoTurn firing for the barbarians

local function RunRush(source)
	if Config.RESPECT_NO_BARBARIANS and Game.IsOption(GameOptionTypes.GAMEOPTION_NO_BARBARIANS) then return end
	local barb = Players[Cache.barbId]
	if not barb then return end
	local ok, err = pcall(RushCities, barb, source)
	if not ok then print("[Conqueror] Rush ERROR: " .. tostring(err)) end
end

local function OnPlayerDoTurn(iPlayer)
	local turn = Game.GetGameTurn()
	Init()
	if turn == State.lastTurn then return end
	State.lastTurn = turn

	local ok, err = pcall(OnTick, turn)
	if not ok then print("[Conqueror] ERROR: " .. tostring(err)) end
	RunRush("turn tick")
	SaveState()
	PublishTopBarStatus(true)
end

GameEvents.PlayerDoTurn.Add(OnPlayerDoTurn)

-- keeps the command bonus correct while barbarians (and the Conqueror) move
local function OnUnitSetXY(iPlayer, iUnit)
	if iPlayer ~= GameDefines.BARBARIAN_PLAYER then return end
	Init()
	if #State.conquerors == 0 then return end
	local barb = Players[iPlayer]
	local unit = barb:GetUnitByID(iUnit)
	if not unit then return end
	for i = 1, #State.conquerors do
		if State.conquerors[i].id == iUnit then
			UpdateAllBonuses(barb)   -- the general moved: everyone's distance changed
			return
		end
	end
	UpdateBonus(barb, unit)
end

GameEvents.UnitSetXY.Add(OnUnitSetXY)
-- keep the icons in sync with happiness changes during the turn (only re-sends when something changed)
Events.SerialEventGameDataDirty.Add(function() PublishTopBarStatus(false) end)
Events.ActivePlayerTurnStart.Add(function() PublishTopBarStatus(true) end)