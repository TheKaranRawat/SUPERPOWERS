--------------------------------------------------------------------
-- CorruptionRevolt (Civ V BNW)
-- Uses CorruptionLib to get a player's empire-wide corruption.
-- Every CheckInterval turns, if corruption > CorruptionLimit, a
-- configurable number of the player's conquered/acquired cities revert
-- to their original owners (dead civs included). Humans get a warning
-- the turn before.
--------------------------------------------------------------------

include("CorruptionLib")
local C = CorruptionLib

local CFG = {
    CheckInterval      = 20,
    CorruptionLimit    = 60,     -- revolt if corruption is strictly greater than this
    WarnOneTurnBefore  = true,   -- warning notification (humans only)

    -- Who can have cities revolt (independent of CorruptionLib.AFFECT_AI)
    RevoltForHumans    = true,
    RevoltForAI        = true,

    IncludeCityStates  = false,  -- may city-states be restored as owners?
    ProtectCapitals    = true,
    ProtectLastCity    = true,
    StopWhenBelowLimit = false,  -- true: stop flipping once corruption drops to the limit
    Debug              = false,

    -- How many cities flip per revolt (computed from the player's city count
    -- BEFORE any flips, using integer math, so it is deterministic)
    FlipPercent        = 25,     -- % of the player's cities that flip (rounded down)
    MinFlips           = 1,      -- never fewer than this (if enough eligible cities exist)
    MaxFlips           = 4,      -- never more than this (0 = no maximum)
    FlipOrder          = "DISTANCE",  -- "DISTANCE" = farthest from capital first, "ID" = lowest city ID first

    -- Garrison for the restored owner
    GrantUnits         = true,
    GarrisonSlots = {            -- arrays only (deterministic iteration)
        { Classes = { "UNITCOMBAT_MELEE", "UNITCOMBAT_GUN" }, Count = 2 },
        { Classes = { "UNITCOMBAT_ARCHER" },                  Count = 1 },
    },
    FortifyGarrison    = true,

    WarningText    = "Murmurs of a revolt are taking place due to your oppression. Up to %d city(ies) may break away next turn!",
    WarningSummary = "Revolt brewing",
    RevoltText     = "%s has revolted against your oppressive rule and returned to %s!",
    RevoltSummary  = "City revolted",
    RegainText     = "%s has risen up and returned to your control!",
    RegainSummary  = "City regained",
}

local lastProcessed = {}   -- [playerID] = turn; per-session guard only, not game state
local unitCache = nil

local function dbg(msg) if CFG.Debug then print("[CorruptionRevolt] " .. tostring(msg)) end end

--------------------------------------------------------------------
-- Who is affected
--------------------------------------------------------------------
local function IsRevoltTarget(pPlayer)
    if pPlayer == nil then return false end
    if not pPlayer:IsMajorCiv() then return false end   -- excludes minors and barbarians
    if not pPlayer:IsAlive() then return false end
    if pPlayer:IsHuman() then return CFG.RevoltForHumans == true end
    return CFG.RevoltForAI == true
end

--------------------------------------------------------------------
-- Eligibility
--------------------------------------------------------------------
local function IsEligible(pPlayer, pCity)
    local owner = pPlayer:GetID()
    local orig = pCity:GetOriginalOwner()
    if orig == owner or orig < 0 then return false end

    local pOrig = Players[orig]
    if pOrig == nil or pOrig:IsBarbarian() then return false end
    if pOrig:IsMinorCiv() and not CFG.IncludeCityStates then return false end

    if CFG.ProtectCapitals and pCity:IsCapital() then return false end
    if CFG.ProtectLastCity and pPlayer:GetNumCities() <= 1 then return false end
    return true
end

