-- LuxuryBonus_Data.sql  (load with OnModActivated > UpdateDatabase)

INSERT INTO BuildingClasses (Type, DefaultBuilding, Description) VALUES ('BUILDINGCLASS_LUXB_PRODUCTION', 'BUILDING_LUXB_PRODUCTION', 'TXT_KEY_LUXB');
INSERT INTO Buildings (Type, BuildingClass, Description, Cost, FaithCost, GreatWorkCount, NeverCapture, NukeImmune, ConquestProb, PortraitIndex, IconAtlas)
    VALUES ('BUILDING_LUXB_PRODUCTION', 'BUILDINGCLASS_LUXB_PRODUCTION', 'TXT_KEY_LUXB', -1, -1, -1, 1, 1, 0, 19, 'BW_ATLAS_1');
INSERT INTO Building_GlobalYieldModifiers (BuildingType, YieldType, Yield) VALUES ('BUILDING_LUXB_PRODUCTION', 'YIELD_PRODUCTION', 1);
INSERT INTO BuildingClasses (Type, DefaultBuilding, Description) VALUES ('BUILDINGCLASS_LUXB_GOLD', 'BUILDING_LUXB_GOLD', 'TXT_KEY_LUXB');
INSERT INTO Buildings (Type, BuildingClass, Description, Cost, FaithCost, GreatWorkCount, NeverCapture, NukeImmune, ConquestProb, PortraitIndex, IconAtlas)
    VALUES ('BUILDING_LUXB_GOLD', 'BUILDINGCLASS_LUXB_GOLD', 'TXT_KEY_LUXB', -1, -1, -1, 1, 1, 0, 19, 'BW_ATLAS_1');
INSERT INTO Building_GlobalYieldModifiers (BuildingType, YieldType, Yield) VALUES ('BUILDING_LUXB_GOLD', 'YIELD_GOLD', 1);
INSERT INTO BuildingClasses (Type, DefaultBuilding, Description) VALUES ('BUILDINGCLASS_LUXB_SCIENCE', 'BUILDING_LUXB_SCIENCE', 'TXT_KEY_LUXB');
INSERT INTO Buildings (Type, BuildingClass, Description, Cost, FaithCost, GreatWorkCount, NeverCapture, NukeImmune, ConquestProb, PortraitIndex, IconAtlas)
    VALUES ('BUILDING_LUXB_SCIENCE', 'BUILDINGCLASS_LUXB_SCIENCE', 'TXT_KEY_LUXB', -1, -1, -1, 1, 1, 0, 19, 'BW_ATLAS_1');
INSERT INTO Building_GlobalYieldModifiers (BuildingType, YieldType, Yield) VALUES ('BUILDING_LUXB_SCIENCE', 'YIELD_SCIENCE', 1);
INSERT INTO BuildingClasses (Type, DefaultBuilding, Description) VALUES ('BUILDINGCLASS_LUXB_FOOD', 'BUILDING_LUXB_FOOD', 'TXT_KEY_LUXB');
INSERT INTO Buildings (Type, BuildingClass, Description, Cost, FaithCost, GreatWorkCount, NeverCapture, NukeImmune, ConquestProb, PortraitIndex, IconAtlas)
    VALUES ('BUILDING_LUXB_FOOD', 'BUILDINGCLASS_LUXB_FOOD', 'TXT_KEY_LUXB', -1, -1, -1, 1, 1, 0, 19, 'BW_ATLAS_1');
INSERT INTO Building_GlobalYieldModifiers (BuildingType, YieldType, Yield) VALUES ('BUILDING_LUXB_FOOD', 'YIELD_FOOD', 1);
INSERT INTO BuildingClasses (Type, DefaultBuilding, Description) VALUES ('BUILDINGCLASS_LUXB_CULTURE', 'BUILDING_LUXB_CULTURE', 'TXT_KEY_LUXB');
INSERT INTO Buildings (Type, BuildingClass, Description, Cost, FaithCost, GreatWorkCount, NeverCapture, NukeImmune, ConquestProb, PortraitIndex, IconAtlas, GlobalCultureRateModifier)
    VALUES ('BUILDING_LUXB_CULTURE', 'BUILDINGCLASS_LUXB_CULTURE', 'TXT_KEY_LUXB', -1, -1, -1, 1, 1, 0, 19, 'BW_ATLAS_1', 1);
