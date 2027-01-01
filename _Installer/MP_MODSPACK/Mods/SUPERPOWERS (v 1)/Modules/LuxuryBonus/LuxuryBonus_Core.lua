-- LuxuryBonus_Core.lua
-- Config, calculation and tooltip rows. Read-only: safe to include from UI files.
-- Multiplayer: every player MUST have identical copies of all mod files.

---------------- CONFIG ----------------
LuxuryBonusConfig = {
    CheckInterval = 5,     -- recalculate, and pay influence/Golden Age points, every N turns
    UnitInterval  = 10,    -- re-check all units every N turns (promotions)
    Debug         = true,  -- write progress lines to Lua.log (errors are always written)
    ShowAllOnShift = true, -- hold Shift over the tooltip to list every luxury
    Threshold     = 1,     -- copies you can hold before bonuses start
    CountImports  = true,  -- count trade-deal and city-state copies
    ApplyToAI     = false, -- false = human players only; true = major civ AI gets them too
}

-- Every bonus starts at the second copy and grows with each extra copy.
-- Combat bonuses (Fur, Ivory, Truffles, Wine) need matching promotions in
-- LuxuryBonus_Data.sql: 5, 10 and 15 exist, so keep their percent at 5 and
-- their max (below) at 15. This table lists those promotion levels.
LuxuryBonusConfig.CombatTiers = {
    { at = 2, bonus = 5 },
    { at = 3, bonus = 10 },
    { at = 4, bonus = 15 },
}

-- percent = bonus for EACH copy over the threshold (whole numbers only)
-- Add "threshold = 2" to any line to override the global threshold.
LuxuryBonusConfig.Resources = {
    { type = "RESOURCE_AMBER", bonus = "CULTURE", percent = 2 },
    { type = "RESOURCE_CITRUS", bonus = "FOOD", percent = 2 },
    { type = "RESOURCE_COCOA", bonus = "HAPPINESS", percent = 2 },
    { type = "RESOURCE_COFFEE", bonus = "PRODUCTION", percent = 2 },
    { type = "RESOURCE_COPPER", bonus = "UPGRADECOST", percent = 4 },
    { type = "RESOURCE_CORAL", bonus = "GREATPEOPLE", percent = 3 },
    { type = "RESOURCE_COTTON", bonus = "GOLD", percent = 2 },
    { type = "RESOURCE_CRAB", bonus = "SEAFOOD", percent = 1 },
    { type = "RESOURCE_DYE", bonus = "GOLDENAGEPOINTS", percent = 1 },
    { type = "RESOURCE_FUR", bonus = "DEFENSE", percent = 5 },
    { type = "RESOURCE_GEMS", bonus = "HAPPINESS", percent = 1 },
    { type = "RESOURCE_GLASS", bonus = "SCIENCE", percent = 2 },
    { type = "RESOURCE_GOLD", bonus = "TILECOST", percent = 4 },
    { type = "RESOURCE_INCENSE", bonus = "POLICYCOST", percent = 1 },
    { type = "RESOURCE_IVORY", bonus = "COMBAT", percent = 5 },
    { type = "RESOURCE_JADE", bonus = "GOLDENAGE", percent = 5 },
    { type = "RESOURCE_JEWELRY", bonus = "JUNGLEFOOD", percent = 1 },
    { type = "RESOURCE_LAPIS", bonus = "FAITH", percent = 1 },
    { type = "RESOURCE_MARBLE", bonus = "WETLANDPRODUCTION", percent = 1 },
    { type = "RESOURCE_OLIVE", bonus = "BORDERGROWTH", percent = 4 },
    { type = "RESOURCE_PEARLS", bonus = "SEAGOLD", percent = 1 },
    { type = "RESOURCE_PERFUME", bonus = "RIVERPRODUCTION", percent = 1 },
    { type = "RESOURCE_PORCELAIN", bonus = "CITYDEFENSE", percent = 3 },
    { type = "RESOURCE_SALT", bonus = "CITYGOLD", percent = 2 },
    { type = "RESOURCE_SILK", bonus = "CITYCULTURE", percent = 2 },
    { type = "RESOURCE_SILVER", bonus = "FORESTGOLD", percent = 1 },
    { type = "RESOURCE_SPICES", bonus = "CSINFLUENCE", percent = 1 },
    { type = "RESOURCE_SUGAR", bonus = "CITYFOOD", percent = 2 },
    { type = "RESOURCE_TEA", bonus = "CITYSCIENCE", percent = 2 },
    { type = "RESOURCE_TOBACCO", bonus = "CITYPRODUCTION", percent = 2 },
    { type = "RESOURCE_TRUFFLES", bonus = "RANGEDATTACK", percent = 5 },
    { type = "RESOURCE_WINE", bonus = "ATTACK", percent = 5 },
    { type = "RESOURCE_WHALE", bonus = "SEAPRODUCTION", percent = 1 },
    -- Indonesia's unique luxuries
    { type = "RESOURCE_CLOVES", bonus = "FAITH", percent = 1 },
    { type = "RESOURCE_NUTMEG", bonus = "SCIENCE", percent = 2 },
    { type = "RESOURCE_PEPPER", bonus = "GOLD", percent = 2 },
}

