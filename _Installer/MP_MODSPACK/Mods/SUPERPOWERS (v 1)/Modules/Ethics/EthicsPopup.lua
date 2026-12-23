-- EthicsPopup.lua
-- Lua 5.1 compatible UI-only context; never mutates simulation state.
include("IconSupport");

local ICON_SIZES = { 80, 64 };  -- first size the atlas provides wins

-- Card icon placement
local ICON_OVERHANG = 0.10;  -- share of the round portrait that sticks out above the card
local ICON_VISIBLE  = 0.68;  -- share of the icon square the portrait fills (the rest is transparent)

local SHOW_INACTIVE_DEFAULT = true;
local g_ShowInactive = SHOW_INACTIVE_DEFAULT;
local g_Snapshot = nil;
-- Windows side-button messages (not named in Civ5's MouseEvents)
local WM_XBUTTONDOWN, WM_XBUTTONUP = 523, 524;

-- Diplo corner button art. Offsets are {x, y} inside the icon sheet.
local BUTTON_ART = {
    texture = "DC45_AdvisorCounsel.dds",
    normal  = { 0, 0 },
    hover   = { 0, 45 },
    active  = { 0, 90 },  -- shown while the Ethics window is open
};

local g_ButtonInjected = false;
local g_Button = nil;

local CategoryLabels = {
    DIPLOMATIC = "Politics",
    WARFARE    = "Politics",
    SCIENCE    = "Economy",
    CULTURAL   = "Society",
    NEGATIVE   = "Infamy",
};

-- See-through settings: 1 is solid, 0 is invisible
local FRAME_ALPHA  = 1.00;  -- panel frame and its background
local ROW_ALPHA    = 0.30;  -- coloured band behind each section
local CARD_ALPHA   = 0.60;  -- inactive cards
local ACTIVE_ALPHA = 0.80;  -- active cards

local RowTints = {  -- red, green, blue
    Politics = { 0.66, 0.78, 0.95 },
    Economy  = { 0.70, 0.90, 0.74 },
    Society  = { 0.82, 0.73, 0.94 },
    Infamy   = { 0.96, 0.70, 0.68 },
};

local CategoryQuotes = {  -- short line under each section title
    Politics = '"War by other means."',
    Economy  = '"Death and taxes"',
    Society  = '"Joy is a legacy too."',
    Infamy   = '"Every deed leaves a stain."',
};

local CategoryIcons = {  -- text icon shown before each section title
    Politics = "[ICON_DIPLOMAT]",
    Economy  = "[ICON_GOLD]",
    Society  = "[ICON_CULTURE]",
    Infamy   = "[ICON_HAPPINESS_4]",
};

local function TitleText()
    local text = Locale.ConvertTextKey("TXT_KEY_ETHICS_TITLE");
    if text == "TXT_KEY_ETHICS_TITLE" then return "Ethics"; end
    return text;
end

local function HookIcon(control, icon)
    local atlas, index;
    if icon then
        if icon.table then
            local info = GameInfo[icon.table] and GameInfo[icon.table][icon.type];
            if info then atlas, index = info.IconAtlas, info.PortraitIndex; end
        else
            atlas, index = icon.atlas, icon.index;
        end
    end
    local ok = false;
    local iconSize = ICON_SIZES[1];
    if atlas and index then
        for i = 1, #ICON_SIZES do
            local size = ICON_SIZES[i];
            control:SetSizeVal(size, size);
            if IconHookup(index, size, atlas, control) then
                ok = true;
                iconSize = size;
                break;
            end
        end
    end
    control:SetHide(not ok);
    if not ok then print("Ethics popup: icon not found"); end
    return iconSize;
end

local function LayoutCard(card, iconSize)
    local visible = iconSize * ICON_VISIBLE;
    local padding = (iconSize - visible) / 2;
    local iconY = -math.floor(padding + visible * ICON_OVERHANG + 0.5);
    card.Icon:SetOffsetVal(0, iconY);
end

-- one label per line so that each line is centred
local function SetLines(first, second, text)
    local a, b = string.find(text, "[NEWLINE]", 1, true);
    first:SetText(a and string.sub(text, 1, a - 1) or text);
    second:SetText(b and string.sub(text, b + 1) or "");
    second:SetHide(not b);
end

local function RebuildGrid(snapshot)
    if not snapshot or not snapshot.categories or not snapshot.items then
        return;
    end
    g_Snapshot = snapshot;

    Controls.CategoryStack:DestroyAllChildren();

    local rows, rowList = {}, {};  -- categories sharing a name share one row
    for c = 1, #snapshot.categories do
        local cat = snapshot.categories[c];
        local name = CategoryLabels[cat] or cat;
        for i = 1, #snapshot.items do
            local item = snapshot.items[i];
            if item.category == cat and (item.active or g_ShowInactive) then
                local row = rows[name];
                if not row then
                    row = {};
                    ContextPtr:BuildInstanceForControl("CategoryRow", row, Controls.CategoryStack);
                    row.Header:SetText((CategoryIcons[name] or "") .. " " .. name);
                    row.Quote:SetText(CategoryQuotes[name] or "");
                    row.Titles:CalculateSize();
                    row.Titles:ReprocessAnchoring();
                    local tint = RowTints[name];
                    if tint then row.Root:SetColorVal(tint[1], tint[2], tint[3], ROW_ALPHA); end
                    rows[name] = row;
                    rowList[#rowList + 1] = row;
                end

                local card = {};
                ContextPtr:BuildInstanceForControl("EthicCard", card, row.Cards);
                LayoutCard(card, HookIcon(card.Icon, item.icon));
                card.Title:SetText(item.title or "");
                local condition = string.gsub(item.conditionText or "", "{p}", tostring(item.progress or 0));
                SetLines(card.Condition, card.Condition2, condition);
                SetLines(card.Effect, card.Effect2, item.effectText or "");

                card.Tick:SetHide(not item.active);
                card.Cross:SetHide(item.active);

                if not item.active then
                    card.Fill:SetColorVal(0.11, 0.13, 0.17, CARD_ALPHA);
                elseif cat == "NEGATIVE" then
                    card.Fill:SetColorVal(0.42, 0.12, 0.10, ACTIVE_ALPHA);
                else
                    card.Fill:SetColorVal(0.10, 0.38, 0.18, ACTIVE_ALPHA);
                end
            end
        end
    end

    for i = 1, #rowList do rowList[i].Cards:CalculateSize(); end
    Controls.EmptyText:SetHide(#rowList > 0);
    Controls.CategoryStack:CalculateSize();
    Controls.CategoryStack:ReprocessAnchoring();
end

local function OnHideInactive(bChecked)
    g_ShowInactive = not bChecked;
    RebuildGrid(g_Snapshot);
end

-- Slide animation: g_Slide runs from 0 (below the screen) to 1 (centred).
local SLIDE_SECONDS = 0.30;
local g_Open = false;
local g_Slide = 0;

local function PlaceWindow()
    local _, screenH = UIManager:GetScreenSizeVal();
    local distance = (screenH + Controls.Window:GetSizeY()) / 2;
    local remain = 1 - g_Slide;
    Controls.Window:SetOffsetVal(0, math.floor(distance * remain * remain * remain + 0.5));
end

local function OnUpdate(fDTime)
    local step = math.min(fDTime, 0.05) / SLIDE_SECONDS;
    if g_Open then
        g_Slide = math.min(1, g_Slide + step);
    else
        g_Slide = math.max(0, g_Slide - step);
    end
    PlaceWindow();
    if g_Open and g_Slide >= 1 then
        ContextPtr:ClearUpdate();
    elseif not g_Open and g_Slide <= 0 then
        ContextPtr:ClearUpdate();
        ContextPtr:SetHide(true);
    end
end

-- Unlock notifications (UI only, kept per player for hotseat)
local g_Known = {};   -- [player] = ethics that were active in the last snapshot
local g_Unseen = {};  -- [player] = unlocked since the screen was last opened

local function UpdateBars()
    if not g_Button then return; end
    local good, bad = false, false;
    for _, negative in pairs(g_Unseen[Game.GetActivePlayer()] or {}) do  -- display only
        if negative then bad = true; else good = true; end
    end
    local shift = (good and bad) and 9 or 0;  -- side by side when both show
    g_Button.GoodBar:SetOffsetVal(-shift, -3);
    g_Button.BadBar:SetOffsetVal(shift, -3);
    g_Button.GoodBar:SetHide(not good);
    g_Button.BadBar:SetHide(not bad);
end

local function TrackUnlocks(iPlayer, snapshot)
    if not snapshot or not snapshot.items then return; end
    local known = g_Known[iPlayer];  -- nil on the first snapshot: nothing is "new" yet
    local unseen = g_Unseen[iPlayer] or {};
    local now = {};
    for i = 1, #snapshot.items do
        local item = snapshot.items[i];
        if item.active then
            now[item.id] = true;
            if known and not known[item.id] and not g_Open then
                unseen[item.id] = (item.category == "NEGATIVE");
            end
        else
            unseen[item.id] = nil;  -- lost again before it was looked at
        end
    end
    g_Known[iPlayer], g_Unseen[iPlayer] = now, unseen;
    UpdateBars();
end

local function SetOpen(bOpen)
    g_Open = bOpen;
    if g_Button then g_Button.ArtActive:SetHide(not bOpen); end
    if bOpen then
        g_Unseen[Game.GetActivePlayer()] = {};
        UpdateBars();
        PlaceWindow();
        ContextPtr:SetHide(false);
        LuaEvents.EthicsRequestState();
    end
    ContextPtr:SetUpdate(OnUpdate);
end

local function TogglePopup()
    SetOpen(not g_Open);
end

local function InjectButton()
    if g_ButtonInjected then return; end
    local stack = ContextPtr:LookUpControl("/InGame/WorldView/DiploCorner/DiploCornerExtraStack");
    if stack then
        local btn = {};
        ContextPtr:BuildInstanceForControl("DiploCornerButton", btn, stack);
        if btn.Button then
            local function SetArt(control, offset)
                control:SetTexture(BUTTON_ART.texture);
                control:SetTextureOffsetVal(offset[1], offset[2]);
            end
            SetArt(btn.ArtNormal, BUTTON_ART.normal);
            SetArt(btn.ArtHover, BUTTON_ART.hover);
            SetArt(btn.ArtActive, BUTTON_ART.active);
            g_Button = btn;
            btn.Button:SetToolTipString(TitleText());
            btn.Button:RegisterCallback(Mouse.eLClick, TogglePopup);
            stack:CalculateSize();
            stack:ReprocessAnchoring();
            g_ButtonInjected = true;
        end
    else
        -- stock BNW UI: use the Additional Information dropdown
        LuaEvents.AdditionalInformationDropdownGatherEntries.Add(function(entries)
            table.insert(entries, { text = TitleText(), call = TogglePopup });
        end);
        LuaEvents.RequestRefreshAdditionalInformationDropdownEntries();
        g_ButtonInjected = true;
    end
end

local function ClosePopup()
    if g_Open then SetOpen(false); end
end

-- no animation: used on load and when the active player changes
local function HideNow()
    g_Open, g_Slide = false, 0;
    ContextPtr:ClearUpdate();
    ContextPtr:SetHide(true);
    if g_Button then g_Button.ArtActive:SetHide(true); end
end

Controls.Frame:SetAlpha(FRAME_ALPHA);
Controls.CloseButton:RegisterCallback(Mouse.eLClick, ClosePopup);
Controls.InactiveCheck:SetCheck(not g_ShowInactive);
Controls.InactiveCheck:RegisterCheckHandler(OnHideInactive);

ContextPtr:SetInputHandler(function(uiMsg, wParam)
    if not g_Open then return false; end
    if uiMsg == KeyEvents.KeyDown and wParam == Keys.VK_ESCAPE then
        ClosePopup();
        return true;
    end
    -- swallow the press too, so the map underneath never sees half a click
    if uiMsg == MouseEvents.RButtonDown or uiMsg == WM_XBUTTONDOWN then
        return true;
    end
    if uiMsg == MouseEvents.RButtonUp or uiMsg == WM_XBUTTONUP then
        ClosePopup();
        return true;
    end
    return false;
end);

LuaEvents.EthicsStateUpdated.Add(function(iPlayer, snapshot)
    if iPlayer ~= Game.GetActivePlayer() then return; end
    TrackUnlocks(iPlayer, snapshot);
    if ContextPtr:IsHidden() then return; end
    local ok, err = pcall(RebuildGrid, snapshot);
    if not ok then print("Ethics popup: " .. tostring(err)); end
end);

-- hotseat: never leave one player's figures on screen for the next
Events.GameplaySetActivePlayer.Add(function()
    HideNow();
    UpdateBars();
    LuaEvents.EthicsRequestState();
end);
Events.LoadScreenClose.Add(function()
    InjectButton();
    LuaEvents.EthicsRequestState();  -- starting point for spotting new unlocks
end);
HideNow();