INSERT INTO BuildingClasses (Type, DefaultBuilding, Description) VALUES ('BUILDINGCLASS_LUXB_GREATPEOPLE', 'BUILDING_LUXB_GREATPEOPLE', 'TXT_KEY_LUXB');
INSERT INTO Buildings (Type, BuildingClass, Description, Cost, FaithCost, GreatWorkCount, NeverCapture, NukeImmune, ConquestProb, PortraitIndex, IconAtlas, GlobalGreatPeopleRateModifier)
    VALUES ('BUILDING_LUXB_GREATPEOPLE', 'BUILDINGCLASS_LUXB_GREATPEOPLE', 'TXT_KEY_LUXB', -1, -1, -1, 1, 1, 0, 19, 'BW_ATLAS_1', 1);
INSERT INTO BuildingClasses (Type, DefaultBuilding, Description) VALUES ('BUILDINGCLASS_LUXB_GOLDENAGE', 'BUILDING_LUXB_GOLDENAGE', 'TXT_KEY_LUXB');
INSERT INTO Buildings (Type, BuildingClass, Description, Cost, FaithCost, GreatWorkCount, NeverCapture, NukeImmune, ConquestProb, PortraitIndex, IconAtlas, GoldenAgeModifier)
    VALUES ('BUILDING_LUXB_GOLDENAGE', 'BUILDINGCLASS_LUXB_GOLDENAGE', 'TXT_KEY_LUXB', -1, -1, -1, 1, 1, 0, 19, 'BW_ATLAS_1', 1);
INSERT INTO BuildingClasses (Type, DefaultBuilding, Description) VALUES ('BUILDINGCLASS_LUXB_BORDERGROWTH', 'BUILDING_LUXB_BORDERGROWTH', 'TXT_KEY_LUXB');
INSERT INTO Buildings (Type, BuildingClass, Description, Cost, FaithCost, GreatWorkCount, NeverCapture, NukeImmune, ConquestProb, PortraitIndex, IconAtlas, GlobalPlotCultureCostModifier)
    VALUES ('BUILDING_LUXB_BORDERGROWTH', 'BUILDINGCLASS_LUXB_BORDERGROWTH', 'TXT_KEY_LUXB', -1, -1, -1, 1, 1, 0, 19, 'BW_ATLAS_1', -1);
INSERT INTO BuildingClasses (Type, DefaultBuilding, Description) VALUES ('BUILDINGCLASS_LUXB_TILECOST', 'BUILDING_LUXB_TILECOST', 'TXT_KEY_LUXB');
INSERT INTO Buildings (Type, BuildingClass, Description, Cost, FaithCost, GreatWorkCount, NeverCapture, NukeImmune, ConquestProb, PortraitIndex, IconAtlas, GlobalPlotBuyCostModifier)
    VALUES ('BUILDING_LUXB_TILECOST', 'BUILDINGCLASS_LUXB_TILECOST', 'TXT_KEY_LUXB', -1, -1, -1, 1, 1, 0, 19, 'BW_ATLAS_1', -1);
INSERT INTO BuildingClasses (Type, DefaultBuilding, Description) VALUES ('BUILDINGCLASS_LUXB_POLICYCOST', 'BUILDING_LUXB_POLICYCOST', 'TXT_KEY_LUXB');
INSERT INTO Buildings (Type, BuildingClass, Description, Cost, FaithCost, GreatWorkCount, NeverCapture, NukeImmune, ConquestProb, PortraitIndex, IconAtlas, PolicyCostModifier)
    VALUES ('BUILDING_LUXB_POLICYCOST', 'BUILDINGCLASS_LUXB_POLICYCOST', 'TXT_KEY_LUXB', -1, -1, -1, 1, 1, 0, 19, 'BW_ATLAS_1', -1);
INSERT INTO BuildingClasses (Type, DefaultBuilding, Description) VALUES ('BUILDINGCLASS_LUXB_UPGRADECOST', 'BUILDING_LUXB_UPGRADECOST', 'TXT_KEY_LUXB');
INSERT INTO Buildings (Type, BuildingClass, Description, Cost, FaithCost, GreatWorkCount, NeverCapture, NukeImmune, ConquestProb, PortraitIndex, IconAtlas, UnitUpgradeCostMod)
    VALUES ('BUILDING_LUXB_UPGRADECOST', 'BUILDINGCLASS_LUXB_UPGRADECOST', 'TXT_KEY_LUXB', -1, -1, -1, 1, 1, 0, 19, 'BW_ATLAS_1', -1);
