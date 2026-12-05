-------------------------------------------------
-- War Exhaustion (gameplay script)
--
-- A civ that DECLARES a war on another major civ starts at START_VALUE exhaustion. The value
-- drops once per turn (on the attacker's own turn). At 0 the war is ended with a peace treaty.
-- Policies / techs can make it drop faster or slower (see MODIFIERS).
--
-- Multiplayer / save safety:
--   * Runs identically on every machine: no randomness, no UI state, no Game.GetActivePlayer().
--   * All state lives in one in-memory table that is mirrored into the save file
--     (Modding.OpenSaveData) whenever it changes, and re-loaded when the script starts.
--   * Everything that changes the game (ticking, MakePeace) loops over ARRAYS in insertion
--     order, never over pairs(), so every client processes wars in the same order.
--   * Values are whole numbers (tenths of a point), so there is no floating-point drift.
--   * The UI (WarTracker) only READS the saved values; it never writes anything.
-------------------------------------------------

local CFG = {
	START_VALUE            = 100,  -- exhaustion when an offensive war is declared
	BASE_DECAY             = 1.5,    -- points lost per attacker turn (before MODIFIERS)
	MIN_DECAY              = 0.5,  -- decay never drops below this, however many slow-down bonuses stack
	REDECLARE_COOLDOWN     = 10,   -- "war weariness memory": after an exhaustion peace, re-declaring on the
	                               --   same civ within this many turns starts with LESS than START_VALUE
	                               --   (proportional to the turns elapsed, so an instant re-declare starts at
	                               --   ~0 and ends again on the attacker's next turn). 0 = always start at full.
	                               --   Works on any DLL. If the build also has GameEvents.PlayerCanDeclareWar,
	                               --   the declaration is additionally blocked outright.
	IGNORE_PACT_JOINERS    = true, -- civs dragged in by a defensive pact are not "attackers"
	FIRST_TEAM_IS_DECLARER = true, -- WarStateChanged(team1, team2): team1 = declaring team (as WarTracker assumes)
	DEBUG                  = false,-- print a state line after every change; diff the logs of two
	                               --   multiplayer clients to prove they are in sync
}

-- decay > 0  = exhaustion drains FASTER (war weariness: peace-loving institutions)
-- decay < 0  = exhaustion drains SLOWER (militarised institutions)
-- Units are points per turn. Use { policy = "POLICY_..." } or { tech = "TECH_..." }.
-- Policies count when ADOPTED; techs count when researched by the attacker's team.
-- Entries whose ID does not exist in your game are skipped (a line is printed to the log).
local MODIFIERS = {
	{ policy = "POLICY_PROFESSIONAL_ARMY", decay = -0.25 },
	{ policy = "POLICY_MILITARY_CASTE",    decay = -0.25 },
	{ policy = "POLICY_MOBILIZATION",      decay = -0.25 },
	{ policy = "POLICY_FREE_SPEECH",       decay =  0.25 },
	{ tech   = "TECH_MILITARY_SCIENCE",    decay = -0.25 },
	{ tech   = "TECH_RADIO",               decay =  0.25 },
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
local ResolveModifiers      -- defined below

local function Dbg(msg)
	if CFG.DEBUG then print("[WarExhaustion] " .. msg) end
end

local function ToTenths(v) return math.floor(v * 10 + 0.5) end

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

local function Save()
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
			local ok = pcall(function() db.SetValue(key, v) end)
			if ok then g_Written[key] = v end
		end
	end
end

local function ReadKey(db, key)
	local ok, v = pcall(function() return db.GetValue(key) end)
	if ok and type(v) == "string" then return v end
	return nil
end

local function Load()
	g_Wars, g_Cooldowns, g_Ended = {}, {}, {}
	local db = GetDB()
	if not db then
		print("[WarExhaustion] WARNING: Modding.OpenSaveData unavailable - exhaustion will not survive save/load")
		return
	end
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
	for i = 1, #g_Mods do
		local m = g_Mods[i]
		if m.kind == "policy" then
			if p:HasPolicy(m.id) then decay = decay + m.d end
		else
			if Teams[team]:IsHasTech(m.id) then decay = decay + m.d end
		end
	end
	local floor = ToTenths(CFG.MIN_DECAY)
	if decay < floor then decay = floor end
	return decay
end

-------------------------------------------------
-- Ending a war
-------------------------------------------------
local function TryMakePeace(a, d)
	-- the binding's optional arguments differ between builds, so try the short form first
	pcall(function() Teams[a]:MakePeace(d) end)
	if Teams[a]:IsAtWar(d) then
		pcall(function() Teams[a]:MakePeace(d, true, false) end)
	end
	return not Teams[a]:IsAtWar(d)
end

local function EndWarByExhaustion(a, d, turn)
	local idx = FindWar(a, d)
	if idx then table.remove(g_Wars, idx) end

	-- Write the notice + cooldown BEFORE making peace: MakePeace raises WarStateChanged and the
	-- UI looks for the notice when it handles that event.
	g_Ended[#g_Ended + 1] = { a = a, d = d, turn = turn }
	if CFG.REDECLARE_COOLDOWN > 0 then SetCooldown(a, d, turn + CFG.REDECLARE_COOLDOWN) end
	Save()

	if Teams[a]:IsAtWar(d) and not TryMakePeace(a, d) then
		-- peace refused: undo the notice and retry on the attacker's next turn
		print("[WarExhaustion] MakePeace failed for teams " .. a .. " / " .. d .. " - will retry next turn")
		table.remove(g_Ended)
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
			if not (alive[w.a] and alive[w.d] and Teams[w.a]:IsAtWar(w.d)) then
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
-- Events
-------------------------------------------------
local function OnPlayerDoTurn(iPlayer)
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

-- Is `decl` just being dragged into a war that `tgt` started (defensive pact)?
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

local function OnWarStateChanged(team1, team2, isAtWar)
	if team1 == team2 then return end

	if not isAtWar then
		-- any peace (treaty, our own MakePeace, conquest...) ends tracking of that pair
		local changed = false
		for i = #g_Wars, 1, -1 do
			local w = g_Wars[i]
			if (w.a == team1 and w.d == team2) or (w.a == team2 and w.d == team1) then
				table.remove(g_Wars, i)
				changed = true
			end
		end
		if changed then Save() end
		return
	end

	local decl, tgt = team1, team2
	if not CFG.FIRST_TEAM_IS_DECLARER then decl, tgt = team2, team1 end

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

-- Optional hard lock (only used if the DLL has the PlayerCanDeclareWar event)
local function OnPlayerCanDeclareWar(iPlayer, iTargetTeam)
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
-- Start-up
-------------------------------------------------
Load()
GameEvents.PlayerDoTurn.Add(Safe("PlayerDoTurn", OnPlayerDoTurn))
Events.WarStateChanged.Add(Safe("WarStateChanged", OnWarStateChanged))

if CFG.REDECLARE_COOLDOWN > 0 then
	local ok = pcall(function()
		GameEvents.PlayerCanDeclareWar.Add(function(iPlayer, iTargetTeam)
			local ok2, r = pcall(OnPlayerCanDeclareWar, iPlayer, iTargetTeam)
			if ok2 then return r end
			return true
		end)
	end)
	if not ok then
		Dbg("GameEvents.PlayerCanDeclareWar not available in this build - using the reduced-start rule only")
	end
end