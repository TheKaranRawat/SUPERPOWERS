--------------------------------------------------------------------------------------------
-- Multiplayer / performance revision
--  * Removed the trade-popup terrain swap (it edited map state on ONE client only -> desync)
--  * Everything left runs from GameEvents, which the sim fires on every client at the same point
--  * No pairs() ordering dependence (all loops are 0..5 / array order)
--  * No table allocation in PlayerCanBuild (called constantly by the UI), early exits everywhere
--  * TileImprovementChanged exits after a single lookup for every non-canal tile
--  * Resource-graphics fix is only hooked when there are canals on resources, and can't double-hook
--------------------------------------------------------------------------------------------

-- Set to false to disable the "canal on resource tile" graphics workaround (see bottom of file)
local FIX_RESOURCE_GRAPHICS = true

local CanalBuild = GameInfoTypes.BUILD_CANAL
local Canal = GameInfoTypes.IMPROVEMENT_CANAL
local CanalDummy = GameInfoTypes.BUILDING_CANAL_DUMMY

local PlotDirection  = Map.PlotDirection
local GetPlot        = Map.GetPlot
local GetPlotByIndex = Map.GetPlotByIndex
local abs            = math.abs

local NUM_DIRS = DirectionTypes.NUM_DIRECTION_TYPES
local LAST_DIR = NUM_DIRS - 1

local CanalEnds = {
    [GameInfoTypes.IMPROVEMENT_CANAL_END_0] = true,
    [GameInfoTypes.IMPROVEMENT_CANAL_END_60] = true,
    [GameInfoTypes.IMPROVEMENT_CANAL_END_120] = true,
    [GameInfoTypes.IMPROVEMENT_CANAL_END_180] = true,
    [GameInfoTypes.IMPROVEMENT_CANAL_END_240] = true,
    [GameInfoTypes.IMPROVEMENT_CANAL_END_300] = true
}

local CompletedCanals = {
    [GameInfoTypes.IMPROVEMENT_CANAL_STRAIGHT_0] = true,
    [GameInfoTypes.IMPROVEMENT_CANAL_STRAIGHT_60] = true,
    [GameInfoTypes.IMPROVEMENT_CANAL_STRAIGHT_120] = true,
    [GameInfoTypes.IMPROVEMENT_CANAL_STRAIGHT_180] = true,
    [GameInfoTypes.IMPROVEMENT_CANAL_STRAIGHT_240] = true,
    [GameInfoTypes.IMPROVEMENT_CANAL_STRAIGHT_300] = true,
    [GameInfoTypes.IMPROVEMENT_CANAL_BENT_0] = true,
    [GameInfoTypes.IMPROVEMENT_CANAL_BENT_60] = true,
    [GameInfoTypes.IMPROVEMENT_CANAL_BENT_120] = true,
    [GameInfoTypes.IMPROVEMENT_CANAL_BENT_180] = true,
    [GameInfoTypes.IMPROVEMENT_CANAL_BENT_240] = true,
    [GameInfoTypes.IMPROVEMENT_CANAL_BENT_300] = true
}

