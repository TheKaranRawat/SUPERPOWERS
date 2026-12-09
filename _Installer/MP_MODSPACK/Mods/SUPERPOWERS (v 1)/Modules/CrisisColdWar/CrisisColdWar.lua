-------------------------------------------------------------------------------
-- COLD WAR (InGameUIAddin)
--
-- A top-right button that unlocks once the first Manhattan Project is built.
-- It opens a popup ranking every major civ by military power / nukes, with the
-- top two highlighted as superpowers. If the top two go to war the popup flips
-- from "Cold War" to "Hot War".
--
-- MULTIPLAYER SAFETY
--   * Read-only UI. No GameEvents, no network messages, no database changes,
--     no game state is modified, so it cannot cause a desync.
--   * In multiplayer / hotseat only civs you have met (and your own team) are
--     listed, and war markers only count wars against civs you have met.
--   * The cached list is rebuilt whenever the active player changes, so
--     hotseat players never see each other's view.
--   * Sorting is fully deterministic (score, then player id) and all numbers
--     are sanitised (no NaN / inf) so the comparator can never be inconsistent.
--
-- PERFORMANCE
--   * Unit scanning (the only expensive part) runs once every
--     CONFIG.SCAN_INTERVAL_TURNS turns (plus once when the button unlocks or a
--     save loads). Opening the popup never triggers a scan.
--   * War declarations only rebuild the list from the cached scan (no unit
--     loop), and bursts of war events are coalesced into ONE refresh on the
--     next frame. The per-frame update hook is only attached while a refresh
--     or animation is pending, so the idle cost is zero.
--   * Popup rows are pooled by InstanceManager (no leak on repeated opens).
--
-- HARDENING
--   * Every entry point (events, callbacks, per-frame hook, init steps) is
--     wrapped in pcall. A failure is logged (limited) and never propagates
--     into the game; the per-frame hook disarms itself if it ever errors.
--   * The scan is built in a temporary table and swapped in only when
--     complete; one broken player cannot abort the scan of the others.
--   * Event registration tolerates missing events and is cleanly removed on
--     shutdown.
-------------------------------------------------------------------------------
include("IconSupport")
include("InstanceManager")

-------------------------------------------------------------------------------
-- SAFE GAME-API ACCESS FOR CONFIG
-------------------------------------------------------------------------------
local function IsMultiplayerGame()
	local ok, res = pcall(function() return Game.IsGameMultiPlayer() end)
	return (ok and res) and true or false
end

local g_IsMP = IsMultiplayerGame()

-------------------------------------------------------------------------------
-- CONFIG
-------------------------------------------------------------------------------
local CONFIG = {
	-- Icon (button + popup header). Priority:
	--   ICON_ATLAS/ICON_INDEX  >  ICON_TEXTURE  >  ICON_UNIT  >  ICON_TECH
	-- The unit's portrait (Units.PortraitIndex / Units.IconAtlas) is used, not
	-- its map flag icon.
	ICON_UNIT    = "UNIT_TSAR_BOMBA",
	ICON_TECH    = "TECH_GLOBALIZATION", -- fallback if the unit does not exist
	ICON_ATLAS   = nil,                  -- e.g. "COLDWAR_ICON_ATLAS" (your own IconTextureAtlases entry)
	ICON_INDEX   = 0,
	ICON_TEXTURE = nil,                  -- e.g. "ColdWarIcon128.dds" (must match the size below)

	-- Pixel sizes. Unit icon atlases only contain 45, 64, 128 and 256, so pick one
	-- of those (80 is not available unless you supply your own atlas/texture).
	ICON_SIZE        = 64,               -- top-right button icon (64 = small, 45 = tiny, 128 = old size)
	HEADER_ICON_SIZE = 256,              -- Tsar Bomba at the top of the popup; half of it hangs off the panel
	                                     -- (title/description/rows are laid out in the XML for 256)
	SUPER_ICON_SIZE  = 128,              -- civ icon on the rank 1 / rank 2 cards (64, 128 or 256 are safe)
	SUPER_ICON_SHADOW = true,            -- drop shadow behind the rank 1 / rank 2 civ icons
	HEADER_OVERLAP_PX = 22,              -- pixels of the bottom of the header icon that overlap the panel's top edge
	PANEL_RAISE       = 25,              -- extra pixels the panel is raised while the icon stays put (more overlap)
	                                     -- (the icon offsets in the XML are set up for 22 + 25)

	-- Popup open / close animation
	ANIM_DURATION = 0.3,                 -- seconds for the slide + fade (0 = instant)
	ANIM_SLIDE    = 270,                 -- pixels the panel slides (up when opening, down when closing)

	-- Button position (pixels in from the right / down from the top).
	-- Raise BUTTON_OFFSET_Y if it overlaps your notification stack.
	BUTTON_OFFSET_X = g_IsMP and 500 or 455,
	BUTTON_OFFSET_Y = 24,

	-- Unlock condition
	REQUIRE_MANHATTAN = true,            -- false = button always visible (handy for testing)
	MANHATTAN_PROJECT = "PROJECT_MANHATTAN_PROJECT",

	-- Which unit types count as nukes
	NUKE_UNITS = { "UNIT_ATOMIC_BOMB", "UNIT_NUCLEAR_MISSILE", "UNIT_TSAR_BOMBA", "UNIT_ICBM_MISSILE" },

	-- How often the expensive unit scan runs. Opening the popup never scans;
	-- it shows the last snapshot.
	SCAN_INTERVAL_TURNS = 5,

	-- Ranking score = Military Might + (nukes * NUKE_WEIGHT)
	NUKE_WEIGHT = 50,

	-- Only list yourself, your team and civs your team has met.
	--   "auto" = on in multiplayer/hotseat (no fog-of-war leaks), off in single player
	--   true / false = force it
	ONLY_MET_CIVS = "auto",

	-- true = a war against a city-state also shows the [ICON_WAR] marker
	WAR_INCLUDES_CITY_STATES = false,

	-- How many errors to write to the log before going quiet
	MAX_LOGGED_ERRORS = 10,
}