-- max = empire-wide cap in percent. "unit" bonuses cannot exceed 31.
-- perCity = true puts the building in every city (flat per-city yields).
-- suffix = unit shown in the tooltip (default %). "" = plain number.
LuxuryBonusTypes = {
    { key = "PRODUCTION", name = "Production", max = 50 },
    { key = "GOLD", name = "Gold", max = 50 },
    { key = "SCIENCE", name = "Science", max = 50 },
    { key = "FOOD", name = "Food", max = 50 },
    { key = "CULTURE", name = "Culture", max = 50 },
    { key = "GREATPEOPLE", name = "Great People rate", max = 75 },
    { key = "GOLDENAGE", name = "Golden Age length", max = 75 },
    { key = "BORDERGROWTH", name = "border growth cost", max = 50, reduces = true },
    { key = "TILECOST", name = "tile purchase cost", max = 50, reduces = true },
    { key = "POLICYCOST", name = "policy cost", max = 25, reduces = true },
    { key = "UPGRADECOST", name = "unit upgrade cost", max = 50, reduces = true },
    { key = "CITYFOOD", name = "Food per turn in all cities", max = 30, suffix = "", perCity = true },
    { key = "CITYSCIENCE", name = "Science per turn in all cities", max = 30, suffix = "", perCity = true },
    { key = "CITYPRODUCTION", name = "Production per turn in all cities", max = 30, suffix = "", perCity = true },
    { key = "CITYCULTURE", name = "Culture per turn in all cities", max = 30, suffix = "", perCity = true },
    { key = "CITYGOLD", name = "Gold per turn in all cities", max = 30, suffix = "", perCity = true },
    { key = "FAITH", name = "Faith per turn in all cities", max = 20, suffix = "", perCity = true },
    { key = "HAPPINESS", name = "Happiness", max = 10, suffix = "" },
    { key = "GOLDENAGEPOINTS", name = "Golden Age points per turn", max = 20, suffix = "" },
    { key = "JUNGLEFOOD", name = "Food on jungle tiles", max = 1, suffix = "", perCity = true, tile = true },
    { key = "SEAGOLD", name = "Gold on sea tiles", max = 1, suffix = "", perCity = true, tile = true },
    { key = "RIVERPRODUCTION", name = "Production on river tiles", max = 1, suffix = "", perCity = true, tile = true },
    { key = "FORESTGOLD", name = "Gold on forest tiles", max = 1, suffix = "", perCity = true, tile = true },
    { key = "CSINFLUENCE", name = "Influence per turn with each city-state", max = 5, suffix = "" },
    { key = "WETLANDPRODUCTION", name = "Production on flood plain tiles", max = 1, suffix = "", perCity = true, tile = true },
    { key = "COMBAT", name = "combat strength", max = 15, unit = true },
    { key = "DEFENSE", name = "unit defense", max = 15, unit = true },
    { key = "ATTACK", name = "attack strength", max = 15, unit = true },
    { key = "RANGEDATTACK", name = "ranged attack", max = 15, unit = true },
    { key = "SEAFOOD", name = "Food on sea tiles", max = 1, suffix = "", perCity = true, tile = true },
    { key = "CITYDEFENSE", name = "city defense", max = 50 },
    { key = "SEAPRODUCTION", name = "Production on sea tiles", max = 1, suffix = "", perCity = true, tile = true },
}

