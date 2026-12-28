INSERT INTO Improvements (Type, Description, ArtDefineTag)
VALUES ('IMPROVEMENT_PEAK_CLOUD', 'Cloudy Peak', 'ART_DEF_IMPROVEMENT_PEAK_CLOUD');

INSERT INTO ArtDefine_LandmarkTypes (Type, LandmarkType, FriendlyName)
VALUES ('ART_DEF_IMPROVEMENT_PEAK_CLOUD', 'Improvement', 'Peak Cloud');

INSERT INTO ArtDefine_Landmarks
  (Era, State, Scale, ImprovementType, LayoutHandler, ResourceType, Model, TerrainContour)
VALUES ('Any', 'Any', 1.0, 'ART_DEF_IMPROVEMENT_PEAK_CLOUD', 'SNAPSHOT',
  'ART_DEF_RESOURCE_ALL', 'Feature_Fuji.fxsxml', 1);
