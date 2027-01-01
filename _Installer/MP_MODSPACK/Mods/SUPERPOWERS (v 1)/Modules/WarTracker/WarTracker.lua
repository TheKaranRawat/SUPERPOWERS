-------------------------------------------------
-- War Tracker
-- UI-only: reads game state and draws UI. It never changes game state, sends network
-- commands or uses randomness, so it cannot desync a multiplayer game.
-- Event-driven: no per-frame work except short timers (popup close, exhaustion toast) and
-- one-shot deferred jobs (refresh, save) that remove themselves when done.
-- War exhaustion is READ from the save data written by WarExhaustion.lua (never written here).
-- Stats are only computed when the popup opens (and once per turn while it is open).
-- The war groups and their casualty counters are stored in the save game's own save data
-- (key "WT_C<activePlayer>"), local to each client, so they survive save/load and never
-- touch the keys used by WarExhaustion.lua.
-------------------------------------------------
include("IconSupport")
include("InstanceManager")

-- Not a global in UI contexts; pull it from GameDefines (nil-safe fallback)
local MAX_CIV_PLAYERS = (GameDefines and GameDefines.MAX_CIV_PLAYERS) or 64
local MAX_TEAM_ID     = (GameDefines and GameDefines.MAX_TEAMS) or 64

local CFG = {
	MAX_CHIP_ICONS   = 5,    -- enemy icons shown on the bottom chip (overlapped)
	CLOSE_TIME       = 0.30, -- seconds the close animation runs
	TOAST_HOLD       = 6.0,  -- seconds the "war ended by exhaustion" toast stays before fading out
	CHIP_GAP         = 10,   -- vertical gap (px) between stacked war chips
	SHOW_CITY_STATES = false, -- false = hide city-state icons in the popup (their units/land/production
	                          --         are still counted in the stats, see next option)
	COUNT_CITY_STATES_IN_STATS = false, -- false = stats only count the major civs
}

-- Display multipliers (cosmetic scaling of the raw counts)
local MULT = {
	ARMY_OUR = 9873, ARMY_THEIR = 9874,
	NAVY_OUR = 1,    NAVY_THEIR = 1,
	PROD     = 2000,
	LAND     = 800,
	LOSS_OUR = 9873, LOSS_THEIR = 9874,
}

-- Fixed name pools; the pick is derived from the turn number (never Game.Rand)
local NAMES = {
	attacker  = { "The Iron Offensive", "March of Empires", "Campaign of Conquest", "The Gilded Gauntlet", "Crown & Cannon" },
	defender  = { "Defense of the Realm", "Hearth & Standard", "The Unbroken Line", "Banner Held High", "The Long Vigil" },
	ongoing   = { "Standing Hostilities", "The Uneasy Front", "Smoldering Frontiers" },
	coalition = { "The Grand Coalition", "Concert of Foes", "The Gathering Storm", "Pact of Ruin" },
}
-- Flavor text: one reason per war, picked from a hash of the war's start turn, role and first
-- enemy team. That makes it vary from war to war but identical on every client (no RNG used).
local REASONS = {
	attacker = {   -- "Declared in <year> <reason>."
		"to answer old insults with a single decisive blow",
		"so that our banners may fly over a greater destiny",
		"to break the old order and forge a mightier realm",
		"in the name of glory, which asks no permission",
		"to teach our rivals the price of underestimating us",
		"for honor, for empire, and for the pages of history",
		"to seize destiny before it slips from our grasp",
	},
	defender = {   -- "Declared upon us in <year> <reason>."
		"as envious empires gathered at our gates",
		"when rivals mistook our peace for weakness",
		"by foes who coveted what generations built",
		"in a bid to topple our throne and divide our lands",
		"as old treacheries finally came due",
		"when ambition cast its shadow over our borders",
	},
	ongoing = {    -- "Already raging by <year>, <reason>."
		"its origins lost in the smoke of a thousand campfires",
		"a feud older than the memory of our oldest scribes",
		"its cause forgotten, its fury undimmed",
		"a grudge that history refuses to bury",
	},
}

-- Each conflict: { id, role, turn, seed, enemyTeams = {[teamID]=true}, name, flavor, year, lossesOur, lossesTheir }
local g_Conflicts  = {}
local g_NextID     = 1
local g_OpenID     = nil   -- id of the conflict whose popup is open
local g_CloseTimer = 0

local ClosePopup, TogglePopup   -- defined below
local RequestUpdate          -- defined below (shared per-frame hook)

-------------------------------------------------
-- Error containment: every entry point (events, callbacks, update hook) runs through pcall so a
-- bug or an odd engine state can never take the whole UI context down. Logged at most 25 times.
-------------------------------------------------
local g_ErrCount = 0
local function LogError(tag, err)
	if g_ErrCount < 25 then
		g_ErrCount = g_ErrCount + 1
		print("WarTracker [" .. tostring(tag) .. "]: " .. tostring(err))
	end
end

local function Try(tag, fn, ...)
	local ok, a = pcall(fn, ...)
	if not ok then LogError(tag, a) end
	return ok, a
end

local function Safe(tag, fn, default)
	return function(...)
		local ok, a = pcall(fn, ...)
		if ok then return a end
		LogError(tag, a)
		return default
	end
end

local g_ChipIM  = InstanceManager:new("WarChip",    "ChipRoot",   Controls.ChipStack)
-- Popup geometry (must match WarTracker.xml). Coordinates are from the wrapper's top-left;
-- the visible panel starts MARGIN px in, so icons can float over its left/right edges.
local MARGIN, PANEL_W = 70, 440
local POP = { COL_X = { MARGIN + 10, MARGIN + PANEL_W - 10 }, COL_Y = 12 - 50, COL_H = 300 - 24,  -- civ icons straddle the edges (moved up 50)
              CS_X = { MARGIN + 80, MARGIN + 224 }, CS_W = 136, CS_Y = 254 }                       -- small city-state rows

-------------------------------------------------
-- Helpers
-------------------------------------------------
local function ActiveTeam() return Game.GetActiveTeam() end

-- True once a valid active player/team exists (guards early load, observers, reconnects)
local function Ready()
	local ap, at = Game.GetActivePlayer(), Game.GetActiveTeam()
	return ap ~= nil and ap >= 0 and Players[ap] ~= nil and at ~= nil and at >= 0 and Teams[at] ~= nil
end

local function IsRealPlayer(p)
	return p ~= nil and p:IsAlive() and not p:IsBarbarian()
end

local ICON_SIZES = { 256, 128, 80, 64, 48, 45, 32, 24 }
local g_IconWarned = false