local CanalToCanal = {
    [GameInfoTypes.IMPROVEMENT_CANAL_STRAIGHT_0_CON] = GameInfoTypes.IMPROVEMENT_CANAL_STRAIGHT_0,
    [GameInfoTypes.IMPROVEMENT_CANAL_STRAIGHT_60_CON] = GameInfoTypes.IMPROVEMENT_CANAL_STRAIGHT_60,
    [GameInfoTypes.IMPROVEMENT_CANAL_STRAIGHT_120_CON] = GameInfoTypes.IMPROVEMENT_CANAL_STRAIGHT_120,
    [GameInfoTypes.IMPROVEMENT_CANAL_STRAIGHT_180_CON] = GameInfoTypes.IMPROVEMENT_CANAL_STRAIGHT_180,
    [GameInfoTypes.IMPROVEMENT_CANAL_STRAIGHT_240_CON] = GameInfoTypes.IMPROVEMENT_CANAL_STRAIGHT_240,
    [GameInfoTypes.IMPROVEMENT_CANAL_STRAIGHT_300_CON] = GameInfoTypes.IMPROVEMENT_CANAL_STRAIGHT_300,
    [GameInfoTypes.IMPROVEMENT_CANAL_BENT_0_CON] = GameInfoTypes.IMPROVEMENT_CANAL_BENT_0,
    [GameInfoTypes.IMPROVEMENT_CANAL_BENT_60_CON] = GameInfoTypes.IMPROVEMENT_CANAL_BENT_60,
    [GameInfoTypes.IMPROVEMENT_CANAL_BENT_120_CON] = GameInfoTypes.IMPROVEMENT_CANAL_BENT_120,
    [GameInfoTypes.IMPROVEMENT_CANAL_BENT_180_CON] = GameInfoTypes.IMPROVEMENT_CANAL_BENT_180,
    [GameInfoTypes.IMPROVEMENT_CANAL_BENT_240_CON] = GameInfoTypes.IMPROVEMENT_CANAL_BENT_240,
    [GameInfoTypes.IMPROVEMENT_CANAL_BENT_300_CON] = GameInfoTypes.IMPROVEMENT_CANAL_BENT_300
}

local ReverseDirection = {
    [0] = 3,
    [1] = 4,
    [2] = 5,
    [3] = 0,
    [4] = 1,
    [5] = 2
}

local CanalToDirection = {
    [GameInfoTypes.IMPROVEMENT_CANAL_STRAIGHT_0_CON] = 1,
    [GameInfoTypes.IMPROVEMENT_CANAL_STRAIGHT_0] = 1,
    [GameInfoTypes.IMPROVEMENT_CANAL_STRAIGHT_60_CON] = 0,
    [GameInfoTypes.IMPROVEMENT_CANAL_STRAIGHT_60] = 0,
    [GameInfoTypes.IMPROVEMENT_CANAL_STRAIGHT_120_CON] = 5,
    [GameInfoTypes.IMPROVEMENT_CANAL_STRAIGHT_120] = 5,
    [GameInfoTypes.IMPROVEMENT_CANAL_STRAIGHT_180_CON] = 4,
    [GameInfoTypes.IMPROVEMENT_CANAL_STRAIGHT_180] = 4,
    [GameInfoTypes.IMPROVEMENT_CANAL_STRAIGHT_240_CON] = 3,
    [GameInfoTypes.IMPROVEMENT_CANAL_STRAIGHT_240] = 3,
    [GameInfoTypes.IMPROVEMENT_CANAL_STRAIGHT_300_CON] = 2,
    [GameInfoTypes.IMPROVEMENT_CANAL_STRAIGHT_300] = 2,
    [GameInfoTypes.IMPROVEMENT_CANAL_BENT_0_CON] = 1,
    [GameInfoTypes.IMPROVEMENT_CANAL_BENT_0] = 1,
    [GameInfoTypes.IMPROVEMENT_CANAL_BENT_60_CON] = 0,
    [GameInfoTypes.IMPROVEMENT_CANAL_BENT_60] = 0,
    [GameInfoTypes.IMPROVEMENT_CANAL_BENT_120_CON] = 5,
    [GameInfoTypes.IMPROVEMENT_CANAL_BENT_120] = 5,
    [GameInfoTypes.IMPROVEMENT_CANAL_BENT_180_CON] = 4,
    [GameInfoTypes.IMPROVEMENT_CANAL_BENT_180] = 4,
    [GameInfoTypes.IMPROVEMENT_CANAL_BENT_240_CON] = 3,
    [GameInfoTypes.IMPROVEMENT_CANAL_BENT_240] = 3,
    [GameInfoTypes.IMPROVEMENT_CANAL_BENT_300_CON] = 2,
    [GameInfoTypes.IMPROVEMENT_CANAL_BENT_300] = 2
}

