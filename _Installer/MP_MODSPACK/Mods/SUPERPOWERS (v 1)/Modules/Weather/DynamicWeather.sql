INSERT INTO ArtDefine_LandmarkTypes (Type, LandmarkType, FriendlyName)
VALUES ('ART_DEF_IMPROVEMENT_DW_CLOUD', 'Improvement', 'DW Cloud');
INSERT INTO ArtDefine_Landmarks (Era, State, Scale, ImprovementType, LayoutHandler, ResourceType, Model, TerrainContour)
VALUES ('Any', 'Any', 2.0, 'ART_DEF_IMPROVEMENT_DW_CLOUD', 'ANIMATED', 'ART_DEF_RESOURCE_ALL', 'DW_Cloud.fxsxml', 1);
INSERT INTO Improvements (Type, Description, ArtDefineTag, GraphicalOnly, IgnoreOwnership, OutsideBorders, DestroyedWhenPillaged, PortraitIndex, IconAtlas)
VALUES ('IMPROVEMENT_DW_CLOUD', 'TXT_KEY_DW_CLOUD', 'ART_DEF_IMPROVEMENT_DW_CLOUD', 1, 1, 1, 0, 0, 'TERRAIN_ATLAS');
INSERT INTO Language_en_US (Tag, Text) VALUES ('TXT_KEY_DW_CLOUD', 'Cloud');
INSERT INTO ArtDefine_StrategicView (StrategicViewType, TileType, Asset)
VALUES ('ART_DEF_IMPROVEMENT_DW_CLOUD', 'Improvement', 'DW_SV.dds');

-- CLOUD SCALE: bigger = larger and probably higher (try 1.6 to 2.4)
UPDATE ArtDefine_Landmarks SET Scale = 2.8
WHERE ImprovementType = 'ART_DEF_IMPROVEMENT_DW_CLOUD';

-- UNIT PENALTIES for units under clouds (edit the numbers to taste)
INSERT INTO UnitPromotions (Type, Description, Help, Sound, CannotBeChosen, CombatPercent, MovesChange, PortraitIndex, IconAtlas, PediaType, PediaEntry)
VALUES ('PROMOTION_DW_CLOUD', 'TXT_KEY_PROMOTION_DW_CLOUD', 'TXT_KEY_PROMOTION_DW_CLOUD_HELP', 'AS2D_IF_LEVELUP', 1, -20, -1, 59, 'ABILITY_ATLAS', 'PEDIA_ATTRIBUTES', 'TXT_KEY_PROMOTION_DW_CLOUD');
INSERT INTO UnitPromotions (Type, Description, Help, Sound, CannotBeChosen, RangeChange, PortraitIndex, IconAtlas, PediaType, PediaEntry)
VALUES ('PROMOTION_DW_RANGE', 'TXT_KEY_PROMOTION_DW_RANGE', 'TXT_KEY_PROMOTION_DW_RANGE_HELP', 'AS2D_IF_LEVELUP', 1, -1, 59, 'ABILITY_ATLAS', 'PEDIA_ATTRIBUTES', 'TXT_KEY_PROMOTION_DW_RANGE');
INSERT INTO Language_en_US (Tag, Text) VALUES ('TXT_KEY_PROMOTION_DW_CLOUD', 'Under Clouds');
INSERT INTO Language_en_US (Tag, Text) VALUES ('TXT_KEY_PROMOTION_DW_CLOUD_HELP', '-20% Combat Strength and -1 Movement while under clouds.');
INSERT INTO Language_en_US (Tag, Text) VALUES ('TXT_KEY_PROMOTION_DW_RANGE', 'Poor Visibility');
INSERT INTO Language_en_US (Tag, Text) VALUES ('TXT_KEY_PROMOTION_DW_RANGE_HELP', '-1 Range while under clouds.');

-- BIG CENTRE CLOUD (change the 4.0 to resize it)
INSERT INTO ArtDefine_LandmarkTypes (Type, LandmarkType, FriendlyName)
VALUES ('ART_DEF_IMPROVEMENT_DW_BIG', 'Improvement', 'DW Big Cloud');
INSERT INTO ArtDefine_Landmarks (Era, State, Scale, ImprovementType, LayoutHandler, ResourceType, Model, TerrainContour)
VALUES ('Any', 'Any', 4.0, 'ART_DEF_IMPROVEMENT_DW_BIG', 'ANIMATED', 'ART_DEF_RESOURCE_ALL', 'DW_Cloud.fxsxml', 1);
INSERT INTO Improvements (Type, Description, ArtDefineTag, GraphicalOnly, IgnoreOwnership, OutsideBorders, DestroyedWhenPillaged, PortraitIndex, IconAtlas)
VALUES ('IMPROVEMENT_DW_BIG', 'TXT_KEY_DW_CLOUD', 'ART_DEF_IMPROVEMENT_DW_BIG', 1, 1, 1, 0, 0, 'TERRAIN_ATLAS');
INSERT INTO ArtDefine_StrategicView (StrategicViewType, TileType, Asset)
VALUES ('ART_DEF_IMPROVEMENT_DW_BIG', 'Improvement', 'DW_SV.dds');