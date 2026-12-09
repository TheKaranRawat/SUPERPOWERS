--DEPRECATE

DELETE FROM Unit_Builds
WHERE UnitType = 'UNIT_ROMAN_LEGION'
AND BuildType = 'BUILD_FORT';

-- Shorter movement time (0.5 = half the time)
UPDATE MovementRates SET TotalTime = TotalTime * 0.5;

-- Faster unit models and turning (1.5 = 50% faster)
--UPDATE ArtDefine_UnitMemberCombats SET MoveRate = ROUND(1.5 * MoveRate);
--UPDATE ArtDefine_UnitMemberCombats SET TurnRateMin = ROUND(1.5 * TurnRateMin) WHERE MoveRate > 0;
--ArtDefine_UnitMemberCombats SET TurnRateMax = ROUND(1.5 * TurnRateMax) WHERE MoveRate > 0;

-- 2x unit speed during combat
UPDATE ArtDefine_UnitMemberCombats SET MoveRate    = 2 * MoveRate;
UPDATE ArtDefine_UnitMemberCombats SET TurnRateMin = 2 * TurnRateMin WHERE MoveRate > 0;
UPDATE ArtDefine_UnitMemberCombats SET TurnRateMax = 2 * TurnRateMax WHERE MoveRate > 0;

-- Faster projectiles
UPDATE ArtDefine_UnitMemberCombatWeapons SET ProjectileSpeed = 2 * ProjectileSpeed;

------------------------------------------------------------------------------------------
-- specialists consume food

INSERT INTO SpecialistYields (SpecialistType, YieldType, Yield)
SELECT Type, 'YIELD_FOOD', -2
FROM Specialists
WHERE Type IN ('SPECIALIST_ENGINEER', 'SPECIALIST_MERCHANT', 'SPECIALIST_SCIENTIST', 'SPECIALIST_ARTIST', 'SPECIALIST_WRITER', 'SPECIALIST_MUSICIAN');