local AltCanalToDirection = {
    [GameInfoTypes.IMPROVEMENT_CANAL_STRAIGHT_0_CON] = 4,
    [GameInfoTypes.IMPROVEMENT_CANAL_STRAIGHT_0] = 4,
    [GameInfoTypes.IMPROVEMENT_CANAL_STRAIGHT_60_CON] = 3,
    [GameInfoTypes.IMPROVEMENT_CANAL_STRAIGHT_60] = 3,
    [GameInfoTypes.IMPROVEMENT_CANAL_STRAIGHT_120_CON] = 2,
    [GameInfoTypes.IMPROVEMENT_CANAL_STRAIGHT_120] = 2,
    [GameInfoTypes.IMPROVEMENT_CANAL_STRAIGHT_180_CON] = 1,
    [GameInfoTypes.IMPROVEMENT_CANAL_STRAIGHT_180] = 1,
    [GameInfoTypes.IMPROVEMENT_CANAL_STRAIGHT_240_CON] = 0,
    [GameInfoTypes.IMPROVEMENT_CANAL_STRAIGHT_240] = 0,
    [GameInfoTypes.IMPROVEMENT_CANAL_STRAIGHT_300_CON] = 5,
    [GameInfoTypes.IMPROVEMENT_CANAL_STRAIGHT_300] = 5,
    [GameInfoTypes.IMPROVEMENT_CANAL_BENT_0_CON] = 3,
    [GameInfoTypes.IMPROVEMENT_CANAL_BENT_0] = 3,
    [GameInfoTypes.IMPROVEMENT_CANAL_BENT_60_CON] = 2,
    [GameInfoTypes.IMPROVEMENT_CANAL_BENT_60] = 2,
    [GameInfoTypes.IMPROVEMENT_CANAL_BENT_120_CON] = 1,
    [GameInfoTypes.IMPROVEMENT_CANAL_BENT_120] = 1,
    [GameInfoTypes.IMPROVEMENT_CANAL_BENT_180_CON] = 0,
    [GameInfoTypes.IMPROVEMENT_CANAL_BENT_180] = 0,
    [GameInfoTypes.IMPROVEMENT_CANAL_BENT_240_CON] = 5,
    [GameInfoTypes.IMPROVEMENT_CANAL_BENT_240] = 5,
    [GameInfoTypes.IMPROVEMENT_CANAL_BENT_300_CON] = 4,
    [GameInfoTypes.IMPROVEMENT_CANAL_BENT_300] = 4
}

