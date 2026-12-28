--------------------------------------------------------------------
-- CorruptionRevolt (Civ V BNW)
-- Uses CorruptionLib to get a player's empire-wide corruption.
-- Every CheckInterval turns, if corruption > CorruptionLimit, a
-- configurable number of the player's conquered/acquired cities revert
-- to their original owners (dead civs included). Optionally, cities the
-- player founded can revolt too: they go over to the barbarians as an
-- un-puppeted, occupied city with a Courthouse, the Conqueror order
-- building, no resistance, a garrison, and razing stopped. Humans get a warning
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
if not (C and C.IsMajorSlot and C.IsAffected and C.GetCorruptionForPlayer) then
    print("[CorruptionRevolt] CorruptionLib is missing or incomplete, script disabled")
    return
end

local CFG = {
    CheckInterval      = 30,
    CorruptionLimit    = 60,     -- revolt if corruption is strictly greater than this
    WarnOneTurnBefore  = true,   -- warning notification (humans only)

    -- Who can have cities revolt (CorruptionLib.AFFECT_HUMANS / AFFECT_AI must also allow it)
    RevoltForHumans    = true,
    RevoltForAI        = true,
    AILimitMultiplier  = 0.9,    -- AI revolt limit = CorruptionLimit x this (below 1 = AI revolts sooner)

    -- Can cities the player FOUNDED revolt (to the barbarians)?
    -- "OFF" = never, "HUMANS" = human players only, "AI" = AI only, "BOTH" = everyone
    -- (RevoltForHumans / RevoltForAI above must also allow that player)
    FoundedCityRevolts = "AI",
    BarbarianBuildings = {       -- free buildings in a city that goes to the barbarians
        "BUILDING_COURTHOUSE", "BUILDING_CONQUEROR_ORDER",
    },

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
    BarbarianText  = "%s has revolted against your oppressive rule and fallen to the barbarians!",
}

-- Bad settings are reported and made harmless instead of erroring every turn
do
    local function fix(key, valid, fallback)
        if not valid(CFG[key]) then
            print("[CorruptionRevolt] Bad setting " .. key .. " = " .. tostring(CFG[key]) .. ", using " .. tostring(fallback))
            CFG[key] = fallback
        end
    end
    local function atLeast(min)
        return function(v) return type(v) == "number" and v >= min end
    end
    local function whole(v) return type(v) == "number" and v >= 1 and v % 1 == 0 end
    fix("CheckInterval", whole, 20)
    fix("CorruptionLimit", atLeast(0), 60)
    fix("AILimitMultiplier", atLeast(0), 0.6)
    fix("ImmuneAfterTurns", atLeast(0), 150)
    fix("FlipPercent", atLeast(0), 15)
    fix("MinFlips", atLeast(0), 1)
    fix("MaxFlips", atLeast(0), 2)
    fix("FoundedCityRevolts", function(v)
        return v == "OFF" or v == "HUMANS" or v == "AI" or v == "BOTH"
    end, "OFF")
end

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

local function FoundedCanRevolt(pPlayer)
    local mode = CFG.FoundedCityRevolts
    if mode == "BOTH" then return true end
    if pPlayer:IsHuman() then return mode == "HUMANS" end
    return mode == "AI"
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
    if orig < 0 then return false end
    local founded = (orig == owner)
    if founded and not FoundedCanRevolt(pPlayer) then return false end

    if CFG.ImmuneAfterTurns > 0 then
        local held = Game.GetGameTurn() + (turnsAhead or 0) - pCity:GetGameTurnAcquired()
        if held >= CFG.ImmuneAfterTurns then return false end
    end

    if not founded then
        local pOrig = Players[orig]
        if pOrig == nil or pOrig:IsBarbarian() then return false end
        if pOrig:IsMinorCiv() and not CFG.IncludeCityStates then return false end
    end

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

