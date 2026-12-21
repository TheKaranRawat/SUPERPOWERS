-- CivRelations.lua
-- Compact "Global Relations" graph (political / economic / attitude), embedded in the leader screen.
-- Logic adapted from Info Addict's InfoAddictCivRelations by robk, rewritten to be
-- self-contained and cheap to run.
--
-- Always on: shown whenever the leader screen opens (same events the stats panel uses),
-- hidden when it closes. It slides/fades in and out together with the leader stats panel
-- (same durations and easing as LeaderStatsPanel.lua), including the shortened slide-out
-- when the leader screen is closed (LeaderStatsClose).
-- Layout (icon size, radius, panel size, position) is baked into the XML by build_civrelations_xml.py.
--
-- UI ONLY: read-only. No Network.*, no gameplay writes, nothing runs while the panel is hidden.

include("IconSupport");
include("FLuaVector");

local L = Locale.ConvertTextKey;
local MAX_CIV    = GameDefines.MAX_MAJOR_CIVS - 1;
local ICON_COUNT = 22;      -- icon slots drawn in CivRelations.xml
local MAX_LINES  = 5;       -- parallel connectors per icon pair in the XML
local PAD, ICONPAD = "[NEWLINE]   ", "  ";

-------------------------------------------------------------------------------
-- CONFIG
-------------------------------------------------------------------------------
-- Slide / fade: keep these identical to CONFIG in LeaderStatsPanel.lua so both panels move together
local ANIMATIONS_ENABLED       = true;    -- false = instant show/hide
local SLIDE_DURATION           = 0.65;    -- seconds
local SLIDE_DISTANCE           = 100;     -- px the panel travels while sliding
local SLIDE_FROM               = "LEFT";  -- "LEFT", "RIGHT" or "UP" (a top-anchored panel; DOWN is not useful here)
local FADE_DURATION            = 1.0;     -- seconds
local CLOSE_SPEED_MULTIPLIER   = 1.0;     -- closing speed relative to opening
-- The stats panel restarts its slide on every leader message (including returning from Trade/Discuss).
-- Keep this true so the two panels stay in sync; false = only slide in when the screen first opens.
local RESTART_ON_EVERY_MESSAGE = true;

local START_VIEW       = "political";   -- "political" | "economic" | "attitude"
local MARGIN_LEFT      = 15;   -- px from the left edge of the screen
local MARGIN_TOP       = 15;   -- px from the top edge of the screen

-- Icon size is whatever the XML was generated with (24 / 32 / 45 / 48 / 64).
local ICON_SIZE = 32;
do
	local ok, w = pcall(function() return Controls["IARelIcon-0"]:GetSizeX(); end);
	if ok and w and w > 0 then ICON_SIZE = w; end
end
-- Screen margins (L,T anchor: offsets are measured inward from the screen edges)
pcall(function() Controls.RelationsPanel:SetOffsetVal(MARGIN_LEFT, MARGIN_TOP); end);

-------------------------------------------------------------------------------
-- Colours / categories
-------------------------------------------------------------------------------
local function Col(r, g, b)
	return {
		v = Vector4(r, g, b, 1),
		t = string.format("[COLOR:%d:%d:%d:255]", math.floor(r*255 + .5), math.floor(g*255 + .5), math.floor(b*255 + .5)),
	};
end

local red, green, white, orange = Col(.8, .2, .2), Col(0, .8, .2), Col(1, 1, 1), Col(1, .65, 0);
local steel, violet, gold, purple = Col(.27, .51, .71), Col(.93, .51, .93), Col(.93, .91, .67), Col(.63, .13, .94);