local DirectionToCanal = {
    ["1"]     = GameInfoTypes.IMPROVEMENT_CANAL_STRAIGHT_0_CON,
    ["4"]     = GameInfoTypes.IMPROVEMENT_CANAL_STRAIGHT_180_CON,
    ["1,4"]   = GameInfoTypes.IMPROVEMENT_CANAL_STRAIGHT_0_CON,
    ["4,1"]   = GameInfoTypes.IMPROVEMENT_CANAL_STRAIGHT_180_CON,
    ["5"]     = GameInfoTypes.IMPROVEMENT_CANAL_STRAIGHT_120_CON,
    ["2"]     = GameInfoTypes.IMPROVEMENT_CANAL_STRAIGHT_300_CON,
    ["5,2"]   = GameInfoTypes.IMPROVEMENT_CANAL_STRAIGHT_120_CON,
    ["2,5"]   = GameInfoTypes.IMPROVEMENT_CANAL_STRAIGHT_300_CON,
    ["3"]     = GameInfoTypes.IMPROVEMENT_CANAL_STRAIGHT_240_CON,
    ["0"]     = GameInfoTypes.IMPROVEMENT_CANAL_STRAIGHT_60_CON,
    ["3,0"]   = GameInfoTypes.IMPROVEMENT_CANAL_STRAIGHT_240_CON,
    ["0,3"]   = GameInfoTypes.IMPROVEMENT_CANAL_STRAIGHT_60_CON,
    ["1,3"]   = GameInfoTypes.IMPROVEMENT_CANAL_BENT_0_CON,
    ["3,1"]   = GameInfoTypes.IMPROVEMENT_CANAL_BENT_0_CON,
    ["2,0"]   = GameInfoTypes.IMPROVEMENT_CANAL_BENT_60_CON,
    ["0,2"]   = GameInfoTypes.IMPROVEMENT_CANAL_BENT_60_CON,
    ["5,1"]   = GameInfoTypes.IMPROVEMENT_CANAL_BENT_120_CON,
    ["1,5"]   = GameInfoTypes.IMPROVEMENT_CANAL_BENT_120_CON,
    ["4,0"]   = GameInfoTypes.IMPROVEMENT_CANAL_BENT_180_CON,
    ["0,4"]   = GameInfoTypes.IMPROVEMENT_CANAL_BENT_180_CON,
    ["5,3"]   = GameInfoTypes.IMPROVEMENT_CANAL_BENT_240_CON,
    ["3,5"]   = GameInfoTypes.IMPROVEMENT_CANAL_BENT_240_CON,
    ["2,4"]   = GameInfoTypes.IMPROVEMENT_CANAL_BENT_300_CON,
    ["4,2"]   = GameInfoTypes.IMPROVEMENT_CANAL_BENT_300_CON
}

local DirectionToCompleteCanal = {
    ["1"]     = GameInfoTypes.IMPROVEMENT_CANAL_STRAIGHT_0,
    ["4"]     = GameInfoTypes.IMPROVEMENT_CANAL_STRAIGHT_180,
    ["1,4"]   = GameInfoTypes.IMPROVEMENT_CANAL_STRAIGHT_0,
    ["4,1"]   = GameInfoTypes.IMPROVEMENT_CANAL_STRAIGHT_180,
    ["5"]     = GameInfoTypes.IMPROVEMENT_CANAL_STRAIGHT_120,
    ["2"]     = GameInfoTypes.IMPROVEMENT_CANAL_STRAIGHT_300,
    ["5,2"]   = GameInfoTypes.IMPROVEMENT_CANAL_STRAIGHT_120,
    ["2,5"]   = GameInfoTypes.IMPROVEMENT_CANAL_STRAIGHT_300,
    ["3"]     = GameInfoTypes.IMPROVEMENT_CANAL_STRAIGHT_240,
    ["0"]     = GameInfoTypes.IMPROVEMENT_CANAL_STRAIGHT_60,
    ["3,0"]   = GameInfoTypes.IMPROVEMENT_CANAL_STRAIGHT_240,
    ["0,3"]   = GameInfoTypes.IMPROVEMENT_CANAL_STRAIGHT_60,
    ["1,3"]   = GameInfoTypes.IMPROVEMENT_CANAL_BENT_0,
    ["3,1"]   = GameInfoTypes.IMPROVEMENT_CANAL_BENT_0,
    ["2,0"]   = GameInfoTypes.IMPROVEMENT_CANAL_BENT_60,
    ["0,2"]   = GameInfoTypes.IMPROVEMENT_CANAL_BENT_60,
    ["5,1"]   = GameInfoTypes.IMPROVEMENT_CANAL_BENT_120,
    ["1,5"]   = GameInfoTypes.IMPROVEMENT_CANAL_BENT_120,
    ["4,0"]   = GameInfoTypes.IMPROVEMENT_CANAL_BENT_180,
    ["0,4"]   = GameInfoTypes.IMPROVEMENT_CANAL_BENT_180,
    ["5,3"]   = GameInfoTypes.IMPROVEMENT_CANAL_BENT_240,
    ["3,5"]   = GameInfoTypes.IMPROVEMENT_CANAL_BENT_240,
    ["2,4"]   = GameInfoTypes.IMPROVEMENT_CANAL_BENT_300,
    ["4,2"]   = GameInfoTypes.IMPROVEMENT_CANAL_BENT_300
}

