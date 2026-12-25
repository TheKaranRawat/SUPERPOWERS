-- EthicsSystem.lua
-- Lua 5.1. Deterministic, MP-safe and crash-hardened. No custom DLL required.
-- Every gameplay effect is a database building or promotion (see EthicsData.sql).

local EthicsConfig = {
    -- CONFIGURABLE: conditions are checked on every turn divisible by this number
    -- (1 = every turn). In multiplayer every player needs the same value.
    EVAL_INTERVAL = 5,
    CATEGORIES = { "DIPLOMATIC", "WARFARE", "SCIENCE", "CULTURAL", "NEGATIVE" },
};

-- nil if the SQL failed to load; every use is guarded
local function ID(name) return GameInfoTypes and GameInfoTypes[name] or nil; end

local MAX_MAJOR_CIVS = GameDefines and GameDefines.MAX_MAJOR_CIVS or 22;
local MAX_CIV_PLAYERS = GameDefines and GameDefines.MAX_CIV_PLAYERS or 63;

-- ICON CONFIG (display only, never affects gameplay). Two formats:
--   { table = "Buildings", type = "BUILDING_GRANARY" }  borrows that entry's icon
--        (tables: Buildings, Technologies, UnitPromotions, Units)
--   { atlas = "MY_ATLAS", index = 0 }                   your own atlas (needs 80px; 64px is the fallback)
local EthicsIcons = {
    ALLIES         = { table = "Technologies", type = "TECH_GLOBALIZATION" },
    FRIENDS        = { table = "Technologies", type = "TECH_CURRENCY" },
    BORDERS        = { table = "Buildings", type = "BUILDING_GRANARY" },
    UNDERDOG       = { table = "Units", type = "UNIT_SWORDSMAN" },
    LEAN           = { table = "Technologies", type = "TECH_BRONZE_WORKING" },
    SUPERPOWER     = { table = "Buildings", type = "BUILDING_BRANDENBURG_GATE" },
    MOST_SCIENCE   = { table = "Technologies", type = "TECH_PHYSICS" },
    MOST_CULTURE   = { table = "Technologies", type = "TECH_ARCHAEOLOGY" },
    MOST_GOLD      = { table = "Technologies", type = "TECH_RAILROAD" },
    MOST_FAITH     = { table = "Buildings", type = "BUILDING_HAGIA_SOPHIA" },
    MOST_HAPPY     = { table = "Technologies", type = "TECH_ACOUSTICS" },
    MOST_TECHS     = { table = "Buildings", type = "BUILDING_STATUE_OF_LIBERTY" },
    LUXURIES       = { table = "Technologies", type = "TECH_POTTERY" },
    WONDERS        = { table = "Buildings", type = "BUILDING_PYRAMID" },
    RADIANCE       = { table = "Technologies", type = "TECH_RADIO" },
    LONG_PEACE     = { table = "Technologies", type = "TECH_EDUCATION" },
    NO_CONQUEST    = { table = "Buildings", type = "BUILDING_HANGING_GARDEN" },
    NUKES          = { table = "Units", type = "UNIT_ATOMIC_BOMB" },
    CONQUEROR      = { table = "Technologies", type = "TECH_STEEL" },
    PARIAH         = { table = "Technologies", type = "TECH_SAILING" },
    WARMONGER      = { table = "Technologies", type = "TECH_MILITARY_SCIENCE" },
    UNFRIENDLY     = { table = "Buildings", type = "BUILDING_BIG_BEN" },
    BACKWATER      = { table = "Technologies", type = "TECH_WRITING" },
    DEFENCELESS    = { table = "Technologies", type = "TECH_IRON_WORKING" },
};