-- ctl = prefix of the XML control IDs (<ctl>KeyBar / <ctl>KeyButton)
local KEYS = {
	{ id="war",        ctl="War",        col=red,    label="TXT_KEY_CIVREL_KEY_WAR" },
	{ id="defensive",  ctl="Defensive",  col=white,  label="TXT_KEY_CIVREL_KEY_DEFENSIVE_PACT" },
	{ id="dof",        ctl="DoF",        col=green,  label="TXT_KEY_CIVREL_KEY_DECLARATION_OF_FRIENDSHIP" },
	{ id="borders",    ctl="Borders",    col=steel,  label="TXT_KEY_CIVREL_KEY_OPEN_BORDERS" },
	{ id="denounce",   ctl="Denounce",   col=orange, label="TXT_KEY_CIVREL_KEY_DENOUNCEMENT" },
	{ id="research",   ctl="Research",   col=violet, label="TXT_KEY_CIVREL_KEY_RESEARCH_AGREEMENT" },
	{ id="gpt",        ctl="GPT",        col=gold,   label="TXT_KEY_CIVREL_KEY_GPT" },
	{ id="resource",   ctl="Resource",   col=green,  label="TXT_KEY_CIVREL_KEY_RESOURCE" },
	{ id="traderoute", ctl="TradeRoute", col=steel,  label="TXT_KEY_CIVREL_KEY_TRADEROUTE" },
	{ id="hostile",    ctl="Hostile",    col=red,    label="TXT_KEY_CIVREL_KEY_HOSTILE" },
	{ id="guarded",    ctl="Guarded",    col=orange, label="TXT_KEY_CIVREL_KEY_GUARDED" },
	{ id="afraid",     ctl="Afraid",     col=steel,  label="TXT_KEY_CIVREL_KEY_AFRAID" },
	{ id="friendly",   ctl="Friendly",   col=green,  label="TXT_KEY_CIVREL_KEY_FRIENDLY" },
	{ id="neutral",    ctl="Neutral",    col=white,  label="TXT_KEY_CIVREL_KEY_NEUTRAL" },
};

local K = {};
for i, k in ipairs(KEYS) do
	k.text = k.col.t;                       -- tooltip header colour
	K[k.id] = k;
	Controls[k.ctl .. "KeyBar"]:SetColor(k.col.v);
	Controls[k.ctl .. "KeyButton"]:SetVoid1(i);
end

-- Tooltip-only categories for the economic view
local TIP_EXPORT   = { id="export",   text=purple.t,  label="TXT_KEY_CIVREL_TIP_EXPORTS",    sort=true };
local TIP_IMPORT   = { id="import",   text=orange.t,  label="TXT_KEY_CIVREL_TIP_IMPORTS",    sort=true };
local TIP_ROUTE    = { id="route",    text=steel.t,   label="TXT_KEY_CIVREL_TIP_TRADEROUTES", sort=true };
local TIP_RESEARCH = { id="research", text=violet.t,  label="TXT_KEY_CIVREL_TIP_RESEARCH" };

-- Which keys (legend entries) belong to which view. Key selection only applies within its own view.
local VIEWS = {
	political = { ctl="Political", keys={ K.war, K.defensive, K.dof, K.borders, K.denounce } },
	economic  = { ctl="Economic",  keys={ K.gpt, K.resource, K.traderoute, K.research } },
	attitude  = { ctl="Attitude",  keys={ K.hostile, K.guarded, K.afraid, K.friendly, K.neutral } },
};
local ECON_ORDER = { TIP_EXPORT, TIP_IMPORT, TIP_ROUTE, TIP_RESEARCH };

-------------------------------------------------------------------------------
-- State
-------------------------------------------------------------------------------
local view = START_VIEW;
local g_embedded = false   -- true while shown inside SimpleDiploTrade
local civSel, keySel = {}, {};          -- user selections (pid -> bool, key id -> bool)
local anyCiv, anyKey = false, false;    -- cached once per Draw()
local iconPos = nil;                    -- pid -> icon slot (computed once, stable)
local met, isCiv, civs, names = {}, {}, {}, {};   -- met majors / met+alive set / met+alive list / short names
local connCount, shown = {}, {};        -- connectors used per pair / controls to hide on next draw
local tips, seenTip = {}, {};