---------------- LOGIC ----------------
local cfg = LuxuryBonusConfig
local interval = math.max(1, math.floor(cfg.CheckInterval))

local typeByKey = {}
for _, t in ipairs(LuxuryBonusTypes) do
    typeByKey[t.key] = t
    t.building = GameInfoTypes["BUILDING_LUXB_" .. t.key]
    if t.unit then t.max = math.min(t.max, 31) end
    if not t.building then print("LuxuryBonus: database not loaded for " .. t.key) end
end

local entries = {}
for _, r in ipairs(cfg.Resources) do
    local id = GameInfoTypes[r.type]
    if id and typeByKey[r.bonus] and r.percent then
        table.insert(entries, { id = id, bonus = r.bonus, percent = r.percent,
            threshold = r.threshold or cfg.Threshold })
    else
        print("LuxuryBonus: skipped " .. tostring(r.type))
    end
end

function LuxuryBonus_IsUpdateTurn()
    return Game.GetGameTurn() % interval == 0
end

-- One luxury's value at a given copy count.
local function MakeRow(e, count)
    local value = math.min(math.max(0, count - e.threshold) * e.percent,
        typeByKey[e.bonus].max)
    return { entry = e, count = count, value = value }
end

-- What the player's current luxuries are worth: totals (capped) and per-luxury rows.
function LuxuryBonus_Calculate(pPlayer)
    local totals, rows = {}, {}
    for _, e in ipairs(entries) do
        local count = pPlayer:GetNumResourceAvailable(e.id, cfg.CountImports)
        if count > 0 then
            local row = MakeRow(e, count)
            totals[e.bonus] = math.min((totals[e.bonus] or 0) + row.value, typeByKey[e.bonus].max)
            table.insert(rows, row)
        end
    end
    return totals, rows
end

-- The percent in force right now. It is stored as dummy building counts in the
-- capital, so it is part of the save file and identical for every client.
function LuxuryBonus_GetApplied(pPlayer, key)
    local pCapital = pPlayer:GetCapitalCity()
    local id = typeByKey[key].building
    if not pCapital or not id then return 0 end
    return pCapital:GetNumRealBuilding(id)
end

local function FormatRow(row, showName)
    local e = row.entry
    local t = typeByKey[e.bonus]
    local res = GameInfo.Resources[e.id]
    local head = "  " .. row.count .. res.IconString
    if showName then head = head .. " " .. Locale.ConvertTextKey(res.Description) .. ":" end
    local sfx = t.suffix or "%"
    local sign = t.reduces and "-" or "+"
    local total = (t.reduces and row.value > 0) and ("-" .. row.value) or row.value
    local label = t.tile and (t.name .. " max") or t.name
    return head .. " " .. sign .. e.percent .. sfx .. " " .. label .. " (" .. total .. sfx .. ")"
end

function LuxuryBonus_GetRows(playerID)
    local pPlayer = Players[playerID]
    if not pPlayer then return "" end

    local totals, rows = LuxuryBonus_Calculate(pPlayer)
    local showAll = cfg.ShowAllOnShift and UIManager and UIManager:GetShift()
    local lines = {}
    for _, row in ipairs(rows) do
        table.insert(lines, FormatRow(row, showAll))
    end

    -- Holding Shift adds every luxury you don't have, after the ones you do.
    if showAll then
        for _, e in ipairs(entries) do
            if pPlayer:GetNumResourceAvailable(e.id, cfg.CountImports) <= 0 then
                table.insert(lines, FormatRow(MakeRow(e, 0), true))
            end
        end
    end

    for _, t in ipairs(LuxuryBonusTypes) do
        if (totals[t.key] or 0) ~= LuxuryBonus_GetApplied(pPlayer, t.key) then
            table.insert(lines, "  Updates in " .. (interval - Game.GetGameTurn() % interval) .. " turns")
            break
        end
    end
    if cfg.ShowAllOnShift and not showAll then
        table.insert(lines, "")  -- blank line before the tip
        table.insert(lines, "  Hold Shift while hovering to see all luxury bonuses")
    end
    return table.concat(lines, "[NEWLINE]")
end