-- Sets a civ icon at `size`; if the atlas has no such size, falls back to the nearest smaller
-- one, then a larger one. Returns the size actually used (nil if nothing worked).
local function SetCivIcon(ctrl, pid, size)
	local p = Players[pid]
	if not p then return nil end
	local civ = GameInfo.Civilizations[p:GetCivilizationType()]
	if not civ then return nil end

	local cands = {}
	for _, s in ipairs(ICON_SIZES) do if s <= size then cands[#cands + 1] = s end end
	for i = #ICON_SIZES, 1, -1 do if ICON_SIZES[i] > size then cands[#cands + 1] = ICON_SIZES[i] end end

	for _, sz in ipairs(cands) do
		local exists = true
		if IconLookup ~= nil then
			local ok, offset = pcall(IconLookup, civ.PortraitIndex, sz, civ.IconAtlas)
			exists = ok and offset ~= nil
		end
		if exists and IconHookup(civ.PortraitIndex, sz, civ.IconAtlas, ctrl) ~= false then
			return sz
		end
	end
	if not g_IconWarned then
		g_IconWarned = true
		print("WarTracker: no icon size found in atlas " .. tostring(civ.IconAtlas))
	end
	return nil
end

local function CountSet(t) local n = 0 for _ in pairs(t) do n = n + 1 end return n end

local function PickName(c)
	local pool = NAMES[c.role] or NAMES.ongoing
	if CountSet(c.enemyTeams) >= 3 then pool = NAMES.coalition end
	return pool[(c.turn % #pool) + 1]
end
-- In-game calendar year of a turn, e.g. "1250 AD" / "3000 BC" (nil if the API is unavailable)
local function YearString(turn)
	local ok, year = pcall(function()
		if Game.GetTurnYear ~= nil then return Game.GetTurnYear(turn) end
		if Game.GetGameTurnYear ~= nil then return Game.GetGameTurnYear() end
		return nil
	end)
	if not ok or type(year) ~= "number" then return nil end
	local n   = math.abs(year)
	local key = (year < 0) and "TXT_KEY_TIME_BC" or "TXT_KEY_TIME_AD"
	local str = Locale.ConvertTextKey(key, n)
	if string.find(str, "TXT_KEY", 1, true) then str = n .. ((year < 0) and " BC" or " AD") end
	return str
end

local function FlavorText(c)
	local pool = REASONS[c.role] or REASONS.ongoing
	-- two rounds of a Park-Miller step, then the middle bits: integer math that stays exact in
	-- Lua doubles and gives every client the same pick (no RNG is used)
	local r = ((c.seed or 1) * 48271) % 2147483647
	r = (r * 48271) % 2147483647
	local reason = pool[math.floor(r / 4096) % #pool + 1]
	local when = c.year or ("turn " .. c.turn)
	if c.role == "attacker" then return string.format("Declared in %s %s.", when, reason) end
	if c.role == "defender" then return string.format("Declared upon us in %s %s.", when, reason) end
	return string.format("Already raging by %s, %s.", when, reason)
end

local function FormatK(n, signed)
    local neg = n < 0
    n = math.floor(math.abs(n) + 0.5)

    local sign = ""
    if n > 0 then
        if neg then sign = "-" elseif signed then sign = "+" end
    elseif signed then
        sign = "+"
    end

    local s
    if n >= 1000000 then
        s = string.format("%.1fM", n / 1000000)
    elseif n >= 1000 then
        local k = math.floor(n / 100 + 0.5) / 10
        if k >= 1000 then s = "1M" else s = string.format("%.1fK", k) end
    else
        s = tostring(n)
    end
    s = s:gsub("%.0([KM])", "%1")   -- 2.0K -> 2K
    return sign .. s
end

-- Word-wraps into at most two centered lines (anything longer is folded into line two)
local function WrapTwoLines(text, maxChars)
	local lines, cur = {}, ""
	for word in string.gmatch(text, "%S+") do
		if cur == "" then cur = word
		elseif #cur + 1 + #word <= maxChars then cur = cur .. " " .. word
		else lines[#lines + 1] = cur; cur = word end
	end
	lines[#lines + 1] = cur
	if #lines > 2 then
		lines[2] = table.concat(lines, " ", 2)
		for i = #lines, 3, -1 do lines[i] = nil end
	end
	return lines[1] or "", lines[2] or ""
end

local function CivName(p)
	return Locale.ConvertTextKey(p:GetCivilizationShortDescriptionKey())
end

-- A side = every living player on the given teams + city-states allied to any of them
local function CollectSide(teamSet)
	local list, seen = {}, {}
	for pid = 0, MAX_CIV_PLAYERS - 1 do
		local p = Players[pid]
		if IsRealPlayer(p) and teamSet[p:GetTeam()] then
			list[#list + 1] = pid
			seen[pid] = true
		end
	end
	for pid = 0, MAX_CIV_PLAYERS - 1 do
		local p = Players[pid]
		if IsRealPlayer(p) and p:IsMinorCiv() and not seen[pid] then
			local ally = p:GetAlly()
			if ally ~= nil and ally >= 0 then
				local ap = Players[ally]
				if ap and teamSet[ap:GetTeam()] then
					list[#list + 1] = pid
					seen[pid] = true
				end
			end
		end
	end
	return list
end

-- Which side of conflict c does this player belong to? ("our" / "their" / nil)
-- "our" = our team (+ city-states allied to it); "their" = the conflict's enemy teams
-- (+ city-states allied to them). Anyone else (barbarians, third parties) is nil.
local function SideOfPlayer(c, pid)
	if pid == nil or pid < 0 then return nil end
	local p = Players[pid]
	if not p then return nil end
	local function sideFor(q)
		local t = q:GetTeam()
		if t == ActiveTeam() then return "our" end
		if c.enemyTeams[t] then return "their" end
	end
	local s = sideFor(p)
	if s then return s end
	if p:IsMinorCiv() then
		local ally = p:GetAlly()
		if ally ~= nil and ally >= 0 and Players[ally] then return sideFor(Players[ally]) end
	end
	return nil
end

local function TeamHasRealPlayers(team)
	for pid = 0, MAX_CIV_PLAYERS - 1 do
		local p = Players[pid]
		if IsRealPlayer(p) and p:GetTeam() == team then return true end
	end
	return false
end

-- True only for teams that contain a living major civ (not a city-state, not barbarians)
local function TeamHasMajorCiv(team)
	for pid = 0, MAX_CIV_PLAYERS - 1 do
		local p = Players[pid]
		if IsRealPlayer(p) and not p:IsMinorCiv() and p:GetTeam() == team then return true end
	end
	return false
end

local function FindByID(id)
	for _, c in ipairs(g_Conflicts) do if c.id == id then return c end end
end

-------------------------------------------------
-- Save data access (shared DB handle; opened lazily so an early/failed open is retried later)
-------------------------------------------------
local g_SaveDB = nil

local function OpenDB()
	if g_SaveDB == nil then
		local ok, db = pcall(function() return Modding.OpenSaveData() end)
		if ok and db then g_SaveDB = db end
	end
	return g_SaveDB
end

local function ReadSaved(key)
	local db = OpenDB()
	if db == nil then return nil end
	local ok, v = pcall(function() return db.GetValue(key) end)
	if ok and type(v) == "string" then return v end
	return nil
end

local function WriteSaved(key, value)
	local db = OpenDB()
	if db == nil then return false end
	local ok = pcall(function() db.SetValue(key, value) end)
	return ok
end

-------------------------------------------------
-- Persistence of the war groups + casualty counters
-- Format: "<ver>|<nextID>|<rec>;<rec>;..."  rec = id,role,turn,seed,lossesOur,lossesTheir,team+team+...
-- Name / year / flavour text are re-derived on load, so nothing locale-dependent is stored.
-- Stored per active player (hotseat-safe). Only written by this UI context, only into its own key.
-------------------------------------------------
local SAVE_PREFIX, SAVE_VERSION, SAVE_MAX_RECORDS = "WT_C", 1, 32
local ROLE_CODE = { attacker = "a", defender = "d", ongoing = "o" }
local CODE_ROLE = { a = "attacker", d = "defender", o = "ongoing" }

local g_Loaded    = false   -- true once state for g_SaveKey was restored (never save before that!)
local g_SaveKey   = nil
local g_LastSaved = nil     -- last string read from / written to the save data
local g_Dirty     = false

local function MarkDirty()
	g_Dirty = true
	if RequestUpdate then RequestUpdate() end
end

local function Serialize()
	local recs = {}
	for _, c in ipairs(g_Conflicts) do
		local teams = {}
		for t in pairs(c.enemyTeams) do teams[#teams + 1] = t end
		table.sort(teams)
		if #teams > 0 and #recs < SAVE_MAX_RECORDS then
			recs[#recs + 1] = string.format("%d,%s,%d,%d,%d,%d,%s",
				c.id, ROLE_CODE[c.role] or "o", c.turn, c.seed or 0,
				math.min(c.lossesOur or 0, 1000000000), math.min(c.lossesTheir or 0, 1000000000),
				table.concat(teams, "+"))
		end
	end
	return string.format("%d|%d|%s", SAVE_VERSION, g_NextID, table.concat(recs, ";"))
end

local function SaveConflicts()
	g_Dirty = false
	if not g_Loaded or g_SaveKey == nil then return end
	local s = Serialize()
	if s == g_LastSaved then return end
	-- never write an empty list over a slot that held nothing (e.g. data not readable yet)
	if #g_Conflicts == 0 and g_LastSaved == nil then return end
	if WriteSaved(g_SaveKey, s) then g_LastSaved = s end
end

-------------------------------------------------
-- War exhaustion (read-only view of what WarExhaustion.lua saved)
-- The gameplay script owns all exhaustion state; this UI only reads it, so it cannot desync.
-------------------------------------------------
local WX_KEY_WARS, WX_KEY_ENDED, WX_KEY_MODS = "WX_W", "WX_E", "WX_M"
local WX_GREEN, WX_AMBER = 0.50, 0.25   -- bar colour thresholds (fraction of the starting value)
local g_ChipInfos = {}                  -- one entry per chip currently on screen

-- { {a = attackerTeam, d = defenderTeam, x = exhaustion 0..100}, ... }
local function ReadWars()
	local out = {}
	local s = ReadSaved(WX_KEY_WARS)
	if s then
		for a, d, x in string.gmatch(s, "(%d+):(%d+):(%-?%d+):%d+") do
			out[#out + 1] = { a = tonumber(a), d = tonumber(d), x = tonumber(x) / 10 }
		end
	end
	return out
end

-- { {a, d, turn}, ... } wars the gameplay script ended because the attacker ran out of exhaustion
local function ReadEnded()
	local out = {}
	local s = ReadSaved(WX_KEY_ENDED)
	if s then
		for a, d, t in string.gmatch(s, "(%d+):(%d+):(%d+)") do
			out[#out + 1] = { a = tonumber(a), d = tonumber(d), turn = tonumber(t) }
		end
	end
	return out
end

local function TeamLeaderID(team)   -- first living major civ on a team
	for pid = 0, MAX_CIV_PLAYERS - 1 do
		local p = Players[pid]
		if IsRealPlayer(p) and not p:IsMinorCiv() and p:GetTeam() == team then return pid end
	end
	return nil
end

local function TeamCivName(team)
	local pid = TeamLeaderID(team)
	return pid and CivName(Players[pid]) or "Unknown"
end

-------------------------------------------------
-- Peace dove (read-only): asks each enemy AI whether it currently wants peace with us
-------------------------------------------------
local function WantsPeace(team)
	local pid = TeamLeaderID(team)
	if pid == nil or Players[pid]:IsHuman() then return false end
	local ok, r = pcall(function() return Players[pid]:IsWillAcceptPeaceWithPlayer(Game.GetActivePlayer()) end)
	if not ok then LogError("WantsPeace", r) end
	return ok and r == true
end

-- Shows/hides the dove on one chip and rebuilds info.tip (ApplyExhaustion then sets the tooltip)
local function ApplyPeace(info)
	local names = {}
	for team in pairs(info.c.enemyTeams) do
		if WantsPeace(team) then names[#names + 1] = TeamCivName(team) end
	end
	table.sort(names)
	info.tip = info.baseTip
	if #names > 0 then
		info.tip = info.tip .. "[NEWLINE][NEWLINE][ICON_PEACE] Wants peace:[NEWLINE]- " .. table.concat(names, "[NEWLINE]- ")
	end
	info.chip.PeaceIcon:SetHide(#names == 0)
end

-- Shows/hides the bar on one chip. Value shown = the LOWEST exhaustion among the attackers in
-- this conflict (the war ends when the first of them runs out). Only direct pairs count:
-- we attacked an enemy in this conflict, or an enemy in this conflict attacked us.
local function ApplyExhaustion(info, wars)
	local chip, me = info.chip, ActiveTeam()
	local best, lines = nil, nil
	for _, w in ipairs(wars) do
		local mine = (w.a == me and info.c.enemyTeams[w.d]) or (w.d == me and info.c.enemyTeams[w.a])
		if mine then
			if best == nil or w.x < best then best = w.x end
			lines = lines or {}
			lines[#lines + 1] = ((w.a == me) and "You" or TeamCivName(w.a)) .. ": " .. math.ceil(w.x)
		end
	end

	if best == nil then
		chip.ExhBox:SetHide(true)
		chip.ChipButton:SetToolTipString(info.tip)
		return
	end

	local frac = math.max(0, math.min(1, best / 100))
	local fillW = math.max(1, math.floor(info.trackW * frac + 0.5))
	chip.ExhFillG:SetSizeVal(fillW, 10)
	chip.ExhFillA:SetSizeVal(fillW, 10)
	chip.ExhFillR:SetSizeVal(fillW, 10)
	chip.ExhFillG:SetHide(not (frac > WX_GREEN))
	chip.ExhFillA:SetHide(not (frac <= WX_GREEN and frac > WX_AMBER))
	chip.ExhFillR:SetHide(not (frac <= WX_AMBER))
	chip.ExhLabel:SetText(tostring(math.ceil(best)))
	chip.ExhBox:SetHide(false)
	chip.ChipButton:SetToolTipString(info.tip .. "[NEWLINE][NEWLINE]War exhaustion (attacker):[NEWLINE]- "
		.. table.concat(lines, "[NEWLINE]- "))
end

-------------------------------------------------
-- Exhaustion breakdown panel (shown above the war popup)
-- The decay rules come from the save data WarExhaustion.lua publishes (WX_M), so the list always
-- matches whatever policies/techs are configured there. Whether each one applies right now is
-- checked live against the attacker, so a freshly adopted policy shows up immediately.
-------------------------------------------------
local EXH_ROWS, EXH_ROW_H, EXH_MAX_MODS = 9, 18, 5
local EXH_MAX_CAPTURES = 5             -- newest captures listed one by one; older ones are summed
local g_ExhShown = false
local POPUP_EXTRA_H = CFG.SHOW_CITY_STATES and 30 or 0   -- room for the city-state icon rows
local POPUP_BASE_Y, EXH_WRAP_H = 110, 300   -- keep in sync with PopupWrap / ExhWrap in the XML

local function ReadMods()
	local m = { base = 20, min = 5, list = {} }   -- tenths of a point per turn
	local s = ReadSaved(WX_KEY_MODS)
	if s then
		m.base = tonumber(s:match("B=(%-?%d+)")) or m.base
		m.min  = tonumber(s:match("M=(%-?%d+)")) or m.min
		for kind, name, v in string.gmatch(s, "([PT]):([%w_]+):(%-?%d+)") do
			m.list[#m.list + 1] = { kind = kind, name = name, d = tonumber(v) }
		end
	end
	return m
end

local function ModName(md)
	local ok, text = pcall(function()
		local tbl = (md.kind == "P") and GameInfo.Policies or GameInfo.Technologies
		return Locale.ConvertTextKey(tbl[md.name].Description)
	end)
	if ok and type(text) == "string" and text ~= "" then return text end
	return md.name
end

local function ModActive(md, team, pid)
	local ok, r = pcall(function()
		local id = GameInfoTypes[md.name]
		if md.kind == "P" then return Players[pid]:HasPolicy(id) end
		return Teams[team]:IsHasTech(id)
	end)
	return ok and r == true
end

-- effect on the attacker's exhaustion per turn, tenths -> "+0.5" / "-2.0" (green = slows the loss)
local function Delta(tenths)
	local txt = string.format("%+.1f", tenths / 10)
	if tenths > 0 then return "[COLOR_POSITIVE_TEXT]" .. txt .. "[ENDCOLOR]" end
	if tenths < 0 then return "[COLOR_NEGATIVE_TEXT]" .. txt .. "[ENDCOLOR]" end
	return txt
end

-- the tracked attacker with the lowest exhaustion in this conflict (same rule as the chip)
local function LowestWarFor(c, wars)
	local me, best = ActiveTeam(), nil
	for _, w in ipairs(wars) do
		if (w.a == me and c.enemyTeams[w.d]) or (w.d == me and c.enemyTeams[w.a]) then
			if best == nil or w.x < best.x then best = w end
		end
	end
	return best
end

-- War events for one attacker/defender pair, from the log WarExhaustion.lua saves under "WX_V".
-- Records are separated by ";". Amounts are the signed change to the ATTACKER's exhaustion in
-- tenths of a point (-25 = lost 2.5, 50 = gained 5).
--   C,attackerTeam,defenderTeam,turn,amount,cityName      one per city capture, oldest first
--   L,attackerTeam,defenderTeam,unitsLost,totalAmount     one running total of the attacker's losses
-- City names must not contain ";".
local function ReadEvents(a, d)
	local captures, units, unitAmount = {}, 0, 0
	for rec in string.gmatch(ReadSaved("WX_V") or "", "[^;]+") do
		local ca, cd, turn, amount, city = rec:match("^C,(%d+),(%d+),(%d+),(%-?%d+),(.*)$")
		if ca then
			if tonumber(ca) == a and tonumber(cd) == d then
				captures[#captures + 1] = { turn = tonumber(turn), amount = tonumber(amount), city = city }
			end
		else
			local la, ld, n, total = rec:match("^L,(%d+),(%d+),(%d+),(%-?%d+)$")
			if la and tonumber(la) == a and tonumber(ld) == d then
				units, unitAmount = tonumber(n), tonumber(total)
			end
		end
	end
	return captures, units, unitAmount
end

-- Fills the left column (WAR EVENTS). A capture of a city that already changed hands earlier in
-- this war is listed as a recapture.
local function AddEventRows(rows, w)
	local captures, units, unitAmount = ReadEvents(w.a, w.d)
	rows[#rows + 1] = { "[COLOR_YELLOW]WAR EVENTS[ENDCOLOR]", "" }

	local whose = (w.a == ActiveTeam()) and "Your" or "Attacker"
	rows[#rows + 1] = { whose .. " Losses " .. units, Delta(unitAmount) }
	rows[#rows + 1] = { "Cities Captured " .. #captures, "" }

	local seen = {}
	for _, e in ipairs(captures) do   -- oldest first
		e.retaken = seen[e.city]
		seen[e.city] = true
	end
	local oldest = math.max(1, #captures - EXH_MAX_CAPTURES + 1)
	for i = #captures, oldest, -1 do   -- newest first
		local e = captures[i]
		local name = Locale.ConvertTextKey(e.city) .. (e.retaken and " retaken" or "")
		rows[#rows + 1] = { "  " .. name .. " (T" .. e.turn .. ")", Delta(e.amount) }
	end
	if oldest > 1 then
		local rest = 0
		for i = 1, oldest - 1 do rest = rest + captures[i].amount end
		rows[#rows + 1] = { "  Earlier (" .. (oldest - 1) .. ")", Delta(rest) }
	end
end

local function PopulateExhaustion(c, wars)
	wars = wars or ReadWars()
	local w = LowestWarFor(c, wars)
	if w == nil then
		g_ExhShown = false
		Controls.ExhWrap:SetHide(true)
		Controls.PopupWrap:SetOffsetVal(0, POPUP_BASE_Y + POPUP_EXTRA_H)   -- nothing below it, so the popup drops back to its normal spot
		return
	end

	local mods = ReadMods()
	local pid  = TeamLeaderID(w.a)

	local events = {}
	Try("AddEventRows", AddEventRows, events, w)   -- a bad log must not take the popup down
	local rows = {}
	rows[#rows + 1] = { "[COLOR_YELLOW]WAR EXHAUSTION[ENDCOLOR]",
	                    "[COLOR_YELLOW]" .. math.ceil(w.x) .. " / 100[ENDCOLOR]" }

	local total, active = mods.base, {}
	for _, md in ipairs(mods.list) do
		if ModActive(md, w.a, pid) then active[#active + 1] = md; total = total + md.d end
	end
	local listed = (#active > EXH_MAX_MODS) and (EXH_MAX_MODS - 1) or #active
	for i = 1, listed do
		rows[#rows + 1] = { ModName(active[i]), Delta(-active[i].d) }
	end
	if #active > listed then
		local rest = 0
		for i = listed + 1, #active do rest = rest + active[i].d end
		rows[#rows + 1] = { "Other modifiers (" .. (#active - listed) .. ")", Delta(-rest) }
	end

	local clamped = total < mods.min
	if clamped then total = mods.min end
	rows[#rows + 1] = { clamped and "Exhaustion Gain (min.)" or "Exhaustion Gain", Delta(-total) .. " / turn" }
	if total > 0 then
		rows[#rows + 1] = { "Forced Capitulation", "~" .. math.ceil(w.x * 10 / total - 1e-9) .. " turns" }
	else
		rows[#rows + 1] = { "Forced Capitulation", "never" }
	end

	-- both columns fill from the top down; the panel is as tall as the longer one
	local n = math.min(math.max(#events, #rows), EXH_ROWS)
	for i = 1, EXH_ROWS do
		local left, right = events[i], rows[i]
		Controls["EvName"  .. i]:SetText(left and left[1] or "")
		Controls["EvVal"   .. i]:SetText(left and left[2] or "")
		Controls["ExhName" .. i]:SetText(right and right[1] or "")
		Controls["ExhVal"  .. i]:SetText(right and right[2] or "")
	end
	local h = n * EXH_ROW_H + 14
	Controls.ExhBg:SetSizeVal(440, h)
	Controls.ExhMid:SetSizeVal(1, h)
	Controls.ExhEdgeL:SetSizeVal(1, h)
	Controls.ExhEdgeR:SetSizeVal(1, h)
	Controls.ExhEdgeB:SetOffsetVal(0, h - 1)

	-- stack: breakdown panel sits on the same baseline the popup used to, and the popup is lifted
	-- by the panel's height so its bottom border touches the panel's top. (Offsets on a bottom
	-- anchor measure upward; the wrap is EXH_WRAP_H tall with the panel hanging from its top.)
	Controls.PopupWrap:SetOffsetVal(0, POPUP_BASE_Y + POPUP_EXTRA_H + h)
	Controls.ExhWrap:SetOffsetVal(0, POPUP_BASE_Y + h - EXH_WRAP_H)

	if Controls.ExhWrap:IsHidden() then
		Controls.ExhWrap:SetHide(false)
		Controls.ExhAlpha:SetToBeginning()
		Controls.ExhSlide:SetToBeginning()
		Controls.ExhAlpha:Play()
		Controls.ExhSlide:Play()
	end
	g_ExhShown = true
end

local function RefreshExhaustion()
	if #g_ChipInfos == 0 or not Ready() then return end
	local wars = ReadWars()
	for _, info in ipairs(g_ChipInfos) do
		Try("ApplyPeace", ApplyPeace, info)
		Try("ApplyExhaustion", ApplyExhaustion, info, wars)
	end
	if g_OpenID then   -- popup open: keep its breakdown current too
		local c = FindByID(g_OpenID)
		if c then Try("PopulateExhaustion", PopulateExhaustion, c, wars) end
	end
end

-------------------------------------------------
-- Bottom chips
-------------------------------------------------
local function RebuildChips()
	g_ChipIM:ResetInstances()
	g_ChipInfos = {}
	if not Ready() then return end
	local wars = ReadWars()
	local ICON, STEP, PAD, CHIP_H = 64, 32, 16, 96     -- STEP = ICON / 2 -> icons overlap by half
	local ROOT_H = ICON + CFG.CHIP_GAP                 -- layout height per chip: icon + the gap below it

	for _, c in ipairs(g_Conflicts) do
		local chip  = g_ChipIM:GetInstance()
		local slots = { chip.E1, chip.E2, chip.E3, chip.E4, chip.E5 }
		local glows = { chip.G1, chip.G2, chip.G3, chip.G4, chip.G5 }
		local shown, total = 0, 0
		local tooltip = c.name .. " (turn " .. c.turn .. ")"

		for team in pairs(c.enemyTeams) do
			total = total + 1
			for pid = 0, MAX_CIV_PLAYERS - 1 do   -- representative = first living player on that team
				local p = Players[pid]
				if IsRealPlayer(p) and p:GetTeam() == team then
					if shown < CFG.MAX_CHIP_ICONS and shown < #slots then
						shown = shown + 1
						SetCivIcon(slots[shown], pid, ICON)
					end
					tooltip = tooltip .. "[NEWLINE]- " .. CivName(p)
					break
				end
			end
		end

		for i = 1, #slots do
			slots[i]:SetHide(i > shown)
			glows[i]:SetHide(i > shown)
		end

		-- single war icon on the lower-right corner of the last (top-most) icon
		local lastX = PAD + (math.max(shown, 1) - 1) * STEP
		chip.WarIcon:SetHide(shown == 0)
		chip.WarIcon:SetText("[ICON_WAR]")
		chip.WarIcon:SetOffsetVal(lastX + 40, 54)

		-- dove on the upper-right corner of the last icon (ApplyPeace decides whether it shows)
		chip.PeaceIcon:SetText("[ICON_PEACE]")
		chip.PeaceIcon:SetOffsetVal(lastX + 40, 0)

		local more = total > shown
		chip.MoreLabel:SetText(more and ("+" .. (total - shown)) or "")
		chip.MoreLabel:SetOffsetVal(lastX + ICON + 4, 36)

		local w = lastX + ICON + PAD + (more and 36 or 0)
		chip.ChipRoot:SetSizeVal(w, ROOT_H)
		chip.ChipAlpha:SetSizeVal(w, CHIP_H)
		chip.ChipButton:SetSizeVal(w, CHIP_H)

		-- war exhaustion bar (shows only while a tracked attacker/defender pair exists)
		local trackW = math.max(w - 2 * PAD, 16)
		chip.ExhBox:SetOffsetVal(PAD, 83)
		chip.ExhBox:SetSizeVal(trackW, 10)
		chip.ExhTrack:SetSizeVal(trackW, 10)
		local info = { c = c, chip = chip, baseTip = tooltip, tip = tooltip, trackW = trackW }
		g_ChipInfos[#g_ChipInfos + 1] = info
		Try("ApplyPeace", ApplyPeace, info)
		Try("ApplyExhaustion", ApplyExhaustion, info, wars)   -- also sets the tooltip
		local id = c.id
		chip.ChipButton:RegisterCallback(Mouse.eLClick, Safe("ChipClick", function() TogglePopup(id) end))

		chip.ChipAlpha:SetToBeginning()
		chip.ChipAlpha:Play()
	end

	Controls.ChipStack:CalculateSize()
	Controls.ChipStack:ReprocessAnchoring()
end

-------------------------------------------------
-- Conflict bookkeeping
-------------------------------------------------
local function FindConflictFor(team)
	for _, c in ipairs(g_Conflicts) do
		if c.enemyTeams[team] then return c end
	end
end

local function AddWar(otherTeam, role)
	if FindConflictFor(otherTeam) then return end
	local turn = Game.GetGameTurn()
	local target

	if role == "ongoing" then
		-- wars that were already running (load / reconnect) all share a single group
		for _, c in ipairs(g_Conflicts) do
			if c.role == "ongoing" then target = c break end
		end
	else
		-- same role, same turn => same group
		for _, c in ipairs(g_Conflicts) do
			if c.turn == turn and c.role == role then target = c break end
		end
		-- an enemy's ally joining our same-turn offensive belongs to that group
		if not target and role == "defender" then
			for _, c in ipairs(g_Conflicts) do
				if c.turn == turn and c.role == "attacker" then target = c break end
			end
		end
	end

	if not target then
		target = { id = g_NextID, role = role, turn = turn, enemyTeams = {}, lossesOur = 0, lossesTheir = 0 }
		target.year   = YearString(turn)
		target.seed   = turn * 7919 + (role == "attacker" and 11 or (role == "defender" and 23 or 37)) + otherTeam * 104729
		target.flavor = FlavorText(target)
		g_NextID = g_NextID + 1
		g_Conflicts[#g_Conflicts + 1] = target
	end
	target.enemyTeams[otherTeam] = true
	target.name = PickName(target)
	MarkDirty()
end

local function RemoveWar(otherTeam)
	for i = #g_Conflicts, 1, -1 do
		local c = g_Conflicts[i]
		if c.enemyTeams[otherTeam] then
			c.enemyTeams[otherTeam] = nil
			if next(c.enemyTeams) == nil then
				if g_OpenID == c.id then ClosePopup(true) end
				table.remove(g_Conflicts, i)
			else
				c.name = PickName(c)
			end
			MarkDirty()
		end
	end
end

-- Restores the saved groups, keeping only enemy teams that are still at war with us.
-- (Counters and flavour survive; ended wars and dead teams are dropped.)
local function RestoreSaved(raw)
	if type(raw) ~= "string" then return end
	local ver, nextID, body = raw:match("^(%d+)|(%d+)|(.*)$")
	if ver == nil or tonumber(ver) ~= SAVE_VERSION then return end

	local me, turn = ActiveTeam(), Game.GetGameTurn()
	local pTeam = Teams[me]
	local claimed, n, maxID = {}, 0, 0

	for rec in string.gmatch(body, "[^;]+") do
		n = n + 1
		if n > SAVE_MAX_RECORDS then break end
		local id, role, t, seed, lo, lt, teams = rec:match("^(%d+),(%a),(%d+),(%d+),(%d+),(%d+),([%d%+]*)$")
		local roleName = role and CODE_ROLE[role]
		if roleName and tonumber(t) <= turn then
			local c = {
				id = tonumber(id), role = roleName, turn = tonumber(t), seed = tonumber(seed),
				enemyTeams = {}, lossesOur = tonumber(lo), lossesTheir = tonumber(lt),
			}
			for ts in string.gmatch(teams, "%d+") do
				local team = tonumber(ts)
				if team ~= me and team >= 0 and team < MAX_TEAM_ID and not claimed[team]
				   and Teams[team] ~= nil and pTeam:IsAtWar(team) and TeamHasMajorCiv(team) then
					c.enemyTeams[team] = true
					claimed[team] = true
				end
			end
			if next(c.enemyTeams) ~= nil then
				c.year   = YearString(c.turn)
				c.flavor = FlavorText(c)
				c.name   = PickName(c)
				g_Conflicts[#g_Conflicts + 1] = c
				if c.id > maxID then maxID = c.id end
			end
		end
	end
	g_NextID = math.max(tonumber(nextID) or 1, maxID + 1)
end

-- Rebuilds the war list for the active player: restores saved groups, then adds any war that
-- is running but unknown (first load of an old save, new war during a reload) as "ongoing".
-- deferSave = true: show wars but do not persist yet (used for the early load-time call,
-- when the save data might not be readable yet).
local function ScanExistingWars(deferSave)
	-- flush anything pending for the player we were tracking before replacing the state
	if g_Loaded and g_Dirty then Try("SaveConflicts", SaveConflicts) end
	g_Loaded, g_SaveKey, g_LastSaved = false, nil, nil
	g_Conflicts, g_NextID = {}, 1

	if Ready() then
		local me, pTeam, done = ActiveTeam(), Teams[ActiveTeam()], {}
		local key = SAVE_PREFIX .. tostring(Game.GetActivePlayer())
		local raw = ReadSaved(key)
		Try("RestoreSaved", RestoreSaved, raw)

		for pid = 0, MAX_CIV_PLAYERS - 1 do
			local p = Players[pid]
			if IsRealPlayer(p) then
				local t = p:GetTeam()
				if t ~= me and not done[t] then
					done[t] = true
					if not FindConflictFor(t) and pTeam:IsHasMet(t) and pTeam:IsAtWar(t) and TeamHasMajorCiv(t) then
						AddWar(t, "ongoing")
					end
				end
			end
		end

		if not deferSave then
			g_SaveKey, g_LastSaved, g_Loaded = key, raw, true
			Try("SaveConflicts", SaveConflicts)
		end
	end
	RebuildChips()
end

-------------------------------------------------
-- Stats (exact values)
-------------------------------------------------
local function SideStats(pids)
	local s = { armies = 0, navies = 0, prod = 0, land = 0 }
	for _, pid in ipairs(pids) do
		local p = Players[pid]
		for u in p:Units() do
			if u:IsCombatUnit() then
				local d = u:GetDomainType()
				if d == DomainTypes.DOMAIN_LAND then s.armies = s.armies + 1
				elseif d == DomainTypes.DOMAIN_SEA then s.navies = s.navies + 1 end
			end
		end
		for city in p:Cities() do
			s.prod = s.prod + city:GetYieldRate(YieldTypes.YIELD_PRODUCTION)
		end
		s.land = s.land + p:GetTotalLand()
	end
	return s
end

local function Fmt(n) return tostring(math.floor(n + 0.5)) end

-- Cheap label refresh for the casualty row only (used live while the popup is open)
-- The counts are recorded by WarExhaustion.lua ("WX_K": killer:victim:count) and only read here.
local function UpdateLosses(c)
	local our, their = 0, 0
	local s = ReadSaved("WX_K")
	if s then
		for killer, victim, n in string.gmatch(s, "(%d+):(%d+):(%d+)") do
			local ks = SideOfPlayer(c, tonumber(killer))
			local vs = SideOfPlayer(c, tonumber(victim))
			if vs == "our" and ks == "their" then our = our + tonumber(n)
			elseif vs == "their" and ks == "our" then their = their + tonumber(n) end
		end
	end
	c.lossesOur, c.lossesTheir = our, their
	Controls.OurLosses:SetText(FormatK((c.lossesOur or 0) * MULT.LOSS_OUR) .. "")
	Controls.TheirLosses:SetText(FormatK((c.lossesTheir or 0) * MULT.LOSS_THEIR) .. "")
end

-- Civ icons float over the left/right edge of the panel as a vertical stack of 80px icons that
-- overlap by 40% (48px step; later icons draw on top). If more civs are present than fit
-- at that step, the step shrinks (more overlap) so all of them stay visible (max 7).
-- City-states are a small (24px) row near the bottom of each half.
local CIV_ICON, CIV_STEP = 80, 48
local MAJOR_SLOTS, ALLY_SLOTS = 7, 5

-- Click on an enemy icon: same calls the base game's diplomacy list makes
local function OpenDiplomacy(pid)
	if not Ready() then return end
	local me, p = Players[Game.GetActivePlayer()], Players[pid]
	if not IsRealPlayer(p) or not me:IsTurnActive() then return end   -- only on our own turn
	ClosePopup(true)   -- get our popup and backdrop out of the way first
	if p:IsMinorCiv() then
		Events.SerialEventGameMessagePopup({ Type = ButtonPopupTypes.BUTTONPOPUP_CITY_STATE_DIPLO, Data1 = pid })
	elseif p:IsHuman() then
		Events.OpenPlayerDealScreenEvent(pid)
	else
		p:DoBeginDiploWithHuman()
	end
end

local function PlaceSlot(btn, img, pid, cell, x, y, clickable)
	local used = SetCivIcon(img, pid, cell)
	btn:SetSizeVal(cell, cell)
	btn:SetOffsetVal(math.floor(x + 0.5), math.floor(y + 0.5))
	img:SetSizeVal(used or cell, used or cell)
	local p = Players[pid]
	local tip = CivName(p)
	if p:IsMinorCiv() then tip = tip .. " (City-State)" end
	if clickable then
		tip = tip .. "[NEWLINE]Click to open diplomacy"
		btn:RegisterCallback(Mouse.eLClick, Safe("IconClick", function() OpenDiplomacy(pid) end))
	end
	btn:SetToolTipString(tip)
	btn:SetHide(false)
end

local function FillSide(side, pids, moreLabel)
	local prefix = (side == 1) and "Our" or "Their"
	local majors, allies = {}, {}
	for _, pid in ipairs(pids) do
		if Players[pid]:IsMinorCiv() then allies[#allies + 1] = pid else majors[#majors + 1] = pid end
	end

	-- civ column
	local n    = math.min(#majors, MAJOR_SLOTS)
	local size = CIV_ICON
	local step = CIV_STEP
	if n > 1 then step = math.min(step, (POP.COL_H - size) / (n - 1)) end
	local total = size + math.max(n - 1, 0) * step
	local top   = POP.COL_Y + (POP.COL_H - total) / 2
	for i = 1, MAJOR_SLOTS do
		local btn, img = Controls[prefix .. i], Controls[prefix .. i .. "I"]
		if i <= n then
			PlaceSlot(btn, img, majors[i], size, POP.COL_X[side] - size / 2, top + (i - 1) * step, side == 2)
		else
			btn:SetHide(true)
		end
	end

	-- city-state row
	local m = math.min(#allies, ALLY_SLOTS)
	local rowW = m * 24 + math.max(m - 1, 0) * 4
	local startX = POP.CS_X[side] + (POP.CS_W - rowW) / 2
	for i = 1, ALLY_SLOTS do
		local btn, img = Controls[prefix .. "CS" .. i], Controls[prefix .. "CS" .. i .. "I"]
		if i <= m then
			PlaceSlot(btn, img, allies[i], 24, startX + (i - 1) * 28, POP.CS_Y, side == 2)
		else
			btn:SetHide(true)
		end
	end

	local extra = math.max(0, #majors - MAJOR_SLOTS) + math.max(0, #allies - ALLY_SLOTS)
	moreLabel:SetText(extra > 0 and ("+" .. extra .. " more") or "")
end

local function MajorsOnly(pids)
	local out = {}
	for _, pid in ipairs(pids) do
		if not Players[pid]:IsMinorCiv() then out[#out + 1] = pid end
	end
	return out
end

local function PopulatePopup(c)
	local ourPids   = CollectSide({ [ActiveTeam()] = true })
	local theirPids = CollectSide(c.enemyTeams)

	Controls.PopupTitle:SetText(c.name)
	local line1, line2 = WrapTwoLines(c.flavor or "", 46)
	Controls.PopupSub:SetText(line1)
	Controls.PopupSub2:SetText(line2)

	-- icons: city-states hidden unless CFG.SHOW_CITY_STATES
	if CFG.SHOW_CITY_STATES then
		FillSide(1, ourPids,   Controls.OurMore)
		FillSide(2, theirPids, Controls.TheirMore)
	else
		FillSide(1, MajorsOnly(ourPids),   Controls.OurMore)
		FillSide(2, MajorsOnly(theirPids), Controls.TheirMore)
	end

	-- stats: city-state allies counted unless CFG.COUNT_CITY_STATES_IN_STATS = false
	if not CFG.COUNT_CITY_STATES_IN_STATS then
		ourPids, theirPids = MajorsOnly(ourPids), MajorsOnly(theirPids)
	end

	local us, them = SideStats(ourPids), SideStats(theirPids)

	Controls.OurArmies:SetText(FormatK(us.armies * MULT.ARMY_OUR) .. "")
	Controls.TheirArmies:SetText(FormatK(them.armies * MULT.ARMY_THEIR) .. "")
	Controls.OurNavies:SetText(FormatK(us.navies * MULT.NAVY_OUR) .. "")
	Controls.TheirNavies:SetText(FormatK(them.navies * MULT.NAVY_THEIR) .. "")
	Controls.OurProduction:SetText(FormatK(us.prod * MULT.PROD) .. "")
	Controls.TheirProduction:SetText(FormatK(them.prod * MULT.PROD) .. "")
	Controls.OurLand:SetText(FormatK(us.land * MULT.LAND) .. "")
	Controls.TheirLand:SetText(FormatK(them.land * MULT.LAND) .. "")
	UpdateLosses(c)

	PopulateExhaustion(c)
end

-------------------------------------------------
-- "War ended from exhaustion" toast + the one shared per-frame hook
-- (ContextPtr allows a single update function, so the popup close timer, the toast timer and
-- the deferred jobs all run through OnUpdate, which removes itself when idle)
-------------------------------------------------
local g_CloseActive    = false
local g_PendingRefresh = false   -- re-read exhaustion on the next frame
local g_PendingEnded   = false   -- look for a new "ended by exhaustion" notice on the next frame
local g_PendingLosses  = false   -- refresh the casualty labels of the open popup on the next frame
local g_Toast          = nil     -- { phase = "hold" | "out", t = seconds }
local g_ToastQueue     = {}
local g_ShownEnd       = {}      -- notices already shown (key = "a:d:turn")

local function ShowToast(item)
	local me = ActiveTeam()
	local usAttacker = (item.a == me)
	local other = TeamCivName(usAttacker and item.d or item.a)
	local text
	if usAttacker then
		text = "Our people can fight no more. The war against " .. other .. " has ended in peace."
	else
		text = other .. "'s offensive against us has ended. Their war exhaustion has run out."
	end
	local line1, line2 = WrapTwoLines(text, 50)
	Controls.ToastTitle:SetText("War Ended: Exhaustion")
	Controls.ToastLine1:SetText(line1)
	Controls.ToastLine2:SetText(line2)

	local pid = TeamLeaderID(item.a)
	local used = pid and SetCivIcon(Controls.ToastIcon, pid, 48) or nil
	Controls.ToastIcon:SetHide(used == nil)
	if used then Controls.ToastIcon:SetSizeVal(used, used) end

	g_Toast = { phase = "hold", t = 0 }
	Controls.ToastWrap:SetHide(false)
	Controls.ToastAlpha:SetToBeginning()
	Controls.ToastSlide:SetToBeginning()
	Controls.ToastAlpha:Play()
	Controls.ToastSlide:Play()
	RequestUpdate()
end

-- Queues a toast for every unseen "ended by exhaustion" notice that involves the active team
local function CheckEnded()
	if not Ready() then return end
	local me, turn = ActiveTeam(), Game.GetGameTurn()
	local myTeam = Teams[me]
	for _, e in ipairs(ReadEnded()) do
		if e.a == me or e.d == me then
			local key = e.a .. ":" .. e.d .. ":" .. e.turn
			local other = (e.a == me) and e.d or e.a
			-- the notice only counts once the war is really over (guards a refused MakePeace)
			if not g_ShownEnd[key] and e.turn >= turn - 1 and not myTeam:IsAtWar(other) then
				g_ShownEnd[key] = true
				g_ToastQueue[#g_ToastQueue + 1] = e
			end
		end
	end
	if g_Toast == nil and #g_ToastQueue > 0 then ShowToast(table.remove(g_ToastQueue, 1)) end
end

local function RefreshLosses()
	if g_OpenID == nil then return end
	local c = FindByID(g_OpenID)
	if c then UpdateLosses(c) end
end

local function TickTimers(dt)
	if g_CloseActive then
		g_CloseTimer = g_CloseTimer + dt
		if g_CloseTimer >= CFG.CLOSE_TIME then
			g_CloseActive = false
			Controls.PopupWrap:SetHide(true)
			Controls.ExhWrap:SetHide(true)
		end
	end

	if g_Toast then
		g_Toast.t = g_Toast.t + dt
		if g_Toast.phase == "hold" and g_Toast.t >= CFG.TOAST_HOLD then
			g_Toast.phase, g_Toast.t = "out", 0
			Controls.ToastAlpha:Reverse()
			Controls.ToastSlide:Reverse()
		elseif g_Toast.phase == "out" and g_Toast.t >= CFG.CLOSE_TIME then
			Controls.ToastWrap:SetHide(true)
			g_Toast = nil
			if #g_ToastQueue > 0 then ShowToast(table.remove(g_ToastQueue, 1)) end
		end
	end
end

local function OnUpdate(dt)
	dt = dt or 0
	-- each job clears its own flag first, so a failing job can never spin forever
	if g_PendingRefresh then g_PendingRefresh = false; Try("RefreshExhaustion", RefreshExhaustion) end
	if g_PendingEnded   then g_PendingEnded   = false; Try("CheckEnded", CheckEnded) end
	if g_PendingLosses  then g_PendingLosses  = false; Try("RefreshLosses", RefreshLosses) end
	if g_Dirty then Try("SaveConflicts", SaveConflicts) end   -- SaveConflicts clears the flag itself

	if g_CloseActive or g_Toast then
		local ok = Try("TickTimers", TickTimers, dt)
		if not ok then   -- drop the timers rather than erroring every frame
			g_CloseActive = false
			if g_Toast then g_Toast = nil; Try("HideToast", function() Controls.ToastWrap:SetHide(true) end) end
		end
	end

	if not (g_CloseActive or g_Toast or g_PendingRefresh or g_PendingEnded or g_PendingLosses or g_Dirty) then
		ContextPtr:ClearUpdate()
	end
end

function RequestUpdate()
	ContextPtr:SetUpdate(OnUpdate)
end

Controls.ToastButton:RegisterCallback(Mouse.eLClick, Safe("ToastClick", function()
	if g_Toast and g_Toast.phase == "hold" then g_Toast.t = CFG.TOAST_HOLD end   -- click = dismiss now
end))

-- stretch the popup panel only when city-state rows are switched on
if CFG.SHOW_CITY_STATES then
	Controls.PanelBg:SetSizeVal(PANEL_W, 282)
	Controls.PanelEdgeL:SetSizeVal(1, 282)
	Controls.PanelEdgeR:SetSizeVal(1, 282)
	Controls.PanelEdgeB:SetOffsetVal(MARGIN, 281)
end

-------------------------------------------------
-- Popup open / close
-------------------------------------------------
local function StopCloseTimer()
	g_CloseActive = false   -- the shared hook idles itself when nothing is left to do
end

function ClosePopup(instant)
	if g_OpenID == nil then return end
	g_OpenID = nil
	if instant then
		StopCloseTimer()
		Controls.PopupWrap:SetHide(true)
		Controls.ExhWrap:SetHide(true)
		Controls.BackdropWrap:SetHide(true)
		return
	end
	Controls.BackdropWrap:SetHide(true)
	Controls.PopupAlpha:Reverse()
	Controls.PopupSlide:Reverse()
	if not Controls.ExhWrap:IsHidden() then
		Controls.ExhAlpha:Reverse()
		Controls.ExhSlide:Reverse()
	end
	g_CloseTimer = 0
	g_CloseActive = true
	RequestUpdate()
end

function TogglePopup(id)
	if not Ready() then return end
	if g_OpenID == id then ClosePopup(false) return end
	local c = FindByID(id)
	if not c then return end
	StopCloseTimer()
	g_OpenID = id
	Controls.ExhWrap:SetHide(true)   -- PopulatePopup re-shows (and re-animates) it if a war is tracked
	if not Try("PopulatePopup", PopulatePopup, c) then
		g_OpenID = nil   -- could not be filled in: do not leave a half-built popup open
		return
	end
	Controls.BackdropWrap:SetHide(false)
	Controls.PopupWrap:SetHide(false)
	Controls.PopupAlpha:SetToBeginning()
	Controls.PopupSlide:SetToBeginning()
	Controls.PopupAlpha:Play()
	Controls.PopupSlide:Play()
end

Controls.CloseButton:RegisterCallback(Mouse.eLClick, Safe("CloseButton", function() ClosePopup(false) end))
Controls.Backdrop:RegisterCallback(Mouse.eLClick,    Safe("Backdrop",    function() ClosePopup(false) end))

-- mouse side (back / forward) buttons; the numbers are the engine's XButtonDown / XButtonUp codes
local XDOWN = (MouseEvents and MouseEvents.XButtonDown) or 523
local XUP   = (MouseEvents and MouseEvents.XButtonUp)   or 524

ContextPtr:SetInputHandler(Safe("Input", function(uiMsg, wParam)
	if g_OpenID ~= nil and (uiMsg == XDOWN or uiMsg == XUP) then
		if uiMsg == XUP then ClosePopup(false) end
		return true   -- swallow both halves of the click while the popup is open
	end
	if g_OpenID ~= nil and uiMsg == KeyEvents.KeyDown and wParam == Keys.VK_ESCAPE then
		ClosePopup(false)
		return true
	end
	return false
end, false))

-------------------------------------------------
-- Events
-------------------------------------------------
-- Assumes team1 = the declaring team (how the engine raises it). If a build ever reports
-- it the other way round, flip `weAttacked` below.
Events.WarStateChanged.Add(Safe("WarStateChanged", function(team1, team2, isAtWar)
	if not Ready() then return end
	local me = ActiveTeam()
	if team1 ~= me and team2 ~= me then return end
	local other = (team1 == me) and team2 or team1

	if isAtWar then
		if not TeamHasMajorCiv(other) then return end   -- ignore city-states, barbarians and dead teams
		local weAttacked = (team1 == me)
		AddWar(other, weAttacked and "attacker" or "defender")
	else
		RemoveWar(other)
		g_PendingEnded = true      -- was this peace caused by war exhaustion? checked next frame
	end
	RebuildChips()
	g_PendingRefresh = true      -- the gameplay script may not have saved its record yet: re-read next frame
	RequestUpdate()
end))

-- A unit left the map: refresh the casualty row of an open popup on the next frame
Events.SerialEventUnitDestroyed.Add(Safe("UnitDestroyed", function()
	if g_OpenID == nil then return end
	g_PendingLosses = true
	g_PendingRefresh = true   -- also re-reads the exhaustion value and war events
	RequestUpdate()
end))

-- Once per turn: prune ended wars / dead teams, refresh the popup if it is open, save
Events.ActivePlayerTurnStart.Add(Safe("TurnStart", function()
	if not Ready() then return end
	if not g_Loaded then ScanExistingWars() return end   -- state was never restored (early load): do it now

	local me = Teams[ActiveTeam()]
	local changed = false
	for i = #g_Conflicts, 1, -1 do
		local c = g_Conflicts[i]
		for t in pairs(c.enemyTeams) do
			if not TeamHasRealPlayers(t) or not me:IsAtWar(t) then
				c.enemyTeams[t] = nil
				changed = true
			end
		end
		if next(c.enemyTeams) == nil then
			if g_OpenID == c.id then ClosePopup(true) end
			table.remove(g_Conflicts, i)
		end
	end
	if changed then RebuildChips() else RefreshExhaustion() end
	if g_OpenID then
		local c = FindByID(g_OpenID)
		if c then PopulatePopup(c) end
	end
	SaveConflicts()   -- synchronous: the autosave for this turn should already contain current data
end))

-- Hotseat / active player swap
Events.GameplaySetActivePlayer.Add(Safe("SetActivePlayer", function()
	ClosePopup(true)
	g_ToastQueue = {}
	if g_Toast then g_Toast = nil; Controls.ToastWrap:SetHide(true) end
	ScanExistingWars()
end))

Events.SequenceGameInitComplete.Add(Safe("GameInitComplete", function() ScanExistingWars() end))

-- notices that already exist at load time were seen in an earlier session: never replay them
Try("SeedEnded", function()
	for _, e in ipairs(ReadEnded()) do g_ShownEnd[e.a .. ":" .. e.d .. ":" .. e.turn] = true end
end)

-- Early call: shows wars if the game is already running, but does not write to the save data
-- until the proper restore (game init / first turn start) has happened.
Try("InitialScan", ScanExistingWars, true)