-- Ordered array (never use pairs() in simulation logic).
-- fact names a value in the facts table; nil means "unknown, keep current status".
-- An ethic is active when that value is >= target.
local EthicsDefs = {
    -- DIPLOMATIC
    { id = "ALLIES", category = "DIPLOMATIC", title = "Grand Assembly",
      conditionText = "City-State allies[NEWLINE]{p}/8",
      effectText = "+1 [ICON_DIPLOMAT] Delegate[NEWLINE]+5 [ICON_CULTURE] Culture/city",
      target = 8, fact = "allies",
      building = ID("BUILDING_ETHIC_ALLIES"),
      capitalBuilding = ID("BUILDING_ETHIC_ALLIES_VOTES") },
    { id = "FRIENDS", category = "DIPLOMATIC", title = "Merchant Friends",
      conditionText = "Friendships[NEWLINE]{p}/4",
      effectText = "+15% [ICON_GOLD] trade[NEWLINE]route Gold",
      target = 4, fact = "friends",
      tradeGoldPercent = 15 },
    { id = "BORDERS", category = "DIPLOMATIC", title = "Open Harvest",
      conditionText = "Open borders[NEWLINE]{p}/4",
      effectText = "+10% [ICON_FOOD] Food/city",
      target = 4, fact = "openBorders",
      building = ID("BUILDING_ETHIC_BORDERS") },
    -- WARFARE
    { id = "UNDERDOG", category = "WARFARE", title = "Giant Slayers",
      conditionText = "Stronger enemy[NEWLINE]{p}/1",
      effectText = "+5% [ICON_STRENGTH] Combat[NEWLINE]Strength",
      target = 1, fact = "underdog",
      promotion = ID("PROMOTION_ETHIC_WAR_FERVOR") },
    { id = "LEAN", category = "WARFARE", title = "Citizen Militia",
      conditionText = "Under 10 soldiers[NEWLINE]{p}/1",
      effectText = "+5% [ICON_PRODUCTION] Production[NEWLINE]per city",
      target = 1, fact = "smallArmy",
      building = ID("BUILDING_ETHIC_LEAN") },
    { id = "SUPERPOWER", category = "WARFARE", title = "Victory Parade",
      conditionText = "Strongest military[NEWLINE]{p}/1",
      effectText = "-10% [ICON_GOLD] unit[NEWLINE]maintenance",
      target = 1, fact = "leadMight",
      maintenancePercent = 10 },
    -- SCIENCE
    { id = "MOST_SCIENCE", category = "SCIENCE", title = "Applied Science",
      conditionText = "Most Science[NEWLINE]{p}/1",
      effectText = "+5% [ICON_PRODUCTION] Production[NEWLINE]per city",
      target = 1, fact = "leadScience",
      building = ID("BUILDING_ETHIC_MOST_SCIENCE") },
    { id = "MOST_CULTURE", category = "SCIENCE", title = "Culture Merchants",
      conditionText = "Most Culture[NEWLINE]{p}/1",
      effectText = "+5% [ICON_GOLD] Gold/city",
      target = 1, fact = "leadCulture",
      building = ID("BUILDING_ETHIC_MOST_CULTURE") },
    { id = "MOST_GOLD", category = "SCIENCE", title = "World Market",
      conditionText = "Trade with all civs[NEWLINE]{p}/1",
      effectText = "+1 [ICON_INTERNATIONAL_TRADE] Trade Route",
      target = 1, fact = "tradeAll",
      capitalBuilding = ID("BUILDING_ETHIC_MOST_GOLD") },
    { id = "MOST_FAITH", category = "SCIENCE", title = "Holy Mandate",
      conditionText = "Most Faith[NEWLINE]{p}/1",
      effectText = "+1 [ICON_DIPLOMAT] Delegate",
      target = 1, fact = "leadFaith",
      capitalBuilding = ID("BUILDING_ETHIC_MOST_FAITH") },
    { id = "MOST_HAPPY", category = "SCIENCE", title = "Joyful Arts",
      conditionText = "Highest Happiness[NEWLINE]{p}/1",
      effectText = "+5% [ICON_CULTURE] Culture/city",
      target = 1, fact = "leadHappiness",
      building = ID("BUILDING_ETHIC_MOST_HAPPY") },
    { id = "MOST_TECHS", category = "SCIENCE", title = "Great Liberator",
      conditionText = "Cities liberated[NEWLINE]{p}/8",
      effectText = "+2 [ICON_INTERNATIONAL_TRADE] Trade Routes",
      target = 8, fact = "liberated",
      capitalBuilding = ID("BUILDING_ETHIC_MOST_TECHS") },
    -- CULTURAL
    { id = "LUXURIES", category = "CULTURAL", title = "Land of Plenty",
      conditionText = "Most luxuries[NEWLINE]{p}/1",
      effectText = "+4 [ICON_HAPPINESS_1] Happiness[NEWLINE]per city",
      target = 1, fact = "leadLuxuries",
      building = ID("BUILDING_ETHIC_LUXURIES") },
    { id = "WONDERS", category = "CULTURAL", title = "Marvel Markets",
      conditionText = "Most World Wonders[NEWLINE]{p}/1",
      effectText = "+10% [ICON_GOLD] Gold/city",
      target = 1, fact = "leadWonders",
      building = ID("BUILDING_ETHIC_WONDERS") },
    { id = "RADIANCE", category = "CULTURAL", title = "Beloved Culture",
      conditionText = "Civs you influence[NEWLINE]{p}/2",
      effectText = "+4 [ICON_HAPPINESS_1] Happiness[NEWLINE]per city",
      target = 2, fact = "influential",
      building = ID("BUILDING_ETHIC_RADIANCE") },
    { id = "LONG_PEACE", category = "CULTURAL", title = "Scholars' Peace",
      conditionText = "Turns at peace[NEWLINE]{p}/80",
      effectText = "+10% [ICON_RESEARCH] Science/city",
      target = 80, fact = "peaceTurns",
      building = ID("BUILDING_ETHIC_LONG_PEACE") },
    { id = "NO_CONQUEST", category = "CULTURAL", title = "Peaceful Growth",
      conditionText = "No cities conquered[NEWLINE]{p}/1",
      effectText = "+5% [ICON_FOOD] Food/city",
      target = 1, fact = "noConquest",
      building = ID("BUILDING_ETHIC_NO_CONQUEST") },
    { id = "NUKES", category = "CULTURAL", title = "Atomic Diplomacy",
      conditionText = "Most nuclear arms[NEWLINE]{p}/1",
      effectText = "+5 [ICON_INFLUENCE] City-State[NEWLINE]Influence per turn",
      target = 1, fact = "leadNukes",
      influencePerTurn = 5 },
    -- NEGATIVE
    { id = "CONQUEROR", category = "NEGATIVE", title = "Resentful Conquests",
      conditionText = "Cities annexed[NEWLINE]{p}/8",
      effectText = "-4 [ICON_HAPPINESS_4] Happiness[NEWLINE]per city",
      target = 8, fact = "annexed",
      building = ID("BUILDING_ETHIC_CONQUEROR") },
    { id = "PARIAH", category = "NEGATIVE", title = "Trade Sanctions",
      conditionText = "Civs embargoing you[NEWLINE]{p}/2",
      effectText = "-10% [ICON_GOLD] Gold/city",
      target = 2, fact = "denouncedBy",
      building = ID("BUILDING_ETHIC_PARIAH") },
    { id = "WARMONGER", category = "NEGATIVE", title = "War Famine",
      conditionText = "Major civ wars[NEWLINE]{p}/3",
      effectText = "-15% [ICON_FOOD] Food/city",
      target = 3, fact = "wars",
      building = ID("BUILDING_ETHIC_WARMONGER") },
    { id = "UNFRIENDLY", category = "NEGATIVE", title = "Diplomatic Deadlock",
      conditionText = "Unfriendly civs[NEWLINE]{p}/4",
      effectText = "+10% [ICON_CULTURE] Social[NEWLINE]Policy cost",
      target = 4, fact = "unfriendly",
      capitalBuilding = ID("BUILDING_ETHIC_UNFRIENDLY") },
    { id = "BACKWATER", category = "NEGATIVE", title = "Cultural Backwater",
      conditionText = "Fewest technologies[NEWLINE]{p}/1",
      effectText = "-10% [ICON_CULTURE] Culture/city",
      target = 1, fact = "lastTechs",
      building = ID("BUILDING_ETHIC_BACKWATER") },
    { id = "DEFENCELESS", category = "NEGATIVE", title = "Complacent Victors",
      conditionText = "War, weaker enemy[NEWLINE]{p}/1",
      effectText = "-10% [ICON_STRENGTH] Combat[NEWLINE]Strength",
      target = 1, fact = "bully",
      promotion = ID("PROMOTION_ETHIC_COMPLACENT") },
};

