-- Shorter movement time (0.25 = a quarter of the time)
--UPDATE MovementRates SET TotalTime = TotalTime * 0.25;

-- 4x unit speed during combat
--UPDATE ArtDefine_UnitMemberCombats SET MoveRate    = 4 * MoveRate;
--UPDATE ArtDefine_UnitMemberCombats SET TurnRateMin = 4 * TurnRateMin WHERE MoveRate > 0;
--UPDATE ArtDefine_UnitMemberCombats SET TurnRateMax = 4 * TurnRateMax WHERE MoveRate > 0;

-- 4x projectile speed
--UPDATE ArtDefine_UnitMemberCombatWeapons SET ProjectileSpeed = 4 * ProjectileSpeed;

-- 2x movement animation speed (TotalTime is a duration, so halve it)
UPDATE MovementRates SET TotalTime = TotalTime * 0.5;

-- 2x unit speed during combat
UPDATE ArtDefine_UnitMemberCombats SET MoveRate    = 2 * MoveRate;
UPDATE ArtDefine_UnitMemberCombats SET TurnRateMin = 2 * TurnRateMin WHERE MoveRate > 0;
UPDATE ArtDefine_UnitMemberCombats SET TurnRateMax = 2 * TurnRateMax WHERE MoveRate > 0;

-- 2x projectile speed
UPDATE ArtDefine_UnitMemberCombatWeapons SET ProjectileSpeed = 2 * ProjectileSpeed;

-- trade all luxuries and retain happiness
UPDATE Traits
SET LuxuryHappinessRetention = 100
WHERE LuxuryHappinessRetention < 50;

-- increase air sweep damage taken
UPDATE Defines SET Value = 80 WHERE Name = 'AIR_SWEEP_INTERCEPTION_DAMAGE_MOD';

UPDATE UnitPromotions
SET GoodyHutPick = 0
WHERE Type = 'PROMOTION_GOODY_HUT_PICKER';