local DirectionToEnd = {
    [1]     = GameInfoTypes.IMPROVEMENT_CANAL_END_0,
    [0]     = GameInfoTypes.IMPROVEMENT_CANAL_END_60,
    [5]     = GameInfoTypes.IMPROVEMENT_CANAL_END_120,
    [4]     = GameInfoTypes.IMPROVEMENT_CANAL_END_180,
    [3]     = GameInfoTypes.IMPROVEMENT_CANAL_END_240,
    [2]     = GameInfoTypes.IMPROVEMENT_CANAL_END_300
}

-- Local bookkeeping, rebuilt from the map on load (identical on every client)
local RecordedCanalEnds = {}
local RecordedCanalEnds2 = {}

-- True when two direction indices (0-5) are NOT neighbours on the hex ring
local function NotAdjacent(a, b)
    local diff = abs(a - b)
    return diff ~= 1 and diff ~= 5
end

-- True when `count` consecutive directions (wrapping around the ring) are all set in tbl
local function HasConsecutive(tbl, count)
    for start = 0, LAST_DIR do
        local run = true
        for i = 0, count - 1 do
            if not tbl[(start + i) % NUM_DIRS] then
                run = false
                break
            end
        end
        if run then
            return true
        end
    end
    return false
end

--------------------------------------------------------------------------------------------
-- Prevent building canals in invalid place
-- (read-only, allocation-free: PlayerCanBuild is polled constantly by the UI)
--------------------------------------------------------------------------------------------

local canalAt = {}
local canalPlotAt = {}
local waterAt = {}

local function CanBuildCanal(iPlayer, iUnit, iX, iY, iBuild)
    if iBuild ~= CanalBuild then
        return true
    end

    if not Players[iPlayer]:IsHuman() then
        return false
    end

    local pPlot = GetPlot(iX, iY)
    if not pPlot then
        return false
    end

    local PlotImprovement = pPlot:GetImprovementType()

    -- Allow continued building (if an end was placed adjacent then it will stop the build)
    if CanalToCanal[PlotImprovement] then
        return true
    end

    -- Can't build on a finished canal
    if CompletedCanals[PlotImprovement] then
        return false
    end

    local TotalCanals = 0
    local TotalWater = 0
    local Valid = false

    for direction = 0, LAST_DIR do
        canalAt[direction] = false
        canalPlotAt[direction] = false
        waterAt[direction] = false

        local adjacentPlot = PlotDirection(iX, iY, direction)
        if adjacentPlot then
            local ImprovementType = adjacentPlot:GetImprovementType()
            if CanalToDirection[ImprovementType] then
                TotalCanals = TotalCanals + 1
                canalAt[direction] = true
                canalPlotAt[direction] = adjacentPlot
                Valid = true
            elseif adjacentPlot:IsWater() and not CanalEnds[ImprovementType] and adjacentPlot:IsAdjacentToShallowWater() then
                TotalWater = TotalWater + 1
                waterAt[direction] = true
                Valid = true
            elseif adjacentPlot:IsCity() then
                Valid = true
            end
        end
    end

    -- Reject if there is no adjacent canal/water/city OR there are more than two adjacent canals OR more than 4 adjacent water
    if not Valid or TotalCanals > 2 or TotalWater > 4 then
        return false
    end

    -- Block 3 way intersection
    for direction = 0, LAST_DIR do
        local canalPlot = canalPlotAt[direction]
        if canalPlot then
            local cx, cy = canalPlot:GetX(), canalPlot:GetY()
            local newTotalCanals = 0
            for newdirection = 0, LAST_DIR do
                local newadjacentPlot = PlotDirection(cx, cy, newdirection)
                if newadjacentPlot and CanalToDirection[newadjacentPlot:GetImprovementType()] then
                    newTotalCanals = newTotalCanals + 1
                    if newTotalCanals > 1 then
                        return false
                    end
                end
            end
        end
    end

    -- Reject if the two adjacent canals are adjacent to each other
    if TotalCanals == 2 and HasConsecutive(canalAt, 2) then
        return false
    end

    -- Reject if the three/four adjacent water tiles are consecutive
    if TotalWater == 3 then
        if HasConsecutive(waterAt, 3) then
            return false
        end
    elseif TotalWater == 4 then
        if HasConsecutive(waterAt, 4) then
            return false
        end
    end

    return true
