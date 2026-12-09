-------------------------------------------------------------------------------
-- WORLD IDEOLOGY (InGameUIAddin)
--
-- A top-right button that unlocks once any major civ adopts an ideology
-- (Freedom / Order / Autocracy). It opens a popup with:
--   1. a title + dynamic text describing the world's majority ideology
--   2. a hex map of the world, land coloured by the ideology of its owner
--   3. a "top spot" card per ideology (hidden if nobody follows it)
--   4. a scrolling list of every nation with its ideology, tenets, cities, score
--
-- MAP RENDERING
--   Each map cell is an Image using a white pointy-top hexagon texture
--   (HexCell.dds, imported into the VFS) tinted by the instance's Color in the
--   XML. Hexes tessellate: row pitch = 0.866 * width, hex height = 1.1547 * width.
--
-- MULTIPLAYER SAFETY
--   * Read-only UI. No GameEvents, no network messages, no database changes,
--     no game state is modified, so it cannot cause a desync.
--   * In multiplayer / hotseat only civs you have met are listed / coloured,
--     and only plots your team has revealed are drawn (config).
--   * Hotseat: popup is closed and the map cache is dropped whenever the
--     active player changes, so players never see each other's view.
--
-- PERFORMANCE
--   * Nothing runs while the popup is closed except a trivial unlock check on
--     your turn start (until it latches).
--   * The expensive plot scan runs only when the popup is OPENED and the cached
--     scan is older than CONFIG.SCAN_INTERVAL_TURNS (or the viewer changed).
--   * The map is aggregated into cells (never more than CONFIG.MAX_CELLS drawn
--     hexes) and the controls are only rebuilt when the scan or the
--     ownership/ideology signature changed. Re-opening costs almost nothing.
--   * All rows / cards / hexes are pooled by InstanceManager (no leaks).
-------------------------------------------------------------------------------
include("IconSupport")
include("InstanceManager")