INSERT INTO BuildingClasses (Type, DefaultBuilding, Description) VALUES ('BUILDINGCLASS_LUXB_COMBAT', 'BUILDING_LUXB_COMBAT', 'TXT_KEY_LUXB');
INSERT INTO Buildings (Type, BuildingClass, Description, Cost, FaithCost, GreatWorkCount, NeverCapture, NukeImmune, ConquestProb, PortraitIndex, IconAtlas)
    VALUES ('BUILDING_LUXB_COMBAT', 'BUILDINGCLASS_LUXB_COMBAT', 'TXT_KEY_LUXB', -1, -1, -1, 1, 1, 0, 19, 'BW_ATLAS_1');
INSERT INTO BuildingClasses (Type, DefaultBuilding, Description) VALUES ('BUILDINGCLASS_LUXB_DEFENSE', 'BUILDING_LUXB_DEFENSE', 'TXT_KEY_LUXB');
INSERT INTO Buildings (Type, BuildingClass, Description, Cost, FaithCost, GreatWorkCount, NeverCapture, NukeImmune, ConquestProb, PortraitIndex, IconAtlas)
    VALUES ('BUILDING_LUXB_DEFENSE', 'BUILDINGCLASS_LUXB_DEFENSE', 'TXT_KEY_LUXB', -1, -1, -1, 1, 1, 0, 19, 'BW_ATLAS_1');


INSERT INTO Language_en_US (Tag, Text) VALUES ('TXT_KEY_LUXB', 'Luxury Surplus');

INSERT INTO BuildingClasses (Type, DefaultBuilding, Description) VALUES ('BUILDINGCLASS_LUXB_ATTACK', 'BUILDING_LUXB_ATTACK', 'TXT_KEY_LUXB');
INSERT INTO Buildings (Type, BuildingClass, Description, Cost, FaithCost, GreatWorkCount, NeverCapture, NukeImmune, ConquestProb, PortraitIndex, IconAtlas)
    VALUES ('BUILDING_LUXB_ATTACK', 'BUILDINGCLASS_LUXB_ATTACK', 'TXT_KEY_LUXB', -1, -1, -1, 1, 1, 0, 19, 'BW_ATLAS_1');
INSERT INTO BuildingClasses (Type, DefaultBuilding, Description) VALUES ('BUILDINGCLASS_LUXB_RANGEDATTACK', 'BUILDING_LUXB_RANGEDATTACK', 'TXT_KEY_LUXB');
INSERT INTO Buildings (Type, BuildingClass, Description, Cost, FaithCost, GreatWorkCount, NeverCapture, NukeImmune, ConquestProb, PortraitIndex, IconAtlas)
    VALUES ('BUILDING_LUXB_RANGEDATTACK', 'BUILDINGCLASS_LUXB_RANGEDATTACK', 'TXT_KEY_LUXB', -1, -1, -1, 1, 1, 0, 19, 'BW_ATLAS_1');

INSERT INTO BuildingClasses (Type, DefaultBuilding, Description) VALUES ('BUILDINGCLASS_LUXB_CITYFOOD', 'BUILDING_LUXB_CITYFOOD', 'TXT_KEY_LUXB');
INSERT INTO Buildings (Type, BuildingClass, Description, Cost, FaithCost, GreatWorkCount, NeverCapture, NukeImmune, ConquestProb, PortraitIndex, IconAtlas)
    VALUES ('BUILDING_LUXB_CITYFOOD', 'BUILDINGCLASS_LUXB_CITYFOOD', 'TXT_KEY_LUXB', -1, -1, -1, 1, 1, 0, 19, 'BW_ATLAS_1');
INSERT INTO Building_YieldChanges (BuildingType, YieldType, Yield) VALUES ('BUILDING_LUXB_CITYFOOD', 'YIELD_FOOD', 1);
INSERT INTO BuildingClasses (Type, DefaultBuilding, Description) VALUES ('BUILDINGCLASS_LUXB_CITYSCIENCE', 'BUILDING_LUXB_CITYSCIENCE', 'TXT_KEY_LUXB');
INSERT INTO Buildings (Type, BuildingClass, Description, Cost, FaithCost, GreatWorkCount, NeverCapture, NukeImmune, ConquestProb, PortraitIndex, IconAtlas)
    VALUES ('BUILDING_LUXB_CITYSCIENCE', 'BUILDINGCLASS_LUXB_CITYSCIENCE', 'TXT_KEY_LUXB', -1, -1, -1, 1, 1, 0, 19, 'BW_ATLAS_1');