-------------------------------------------------------------------------------
-- TEXT (kept in Lua on purpose: the mod makes NO database changes)
-------------------------------------------------------------------------------
local TEXT = {
	TITLE_COLD   = "COLD WAR", -- colour comes from the Title label in the XML (dark brownish orange)
	TITLE_HOT    = "[COLOR_NEGATIVE_TEXT]HOT WAR[ENDCOLOR]",
	TOOLTIP_HINT = "Click to view the global power rankings.",

	-- %s = top power, %s = second power
	DESC_HOT        = "[COLOR_NEGATIVE_TEXT]The Cold War has turned hot![ENDCOLOR] %s and %s are at war. Seizing any cities will trigger a nuclear response.",
	DESC_HOT_NONUKE = "[COLOR_NEGATIVE_TEXT]The Cold War has turned hot![ENDCOLOR] %s and %s are at war. Seizing any cities will trigger a nuclear response.",
	DESC_PROXY      = "%s and %s eye each other across the nuclear divide as their rivalries bleed into proxy wars around the globe. One miscalculation could end it all.",
	DESC_MAD        = "A tense standoff grips the world. %s and %s each wield enough firepower to destroy the other, only the fear of mutual destruction keeps the peace.",
	DESC_MONOPOLY   = "%s alone holds the bomb, and %s will stop at nothing to close the gap. The balance of terror is dangerously uneven.",
	DESC_RACE       = "The Manhattan Project is complete and the nuclear arms race has begun. %s and %s lead the world in military power, each racing to build the arsenal that will decide history.",
	DESC_ALONE      = "Only one SUPERPOWER remains. Will the world ever live under a free sky?",
	DESC_UNKNOWN    = "You have not met enough nations to judge the balance of power. Only the powers you know of are shown here.",

	SUPERPOWER = "[COLOR_YELLOW]SUPERPOWER[ENDCOLOR]",
	OTHERS     = "OTHER NATIONS",
	COL_NUKES  = "Nukes",
	COL_ARMY   = "Army",
	COL_NAVY   = "Navy",
	COL_MIGHT  = "Might",
	FOOTER     = "Seizing cities from nuclear powers will guarantee a nuclear first strike.",
}

-------------------------------------------------------------------------------
-- STATE
-------------------------------------------------------------------------------
local g_Unlocked    = false
local g_NukeTypes   = {}
local g_Scan        = {}     -- viewer-independent snapshot (expensive to build)
local g_NeedScan    = true   -- first scan happens as soon as the button unlocks
local g_ScanTurn    = -1000  -- game turn of the last scan
local g_List        = nil    -- viewer-specific sorted list (cheap to build)
local g_Filtered    = false  -- true if g_List was limited to met civs
local g_Hot         = false
local g_Title       = ""
local g_Desc        = ""
local g_Queued      = false
local g_ErrorCount  = 0
local g_ShutDown    = false
local OnUpdate -- forward declaration (defined in REFRESH)