end
GameEvents.PlayerCanBuild.Add(CanBuildCanal)

--------------------------------------------------------------------------------------------
-- Place the correct canal to connect with others
--------------------------------------------------------------------------------------------

-- Reshape an already existing adjacent canal so it also connects towards the new canal plot
local function ConnectAdjacentCanal(pPlot, directionToNewPlot)
    local ImprovementType = pPlot:GetImprovementType()
    local AdjDirection1 = CanalToDirection[ImprovementType]
    local AdjDirection2 = ReverseDirection[directionToNewPlot]

    local diff = abs(AdjDirection1 - AdjDirection2)
    if diff == 1 or diff == 5 then
        AdjDirection1 = AltCanalToDirection[ImprovementType]
    end

    local key = AdjDirection1 .. "," .. AdjDirection2
    local NewImprovement
    if CanalToCanal[ImprovementType] then
        NewImprovement = DirectionToCanal[key]
    else
        NewImprovement = DirectionToCompleteCanal[key]
    end

    if NewImprovement then
        pPlot:SetImprovementType(NewImprovement)
    end
end

local function StartedCanalBuild(iPlayer, iUnit, iX, iY, iBuild, bStarting)
    if iBuild ~= CanalBuild or not bStarting then
        return
    end

    local AdjacentCanalPlots = {}
    local AdjacentWaterPlots = {}
    local AdjacentCityPlots = {}

    for direction = 0, LAST_DIR do
        local adjacentPlot = PlotDirection(iX, iY, direction)
        if adjacentPlot then
            local ImprovementType = adjacentPlot:GetImprovementType()
            if CanalToDirection[ImprovementType] then
                AdjacentCanalPlots[direction] = adjacentPlot
            elseif adjacentPlot:IsWater() and not CanalEnds[ImprovementType] and adjacentPlot:IsAdjacentToShallowWater() then
                AdjacentWaterPlots[direction] = adjacentPlot
            elseif adjacentPlot:IsCity() then
                AdjacentCityPlots[direction] = true
            end
        end
    end

    local CurrentPlot = GetPlot(iX, iY)
    local Direction1, Direction2

    -- Connect to adjacent canals (ordered 0..5 so the result never depends on table iteration order)
    for direction = 0, LAST_DIR do
        local pPlot = AdjacentCanalPlots[direction]
        if pPlot then
            if Direction1 then
                if NotAdjacent(Direction1, direction) then
                    Direction2 = direction
                    ConnectAdjacentCanal(pPlot, Direction2)
                    -- Second Direction has been found, stop
                    break
                end
            else
                Direction1 = direction
                ConnectAdjacentCanal(pPlot, Direction1)
            end
        end
    end

    -- Place canal ends in adjacent water
    if not Direction2 then
        for direction = 0, LAST_DIR do
            local pPlot = AdjacentWaterPlots[direction]
            if pPlot then
                if Direction1 then
                    if NotAdjacent(Direction1, direction) then
                        Direction2 = direction

                        local NewImprovement = DirectionToEnd[ReverseDirection[direction]]
                        if NewImprovement and pPlot:GetImprovementType() == -1 then
                            pPlot:SetImprovementType(NewImprovement)
                            RecordedCanalEnds2[CurrentPlot] = direction
                        end
                        -- Second Direction has been found, stop
                        break
                    end
                else
                    Direction1 = direction

                    local NewImprovement = DirectionToEnd[ReverseDirection[direction]]
                    if NewImprovement and pPlot:GetImprovementType() == -1 then
                        pPlot:SetImprovementType(NewImprovement)
                        RecordedCanalEnds[CurrentPlot] = direction
                    end
                end
            end
        end
    end

    -- Connect to adjacent cities
    if not Direction2 then
        for direction = 0, LAST_DIR do
            if AdjacentCityPlots[direction] then
                if Direction1 then
                    if NotAdjacent(Direction1, direction) then
                        Direction2 = direction
                        break
                    end
                else
                    Direction1 = direction
                end
            end
        end
    end

    local key = Direction2 and (Direction1 .. "," .. Direction2) or tostring(Direction1)
    local improvement = DirectionToCanal[key]
    if improvement then
        CurrentPlot:SetImprovementType(improvement)
    end
