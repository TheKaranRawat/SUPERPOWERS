-- modified by Temudjin from 1.0.3.142 code
-------------------------------------------------
-- FrontEnd
-------------------------------------------------

-- GetRandom
-- Stolen from Sukritact and complicated a bit
----------------------------



local tValidBGs = {
	"1.dds",
	"2.dds",
	"3.dds",
	"4.dds",
	"5.dds",
	"6.dds",
	"7.dds",
	"8.dds",
	"9.dds",
	"10.dds",
	"11.dds",
	"12.dds",
	"13.dds",
	"14.dds",
	"15.dds",
	"16.dds",
	"17.dds",
	"18.dds",
	"19.dds",
	"20.dds",
	"21.dds",
	"22.dds",
	"23.dds",
	"24.dds",
	"25.dds",
	"26.dds",
	"27.dds",
	"28.dds",
	"29.dds",
}

-------------------------------------------------
-- Wallpaper shuffle settings
-------------------------------------------------
-- Seconds between automatic wallpaper changes. Set to 0 to disable shuffling.
-- Can also be overridden without editing this file via the system property
-- "WallpaperShuffleSeconds" (Modding.SetSystemProperty).
local WALLPAPER_SHUFFLE_SECONDS = 8
-- Length of the crossfade in seconds (bigger = slower). Set to 0 for an instant change.
-- Can be overridden with the system property "WallpaperFadeSeconds".
local WALLPAPER_FADE_SECONDS = 1.5
-- When true, shuffling pauses while the "Keep this background" checkbox
-- on the main menu is ticked.
local SHUFFLE_PAUSES_WHEN_KEPT = true

math.randomseed(os.time())
local iCurrentBG = math.random(#tValidBGs)
local bRandomWallpaperOnLoad = Modding.GetSystemProperty("bRandomWallpaperOnLoad") == "1"
if bRandomWallpaperOnLoad then

    local sBG = Modding.GetSystemProperty("CurrentBG")
    if not sBG or sBG == "" then sBG = "1" end
    iCurrentBG = tonumber(sBG)

    if not tValidBGs[iCurrentBG] then iCurrentBG = 1; sBG = "1" end

    Modding.SetSystemProperty("CurrentBG", sBG)

else
	Modding.SetSystemProperty("CurrentBG", tostring(iCurrentBG))
end

-------------------------------------------------
-- Background switching
-------------------------------------------------
local fNextShuffleTime = nil

local function GetShuffleInterval()
    -- tonumber(nil) raises an error in this Lua build, so check for nil/empty first.
    local sProp = Modding.GetSystemProperty("WallpaperShuffleSeconds")
    if sProp ~= nil and sProp ~= "" then
        local prop = tonumber(sProp)
        if prop ~= nil then return prop end
    end
    return WALLPAPER_SHUFFLE_SECONDS
end

local function ResetShuffleTimer()
    local interval = GetShuffleInterval()
    if interval > 0 then
        fNextShuffleTime = os.time() + interval
    else
        fNextShuffleTime = nil
    end
end

local fFadeElapsed = nil  -- nil means no fade in progress
local fFadeDuration = 0

local function GetFadeDuration()
    local sProp = Modding.GetSystemProperty("WallpaperFadeSeconds")
    if sProp ~= nil and sProp ~= "" then
        local prop = tonumber(sProp)
        if prop ~= nil then return prop end
    end
    return WALLPAPER_FADE_SECONDS
end

local function UpdateFade(fDTime)
    if fFadeElapsed == nil then return end

    -- Cap the step so a loading hitch doesn't skip most of the fade
    fFadeElapsed = fFadeElapsed + math.min(fDTime, 0.1)

    local fAlpha = 1
    if fFadeElapsed < fFadeDuration then
        fAlpha = fFadeElapsed / fFadeDuration
    else
        fFadeElapsed = nil
    end
    Controls.AtlasLogo2:SetAlpha(fAlpha)
end

-- Crossfade: the old wallpaper stays underneath, the new one fades in on top.
local function SetBackground(iNew)
    local sOld = tValidBGs[iCurrentBG]
    iCurrentBG = iNew
    Modding.SetSystemProperty("CurrentBG", tostring(iCurrentBG))

    Controls.AtlasLogo:SetTexture(sOld)
    Controls.AtlasLogo2:SetTexture(tValidBGs[iCurrentBG])
    Controls.AtlasAnim:SetToEnd()  -- hold the XML animation fully visible

    fFadeDuration = GetFadeDuration()
    if fFadeDuration > 0 then
        fFadeElapsed = 0
        Controls.AtlasLogo2:SetAlpha(0)
    else
        fFadeElapsed = nil
        Controls.AtlasLogo2:SetAlpha(1)  -- instant change
    end
end

LuaEvents.Suk_ChangeBackground.Add(function(iDelta)
    local iNew = iCurrentBG + iDelta
    if iNew > #tValidBGs then iNew = 1 end
    if iNew < 1 then iNew = #tValidBGs end
    SetBackground(iNew)
    ResetShuffleTimer()  -- manual change restarts the countdown
end)

local function ShuffleBackground()
    if #tValidBGs < 2 then return end
    local iNew = math.random(#tValidBGs - 1)
    if iNew >= iCurrentBG then iNew = iNew + 1 end  -- never repeat the current one
    SetBackground(iNew)
end

ContextPtr:SetUpdate(function(fDTime)
    UpdateFade(fDTime)  -- must run even when shuffling is disabled

    if fNextShuffleTime == nil then return end
    if os.time() < fNextShuffleTime then return end

    ResetShuffleTimer()

    if SHUFFLE_PAUSES_WHEN_KEPT and Modding.GetSystemProperty("bRandomWallpaperOnLoad") == "1" then
        return
    end
    ShuffleBackground()
end)

function ShowHideHandler( bIsHide, bIsInit )

        -- Check for game invites first.  If we have a game invite, we will have flipped 
        -- the Civ5App::eHasShownLegal and not show the legal/touch screens.
        UI:CheckForCommandLineInvitation();

---------- Temudjin START
--    if not UI:HasShownLegal() then
--        UIManager:QueuePopup( Controls.LegalScreen, PopupPriority.LegalScreen );
--    end
---------- Temudjin END

    if not bIsHide then
        Controls.AtlasLogo:SetTexture(tValidBGs[iCurrentBG])
        Controls.AtlasLogo2:SetTexture(tValidBGs[iCurrentBG])
        fFadeElapsed = nil
        Controls.AtlasAnim:SetToEnd()
        Controls.AtlasLogo2:SetAlpha(1)

        ResetShuffleTimer()
        UIManager:QueuePopup( Controls.MainMenu, PopupPriority.MainMenu );
        UIManager:SetUICursor( 0 );
    else
        -- Keep AtlasLogo / AtlasLogo2 loaded when FrontEnd hides so child/popup
        -- screens (such as GameSetupScreen) without a solid black cover still see the wallpaper.
        -- Controls.AtlasLogo:UnloadTexture();
    end
end
ContextPtr:SetShowHideHandler( ShowHideHandler );