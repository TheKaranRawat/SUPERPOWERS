-------------------------------------------------
-- War Exhaustion (gameplay script) - VMC / synced-events version
--
-- A civ that DECLARES a war on another major civ starts at START_VALUE exhaustion. The value
-- drops once per turn (on the attacker's own turn). At 0 the war is ended with a peace treaty.
-- Policies / techs can make it drop faster or slower (see MODIFIERS).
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
	BASE_DECAY             = 2.5,  -- points lost per attacker turn (before MODIFIERS)
	MIN_DECAY              = 0.5,  -- decay never drops below this, however many slow-down bonuses stack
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
	--{ policy = "POLICY_MOBILIZATION",      decay = -0.25 },
	{ policy = "POLICY_FREE_SPEECH",       decay =  0.25 },
	{ tech   = "TECH_MILITARY_SCIENCE",    decay = -0.25 },
	{ tech   = "TECH_RADIO",               decay =  0.25 },
	{ tech   = "TECH_INTERNET",            decay =  0.25 },
}

-------------------------------------------------
-- Internals
-------------------------------------------------
local KEY_WARS, KEY_COOLDOWNS, KEY_ENDED, KEY_MODS = "WX_W", "WX_C", "WX_E", "WX_M"
local MAX_MAJOR = (GameDefines and GameDefines.MAX_MAJOR_CIVS) or 22

-- g_Wars      = array of { a = attackerTeam, d = defenderTeam, x = exhaustion (tenths), lt = last tick turn }
-- g_Cooldowns = array of { a = attackerTeam, d = defenderTeam, untilTurn = first turn re-declaring is allowed }
-- g_Ended     = array of { a, d, turn } - "this war ended by exhaustion" notices the UI reads
local g_Wars, g_Cooldowns, g_Ended = {}, {}, {}
local g_Written = {}          -- last string written per key (skips redundant writes)
local g_Mods = nil            -- resolved MODIFIERS (built on first use)
local g_CleanTurn = -1        -- last turn the once-per-turn cleanup ran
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
		}
		for _, key in ipairs({ KEY_WARS, KEY_COOLDOWNS, KEY_ENDED, KEY_MODS }) do   -- fixed order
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

	if stillAtWar and not TryMakePeace(a, d) then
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
-- Once-per-turn housekeeping (idempotent, depends only on game state)
-------------------------------------------------
local function Cleanup(turn)
	local dirty = false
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
-- Start-up (every registration is protected, so a missing event cannot abort the script)
-------------------------------------------------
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