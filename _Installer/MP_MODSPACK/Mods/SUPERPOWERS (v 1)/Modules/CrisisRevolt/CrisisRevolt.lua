--------------------------------------------------------------------
-- CorruptionRevolt (Civ V BNW)
-- Uses CorruptionLib to get a player's empire-wide corruption.
-- Every CheckInterval turns, if corruption > CorruptionLimit, a
-- configurable number of the player's conquered/acquired cities revert
-- to their original owners (dead civs included). Humans get a warning
-- the turn before. Cities held for ImmuneAfterTurns can no longer revolt.
--
-- When a city is liberated, all units of other players on the city tile
-- are removed. A revived civ / city-state starts at peace.
--
-- Multiplayer: every decision uses only synced game state. No local
-- session state, no active-player checks, no random numbers, and every
-- order-sensitive list is explicitly sorted.
--------------------------------------------------------------------

include("CorruptionLib")
local C = CorruptionLib

local CFG = {
    CheckInterval      = 20,
    CorruptionLimit    = 75,     -- revolt if corruption is strictly greater than this
    WarnOneTurnBefore  = true,   -- warning notification (humans only)

    -- Who can have cities revolt (CorruptionLib.AFFECT_HUMANS / AFFECT_AI must also allow it)
    RevoltForHumans    = true,
    RevoltForAI        = true,
    AILimitMultiplier  = 0.7,    -- AI revolt limit = CorruptionLimit x this (below 1 = AI revolts sooner)

    IncludeCityStates  = true,  -- may city-states be restored as owners?
    ProtectCapitals    = true,
    ProtectLastCity    = true,
    ImmuneAfterTurns   = 150,    -- cities held this many turns can no longer revolt (0 = disabled)
    StopWhenBelowLimit = true,  -- true: stop flipping once corruption drops to the limit
    Debug              = true,

    -- How many cities flip per revolt (computed from the player's city count
    -- BEFORE any flips, using integer math, so it is deterministic)
    FlipPercent        = 15,     -- % of the player's cities that flip (rounded down)
    MinFlips           = 1,      -- never fewer than this (if enough eligible cities exist)
    MaxFlips           = 2,      -- never more than this (0 = no maximum)
    FlipOrder          = "DISTANCE",  -- "DISTANCE" = farthest from capital first, "ID" = lowest city ID first

    -- Liberation cleanup
    RemoveForeignUnits = true,   -- delete other players' units on the liberated city tile
    PeaceOnRevival     = true,   -- a revived civ / city-state is at peace with everyone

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

local unitCache = nil   -- derived only from the game database, identical on all machines

local function dbg(msg) if CFG.Debug then print("[CorruptionRevolt] " .. tostring(msg)) end end

-- Runs one post-flip step so that a failure in it does not skip the others
local function SafeStep(label, fn, ...)
    local ok, err = pcall(fn, ...)
    if not ok then print("[CorruptionRevolt] Error (" .. label .. "): " .. tostring(err)) end
end

--------------------------------------------------------------------
-- Who is affected
--------------------------------------------------------------------
local function IsRevoltTarget(pPlayer)
    if not C.IsAffected(pPlayer) then return false end  -- alive major civ with corruption enabled
    if pPlayer:IsHuman() then return CFG.RevoltForHumans == true end
    return CFG.RevoltForAI == true
end

--------------------------------------------------------------------
-- Revolt limit: scaled by a configurable multiplier for AI players
--------------------------------------------------------------------
local function GetRevoltLimit(pPlayer)
    if pPlayer:IsHuman() then return CFG.CorruptionLimit end
    -- small epsilon so float error can't drop a whole number by 1
    return math.floor(CFG.CorruptionLimit * CFG.AILimitMultiplier + 0.000001)
end

--------------------------------------------------------------------
-- Eligibility
--------------------------------------------------------------------
-- turnsAhead: 0 on a revolt turn, 1 when predicting from the warning turn
local function IsEligible(pPlayer, pCity, turnsAhead)
    local owner = pPlayer:GetID()
    local orig = pCity:GetOriginalOwner()
    if orig == owner or orig < 0 then return false end

    if CFG.ImmuneAfterTurns > 0 then
        local held = Game.GetGameTurn() + (turnsAhead or 0) - pCity:GetGameTurnAcquired()
        if held >= CFG.ImmuneAfterTurns then return false end
    end

    local pOrig = Players[orig]
    if pOrig == nil or pOrig:IsBarbarian() then return false end
    if pOrig:IsMinorCiv() and not CFG.IncludeCityStates then return false end

    if CFG.ProtectCapitals and pCity:IsCapital() then return false end
    if CFG.ProtectLastCity and pPlayer:GetNumCities() <= 1 then return false end
    return true
end

local function CollectRebels(pPlayer, turnsAhead)
    local pCap = pPlayer:GetCapitalCity()
    local capX, capY = -1, -1
    if pCap then capX, capY = pCap:GetX(), pCap:GetY() end

    local list = {}
    for pCity in pPlayer:Cities() do
        if IsEligible(pPlayer, pCity, turnsAhead) then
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
-- Foreign units
--------------------------------------------------------------------
-- Returns { Owner, ID } pairs rather than unit objects, so units can still be
-- found if the game moves them off the tile during the flip.
local function GetForeignUnits(plot, keepOwner)
    local list = {}
    for i = 0, plot:GetNumUnits() - 1 do
        local pUnit = plot:GetUnit(i)
        if pUnit and pUnit:GetOwner() ~= keepOwner then
            list[#list + 1] = { Owner = pUnit:GetOwner(), ID = pUnit:GetID() }
        end
    end
    table.sort(list, function(a, b)
        if a.Owner ~= b.Owner then return a.Owner < b.Owner end
        return a.ID < b.ID
    end)
    return list
end

local function KillUnits(list)
    for _, e in ipairs(list) do
        local pOwner = Players[e.Owner]
        -- may already be gone (e.g. cargo of a carrier killed earlier)
        local pUnit = pOwner and pOwner:GetUnitByID(e.ID)
        if pUnit then pUnit:Kill(false, -1) end
    end
end

--------------------------------------------------------------------
-- Peace for revived civs / city-states
--------------------------------------------------------------------
local function EnforcePeace(pRevived)
    local revivedID = pRevived:GetID()
    local teamID = pRevived:GetTeam()
    local pTeam = Teams[teamID]

    -- Team games: if a teammate survived, the wars are theirs too. Leave them.
    for i = 0, GameDefines.MAX_CIV_PLAYERS - 1 do
        local p = Players[i]
        if p and i ~= revivedID and p:IsAlive() and p:GetTeam() == teamID then return end
    end

    local seen = {}   -- lookup only, never iterated
    for i = 0, GameDefines.MAX_CIV_PLAYERS - 1 do
        local p = Players[i]
        if p and p:IsAlive() and not p:IsBarbarian() then
            local otherTeam = p:GetTeam()
            if otherTeam ~= teamID and not seen[otherTeam] then
                seen[otherTeam] = true
                if pTeam:IsAtWar(otherTeam) then
                    pTeam:MakePeace(otherTeam)
                    if pTeam:IsAtWar(otherTeam) then
                        print("[CorruptionRevolt] Could not make peace between teams " .. teamID .. " and " .. otherTeam)
                    else
                        dbg("Peace enforced between teams " .. teamID .. " and " .. otherTeam)
                    end
                end
            end
        end
    end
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
    local newID = pNew:GetID()
    local plot = pCity:Plot()
    local x, y = pCity:GetX(), pCity:GetY()
    local name = Locale.ConvertTextKey(pCity:GetNameKey())   -- display only

    -- Record these BEFORE anything changes
    local wasDead = not pNew:IsAlive()
    local foreignUnits = CFG.RemoveForeignUnits and GetForeignUnits(plot, newID) or {}

    -- Resurrect dead civs (API may vary; protected by pcall)
    if wasDead and pNew.SetAlive then
        pcall(pNew.SetAlive, pNew, true)
    end

    pNew:AcquireCity(pCity, false, true)   -- pCity is invalid after this

    local pFlipped = plot:GetPlotCity()
    if not pFlipped or pFlipped:GetOwner() ~= newID then
        print("[CorruptionRevolt] Flip failed for " .. name)
        return false   -- no units are deleted if the flip did not happen
    end

    if not pNew:GetCapitalCity() then
        pcall(pNew.SetCapitalCity, pNew, pFlipped)
    end

    if wasDead and CFG.PeaceOnRevival then
        SafeStep("peace", EnforcePeace, pNew)
    end

    if CFG.RemoveForeignUnits then
        SafeStep("remove units", function()
            KillUnits(foreignUnits)
            KillUnits(GetForeignUnits(plot, newID))   -- anything still on the tile
        end)
    end

    SafeStep("garrison", GrantGarrison, pNew, pFlipped)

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
    if turn <= 0 then return end

    local isRevoltTurn = (turn % CFG.CheckInterval == 0)
    local isWarnTurn   = CFG.WarnOneTurnBefore and ((turn + 1) % CFG.CheckInterval == 0)
    if not (isRevoltTurn or isWarnTurn) then return end

    local pPlayer = Players[iPlayer]
    if not IsRevoltTarget(pPlayer) then return end

    local corruption = C.GetCorruptionForPlayer(pPlayer)
    if corruption <= GetRevoltLimit(pPlayer) then return end

    local rebels = CollectRebels(pPlayer, isRevoltTurn and 0 or 1)
    if #rebels == 0 then return end

    local flipTarget = GetFlipCount(pPlayer, #rebels)
    if flipTarget <= 0 then return end

    -- Revolt takes priority if both are true (only possible when CheckInterval is 1)
    if not isRevoltTurn then
        if pPlayer:IsHuman() then
            pPlayer:AddNotification(NotificationTypes.NOTIFICATION_GENERIC,
                string.format(CFG.WarningText, flipTarget), CFG.WarningSummary)
        end

                -- Group the expected rebels by the civ they would return to (order stays deterministic)
        local owners, groups = {}, {}
        for i = 1, flipTarget do
            local pCity = pPlayer:GetCityByID(rebels[i])
            if pCity then
                local orig = pCity:GetOriginalOwner()
                if not groups[orig] then
                    groups[orig] = { count = 0, x = pCity:GetX(), y = pCity:GetY() }
                    owners[#owners + 1] = orig
                end
                groups[orig].count = groups[orig].count + 1
            end
        end

        -- One banner per destination civ
        for _, orig in ipairs(owners) do
            local g = groups[orig]
            local what = g.count == 1 and "{CITY}" or (g.count .. " cities")
            SafeStep("warning banner", LuaEvents.EventBanner_Post, {
                title = "Revolt Brewing",
                desc  = "Unrest grips " .. what .. " under {LEFT_CIV}, with calls to return to {RIGHT_CIV}.",
                icon  = { unit = "UNIT_MUSKETMAN" },
                leftCiv = iPlayer, rightCiv = orig,
                plot = { x = g.x, y = g.y },
            })
        end
        return
    end

    --[[
    if not isRevoltTurn then
        if pPlayer:IsHuman() then
            pPlayer:AddNotification(NotificationTypes.NOTIFICATION_GENERIC,
                string.format(CFG.WarningText, flipTarget), CFG.WarningSummary)
        end
        return
    end
    ]]--
    

    local flips = 0
    for _, cityID in ipairs(rebels) do
        if flips >= flipTarget then break end
        if CFG.StopWhenBelowLimit and C.GetCorruptionForPlayer(pPlayer) <= GetRevoltLimit(pPlayer) then break end

        local pCity = pPlayer:GetCityByID(cityID)
        if pCity and IsEligible(pPlayer, pCity, 0) then
            local ok, result = pcall(FlipCity, pPlayer, pCity)
            if ok and result then flips = flips + 1
            elseif not ok then print("[CorruptionRevolt] Error: " .. tostring(result)) end
        end
    end
end

GameEvents.PlayerDoTurn.Add(OnPlayerDoTurn)
print("[CorruptionRevolt] loaded")