local g_SuperMgr = InstanceManager:new("SuperInstance", "Root", Controls.SuperStack) -- rank 1 | rank 2 (side by side)
local g_RowMgr   = InstanceManager:new("RowInstance",   "Root", Controls.Stack)      -- rank 3+ (centered column)

-------------------------------------------------------------------------------
-- HELPERS
-------------------------------------------------------------------------------
local function LogError(where, err)
	if g_ErrorCount < CONFIG.MAX_LOGGED_ERRORS then
		g_ErrorCount = g_ErrorCount + 1
		print("ColdWar UI error (" .. tostring(where) .. "): " .. tostring(err))
	end
end

local function SafeRun(fn, ...)
	local ok, err = pcall(fn, ...)
	if not ok then
		LogError("SafeRun", err)
	end
	return ok
end

-- Finite number or 0 (guards against nil / NaN / inf, which would break sorting and math.floor).
local function Num(x)
	x = tonumber(x)
	if not x or x ~= x or x == math.huge or x == -math.huge then
		return 0
	end
	return x
end

-- Localise a text key if it is one; plain strings pass through unchanged.
local function L(s)
	if s == nil then
		return ""
	end
	local ok, res = pcall(Locale.ConvertTextKey, tostring(s))
	if ok and res then
		return res
	end
	return tostring(s)
end

local function MaxMajorCivs()
	local n = GameDefines and tonumber(GameDefines.MAX_MAJOR_CIVS)
	return (n and n > 0) and n or 22
end

local function MaxCivPlayers()
	local n = GameDefines and tonumber(GameDefines.MAX_CIV_PLAYERS)
	return (n and n > 0) and n or 63
end

local function BuildNukeSet()
	g_NukeTypes = {}
	for _, name in ipairs(CONFIG.NUKE_UNITS) do
		local id = GameInfoTypes[name]
		if id then
			g_NukeTypes[id] = true
		end
	end
end

local function OnlyMetActive()
	if CONFIG.ONLY_MET_CIVS == "auto" then
		local ok, res = pcall(function()
			return Game.IsNetworkMultiPlayer() or Game.IsHotSeat()
		end)
		return (ok and res) and true or false
	end
	return CONFIG.ONLY_MET_CIVS and true or false
end

-- Has anyone completed the Manhattan Project? Latches once true. Very cheap.
local function CheckUnlocked()
	if g_Unlocked then
		return true
	end
	if not CONFIG.REQUIRE_MANHATTAN then
		g_Unlocked = true
		return true
	end

	local projectID = GameInfoTypes[CONFIG.MANHATTAN_PROJECT]
	if not projectID then
		return false
	end

	for teamID = 0, MaxMajorCivs() - 1 do
		local team = Teams[teamID]
		if team and team:GetProjectCount(projectID) > 0 then
			g_Unlocked = true
			return true
		end
	end
	return false
end

-- EXPENSIVE: loops over every unit a player owns.
local function CountMilitary(player)
	local nukes, army, navy = 0, 0, 0
	local DOMAIN_SEA = DomainTypes.DOMAIN_SEA
	for unit in player:Units() do
		if unit then
			if g_NukeTypes[unit:GetUnitType()] then
				nukes = nukes + 1
			elseif unit:IsCombatUnit() then
				if unit:GetDomainType() == DOMAIN_SEA then
					navy = navy + 1
				else
					army = army + 1 -- land + air
				end
			end
		end
	end
	return nukes, army, navy
end