-- Flat effect lists, built once, so syncing does not walk every definition field
local BuildingEffects, PromotionEffects = {}, {};
for i = 1, #EthicsDefs do
    local def = EthicsDefs[i];
    if def.building then
        BuildingEffects[#BuildingEffects + 1] = { ethic = def.id, id = def.building, capitalOnly = false };
    end
    if def.capitalBuilding then
        BuildingEffects[#BuildingEffects + 1] = { ethic = def.id, id = def.capitalBuilding, capitalOnly = true };
    end
    if def.promotion then
        PromotionEffects[#PromotionEffects + 1] = { ethic = def.id, id = def.promotion };
    end
end

local function IsValidPlayer(iPlayer, pPlayer)
    if iPlayer == nil or iPlayer < 0 or iPlayer >= MAX_MAJOR_CIVS then
        return false;
    end
    if not pPlayer then
        return false;
    end
    if not pPlayer:IsAlive() or not pPlayer:IsHuman() then
        return false;
    end
    return true;
end

local function DefaultState()
    return {
        peaceTurns = 0,
        warTurns = 0,
        conqueredCities = 0,
        liberatedCities = 0,
        lastEvalTurn = -1,
        active = {},
    };
end

-- Deterministic fixed-schema serialization (Lua 5.1 safe, no pairs(), no loadstring())
-- Format: peace|war|conquered|lastEval|id1=1,id2=0,...
local function SerializeState(state)
    local activeParts = {};
    for i = 1, #EthicsDefs do
        local id = EthicsDefs[i].id;
        activeParts[i] = id .. "=" .. (state.active[id] and "1" or "0");
    end
    return string.format(
        "%d|%d|%d|%d|%d|%s",
        state.peaceTurns or 0,
        state.warTurns or 0,
        state.conqueredCities or 0,
        state.lastEvalTurn or -1,
        state.liberatedCities or 0,
        table.concat(activeParts, ",")
    );
end

local function DeserializeState(raw)
    local state = DefaultState();
    if type(raw) ~= "string" or raw == "" then
        return state;
    end
    local peace, war, conquered, lastEval, liberated, rest = string.match(
        raw, "^(%-?%d+)|(%-?%d+)|(%-?%d+)|(%-?%d+)|(%-?%d+)|(.*)$"
    );
    if peace then
        state.peaceTurns = tonumber(peace) or 0;
        state.warTurns = tonumber(war) or 0;
        state.conqueredCities = tonumber(conquered) or 0;
        state.lastEvalTurn = tonumber(lastEval) or -1;
        state.liberatedCities = tonumber(liberated) or 0;
        if rest and rest ~= "" then
            for id, val in string.gmatch(rest, "([^,=]+)=([01])") do
                state.active[id] = (val == "1");
            end
        end
    end
    return state;
end

-- ScriptData is one string shared by every mod, so only touch our tagged block.
-- No Lua-side cache: the saved string is the single source of truth on every machine.
local TAG_OPEN, TAG_CLOSE = "[ETHICS]", "[/ETHICS]";

local function SplitScriptData(raw)
    if type(raw) ~= "string" or raw == "" then return "", "", ""; end
    local a, b = string.find(raw, TAG_OPEN, 1, true);
    if a then
        local c, d = string.find(raw, TAG_CLOSE, b + 1, true);
        if c then
            return string.sub(raw, 1, a - 1), string.sub(raw, b + 1, c - 1), string.sub(raw, d + 1);
        end
    end
    return raw, "", "";
end

local function GetState(iPlayer, pPlayer)
    local _, body = SplitScriptData(pPlayer:GetScriptData());
    return DeserializeState(body);
end

local function SaveState(iPlayer, pPlayer, state)
    local before, _, after = SplitScriptData(pPlayer:GetScriptData());
    pPlayer:SetScriptData(before .. TAG_OPEN .. SerializeState(state) .. TAG_CLOSE .. after);
end

local function IsPlayerAtWar(iPlayer, pPlayer)
    local pTeam = Teams[pPlayer:GetTeam()];
    if not pTeam then return false; end
    for iOther = 0, MAX_MAJOR_CIVS - 1 do
        if iOther ~= iPlayer then
            local pOther = Players[iOther];
            if pOther and pOther:IsAlive() and pTeam:IsAtWar(pOther:GetTeam()) then
                return true;
            end
        end
    end
    return false;
end

----------------------------------------------------------------------------
-- Facts: read from synced game state, read-only, and each collector is isolated:
-- if one fails, only the ethics that depend on it freeze.
----------------------------------------------------------------------------

-- Static database lookups, built once when the script loads
local LuxuryIDs, NukeClassIDs = {}, {};
for row in GameInfo.Resources() do
    if row.ResourceClassType == "RESOURCECLASS_LUXURY" then
        LuxuryIDs[#LuxuryIDs + 1] = row.ID;
    end
end
do
    local seen = {};
    for row in GameInfo.Units() do
        local classID = ID(row.Class);
        if (row.NukeDamageLevel or -1) > 0 and classID and not seen[classID] then
            seen[classID] = true;
            NukeClassIDs[#NukeClassIDs + 1] = classID;
        end
    end
end

local function CountLuxuries(p)
    local n = 0;
    for i = 1, #LuxuryIDs do
        if p:GetNumResourceAvailable(LuxuryIDs[i], true) > 0 then n = n + 1; end
    end
    return n;
end

local function CountNukes(p)
    local n = 0;
    for i = 1, #NukeClassIDs do n = n + p:GetUnitClassCount(NukeClassIDs[i]); end
    return n;
end

local function Techs(p) return Teams[p:GetTeam()]:GetTeamTechs():GetNumTechsKnown(); end
local function Might(p) return p:GetMilitaryMight(); end

-- Living major civs other than this player and its teammates, in fixed order
local function Rivals(pPlayer)
    local list, iTeam = {}, pPlayer:GetTeam();
    for i = 0, MAX_MAJOR_CIVS - 1 do
        local p = Players[i];
        if p and p:IsAlive() and p:GetTeam() ~= iTeam then list[#list + 1] = p; end
    end
    return list;
end

-- 1 only if strictly ahead of every rival (sign = -1: strictly behind). Ties give 0.
local function Ranks(pPlayer, rivals, read, sign)
    if #rivals == 0 then return 0; end
    local mine = read(pPlayer) * sign;
    for i = 1, #rivals do
        if read(rivals[i]) * sign >= mine then return 0; end
    end
    return 1;
end

local function Leader(fact, read)
    return { fact, function(f, p) f[fact] = Ranks(p, f.rivals, read, 1); end };
end

local function Last(fact, read)
    return { fact, function(f, p) f[fact] = Ranks(p, f.rivals, read, -1); end };
end

local FactCollectors = {
    { "state", function(f, p, state)
        f.peaceTurns, f.conquered, f.liberated = state.peaceTurns, state.conqueredCities, state.liberatedCities;
        f.noConquest = state.conqueredCities == 0 and 1 or 0;
    end },
    { "annexed", function(f, p)
        -- conquered cities we currently keep and run ourselves (not puppets, not being razed)
        local n = 0;
        for pCity in p:Cities() do
            if pCity:IsOccupied() and not pCity:IsPuppet() and not pCity:IsRazing() then n = n + 1; end
        end
        f.annexed = n;
    end },
    { "minors", function(f, p)
        local iPlayer, allies = p:GetID(), 0;
        for iMinor = MAX_MAJOR_CIVS, MAX_CIV_PLAYERS - 1 do
            local pMinor = Players[iMinor];
            if pMinor and pMinor:IsAlive() and pMinor:IsMinorCiv() and pMinor:GetAlly() == iPlayer then
                allies = allies + 1;
            end
        end
        f.allies = allies;
    end },
    { "diplomacy", function(f, p)
        local iPlayer, iTeam = p:GetID(), p:GetTeam();
        local pTeam = Teams[iTeam];
        local wars, friends, denounced, borders, underdog = 0, 0, 0, 0, 0;
        local bully = 0;
        local myMight = Might(p);
        for i = 1, #f.rivals do
            local other = f.rivals[i];
            local iOther, iOtherTeam = other:GetID(), other:GetTeam();
            if pTeam:IsHasMet(iOtherTeam) then
                if pTeam:IsAtWar(iOtherTeam) then
                    wars = wars + 1;
                    if Might(other) > myMight then underdog = 1; end
                    if Might(other) < myMight then bully = 1; end
                end
                if p:IsDoF(iOther) then friends = friends + 1; end
                if other:IsDenouncedPlayer(iPlayer) then denounced = denounced + 1; end
                if Teams[iOtherTeam]:IsAllowsOpenBordersToTeam(iTeam) then borders = borders + 1; end
            end
        end
        f.wars, f.friends, f.denouncedBy, f.openBorders = wars, friends, denounced, borders;
        f.underdog, f.bully = underdog, bully;
    end },
    { "unfriendly", function(f, p)
        local pTeam, n = Teams[p:GetTeam()], 0;
        for i = 1, #f.rivals do
            local other = f.rivals[i];
            if not other:IsHuman() and pTeam:IsHasMet(other:GetTeam()) then
                local approach = p:GetApproachTowardsUsGuess(other:GetID());
                if approach == MajorCivApproachTypes.MAJOR_CIV_APPROACH_HOSTILE
                    or approach == MajorCivApproachTypes.MAJOR_CIV_APPROACH_GUARDED then
                    n = n + 1;
                end
            end
        end
        f.unfriendly = n;
    end },
    { "smallArmy", function(f, p)
        local units = 0;
        for pUnit in p:Units() do
            if pUnit:IsCombatUnit() then units = units + 1; end
        end
        f.smallArmy = units < 10 and 1 or 0;
    end },
    { "tradeAll", function(f, p)
        local reached = {};
        for _, route in ipairs(p:GetTradeRoutes()) do reached[route.ToID] = true; end
        local all = #f.rivals > 0;
        for i = 1, #f.rivals do
            if not reached[f.rivals[i]:GetID()] then all = false; end
        end
        f.tradeAll = all and 1 or 0;
    end },
    { "influential", function(f, p) f.influential = p:GetNumCivsInfluentialOn(); end },
    Leader("leadScience",   function(p) return p:GetScience(); end),
    Leader("leadCulture",   function(p) return p:GetTotalJONSCulturePerTurn(); end),
    Leader("leadFaith",     function(p) return p:GetTotalFaithPerTurn(); end),
    Leader("leadHappiness", function(p) return p:GetExcessHappiness(); end),
    Leader("leadLuxuries",  CountLuxuries),
    Leader("leadWonders",   function(p) return p:GetNumWorldWonders(); end),
    Leader("leadNukes",     CountNukes),
    Leader("leadMight",     Might),
    Last("lastTechs",       Techs),
};

local reported = {}; -- log each failure once, never every turn
local function ReportOnce(key, err)
    if not reported[key] then
        reported[key] = true;
        print("Ethics: " .. key .. " failed: " .. tostring(err));
    end
end

local function GatherFacts(pPlayer, state)
    local facts = { rivals = Rivals(pPlayer) };
    for i = 1, #FactCollectors do
        local entry = FactCollectors[i];
        local ok, err = pcall(entry[2], facts, pPlayer, state);
        if not ok then ReportOnce("fact " .. entry[1], err); end
    end
    return facts;
end

local function Measure(def, facts)
    local value = facts[def.fact];
    if type(value) == "number" then return value; end
    return nil;
end

----------------------------------------------------------------------------
-- Effects
----------------------------------------------------------------------------
local function SyncAllEffectsForCity(pCity, state)
    if not pCity or not state then return; end
    local bCapital = pCity:IsCapital();
    for i = 1, #BuildingEffects do
        local effect = BuildingEffects[i];
        local count = (state.active[effect.ethic] == true and (bCapital or not effect.capitalOnly)) and 1 or 0;
        if pCity:GetNumRealBuilding(effect.id) ~= count then
            pCity:SetNumRealBuilding(effect.id, count);
        end
    end
end

local function SyncAllEffectsForUnit(pUnit, state)
    if not pUnit or not state or not pUnit:IsCombatUnit() then return; end
    for i = 1, #PromotionEffects do
        local effect = PromotionEffects[i];
        local bActive = state.active[effect.ethic] == true;
        if pUnit:IsHasPromotion(effect.id) ~= bActive then
            pUnit:SetHasPromotion(effect.id, bActive);
        end
    end
end

-- Idempotent: only writes what differs, so it also repairs gifted cities/units,
-- moved capitals and anything missed earlier.
local function SyncEmpire(pPlayer, state)
    for pCity in pPlayer:Cities() do
        SyncAllEffectsForCity(pCity, state);
    end
    for pUnit in pPlayer:Units() do
        SyncAllEffectsForUnit(pUnit, state);
    end
end

local function BuildSnapshot(pPlayer, state, facts)
    local items = {};
    facts = facts or GatherFacts(pPlayer, state);
    for i = 1, #EthicsDefs do
        local def = EthicsDefs[i];
        local progress = Measure(def, facts) or 0;
        items[i] = {
            id = def.id,
            icon = EthicsIcons[def.id],
            category = def.category,
            title = def.title,
            conditionText = def.conditionText,
            effectText = def.effectText,
            progress = progress,
            target = def.target,
            active = state.active[def.id] == true,
        };
    end
    return {
        interval = EthicsConfig.EVAL_INTERVAL,
        lastEvalTurn = state.lastEvalTurn,
        peaceTurns = state.peaceTurns,
        warTurns = state.warTurns,
        conqueredCities = state.conqueredCities,
        categories = EthicsConfig.CATEGORIES,
        items = items,
    };
end

-- Effects with no database column. Runs from PlayerDoTurn, so every machine applies them.
local function ApplyTurnEffects(iPlayer, pPlayer, state)
    local tradePercent, influence, upkeep = 0, 0, 0;
    for i = 1, #EthicsDefs do
        local def = EthicsDefs[i];
        if state.active[def.id] then
            tradePercent = tradePercent + (def.tradeGoldPercent or 0);
            influence = influence + (def.influencePerTurn or 0);
            upkeep = upkeep + (def.maintenancePercent or 0);
        end
    end
    if upkeep > 0 then -- hand part of the unit upkeep back as Gold
        pPlayer:ChangeGold(math.floor(pPlayer:CalculateUnitCost() * upkeep / 100));
    end
    if tradePercent > 0 then
        local total = 0; -- FromGPT is our own route income, in hundredths of Gold
        for _, route in ipairs(pPlayer:GetTradeRoutes()) do
            total = total + (route.FromGPT or 0);
        end
        pPlayer:ChangeGold(math.floor(total * tradePercent / 10000));
    end
    if influence > 0 then
        local pTeam = Teams[pPlayer:GetTeam()];
        for iMinor = MAX_MAJOR_CIVS, MAX_CIV_PLAYERS - 1 do
            local pMinor = Players[iMinor];
            if pMinor and pMinor:IsAlive() and pMinor:IsMinorCiv()
                and pTeam:IsHasMet(pMinor:GetTeam()) and not pTeam:IsAtWar(pMinor:GetTeam()) then
                pMinor:ChangeMinorCivFriendshipWithMajor(iPlayer, influence);
            end
        end
    end
end

local function OnPlayerDoTurn(iPlayer)
    local pPlayer = (iPlayer ~= nil) and Players[iPlayer] or nil;
    if not IsValidPlayer(iPlayer, pPlayer) then return; end

    local state = GetState(iPlayer, pPlayer);
    if IsPlayerAtWar(iPlayer, pPlayer) then
        state.warTurns = state.warTurns + 1;
        state.peaceTurns = 0;
    else
        state.peaceTurns = state.peaceTurns + 1;
        state.warTurns = 0;
    end

    local facts = nil; -- only gathered on check turns
    local iTurn = Game.GetGameTurn();
    local interval = math.max(1, math.floor(tonumber(EthicsConfig.EVAL_INTERVAL) or 5));
    if iTurn % interval == 0 then
        state.lastEvalTurn = iTurn;
        facts = GatherFacts(pPlayer, state);
        for i = 1, #EthicsDefs do
            local def = EthicsDefs[i];
            local value = Measure(def, facts);
            if value then
                state.active[def.id] = (value >= def.target);
            end
        end
    end

    SaveState(iPlayer, pPlayer, state);
    SyncEmpire(pPlayer, state);
    ApplyTurnEffects(iPlayer, pPlayer, state);
    -- ethics only change on check turns; the screen asks for fresh figures when opened
    if facts and iPlayer == Game.GetActivePlayer() then
        LuaEvents.EthicsStateUpdated(iPlayer, BuildSnapshot(pPlayer, state, facts));
    end
end

local function OnCityFounded(iPlayer, iCityX, iCityY)
    local pPlayer = (iPlayer ~= nil) and Players[iPlayer] or nil;
    if not IsValidPlayer(iPlayer, pPlayer) then return; end
    local pPlot = Map.GetPlot(iCityX, iCityY);
    local pCity = pPlot and pPlot:GetPlotCity() or nil;
    if pCity then
        SyncAllEffectsForCity(pCity, GetState(iPlayer, pPlayer));
    end
end

local function OnCityCaptureComplete(iOldOwner, bIsCapital, iX, iY, iNewOwner, iPop, bConquest)
    local pNewOwner = (iNewOwner ~= nil) and Players[iNewOwner] or nil;
    if IsValidPlayer(iNewOwner, pNewOwner) then
        local state = GetState(iNewOwner, pNewOwner);
        local pPlot = Map.GetPlot(iX, iY);
        local pCity = pPlot and pPlot:GetPlotCity() or nil;
        local retaken = pCity and pCity:GetOriginalOwner() == iNewOwner;
        if bConquest and not retaken then
            state.conqueredCities = state.conqueredCities + 1;
            SaveState(iNewOwner, pNewOwner, state);
        end
        SyncEmpire(pNewOwner, state);
    end
    -- the loser's capital may have moved
    local pOldOwner = (iOldOwner ~= nil) and Players[iOldOwner] or nil;
    if IsValidPlayer(iOldOwner, pOldOwner) then
        local state = GetState(iOldOwner, pOldOwner);
        -- Liberation: we hand a city, not by conquest, back to its original owner
        local pPlot = Map.GetPlot(iX, iY);
        local pCity = pPlot and pPlot:GetPlotCity() or nil;
        if not bConquest and iNewOwner ~= iOldOwner and pCity and pCity:GetOriginalOwner() == iNewOwner then
            state.liberatedCities = state.liberatedCities + 1;
            SaveState(iOldOwner, pOldOwner, state);
        end
        SyncEmpire(pOldOwner, state);
    end
end

-- GameEvents run identically on every machine; Events.SerialEvent* are local
-- graphics events and must never change game state.
local function OnCityTrained(iPlayer, iCityID, iUnitID)
    local pPlayer = (iPlayer ~= nil) and Players[iPlayer] or nil;
    if not IsValidPlayer(iPlayer, pPlayer) then return; end
    local pUnit = (iUnitID ~= nil) and pPlayer:GetUnitByID(iUnitID) or nil;
    if pUnit then
        SyncAllEffectsForUnit(pUnit, GetState(iPlayer, pPlayer));
    end
end

local function Safe(name, fn)
    return function(...)
        local ok, err = pcall(fn, ...);
        if not ok then print("Ethics: error in " .. name .. ": " .. tostring(err)); end
    end
end

GameEvents.PlayerDoTurn.Add(Safe("PlayerDoTurn", OnPlayerDoTurn));
GameEvents.PlayerCityFounded.Add(Safe("PlayerCityFounded", OnCityFounded));
GameEvents.CityCaptureComplete.Add(Safe("CityCaptureComplete", OnCityCaptureComplete));
GameEvents.CityTrained.Add(Safe("CityTrained", OnCityTrained));

LuaEvents.EthicsRequestState.Add(Safe("EthicsRequestState", function()
    local iActive = Game.GetActivePlayer();
    local pPlayer = (iActive ~= nil) and Players[iActive] or nil;
    if IsValidPlayer(iActive, pPlayer) then
        LuaEvents.EthicsStateUpdated(iActive, BuildSnapshot(pPlayer, GetState(iActive, pPlayer)));
    end
end));