local function CollectRebels(pPlayer)
    local pCap = pPlayer:GetCapitalCity()
    local capX, capY = -1, -1
    if pCap then capX, capY = pCap:GetX(), pCap:GetY() end

    local list = {}
    for pCity in pPlayer:Cities() do
        if IsEligible(pPlayer, pCity) then
            local dist = 0
            if CFG.FlipOrder == "DISTANCE" and pCap then
                dist = Map.PlotDistance(pCity:GetX(), pCity:GetY(), capX, capY)
            end
            list[#list + 1] = { ID = pCity:GetID(), Dist = dist }
        end
    end

    -- Total order: distance (desc), then city ID (asc). No ties, so the result
    -- is identical on every machine.
    table.sort(list, function(a, b)
        if a.Dist ~= b.Dist then return a.Dist > b.Dist end
        return a.ID < b.ID
    end)

    local ids = {}
    for i, e in ipairs(list) do ids[i] = e.ID end   -- IDs, not objects (objects go invalid after flips)
    return ids
end

local function GetFlipCount(pPlayer, eligibleCount)
    local count = math.floor(pPlayer:GetNumCities() * CFG.FlipPercent / 100)
    if count < CFG.MinFlips then count = CFG.MinFlips end
    if CFG.MaxFlips > 0 and count > CFG.MaxFlips then count = CFG.MaxFlips end  -- max wins if Min > Max
    if count > eligibleCount then count = eligibleCount end
    return count
end

--------------------------------------------------------------------
-- Garrison
--------------------------------------------------------------------
local function BuildUnitCache()
    unitCache = {}
    for row in GameInfo.Units() do
        local strength = math.max(row.Combat or 0, row.RangedCombat or 0)
        if row.Domain == "DOMAIN_LAND" and row.CombatClass and strength > 0 then
            unitCache[#unitCache + 1] = { ID = row.ID, Class = row.CombatClass, Strength = strength }
        end
    end
    table.sort(unitCache, function(a, b) return a.ID < b.ID end)
end

local function PickBestUnit(pCity, classes)
    if not unitCache then BuildUnitCache() end
    local set = {}
    for _, cls in ipairs(classes) do set[cls] = true end

    local bestID, bestStrength = nil, -1
    for _, u in ipairs(unitCache) do
        if set[u.Class] and u.Strength > bestStrength then
            -- CanTrain respects tech, resources, uniques and obsolescence
            local ok, can = pcall(pCity.CanTrain, pCity, u.ID, false, false, true, false)
            if ok and can then bestID, bestStrength = u.ID, u.Strength end
        end
    end
    return bestID
end

local function GrantGarrison(pNewOwner, pCity)
    if not CFG.GrantUnits then return end
    local x, y = pCity:GetX(), pCity:GetY()
    for _, slot in ipairs(CFG.GarrisonSlots) do
        local unitID = PickBestUnit(pCity, slot.Classes)
        if unitID then
            for _ = 1, slot.Count do
                local pUnit = pNewOwner:InitUnit(unitID, x, y)
                if pUnit and CFG.FortifyGarrison then
                    pcall(pUnit.PushMission, pUnit, GameInfoTypes.MISSION_FORTIFY)
                end
            end
        else
            dbg("No trainable unit for a slot at " .. x .. "," .. y)
        end
    end
end

--------------------------------------------------------------------
-- Flip
--------------------------------------------------------------------
local function FlipCity(pOldOwner, pCity)
    local pNew = Players[pCity:GetOriginalOwner()]
    local plot = pCity:Plot()
    local x, y = pCity:GetX(), pCity:GetY()
    local name = Locale.ConvertTextKey(pCity:GetNameKey())

    -- Resurrect dead civs (API may vary; protected by pcall)
    if not pNew:IsAlive() and pNew.SetAlive then
        pcall(pNew.SetAlive, pNew, true)
    end

    pNew:AcquireCity(pCity, false, true)   -- pCity is invalid after this

    local pFlipped = plot:GetPlotCity()
    if not pFlipped or pFlipped:GetOwner() ~= pNew:GetID() then
        print("[CorruptionRevolt] Flip failed for " .. name)
        return false
    end

    if not pNew:GetCapitalCity() then
        pcall(pNew.SetCapitalCity, pNew, pFlipped)
    end

    GrantGarrison(pNew, pFlipped)

    if pOldOwner:IsHuman() then
        pOldOwner:AddNotification(NotificationTypes.NOTIFICATION_GENERIC,
            string.format(CFG.RevoltText, name, Locale.ConvertTextKey(pNew:GetCivilizationShortDescriptionKey())),
            CFG.RevoltSummary, x, y)
    end
    if pNew:IsHuman() then
        pNew:AddNotification(NotificationTypes.NOTIFICATION_GENERIC,
            string.format(CFG.RegainText, name), CFG.RegainSummary, x, y)
    end
    return true
end

--------------------------------------------------------------------
-- Turn hook
--------------------------------------------------------------------
local function OnPlayerDoTurn(iPlayer)
    if not C.IsMajorSlot(iPlayer) then return end   -- cheap ID filter, no player queries
    local turn = Game.GetGameTurn()
    if turn <= 0 or lastProcessed[iPlayer] == turn then return end

    local isRevoltTurn = (turn % CFG.CheckInterval == 0)
    local isWarnTurn   = CFG.WarnOneTurnBefore and ((turn + 1) % CFG.CheckInterval == 0)
    if not (isRevoltTurn or isWarnTurn) then return end

    local pPlayer = Players[iPlayer]
    if not IsRevoltTarget(pPlayer) then return end
    lastProcessed[iPlayer] = turn

    local corruption = C.GetCorruptionForPlayer(pPlayer)
    if corruption <= CFG.CorruptionLimit then return end

    local rebels = CollectRebels(pPlayer)
    if #rebels == 0 then return end

    local flipTarget = GetFlipCount(pPlayer, #rebels)
    if flipTarget <= 0 then return end

    if isWarnTurn then
        if pPlayer:IsHuman() then
            pPlayer:AddNotification(NotificationTypes.NOTIFICATION_GENERIC,
                string.format(CFG.WarningText, flipTarget), CFG.WarningSummary)
        end
        return
    end

    local flips = 0
    for _, cityID in ipairs(rebels) do
        if flips >= flipTarget then break end
        if CFG.StopWhenBelowLimit and C.GetCorruptionForPlayer(pPlayer) <= CFG.CorruptionLimit then break end

        local pCity = pPlayer:GetCityByID(cityID)
        if pCity and IsEligible(pPlayer, pCity) then
            local ok, result = pcall(FlipCity, pPlayer, pCity)
            if ok and result then flips = flips + 1
            elseif not ok then print("[CorruptionRevolt] Error: " .. tostring(result)) end
        end
    end
end

GameEvents.PlayerDoTurn.Add(OnPlayerDoTurn)
print("[CorruptionRevolt] loaded")