-- Short names for the narrow trade list.
local SHORT = {
    PRODUCTION = "Prod", GOLD = "Gold", SCIENCE = "Science", FOOD = "Food", CULTURE = "Culture",
    GREATPEOPLE = "GP Rate", GOLDENAGE = "GA Length", BORDERGROWTH = "Border Cost",
    TILECOST = "Tile Cost", POLICYCOST = "Policy Cost", UPGRADECOST = "Upgrade Cost",
    CITYFOOD = "City Food", CITYSCIENCE = "City Science", CITYPRODUCTION = "City Prod",
    CITYCULTURE = "City Culture", CITYGOLD = "City Gold", FAITH = "City Faith",
    HAPPINESS = "Happiness", GOLDENAGEPOINTS = "GA Points", JUNGLEFOOD = "Jungle Food",
    SEAGOLD = "Sea Gold", RIVERPRODUCTION = "River Prod", FORESTGOLD = "Forest Gold",
    CSINFLUENCE = "CS Influence", WETLANDPRODUCTION = "Flood Plain Prod", COMBAT = "Combat",
    DEFENSE = "Defense", ATTACK = "Attack", RANGEDATTACK = "Ranged Atk", SEAFOOD = "Sea Food",
    CITYDEFENSE = "City Defense", SEAPRODUCTION = "Sea Prod",
}

-- Trade screen: copies the player has of one luxury, and its rate.
-- Returns nil for resources not in the config.
function LuxuryBonus_GetEffect(playerID, resourceID)
    local pPlayer = Players[playerID]
    if not pPlayer then return nil end

    for _, e in ipairs(entries) do
        if e.id == resourceID then
            local t = typeByKey[e.bonus]
            local sign = t.reduces and "-" or "+"
            local effect = "(" .. sign .. e.percent .. (t.suffix or "%") .. " "
                .. (SHORT[e.bonus] or t.name) .. (t.tile and " Max)" or "/Item)")
            return pPlayer:GetNumResourceAvailable(e.id, cfg.CountImports), effect
        end
    end
    return nil
end


---------------- TRADE SCREEN ----------------
-- Your copy count beside, and the bonus rate under, each luxury on the other civ's side.
local WRAP = 28        -- characters per line before wrapping
local LINE_HEIGHT = 20 -- pixels per line

-- Splits text into indented lines that fit the narrow trade list.
local function AddWrapped(lines, text)
    local line = ""
    for word in string.gmatch(text, "%S+") do
        if line ~= "" and #line + #word + 1 > WRAP then
            table.insert(lines, "     " .. line)
            line = word
        else
            line = (line == "") and word or (line .. " " .. word)
        end
    end
    if line ~= "" then table.insert(lines, "     " .. line) end
end

-- Builds "name  Owned: N" plus the effect line. Returns nil for other resources.
local function TradeLines(text, resourceID, playerID, hideOwned)
    local count, effect = LuxuryBonus_GetEffect(playerID, resourceID)
    if not count then return nil end -- strategic resources etc. stay unchanged

    local lines = { hideOwned and text or (text .. "  Owned: " .. count) }
    AddWrapped(lines, effect)
    return lines
end

local function SetButtonLines(button, lines)
    local height = #lines * LINE_HEIGHT + 4
    button:SetText(table.concat(lines, "[NEWLINE]"))
    button:SetSizeY(height)
    -- re-centre the label inside the taller button, or it rides up over the row above
    button:GetTextControl():ReprocessAnchoring()
    return height
end

-- Side lists: call right after the button's normal text has been set.
function LuxuryBonus_DecorateTradeItem(button, text, resourceID, playerID, hideOwned)
    local lines = TradeLines(text, resourceID, playerID, hideOwned)
    if lines then SetButtonLines(button, lines) end
end

-- Middle panels. The turns text moves under the effect so nothing overlaps.
function LuxuryBonus_DecorateTableItem(instance, duration, resourceID, playerID, hideOwned)
    local res = GameInfo.Resources[resourceID]
    local text = res.IconString .. " " .. Locale.ConvertTextKey(res.Description)

    local lines = TradeLines(text, resourceID, playerID, hideOwned)
    if not lines then return end
    table.insert(lines, "     " .. Locale.ConvertTextKey("TXT_KEY_DIPLO_TURNS", duration))

    instance.DurationEdit:SetHide(true)
    instance.Container:SetSizeY(SetButtonLines(instance.Button, lines))
end