INSERT INTO Building_YieldChanges (BuildingType, YieldType, Yield) VALUES ('BUILDING_LUXB_CITYSCIENCE', 'YIELD_SCIENCE', 1);
INSERT INTO BuildingClasses (Type, DefaultBuilding, Description) VALUES ('BUILDINGCLASS_LUXB_CITYPRODUCTION', 'BUILDING_LUXB_CITYPRODUCTION', 'TXT_KEY_LUXB');
INSERT INTO Buildings (Type, BuildingClass, Description, Cost, FaithCost, GreatWorkCount, NeverCapture, NukeImmune, ConquestProb, PortraitIndex, IconAtlas)
    VALUES ('BUILDING_LUXB_CITYPRODUCTION', 'BUILDINGCLASS_LUXB_CITYPRODUCTION', 'TXT_KEY_LUXB', -1, -1, -1, 1, 1, 0, 19, 'BW_ATLAS_1');
INSERT INTO Building_YieldChanges (BuildingType, YieldType, Yield) VALUES ('BUILDING_LUXB_CITYPRODUCTION', 'YIELD_PRODUCTION', 1);
INSERT INTO BuildingClasses (Type, DefaultBuilding, Description) VALUES ('BUILDINGCLASS_LUXB_CITYCULTURE', 'BUILDING_LUXB_CITYCULTURE', 'TXT_KEY_LUXB');
INSERT INTO Buildings (Type, BuildingClass, Description, Cost, FaithCost, GreatWorkCount, NeverCapture, NukeImmune, ConquestProb, PortraitIndex, IconAtlas)
    VALUES ('BUILDING_LUXB_CITYCULTURE', 'BUILDINGCLASS_LUXB_CITYCULTURE', 'TXT_KEY_LUXB', -1, -1, -1, 1, 1, 0, 19, 'BW_ATLAS_1');
INSERT INTO Building_YieldChanges (BuildingType, YieldType, Yield) VALUES ('BUILDING_LUXB_CITYCULTURE', 'YIELD_CULTURE', 1);
INSERT INTO BuildingClasses (Type, DefaultBuilding, Description) VALUES ('BUILDINGCLASS_LUXB_CITYGOLD', 'BUILDING_LUXB_CITYGOLD', 'TXT_KEY_LUXB');
INSERT INTO Buildings (Type, BuildingClass, Description, Cost, FaithCost, GreatWorkCount, NeverCapture, NukeImmune, ConquestProb, PortraitIndex, IconAtlas)
    VALUES ('BUILDING_LUXB_CITYGOLD', 'BUILDINGCLASS_LUXB_CITYGOLD', 'TXT_KEY_LUXB', -1, -1, -1, 1, 1, 0, 19, 'BW_ATLAS_1');
INSERT INTO Building_YieldChanges (BuildingType, YieldType, Yield) VALUES ('BUILDING_LUXB_CITYGOLD', 'YIELD_GOLD', 1);
INSERT INTO BuildingClasses (Type, DefaultBuilding, Description) VALUES ('BUILDINGCLASS_LUXB_FAITH', 'BUILDING_LUXB_FAITH', 'TXT_KEY_LUXB');
INSERT INTO Buildings (Type, BuildingClass, Description, Cost, FaithCost, GreatWorkCount, NeverCapture, NukeImmune, ConquestProb, PortraitIndex, IconAtlas)
    VALUES ('BUILDING_LUXB_FAITH', 'BUILDINGCLASS_LUXB_FAITH', 'TXT_KEY_LUXB', -1, -1, -1, 1, 1, 0, 19, 'BW_ATLAS_1');
INSERT INTO Building_YieldChanges (BuildingType, YieldType, Yield) VALUES ('BUILDING_LUXB_FAITH', 'YIELD_FAITH', 1);
INSERT INTO BuildingClasses (Type, DefaultBuilding, Description) VALUES ('BUILDINGCLASS_LUXB_HAPPINESS', 'BUILDING_LUXB_HAPPINESS', 'TXT_KEY_LUXB');
INSERT INTO Buildings (Type, BuildingClass, Description, Cost, FaithCost, GreatWorkCount, NeverCapture, NukeImmune, ConquestProb, PortraitIndex, IconAtlas, Happiness)
    VALUES ('BUILDING_LUXB_HAPPINESS', 'BUILDINGCLASS_LUXB_HAPPINESS', 'TXT_KEY_LUXB', -1, -1, -1, 1, 1, 0, 19, 'BW_ATLAS_1', 1);
