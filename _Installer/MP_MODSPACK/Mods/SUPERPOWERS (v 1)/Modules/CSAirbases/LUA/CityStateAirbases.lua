print("This is the 'Global - City State Airbases' mod script.")

--------------------------------------------------------------------------------
-- Settings
--------------------------------------------------------------------------------
local iMaxAircraftPerCS = 3
local bDebug = false -- set true for verbose logging (logging never affects game state)

-- Used only if the GameDefines entry is missing for some reason
local iDefaultRebaseRangeMultiplier = 100

--------------------------------------------------------------------------------
-- Notes on multiplayer / determinism
--
-- * GameEvents handlers run on every client in lockstep, so everything here must
--   be a pure function of game state. No os.time(), no math.random(), no
--   iteration with pairs()/next() over hash tables, no per-client data.
-- * All loops below are numeric for-loops or engine iterators (deterministic
--   order), and tie-breaking in FindBestPlot is "first found wins".
-- * CanRebaseInCity is also queried by the UI, so it must have no side effects.
-- * Everything is local so we cannot collide with (or be overwritten by) other
--   mods' globals such as FindBestPlot / CountAircraft.
--------------------------------------------------------------------------------

local function DebugPrint(sText)
  if bDebug then
    print(sText)
  end
end

--------------------------------------------------------------------------------
-- Unit type eligibility (static database data, cached by unit type ID).
-- Cache is only ever read/written by key, never iterated, so it is deterministic.
--------------------------------------------------------------------------------
local tUnitTypeEligible = {}

local function IsUnitTypeEligible(iUnitType)
  if iUnitType == nil then
    return false
  end

  local bCached = tUnitTypeEligible[iUnitType]
  if bCached ~= nil then
    return bCached
  end

  local bEligible = false
  local row = GameInfo.Units[iUnitType]
  if row then
    -- Air units only; no suicide units (missiles etc.) and no nukes
    local bIsNuke = (row.NukeDamageLevel ~= nil and row.NukeDamageLevel ~= -1)
    bEligible = (row.Domain == "DOMAIN_AIR") and (not row.Suicide) and (not bIsNuke)
  end

  tUnitTypeEligible[iUnitType] = bEligible
  return bEligible
end

--------------------------------------------------------------------------------
-- Count the owner's aircraft on a plot (not counting pUnit itself)
--------------------------------------------------------------------------------
local function CountAircraft(pPlot, pUnit)
  if not pPlot or not pUnit then
    return 0
  end

  local iAircraft = 0
  local iPlayer = pUnit:GetOwner()
  local iSelf = pUnit:GetID()

  for i = 0, pPlot:GetNumUnits() - 1, 1 do
    local pPlotUnit = pPlot:GetUnit(i)

    if pPlotUnit
      and pPlotUnit:GetOwner() == iPlayer
      and pPlotUnit:GetID() ~= iSelf
      and pPlotUnit:GetDomainType() == DomainTypes.DOMAIN_AIR then
      iAircraft = iAircraft + 1
    end
  end

  return iAircraft
end

--------------------------------------------------------------------------------
-- Find the best plot for an evacuating aircraft to rebase to
--------------------------------------------------------------------------------
local function FindBestPlot(pUnit)
  local pUnitPlot = pUnit:GetPlot()
  if not pUnitPlot then
    return nil
  end

  local iUnitRange = pUnit:Range()
  if not iUnitRange or iUnitRange <= 0 then
    return nil
  end

  local iMultiplier = GameDefines.AIR_UNIT_REBASE_RANGE_MULTIPLIER or iDefaultRebaseRangeMultiplier
  -- Floor so Map.GetPlotXY always receives integer offsets
  local iRange = math.floor((iUnitRange * iMultiplier) / 100)

  local iUnitX = pUnit:GetX()
  local iUnitY = pUnit:GetY()

  local pBestPlot = nil
  local iBestDistance = 9999
  local iBestAircraft = 0

  for iDX = -iRange, iRange, 1 do
    for iDY = -iRange, iRange, 1 do
      local pPlot = Map.GetPlotXY(iUnitX, iUnitY, iDX, iDY)

      if pPlot then
        local iPlotX = pPlot:GetX()
        local iPlotY = pPlot:GetY()
        local iDistance = Map.PlotDistance(iUnitX, iUnitY, iPlotX, iPlotY)

        -- Cheap rejections first; CanRebaseAt is the expensive call
        if iDistance > 0 and iDistance <= iRange and iDistance <= iBestDistance then
          if pUnit:CanRebaseAt(pUnitPlot, iPlotX, iPlotY) then
            local iAircraft = CountAircraft(pPlot, pUnit)

            -- Find the nearest plot with the most aircraft, as this is probably where the war is!
            if iDistance < iBestDistance or iAircraft > iBestAircraft then
              pBestPlot = pPlot
              iBestDistance = iDistance
              iBestAircraft = iAircraft
            end
          end
        end
      end
    end
  end

  return pBestPlot
end