-- EXPENSIVE: snapshot of every living major civ. Viewer-independent so it can
-- be cached and shared between players in hotseat. Built in a temp table and
-- swapped in only when finished; a failure for one civ never aborts the rest.
local function ScanAll()
	local scan = {}
	for id = 0, MaxMajorCivs() - 1 do
		local p = Players[id]
		if p and p:IsAlive() then
			local nukes, army, navy = 0, 0, 0
			local ok, n, a, v = pcall(CountMilitary, p)
			if ok then
				nukes, army, navy = Num(n), Num(a), Num(v)
			else
				LogError("CountMilitary", n)
			end

			local might = 0
			local okM, m = pcall(function() return p:GetMilitaryMight() end)
			if okM then
				might = Num(m)
			end

			local civName, leader = "", ""
			pcall(function()
				civName = L(p:GetCivilizationShortDescription())
				leader  = L(p:GetName())
			end)

			scan[#scan + 1] = {
				id      = id,
				team    = p:GetTeam(),
				civName = civName,
				leader  = leader,
				nukes   = nukes,
				army    = army,
				navy    = navy,
				might   = might,
			}
		end
	end
	g_Scan     = scan
	g_NeedScan = false
	g_ScanTurn = Game.GetGameTurn()
end

-- CHEAP: O(civs) team lookups. When filtering (multiplayer) only wars against
-- civs the viewer has met (or their own team) are counted, so the marker can
-- never reveal a war with someone the viewer does not know.
local function IsAtWarWithAnyone(player, filter, activeTeam, activeTeamID)
	local myID   = player:GetID()
	local myTeam = player:GetTeam()
	local team   = Teams[myTeam]
	if not team then
		return false
	end
	local last = MaxMajorCivs() - 1
	if CONFIG.WAR_INCLUDES_CITY_STATES then
		last = MaxCivPlayers() - 1
	end

	for id = 0, last do
		if id ~= myID then
			local other = Players[id]
			if other and other:IsAlive() then
				local otherTeam = other:GetTeam()
				if otherTeam ~= myTeam and team:IsAtWar(otherTeam) then
					if (not filter) or otherTeam == activeTeamID or activeTeam:IsHasMet(otherTeam) then
						return true
					end
				end
			end
		end
	end
	return false
end

-- CHEAP: builds the viewer-specific, sorted list from the cached scan.
-- Returns list, wasFiltered.
local function BuildList()
	local list         = {}
	local activeID     = Game.GetActivePlayer()
	local activeTeamID = Game.GetActiveTeam()
	local activeTeam   = Teams[activeTeamID]
	local filter       = (OnlyMetActive() and activeTeam ~= nil) and true or false
	local weight       = Num(CONFIG.NUKE_WEIGHT)

	for _, s in ipairs(g_Scan) do
		local p = Players[s.id]
		if p and p:IsAlive() then
			if (not filter) or s.id == activeID or s.team == activeTeamID or activeTeam:IsHasMet(s.team) then
				list[#list + 1] = {
					id      = s.id,
					team    = s.team,
					civName = s.civName,
					leader  = s.leader,
					nukes   = s.nukes,
					army    = s.army,
					navy    = s.navy,
					might   = s.might,
					score   = s.might + s.nukes * weight,
					atWar   = IsAtWarWithAnyone(p, filter, activeTeam, activeTeamID),
				}
			end
		end
	end

	-- deterministic on every client (tie-break on player id; ids are unique so
	-- the comparator is a strict weak ordering and scores are finite numbers)
	table.sort(list, function(a, b)
		if a.score ~= b.score then
			return a.score > b.score
		end
		return a.id < b.id
	end)
	return list, filter
end

-- Returns isHot, titleText, descriptionText for the current top two.
local function BuildStatus(list, filtered)
	local a, b = list[1], list[2]

	if not (a and b) then
		if filtered then
			return false, TEXT.TITLE_COLD, TEXT.DESC_UNKNOWN
		end
		return false, TEXT.TITLE_COLD, TEXT.DESC_ALONE
	end

	local teamA = Teams[a.team]
	if teamA and a.team ~= b.team and teamA:IsAtWar(b.team) then
		-- DESC_HOT / DESC_HOT_NONUKE only take the two civ names
		local totalNukes = a.nukes + b.nukes
		local fmt = (totalNukes > 0) and TEXT.DESC_HOT or TEXT.DESC_HOT_NONUKE
		return true, TEXT.TITLE_HOT, string.format(fmt, a.civName, b.civName)
	end

	if a.nukes > 0 and b.nukes > 0 then
		if a.atWar or b.atWar then
			return false, TEXT.TITLE_COLD, string.format(TEXT.DESC_PROXY, a.civName, b.civName)
		end
		return false, TEXT.TITLE_COLD, string.format(TEXT.DESC_MAD, a.civName, b.civName)
	elseif a.nukes > 0 or b.nukes > 0 then
		local holder, other = a, b
		if a.nukes == 0 then
			holder, other = b, a
		end
		return false, TEXT.TITLE_COLD, string.format(TEXT.DESC_MONOPOLY, holder.civName, other.civName)
	end

	return false, TEXT.TITLE_COLD, string.format(TEXT.DESC_RACE, a.civName, b.civName)