INSERT INTO BuildingClasses (Type, DefaultBuilding, Description) VALUES ('BUILDINGCLASS_LUXB_GOLDENAGEPOINTS', 'BUILDING_LUXB_GOLDENAGEPOINTS', 'TXT_KEY_LUXB');
INSERT INTO Buildings (Type, BuildingClass, Description, Cost, FaithCost, GreatWorkCount, NeverCapture, NukeImmune, ConquestProb, PortraitIndex, IconAtlas)
    VALUES ('BUILDING_LUXB_GOLDENAGEPOINTS', 'BUILDINGCLASS_LUXB_GOLDENAGEPOINTS', 'TXT_KEY_LUXB', -1, -1, -1, 1, 1, 0, 19, 'BW_ATLAS_1');

INSERT INTO BuildingClasses (Type, DefaultBuilding, Description) VALUES ('BUILDINGCLASS_LUXB_JUNGLEFOOD', 'BUILDING_LUXB_JUNGLEFOOD', 'TXT_KEY_LUXB');
INSERT INTO Buildings (Type, BuildingClass, Description, Cost, FaithCost, GreatWorkCount, NeverCapture, NukeImmune, ConquestProb, PortraitIndex, IconAtlas)
    VALUES ('BUILDING_LUXB_JUNGLEFOOD', 'BUILDINGCLASS_LUXB_JUNGLEFOOD', 'TXT_KEY_LUXB', -1, -1, -1, 1, 1, 0, 19, 'BW_ATLAS_1');
INSERT INTO Building_FeatureYieldChanges (BuildingType, FeatureType, YieldType, Yield) VALUES ('BUILDING_LUXB_JUNGLEFOOD', 'FEATURE_JUNGLE', 'YIELD_FOOD', 1);
INSERT INTO BuildingClasses (Type, DefaultBuilding, Description) VALUES ('BUILDINGCLASS_LUXB_SEAGOLD', 'BUILDING_LUXB_SEAGOLD', 'TXT_KEY_LUXB');
INSERT INTO Buildings (Type, BuildingClass, Description, Cost, FaithCost, GreatWorkCount, NeverCapture, NukeImmune, ConquestProb, PortraitIndex, IconAtlas)
    VALUES ('BUILDING_LUXB_SEAGOLD', 'BUILDINGCLASS_LUXB_SEAGOLD', 'TXT_KEY_LUXB', -1, -1, -1, 1, 1, 0, 19, 'BW_ATLAS_1');
INSERT INTO Building_SeaPlotYieldChanges (BuildingType, YieldType, Yield) VALUES ('BUILDING_LUXB_SEAGOLD', 'YIELD_GOLD', 1);
INSERT INTO BuildingClasses (Type, DefaultBuilding, Description) VALUES ('BUILDINGCLASS_LUXB_RIVERPRODUCTION', 'BUILDING_LUXB_RIVERPRODUCTION', 'TXT_KEY_LUXB');
INSERT INTO Buildings (Type, BuildingClass, Description, Cost, FaithCost, GreatWorkCount, NeverCapture, NukeImmune, ConquestProb, PortraitIndex, IconAtlas)
    VALUES ('BUILDING_LUXB_RIVERPRODUCTION', 'BUILDINGCLASS_LUXB_RIVERPRODUCTION', 'TXT_KEY_LUXB', -1, -1, -1, 1, 1, 0, 19, 'BW_ATLAS_1');
INSERT INTO Building_RiverPlotYieldChanges (BuildingType, YieldType, Yield) VALUES ('BUILDING_LUXB_RIVERPRODUCTION', 'YIELD_PRODUCTION', 1);
INSERT INTO BuildingClasses (Type, DefaultBuilding, Description) VALUES ('BUILDINGCLASS_LUXB_FORESTGOLD', 'BUILDING_LUXB_FORESTGOLD', 'TXT_KEY_LUXB');
INSERT INTO Buildings (Type, BuildingClass, Description, Cost, FaithCost, GreatWorkCount, NeverCapture, NukeImmune, ConquestProb, PortraitIndex, IconAtlas)
    VALUES ('BUILDING_LUXB_FORESTGOLD', 'BUILDINGCLASS_LUXB_FORESTGOLD', 'TXT_KEY_LUXB', -1, -1, -1, 1, 1, 0, 19, 'BW_ATLAS_1');