--------------------------------------------------------------------------------
-- CanRebaseInCity() is only called for cities we do not own
-- It should be used to ascertain if the city can take our aircraft anyway
--
-- The non-city plot equivalent is CanRebaseTo()
--------------------------------------------------------------------------------
local function CanRebaseInCityInternal(iPlayer, iUnit, iPlotX, iPlotY)
  local pPlayer = Players[iPlayer]
  if not pPlayer then
    return false
  end

  local pPlot = Map.GetPlot(iPlotX, iPlotY)
  if not pPlot then
    return false
  end

  local pCity = pPlot:GetPlotCity()
  if not pCity then
    return false
  end

  local pUnit = pPlayer:GetUnitByID(iUnit)
  if not pUnit then
    return false
  end

  -- Air units only, no suicide units (missiles, nukes etc) in non-domestic cities
  if not IsUnitTypeEligible(pUnit:GetUnitType()) then
    return false
  end

  -- Is this an allied City State?
  local pCityOwner = Players[pCity:GetOwner()]
  if pCityOwner and pCityOwner:IsMinorCiv() and pCityOwner:GetAlly() == iPlayer then
    return CountAircraft(pPlot, pUnit) < iMaxAircraftPerCS
  end

  return false
end

local function OnCanRebaseInCity(iPlayer, iUnit, iPlotX, iPlotY)
  local bOk, bResult = pcall(CanRebaseInCityInternal, iPlayer, iUnit, iPlotX, iPlotY)
  if bOk then
    return bResult == true
  end

  print("CS Airbases: error in OnCanRebaseInCity: " .. tostring(bResult))
  return false
end
GameEvents.CanRebaseInCity.Add(OnCanRebaseInCity)

--------------------------------------------------------------------------------
-- RebaseTo() is called after one of our aircraft is rebased
-- (debug only; left unregistered)
--------------------------------------------------------------------------------
local function OnRebaseTo(iPlayer, iUnit, iPlotX, iPlotY)
  local pPlot = Map.GetPlot(iPlotX, iPlotY)
  local pPlayer = Players[iPlayer]
  if not pPlot or not pPlayer then
    return
  end

  local pCity = pPlot:GetPlotCity()
  local pUnit = pPlayer:GetUnitByID(iUnit)
  if not pUnit then
    return
  end

  print(string.format("%s rebased to %s (%s, %s)", tostring(pUnit:GetName()), pCity and tostring(pCity:GetName()) or "", tostring(iPlotX), tostring(iPlotY)))
end
-- GameEvents.RebaseTo.Add(OnRebaseTo)

--------------------------------------------------------------------------------
-- Move one aircraft out of a former ally's city, or kill it if nowhere to go
--------------------------------------------------------------------------------
local function EvacuateUnit(pUnit, pPlayer, iMajor)
  local pBestPlot = FindBestPlot(pUnit)

  if pBestPlot then
    -- pUnit:SetXY(pBestPlot:GetX(), pBestPlot:GetY())
    pUnit:RebaseAt(pBestPlot:GetX(), pBestPlot:GetY())
    return
  end

  -- Nowhere to go. Grab everything we need for the notification before killing the unit.
  if pPlayer:IsHuman() then
    local iX = pUnit:GetX()
    local iY = pUnit:GetY()
    local iUnitType = pUnit:GetUnitType()
    local sName = pUnit:GetName()

    -- A failed notification must never stop the unit from being removed
    local bOk, sError = pcall(function()
      local sHeading = Locale.ConvertTextKey("TXT_KEY_CS_AIRBASE_UNABLE_TO_REBASE")
      local sText = Locale.ConvertTextKey("TXT_KEY_CS_AIRBASE_UNABLE_TO_REBASE_TEXT", sName)
      pPlayer:AddNotification(NotificationTypes.NOTIFICATION_UNIT_DIED, sText, sHeading, iX, iY, iUnitType, iMajor)
    end)
    if not bOk then
      print("CS Airbases: notification failed: " .. tostring(sError))
    end
  end

  pUnit:Kill(false)
end

--------------------------------------------------------------------------------
-- MinorAlliesChanged() is called when our status with a CS changes
--------------------------------------------------------------------------------
local function OnMinorAlliesChangedInternal(iMinor, iMajor, bIsAlly)
  if bIsAlly then
    return
  end

  local pMinor = Players[iMinor]
  local pPlayer = Players[iMajor]
  if not pMinor or not pPlayer then
    return
  end

  for pCity in pMinor:Cities() do
    local pPlot = pCity:Plot()

    if pPlot then
      -- Collect the units first: killing or moving a unit while iterating
      -- shifts the plot's unit indices and can return nil / skip units.
      -- Only the former ally's AIR units are evacuated; anything else
      -- standing here is none of our business and must not be killed.
      local tUnits = {}
      for i = 0, pPlot:GetNumUnits() - 1, 1 do
        local pUnit = pPlot:GetUnit(i)
        if pUnit
          and pUnit:GetOwner() == iMajor
          and pUnit:GetDomainType() == DomainTypes.DOMAIN_AIR then
          tUnits[#tUnits + 1] = pUnit
        end
      end

      for _, pUnit in ipairs(tUnits) do
        -- One bad unit must not abort the evacuation of the others
        local bOk, sError = pcall(EvacuateUnit, pUnit, pPlayer, iMajor)
        if not bOk then
          print("CS Airbases: error evacuating unit: " .. tostring(sError))
        end
      end
    end
  end
end

local function OnMinorAlliesChanged(iMinor, iMajor, bIsAlly, iOldFriendship, iNewFriendship)
  local bOk, sError = pcall(OnMinorAlliesChangedInternal, iMinor, iMajor, bIsAlly)
  if not bOk then
    print("CS Airbases: error in OnMinorAlliesChanged: " .. tostring(sError))
  end
end
GameEvents.MinorAlliesChanged.Add(OnMinorAlliesChanged)