end

-------------------------------------------------------------------------------
-- POPUP
-------------------------------------------------------------------------------
-- Drop shadow behind a big civ icon: a black-tinted copy of the civ emblem
-- (the tint/alpha is set in the XML, IconHookup leaves it alone), offset down/right.
local function HookCivShadow(img, civInfo, size, dx, dy)
	img:SetSizeVal(size, size)
	img:SetOffsetVal(dx, dy)
	local ok = civInfo and IconHookup(civInfo.PortraitIndex, size, civInfo.IconAtlas, img)
	img:SetHide(not ok)
end

local function FillStats(inst, e)
	if e.nukes > 0 then
		inst.Nukes:SetText("[COLOR_NEGATIVE_TEXT]" .. e.nukes .. "[ENDCOLOR]")
	else
		inst.Nukes:SetText("0")
	end
	inst.Army:SetText(tostring(e.army))
	inst.Navy:SetText(tostring(e.navy))
	inst.Might:SetText(tostring(math.floor(e.might)))
	inst.WarIcon:SetHide(not e.atWar)
	inst.Self:SetHide(e.id ~= Game.GetActivePlayer())
end

-- Rank 1 / rank 2 card
local function FillSuper(inst, e, rank)
	local size = CONFIG.SUPER_ICON_SIZE
	inst.IconBox:SetSizeVal(size, size)
	inst.CivIconBG:SetSizeVal(size, size)
	inst.CivIconShadow:SetSizeVal(size, size)
	inst.CivIcon:SetSizeVal(size, size)

	if CONFIG.SUPER_ICON_SHADOW then
		local p = Players[e.id]
		local civInfo = p and GameInfo.Civilizations[p:GetCivilizationType()]
		-- far = size/20,size/16   near = half of that (same proportions as the button)
		HookCivShadow(inst.FarShadow,  civInfo, size, math.floor(size / 20), math.floor(size / 16))
		HookCivShadow(inst.NearShadow, civInfo, size, math.floor(size / 40), math.floor(size / 32))
	else
		inst.FarShadow:SetHide(true)
		inst.NearShadow:SetHide(true)
	end
	CivIconHookup(e.id, size, inst.CivIcon, inst.CivIconBG, inst.CivIconShadow, false, true)

	inst.Rank:SetText("[COLOR_YELLOW]" .. rank .. "[ENDCOLOR]")
	inst.Tag:SetText(TEXT.SUPERPOWER)
	inst.Name:SetText(e.civName)
	inst.Leader:SetText(e.leader)

	inst.LblNukes:SetText(TEXT.COL_NUKES)
	inst.LblArmy:SetText(TEXT.COL_ARMY)
	inst.LblNavy:SetText(TEXT.COL_NAVY)
	inst.LblMight:SetText(TEXT.COL_MIGHT)

	FillStats(inst, e)
end

-- Rank 3+ row
local function FillRow(inst, e, rank)
	CivIconHookup(e.id, 45, inst.CivIcon, inst.CivIconBG, inst.CivIconShadow, false, true)
	inst.Rank:SetText(tostring(rank))
	inst.Name:SetText(e.civName)
	FillStats(inst, e)
end

local function PopulatePopup()
	if not g_List then
		return
	end

	g_SuperMgr:ResetInstances()
	g_RowMgr:ResetInstances()

	Controls.Title:SetText(g_Title)
	-- same text, colour tags stripped (drawn black in the XML)
	Controls.TitleShadow:SetText((string.gsub(g_Title, "%[[%u%d_]+%]", "")))
	Controls.Description:SetText(g_Desc)
	Controls.PanelHot:SetHide(not g_Hot)
	Controls.Footer:SetText(TEXT.FOOTER)

	-- one bad row must not leave the rest of the popup unfilled
	for i, e in ipairs(g_List) do
		if i <= 2 then
			SafeRun(function() FillSuper(g_SuperMgr:GetInstance(), e, i) end)
		else
			SafeRun(function() FillRow(g_RowMgr:GetInstance(), e, i) end)
		end
	end

	local count = #g_List
	Controls.SuperStack:SetHide(count == 0)
	Controls.SuperSeparator:SetHide(count < 2)
	Controls.OthersRow:SetHide(count <= 2)
	Controls.Scroll:SetHide(count <= 2)

	Controls.SuperStack:CalculateSize()
	Controls.SuperStack:ReprocessAnchoring()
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
local g_LastT   = nil -- last clock reading while animating