end
GameEvents.PlayerBuilding.Add(StartedCanalBuild)

--------------------------------------------------------------------------------------------
-- Place the complete version when the canal build is finished + handle removing ends
-- (fires for EVERY improvement change on the map, so it bails out after one lookup)
--------------------------------------------------------------------------------------------

local function RemoveEnd(iPlotX, iPlotY, direction)
    local endPlot = PlotDirection(iPlotX, iPlotY, direction)
    if endPlot and CanalEnds[endPlot:GetImprovementType()] then
        endPlot:SetImprovementType(-1)
    end
end

local function CanalBuilt(iPlotX, iPlotY, iOwner, iOldImprovement, iNewImprovement)
    -- Every branch below needs the old improvement to be a canal piece
    if not CanalToDirection[iOldImprovement] then
        return
    end

    if CanalToCanal[iOldImprovement] and iNewImprovement == Canal then
        -- Canal build complete
        GetPlot(iPlotX, iPlotY):SetImprovementType(CanalToCanal[iOldImprovement])

    elseif not CanalToDirection[iNewImprovement] then
        -- Canal removed
        local pPlot = GetPlot(iPlotX, iPlotY)

        local FirstEnd = RecordedCanalEnds[pPlot]
        if FirstEnd then
            RemoveEnd(iPlotX, iPlotY, FirstEnd)
            RecordedCanalEnds[pPlot] = nil
        end

        local SecondEnd = RecordedCanalEnds2[pPlot]
        if SecondEnd then
            RemoveEnd(iPlotX, iPlotY, SecondEnd)
            RecordedCanalEnds2[pPlot] = nil
        end

    elseif (CanalToCanal[iOldImprovement] and CanalToCanal[iNewImprovement]) or (CompletedCanals[iOldImprovement] and CompletedCanals[iNewImprovement]) then
        -- Canal changed: drop any end that the new shape no longer points at
        local pPlot = GetPlot(iPlotX, iPlotY)
        local Direction = CanalToDirection[iNewImprovement]
        local AltDirection = AltCanalToDirection[iNewImprovement]

        local FirstEnd = RecordedCanalEnds[pPlot]
        if FirstEnd and FirstEnd ~= Direction and FirstEnd ~= AltDirection then
            RemoveEnd(iPlotX, iPlotY, FirstEnd)
            RecordedCanalEnds[pPlot] = nil
        end

        local SecondEnd = RecordedCanalEnds2[pPlot]
        if SecondEnd and SecondEnd ~= Direction and SecondEnd ~= AltDirection then
            RemoveEnd(iPlotX, iPlotY, SecondEnd)
            RecordedCanalEnds2[pPlot] = nil
        end
    end
end
GameEvents.TileImprovementChanged.Add(CanalBuilt)

--------------------------------------------------------------------------------------------
-- Block players from pillaging canals
--------------------------------------------------------------------------------------------

local function CanPillageCanal(iPlayer, iUnit, iImprovement)
    if CanalToDirection[iImprovement] or CanalEnds[iImprovement] then
        return false
    end
    return true
end
GameEvents.UnitCanPillage.Add(CanPillageCanal)

