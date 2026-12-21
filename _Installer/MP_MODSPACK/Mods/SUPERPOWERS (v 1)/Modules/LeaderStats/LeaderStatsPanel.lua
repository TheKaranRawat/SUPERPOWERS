include("IconSupport")

--------------------------------------------------------------------------------
-- CONFIGURATION  (all times in seconds, distance in pixels)
--------------------------------------------------------------------------------
local CONFIG = {
    AnimationsEnabled    = true,    -- false = instant show/hide, no update loop at all
    SlideDuration        = 0.65,    -- how long the slide takes
    SlideDistance        = 100,     -- how far (px) the panel travels while sliding
    SlideFrom            = "LEFT",  -- "LEFT", "RIGHT", "UP" or "DOWN"
    MarginLeft           = 15,      -- px from the left edge of the screen   (nil = use the XML Offset)
    MarginBottom         = 15,      -- px from the bottom edge of the screen (nil = use the XML Offset)
    FadeDuration         = 1.0,     -- how long the fade takes
    CloseSpeedMultiplier = 1.0,     -- closing speed relative to opening (2.0 = twice as fast)
    DebugLog             = false,   -- print events to Lua.log
    ShowHumanStats       = true,   -- true = show other humans' private numbers instead of "?" (testing only; reveals info in MP/hotseat)
}

