--------------------------------------------------------------
-- TerrainTransform (optimized, MP-safe)
--------------------------------------------------------------
local DEBUG = true
local function dprint(msg) if DEBUG then print(msg) end end

-- Cache all database lookups ONCE at load time.
-- (GameInfo.X["NAME"] is a DB lookup; GameInfoTypes is a plain cached table.)
local IMP_FOREST_FARM = GameInfoTypes.IMPROVEMENT_IROQUOIAN_FOREST_FARM
local IMP_COFFEE      = GameInfoTypes.IMPROVEMENT_ETHIOPIA_COFFEE
local IMP_CITADEL     = GameInfoTypes.IMPROVEMENT_CITADEL
local IMP_MK_FOREST   = GameInfoTypes.IMPROVEMENT_CREATE_FOREST_MOD
local IMP_MK_JUNGLE   = GameInfoTypes.IMPROVEMENT_CREATE_JUNGLE_MOD
local IMP_MTN_ROCKS   = GameInfoTypes.IMPROVEMENT_MOUNTAIN_ROCKS

local IMP_FARM        = GameInfoTypes.IMPROVEMENT_FARM
local IMP_PLANTATION  = GameInfoTypes.IMPROVEMENT_PLANTATION
local IMP_QUARRY      = GameInfoTypes.IMPROVEMENT_QUARRY

local RES_COFFEE = GameInfoTypes.RESOURCE_COFFEE
local RES_COCOA  = GameInfoTypes.RESOURCE_COCOA
local RES_STONE  = GameInfoTypes.RESOURCE_STONE

local TERRAIN_GRASS  = GameInfoTypes.TERRAIN_GRASS
local TERRAIN_PLAINS = GameInfoTypes.TERRAIN_PLAINS

local FEATURE_FOREST = GameInfoTypes.FEATURE_FOREST
local FEATURE_JUNGLE = GameInfoTypes.FEATURE_JUNGLE

local PLOT_HILLS = PlotTypes.PLOT_HILLS
local AI_RANGED = GameInfoTypes.UNITAI_RANGED

local PROMO_CITADEL = GameInfoTypes.PROMOTION_CITADEL_DEFENSE
local UNIT_CITADEL_EARLY = GameInfoTypes.UNIT_CITADEL_EARLY
local UNIT_CITADEL_MID   = GameInfoTypes.UNIT_CITADEL_MID
local UNIT_CITADEL_LATE  = GameInfoTypes.UNIT_CITADEL_LATE

local TECH_ADV_FLIGHT         = GameInfoTypes.TECH_ADV_FLIGHT
local TECH_MILITARY_LOGISTICS = GameInfoTypes.TECH_MILITARY_LOGISTICS
local TECH_GUNPOWDER          = GameInfoTypes.TECH_GUNPOWDER

--------------------------------------------------------------
-- Citadel units
--------------------------------------------------------------
local function SetCitadelUnits(iPlayer, plot, x, y)
    local pPlayer = Players[iPlayer]
    if pPlayer == nil then return end

    -- BuildFinished can fire twice, so skip if a citadel unit is already here.
    for i = 0, plot:GetNumUnits() - 1 do
        local unit = plot:GetUnit(i)
        if unit ~= nil and unit:IsHasPromotion(PROMO_CITADEL) then
            dprint("Citadel unit already there!")
            return
        end
    end

    local pTeam = Teams[pPlayer:GetTeam()]
    local unitType
    if pTeam:IsHasTech(TECH_ADV_FLIGHT) then
        unitType = UNIT_CITADEL_LATE
    elseif pTeam:IsHasTech(TECH_MILITARY_LOGISTICS) then
        unitType = UNIT_CITADEL_MID
    elseif pTeam:IsHasTech(TECH_GUNPOWDER) then
        unitType = UNIT_CITADEL_EARLY
    end

    if unitType then
        pPlayer:InitUnit(unitType, x, y, AI_RANGED)
    end
end

--------------------------------------------------------------
-- Per-improvement handlers
--------------------------------------------------------------
local handlers = {}

local function Register(improvementID, fn)
    if improvementID ~= nil then          -- skip if DB entry is missing
        handlers[improvementID] = fn
    end
end

Register(IMP_FOREST_FARM, function(iPlayer, plot)
    plot:SetImprovementType(-1)
    plot:SetImprovementType(IMP_FARM)
    dprint("Farm in Forest created!")
end)

Register(IMP_COFFEE, function(iPlayer, plot)
    local terrain = plot:GetTerrainType()
    local resource
    if terrain == TERRAIN_GRASS then
        resource = RES_COFFEE
    elseif terrain == TERRAIN_PLAINS then
        resource = RES_COCOA
    else
        return
    end
    plot:SetImprovementType(-1)
    plot:SetFeatureType(-1)
    plot:SetResourceType(resource, 1)
    plot:SetImprovementType(IMP_PLANTATION)
    dprint("Ethiopian resource created!")
end)

Register(IMP_CITADEL, function(iPlayer, plot, x, y)
    SetCitadelUnits(iPlayer, plot, x, y)
end)

Register(IMP_MK_FOREST, function(iPlayer, plot)
    plot:SetImprovementType(-1)
    plot:SetFeatureType(-1)
    plot:SetFeatureType(FEATURE_FOREST, -1)
end)

Register(IMP_MK_JUNGLE, function(iPlayer, plot)
    plot:SetImprovementType(-1)
    plot:SetFeatureType(-1)
    plot:SetFeatureType(FEATURE_JUNGLE, -1)
end)

Register(IMP_MTN_ROCKS, function(iPlayer, plot)
    plot:SetPlotType(PLOT_HILLS, false, true)
    plot:SetResourceType(RES_STONE, 1)
    plot:SetImprovementType(IMP_QUARRY)
end)

--------------------------------------------------------------
-- Event
--------------------------------------------------------------
function ImprovementBuilt(iPlayer, x, y, eImprovement)
    local handler = handlers[eImprovement]
    if handler == nil then return end          -- 99% of builds exit here, cheaply

    if iPlayer == nil or Players[iPlayer] == nil then return end

    local plot = Map.GetPlot(x, y)
    if plot == nil then return end

    handler(iPlayer, plot, x, y)
end
GameEvents.BuildFinished.Add(ImprovementBuilt)

print("TerrainTransform Check Pass!")