--------------------------------------------------------------------------------------------
-- Allow canals to form city connections for inland cities
--------------------------------------------------------------------------------------------

local function InlandCitySettled(iPlayer, iPlotX, iPlotY)
    for direction = 0, LAST_DIR do
        local adjacentPlot = PlotDirection(iPlotX, iPlotY, direction)
        if adjacentPlot and adjacentPlot:IsWater() and not adjacentPlot:IsLake() then
            return
        end
    end

    local pCity = GetPlot(iPlotX, iPlotY):GetPlotCity()
    if pCity then
        pCity:SetNumRealBuilding(CanalDummy, 1)
    end
end
GameEvents.PlayerCityFounded.Add(InlandCitySettled)

--------------------------------------------------------------------------------------------
-- Remove graphical bug from resource (canal on a resource tile after loading a save)
-- Removes the improvement on the barbarian turn, puts it back on the first human turn.
-- Only hooked when the loaded map actually has canals on resources.
--------------------------------------------------------------------------------------------

local RestorePlotList = {}
local RestoreImprovementList = {}
local RestoreRemoved = false

local function RestorePlots(playerID)
    local pPlayer = Players[playerID]

    if pPlayer:IsBarbarian() then
        if not RestoreRemoved then
            RestoreRemoved = true
            -- Unhook so the removal below doesn't trigger the canal-end cleanup
            GameEvents.TileImprovementChanged.Remove(CanalBuilt)
            for i = 1, #RestorePlotList do
                local pPlot = RestorePlotList[i]
                if pPlot:GetImprovementType() == RestoreImprovementList[i] then
                    pPlot:SetImprovementType(-1)
                end
            end
        end

    elseif pPlayer:IsHuman() then
        for i = 1, #RestorePlotList do
            local pPlot = RestorePlotList[i]
            if pPlot:GetImprovementType() == -1 then
                pPlot:SetImprovementType(RestoreImprovementList[i])
            end
        end

        RestorePlotList = {}
        RestoreImprovementList = {}
        GameEvents.PlayerDoTurn.Remove(RestorePlots)

        -- Rehook (only if we actually unhooked, so it never gets registered twice)
        if RestoreRemoved then
            RestoreRemoved = false
            GameEvents.TileImprovementChanged.Add(CanalBuilt)
        end
    end
end

--------------------------------------------------------------------------------------------
-- Locate canal ends & canals on resources on reload
-- (local lookup tables only - every client builds the same result from the same save)
--------------------------------------------------------------------------------------------

local function InitializeCanalPositions()
    for iPlot = 0, Map.GetNumPlots() - 1 do
        local pPlot = GetPlotByIndex(iPlot)
        local ImprovementType = pPlot:GetImprovementType()

        if CanalToDirection[ImprovementType] then
            local iX, iY = pPlot:GetX(), pPlot:GetY()

            for direction = 0, LAST_DIR do
                local adjacentPlot = PlotDirection(iX, iY, direction)
                -- Only count the end if it faces THIS canal (same orientation StartedCanalBuild places),
                -- otherwise a neighbouring canal could claim another canal's end and delete it later
                if adjacentPlot and adjacentPlot:GetImprovementType() == DirectionToEnd[ReverseDirection[direction]] then
                    if RecordedCanalEnds[pPlot] then
                        RecordedCanalEnds2[pPlot] = direction
                    else
                        RecordedCanalEnds[pPlot] = direction
                    end
                end
            end

            if FIX_RESOURCE_GRAPHICS and pPlot:GetResourceType() ~= -1 then
                RestorePlotList[#RestorePlotList + 1] = pPlot
                RestoreImprovementList[#RestoreImprovementList + 1] = ImprovementType
            end
        end
    end

    if #RestorePlotList > 0 then
        GameEvents.PlayerDoTurn.Add(RestorePlots)
    end
end
Events.SequenceGameInitComplete.Add(InitializeCanalPositions)