-------------------------------------------------------------------------------
-- CONFIG
-------------------------------------------------------------------------------
local CONFIG = {
	-- Icon (button + popup header). Priority:
	--   ICON_ATLAS/ICON_INDEX  >  ICON_TEXTURE  >  ICON_UNIT  >  ICON_TECH
	ICON_UNIT    = "nil",
	ICON_TECH    = "TECH_GLOBALIZATION",
	ICON_ATLAS   = nil,
	ICON_INDEX   = 0,
	ICON_TEXTURE = nil,

	ICON_SIZE        = 64,   -- top-right button icon (45, 64, 128 or 256)
	HEADER_ICON_SIZE = 256,  -- icon above the popup
	HEADER_OVERLAP_PX = 22,
	PANEL_RAISE       = 25,

	-- Popup open / close animation
	ANIM_DURATION = 0.3,
	ANIM_SLIDE    = 270,

	-- Button position (pixels in from the right / down from the top).
	-- The Cold War button uses X = 356, so this sits just to its left.
	--BUTTON_OFFSET_X = 431,
	--BUTTON_OFFSET_Y = 24,
	BUTTON_OFFSET_X = Game.IsGameMultiPlayer() and 446 or 401,
	BUTTON_OFFSET_Y = Game.IsGameMultiPlayer() and 24 or 24,


	-- Unlock condition
	REQUIRE_IDEOLOGY = true,   -- false = button always visible (handy for testing)

	-- Ideology branch types (order = Freedom, Order, Autocracy)
	BRANCHES = { "POLICY_BRANCH_FREEDOM", "POLICY_BRANCH_ORDER", "POLICY_BRANCH_AUTOCRACY" },

	-- Map (pixels; MAP_W / MAP_H must match MapArea's size in the XML)
	MAP_W        = 700,
	MAP_H        = 320,        -- taller area = higher resolution (was 216)
	MIN_CELL_PX  = 4,          -- smallest allowed hex width; below ~4px hexes stop looking like hexes
	MAX_CELLS    = 5000,       -- hard cap on drawn hexes (keeps huge maps fast to build)
	HEX_FILL     = 1.35,      -- >1.0 = hexes overlap their neighbours (no gaps); 1.0 = touching; <1.0 = gaps

	-- Region names drawn on the map over big groups of one ideology
	SHOW_MAP_LABELS    = false, -- true = draw the ideology names on the map
	LABEL_MIN_AREA_PX  = 1500,  -- a group must cover at least this many square pixels...
	LABEL_MIN_WIDTH_PX = 50,    -- ...and be at least this wide to get a name
	LABEL_MAX          = 20,    -- never draw more than this many names
	LABEL_BOX_W        = 140,   -- must match the MapLabel* box width in the XML
	LABEL_BOX_H        = 24,        -- 1.0 = hexes touch; ~0.9 = thin gaps between hexes

	-- The plot scan is re-done on open only if the snapshot is this old
	SCAN_INTERVAL_TURNS = 5,

	-- Only list yourself and civs your team has met / only draw revealed plots.
	--   "auto" = on in multiplayer/hotseat (no fog-of-war leaks), off in single player
	ONLY_MET_CIVS      = "auto",
	MAP_REVEALED_ONLY  = "auto",

	-- A world is "split" if the top two ideologies are within this fraction of each other
	SPLIT_MARGIN = 0.15,
}

-------------------------------------------------------------------------------
-- TEXT (kept in Lua on purpose: the mod makes NO database changes)
-------------------------------------------------------------------------------
local TEXT = {
	TITLE        = "WORLD IDEOLOGIES",
	TOOLTIP_HINT = "Click to view the global ideology rankings.",

	-- %s = coloured ideology name(s), %d = % of world power
	DESC_NONE  = "The age of ideology has dawned, but no nation has raised a banner yet. The world watches and waits to see which creed will define the century.",
	DESC_SOLE  = "%s is the only ideology to have taken root, and its followers hold %d%% of the world's power. Rival creeds will surely rise to challenge it.",
	DESC_DOM   = {
		"The world is turning toward %s. Open markets, free expression and individual liberty define the age, and its followers hold %d%% of the world's power.",
		"The world marches in step under %s. Discipline, planning and collective purpose define the age, and its followers hold %d%% of the world's power.",
		"%s dominates the world stage. Iron will and absolute authority define the age, and its followers hold %d%% of the world's power.",
	},
	DESC_LEAD  = "%s leads the world with %d%% of its power, but %s is close behind. The ideological struggle is far from settled.",
	DESC_LEAD_FAR = "%s is gaining ground with %d%% of the world's power, while %s struggles to keep pace. No ideology holds a majority yet.",
	DESC_SPLIT = "The world is split between %s and %s. Neither can claim a majority, and every nation is being pulled toward one camp or the other.",

	OTHERS      = "ALL NATIONS",
	COL_IDEOLOGY = "Ideology",
	COL_TENETS  = "Tenets",
	COL_CITIES  = "Cities",
	COL_SCORE   = "Score",
	NONE        = "None",

	CARD_NATIONS = "Nations",
	CARD_POWER   = "Power",

	FOOTER = "Ranked by score. Map as of turn %d.",
}

-- Ideology definitions (index 1..3 everywhere in this file)
--   tag  = text colour tag      name = fallback name (replaced by the localized one)
local IDEO = {
	{ key = CONFIG.BRANCHES[1], name = "Freedom",   tag = "[COLOR_CYAN]" },
	{ key = CONFIG.BRANCHES[2], name = "Order",     tag = "[COLOR_NEGATIVE_TEXT]" },
	{ key = CONFIG.BRANCHES[3], name = "Autocracy", tag = "[COLOR_YELLOW]" },
}
local NUM_IDEO   = #IDEO
local HEX_ROW    = 0.866  -- row pitch of a pointy-top hex grid relative to hex width
local HEX_ASPECT = 1.1547 -- hex height relative to hex width (2 / sqrt(3))

-------------------------------------------------------------------------------
-- STATE
-------------------------------------------------------------------------------
local g_Unlocked    = false
local g_BranchIdx   = {}     -- branch type ID -> ideology index (1..3)
local g_Tenets      = {}     -- ideology index -> { policy IDs }
local g_List        = nil    -- viewer-specific, sorted list of nations
local g_Stats       = {}     -- ideology index -> { count, score, best }
local g_Order       = {}     -- ideology indices that have followers, strongest first
local g_Title       = TEXT.TITLE
local g_Desc        = ""
local g_Queued      = false
local g_ErrorLogged = false

local g_Cells       = {}     -- land cells from the last plot scan { cx, cy, owner }
local g_Layout      = nil
local g_MapTurn     = -1000  -- game turn of the last plot scan
local g_MapViewer   = -1     -- active player the scan was made for
local g_Serial      = 0      -- bumped every scan
local g_BuiltSig    = ""     -- signature of what the hex controls currently show

local OnUpdate -- forward declaration

local g_CardMgr = InstanceManager:new("CardInstance", "Root", Controls.CardStack)
local g_RowMgr  = InstanceManager:new("RowInstance",  "Root", Controls.Stack)
local g_HexMgr  = {
	[1]   = InstanceManager:new("HexFreedom",   "Root", Controls.MapArea),
	[2]   = InstanceManager:new("HexOrder",     "Root", Controls.MapArea),
	[3]   = InstanceManager:new("HexAutocracy", "Root", Controls.MapArea),
	["N"] = InstanceManager:new("HexNone",      "Root", Controls.MapArea),
	["U"] = InstanceManager:new("HexUnowned",   "Root", Controls.MapArea),
}
local g_LabelMgr = {
	[1] = InstanceManager:new("MapLabelFreedom",   "Root", Controls.LabelArea),
	[2] = InstanceManager:new("MapLabelOrder",     "Root", Controls.LabelArea),
	[3] = InstanceManager:new("MapLabelAutocracy", "Root", Controls.LabelArea),
}

-------------------------------------------------------------------------------
-- HELPERS
-------------------------------------------------------------------------------
local function SafeRun(fn, ...)
	local ok, err = pcall(fn, ...)
	if not ok and not g_ErrorLogged then
		g_ErrorLogged = true -- log once, never spam
		print("WorldIdeology UI error: " .. tostring(err))
	end
	return ok
end

local function ResolveAuto(v)
	if v == "auto" then
		return (Game.IsNetworkMultiPlayer() or Game.IsHotSeat()) and true or false
	end
	return v and true or false
end

local function IdeoName(idx)
	return IDEO[idx].tag .. IDEO[idx].name .. "[ENDCOLOR]"
end

-- Resolves branch IDs, localized names and the tenet lists once.
local function BuildIdeologyTables()
	g_BranchIdx = {}
	for i, def in ipairs(IDEO) do
		local id = GameInfoTypes[def.key]
		def.id = id
		if id then
			g_BranchIdx[id] = i
			local info = GameInfo.PolicyBranchTypes[id]
			if info and info.Description then
				local ok, txt = pcall(Locale.ConvertTextKey, info.Description)
				if ok and txt and txt ~= "" then
					def.name = txt
				end
			end
		end
		g_Tenets[i] = {}
	end

	for policy in GameInfo.Policies() do
		local branch = policy.PolicyBranchType
		local bid = branch and GameInfoTypes[branch]
		local idx = bid and g_BranchIdx[bid]
		if idx then
			local t = g_Tenets[idx]
			t[#t + 1] = policy.ID
		end
	end
end

-- Ideology index (1..3) of a player, or nil.
local function GetIdeology(player)
	local ok, id = pcall(player.GetLateGamePolicyTree, player)
	if ok and id and id >= 0 then
		return g_BranchIdx[id]
	end
	return nil
end

local function CountTenets(player, idx)
	local n = 0
	for _, pid in ipairs(g_Tenets[idx]) do
		if player:HasPolicy(pid) then
			n = n + 1
		end
	end
	return n
end

-- Has anyone adopted an ideology? Latches once true. Very cheap.
local function CheckUnlocked()
	if g_Unlocked then
		return true
	end
	if not CONFIG.REQUIRE_IDEOLOGY then
		g_Unlocked = true
		return true
	end
	for id = 0, GameDefines.MAX_MAJOR_CIVS - 1 do
		local p = Players[id]
		if p and p:IsAlive() and GetIdeology(p) then
			g_Unlocked = true
			return true
		end
	end
	return false
end

-------------------------------------------------------------------------------
-- DATA: nations list (cheap, O(civs))
-------------------------------------------------------------------------------
local function BuildList()
	local list       = {}
	local activeID   = Game.GetActivePlayer()
	local activeTeam = Teams[Game.GetActiveTeam()]
	local filter     = ResolveAuto(CONFIG.ONLY_MET_CIVS) and activeTeam ~= nil

	for id = 0, GameDefines.MAX_MAJOR_CIVS - 1 do
		local p = Players[id]
		if p and p:IsAlive() then
			if (not filter) or id == activeID or activeTeam:IsHasMet(p:GetTeam()) then
				local ideo = GetIdeology(p)
				list[#list + 1] = {
					id      = id,
					civName = p:GetCivilizationShortDescription(),
					leader  = p:GetName(),
					ideo    = ideo,
					tenets  = ideo and CountTenets(p, ideo) or 0,
					cities  = p:GetNumCities(),
					score   = p:GetScore(),
				}
			end
		end
	end

	table.sort(list, function(a, b)
		if a.score ~= b.score then
			return a.score > b.score
		end
		return a.id < b.id
	end)
	return list
end

-- Fills g_Stats / g_Order and the title + dynamic description from g_List.
local function BuildStatus()
	g_Stats = {}
	for i = 1, NUM_IDEO do
		g_Stats[i] = { count = 0, score = 0, best = nil }
	end

	local total = 0
	for _, e in ipairs(g_List) do
		total = total + math.max(e.score, 0)
		if e.ideo then
			local s = g_Stats[e.ideo]
			s.count = s.count + 1
			s.score = s.score + math.max(e.score, 0)
			if not s.best then
				s.best = e -- list is sorted by score, so the first one is the strongest
			end
		end
	end
	total = math.max(total, 1)

	g_Order = {}
	for i = 1, NUM_IDEO do
		if g_Stats[i].count > 0 then
			g_Order[#g_Order + 1] = i
		end
	end
	table.sort(g_Order, function(a, b)
		if g_Stats[a].score ~= g_Stats[b].score then
			return g_Stats[a].score > g_Stats[b].score
		end
		return a < b
	end)

	g_Title = TEXT.TITLE
	local k = #g_Order
	if k == 0 then
		g_Desc = TEXT.DESC_NONE
		return
	end

	local top    = g_Order[1]
	local share  = math.floor(g_Stats[top].score * 100 / total + 0.5)

	if k == 1 then
		g_Desc = string.format(TEXT.DESC_SOLE, IdeoName(top), share)
	elseif g_Stats[top].score * 2 > total then
		g_Desc = string.format(TEXT.DESC_DOM[top], IdeoName(top), share)
	else
		local second = g_Order[2]
		local gap = g_Stats[top].score - g_Stats[second].score
		if gap <= g_Stats[top].score * CONFIG.SPLIT_MARGIN then
			g_Desc = string.format(TEXT.DESC_SPLIT, IdeoName(top), IdeoName(second))
		elseif gap <= g_Stats[top].score * 0.5 then
			g_Desc = string.format(TEXT.DESC_LEAD, IdeoName(top), share, IdeoName(second))
		else
			g_Desc = string.format(TEXT.DESC_LEAD_FAR, IdeoName(top), share, IdeoName(second))
		end
	end
end

-------------------------------------------------------------------------------
-- DATA: plot scan (EXPENSIVE, viewer-specific, cached)
--   Aggregates the map into cells of s x s plots so the number of drawn
--   controls stays small on any map size.
-------------------------------------------------------------------------------
local function ScanMap()
	local w, h = Map.GetGridSize()
	local n    = w * h
	local team = Game.GetActiveTeam()
	local useReveal = ResolveAuto(CONFIG.MAP_REVEALED_ONLY)
	local maxMajor  = GameDefines.MAX_MAJOR_CIVS

	-- choose the aggregation factor: smallest s whose hexes are >= MIN_CELL_PX wide
	-- and whose total cell count is <= MAX_CELLS. The hex grid is
	-- (cols + 0.5) hexes wide and (rows - 1) * HEX_ROW + HEX_ASPECT hex-widths tall.
	local s, cols, rows, cw = 1, w, h, 1
	while true do
		cols = math.ceil(w / s)
		rows = math.ceil(h / s)
		cw   = math.min(CONFIG.MAP_W / (cols + 0.5),
		                CONFIG.MAP_H / ((rows - 1) * HEX_ROW + HEX_ASPECT))
		if (cw >= CONFIG.MIN_CELL_PX and cols * rows <= CONFIG.MAX_CELLS) or s >= 16 then
			break
		end
		s = s + 1
	end
	local ch = cw * HEX_ROW

	local first = Map.GetPlotByIndex(0)
	local hasRevealedOwner = first ~= nil and first.GetRevealedOwner ~= nil

	local seen, land, own = {}, {}, {}
	for i = 0, n - 1 do
		local plot = Map.GetPlotByIndex(i)
		if plot and ((not useReveal) or plot:IsRevealed(team, false)) then
			local x  = i % w
			local y  = (i - x) / w
			local ci = math.floor(y / s) * cols + math.floor(x / s) + 1
			seen[ci] = (seen[ci] or 0) + 1

			if not plot:IsWater() then
				land[ci] = (land[ci] or 0) + 1

				local owner
				if useReveal then
					if hasRevealedOwner then
						owner = plot:GetRevealedOwner(team, false)
					elseif plot:IsVisible(team, false) then
						owner = plot:GetOwner()
					end
				else
					owner = plot:GetOwner()
				end

				if owner and owner >= 0 and owner < maxMajor then
					local t = own[ci]
					if not t then
						t = {}
						own[ci] = t
					end
					t[owner] = (t[owner] or 0) + 1
				end
			end
		end
	end

	local cells = {}
	for ci, sn in pairs(seen) do
		local ln = land[ci]
		if ln and ln * 2 >= sn then
			local i0 = ci - 1
			local cx = i0 % cols
			local cy = (i0 - cx) / cols
			local owner = -1
			local t = own[ci]
			if t then
				local best = 0
				for id, cnt in pairs(t) do
					if cnt > best or (cnt == best and id < owner) then
						best  = cnt
						owner = id
					end
				end
			end
			cells[#cells + 1] = { cx = cx, cy = cy, owner = owner }
		end
	end

	-- hex image size: width from the fill factor, height keeps the hexagon's proportions
	local mapW = cols * cw + cw * 0.5
	local mapH = (rows - 1) * ch + cw * HEX_ASPECT
	local bw   = math.max(2, math.floor(cw * CONFIG.HEX_FILL + 0.5))
	local bh   = bw  -- square footprint: same width and height (grid spacing is unchanged)
	g_Layout = {
		cw = cw, ch = ch, rows = rows, cols = cols,
		bw = bw, bh = bh,
		ox = math.floor((CONFIG.MAP_W - mapW) / 2),
		oy = math.floor((CONFIG.MAP_H - mapH) / 2),
	}
	g_Cells     = cells
	g_MapTurn   = Game.GetGameTurn()
	g_MapViewer = Game.GetActivePlayer()
	g_Serial    = g_Serial + 1
end

local function MapStale()
	if g_MapViewer ~= Game.GetActivePlayer() then
		return true
	end
	return Game.GetGameTurn() - g_MapTurn >= CONFIG.SCAN_INTERVAL_TURNS
end

-- (Re)creates the hex controls from the cached cells + current ideologies.
local function BuildMap()
	for _, mgr in pairs(g_HexMgr) do
		mgr:ResetInstances()
	end
	for _, mgr in pairs(g_LabelMgr) do
		mgr:ResetInstances()
	end
	local L = g_Layout
	if not L or not g_List then
		return
	end

	-- owner -> ideology index (0 = in the list but no ideology). Owners that are
	-- not in the list (unmet in multiplayer) are drawn as unowned: no info leak.
	local ideoOf = {}
	for _, e in ipairs(g_List) do
		ideoOf[e.id] = e.ideo or 0
	end

	-- when HEX_FILL < 1 the hex is centred inside its grid slot
	local padX = (L.cw - L.bw) * 0.5
	local padY = (L.cw * HEX_ASPECT - L.bh) * 0.5

	local kindAt = {}   -- cell key -> ideology index (1..3), for the region labels
	local function Key(cx, cy) return cy * 8192 + cx end

	for _, c in ipairs(g_Cells) do
		local kind = "U"
		if c.owner >= 0 then
			local ideo = ideoOf[c.owner]
			if ideo and ideo > 0 then
				kind = ideo
			elseif ideo == 0 then
				kind = "N"
			end
		end

		local inst = g_HexMgr[kind]:GetInstance()
		-- Civ's y axis points north, the screen's points down; odd rows are shifted half a hex
		local x = L.ox + math.floor(c.cx * L.cw + (c.cy % 2) * L.cw * 0.5 + padX + 0.5)
		local y = L.oy + math.floor((L.rows - 1 - c.cy) * L.ch + padY + 0.5)
		inst.Root:SetSizeVal(L.bw, L.bh)
		inst.Root:SetOffsetVal(x, y)
		-- hexagon built from three bands: narrow top cap, full-width middle, narrow bottom cap
		local capH = math.max(1, math.floor(L.bh * 0.25 + 0.5))
		local capW = math.max(1, math.floor(L.bw * 0.5 + 0.5))
		inst.Top:SetSizeVal(capW, capH)
		inst.Mid:SetSizeVal(L.bw, math.max(1, L.bh - capH * 2))
		inst.Bot:SetSizeVal(capW, capH)

		if type(kind) == "number" then
			kindAt[Key(c.cx, c.cy)] = kind
		end
	end

	-- Region names: flood-fill connected groups of one ideology (odd rows are shifted
	-- half a cell right, so a cell touches cx-1/cx on even rows and cx/cx+1 on odd rows
	-- in the rows above and below).
	local visited, groups = {}, {}
	for _, c in ipairs(g_Cells) do
		local k0 = Key(c.cx, c.cy)
		local kind = kindAt[k0]
		if kind and not visited[k0] then
			visited[k0] = true
			local stack, members = { c }, {}
			while #stack > 0 do
				local cur = table.remove(stack)
				members[#members + 1] = cur
				local d = (cur.cy % 2 == 0) and -1 or 1
				local nb = {
					{ cur.cx - 1, cur.cy }, { cur.cx + 1, cur.cy },
					{ cur.cx, cur.cy - 1 }, { cur.cx + d, cur.cy - 1 },
					{ cur.cx, cur.cy + 1 }, { cur.cx + d, cur.cy + 1 },
				}
				for _, n in ipairs(nb) do
					local nk = Key(n[1], n[2])
					if kindAt[nk] == kind and not visited[nk] then
						visited[nk] = true
						stack[#stack + 1] = { cx = n[1], cy = n[2] }
					end
				end
			end
			groups[#groups + 1] = { kind = kind, cells = members }
		end
	end

	for _, g in ipairs(groups) do
		local n = #g.cells
		local minX, maxX, sx, sy = 1e9, -1e9, 0, 0
		for _, m in ipairs(g.cells) do
			local px = m.cx + (m.cy % 2) * 0.5
			if px < minX then minX = px end
			if px > maxX then maxX = px end
			sx = sx + px
			sy = sy + (L.rows - 1 - m.cy)
		end
		g.size   = n
		g.width  = (maxX - minX + 1) * L.cw
		g.area   = n * L.cw * L.ch
		g.mx, g.my = sx / n, sy / n
	end
	table.sort(groups, function(a, b) return a.size > b.size end)

	local drawn = 0
	for _, g in ipairs(CONFIG.SHOW_MAP_LABELS and groups or {}) do
		if drawn >= CONFIG.LABEL_MAX then
			break
		end
		if g.area >= CONFIG.LABEL_MIN_AREA_PX and g.width >= CONFIG.LABEL_MIN_WIDTH_PX then
			-- anchor the name on the group's cell closest to its centre, so it always sits on land
			local best, bestD = nil, 1e18
			for _, m in ipairs(g.cells) do
				local dx = (m.cx + (m.cy % 2) * 0.5) - g.mx
				local dy = (L.rows - 1 - m.cy) - g.my
				local dd = dx * dx * 0.5 + dy * dy * 2 -- prefer staying on the centre row
				if dd < bestD then
					best, bestD = m, dd
				end
			end
			local cxp = L.ox + best.cx * L.cw + (best.cy % 2) * L.cw * 0.5 + L.cw * 0.5
			local cyp = L.oy + (L.rows - 1 - best.cy) * L.ch + L.cw * HEX_ASPECT * 0.5
			local lx = math.floor(cxp - CONFIG.LABEL_BOX_W / 2 + 0.5)
			local ly = math.floor(cyp - CONFIG.LABEL_BOX_H / 2 + 0.5)
			lx = math.max(0, math.min(CONFIG.MAP_W - CONFIG.LABEL_BOX_W, lx))
			ly = math.max(0, math.min(CONFIG.MAP_H - CONFIG.LABEL_BOX_H, ly))

			local inst = g_LabelMgr[g.kind]:GetInstance()
			local txt = string.upper(IDEO[g.kind].name)
			inst.Shadow:SetText(txt)
			inst.Text:SetText(txt)
			inst.Root:SetOffsetVal(lx, ly)
			drawn = drawn + 1
		end
	end
end

-- Signature of what the hex controls would show right now.
local function MapSignature()
	local parts = { tostring(g_Serial) }
	for _, e in ipairs(g_List) do
		parts[#parts + 1] = e.id .. "=" .. (e.ideo or 0)
	end
	return table.concat(parts, ",")
end

local function RebuildData()
	if MapStale() then
		ScanMap()
	end
	g_List = BuildList()
	BuildStatus()
end

-------------------------------------------------------------------------------
-- POPUP
-------------------------------------------------------------------------------
local function FillCard(inst, idx, rank)
	local def  = IDEO[idx]
	local s    = g_Stats[idx]
	local best = s.best
	local total = 0
	for _, e in ipairs(g_List) do
		total = total + math.max(e.score, 0)
	end
	local share = math.floor(s.score * 100 / math.max(total, 1) + 0.5)

	inst.StripF:SetHide(idx ~= 1)
	inst.StripO:SetHide(idx ~= 2)
	inst.StripA:SetHide(idx ~= 3)
	inst.TintF:SetHide(idx ~= 1)
	inst.TintO:SetHide(idx ~= 2)
	inst.TintA:SetHide(idx ~= 3)

	inst.Rank:SetText("[COLOR_YELLOW]" .. rank .. "[ENDCOLOR]")
	inst.IdeoName:SetText(def.tag .. string.upper(def.name) .. "[ENDCOLOR]")

	CivIconHookup(best.id, 64, inst.CivIcon, inst.CivIconBG, inst.CivIconShadow, false, true)
	inst.Name:SetText(best.civName)
	inst.Leader:SetText(best.leader)
	inst.Stats:SetText(TEXT.CARD_NATIONS .. " " .. s.count .. "   " .. TEXT.CARD_POWER .. " " .. share .. "%")
	inst.Self:SetHide(best.id ~= Game.GetActivePlayer())
end

local function FillRow(inst, e, rank)
	CivIconHookup(e.id, 45, inst.CivIcon, inst.CivIconBG, inst.CivIconShadow, false, true)
	inst.Rank:SetText(tostring(rank))
	inst.Name:SetText(e.civName)

	inst.DotF:SetHide(e.ideo ~= 1)
	inst.DotO:SetHide(e.ideo ~= 2)
	inst.DotA:SetHide(e.ideo ~= 3)
	if e.ideo then
		inst.Ideology:SetText(IdeoName(e.ideo))
		inst.Tenets:SetText(tostring(e.tenets))
	else
		inst.Ideology:SetText(TEXT.NONE)
		inst.Tenets:SetText("-")
	end
	inst.Cities:SetText(tostring(e.cities))
	inst.Score:SetText(tostring(math.floor(e.score)))
	inst.Self:SetHide(e.id ~= Game.GetActivePlayer())
end

local function PopulatePopup()
	if not g_List then
		return
	end

	g_CardMgr:ResetInstances()
	g_RowMgr:ResetInstances()

	Controls.Title:SetText(g_Title)
	Controls.TitleShadow:SetText((string.gsub(g_Title, "%[[%u_]+%]", "")))
	Controls.Description:SetText(g_Desc)
	Controls.Footer:SetText(string.format(TEXT.FOOTER, math.max(g_MapTurn, 0)))

	-- hex map: only rebuilt when the scan / ownership / ideologies changed
	local sig = MapSignature()
	if sig ~= g_BuiltSig then
		BuildMap()
		g_BuiltSig = sig
	end

	-- one card per ideology that has followers (the others are simply not created)
	for rank, idx in ipairs(g_Order) do
		FillCard(g_CardMgr:GetInstance(), idx, rank)
	end

	for i, e in ipairs(g_List) do
		FillRow(g_RowMgr:GetInstance(), e, i)
	end

	local count = #g_List
	Controls.CardStack:SetHide(#g_Order == 0)
	Controls.OthersRow:SetHide(count == 0)
	Controls.Scroll:SetHide(count == 0)

	Controls.CardStack:CalculateSize()
	Controls.CardStack:ReprocessAnchoring()
	Controls.Stack:CalculateSize()
	Controls.Stack:ReprocessAnchoring()
	Controls.Scroll:CalculateInternalSize()
	-- the scroll panel may re-show its bar after resizing; keep it hidden (mouse wheel still scrolls)
	Controls.ScrollBarCtl:SetHide(true)
	Controls.ScrollUpCtl:SetHide(true)
	Controls.ScrollDownCtl:SetHide(true)
end

-------------------------------------------------------------------------------
-- POPUP ANIMATION (slide + fade, driven by the per-frame update hook)
-------------------------------------------------------------------------------
local g_AnimV   = 0   -- 0 = hidden, 1 = fully shown
local g_AnimDir = 0   -- +1 opening, -1 closing, 0 idle
local g_BaseY   = 0   -- AnimRoot's resting Y offset (set in ApplyIcons)
local g_LastT   = nil

local function Clock()
	if os and os.clock then
		return os.clock()
	end
	return nil
end

local function ApplyAnim()
	local v = g_AnimV * g_AnimV * (3 - 2 * g_AnimV) -- smoothstep
	Controls.AnimRoot:SetOffsetVal(0, g_BaseY + math.floor((1 - v) * CONFIG.ANIM_SLIDE + 0.5))
	pcall(function() Controls.AnimRoot:SetAlpha(v) end)
	pcall(function() Controls.DimRoot:SetAlpha(v) end)
end

local function HidePopupNow()
	g_AnimDir = 0
	g_AnimV   = 0
	Controls.Popup:SetHide(true)
end

-- instant = true skips the slide-out
local function HidePopup(instant)
	if instant == true or CONFIG.ANIM_DURATION <= 0 then
		HidePopupNow()
	elseif not Controls.Popup:IsHidden() then
		g_AnimDir = -1
		g_LastT = Clock()
		ContextPtr:SetUpdate(OnUpdate)
	end
end

-- click / key callbacks (they must not forward their arguments to HidePopup)
local function ClosePopup()
	HidePopup(false)
end

-------------------------------------------------------------------------------
-- REFRESH
-------------------------------------------------------------------------------
local function DoRefresh()
	if not CheckUnlocked() then
		Controls.IdeologyButton:SetHide(true)
		HidePopup(true)
		return
	end

	Controls.IdeologyButton:SetHide(false)
	Controls.IdeologyButton:SetToolTipString(TEXT.TITLE .. "[NEWLINE]" .. TEXT.TOOLTIP_HINT)

	-- only do real work if the popup is actually on screen
	if not Controls.Popup:IsHidden() then
		RebuildData()
		PopulatePopup()
	end
end

local function RefreshNow()
	return SafeRun(DoRefresh)
end

-- Single per-frame hook: runs the coalesced refresh and/or the popup animation,
-- and removes itself as soon as neither is pending (zero idle cost).
OnUpdate = function(dt)
	if g_Queued then
		g_Queued = false
		RefreshNow()
	end

	if g_AnimDir ~= 0 then
		local now = Clock()
		if now and g_LastT then
			dt = now - g_LastT
		end
		g_LastT = now
		if not dt or dt <= 0 then dt = 0.016 end
		if dt > 0.1 then dt = 0.1 end
		local step = dt / math.max(CONFIG.ANIM_DURATION, 0.001)
		g_AnimV = g_AnimV + g_AnimDir * step
		if g_AnimV >= 1 then
			g_AnimV, g_AnimDir = 1, 0
		elseif g_AnimV <= 0 then
			HidePopupNow()
		end
		if not Controls.Popup:IsHidden() then
			ApplyAnim()
		end
	end

	if not g_Queued and g_AnimDir == 0 then
		ContextPtr:ClearUpdate()
	end
end

local function QueueRefresh()
	if not g_Queued then
		g_Queued = true
		ContextPtr:SetUpdate(OnUpdate)
	end
end

local function ShowPopup()
	if not CheckUnlocked() then
		return
	end
	if not SafeRun(RebuildData) then
		return
	end
	Controls.Popup:SetHide(false)
	SafeRun(PopulatePopup)

	if CONFIG.ANIM_DURATION <= 0 then
		g_AnimV, g_AnimDir = 1, 0
		ApplyAnim()
	else
		g_AnimDir = 1 -- continues smoothly from wherever a half-finished close was
		g_LastT = Clock()
		ApplyAnim()
		ContextPtr:SetUpdate(OnUpdate)
	end
end

-------------------------------------------------------------------------------
-- BUTTON ICON
-------------------------------------------------------------------------------
local function TryHookup(index, size, atlas, img)
	if IconHookup(index, size, atlas, img) then
		return true
	end
	for _, alt in ipairs({ 256, 128, 64, 45 }) do
		if alt ~= size and IconHookup(index, alt, atlas, img) then
			return true
		end
	end
	return false
end

local function HookIcon(img, size)
	img:SetSizeVal(size, size)

	if CONFIG.ICON_ATLAS and TryHookup(CONFIG.ICON_INDEX or 0, size, CONFIG.ICON_ATLAS, img) then
		return true
	end
	if CONFIG.ICON_TEXTURE then
		img:SetTexture(CONFIG.ICON_TEXTURE)
		return true
	end
	local unit = CONFIG.ICON_UNIT and GameInfo.Units[CONFIG.ICON_UNIT]
	if unit and TryHookup(unit.PortraitIndex, size, unit.IconAtlas, img) then
		return true
	end
	local tech = CONFIG.ICON_TECH and GameInfo.Technologies[CONFIG.ICON_TECH]
	if tech and TryHookup(tech.PortraitIndex, size, tech.IconAtlas, img) then
		return true
	end
	return false
end

local function ApplyIcons()
	local size = CONFIG.ICON_SIZE
	Controls.IdeologyButton:SetSizeVal(size, size)
	Controls.IconShadowFar:SetOffsetVal(math.floor(size / 20), math.floor(size / 16))
	Controls.IconShadowNear:SetOffsetVal(math.floor(size / 40), math.floor(size / 32))
	HookIcon(Controls.ButtonIcon, size)
	HookIcon(Controls.IconShadowNear, size)
	HookIcon(Controls.IconShadowFar, size)

	-- popup header: sits above the panel, only its bottom HEADER_OVERLAP part overlaps it
	local hsize = CONFIG.HEADER_ICON_SIZE
	local raise = CONFIG.PANEL_RAISE or 0
	local hang  = hsize - (CONFIG.HEADER_OVERLAP_PX or 0) - raise
	local top   = -hang
	g_BaseY = math.floor((hang + raise) / 2) - raise
	Controls.AnimRoot:SetOffsetVal(0, g_BaseY)
	Controls.HeaderIcon:SetOffsetVal(0, top)
	Controls.HeaderShadowNear:SetOffsetVal(math.floor(hsize / 40), top + math.floor(hsize / 32))
	Controls.HeaderShadowFar:SetOffsetVal(math.floor(hsize / 20), top + math.floor(hsize / 16))
	HookIcon(Controls.HeaderIcon, hsize)
	HookIcon(Controls.HeaderShadowNear, hsize)
	HookIcon(Controls.HeaderShadowFar, hsize)
end

-------------------------------------------------------------------------------
-- INPUT
-------------------------------------------------------------------------------
local function OnButtonClicked()
	if Controls.Popup:IsHidden() or g_AnimDir == -1 then
		ShowPopup()
	else
		HidePopup(false)
	end
end

ContextPtr:SetInputHandler(function(uiMsg, wParam, lParam)
	if not Controls.Popup:IsHidden() then
		if uiMsg == KeyEvents.KeyDown and wParam == Keys.VK_ESCAPE then
			HidePopup(false)
			return true
		end
		-- right click, or a mouse side button (523 = XBUTTON down, 524 = up)
		if uiMsg == MouseEvents.RButtonUp or uiMsg == MouseEvents.RButtonDown or uiMsg == 523 then
			HidePopup(false)
			return true
		end
		if uiMsg == 524 then
			return true
		end
	end
	return false
end)

-------------------------------------------------------------------------------
-- EVENTS
-------------------------------------------------------------------------------
local function OnTurnStart()      QueueRefresh() end
local function OnLoadScreenClose() QueueRefresh() end

local function OnActivePlayerChanged()
	-- hotseat / observer switch: drop the old viewer's popup + cached map, rebuild for the new one
	HidePopup(true)
	g_MapViewer = -1
	g_BuiltSig  = ""
	g_List      = nil
	ApplyIcons()
	QueueRefresh()
end

ContextPtr:SetShutdown(function()
	Events.ActivePlayerTurnStart.Remove(OnTurnStart)
	Events.GameplaySetActivePlayer.Remove(OnActivePlayerChanged)
	Events.LoadScreenClose.Remove(OnLoadScreenClose)
	ContextPtr:ClearUpdate()
end)

-------------------------------------------------------------------------------
-- INIT
-------------------------------------------------------------------------------
local function Initialize()
	BuildIdeologyTables()

	Controls.IdeologyButton:SetOffsetVal(CONFIG.BUTTON_OFFSET_X, CONFIG.BUTTON_OFFSET_Y)
	Controls.Popup:SetHide(true)
	ApplyIcons()

	Controls.OthersLabel:SetText(TEXT.OTHERS)
	Controls.HdrIdeology:SetText(TEXT.COL_IDEOLOGY)
	Controls.HdrTenets:SetText(TEXT.COL_TENETS)
	Controls.HdrCities:SetText(TEXT.COL_CITIES)
	Controls.HdrScore:SetText(TEXT.COL_SCORE)

	Controls.IdeologyButton:RegisterCallback(Mouse.eLClick, OnButtonClicked)
	Controls.CloseButton:RegisterCallback(Mouse.eLClick, ClosePopup)
	Controls.Backdrop:RegisterCallback(Mouse.eLClick, ClosePopup)
	Controls.Backdrop:RegisterCallback(Mouse.eRClick, ClosePopup)
	Controls.PanelCatcher:RegisterCallback(Mouse.eRClick, ClosePopup)

	-- cheap triggers only: your turn starting, load, player switch
	Events.ActivePlayerTurnStart.Add(OnTurnStart)
	Events.GameplaySetActivePlayer.Add(OnActivePlayerChanged)
	Events.LoadScreenClose.Add(OnLoadScreenClose)

	QueueRefresh()
end

Initialize()