--------------------------------------------------------------------------------
-- STATE (UI-only: nothing here touches game state, so it can't desync MP)
--------------------------------------------------------------------------------
local g_iPlayer      = -1      -- player currently displayed (-1 = none)
local g_iIconPlayer  = -1      -- player the civ icon/title were last built for
local g_bOpen        = false   -- target state of the animation
local g_bAnimating   = false   -- OnUpdate does work only while true
local g_slideP       = 0       -- slide progress, 0 (away) .. 1 (in place)
local g_fadeP        = 0       -- fade progress,  0 (invisible) .. 1 (opaque)
local g_closeSpeed   = 1       -- effective closing speed (set per close)
local g_textCache    = {}      -- last text written per control, avoids redundant SetText
local g_alphaOK      = true    -- flips to false if the Panel doesn't support SetAlpha

-- Cache control lookups once
local C = {
    Panel = Controls.Panel,   Title = Controls.Title,     Rank = Controls.Rank,
    CivIcon = Controls.CivIcon, CivIconBG = Controls.CivIconBG, CivIconShadow = Controls.CivIconShadow,
    Land = Controls.Land,     Naval = Controls.Naval,     Air = Controls.Air,  -- Air is optional
    Supply = Controls.Supply, Power = Controls.Power,
    Gold = Controls.Gold,     Sci = Controls.Sci,         Prod = Controls.Prod, Pop = Controls.Pop,
    Wonders = Controls.Wonders, Cities = Controls.Cities,
    Culture = Controls.Culture, Happy = Controls.Happy,
}

-- Controls that show private numbers (all become "?" when intel is hidden)
local PRIVATE = { C.Land, C.Naval, C.Supply, C.Power, C.Gold, C.Sci, C.Prod, C.Pop, C.Culture, C.Happy }
if C.Air then PRIVATE[#PRIVATE + 1] = C.Air end

-- Resting position comes from the XML so layout stays editable there
local g_baseX, g_baseY = 40, 160
do
    local ok, x, y = pcall(function() return C.Panel:GetOffsetVal() end)
    if ok and x and y then g_baseX, g_baseY = x, y end
end
if CONFIG.MarginLeft   then g_baseX = CONFIG.MarginLeft   end
if CONFIG.MarginBottom then g_baseY = CONFIG.MarginBottom end
local g_origBaseX, g_origBaseY = g_baseX, g_baseY   -- LeaderHeadRoot layout, restored on every normal open
local g_bReveal = false   -- set per-open by SimpleDiploTrade: show other humans' private numbers

local SLIDE_VECTORS = {
    LEFT  = { -1,  0 },
    RIGHT = {  1,  0 },
    UP    = {  0, -1 },
    DOWN  = {  0,  1 },
}
local g_slideDX, g_slideDY = unpack(SLIDE_VECTORS[string.upper(CONFIG.SlideFrom)] or SLIDE_VECTORS.LEFT)

-- Not every game version exposes GetNumUnitsToSupply; detect once.
local g_hasToSupply = false
do
    local ok, fn = pcall(function() return Players[0].GetNumUnitsToSupply end)
    g_hasToSupply = ok and fn ~= nil
end

--------------------------------------------------------------------------------
-- HELPERS
--------------------------------------------------------------------------------
local function Log(msg)
    if CONFIG.DebugLog then print("[LeaderStatsPanel] " .. msg) end
end

-- Run a UI call safely: a failing call is logged once and can never break the animation.
local g_logged = {}
local function Try(label, fn)
    local ok, err = pcall(fn)
    if not ok and not g_logged[label] then
        g_logged[label] = true
        print("[LeaderStatsPanel] " .. label .. " failed: " .. tostring(err))
    end
    return ok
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

local function FormatPopulationTotal(total)
    if total >= 1000000 then
        return string.format("%.2fM", total / 1000000)
    elseif total >= 1000 then
        return string.format("%dK", math.floor(total / 1000))
    else
        return tostring(math.floor(total))
    end
end

local function GetScoreRank(iPlayer)
    local me = Players[iPlayer]
    if not me then return 1 end
    local myScore = me:GetScore()
    local rank = 1
    for i = 0, GameDefines.MAX_MAJOR_CIVS - 1 do
        if i ~= iPlayer then
            local p = Players[i]
            if p and p:IsAlive() and not p:IsMinorCiv() and not p:IsBarbarian()
               and p:GetScore() > myScore then
                rank = rank + 1
            end
        end
    end
    return rank
end

-- Only write to a control when its text actually changed
local function SetText(control, text)
    text = tostring(text)
    if g_textCache[control] ~= text then
        g_textCache[control] = text
        control:SetText(text)
    end
end

-- Multiplayer / hotseat: never reveal another human's private numbers
-- (teammates are allowed to see each other).
local function IsInfoHidden(iPlayer, pl)
    if not pl:IsHuman() then return false end
    if CONFIG.ShowHumanStats or g_bReveal then return false end
    local active = Game.GetActivePlayer()
    if iPlayer == active then return false end
    if not (Game.IsNetworkMultiPlayer() or Game.IsHotSeat()) then return false end
    local me = Players[active]
    if me and me:GetTeam() == pl:GetTeam() then return false end
    return true
end

--------------------------------------------------------------------------------
-- ANIMATION
--------------------------------------------------------------------------------
local function Smooth(t)            -- smoothstep easing
    return t * t * (3 - 2 * t)
end

local function Step(p, dt, duration, dir)
    if duration <= 0 then
        return (dir > 0) and 1 or 0
    end
    p = p + dir * dt / duration
    if p < 0 then return 0 end
    if p > 1 then return 1 end
    return p
end

local function ApplyVisual()
    local s = 1 - Smooth(g_slideP)
    local dist = CONFIG.SlideDistance
    local x = g_baseX + g_slideDX * s * dist
    local y = g_baseY + g_slideDY * s * dist
    Try("SetOffsetVal", function() C.Panel:SetOffsetVal(x, y) end)
    if g_alphaOK then
        local a = Smooth(g_fadeP)
        g_alphaOK = Try("SetAlpha", function() C.Panel:SetAlpha(a) end)
    end
end

-- This script shares its context with LeaderHeadRoot, and a context has only one update
-- slot, so we never call ClearUpdate(). When idle, OnUpdate returns immediately.
local function StopAnimating()
    g_bAnimating = false
end

local function OnUpdate(fDTime)
    if not g_bAnimating then return end

    local dt = fDTime or 0.016
    if dt > 0.1 then dt = 0.1 end   -- avoid jumps after a hitch / load

    local dir, speed = 1, 1
    if not g_bOpen then
        dir = -1
        speed = g_closeSpeed
    end

    g_slideP = Step(g_slideP, dt * speed, CONFIG.SlideDuration, dir)
    g_fadeP  = Step(g_fadeP,  dt * speed, CONFIG.FadeDuration,  dir)

    -- Decide completion BEFORE touching any control, so state always settles
    local target = g_bOpen and 1 or 0
    local done = (g_slideP == target and g_fadeP == target)

    ApplyVisual()

    if done then
        Log("animation finished, open=" .. tostring(g_bOpen))
        StopAnimating()
        if not g_bOpen then
            Try("SetHide", function() C.Panel:SetHide(true) end)
        end
    end
end

local function StartAnimating()
    g_bAnimating = true
    ContextPtr:SetUpdate(OnUpdate)   -- harmless if already registered; self-heals stale state
end

local function OpenPanel()
    g_bOpen = true
    C.Panel:SetHide(false)
    if CONFIG.AnimationsEnabled then
        StartAnimating()
    else
        StopAnimating()
        g_slideP, g_fadeP = 1, 1
        ApplyVisual()
    end
end

-- budgetSeconds (optional): the host screen's fade-out length. If our close would take
-- longer than that, speed it up so the slide-out finishes before the screen disappears.
local function ClosePanel(budgetSeconds)
    g_bOpen = false

    local speed   = math.max(CONFIG.CloseSpeedMultiplier, 0.01)
    local longest = math.max(CONFIG.SlideDuration, CONFIG.FadeDuration)
    if budgetSeconds and budgetSeconds > 0 and longest / speed > budgetSeconds then
        speed = longest / budgetSeconds
    end
    g_closeSpeed = speed

    if CONFIG.AnimationsEnabled and not C.Panel:IsHidden() then
        StartAnimating()
    else
        StopAnimating()
        g_slideP, g_fadeP = 0, 0
        ApplyVisual()
        C.Panel:SetHide(true)
    end
end

--------------------------------------------------------------------------------
-- DATA REFRESH
--------------------------------------------------------------------------------
local function Refresh()
    if g_iPlayer < 0 then return end
    local pl = Players[g_iPlayer]
    if not pl or not pl:IsAlive() then return end

    local hidden = IsInfoHidden(g_iPlayer, pl)

    -- Header (rebuilt only when the displayed player changes)
    if g_iIconPlayer ~= g_iPlayer then
        g_iIconPlayer = g_iPlayer
        C.Title:SetText(Locale.ConvertTextKey(pl:GetCivilizationShortDescriptionKey()))
        CivIconHookup(g_iPlayer, 128, C.CivIcon, C.CivIconBG, C.CivIconShadow)
    end
    SetText(C.Rank, "#" .. GetScoreRank(g_iPlayer))

    -- Single pass over cities
    local prod, wonders, popTotal = 0, 0, 0
    local YIELD_PRODUCTION = YieldTypes.YIELD_PRODUCTION
    for city in pl:Cities() do
        wonders = wonders + city:GetNumWorldWonders()
        if not hidden then
            prod = prod + city:GetYieldRate(YIELD_PRODUCTION)
            popTotal = popTotal + (city:GetPopulation() ^ 2.8) * 1000
        end
    end

    -- Public info
    SetText(C.Wonders, wonders)
    SetText(C.Cities, pl:GetNumCities())

    if hidden then
        -- Skip the unit loop and all private lookups entirely
        for i = 1, #PRIVATE do SetText(PRIVATE[i], "?") end
        return
    end

    -- Military (land, sea and air; ranged-only units such as missiles count too)
    local DOMAIN_LAND, DOMAIN_SEA, DOMAIN_AIR = DomainTypes.DOMAIN_LAND, DomainTypes.DOMAIN_SEA, DomainTypes.DOMAIN_AIR
    local land, navy, air = 0, 0, 0
    for unit in pl:Units() do
        if unit:IsCombatUnit() or unit:GetBaseRangedCombatStrength() > 0 then
            local d = unit:GetDomainType()
            if d == DOMAIN_LAND then land = land + 1
            elseif d == DOMAIN_SEA then navy = navy + 1
            elseif d == DOMAIN_AIR then air = air + 1 end
        end
    end

    -- Supply: use units that actually cost supply (workers, scouts, etc. don't)
    local supplied = pl:GetNumUnitsSupplied()
    --local used     = g_hasToSupply and pl:GetNumUnitsToSupply() or (land + navy + air)
    local used     = pl:GetNumUnits()
    local landfull = land + navy


    SetText(C.Land,   landfull)
    SetText(C.Naval,  navy)
    if C.Air then SetText(C.Air, air) end
    SetText(C.Supply, used .. "/" .. supplied)
    SetText(C.Power,  FormatK(pl:GetMilitaryMight()))

    -- Economy
    --SetText(C.Gold, FormatK(pl:GetGold()) .. " (" .. FormatK(pl:CalculateGoldRate(), true) .. ")")
    SetText(C.Gold, FormatK(pl:GetGold()))
    SetText(C.Sci,  FormatK(pl:GetScience(), true))
    SetText(C.Prod, FormatK(prod))
    SetText(C.Pop,  FormatPopulationTotal(popTotal))

    -- Culture / happiness
    SetText(C.Culture, string.format("%+d", math.floor(pl:GetTotalJONSCulturePerTurn())))
    SetText(C.Happy,   pl:GetExcessHappiness())
end

--------------------------------------------------------------------------------
-- EVENTS
--------------------------------------------------------------------------------
-- bInstant (optional): show fully in place with no slide/fade, and sit at the very corner of the
--   LuaContext that holds us (offset 0,0), so the host XML decides where the panel goes.
--   Used by SimpleDiploTrade, where the slide animation left the panel parked off-screen.
-- bReveal (optional): show other humans' private numbers instead of "?".
-- Every normal call (no extra args) restores the original LeaderHeadRoot behaviour.
LuaEvents.LeaderStatsSetPlayer.Add(function(iPlayer, bInstant, bReveal)
    Log("SetPlayer " .. tostring(iPlayer) .. " instant=" .. tostring(bInstant) .. " reveal=" .. tostring(bReveal))
    g_iPlayer = iPlayer
    g_bReveal = bReveal and true or false
    if bInstant then
        g_baseX, g_baseY = 0, 0
        if CONFIG.DebugLog then
            pcall(function()
                local cw, ch = ContextPtr:GetSizeVal()
                Log("context size " .. tostring(cw) .. "x" .. tostring(ch))
            end)
        end
    else
        g_baseX, g_baseY = g_origBaseX, g_origBaseY
    end
    Refresh()
    -- Always start a fresh open from zero. Updates stop while the leader screen is hidden,
    -- so a previous fade/slide may have been frozen half-way; never trust old progress.
    if bInstant then
        g_slideP, g_fadeP = 1, 1
    else
        g_slideP, g_fadeP = 0, 0
    end
    ApplyVisual()
    OpenPanel()
end)

-- Fired by LeaderHeadRoot at the START of its fade-out, while the screen is still visible,
-- so this is where the slide-out can actually be seen.
LuaEvents.LeaderStatsClose.Add(function(fFadeOutSeconds)
    Log("LeaderStatsClose " .. tostring(fFadeOutSeconds))
    g_iPlayer = -1          -- stop refreshing; keep showing the last values while leaving
    ClosePanel(fFadeOutSeconds)
end)

LuaEvents.LeaderStatsHide.Add(function()
    Log("LeaderStatsHide")
    g_iPlayer = -1
    g_iIconPlayer = -1

    -- If the screen is already hidden, no updates will run: snap closed instead of animating
    local ctxHidden = false
    pcall(function() ctxHidden = ContextPtr:IsHidden() end)
    if ctxHidden then
        StopAnimating()
        g_bOpen = false
        g_slideP, g_fadeP = 0, 0
        ApplyVisual()
        C.Panel:SetHide(true)
    else
        ClosePanel()
    end
end)

-- No ContextPtr:SetShowHideHandler here on purpose: this context belongs to LeaderHeadRoot,
-- which has its own handler, and registering ours would replace it.

-- (The Global Relations graph is now its own always-on panel, driven by CivRelations.lua;
-- clicking this panel no longer opens anything.)

-- Initial state: invisible and parked at the slide-start position
ApplyVisual()
C.Panel:SetHide(true)