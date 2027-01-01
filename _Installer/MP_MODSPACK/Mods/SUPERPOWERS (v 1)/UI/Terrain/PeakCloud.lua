local ENABLE_PEAK_CLOUDS = false  -- true = clouds on, false = clouds off

local eCloud = GameInfoTypes.IMPROVEMENT_PEAK_CLOUD

if eCloud then
  for i = 0, Map.GetNumPlots() - 1 do
    local p = Map.GetPlotByIndex(i)
    if p:IsMountain() then
      local eImprovement = p:GetImprovementType()
      if ENABLE_PEAK_CLOUDS then
        if p:GetFeatureType() == -1 and eImprovement == -1 then
          p:SetImprovementType(eCloud)
        end
      elseif eImprovement == eCloud then
        p:SetImprovementType(-1)  -- remove clouds already saved on the map
      end
    end
  end
end