-- One entry per garrison slot: what pCity's current owner could train there
local function PickGarrison(pCity)
    local picks = {}
    if not CFG.GrantUnits then return picks end
    for _, slot in ipairs(CFG.GarrisonSlots) do
        local unitID = PickBestUnit(pCity, slot.Classes)
        if unitID then
            picks[#picks + 1] = { ID = unitID, Count = slot.Count }
        else
            dbg("No trainable unit for a slot at " .. pCity:GetX() .. "," .. pCity:GetY())
        end
    end
    return picks
end

local function SpawnGarrison(pNewOwner, x, y, picks)
    for _, pick in ipairs(picks) do
        for _ = 1, pick.Count do
            local pUnit = pNewOwner:InitUnit(pick.ID, x, y)
            if pUnit and CFG.FortifyGarrison then
                pcall(pUnit.PushMission, pUnit, GameInfoTypes.MISSION_FORTIFY)
            end
        end
    end
end

local function GrantGarrison(pNewOwner, pCity)
    SpawnGarrison(pNewOwner, pCity:GetX(), pCity:GetY(), PickGarrison(pCity))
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

    SafeStep("notify", function()
        if pOldOwner:IsHuman() then
            pOldOwner:AddNotification(NotificationTypes.NOTIFICATION_GENERIC,
                string.format(CFG.RevoltText, name, Locale.ConvertTextKey(pNew:GetCivilizationShortDescriptionKey())),
                CFG.RevoltSummary, x, y)
        end
        if pNew:IsHuman() then
            pNew:AddNotification(NotificationTypes.NOTIFICATION_GENERIC,
                string.format(CFG.RegainText, name), CFG.RegainSummary, x, y)
        end
    end)
    return true
end

--------------------------------------------------------------------
-- Founded city -> barbarians
--------------------------------------------------------------------
local function StopRazing(pCity)
    if pCity:IsRazing() then pCity:DoTask(TaskTypes.TASK_UNRAZE, -1, -1, -1) end
end

local function FlipToBarbarians(pOldOwner, pCity)
    local barbID = GameDefines.BARBARIAN_PLAYER
    local pBarb = Players[barbID]
    local plot = pCity:Plot()
    local x, y = pCity:GetX(), pCity:GetY()
    local name = Locale.ConvertTextKey(pCity:GetNameKey())   -- display only

    -- Record these BEFORE the flip: barbarians may lack the old owner's tech
    local units = GetForeignUnits(plot, barbID)
    local garrison = PickGarrison(pCity)

    pBarb:AcquireCity(pCity, false, true)   -- pCity is invalid after this

    local pFlipped = plot:GetPlotCity()
    if not pFlipped or pFlipped:GetOwner() ~= barbID then
        print("[CorruptionRevolt] Flip to barbarians failed for " .. name)
        return false
    end

    SafeStep("remove units", function()
        KillUnits(units)
        KillUnits(GetForeignUnits(plot, barbID))
    end)
    SafeStep("unpuppet", function() pFlipped:SetPuppet(false) end)
    SafeStep("occupy", function() pFlipped:SetOccupied(true) end)
    SafeStep("buildings", function()
        for _, key in ipairs(CFG.BarbarianBuildings) do
            local id = GameInfoTypes[key]
            if id then pFlipped:SetNumRealBuilding(id, 1)
            else dbg("Unknown building: " .. key) end
        end
    end)
    SafeStep("resistance", function()
        pFlipped:ChangeResistanceTurns(-pFlipped:GetResistanceTurns())
    end)
    SafeStep("unraze", StopRazing, pFlipped)
    SafeStep("garrison", SpawnGarrison, pBarb, x, y, garrison)

    SafeStep("notify", function()
        if pOldOwner:IsHuman() then
            pOldOwner:AddNotification(NotificationTypes.NOTIFICATION_GENERIC,
                string.format(CFG.BarbarianText, name), CFG.RevoltSummary, x, y)
        end
    end)
    return true
end

-- Barbarians can start razing later. This list is tiny, so checking it is cheap.
local function KeepBarbarianCities()
    local pBarb = Players[GameDefines.BARBARIAN_PLAYER]
    if not pBarb then return end
    for pCity in pBarb:Cities() do StopRazing(pCity) end
end

--------------------------------------------------------------------
-- Turn hook
--------------------------------------------------------------------
local function OnPlayerDoTurn(iPlayer)
    if not C.IsMajorSlot(iPlayer) then return end   -- cheap ID filter, no player queries
    local turn = Game.GetGameTurn()
    if turn <= 0 then return end

    if CFG.FoundedCityRevolts ~= "OFF" then SafeStep("unraze", KeepBarbarianCities) end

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
            SafeStep("warning", function()
                pPlayer:AddNotification(NotificationTypes.NOTIFICATION_GENERIC,
                    string.format(CFG.WarningText, flipTarget), CFG.WarningSummary)
            end)
        end

                -- Group the expected rebels by the civ they would return to (order stays deterministic)
        local owners, groups = {}, {}
        for i = 1, flipTarget do
            local pCity = pPlayer:GetCityByID(rebels[i])
            if pCity then
                local orig = pCity:GetOriginalOwner()
                if orig == iPlayer then orig = GameDefines.BARBARIAN_PLAYER end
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
            local rightCiv, ending = orig, "with calls to return to {RIGHT_CIV}."
            if orig == GameDefines.BARBARIAN_PLAYER then
                rightCiv, ending = nil, "which may fall to the barbarians."
            end
            SafeStep("warning banner", LuaEvents.EventBanner_Post, {
                title = "Revolt Brewing",
                desc  = "Unrest grips " .. what .. " under {LEFT_CIV}, " .. ending,
                icon  = { unit = "UNIT_MUSKETMAN" },
                leftCiv = iPlayer, rightCiv = rightCiv,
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
            local flip = (pCity:GetOriginalOwner() == iPlayer) and FlipToBarbarians or FlipCity
            local ok, result = pcall(flip, pPlayer, pCity)
            if ok and result then flips = flips + 1
            elseif not ok then print("[CorruptionRevolt] Error: " .. tostring(result)) end
        end
    end
end

GameEvents.PlayerDoTurn.Add(function(iPlayer)
    SafeStep("turn", OnPlayerDoTurn, iPlayer)
end)
print("[CorruptionRevolt] loaded")