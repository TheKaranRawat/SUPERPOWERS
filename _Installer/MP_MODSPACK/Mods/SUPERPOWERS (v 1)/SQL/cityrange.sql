--DEPRECATE

DELETE FROM Unit_Builds
WHERE UnitType = 'UNIT_ROMAN_LEGION'
AND BuildType = 'BUILD_FORT';

------------------------------------------------------------------------------------------
-- specialists consume food

INSERT INTO SpecialistYields (SpecialistType, YieldType, Yield)
SELECT Type, 'YIELD_FOOD', -2
FROM Specialists
WHERE Type IN ('SPECIALIST_ENGINEER', 'SPECIALIST_MERCHANT', 'SPECIALIST_SCIENTIST', 'SPECIALIST_ARTIST', 'SPECIALIST_WRITER', 'SPECIALIST_MUSICIAN');