INSERT INTO Building_FeatureYieldChanges (BuildingType, FeatureType, YieldType, Yield) VALUES ('BUILDING_LUXB_FORESTGOLD', 'FEATURE_FOREST', 'YIELD_GOLD', 1);
INSERT INTO BuildingClasses (Type, DefaultBuilding, Description) VALUES ('BUILDINGCLASS_LUXB_CSINFLUENCE', 'BUILDING_LUXB_CSINFLUENCE', 'TXT_KEY_LUXB');
INSERT INTO Buildings (Type, BuildingClass, Description, Cost, FaithCost, GreatWorkCount, NeverCapture, NukeImmune, ConquestProb, PortraitIndex, IconAtlas)
    VALUES ('BUILDING_LUXB_CSINFLUENCE', 'BUILDINGCLASS_LUXB_CSINFLUENCE', 'TXT_KEY_LUXB', -1, -1, -1, 1, 1, 0, 19, 'BW_ATLAS_1');

INSERT INTO BuildingClasses (Type, DefaultBuilding, Description) VALUES ('BUILDINGCLASS_LUXB_WETLANDPRODUCTION', 'BUILDING_LUXB_WETLANDPRODUCTION', 'TXT_KEY_LUXB');
INSERT INTO Buildings (Type, BuildingClass, Description, Cost, FaithCost, GreatWorkCount, NeverCapture, NukeImmune, ConquestProb, PortraitIndex, IconAtlas)
    VALUES ('BUILDING_LUXB_WETLANDPRODUCTION', 'BUILDINGCLASS_LUXB_WETLANDPRODUCTION', 'TXT_KEY_LUXB', -1, -1, -1, 1, 1, 0, 19, 'BW_ATLAS_1');
INSERT INTO Building_FeatureYieldChanges (BuildingType, FeatureType, YieldType, Yield) VALUES ('BUILDING_LUXB_WETLANDPRODUCTION', 'FEATURE_FLOOD_PLAINS', 'YIELD_PRODUCTION', 1);



INSERT INTO BuildingClasses (Type, DefaultBuilding, Description) VALUES ('BUILDINGCLASS_LUXB_SEAFOOD', 'BUILDING_LUXB_SEAFOOD', 'TXT_KEY_LUXB');
INSERT INTO Buildings (Type, BuildingClass, Description, Cost, FaithCost, GreatWorkCount, NeverCapture, NukeImmune, ConquestProb, PortraitIndex, IconAtlas)
    VALUES ('BUILDING_LUXB_SEAFOOD', 'BUILDINGCLASS_LUXB_SEAFOOD', 'TXT_KEY_LUXB', -1, -1, -1, 1, 1, 0, 19, 'BW_ATLAS_1');
INSERT INTO Building_SeaPlotYieldChanges (BuildingType, YieldType, Yield) VALUES ('BUILDING_LUXB_SEAFOOD', 'YIELD_FOOD', 1);
INSERT INTO BuildingClasses (Type, DefaultBuilding, Description) VALUES ('BUILDINGCLASS_LUXB_CITYDEFENSE', 'BUILDING_LUXB_CITYDEFENSE', 'TXT_KEY_LUXB');
INSERT INTO Buildings (Type, BuildingClass, Description, Cost, FaithCost, GreatWorkCount, NeverCapture, NukeImmune, ConquestProb, PortraitIndex, IconAtlas, GlobalDefenseMod)
    VALUES ('BUILDING_LUXB_CITYDEFENSE', 'BUILDINGCLASS_LUXB_CITYDEFENSE', 'TXT_KEY_LUXB', -1, -1, -1, 1, 1, 0, 19, 'BW_ATLAS_1', 1);

INSERT INTO UnitPromotions (Type, Description, Help, Sound, CannotBeChosen, LostWithUpgrade, PortraitIndex, IconAtlas, PediaType, PediaEntry, CombatPercent)
    VALUES ('PROMOTION_LUXB_COMBAT_5', 'TXT_KEY_LUXB_COMBAT_5', 'TXT_KEY_LUXB_COMBAT_5', 'AS2D_IF_LEVELUP', 1, 0, 59, 'ABILITY_ATLAS', 'PEDIA_ATTRIBUTES', 'TXT_KEY_LUXB_COMBAT_5', 5);
INSERT INTO Language_en_US (Tag, Text) VALUES ('TXT_KEY_LUXB_COMBAT_5', 'Luxuries: +5% combat strength');
INSERT INTO UnitPromotions (Type, Description, Help, Sound, CannotBeChosen, LostWithUpgrade, PortraitIndex, IconAtlas, PediaType, PediaEntry, CombatPercent)
    VALUES ('PROMOTION_LUXB_COMBAT_10', 'TXT_KEY_LUXB_COMBAT_10', 'TXT_KEY_LUXB_COMBAT_10', 'AS2D_IF_LEVELUP', 1, 0, 59, 'ABILITY_ATLAS', 'PEDIA_ATTRIBUTES', 'TXT_KEY_LUXB_COMBAT_10', 10);
