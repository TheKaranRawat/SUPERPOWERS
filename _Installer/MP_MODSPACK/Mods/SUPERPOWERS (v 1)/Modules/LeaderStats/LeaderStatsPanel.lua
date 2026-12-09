include("IconSupport")

--------------------------------------------------------------------------------
-- CONFIGURATION  (all times in seconds, distance in pixels)
--------------------------------------------------------------------------------
local CONFIG = {
    AnimationsEnabled    = true,    -- false = instant show/hide, no update loop at all
    SlideDuration        = 0.65,    -- how long the slide takes
    SlideDistance        = 100,     -- how far (px) the panel travels while sliding
    SlideFrom            = "LEFT",  -- "LEFT", "RIGHT", "UP" or "DOWN"
    FadeDuration         = 1.0,     -- how long the fade takes
    CloseSpeedMultiplier = 1.0,     -- closing speed relative to opening (2.0 = twice as fast)
    SupplyUsesAllUnits   = true,    -- true: "used" = every unit (GetNumUnits); false: GetNumUnitsToSupply if the game has it
    LandIncludesNavy     = true,    -- true: the Land counter shows land + naval units (original behaviour)
    DebugLog             = false,   -- print events to Lua.log
}

--------------------------------------------------------------------------------
-- CONTROLS (looked up once). Without the main panel there is nothing to drive,
-- so bail out quietly instead of erroring on every event.
--------------------------------------------------------------------------------
local C = {
    Panel = Controls.Panel,   Title = Controls.Title,     Rank = Controls.Rank,
    CivIcon = Controls.CivIcon, CivIconBG = Controls.CivIconBG, CivIconShadow = Controls.CivIconShadow,
    Land = Controls.Land,     Naval = Controls.Naval,     Air = Controls.Air,  -- Air is optional
    Supply = Controls.Supply, Power = Controls.Power,
    Gold = Controls.Gold,     Sci = Controls.Sci,         Prod = Controls.Prod, Pop = Controls.Pop,
    Wonders = Controls.Wonders, Cities = Controls.Cities,
    Culture = Controls.Culture, Happy = Controls.Happy,
}

if not C.Panel then
    print("[LeaderStatsPanel] Controls.Panel not found - script disabled")
    return
end

