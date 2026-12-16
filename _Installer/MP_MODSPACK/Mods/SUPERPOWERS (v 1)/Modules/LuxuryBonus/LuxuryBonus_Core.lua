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

-- Tile yield bonuses work in tiers instead of per copy: you get the bonus of
-- the highest tier where your copies are at least "at". Below the first tier
-- you get nothing, and Threshold is ignored.
-- Add "tiers = { ... }" to a tile resource line below to give it its own tiers.
LuxuryBonusConfig.TileTiers = {
    { at = 3, bonus = 1 },
    { at = 6, bonus = 2 },
    { at = 9, bonus = 3 },
}

-- Combat bonuses (Fur, Ivory, Truffles, Wine) use tiers too. Here "bonus" is
-- a percent. "at" can be changed freely, but each "bonus" must have matching
-- promotions in LuxuryBonus_Data.sql (5, 10 and 15 exist).
LuxuryBonusConfig.CombatTiers = {
    { at = 3, bonus = 5 },
    { at = 6, bonus = 10 },
    { at = 9, bonus = 15 },
}

-- percent = bonus for EACH copy over the threshold (whole numbers only)
-- Add "threshold = 2" to any line to override the global threshold.
LuxuryBonusConfig.Resources = {
    { type = "RESOURCE_AMBER", bonus = "CULTURE", percent = 2 },
    { type = "RESOURCE_CITRUS", bonus = "FOOD", percent = 2 },
    { type = "RESOURCE_COFFEE", bonus = "PRODUCTION", percent = 2 },
    { type = "RESOURCE_COPPER", bonus = "UPGRADECOST", percent = 4 },
    { type = "RESOURCE_CORAL", bonus = "GREATPEOPLE", percent = 3 },
    { type = "RESOURCE_COTTON", bonus = "GOLD", percent = 2 },
    { type = "RESOURCE_CRAB", bonus = "SEAFOOD" },
    { type = "RESOURCE_DYE", bonus = "GOLDENAGEPOINTS", percent = 1 },
    { type = "RESOURCE_FUR", bonus = "DEFENSE" },
    { type = "RESOURCE_GEMS", bonus = "HAPPINESS", percent = 1 },
    { type = "RESOURCE_GLASS", bonus = "SCIENCE", percent = 2 },
    { type = "RESOURCE_GOLD", bonus = "TILECOST", percent = 4 },
    { type = "RESOURCE_INCENSE", bonus = "POLICYCOST", percent = 1 },
    { type = "RESOURCE_IVORY", bonus = "COMBAT" },
    { type = "RESOURCE_JADE", bonus = "GOLDENAGE", percent = 5 },
    { type = "RESOURCE_JEWELRY", bonus = "JUNGLEFOOD" },
    { type = "RESOURCE_LAPIS", bonus = "FAITH", percent = 1 },
    { type = "RESOURCE_MARBLE", bonus = "WETLANDPRODUCTION" },
    { type = "RESOURCE_OLIVE", bonus = "BORDERGROWTH", percent = 4 },
    { type = "RESOURCE_PEARLS", bonus = "SEAGOLD" },
    { type = "RESOURCE_PERFUME", bonus = "RIVERPRODUCTION" },
    { type = "RESOURCE_PORCELAIN", bonus = "CITYDEFENSE", percent = 3 },
    { type = "RESOURCE_SALT", bonus = "CITYGOLD", percent = 2 },
    { type = "RESOURCE_SILK", bonus = "CITYCULTURE", percent = 2 },
    { type = "RESOURCE_SILVER", bonus = "FORESTGOLD" },
    { type = "RESOURCE_SPICES", bonus = "CSINFLUENCE", percent = 1 },
    { type = "RESOURCE_SUGAR", bonus = "CITYFOOD", percent = 2 },
    { type = "RESOURCE_TEA", bonus = "CITYSCIENCE", percent = 2 },
    { type = "RESOURCE_TOBACCO", bonus = "CITYPRODUCTION", percent = 2 },
    { type = "RESOURCE_TRUFFLES", bonus = "RANGEDATTACK" },
    { type = "RESOURCE_WINE", bonus = "ATTACK" },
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
    { key = "JUNGLEFOOD", name = "Food on jungle tiles", max = 10, suffix = "", perCity = true, tile = true },
    { key = "SEAGOLD", name = "Gold on sea tiles", max = 10, suffix = "", perCity = true, tile = true },
    { key = "RIVERPRODUCTION", name = "Production on river tiles", max = 10, suffix = "", perCity = true, tile = true },
    { key = "FORESTGOLD", name = "Gold on forest tiles", max = 10, suffix = "", perCity = true, tile = true },
    { key = "CSINFLUENCE", name = "Influence per turn with each city-state", max = 5, suffix = "" },
    { key = "WETLANDPRODUCTION", name = "Production on flood plain tiles", max = 10, suffix = "", perCity = true, tile = true },
    { key = "COMBAT", name = "combat strength", max = 20, unit = true },
    { key = "DEFENSE", name = "unit defense", max = 31, unit = true },
    { key = "ATTACK", name = "attack strength", max = 31, unit = true },
    { key = "RANGEDATTACK", name = "ranged attack", max = 31, unit = true },
    { key = "SEAFOOD", name = "Food on sea tiles", max = 10, suffix = "", perCity = true, tile = true },
    { key = "CITYDEFENSE", name = "city defense", max = 50 },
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
    if id and typeByKey[r.bonus] then
        table.insert(entries, { id = id, bonus = r.bonus, percent = r.percent,
            threshold = r.threshold or cfg.Threshold,
            tiers = (typeByKey[r.bonus].tile and (r.tiers or cfg.TileTiers))
                or (typeByKey[r.bonus].unit and (r.tiers or cfg.CombatTiers)) or nil })
    else
        print("LuxuryBonus: skipped " .. tostring(r.type))
    end
end

function LuxuryBonus_IsUpdateTurn()
    return Game.GetGameTurn() % interval == 0
end

-- Tiered bonus for a copy count, plus the next tier up (if any).
local function TierValue(tiers, count)
    local value, nextTier = 0, nil
    for _, tier in ipairs(tiers) do
        if count >= tier.at then
            value = math.max(value, tier.bonus)
        elseif not nextTier or tier.at < nextTier.at then
            nextTier = tier
        end
    end
    return value, nextTier
end

-- One luxury's value at a given copy count.
local function MakeRow(e, count)
    local value, nextTier
    if e.tiers then
        value, nextTier = TierValue(e.tiers, count)
    else
        value = math.max(0, count - e.threshold) * e.percent
    end
    return { entry = e, count = count, value = value, nextTier = nextTier }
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
    if e.tiers then
        local line = head .. " +" .. row.value .. sfx .. " " .. t.name
        if row.nextTier then
            line = line .. " (+" .. row.nextTier.bonus .. sfx .. " at " .. row.nextTier.at .. ")"
        end
        return line
    end
    local sign = t.reduces and "-" or "+"
    local total = (t.reduces and row.value > 0) and ("-" .. row.value) or row.value
    return head .. " " .. sign .. e.percent .. sfx .. " " .. t.name .. " (" .. total .. sfx .. ")"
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