-------------------------------------------------------------------------------
-- Data gathering (once per refresh)
-------------------------------------------------------------------------------
local function InitIconPositions()
	local list = {};
	for pid = 0, MAX_CIV do
		local p = Players[pid];
		if not p:IsMinorCiv() and p:IsEverAlive() then list[#list + 1] = pid; end
	end
	iconPos = {};
	if #list == 0 then return; end
	local step, pos = ICON_COUNT / #list, 0;
	for _, pid in ipairs(list) do
		iconPos[pid] = math.floor(pos + .5);
		pos = pos + step;
	end
end

local function Gather()
	local team = Game.GetActiveTeam();
	met, isCiv, civs, names = {}, {}, {}, {};
	for pid = 0, MAX_CIV do
		local p = Players[pid];
		if not p:IsMinorCiv() and p:IsEverAlive() and Teams[p:GetTeam()]:IsHasMet(team) then
			met[pid] = true;
			names[pid] = L(GameInfo.Civilizations[p:GetCivilizationType()].ShortDescription);
			if p:IsAlive() then
				isCiv[pid] = true;
				civs[#civs + 1] = pid;
			end
		end
	end
end

local function UpdateIcons()
	for pid, pos in pairs(iconPos) do
		local btn = Controls["IARelIconButton-" .. pos];
		if met[pid] then
			local alive = Players[pid]:IsAlive();
			local icon = Controls["IARelIcon-" .. pos];
			btn:SetHide(false);
			btn:SetToolTipString("");
			btn:SetVoid1(alive and pid or -1);
			icon:SetHide(false);
			SimpleCivIconHookup(pid, ICON_SIZE, icon);
			icon:SetAlpha(alive and 1 or .2);
			Controls["IARelIconFrame-" .. pos]:SetHide(not (alive and civSel[pid]));
		else
			btn:SetHide(true);
		end
	end
end

-------------------------------------------------------------------------------
-- Drawing helpers
-------------------------------------------------------------------------------
local function PairSel(a, b) return (not anyCiv) or civSel[a] or civSel[b]; end
local function KeyOn(k)      return (not anyKey) or keySel[k.id]; end

local function ResetDrawing()
	for i = 1, #shown do shown[i]:SetHide(true); end   -- only touch what was actually shown
	shown, connCount, tips, seenTip = {}, {}, {}, {};
end

local function Connect(a, b, col)
	if not PairSel(a, b) then return; end
	local i, j = iconPos[a], iconPos[b];
	if i > j then i, j = j, i; end
	local id = "iac" .. i .. "-" .. j;
	local n = connCount[id] or 0;
	if n >= MAX_LINES then return; end
	connCount[id] = n + 1;
	local line = Controls[id .. "." .. n];
	line:SetHide(false);
	line:SetColor(col.v);
	shown[#shown + 1] = line;
end

local function AddTip(entry, pid, text, turns)
	local key = entry.id .. ":" .. pid .. ":" .. text;
	if seenTip[key] then return; end
	seenTip[key] = true;
	local t = tips[pid];
	if not t then t = {}; tips[pid] = t; end
	local list = t[entry];
	if not list then list = {}; t[entry] = list; end
	list[#list + 1] = { s = text, n = turns or 0 };
end

local function ByTurnsThenText(x, y)
	if x.n ~= y.n then return x.n < y.n; end
	return x.s < y.s;
end

local function ApplyTips(order)
	for _, pid in ipairs(civs) do
		local p = Players[pid];
		local out = { "[COLOR_POSITIVE_TEXT]" .. p:GetName() .. " " .. L("TXT_KEY_CIVREL_OF_THE") .. " "
		              .. L(GameInfo.Civilizations[p:GetCivilizationType()].Description) .. "[ENDCOLOR]" };
		local t = tips[pid];
		if t then
			for _, e in ipairs(order) do
				local list = t[e];
				if list then
					if e.sort then table.sort(list, ByTurnsThenText); end
					local s = {};
					for i = 1, #list do s[i] = list[i].s; end
					out[#out + 1] = "[NEWLINE]" .. e.text .. L(e.label) .. ":[ENDCOLOR] " .. table.concat(s);
				end
			end
		end
		Controls["IARelIconButton-" .. iconPos[pid]]:SetToolTipString(table.concat(out));
	end
end

-- Connector (if the key is on) + tooltip lines for a relation between a and b.
-- aHas / bHas = the relation exists in the a->b / b->a direction.
local function Link(k, a, b, aHas, bHas)
	if not (aHas or bHas) then return; end
	Connect(a, b, k.col);
	if PairSel(a, b) then
		if aHas then AddTip(k, a, PAD .. names[b]); end
		if bHas then AddTip(k, b, PAD .. names[a]); end
	end
end

-------------------------------------------------------------------------------
-- Views
-------------------------------------------------------------------------------
local function Political()
	for x = 1, #civs do
		local a = civs[x];
		local pa = Players[a];
		local ta = pa:GetTeam();
		local teamA = Teams[ta];
		for y = x + 1, #civs do
			local b = civs[y];
			local pb = Players[b];
			local tb = pb:GetTeam();
			if teamA:IsAtWar(tb) and KeyOn(K.war) then
				Link(K.war, a, b, true, true);
			else
				if KeyOn(K.defensive) then
					local d = teamA:IsDefensivePact(tb);
					Link(K.defensive, a, b, d, d);
				end
				if KeyOn(K.dof) then
					local d = pa:IsDoF(b);
					Link(K.dof, a, b, d, d);
				end
				if KeyOn(K.borders) then
					Link(K.borders, a, b, teamA:IsAllowsOpenBordersToTeam(tb), Teams[tb]:IsAllowsOpenBordersToTeam(ta));
				end
				if KeyOn(K.denounce) then
					Link(K.denounce, a, b, pa:IsDenouncedPlayer(b), pb:IsDenouncedPlayer(a));
				end
			end
		end
	end
	ApplyTips(VIEWS.political.keys);
end

local function Economic()
	-- The deal scan borrows the shared scratch deal. Never touch it while the trade screen is using it.
	local trade = ContextPtr:LookUpControl("/LeaderHeadRoot/DiploTrade");
	if g_embedded or (trade and not trade:IsHidden()) then
		ApplyTips(ECON_ORDER);
		return;
	end

	local turn = Game.GetGameTurn();
	local once = {};
	local function Once(tag, k, a, b)
		local key = tag .. ":" .. math.min(a, b) .. "-" .. math.max(a, b);
		if not once[key] then
			once[key] = true;
			Connect(a, b, k.col);
		end
	end

	-- Current deals. Each deal is listed under both civs, so only handle it from the lower pid.
	for _, pid in ipairs(civs) do
		for i = 0, UI.GetNumCurrentDeals(pid) - 1 do
			UI.LoadCurrentDeal(pid, i);
			local deal = UI.GetScratchDeal();
			local f, t = deal:GetFromPlayer(), deal:GetToPlayer();
			if f == pid or t == pid then
				local other = (f == pid) and t or f;
				if other > pid and isCiv[other] then
					deal:ResetIterator();
					local itemType, duration, finalTurn, data1, data2, data3, flag1, giver = deal:GetNextItem();
					while itemType do
						local from, to = other, pid;
						if giver == pid then from, to = pid, other; end
						local left = finalTurn - turn;
						local sel = PairSel(from, to);

						if itemType == TradeableItems.TRADE_ITEM_GOLD_PER_TURN then
							if KeyOn(K.gpt) then
								if sel then
									AddTip(TIP_EXPORT, from, PAD .. "[ICON_GOLD]" .. ICONPAD .. data1 .. " " .. L("TXT_KEY_CIVREL_TIP_GPT_TO") .. " " .. names[to] .. " (" .. left .. ")", left);
									AddTip(TIP_IMPORT, to,   PAD .. "[ICON_GOLD]" .. ICONPAD .. data1 .. " " .. L("TXT_KEY_CIVREL_TIP_GPT_FROM") .. " " .. names[from] .. " (" .. left .. ")", left);
								end
								Once("gpt", K.gpt, from, to);
							end

						elseif itemType == TradeableItems.TRADE_ITEM_RESEARCH_AGREEMENT then
							if KeyOn(K.research) then
								if sel then
									AddTip(TIP_RESEARCH, from, PAD .. "[ICON_RESEARCH]" .. ICONPAD .. " " .. names[to] .. " (" .. left .. ")", left);
								end
								Once("research", K.research, from, to);
							end

						elseif itemType == TradeableItems.TRADE_ITEM_RESOURCES then
							if KeyOn(K.resource) then
								local res = GameInfo.Resources[data1];
								if sel then
									local amount = (res.ResourceUsage == 1) and (data2 .. " ") or "";
									local head = PAD .. res.IconString .. ICONPAD .. amount .. L(res.Description) .. " ";
									AddTip(TIP_EXPORT, from, head .. L("TXT_KEY_CIVREL_TIP_TO") .. " " .. names[to] .. " (" .. left .. ")", left);
									AddTip(TIP_IMPORT, to,   head .. L("TXT_KEY_CIVREL_TIP_FROM") .. " " .. names[from] .. " (" .. left .. ")", left);
								end
								Once("resource", K.resource, from, to);
							end
						end

						itemType, duration, finalTurn, data1, data2, data3, flag1, giver = deal:GetNextItem();
					end
				end
			end
		end
	end

	-- Established trade routes
	if KeyOn(K.traderoute) then
		for _, pid in ipairs(civs) do
			local routes = Players[pid]:GetTradeRoutes();
			for i = 1, #routes do
				local r = routes[i];
				local to = r.ToID;
				if to ~= pid and met[to] then
					if PairSel(pid, to) then
						local gpt, sci = math.floor(r.FromGPT / 100), math.floor(r.FromScience / 100);
						local s = PAD .. "[ICON_TURNS_REMAINING]" .. ICONPAD .. names[to] .. "," .. ICONPAD;
						if gpt > 0 then s = s .. gpt .. "[ICON_GOLD]"; end
						if gpt > 0 and sci > 0 then s = s .. "," .. ICONPAD; end
						if sci > 0 then s = s .. sci .. "[ICON_RESEARCH]"; end
						AddTip(TIP_ROUTE, pid, s .. ICONPAD .. "(" .. r.TurnsLeft .. ")", r.TurnsLeft);
					end
					Once("route", K.traderoute, pid, to);
				end
			end
		end
	end

	ApplyTips(ECON_ORDER);
end

local APPROACH = {
	[MajorCivApproachTypes.MAJOR_CIV_APPROACH_HOSTILE]  = K.hostile,
	[MajorCivApproachTypes.MAJOR_CIV_APPROACH_WAR]      = K.hostile,
	[MajorCivApproachTypes.MAJOR_CIV_APPROACH_GUARDED]  = K.guarded,
	[MajorCivApproachTypes.MAJOR_CIV_APPROACH_AFRAID]   = K.afraid,
	[MajorCivApproachTypes.MAJOR_CIV_APPROACH_FRIENDLY] = K.friendly,
	[MajorCivApproachTypes.MAJOR_CIV_APPROACH_NEUTRAL]  = K.neutral,
};

local function Attitude()
	local active = Game.GetActivePlayer();
	for _, a in ipairs(civs) do
		if a ~= active then
			local teamA = Teams[Players[a]:GetTeam()];
			for _, b in ipairs(civs) do
				if b ~= a then
					local pb = Players[b];
					local k = APPROACH[pb:GetApproachTowardsUsGuess(a)];
					if teamA:IsAtWar(pb:GetTeam()) and KeyOn(K.hostile) then k = K.hostile; end
					if k and KeyOn(k) then
						Connect(a, b, k.col);
						if PairSel(a, b) then AddTip(k, a, PAD .. names[b]); end
					end
				end
			end
		end
	end
	ApplyTips(VIEWS.attitude.keys);
end

local VIEW_FUNC = { political = Political, economic = Economic, attitude = Attitude };

-------------------------------------------------------------------------------
-- Draw / refresh
-------------------------------------------------------------------------------
local function Draw()
	ResetDrawing();

	anyCiv, anyKey = false, false;
	for _, v in pairs(civSel) do if v then anyCiv = true; break; end end
	local keys = VIEWS[view].keys;
	for _, k in ipairs(keys) do if keySel[k.id] then anyKey = true; break; end end

	for _, k in ipairs(keys) do
		Controls[k.ctl .. "KeyBar"]:SetHide(not KeyOn(k));
	end
	Controls.SelectionResetButton:SetHide(not (anyCiv or anyKey));

	VIEW_FUNC[view]();
end

local function Refresh()
	if not iconPos then InitIconPositions(); end
	Gather();
	UpdateIcons();
	Draw();
end

-------------------------------------------------------------------------------
-- Input
-------------------------------------------------------------------------------
-- (no close button / Esc handling: the panel follows the leader screen)

local function OnCiv(pid)
	if pid < 0 then return; end
	civSel[pid] = not civSel[pid];
	Controls["IARelIconFrame-" .. iconPos[pid]]:SetHide(not civSel[pid]);
	Draw();
end
for pos = 0, ICON_COUNT - 1 do
	Controls["IARelIconButton-" .. pos]:RegisterCallback(Mouse.eLClick, OnCiv);
end

local function OnKey(i)
	local id = KEYS[i].id;
	keySel[id] = not keySel[id];
	Draw();
end
for _, k in ipairs(KEYS) do
	Controls[k.ctl .. "KeyButton"]:RegisterCallback(Mouse.eLClick, OnKey);
end

Controls.SelectionResetButton:RegisterCallback(Mouse.eLClick, function()
	civSel, keySel = {}, {};
	for _, pos in pairs(iconPos) do Controls["IARelIconFrame-" .. pos]:SetHide(true); end
	Draw();
end);

local function HighlightView(v)
	for id, def in pairs(VIEWS) do
		Controls[def.ctl .. "SelectHighlight"]:SetHide(id ~= v);
		Controls[def.ctl .. "Key"]:SetHide(id ~= v);
	end
end

for id, def in pairs(VIEWS) do
	Controls[def.ctl .. "Button"]:RegisterCallback(Mouse.eLClick, function()
		view = id;
		HighlightView(id);
		Draw();
	end);
end
HighlightView(view);

-------------------------------------------------------------------------------
-- Show / hide / slide. Follows the leader screen; nothing is computed while hidden.
-- Same slide + fade model as LeaderStatsPanel.lua (smoothstep easing, same durations),
-- so the two panels move together. The XML's FadeInAnim / FadeOutAnim wrappers are no longer
-- used; they are parked in their "fully visible" state below.
-------------------------------------------------------------------------------
local g_up        = false   -- the leader screen is up (data refreshes only while true)
local g_open      = false   -- target state of the animation
local g_animating = false   -- OnUpdate does work only while true
local g_slideP    = 0       -- slide progress, 0 (away) .. 1 (in place)
local g_fadeP     = 0       -- fade progress,  0 (invisible) .. 1 (opaque)
local g_closeSpeed = 1      -- effective closing speed (set per close)
local g_alphaOK   = true    -- flips to false if the panel doesn't support SetAlpha

local SLIDE_VECTORS = {
	LEFT  = { -1,  0 },
	RIGHT = {  1,  0 },
	UP    = {  0, -1 },     -- the panel is top-anchored, so a smaller y is higher up the screen
	DOWN  = {  0,  1 },
};
local g_slideDX, g_slideDY = unpack(SLIDE_VECTORS[string.upper(SLIDE_FROM)] or SLIDE_VECTORS.LEFT);

-- Park the old wrapper animations in the "visible" state (alpha 1 x alpha 1)
pcall(function()
	Controls.FadeInAnim:Stop();
	Controls.FadeInAnim:SetToEnd();
	Controls.FadeOutAnim:Stop();
	Controls.FadeOutAnim:SetToBeginning();
end);

local function Smooth(t)            -- smoothstep easing
	return t * t * (3 - 2 * t);
end

local function Step(p, dt, duration, dir)
	if duration <= 0 then
		return (dir > 0) and 1 or 0;
	end
	p = p + dir * dt / duration;
	if p < 0 then return 0; end
	if p > 1 then return 1; end
	return p;
end

local function ApplyVisual()
	local s = 1 - Smooth(g_slideP);
	local x = MARGIN_LEFT + g_slideDX * s * SLIDE_DISTANCE;
	local y = MARGIN_TOP  + g_slideDY * s * SLIDE_DISTANCE;
	pcall(function() Controls.RelationsPanel:SetOffsetVal(x, y); end);
	if g_alphaOK then
		local a = Smooth(g_fadeP);
		g_alphaOK = pcall(function() Controls.RelationsPanel:SetAlpha(a); end);
	end
end

local function StopAnimating()
	g_animating = false;
	ContextPtr:ClearUpdate();       -- this context is ours alone, so the update slot is free
end

local function OnUpdate(fDTime)
	if not g_animating then return; end

	local dt = fDTime or 0.016;
	if dt > 0.1 then dt = 0.1; end  -- avoid jumps after a hitch / load

	local dir, speed = 1, 1;
	if not g_open then
		dir = -1;
		speed = g_closeSpeed;
	end

	g_slideP = Step(g_slideP, dt * speed, SLIDE_DURATION, dir);
	g_fadeP  = Step(g_fadeP,  dt * speed, FADE_DURATION,  dir);

	-- Decide completion BEFORE touching any control, so state always settles
	local target = g_open and 1 or 0;
	local done = (g_slideP == target and g_fadeP == target);

	ApplyVisual();

	if done then
		StopAnimating();
		if not g_open then
			pcall(function() Controls.RelationsPanel:SetHide(true); end);
		end
	end
end

local function StartAnimating()
	g_animating = true;
	ContextPtr:SetUpdate(OnUpdate);
end

local function OpenPanel()
	g_open = true;
	Controls.RelationsPanel:SetHide(false);
	if ANIMATIONS_ENABLED then
		StartAnimating();
	else
		StopAnimating();
		g_slideP, g_fadeP = 1, 1;
		ApplyVisual();
	end
end

-- budgetSeconds (optional): the leader screen's fade-out length. If our close would take longer
-- than that, speed it up so the slide-out finishes before the screen disappears (same rule as the stats panel).
local function ClosePanel(budgetSeconds)
	g_open = false;

	local speed   = math.max(CLOSE_SPEED_MULTIPLIER, 0.01);
	local longest = math.max(SLIDE_DURATION, FADE_DURATION);
	if budgetSeconds and budgetSeconds > 0 and longest / speed > budgetSeconds then
		speed = longest / budgetSeconds;
	end
	g_closeSpeed = speed;

	if ANIMATIONS_ENABLED and not Controls.RelationsPanel:IsHidden() then
		StartAnimating();
	else
		StopAnimating();
		g_slideP, g_fadeP = 0, 0;
		ApplyVisual();
		Controls.RelationsPanel:SetHide(true);
	end
end

-- Leader screen gone, or left abruptly (war, turn change...): snap everything away.
local function HidePanel()
	g_up, g_open = false, false;
	StopAnimating();
	g_slideP, g_fadeP = 0, 0;
	ApplyVisual();
	Controls.RelationsPanel:SetHide(true);
	ContextPtr:SetHide(true);
end

-- Messages that mean "the root diplomacy screen" (same test LeaderHeadRoot uses).
local ROOT_STATE = {
	[DiploUIStateTypes.DIPLO_UI_STATE_DEFAULT_ROOT]            = true,
	[DiploUIStateTypes.DIPLO_UI_STATE_WAR_DECLARED_BY_HUMAN]   = true,
	[DiploUIStateTypes.DIPLO_UI_STATE_PEACE_MADE_BY_HUMAN]     = true,
};

-- Fires for every leader message (opening the screen, returning from Trade/Discuss, ...).
Events.AILeaderMessage.Add(function(iPlayer, iDiploUIState)
	g_embedded = false;
	MARGIN_LEFT, MARGIN_TOP = 15, 15;
	local fresh = not g_up;
	g_up = true;
	if ContextPtr:IsHidden() then ContextPtr:SetHide(false); end
	-- The economic view borrows the shared scratch deal, which holds the live offer while the AI is
	-- proposing / the trade screen is opening. Only rescan it from the root screen.
	if view ~= "economic" or ROOT_STATE[iDiploUIState] then
		Refresh();
	end
	-- Start a fresh slide-in from zero, exactly like LeaderStatsPanel does on every message.
	-- (Also covers a new message arriving while we were sliding out: the close is simply undone.)
	if RESTART_ON_EVERY_MESSAGE or fresh then
		g_slideP, g_fadeP = 0, 0;
		ApplyVisual();
	end
	OpenPanel();
end);

-- LeaderHeadRoot starts its fade-out and tells us how long it lasts.
LuaEvents.LeaderStatsClose.Add(function(seconds)
	if not g_up or not g_open then return; end
	ClosePanel(tonumber(seconds));
end);

-- Leader screen gone (fired by LeaderHeadRoot's show/hide handler) or left abruptly (war, turn change...).
LuaEvents.CivRelationsHide.Add(HidePanel);
Events.LeavingLeaderViewMode.Add(HidePanel);

local function OnWorldChanged()
	if g_up then Refresh(); end
end
Events.ActivePlayerTurnStart.Add(OnWorldChanged);
Events.TeamMet.Add(OnWorldChanged);

-- Hotseat: never leave one player's view (or selections) open for the next player.
Events.GameplaySetActivePlayer.Add(function()
	civSel, keySel = {}, {};
	HidePanel();
end);

-- Shown by SimpleDiploTrade (no AI leader message ever fires for a human-to-human trade)
LuaEvents.CivRelationsShowEmbedded.Add(function()
	g_embedded = true;
	MARGIN_LEFT, MARGIN_TOP = 15, 15;        -- the host XML decides where the panel goes
	g_up = true;
	if ContextPtr:IsHidden() then ContextPtr:SetHide(false); end
	Refresh();
	g_slideP, g_fadeP = 1, 1;              -- instant, like the stats panel
	ApplyVisual();
	OpenPanel();
end);
-- Start hidden and parked at the slide-start position; the first leader message shows us.
ApplyVisual();
Controls.RelationsPanel:SetHide(true);
ContextPtr:SetHide(true);