INSERT INTO Language_en_US (Tag, Text) VALUES ('TXT_KEY_LUXB_COMBAT_10', 'Luxuries: +10% combat strength');
INSERT INTO UnitPromotions (Type, Description, Help, Sound, CannotBeChosen, LostWithUpgrade, PortraitIndex, IconAtlas, PediaType, PediaEntry, CombatPercent)
    VALUES ('PROMOTION_LUXB_COMBAT_15', 'TXT_KEY_LUXB_COMBAT_15', 'TXT_KEY_LUXB_COMBAT_15', 'AS2D_IF_LEVELUP', 1, 0, 59, 'ABILITY_ATLAS', 'PEDIA_ATTRIBUTES', 'TXT_KEY_LUXB_COMBAT_15', 15);
INSERT INTO Language_en_US (Tag, Text) VALUES ('TXT_KEY_LUXB_COMBAT_15', 'Luxuries: +15% combat strength');
INSERT INTO UnitPromotions (Type, Description, Help, Sound, CannotBeChosen, LostWithUpgrade, PortraitIndex, IconAtlas, PediaType, PediaEntry, DefenseMod)
    VALUES ('PROMOTION_LUXB_DEFENSE_5', 'TXT_KEY_LUXB_DEFENSE_5', 'TXT_KEY_LUXB_DEFENSE_5', 'AS2D_IF_LEVELUP', 1, 0, 59, 'ABILITY_ATLAS', 'PEDIA_ATTRIBUTES', 'TXT_KEY_LUXB_DEFENSE_5', 5);
INSERT INTO Language_en_US (Tag, Text) VALUES ('TXT_KEY_LUXB_DEFENSE_5', 'Luxuries: +5% defense');
INSERT INTO UnitPromotions (Type, Description, Help, Sound, CannotBeChosen, LostWithUpgrade, PortraitIndex, IconAtlas, PediaType, PediaEntry, DefenseMod)
    VALUES ('PROMOTION_LUXB_DEFENSE_10', 'TXT_KEY_LUXB_DEFENSE_10', 'TXT_KEY_LUXB_DEFENSE_10', 'AS2D_IF_LEVELUP', 1, 0, 59, 'ABILITY_ATLAS', 'PEDIA_ATTRIBUTES', 'TXT_KEY_LUXB_DEFENSE_10', 10);
INSERT INTO Language_en_US (Tag, Text) VALUES ('TXT_KEY_LUXB_DEFENSE_10', 'Luxuries: +10% defense');
INSERT INTO UnitPromotions (Type, Description, Help, Sound, CannotBeChosen, LostWithUpgrade, PortraitIndex, IconAtlas, PediaType, PediaEntry, DefenseMod)
    VALUES ('PROMOTION_LUXB_DEFENSE_15', 'TXT_KEY_LUXB_DEFENSE_15', 'TXT_KEY_LUXB_DEFENSE_15', 'AS2D_IF_LEVELUP', 1, 0, 59, 'ABILITY_ATLAS', 'PEDIA_ATTRIBUTES', 'TXT_KEY_LUXB_DEFENSE_15', 15);
INSERT INTO Language_en_US (Tag, Text) VALUES ('TXT_KEY_LUXB_DEFENSE_15', 'Luxuries: +15% defense');
INSERT INTO UnitPromotions (Type, Description, Help, Sound, CannotBeChosen, LostWithUpgrade, PortraitIndex, IconAtlas, PediaType, PediaEntry, AttackMod)
    VALUES ('PROMOTION_LUXB_ATTACK_5', 'TXT_KEY_LUXB_ATTACK_5', 'TXT_KEY_LUXB_ATTACK_5', 'AS2D_IF_LEVELUP', 1, 0, 59, 'ABILITY_ATLAS', 'PEDIA_ATTRIBUTES', 'TXT_KEY_LUXB_ATTACK_5', 5);
INSERT INTO Language_en_US (Tag, Text) VALUES ('TXT_KEY_LUXB_ATTACK_5', 'Luxuries: +5% attack strength');
INSERT INTO UnitPromotions (Type, Description, Help, Sound, CannotBeChosen, LostWithUpgrade, PortraitIndex, IconAtlas, PediaType, PediaEntry, AttackMod)
    VALUES ('PROMOTION_LUXB_ATTACK_10', 'TXT_KEY_LUXB_ATTACK_10', 'TXT_KEY_LUXB_ATTACK_10', 'AS2D_IF_LEVELUP', 1, 0, 59, 'ABILITY_ATLAS', 'PEDIA_ATTRIBUTES', 'TXT_KEY_LUXB_ATTACK_10', 10);