-- Controls that show private numbers (all become "?" when intel is hidden).
-- Built with a loop so a missing control can never leave holes in the array.
local PRIVATE = {}
for _, key in ipairs({ "Land", "Naval", "Air", "Supply", "Power", "Gold", "Sci", "Prod", "Pop", "Culture", "Happy" }) do
    if C[key] then PRIVATE[#PRIVATE + 1] = C[key] end
end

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
local g_rankCache    = {}      -- [iPlayer] = { turn = n, rank = r }  (score rank is per-turn data)

-- Resting position comes from the XML so layout stays editable there
local g_baseX, g_baseY = 40, 160
do
    local ok, x, y = pcall(function() return C.Panel:GetOffsetVal() end)
    if ok and type(x) == "number" and type(y) == "number" then g_baseX, g_baseY = x, y end
end

local SLIDE_VECTORS = {
    LEFT  = { -1,  0 },
    RIGHT = {  1,  0 },
    UP    = {  0, -1 },
    DOWN  = {  0,  1 },
}
local g_slideDX, g_slideDY = 0, 0
do
    local v = SLIDE_VECTORS[string.upper(tostring(CONFIG.SlideFrom))] or SLIDE_VECTORS.LEFT
    g_slideDX, g_slideDY = v[1], v[2]
end

--------------------------------------------------------------------------------
-- HELPERS
--------------------------------------------------------------------------------
local function Log(msg)
    if CONFIG.DebugLog then print("[LeaderStatsPanel] " .. msg) end
end

-- Run a call safely: a failing call is logged once per label and never breaks anything.
-- Varargs version so per-frame calls don't allocate a closure.
local g_logged = {}
local function TryCall(label, fn, ...)
    local ok, err = pcall(fn, ...)
    if not ok and not g_logged[label] then
        g_logged[label] = true
        print("[LeaderStatsPanel] " .. label .. " failed: " .. tostring(err))
    end
    return ok
end

local function Try(label, fn)
    return TryCall(label, fn)
end

-- Safe numeric getter: pl:Method(...) -> number, or nil if the method is missing,
-- errors, or returns something that isn't a real number (nil / NaN).
local function Num(obj, method, ...)
    if not obj then return nil end
    local ok, f = pcall(function() return obj[method] end)
    if not ok or type(f) ~= "function" then return nil end
    local ok2, v = pcall(f, obj, ...)
    if ok2 and type(v) == "number" and v == v then return v end
    return nil
end

local function FormatK(n, signed)
    n = tonumber(n) or 0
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
    total = tonumber(total) or 0
    if total >= 1000000 then
        return string.format("%.2fM", total / 1000000)
    elseif total >= 1000 then
        return string.format("%dK", math.floor(total / 1000))
    else
        return tostring(math.floor(total))
    end
end

-- Only write to a control when its text actually changed (and tolerate missing controls)
local function SetText(control, text)
    if not control then return end
    text = tostring(text)
    if g_textCache[control] ~= text then
        g_textCache[control] = text
        control:SetText(text)
    end
end

local function ShowK(control, v, signed)
    SetText(control, v and FormatK(v, signed) or "?")
end

local function GetScoreRank(iPlayer)
    local me = Players[iPlayer]
    if not me then return 1 end

    -- Score only changes at turn boundaries, so one calculation per player per turn is enough.
    local turn = Game.GetGameTurn()
    local cached = g_rankCache[iPlayer]
    if cached and cached.turn == turn then return cached.rank end

    local myScore = Num(me, "GetScore") or 0
    local maxMajor = (GameDefines and GameDefines.MAX_MAJOR_CIVS) or 22
    local rank = 1
    for i = 0, maxMajor - 1 do
        if i ~= iPlayer then
            local p = Players[i]
            if p and p:IsAlive() and not p:IsMinorCiv() and not p:IsBarbarian()
               and (Num(p, "GetScore") or 0) > myScore then
                rank = rank + 1
            end
        end
    end

    g_rankCache[iPlayer] = { turn = turn, rank = rank }
    return rank
end

-- Multiplayer / hotseat: never reveal another human's private numbers
-- (teammates are allowed to see each other). Fails SAFE: on any error, hide.
local function IsInfoHiddenUnsafe(iPlayer, pl)
    if not pl:IsHuman() then return false end
    local active = Game.GetActivePlayer()
    if iPlayer == active then return false end
    if not (Game.IsNetworkMultiPlayer() or Game.IsHotSeat()) then return false end
    local me = (active ~= nil and active >= 0) and Players[active] or nil
    if me and me:GetTeam() == pl:GetTeam() then return false end
    return true
end

local function IsInfoHidden(iPlayer, pl)
    local ok, result = pcall(IsInfoHiddenUnsafe, iPlayer, pl)
    if not ok then return true end
    return result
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
    TryCall("SetOffsetVal", C.Panel.SetOffsetVal, C.Panel, x, y)
    if g_alphaOK then
        g_alphaOK = TryCall("SetAlpha", C.Panel.SetAlpha, C.Panel, Smooth(g_fadeP))
    end
end

local function SetPanelHidden(hide)
    TryCall("SetHide", C.Panel.SetHide, C.Panel, hide)
end

-- This script shares its context with LeaderHeadRoot, and a context has only one update
-- slot, so we never call ClearUpdate(). When idle, OnUpdate returns immediately.
local function StopAnimating()
    g_bAnimating = false
end

local function OnUpdate(fDTime)
    if not g_bAnimating then return end

    local dt = tonumber(fDTime) or 0.016
    if dt < 0 then dt = 0 end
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
            SetPanelHidden(true)
        end
    end
end

local function StartAnimating()
    g_bAnimating = true
    TryCall("SetUpdate", ContextPtr.SetUpdate, ContextPtr, OnUpdate)   -- harmless if already registered; self-heals stale state
end

local function OpenPanel()
    g_bOpen = true
    SetPanelHidden(false)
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

    local speed   = math.max(tonumber(CONFIG.CloseSpeedMultiplier) or 1, 0.01)
    local longest = math.max(CONFIG.SlideDuration, CONFIG.FadeDuration)
    if type(budgetSeconds) == "number" and budgetSeconds > 0 and longest / speed > budgetSeconds then
        speed = longest / budgetSeconds
    end
    g_closeSpeed = speed

    local panelHidden = true            -- if we can't tell, snap closed (safe)
    pcall(function() panelHidden = C.Panel:IsHidden() end)

    if CONFIG.AnimationsEnabled and not panelHidden then
        StartAnimating()
    else
        StopAnimating()
        g_slideP, g_fadeP = 0, 0
        ApplyVisual()
        SetPanelHidden(true)
    end
end

--------------------------------------------------------------------------------
-- DATA GATHERING (each scan is pcall-wrapped by the caller)
--------------------------------------------------------------------------------
local function ScanCities(pl, wantPrivate)
    local prod, wonders, popTotal = 0, 0, 0
    local YIELD_PRODUCTION = YieldTypes.YIELD_PRODUCTION
    for city in pl:Cities() do
        wonders = wonders + (city:GetNumWorldWonders() or 0)
        if wantPrivate then
            prod = prod + (city:GetYieldRate(YIELD_PRODUCTION) or 0)
            popTotal = popTotal + ((city:GetPopulation() or 0) ^ 2.8) * 1000
        end
    end
    return wonders, prod, popTotal
end

-- Military (land, sea and air; ranged-only units such as missiles count too)
local function ScanUnits(pl)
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
    return land, navy, air
end

--------------------------------------------------------------------------------
-- DATA REFRESH
--------------------------------------------------------------------------------
local function Refresh()
    if g_iPlayer < 0 then return end
    local pl = Players[g_iPlayer]
    if not pl or not pl:IsAlive() then return end

    local hidden = IsInfoHidden(g_iPlayer, pl)

    -- Header (rebuilt only when the displayed player changes; retried if it failed)
    if g_iIconPlayer ~= g_iPlayer then
        local iPlayer = g_iPlayer
        local ok = Try("Header", function()
            if C.Title then
                C.Title:SetText(Locale.ConvertTextKey(pl:GetCivilizationShortDescriptionKey()))
            end
            if C.CivIcon and C.CivIconBG and C.CivIconShadow then
                CivIconHookup(iPlayer, 128, C.CivIcon, C.CivIconBG, C.CivIconShadow)
            end
        end)
        if ok then g_iIconPlayer = iPlayer end
    end
    SetText(C.Rank, "#" .. GetScoreRank(g_iPlayer))

    -- Single pass over cities
    local okC, wonders, prod, popTotal = pcall(ScanCities, pl, not hidden)
    if not okC then
        print("[LeaderStatsPanel] city scan failed: " .. tostring(wonders))
        wonders, prod, popTotal = nil, nil, nil
    end

    -- Public info
    SetText(C.Wonders, wonders or "?")
    SetText(C.Cities, Num(pl, "GetNumCities") or "?")

    if hidden then
        -- Skip the unit loop and all private lookups entirely
        for i = 1, #PRIVATE do SetText(PRIVATE[i], "?") end
        return
    end

    -- Military
    local okU, land, navy, air = pcall(ScanUnits, pl)
    if not okU then
        print("[LeaderStatsPanel] unit scan failed: " .. tostring(land))
        land, navy, air = nil, nil, nil
    end

    if land then
        SetText(C.Land,  CONFIG.LandIncludesNavy and (land + navy) or land)
        SetText(C.Naval, navy)
        SetText(C.Air,   air)
    else
        SetText(C.Land, "?"); SetText(C.Naval, "?"); SetText(C.Air, "?")
    end

    -- Supply
    local supplied = Num(pl, "GetNumUnitsSupplied")
    local used
    if CONFIG.SupplyUsesAllUnits then
        used = Num(pl, "GetNumUnits")
    else
        used = Num(pl, "GetNumUnitsToSupply") or Num(pl, "GetNumUnits")
    end
    if used and supplied then
        SetText(C.Supply, math.floor(used) .. "/" .. math.floor(supplied))
    else
        SetText(C.Supply, "?")
    end
    ShowK(C.Power, Num(pl, "GetMilitaryMight"))

    -- Economy
    ShowK(C.Gold, Num(pl, "GetGold"))
    ShowK(C.Sci,  Num(pl, "GetScience"), true)
    ShowK(C.Prod, prod)
    SetText(C.Pop, popTotal and FormatPopulationTotal(popTotal) or "?")

    -- Culture / happiness
    local culture = Num(pl, "GetTotalJONSCulturePerTurn")
    SetText(C.Culture, culture and string.format("%+d", math.floor(culture)) or "?")
    local happy = Num(pl, "GetExcessHappiness")
    SetText(C.Happy, happy and tostring(math.floor(happy)) or "?")
end

--------------------------------------------------------------------------------
-- EVENTS (every handler is pcall-wrapped so an error can never leak into the host screen)
--------------------------------------------------------------------------------
local function Guarded(label, fn)
    return function(...)
        local ok, err = pcall(fn, ...)
        if not ok then print("[LeaderStatsPanel] " .. label .. " error: " .. tostring(err)) end
    end
end

LuaEvents.LeaderStatsSetPlayer.Add(Guarded("SetPlayer", function(iPlayer)
    Log("SetPlayer " .. tostring(iPlayer))
    if type(iPlayer) ~= "number" or iPlayer < 0 or not Players[iPlayer] then return end
    g_iPlayer = iPlayer

    -- A failing refresh must never stop the panel from opening
    local ok, err = pcall(Refresh)
    if not ok then print("[LeaderStatsPanel] Refresh error: " .. tostring(err)) end

    -- Always start a fresh open from zero. Updates stop while the leader screen is hidden,
    -- so a previous fade/slide may have been frozen half-way; never trust old progress.
    g_slideP, g_fadeP = 0, 0
    ApplyVisual()
    OpenPanel()
end))

-- Fired by LeaderHeadRoot at the START of its fade-out, while the screen is still visible,
-- so this is where the slide-out can actually be seen.
LuaEvents.LeaderStatsClose.Add(Guarded("Close", function(fFadeOutSeconds)
    Log("LeaderStatsClose " .. tostring(fFadeOutSeconds))
    g_iPlayer = -1          -- stop refreshing; keep showing the last values while leaving
    ClosePanel(fFadeOutSeconds)
end))

LuaEvents.LeaderStatsHide.Add(Guarded("Hide", function()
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
        SetPanelHidden(true)
    else
        ClosePanel()
    end
end))

-- No ContextPtr:SetShowHideHandler here on purpose: this context belongs to LeaderHeadRoot,
-- which has its own handler, and registering ours would replace it.

-- Initial state: invisible and parked at the slide-start position
ApplyVisual()
SetPanelHidden(true)