local function Clock()
	if os and os.clock then
		local ok, t = pcall(os.clock)
		if ok then
			return t
		end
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

-- instant = true skips the slide-out (used when the popup must vanish at once)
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
	SafeRun(HidePopup, false)
end

-------------------------------------------------------------------------------
-- REFRESH
-------------------------------------------------------------------------------
local function DoRefresh()
	if not CheckUnlocked() then
		Controls.ColdWarButton:SetHide(true)
		HidePopup(true)
		return
	end

	if g_NeedScan then
		ScanAll()
	end
	g_List, g_Filtered = BuildList()
	g_Hot, g_Title, g_Desc = BuildStatus(g_List, g_Filtered)

	Controls.ColdWarButton:SetHide(false)
	Controls.HotBar:SetHide(not g_Hot)
	Controls.ColdWarButton:SetToolTipString(g_Title .. "[NEWLINE]" .. TEXT.TOOLTIP_HINT)

	if not Controls.Popup:IsHidden() then
		PopulatePopup()
	end
end

-- Immediate refresh (used when the player clicks the button). Only scans if
-- no snapshot exists yet.
local function RefreshNow(rescan)
	if rescan then
		g_NeedScan = true
	end
	return SafeRun(DoRefresh)
end

-- Body of the per-frame hook: runs the coalesced refresh and/or the popup
-- animation, and removes itself as soon as neither is pending.
local function UpdateBody(dt)
	if g_Queued then
		g_Queued = false
		RefreshNow(false)
	end

	if g_AnimDir ~= 0 then
		local now = Clock()
		if now and g_LastT then
			dt = now - g_LastT -- real elapsed seconds
		end
		g_LastT = now
		dt = tonumber(dt)
		if not dt or dt <= 0 then dt = 0.016 end
		if dt > 0.1 then dt = 0.1 end -- a hitch must not skip the animation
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

-- Single per-frame hook. Protected: if anything in the body throws, the hook
-- disarms itself and leaves the popup in a sane state instead of erroring
-- every frame.
OnUpdate = function(dt)
	local ok, err = pcall(UpdateBody, dt)
	if not ok then
		LogError("OnUpdate", err)
		g_Queued  = false
		g_AnimDir = 0
		pcall(function() ContextPtr:ClearUpdate() end)
		pcall(function()
			if not Controls.Popup:IsHidden() then
				g_AnimV = 1
				ApplyAnim()
			end
		end)
	end
end

-- Deferred, coalesced refresh (used by game events). Any number of calls in
-- the same frame result in a single refresh.
local function QueueRefresh(rescan)
	if g_ShutDown then
		return
	end
	if rescan then
		g_NeedScan = true
	end
	if not g_Queued then
		g_Queued = true
		ContextPtr:SetUpdate(OnUpdate)
	end
end

local function ShowPopup()
	if not RefreshNow(false) or not g_List then
		return
	end
	Controls.Popup:SetHide(false)
	if not SafeRun(PopulatePopup) then
		HidePopupNow() -- never leave a half-built popup on screen
		return
	end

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
-- IconHookup that falls back to another atlas size if the requested one is
-- missing (the control keeps the requested pixel size).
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

-- Hooks one Image control up to the configured icon at the given pixel size.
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
	-- top-right button (shadow offsets scale with the icon size)
	local size = CONFIG.ICON_SIZE
	Controls.ColdWarButton:SetSizeVal(size, size)
	Controls.HotBar:SetSizeVal(math.floor(size * 0.65), 3)
	Controls.IconShadowFar:SetOffsetVal(math.floor(size / 20), math.floor(size / 16))
	Controls.IconShadowNear:SetOffsetVal(math.floor(size / 40), math.floor(size / 32))
	HookIcon(Controls.ButtonIcon, size)
	HookIcon(Controls.IconShadowNear, size)
	HookIcon(Controls.IconShadowFar, size)

	-- popup header: sits above the panel, only its bottom HEADER_OVERLAP part overlaps it
	local hsize = CONFIG.HEADER_ICON_SIZE
	local raise = CONFIG.PANEL_RAISE or 0
	local hang  = hsize - (CONFIG.HEADER_OVERLAP_PX or 0) - raise -- part of the icon above the panel
	local top   = -hang
	-- centre on screen as if the panel were not raised; the raise then moves the panel up
	-- while the icon keeps its screen position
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