INSERT INTO Language_en_US (Tag, Text) VALUES ('TXT_KEY_LUXB_ATTACK_10', 'Luxuries: +10% attack strength');
INSERT INTO UnitPromotions (Type, Description, Help, Sound, CannotBeChosen, LostWithUpgrade, PortraitIndex, IconAtlas, PediaType, PediaEntry, AttackMod)
    VALUES ('PROMOTION_LUXB_ATTACK_15', 'TXT_KEY_LUXB_ATTACK_15', 'TXT_KEY_LUXB_ATTACK_15', 'AS2D_IF_LEVELUP', 1, 0, 59, 'ABILITY_ATLAS', 'PEDIA_ATTRIBUTES', 'TXT_KEY_LUXB_ATTACK_15', 15);
INSERT INTO Language_en_US (Tag, Text) VALUES ('TXT_KEY_LUXB_ATTACK_15', 'Luxuries: +15% attack strength');
INSERT INTO UnitPromotions (Type, Description, Help, Sound, CannotBeChosen, LostWithUpgrade, PortraitIndex, IconAtlas, PediaType, PediaEntry, RangedAttackModifier)
    VALUES ('PROMOTION_LUXB_RANGEDATTACK_5', 'TXT_KEY_LUXB_RANGEDATTACK_5', 'TXT_KEY_LUXB_RANGEDATTACK_5', 'AS2D_IF_LEVELUP', 1, 0, 59, 'ABILITY_ATLAS', 'PEDIA_ATTRIBUTES', 'TXT_KEY_LUXB_RANGEDATTACK_5', 5);
INSERT INTO Language_en_US (Tag, Text) VALUES ('TXT_KEY_LUXB_RANGEDATTACK_5', 'Luxuries: +5% ranged attack');
INSERT INTO UnitPromotions (Type, Description, Help, Sound, CannotBeChosen, LostWithUpgrade, PortraitIndex, IconAtlas, PediaType, PediaEntry, RangedAttackModifier)
    VALUES ('PROMOTION_LUXB_RANGEDATTACK_10', 'TXT_KEY_LUXB_RANGEDATTACK_10', 'TXT_KEY_LUXB_RANGEDATTACK_10', 'AS2D_IF_LEVELUP', 1, 0, 59, 'ABILITY_ATLAS', 'PEDIA_ATTRIBUTES', 'TXT_KEY_LUXB_RANGEDATTACK_10', 10);
INSERT INTO Language_en_US (Tag, Text) VALUES ('TXT_KEY_LUXB_RANGEDATTACK_10', 'Luxuries: +10% ranged attack');
INSERT INTO UnitPromotions (Type, Description, Help, Sound, CannotBeChosen, LostWithUpgrade, PortraitIndex, IconAtlas, PediaType, PediaEntry, RangedAttackModifier)
    VALUES ('PROMOTION_LUXB_RANGEDATTACK_15', 'TXT_KEY_LUXB_RANGEDATTACK_15', 'TXT_KEY_LUXB_RANGEDATTACK_15', 'AS2D_IF_LEVELUP', 1, 0, 59, 'ABILITY_ATLAS', 'PEDIA_ATTRIBUTES', 'TXT_KEY_LUXB_RANGEDATTACK_15', 15);
INSERT INTO Language_en_US (Tag, Text) VALUES ('TXT_KEY_LUXB_RANGEDATTACK_15', 'Luxuries: +15% ranged attack');

INSERT INTO BuildingClasses (Type, DefaultBuilding, Description) VALUES ('BUILDINGCLASS_LUXB_SEAPRODUCTION', 'BUILDING_LUXB_SEAPRODUCTION', 'TXT_KEY_LUXB');
INSERT INTO Buildings (Type, BuildingClass, Description, Cost, FaithCost, GreatWorkCount, NeverCapture, NukeImmune, ConquestProb, PortraitIndex, IconAtlas)
    VALUES ('BUILDING_LUXB_SEAPRODUCTION', 'BUILDINGCLASS_LUXB_SEAPRODUCTION', 'TXT_KEY_LUXB', -1, -1, -1, 1, 1, 0, 19, 'BW_ATLAS_1');
INSERT INTO Building_SeaPlotYieldChanges (BuildingType, YieldType, Yield) VALUES ('BUILDING_LUXB_SEAPRODUCTION', 'YIELD_PRODUCTION', 1);