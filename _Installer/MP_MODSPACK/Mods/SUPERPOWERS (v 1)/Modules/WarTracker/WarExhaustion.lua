-------------------------------------------------
-- War Exhaustion (gameplay script) - VMC / synced-events version
--
-- A civ that DECLARES a war on another major civ starts at START_VALUE exhaustion. The value
-- drops once per turn (on the attacker's own turn). At 0 the war is ended with a peace treaty.
-- Policies / techs can make it drop faster or slower (see MODIFIERS).
-- City captures and unit losses between the two sides also lower it (see CFG). A war pushed to 0
-- that way ends at the start of the attacker's next turn, never in the middle of combat.
--
-- REQUIRES (for the synced path): a DLL with GameEvents.DeclareWar / MakePeace
-- (VMC / Community Patch) and CustomModOptions EVENTS_WAR_AND_PEACE = 1, e.g. in an SQL file:
--     UPDATE CustomModOptions SET Value=1 WHERE Name='EVENTS_WAR_AND_PEACE';
--
-- Multiplayer / save safety:
--   * Runs identically on every machine: no randomness, no UI state, no Game.GetActivePlayer().
--   * War/peace tracking is driven by the DLL's synchronous GameEvents, which also say who the
--     aggressor is (bAggressor), so no "team1 = declarer" guess is needed.
--   * All state lives in one in-memory table that is mirrored into the save file
--     (Modding.OpenSaveData) whenever it changes, and re-loaded when the script starts
--     (lazily, on the first event, if the save database is not ready at load time).
--   * Everything that changes the game (ticking, MakePeace) loops over ARRAYS in insertion
--     order, never over pairs(), so every client processes wars in the same order.
--   * Values are whole numbers (tenths of a point), so there is no floating-point drift.
--   * The UI (WarTracker) only READS the saved values; it never writes anything.
--   * Every handler and every engine call is wrapped in pcall, so a Lua error is logged
--     instead of propagating.
-------------------------------------------------

local CFG = {
	START_VALUE            = 100,  -- exhaustion (in points) when an offensive war is declared
	                               --   (stored internally in tenths: 100 points = 1000)
	BASE_DECAY             = 3,  -- points lost per attacker turn (before MODIFIERS)
	MIN_DECAY              = 0.5,  -- decay never drops below this, however many slow-down bonuses stack
	-- Extra reductions, in points (one decimal place at most: 0.5, 1.5, ...). 0 = off.
	-- "Attacker" = the civ that declared the war, "defender" = its target. The amount is always
	-- taken off that war's single exhaustion value.
	CAPTURE_BY_ATTACKER    = 30,   -- attacker captures a city from the defender
	CAPTURE_BY_DEFENDER    = 15,   -- defender captures (or retakes) a city from the attacker
	CITY_CAPTURE_COOLDOWN  = 5,    -- after a capture counts, the same city counts again only this many
	                               --   turns later (either side). 0 = no cooldown
	CAPTURE_ALERT          = true, -- notify a human player when their capture lowers war exhaustion
	ATTACKER_UNIT_LOST     = 1.0,  -- attacker loses a unit to the defender
	DEFENDER_UNIT_LOST     = 0,    -- defender loses a unit to the attacker
	COUNT_CIVILIAN_LOSSES  = false,-- false = only units with combat / ranged strength count

	REDECLARE_COOLDOWN     = 10,   -- "war weariness memory": after an exhaustion peace, re-declaring on the
	                               --   same civ within this many turns starts with LESS than START_VALUE
	                               --   (proportional to the turns elapsed, so an instant re-declare starts at
	                               --   ~0 and ends again on the attacker's next turn). 0 = always start at full.
	                               --   Also blocks the declaration outright via GameEvents.PlayerCanDeclareWar
	                               --   (VMC/CP, needs EVENTS_WAR_AND_PEACE).
	IGNORE_PACT_JOINERS    = true, -- civs dragged in by a defensive pact are not "attackers"
	USE_SYNCED_EVENTS      = true, -- true  = track wars with GameEvents.DeclareWar / MakePeace (VMC / CP)
	                               -- false = fall back to Events.WarStateChanged (vanilla DLL)
	FIRST_TEAM_IS_DECLARER = true, -- fallback mode only: WarStateChanged(team1, team2): team1 = declarer
	DEBUG                  = false,-- print a state line after every change; diff the logs of two
	                               --   multiplayer clients to prove they are in sync.
	                               --   TIP: with DEBUG on, check that a human declaration logs
	                               --   "war declared <human>><target>" and test a defensive pact.
}

-- decay > 0  = exhaustion drains FASTER (war weariness: peace-loving institutions)
-- decay < 0  = exhaustion drains SLOWER (militarised institutions)
-- Units are points per turn. Use { policy = "POLICY_..." } or { tech = "TECH_..." }.
-- Policies count when ADOPTED; techs count when researched by the attacker's team.
-- Entries whose ID does not exist in your game are skipped (a line is printed to the log).
-- NOTE: values are stored in TENTHS of a point, so use at most ONE decimal place
--       (0.25 cannot be represented and would be rounded to 0.3).
local MODIFIERS = {
	--{ policy = "POLICY_PROFESSIONAL_ARMY", decay = -0.25 },
	--{ policy = "POLICY_MILITARY_CASTE",    decay = -0.25 },
	{ policy = "POLICY_MOBILIZATION",      decay = -0.25 },
	--{ policy = "POLICY_FREE_SPEECH",       decay =  0.25 },
	{ tech   = "TECH_MILITARY_SCIENCE",    decay = -0.25 },
	{ tech   = "TECH_RADIO",               decay =  0.5 },
	{ tech   = "TECH_INTERNET",            decay =  0.5 },
}

-- Techs that INCREASE the capture / unit-loss reductions set in CFG. Checked on the ATTACKER's
-- team (it is their war exhaustion), including for CAPTURE_BY_DEFENDER. Bonuses are in points,
-- stack with each other, and take one decimal place at most. Leave out any you do not want.
local TECH_BONUSES = {
	{ tech = "TECH_DYNAMITE",        CAPTURE_BY_ATTACKER = 2, CAPTURE_BY_DEFENDER = 2, ATTACKER_UNIT_LOST = 0.5 },
	{ tech = "TECH_RADIO",           CAPTURE_BY_ATTACKER = 3, CAPTURE_BY_DEFENDER = 3, ATTACKER_UNIT_LOST = 0.5 },
	{ tech = "TECH_NUCLEAR_FISSION", CAPTURE_BY_ATTACKER = 5, CAPTURE_BY_DEFENDER = 5, ATTACKER_UNIT_LOST = 1.0 },
}

-------------------------------------------------
-- Internals
-------------------------------------------------
local KEY_WARS, KEY_COOLDOWNS, KEY_ENDED, KEY_MODS = "WX_W", "WX_C", "WX_E", "WX_M"
local KEY_CITIES = "WX_CC"
local KEY_KILLS = "WX_K"
local KEY_EVENTS = "WX_V"      -- war event log the UI lists (captures + attacker losses)
local MAX_MAJOR = (GameDefines and GameDefines.MAX_MAJOR_CIVS) or 22

-- g_Wars      = array of { a = attackerTeam, d = defenderTeam, x = exhaustion (tenths), lt = last tick turn }
-- g_Cooldowns = array of { a = attackerTeam, d = defenderTeam, untilTurn = first turn re-declaring is allowed }
-- g_Ended     = array of { a, d, turn } - "this war ended by exhaustion" notices the UI reads
local g_Wars, g_Cooldowns, g_Ended = {}, {}, {}
-- g_CityCds   = array of { a = cityX, d = cityY, untilTurn = first turn a capture counts again }
local g_CityCds = {}
-- g_Kills     = array of { a = killerPlayer, d = victimPlayer, n = units killed } the UI reads
local g_Kills = {}
-- War event log, display only. Amounts are the change to the attacker's exhaustion in tenths (<= 0).
-- g_Captures = array of { a, d = war pair, turn, amount, city = name key }, oldest first
-- g_Losses   = array of { a, d = war pair, n = attacker units lost, amount = running total }
local g_Captures, g_Losses = {}, {}
local g_Written = {}          -- last string written per key (skips redundant writes)
local g_Mods = nil            -- resolved MODIFIERS (built on first use)
local g_CleanTurn = -1        -- last turn the once-per-turn cleanup ran
-- The DLL can report one death twice (delayed, then final), so remember what was counted
local g_Counted = {}
local g_Db = nil
local g_Loaded = false        -- true once the save data has been read (or the DB is known to be empty)
local ResolveModifiers        -- defined below

local function Dbg(msg)
	if CFG.DEBUG then print("[WarExhaustion] " .. msg) end
end

-- Round half away from zero, so +x and -x convert symmetrically.
local function ToTenths(v)
	if v >= 0 then return math.floor(v * 10 + 0.5) end
	return -math.floor(-v * 10 + 0.5)
end

-- Lua treats 0 as true, and the DLL may pass booleans as numbers
local function IsFalse(v) return v == nil or v == false or v == 0 end

-- Runs fn, logs (instead of propagating) any Lua error, returns fn's result
local function Safe(name, fn)
	return function(...)
		local ok, r = pcall(fn, ...)
		if not ok then
			print("[WarExhaustion] ERROR in " .. name .. ": " .. tostring(r))
			return nil
		end
		return r
	end
end

-------------------------------------------------
-- Save data
-------------------------------------------------
local function GetDB()
	if g_Db == nil then
		local ok, db = pcall(function() return Modding.OpenSaveData() end)
		if ok and db then g_Db = db end
	end
	return g_Db
end

local function SerializeWars()
	local t = {}
	for i = 1, #g_Wars do
		local w = g_Wars[i]
		t[i] = string.format("%d:%d:%d:%d", w.a, w.d, w.x, w.lt)
	end
	return table.concat(t, ";")
end

local function SerializeTriples(list, third)
	local t = {}
	for i = 1, #list do
		local e = list[i]
		t[i] = string.format("%d:%d:%d", e.a, e.d, e[third])
	end
	return table.concat(t, ";")
end

local function SerializeEvents()
	local t = {}
	for i = 1, #g_Captures do
		local c = g_Captures[i]
		t[#t + 1] = string.format("C,%d,%d,%d,%d,%s", c.a, c.d, c.turn, c.amount, c.city)
	end
	for i = 1, #g_Losses do
		local l = g_Losses[i]
		t[#t + 1] = string.format("L,%d,%d,%d,%d", l.a, l.d, l.n, l.amount)
	end
	return table.concat(t, ";")
end

-- a bad log entry must not stop the war state from being saved
local function SafeEvents()
	local ok, s = pcall(SerializeEvents)
	return ok and s or ""
end

-- The active decay rules, published so the UI can explain the numbers:
--   "B=<base>;M=<minimum>;P:POLICY_X:<delta>;T:TECH_Y:<delta>"   (all in tenths of a point per turn)
-- Only modifiers whose IDs exist in this game are listed, so the UI list always matches reality.
local function SerializeMods()
	if g_Mods == nil then ResolveModifiers() end
	local t = { "B=" .. ToTenths(CFG.BASE_DECAY), "M=" .. ToTenths(CFG.MIN_DECAY) }
	for i = 1, #g_Mods do
		local m = g_Mods[i]
		t[#t + 1] = string.format("%s:%s:%d", (m.kind == "policy") and "P" or "T", m.name, m.d)
	end
	return table.concat(t, ";")
end

-- Never throws: any failure is logged and the game simply keeps its in-memory state.
local function Save()
	local ok, err = pcall(function()
		local db = GetDB()
		if not db then return end
		local values = {
			[KEY_WARS]      = SerializeWars(),
			[KEY_COOLDOWNS] = SerializeTriples(g_Cooldowns, "untilTurn"),
			[KEY_ENDED]     = SerializeTriples(g_Ended, "turn"),
			[KEY_MODS]      = SerializeMods(),
			[KEY_CITIES]    = SerializeTriples(g_CityCds, "untilTurn"),
			[KEY_KILLS]     = SerializeTriples(g_Kills, "n"),
			[KEY_EVENTS]    = SafeEvents(),
		}
		for _, key in ipairs({ KEY_WARS, KEY_COOLDOWNS, KEY_ENDED, KEY_MODS, KEY_CITIES, KEY_KILLS, KEY_EVENTS }) do   -- fixed order
			local v = values[key]
			if v ~= g_Written[key] then
				local ok2 = pcall(function() db.SetValue(key, v) end)
				if ok2 then g_Written[key] = v end
			end
		end
	end)
	if not ok then
		print("[WarExhaustion] ERROR in Save: " .. tostring(err))
	end
end

local function ReadKey(db, key)
	local ok, v = pcall(function() return db.GetValue(key) end)
	if ok and type(v) == "string" then return v end
	return nil
end

-- Returns true if the save database was reachable (data read, or nothing stored yet).
-- If it is not reachable, in-memory state is left untouched so that a later retry cannot
-- wipe changes made in the meantime.
local function Load()
	local db = GetDB()
	if not db then return false end

	g_Wars, g_Cooldowns, g_Ended = {}, {}, {}
	local sw = ReadKey(db, KEY_WARS)
	if sw then
		for a, d, x, lt in string.gmatch(sw, "(%d+):(%d+):(%-?%d+):(%d+)") do
			g_Wars[#g_Wars + 1] = { a = tonumber(a), d = tonumber(d), x = tonumber(x), lt = tonumber(lt) }
		end
	end
	local sc = ReadKey(db, KEY_COOLDOWNS)
	if sc then
		for a, d, u in string.gmatch(sc, "(%d+):(%d+):(%d+)") do
			g_Cooldowns[#g_Cooldowns + 1] = { a = tonumber(a), d = tonumber(d), untilTurn = tonumber(u) }
		end
	end
	local se = ReadKey(db, KEY_ENDED)
	if se then
		for a, d, t in string.gmatch(se, "(%d+):(%d+):(%d+)") do
			g_Ended[#g_Ended + 1] = { a = tonumber(a), d = tonumber(d), turn = tonumber(t) }
		end
	end
	g_CityCds = {}
	local scc = ReadKey(db, KEY_CITIES)
	if scc then
		for x, y, u in string.gmatch(scc, "(%d+):(%d+):(%d+)") do
			g_CityCds[#g_CityCds + 1] = { a = tonumber(x), d = tonumber(y), untilTurn = tonumber(u) }
		end
	end
	g_Written[KEY_CITIES] = scc
	g_Kills = {}
	local sk = ReadKey(db, KEY_KILLS)
	if sk then
		for a, d, n in string.gmatch(sk, "(%d+):(%d+):(%d+)") do
			g_Kills[#g_Kills + 1] = { a = tonumber(a), d = tonumber(d), n = tonumber(n) }
		end
	end
	g_Written[KEY_KILLS] = sk
	g_Captures, g_Losses = {}, {}
	local sv = ReadKey(db, KEY_EVENTS)
	for rec in string.gmatch(sv or "", "[^;]+") do
		local a, d, turn, amount, city = rec:match("^C,(%d+),(%d+),(%d+),(%-?%d+),(.*)$")
		if a then
			g_Captures[#g_Captures + 1] = { a = tonumber(a), d = tonumber(d), turn = tonumber(turn),
				amount = tonumber(amount), city = city }
		else
			local la, ld, n, total = rec:match("^L,(%d+),(%d+),(%d+),(%-?%d+)$")
			if la then
				g_Losses[#g_Losses + 1] = { a = tonumber(la), d = tonumber(ld), n = tonumber(n), amount = tonumber(total) }
			end
		end
	end
	g_Written[KEY_EVENTS] = sv
	g_Written[KEY_WARS], g_Written[KEY_COOLDOWNS], g_Written[KEY_ENDED] = sw, sc, se
	Dbg("loaded " .. #g_Wars .. " war(s)")
	return true
end

-- Lazy load: called at the start of every handler, so a save DB that was not ready
-- at script start is picked up as soon as it becomes available.
local function EnsureLoaded()
	if g_Loaded then return end
	if Load() then
		g_Loaded = true
		Save()   -- publish the modifier list even before the first war exists
	end
end

-------------------------------------------------
-- Lookups
-------------------------------------------------
local function IsMajorPlayer(p)
	return p ~= nil and p:IsAlive() and not p:IsMinorCiv() and not p:IsBarbarian()
end

-- set of team IDs that contain at least one living major civ
local function MajorTeamSet()
	local set = {}
	for pid = 0, MAX_MAJOR - 1 do
		local p = Players[pid]
		if IsMajorPlayer(p) then set[p:GetTeam()] = true end
	end
	return set
end

-- the lowest-ID living major civ on a team: the one whose turn ticks the team's wars and whose
-- policies are checked (deterministic and identical on every client)
local function LeaderOf(team)
	for pid = 0, MAX_MAJOR - 1 do
		local p = Players[pid]
		if IsMajorPlayer(p) and p:GetTeam() == team then return pid end
	end
	return nil
end

local function FindWar(a, d)
	for i = 1, #g_Wars do
		local w = g_Wars[i]
		if w.a == a and w.d == d then return i, w end
	end
	return nil
end

local function SetCooldown(a, d, untilTurn)
	for i = 1, #g_Cooldowns do
		local c = g_Cooldowns[i]
		if c.a == a and c.d == d then c.untilTurn = untilTurn return end
	end
	g_Cooldowns[#g_Cooldowns + 1] = { a = a, d = d, untilTurn = untilTurn }
end

local function Summary()
	local t = {}
	for i = 1, #g_Wars do
		local w = g_Wars[i]
		t[i] = w.a .. ">" .. w.d .. "=" .. w.x
	end
	return table.concat(t, " ")
end

-------------------------------------------------
-- Decay modifiers
-------------------------------------------------
function ResolveModifiers()
	g_Mods = {}
	for _, m in ipairs(MODIFIERS) do
		local kind, id
		if m.policy then
			kind, id = "policy", GameInfoTypes[m.policy]
		elseif m.tech then
			kind, id = "tech", GameInfoTypes[m.tech]
		end
		if id == nil then
			print("[WarExhaustion] modifier skipped (unknown ID): " .. tostring(m.policy or m.tech))
		else
			g_Mods[#g_Mods + 1] = { kind = kind, id = id, d = ToTenths(m.decay), name = m.policy or m.tech }
		end
	end
end

-- decay per turn (tenths) for a team, led by player `pid`
local function DecayTenths(pid, team)
	if g_Mods == nil then ResolveModifiers() end
	local decay = ToTenths(CFG.BASE_DECAY)
	local p = Players[pid]
	local t = Teams[team]
	for i = 1, #g_Mods do
		local m = g_Mods[i]
		if m.kind == "policy" then
			if p and p:HasPolicy(m.id) then decay = decay + m.d end
		else
			if t and t:IsHasTech(m.id) then decay = decay + m.d end
		end
	end
	local minDecay = ToTenths(CFG.MIN_DECAY)
	if decay < minDecay then decay = minDecay end
	return decay
end

-------------------------------------------------
-- Ending a war
-------------------------------------------------
-- Every precondition checked before the one engine call that changes diplomacy.
local function CanSafelyMakePeace(a, d)
	local ok, r = pcall(function()
		return a ~= d
			and Teams[a] ~= nil and Teams[d] ~= nil
			and Teams[a]:IsAlive() and Teams[d]:IsAlive()
			and Teams[a]:IsAtWar(d)
	end)
	return ok and r == true
end

-- false when the game rules lock this war (Always War, No Changing War/Peace, or the DLL says no)
local function PeaceAllowed(a, d)
	for _, option in ipairs({ "GAMEOPTION_ALWAYS_WAR", "GAMEOPTION_NO_CHANGING_WAR_PEACE" }) do
		local ok, on = pcall(function() return Game.IsOption(GameOptionTypes[option]) end)
		if ok and not IsFalse(on) then return false end
	end
	local ok, can = pcall(function() return Teams[a]:CanChangeWarPeace(d) end)
	return not (ok and IsFalse(can))   -- binding missing or errored: allow
end

local function TryMakePeace(a, d)
	if not CanSafelyMakePeace(a, d) then return false end
	-- the binding's optional arguments differ between builds, so try the short form first
	pcall(function() Teams[a]:MakePeace(d) end)
	local still = true
	local ok, r = pcall(function() return Teams[a]:IsAtWar(d) end)
	if ok then still = r end
	if still then
		pcall(function() Teams[a]:MakePeace(d, true, false) end)
		ok, r = pcall(function() return Teams[a]:IsAtWar(d) end)
		if ok then still = r end
	end
	return not still
end

local function EndWarByExhaustion(a, d, turn)
	-- locked war: leave it tracked at 0, so no engine call, notice or cooldown
	if not PeaceAllowed(a, d) then
		Dbg("T" .. turn .. " war " .. a .. ">" .. d .. " is locked, not making peace")
		return
	end

	local idx = FindWar(a, d)
	if idx then table.remove(g_Wars, idx) end

	-- Write the notice + cooldown BEFORE making peace: MakePeace raises the war/peace events and the
	-- UI looks for the notice when it handles them.
	local notice = { a = a, d = d, turn = turn }
	g_Ended[#g_Ended + 1] = notice
	if CFG.REDECLARE_COOLDOWN > 0 then SetCooldown(a, d, turn + CFG.REDECLARE_COOLDOWN) end
	Save()

	local stillAtWar = false
	local okWar, atWar = pcall(function() return Teams[a]:IsAtWar(d) end)
	if okWar then stillAtWar = atWar end

	-- crash trace (always on): if Lua.log ends on BEGIN, the game died inside MakePeace
	local tag = "[WarExhaustion] T" .. turn .. " MakePeace " .. a .. ">" .. d
	if stillAtWar then print(tag .. " BEGIN") end
	local failed = stillAtWar and not TryMakePeace(a, d)
	if stillAtWar then print(tag .. (failed and " FAILED" or " OK")) end

	if failed then
		-- peace refused: undo the notice and retry on the attacker's next turn
		print("[WarExhaustion] MakePeace failed for teams " .. a .. " / " .. d .. " - will retry next turn")
		for i = #g_Ended, 1, -1 do
			if g_Ended[i] == notice then table.remove(g_Ended, i) break end
		end
		for i = #g_Cooldowns, 1, -1 do
			local c = g_Cooldowns[i]
			if c.a == a and c.d == d then table.remove(g_Cooldowns, i) end
		end
		g_Wars[#g_Wars + 1] = { a = a, d = d, x = 1, lt = turn }
	end
	Save()
	Dbg("T" .. turn .. " war " .. a .. ">" .. d .. " ended by exhaustion")
end

-------------------------------------------------
-- Casualty tally (display only)
-------------------------------------------------
local function AddKill(killer, victim)
	for i = 1, #g_Kills do
		local k = g_Kills[i]
		if k.a == killer and k.d == victim then k.n = k.n + 1 return end
	end
	g_Kills[#g_Kills + 1] = { a = killer, d = victim, n = 1 }
end

-- Forgets the counts of pairs who are no longer at war, so the next war starts from zero.
-- team1 / team2 (optional): a pair that has just made peace.
local function PruneKills(team1, team2)
	local changed = false
	for i = #g_Kills, 1, -1 do
		local a, d = Players[g_Kills[i].a], Players[g_Kills[i].d]
		local drop = (a == nil or d == nil)
		if not drop then
			local ta, td = a:GetTeam(), d:GetTeam()
			if team1 then
				drop = (ta == team1 and td == team2) or (ta == team2 and td == team1)
			else
				drop = not Teams[ta]:IsAtWar(td)
			end
		end
		if drop then
			table.remove(g_Kills, i)
			changed = true
		end
	end
	return changed
end

-------------------------------------------------
-- War event log (display only)
-------------------------------------------------
-- The tracked war between two teams, whichever of them declared it (nil if none)
local function WarBetween(t1, t2)
	local _, w = FindWar(t1, t2)
	if not w then _, w = FindWar(t2, t1) end
	return w
end

local EVENTS_MAX_CAPTURES = 200   -- safety cap on the saved log (oldest entries are dropped)

local function LogCapture(w, removed, iX, iY)
	local plot = Map.GetPlot(iX, iY)
	local city = plot and plot:GetPlotCity()
	-- the name KEY is the same on every client; the UI translates it. ";" separates records.
	local name = string.gsub(city and city:GetNameKey() or "Unknown city", ";", " ")
	g_Captures[#g_Captures + 1] = { a = w.a, d = w.d, turn = Game.GetGameTurn(), amount = -removed, city = name }
	while #g_Captures > EVENTS_MAX_CAPTURES do table.remove(g_Captures, 1) end
end

local function LogLoss(w, removed)
	for i = 1, #g_Losses do
		local l = g_Losses[i]
		if l.a == w.a and l.d == w.d then
			l.n, l.amount = l.n + 1, l.amount - removed
			return
		end
	end
	g_Losses[#g_Losses + 1] = { a = w.a, d = w.d, n = 1, amount = -removed }
end

-- Display code must never interrupt the rules: any error is logged and swallowed
local function TryLog(fn, ...)
	local ok, err = pcall(fn, ...)
	if not ok then print("[WarExhaustion] ERROR in event log: " .. tostring(err)) end
end

-- Drops the log of wars that are no longer tracked, so the next war starts empty
local function PruneEvents()
	local changed = false
	for _, list in ipairs({ g_Captures, g_Losses }) do
		for i = #list, 1, -1 do
			if not FindWar(list[i].a, list[i].d) then
				table.remove(list, i)
				changed = true
			end
		end
	end
	return changed
end

-------------------------------------------------
-- Once-per-turn housekeeping (idempotent, depends only on game state)
-------------------------------------------------
local function Cleanup(turn)
	local dirty = PruneKills()
	if #g_Wars > 0 then
		local alive = MajorTeamSet()
		for i = #g_Wars, 1, -1 do
			local w = g_Wars[i]
			local atWar = false
			if Teams[w.a] and Teams[w.d] then
				local ok, r = pcall(function() return Teams[w.a]:IsAtWar(w.d) end)
				atWar = ok and r
			end
			if not (alive[w.a] and alive[w.d] and atWar) then
				table.remove(g_Wars, i)
				dirty = true
			end
		end
	end
	for i = #g_Ended, 1, -1 do
		if g_Ended[i].turn < turn - 2 then table.remove(g_Ended, i) dirty = true end
	end
	for i = #g_Cooldowns, 1, -1 do
		if g_Cooldowns[i].untilTurn <= turn then table.remove(g_Cooldowns, i) dirty = true end
	end
	for i = #g_CityCds, 1, -1 do
		if g_CityCds[i].untilTurn <= turn then table.remove(g_CityCds, i) dirty = true end
	end
	TryLog(function() if PruneEvents() then dirty = true end end)
	if dirty then Save() end
end

-------------------------------------------------
-- War / peace tracking (shared by the synced and the fallback event paths)
-------------------------------------------------
-- Is `decl` just being dragged into a war that `tgt` started (defensive pact)?
-- NOTE: relies on the original attacker's war already being tracked when the joiner's
-- event arrives. Test this with a pact (DEBUG = true).
local function IsPactJoiner(decl, tgt)
	for i = 1, #g_Wars do
		local w = g_Wars[i]
		if w.a == tgt and w.d ~= decl then
			local ok, pact = pcall(function() return Teams[decl]:IsDefensivePact(w.d) end)
			if ok and pact then return true end
		end
	end
	return false
end

-- any peace (treaty, our own MakePeace, conquest...) ends tracking of that pair
local function UntrackPair(team1, team2)
	local changed = false
	for i = #g_Wars, 1, -1 do
		local w = g_Wars[i]
		if (w.a == team1 and w.d == team2) or (w.a == team2 and w.d == team1) then
			table.remove(g_Wars, i)
			changed = true
		end
	end
	if PruneKills(team1, team2) then changed = true end
	TryLog(function() if PruneEvents() then changed = true end end)
	if changed then Save() end
end

-- `decl` team has declared war on `tgt` team
local function RegisterDeclaration(decl, tgt)
	if type(decl) ~= "number" or type(tgt) ~= "number" then return end
	if decl == tgt then return end

	local majors = MajorTeamSet()
	if not (majors[decl] and majors[tgt]) then return end        -- city-states / barbarians / dead teams
	if FindWar(decl, tgt) or FindWar(tgt, decl) then return end    -- already tracked, or a counter-declaration
	if CFG.IGNORE_PACT_JOINERS and IsPactJoiner(decl, tgt) then return end

	local turn = Game.GetGameTurn()
	local x = ToTenths(CFG.START_VALUE)

	-- re-declaring too soon after an exhaustion peace: start proportionally lower
	if CFG.REDECLARE_COOLDOWN > 0 then
		for i = 1, #g_Cooldowns do
			local c = g_Cooldowns[i]
			if c.a == decl and c.d == tgt and c.untilTurn > turn then
				local elapsed = turn - (c.untilTurn - CFG.REDECLARE_COOLDOWN)
				if elapsed < 0 then elapsed = 0 end
				x = math.floor(x * elapsed / CFG.REDECLARE_COOLDOWN)
				Dbg("re-declare " .. decl .. ">" .. tgt .. " only " .. elapsed .. " turn(s) after exhaustion peace: starts at " .. x)
				break
			end
		end
	end

	g_Wars[#g_Wars + 1] = { a = decl, d = tgt, x = x, lt = turn }
	Save()
	Dbg("T" .. turn .. " war declared " .. decl .. ">" .. tgt .. " | " .. Summary())
end

-------------------------------------------------
-- Events
-------------------------------------------------
local function OnPlayerDoTurn(iPlayer)
	EnsureLoaded()
	local turn = Game.GetGameTurn()
	if g_CleanTurn ~= turn then
		g_CleanTurn = turn
		g_Counted = {}
		Cleanup(turn)
	end
	if #g_Wars == 0 then return end

	local p = Players[iPlayer]
	if not IsMajorPlayer(p) then return end
	local team = p:GetTeam()

	local leaderChecked, isLeader = false, false
	local decay = nil
	local toEnd = nil
	local dirty = false

	for i = 1, #g_Wars do
		local w = g_Wars[i]
		if w.a == team and w.lt < turn then
			if not leaderChecked then
				leaderChecked = true
				isLeader = (LeaderOf(team) == iPlayer)
			end
			if not isLeader then break end
			decay = decay or DecayTenths(iPlayer, team)
			w.x  = w.x - decay
			w.lt = turn
			dirty = true
			if w.x <= 0 then
				w.x = 0
				toEnd = toEnd or {}
				toEnd[#toEnd + 1] = { w.a, w.d }
			end
		end
	end

	if dirty then Save() end
	if CFG.DEBUG and dirty then Dbg("T" .. turn .. " P" .. iPlayer .. " | " .. Summary()) end

	-- end wars AFTER the loop: MakePeace raises events that edit g_Wars
	if toEnd then
		for i = 1, #toEnd do
			EndWarByExhaustion(toEnd[i][1], toEnd[i][2], turn)
		end
	end
end

-- Synced path: GameEvents.DeclareWar(iPlayer, iAgainstTeam, bAggressor)
-- May fire once per team or once per player of the team; RegisterDeclaration ignores duplicates.
local function OnDeclareWarSynced(iPlayer, iAgainstTeam, bAggressor)
	EnsureLoaded()
	if IsFalse(bAggressor) then return end
	local p = Players[iPlayer]
	if p == nil or type(iAgainstTeam) ~= "number" then return end
	RegisterDeclaration(p:GetTeam(), iAgainstTeam)
end

-- Synced path: GameEvents.MakePeace(iPlayer, iAgainstTeam, bPacifier)
local function OnMakePeaceSynced(iPlayer, iAgainstTeam, bPacifier)
	EnsureLoaded()
	local p = Players[iPlayer]
	if p == nil or type(iAgainstTeam) ~= "number" then return end
	UntrackPair(p:GetTeam(), iAgainstTeam)
end

-- Fallback path (CFG.USE_SYNCED_EVENTS = false): vanilla Events.WarStateChanged(team1, team2, isAtWar)
local function OnWarStateChanged(team1, team2, isAtWar)
	if CFG.USE_SYNCED_EVENTS then return end   -- the synced events own the tracking
	EnsureLoaded()
	if type(team1) ~= "number" or type(team2) ~= "number" then return end
	if team1 == team2 then return end

	if IsFalse(isAtWar) then
		UntrackPair(team1, team2)
		return
	end

	if CFG.FIRST_TEAM_IS_DECLARER then
		RegisterDeclaration(team1, team2)
	else
		RegisterDeclaration(team2, team1)
	end
end

-- Hard lock on re-declaring too soon (VMC / CP: needs EVENTS_WAR_AND_PEACE).
-- The second argument is a TEAM id; anything unexpected is allowed through.
local function OnPlayerCanDeclareWar(iPlayer, iTargetTeam)
	EnsureLoaded()
	if type(iPlayer) ~= "number" or type(iTargetTeam) ~= "number" then return true end
	if #g_Cooldowns == 0 then return true end
	local p = Players[iPlayer]
	if p == nil then return true end
	local team, turn = p:GetTeam(), Game.GetGameTurn()
	for i = 1, #g_Cooldowns do
		local c = g_Cooldowns[i]
		if c.a == team and c.d == iTargetTeam and c.untilTurn > turn then return false end
	end
	return true
end

-------------------------------------------------
-- City captures and casualties
-------------------------------------------------
-- CFG[key] plus every TECH_BONUSES entry the team has researched, in tenths
local function ReductionTenths(key, team)
	local total = ToTenths(CFG[key])
	local t = Teams[team]
	for i = 1, #TECH_BONUSES do   -- fixed order
		local b = TECH_BONUSES[i]
		local id = GameInfoTypes[b.tech]
		if b[key] and id and t and t:IsHasTech(id) then total = total + ToTenths(b[key]) end
	end
	return total
end

-- Lowers the war between two teams. `actor` is the capturing team / the team that lost the unit.
-- Only changes the number: OnPlayerDoTurn makes the peace, because calling MakePeace while the
-- DLL is still resolving a capture or a combat is unsafe.
local function ReduceWar(actor, other, attackerKey, defenderKey, reason)
	local key = attackerKey
	local _, w = FindWar(actor, other)
	if not w then
		_, w = FindWar(other, actor)
		key = defenderKey
	end
	if not w then return false end
	local d = ReductionTenths(key, w.a)
	if d <= 0 or w.x <= 0 then return false end
	local before = w.x
	w.x = math.max(0, w.x - d)
	Save()
	Dbg("T" .. Game.GetGameTurn() .. " " .. reason .. " | " .. Summary())
	return math.min(d, before), w.x   -- tenths removed, tenths left
end

-- Sent to the capturing player. No local-player checks, so every client runs it the same way.
local function AlertCapture(player, oldOwner, iX, iY, removed, left)
	if not CFG.CAPTURE_ALERT or not player:IsHuman() then return end
	local plot = Map.GetPlot(iX, iY)
	local city = plot and plot:GetPlotCity()
	local name = city and city:GetName() or "a city"
	local text = "Capturing " .. name .. " from " .. oldOwner:GetCivilizationShortDescription()
		.. " lowered war exhaustion by " .. (removed / 10) .. " (" .. (left / 10) .. " left)."
	if left == 0 then
		text = text .. " Peace will follow at the start of the attacker's next turn."
	end
	player:AddNotification(NotificationTypes.NOTIFICATION_GENERIC, text, "War exhaustion fell", iX, iY)
end

-- GameEvents.CityCaptureComplete(oldOwner, isCapital, x, y, newOwner, population, isConquest, ...)
local function OnCityCaptured(iOldOwner, bCapital, iX, iY, iNewOwner, iPop, bConquest)
	EnsureLoaded()
	if IsFalse(bConquest) then return end   -- traded or gifted cities do not count
	local old, new = Players[iOldOwner], Players[iNewOwner]
	if old == nil or new == nil then return end
	local turn = Game.GetGameTurn()
	local war = WarBetween(new:GetTeam(), old:GetTeam())
	local index = nil
	for i = 1, #g_CityCds do
		local c = g_CityCds[i]
		if c.a == iX and c.d == iY then
			if c.untilTurn > turn then
				Dbg("T" .. turn .. " city " .. iX .. "," .. iY .. " on cooldown until T" .. c.untilTurn)
				if war then TryLog(LogCapture, war, 0, iX, iY) Save() end   -- listed, but costs nothing
				return
			end
			index = i
			break
		end
	end

	-- the cooldown starts only when a capture actually lowers a war
	local removed, left = ReduceWar(new:GetTeam(), old:GetTeam(), "CAPTURE_BY_ATTACKER", "CAPTURE_BY_DEFENDER", "city captured")
	if not removed then
		if war then TryLog(LogCapture, war, 0, iX, iY) Save() end
		return
	end
	if CFG.CITY_CAPTURE_COOLDOWN > 0 then
		g_CityCds[index or (#g_CityCds + 1)] = { a = iX, d = iY, untilTurn = turn + CFG.CITY_CAPTURE_COOLDOWN }
		Save()
	end
	if war then TryLog(LogCapture, war, removed, iX, iY) Save() end
	AlertCapture(new, old, iX, iY, removed, left)
end

-- GameEvents.UnitPrekill(owner, unitID, unitType, x, y, isDelay, byPlayer)
local function OnUnitPrekill(iOwner, iUnit, iUnitType, iX, iY, bDelay, iByPlayer)
	EnsureLoaded()
	-- disbands, upgrades, used-up great people etc. have no killer
	if type(iByPlayer) ~= "number" or iByPlayer < 0 or iByPlayer == iOwner then return end
	local owner, killer = Players[iOwner], Players[iByPlayer]
	if owner == nil or killer == nil then return end

	local info = GameInfo.Units[iUnitType]
	local military = info ~= nil and (info.Combat > 0 or info.RangedCombat > 0)
	if not military and not CFG.COUNT_CIVILIAN_LOSSES then return end

	local key = iOwner .. ":" .. iUnit
	if g_Counted[key] == Game.GetGameTurn() then return end
	g_Counted[key] = Game.GetGameTurn()

	-- the casualty display counts military units in every war, whoever declared it
	if military and Teams[owner:GetTeam()]:IsAtWar(killer:GetTeam()) then
		AddKill(iByPlayer, iOwner)
		Save()
	end

	local removed = ReduceWar(owner:GetTeam(), killer:GetTeam(), "ATTACKER_UNIT_LOST", "DEFENDER_UNIT_LOST", "unit lost")
	local _, war = FindWar(owner:GetTeam(), killer:GetTeam())   -- only if the unit's owner is the attacker
	if war then TryLog(LogLoss, war, removed or 0) Save() end
end

-------------------------------------------------
-- Start-up (every registration is protected, so a missing event cannot abort the script)
-------------------------------------------------
for _, b in ipairs(TECH_BONUSES) do
	if GameInfoTypes[b.tech] == nil then
		print("[WarExhaustion] tech bonus skipped (unknown ID): " .. tostring(b.tech))
	end
end

EnsureLoaded()   -- if the DB is not ready yet, the first event retries

local function Register(name, adder)
	local ok, err = pcall(adder)
	if not ok then
		print("[WarExhaustion] could not register " .. name .. ": " .. tostring(err))
	end
	return ok
end

Register("GameEvents.PlayerDoTurn", function()
	GameEvents.PlayerDoTurn.Add(Safe("PlayerDoTurn", OnPlayerDoTurn))
end)

Register("GameEvents.CityCaptureComplete", function()
	GameEvents.CityCaptureComplete.Add(Safe("CityCaptureComplete", OnCityCaptured))
end)

Register("GameEvents.UnitPrekill", function()
	GameEvents.UnitPrekill.Add(Safe("UnitPrekill", OnUnitPrekill))
end)

-- Events.WarStateChanged is not a synchronized event, so a network game always uses GameEvents
local okNet, isNet = pcall(function() return Game.IsNetworkMultiPlayer() end)
if okNet and not IsFalse(isNet) and not CFG.USE_SYNCED_EVENTS then
	print("[WarExhaustion] network game: USE_SYNCED_EVENTS forced on (needed to stay in sync)")
	CFG.USE_SYNCED_EVENTS = true
end

if CFG.USE_SYNCED_EVENTS then
	local okD = Register("GameEvents.DeclareWar", function()
		GameEvents.DeclareWar.Add(Safe("DeclareWar", OnDeclareWarSynced))
	end)
	local okP = Register("GameEvents.MakePeace", function()
		GameEvents.MakePeace.Add(Safe("MakePeace", OnMakePeaceSynced))
	end)
	if not (okD and okP) then
		print("[WarExhaustion] WARNING: synced war/peace events unavailable - wars will NOT be tracked. "
			.. "Check the DLL and EVENTS_WAR_AND_PEACE, or set USE_SYNCED_EVENTS = false.")
	end
end

-- Always registered; it does nothing while USE_SYNCED_EVENTS is true (so flipping the flag is enough)
Register("Events.WarStateChanged", function()
	Events.WarStateChanged.Add(Safe("WarStateChanged", OnWarStateChanged))
end)

if CFG.REDECLARE_COOLDOWN > 0 then
	local safeCanDeclare = Safe("PlayerCanDeclareWar", OnPlayerCanDeclareWar)
	local ok = Register("GameEvents.PlayerCanDeclareWar", function()
		GameEvents.PlayerCanDeclareWar.Add(function(iPlayer, iTargetTeam)
			local r = safeCanDeclare(iPlayer, iTargetTeam)
			if r == nil then return true end   -- on error, never block a declaration
			return r
		end)
	end)
	if not ok then
		Dbg("GameEvents.PlayerCanDeclareWar not available in this build - using the reduced-start rule only")
	end
end