local function InputHandler(uiMsg, wParam, lParam)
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
			return true -- swallow the matching release so it does not trigger anything else
		end
	end
	return false
end

ContextPtr:SetInputHandler(function(uiMsg, wParam, lParam)
	local ok, handled = pcall(InputHandler, uiMsg, wParam, lParam)
	if not ok then
		LogError("Input", handled)
		return false -- never swallow input because of our own error
	end
	return handled and true or false
end)

-------------------------------------------------------------------------------
-- EVENTS
-------------------------------------------------------------------------------
local function OnTurnStart()
	-- rescan units only every SCAN_INTERVAL_TURNS turns; otherwise just rebuild
	-- the list from the cached scan (cheap) so war / Hot War state stays current
	if Game.GetGameTurn() - g_ScanTurn >= CONFIG.SCAN_INTERVAL_TURNS then
		g_NeedScan = true
	end
	QueueRefresh(false)
end

local function OnWarStateChanged() QueueRefresh(false) end  -- cached scan is still valid
local function OnLoadScreenClose() QueueRefresh(false) end  -- g_NeedScan is already true on a fresh load

local function OnActivePlayerChanged()
	-- hotseat / observer switch: drop the old viewer's popup, rebuild for the new one
	HidePopup(true)
	ApplyIcons()
	QueueRefresh(false)
end

-- Registered handlers (kept so shutdown can remove exactly what was added).
local g_Handlers = {}

local function Register(eventName, fn)
	local wrapped = function(...)
		if g_ShutDown then
			return
		end
		local ok, err = pcall(fn, ...)
		if not ok then
			LogError(eventName, err)
		end
	end
	local ok = pcall(function() Events[eventName].Add(wrapped) end)
	if ok then
		g_Handlers[#g_Handlers + 1] = { name = eventName, fn = wrapped }
	else
		print("ColdWar UI: event not available: " .. tostring(eventName))
	end
end

ContextPtr:SetShutdown(function()
	g_ShutDown = true
	for _, h in ipairs(g_Handlers) do
		pcall(function() Events[h.name].Remove(h.fn) end)
	end
	g_Handlers = {}
	pcall(function() ContextPtr:ClearUpdate() end)
end)

-------------------------------------------------------------------------------
-- INIT
-------------------------------------------------------------------------------
local function Initialize()
	SafeRun(BuildNukeSet)

	SafeRun(function()
		Controls.ColdWarButton:SetOffsetVal(CONFIG.BUTTON_OFFSET_X, CONFIG.BUTTON_OFFSET_Y)
		Controls.Popup:SetHide(true)
	end)
	SafeRun(ApplyIcons)

	SafeRun(function()
		Controls.OthersLabel:SetText(TEXT.OTHERS)
		Controls.HdrNukes:SetText(TEXT.COL_NUKES)
		Controls.HdrArmy:SetText(TEXT.COL_ARMY)
		Controls.HdrNavy:SetText(TEXT.COL_NAVY)
		Controls.HdrMight:SetText(TEXT.COL_MIGHT)
	end)

	SafeRun(function()
		Controls.ColdWarButton:RegisterCallback(Mouse.eLClick, function() SafeRun(OnButtonClicked) end)
		Controls.CloseButton:RegisterCallback(Mouse.eLClick, ClosePopup)
		Controls.Backdrop:RegisterCallback(Mouse.eLClick, ClosePopup)
		Controls.Backdrop:RegisterCallback(Mouse.eRClick, ClosePopup)
		Controls.PanelCatcher:RegisterCallback(Mouse.eRClick, ClosePopup) -- right click anywhere on the panel
	end)

	-- cheap triggers only: your turn starting, a war starting / ending, load, player switch
	Register("ActivePlayerTurnStart",   OnTurnStart)
	Register("WarStateChanged",         OnWarStateChanged)
	Register("GameplaySetActivePlayer", OnActivePlayerChanged)
	Register("LoadScreenClose",         OnLoadScreenClose)

	QueueRefresh(false)
end

Initialize()