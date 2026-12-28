local eCloud = GameInfoTypes.IMPROVEMENT_PEAK_CLOUD

for i = 0, Map.GetNumPlots() - 1 do
  local p = Map.GetPlotByIndex(i)
  if p:IsMountain() and p:GetFeatureType() == -1 and p:GetImprovementType() == -1 then
    p:SetImprovementType(eCloud)
  end
end
