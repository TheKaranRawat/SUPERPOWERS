--==========================================================================
-- AutoImprovements.lua  -  simple, multiplayer-safe worker-less improving
-- (Civilization V, BNW / Gods & Kings)
--
-- Every BUILD_INTERVAL turns (staggered per city) each city places
--   BASE_PER_TURN (+1 per researched BONUS_TECH) improvements on tiles the
-- player owns within BUILD_RANGE tiles of the city.
--
-- Priority:  1) strategic resources   2) luxury resources   3) everything else
-- (inside a priority, tiles are taken nearest first; tiles at the same
-- distance are taken in a fixed scan order).
--
-- Unique improvements are tried before every other improvement for the civ
-- that owns them (UNIQUE_REPLACE_GENERIC also lets them replace plain
-- improvements on tiles without a resource). The number of each unique
-- improvement per city can be capped (UNIQUE_LIMIT_*), e.g. 6 Polders/city.
--
-- Iroquois only: a Farm built on a forest does not clear the forest
-- (IROQUOIS_FARM_KEEPS_FOREST).
--
-- Forests farther than FOREST_RANGE tiles from the city are left alone (so
-- they are not cleared) until the Lumber Mill tech is known. Resource tiles
-- are not affected by this.
--
-- Pillaged improvements are repaired slowly (REPAIR_*), but not while an
-- at-war unit is within REPAIR_ENEMY_RANGE tiles of the tile. Pillaged roads
-- and railroads are repaired on the same turns and under the same enemy rule
-- (REPAIR_ROADS), with their own per-city limit. Fallout is
-- cleared on its own, slower schedule (FALLOUT_*). Optionally
-- (OUTSIDE_RANGE_*) strategic/luxury resource tiles inside the player's
-- borders but beyond every city's reach are improved too. When an
-- improvement cannot coexist with a forest or jungle on the tile, that
-- feature is cleared first (CLEAR_FEATURES).
--
-- ANTIQUITY SITES (toggle: ANTIQUITY_ENABLED)
-- Once the player has the tech that reveals antiquity sites, any site on a
-- tile the player owns (in city range, or anywhere in the borders via the
-- outside-range pass) gets a Landmark. With ANTIQUITY_GIVE_ARTIFACT the site
-- is instead turned into an artifact and removed, with no Landmark.
-- Sites are never covered by ordinary improvements (farms etc.).
--
-- MULTIPLAYER SAFETY
--   * Runs only from GameEvents.PlayerDoTurn (fires on every machine).
--   * Deterministic: no randomness, no clocks, no UI, no "active player"
--     queries; only explicit player/team queries on real game state.
--   * Stateless: schedules come from (game turn + city ID), so reloads and
--     late joins cannot put machines out of step. Unique improvement counts
--     are rebuilt from the live map every build turn, never stored.
--   * Fixed iteration order everywhere (engine city order, fixed tile scan).
--   * No cached game state: only database tables are cached, so a client that
--     loads late works from the same information as the others.
--   * Every engine call that fails is isolated with pcall (same result on all
--     clients, and it can never break the turn for other scripts).
--   * Every player must run the identical file INCLUDING the CONFIG table.
--
-- PERFORMANCE
--   * A city does work only on its own turns (stagger by city ID); idle turns
--     cost a modulo check per city.
--   * Tile list is gathered once per city per turn and shared by all passes.
--   * Candidate selection stops early once strategic tiles fill the quota;
--     builds are tried best-first so most tiles need one or two CanBuild calls;
--     water/mountain tiles skip the generic search; once the "other" quota is
--     full, the generic CanBuild search is skipped entirely.
--   * The unique improvement count pass only runs when limits exist and the
--     player has a unique improvement unlocked.
--   * The enemy-nearby repair check only runs for tiles that are actually
--     pillaged, on a city's repair turns.
--   * The optional outside-range pass walks the whole map, once per player
--     every OUTSIDE_RANGE_INTERVAL turns.
--==========================================================================

local CONFIG = {
	BASE_PER_TURN = 1,
	BONUS_TECHS = {
		"TECH_CIVIL_SERVICE",      -- +1 improvement per build turn
		"TECH_INDUSTRIALIZATION",      -- +1 improvement per build turn
	},

	BUILD_INTERVAL = 3,                -- a city builds every N turns (1 = every turn)
	BUILD_RANGE    = 5,                -- tiles from the city

	APPLY_TO_HUMANS      = true,
	APPLY_TO_AI          = true,
	APPLY_TO_CITY_STATES = true,

	SKIP_OCCUPIED_BY_ENEMY = true,     -- don't build under at-war units

	-- Plain (non-resource) tiles on water or mountains never get a generic
	-- improvement, so skip searching them. Resource tiles are still handled.
	SKIP_GENERIC_ON_WATER_AND_MOUNTAINS = true,

	-- Forests farther than FOREST_RANGE tiles from the city get no plain
	-- improvement (so they are not cleared for farms/mines) until the player
	-- has the tech for the Lumber Mill. Forest tiles with a resource are not
	-- affected, and neither are forests within range.
	FOREST_RESTRICT_ENABLED = true,
	FOREST_RANGE            = 4,       -- tiles from the city
	-- Only used if the Lumber Mill build's tech cannot be read from the database
	FOREST_UNLOCK_TECH      = "TECH_CONSTRUCTION",

	-- Slow repair of pillaged improvements
	REPAIR_PILLAGED  = true,
	REPAIR_INTERVAL  = 4,              -- each city, every N turns
	REPAIRS_PER_CITY = 2,
	-- A pillaged tile is not repaired while an at-war unit is within this many
	-- tiles of it (0 = only when an enemy stands on the tile itself)
	REPAIR_ENEMY_RANGE = 2,

	-- Pillaged roads/railroads: same turns and enemy rule as repairs above
	REPAIR_ROADS          = true,
	ROAD_REPAIRS_PER_CITY = 2,

	-- Fallout cleanup (separate from repairs)
	REMOVE_FALLOUT    = true,
	FALLOUT_INTERVAL  = 6,             -- each city, every N turns
	FALLOUTS_PER_CITY = 1,

	-- Strategic/luxury resource tiles that are inside our borders but not
	-- covered by any city's range. With BUILD_RANGE 5 the city pass already
	-- covers every tile a city can normally own, so this only matters for
	-- tiles claimed by Citadels and similar edge cases. It walks the whole map
	-- (set ENABLED to false if late turns are slow). Up to PER_RUN tiles (plus
	-- the bonus-tech extras) are improved per run.
	OUTSIDE_RANGE_ENABLED  = true,
	OUTSIDE_RANGE_INTERVAL = 10,        -- each player runs this every N turns
	OUTSIDE_RANGE_PER_RUN  = 3,        -- improvements allowed per run

	-- ANTIQUITY SITES ------------------------------------------------------
	ANTIQUITY_ENABLED = true,          -- master toggle for the whole feature

	-- false: put a Landmark on the site.
	-- true : give an artifact and remove the site, NO Landmark.
	ANTIQUITY_GIVE_ARTIFACT = false,

	-- Artifact mode only: if the artifact cannot be granted, build the
	-- Landmark instead (false = leave the site alone and log a warning).
	ANTIQUITY_ARTIFACT_FALLBACK_TO_LANDMARK = false,

	-- Landmark mode: also remove the site resource once the Landmark stands
	-- (stops anything else from trying to dig it up again).
	ANTIQUITY_REMOVE_SITE_AFTER_LANDMARK = true,

	-- Landmark mode: a site on a tile that already has a strategic/luxury
	-- resource improvement or one of these great person improvements gets
	-- NO Landmark; the site is just removed.
	ANTIQUITY_GREAT_PERSON_IMPROVEMENTS = {
		"IMPROVEMENT_ACADEMY",
		"IMPROVEMENT_CUSTOMS_HOUSE",
		"IMPROVEMENT_MANUFACTORY",
		"IMPROVEMENT_HOLY_SITE",
	},

	ANTIQUITY_PER_TURN = 1,            -- sites handled per city build turn
	ANTIQUITY_RESOURCES = {            -- resource types treated as sites
		"RESOURCE_ARTIFACTS",
		"RESOURCE_HIDDEN_ARTIFACTS",
	},
	-- Used only when a site resource has no reveal tech in the database
	ANTIQUITY_REVEAL_TECH = "TECH_ARCHAEOLOGY",

	-- Features removed before placing an improvement on the tile, but only
	-- when that improvement cannot exist alongside the feature (a Lumber Mill
	-- keeps its forest; a Mine or Farm clears it).
	CLEAR_FEATURES = {
		"FEATURE_FOREST",
		"FEATURE_JUNGLE",
		"FEATURE_MARSH",
	},

	-- Which improvement goes on a plain tile when several are possible:
	-- listed ones first (in this order), unlisted next, last-resort ones last.
	-- (A civ's own unique improvements always come before all of these.)
	PREFERRED_IMPROVEMENTS = {
		"IMPROVEMENT_FARM",
		"IMPROVEMENT_MINE",	
		"IMPROVEMENT_LUMBERMILL",			
	},
	LAST_RESORT_IMPROVEMENTS = {
		"IMPROVEMENT_TRADING_POST",
	},

	-- Never auto-built (unit-consuming builds are excluded automatically).
	-- Landmark and dig are handled only by the antiquity feature.
	EXCLUDED_IMPROVEMENTS = {
		"IMPROVEMENT_FORT",
		"IMPROVEMENT_CITADEL",
		"IMPROVEMENT_LANDMARK",
		"IMPROVEMENT_ARCHAEOLOGICAL_DIG",
		"IMPROVEMENT_CANAL",
	},

	-- Unique improvements are always tried before everything else for the civ
	-- that owns them. If true, an existing plain improvement on a tile with
	-- NO resource is replaced by the civ's unique improvement when it is legal there.
	UNIQUE_REPLACE_GENERIC = true,

	-- Max number of each unique improvement per city (counted on the tiles that
	-- city works, whoever built them).
	--   -1 = unlimited, 0 = never auto-built, N = at most N per city.
	UNIQUE_LIMIT_ENABLED = true,
	UNIQUE_LIMIT_DEFAULT = 5,          -- applies to every unique improvement not listed below
	UNIQUE_LIMITS = {                  -- per-improvement overrides
		IMPROVEMENT_POLDER = 6,
		IMPROVEMENT_ASSYRIA_FORT = 1,
		-- IMPROVEMENT_MOAI = 4,
		-- IMPROVEMENT_KASBAH = -1,
	},

	-- Iroquois only: a Farm built on a forest does not clear the forest
	IROQUOIS_FARM_KEEPS_FOREST = true,

	DEBUG = false,
}

--------------------------------------------------------------------------
-- LOAD-TIME CACHES (same database on every client)
--------------------------------------------------------------------------
local NO_IMPROVEMENT = -1   -- Civ 5 has no NO_* globals for these
local NO_FEATURE     = -1
local NO_ROUTE       = -1

local DEBUG = CONFIG.DEBUG
local function dprint(...)
	if DEBUG then print("[AutoImprovements]", ...) end
end

local BUILD_INTERVAL   = math.max(1, math.floor(CONFIG.BUILD_INTERVAL))
local BUILD_RANGE      = math.max(1, math.floor(CONFIG.BUILD_RANGE))
local REPAIR_INTERVAL  = math.max(1, math.floor(CONFIG.REPAIR_INTERVAL))
local REPAIRS_PER_CITY = math.max(1, math.floor(CONFIG.REPAIRS_PER_CITY))
local ROADS_PER_CITY   = math.max(1, math.floor(CONFIG.ROAD_REPAIRS_PER_CITY))
local REPAIR_ENEMY_RANGE = math.max(0, math.floor(CONFIG.REPAIR_ENEMY_RANGE))
local SKIP_ENEMY       = CONFIG.SKIP_OCCUPIED_BY_ENEMY
local FALLOUT_ID       = GameInfoTypes["FEATURE_FALLOUT"]
local FALLOUT_ENABLED  = CONFIG.REMOVE_FALLOUT and FALLOUT_ID ~= nil
local FALLOUT_INTERVAL  = math.max(1, math.floor(CONFIG.FALLOUT_INTERVAL))
local FALLOUTS_PER_CITY = math.max(1, math.floor(CONFIG.FALLOUTS_PER_CITY))
local OUTSIDE_ENABLED   = CONFIG.OUTSIDE_RANGE_ENABLED
local OUTSIDE_INTERVAL  = math.max(1, math.floor(CONFIG.OUTSIDE_RANGE_INTERVAL))
local OUTSIDE_PER_RUN   = math.max(1, math.floor(CONFIG.OUTSIDE_RANGE_PER_RUN))
local FOREST_ID         = GameInfoTypes["FEATURE_FOREST"]
local FOREST_RANGE      = math.max(0, math.floor(CONFIG.FOREST_RANGE))

-- Unique improvement handling and the Iroquois farm exception
local UNIQUE_REPLACE   = CONFIG.UNIQUE_REPLACE_GENERIC
local IROQUOIS_ID      = GameInfoTypes["CIVILIZATION_IROQUOIS"]
local FARM_ID          = GameInfoTypes["IMPROVEMENT_FARM"]
local IROQUOIS_KEEP_FOREST = CONFIG.IROQUOIS_FARM_KEEPS_FOREST
	and IROQUOIS_ID ~= nil and FARM_ID ~= nil

-- Plot types for the water/mountain shortcut (disabled if the globals are absent)
local PLOT_OCEAN    = PlotTypes and PlotTypes.PLOT_OCEAN
local PLOT_MOUNTAIN = PlotTypes and PlotTypes.PLOT_MOUNTAIN
local SKIP_GENERIC_WM = CONFIG.SKIP_GENERIC_ON_WATER_AND_MOUNTAINS
	and PLOT_OCEAN ~= nil and PLOT_MOUNTAIN ~= nil

-- Type names -> ordered list of IDs (unknown names are skipped)
local function ToIDList(names)
	local list = {}
	for _, name in ipairs(names) do
		local id = GameInfoTypes[name]
		if id then list[#list + 1] = id end
	end
	return list
end

local bonusTechIDs = ToIDList(CONFIG.BONUS_TECHS)

local excluded = {}
for _, id in ipairs(ToIDList(CONFIG.EXCLUDED_IMPROVEMENTS)) do excluded[id] = true end

-- Antiquity sites: [resourceID] = revealing techID, or false when no tech is known
local LANDMARK_ID = GameInfoTypes["IMPROVEMENT_LANDMARK"]
local DIG_ID      = GameInfoTypes["IMPROVEMENT_ARCHAEOLOGICAL_DIG"]
local ANT_PER_TURN = math.max(1, math.floor(CONFIG.ANTIQUITY_PER_TURN))
local ANT_ARTIFACT = CONFIG.ANTIQUITY_GIVE_ARTIFACT
local ANT_FALLBACK = CONFIG.ANTIQUITY_ARTIFACT_FALLBACK_TO_LANDMARK
local ANT_REMOVE_AFTER_LANDMARK = CONFIG.ANTIQUITY_REMOVE_SITE_AFTER_LANDMARK
local siteReveal = {}
do
	local fallbackTech = GameInfoTypes[CONFIG.ANTIQUITY_REVEAL_TECH]
	for _, name in ipairs(CONFIG.ANTIQUITY_RESOURCES) do
		local row = GameInfo.Resources[name]
		if row then
			local techID = row.TechReveal and GameInfoTypes[row.TechReveal] or nil
			siteReveal[row.ID] = techID or fallbackTech or false
		end
	end
end
local ANT_ENABLED = CONFIG.ANTIQUITY_ENABLED and next(siteReveal) ~= nil
	and (LANDMARK_ID ~= nil or (ANT_ARTIFACT and not ANT_FALLBACK))
if CONFIG.ANTIQUITY_ENABLED and not ANT_ENABLED then
	print("[AutoImprovements] Antiquity feature disabled: site resources or landmark improvement not found.")
end

-- Improvement sort rank: lower = chosen first on a plain tile
local DEFAULT_RANK, LAST_RANK = 500, 1000
local rank = {}
for i, id in ipairs(ToIDList(CONFIG.PREFERRED_IMPROVEMENTS)) do rank[id] = i end
for _, id in ipairs(ToIDList(CONFIG.LAST_RESORT_IMPROVEMENTS)) do rank[id] = LAST_RANK end

-- Resource -> improvements that connect it
local improvementConnects = {}   -- [improvementID][resourceID] = true
for row in GameInfo.Improvement_ResourceTypes() do
	local impID, resID = GameInfoTypes[row.ImprovementType], GameInfoTypes[row.ResourceType]
	if impID and resID then
		improvementConnects[impID] = improvementConnects[impID] or {}
		improvementConnects[impID][resID] = true
	end
end

-- Features each improvement may coexist with, and features we may clear
local validFeature = {}   -- [improvementID][featureID] = true
for row in GameInfo.Improvement_ValidFeatures() do
	local impID, feaID = GameInfoTypes[row.ImprovementType], GameInfoTypes[row.FeatureType]
	if impID and feaID then
		validFeature[impID] = validFeature[impID] or {}
		validFeature[impID][feaID] = true
	end
end
local clearFeature = {}
for _, id in ipairs(ToIDList(CONFIG.CLEAR_FEATURES)) do clearFeature[id] = true end

-- Unique improvements: [improvementID] = owning civilizationID
local improvementCiv = {}
for row in GameInfo.Improvements() do
	if row.CivilizationType then
		local civID = GameInfoTypes[row.CivilizationType]
		if civID then improvementCiv[row.ID] = civID end
	end
end

-- All improvement builds, best-ranked first (deterministic order).
-- Unique improvements get rank 0, so they come before everything else
-- (other civs' unique improvements are filtered out by GetAvailableBuilds).
local improvementBuilds = {}
for row in GameInfo.Builds() do
	local impID = row.ImprovementType and GameInfoTypes[row.ImprovementType]
	if impID and not row.Kill and not excluded[impID] then
		improvementBuilds[#improvementBuilds + 1] = {
			build       = row.ID,
			improvement = impID,
			tech        = row.PrereqTech and GameInfoTypes[row.PrereqTech] or nil,
			rank        = improvementCiv[impID] and 0 or rank[impID] or DEFAULT_RANK,
		}
	end
end
table.sort(improvementBuilds, function(a, b)
	if a.rank ~= b.rank then return a.rank < b.rank end
	return a.build < b.build
end)

-- Tech that unlocks the Lumber Mill (read from its build; config is the fallback)
local forestUnlockTech = nil
do
	local lumberID = GameInfoTypes["IMPROVEMENT_LUMBERMILL"]
	for i = 1, #improvementBuilds do
		local b = improvementBuilds[i]
		if b.improvement == lumberID then
			forestUnlockTech = b.tech
			break
		end
	end
	forestUnlockTech = forestUnlockTech or GameInfoTypes[CONFIG.FOREST_UNLOCK_TECH]
end
local FOREST_ENABLED = CONFIG.FOREST_RESTRICT_ENABLED
	and FOREST_ID ~= nil and forestUnlockTech ~= nil
if CONFIG.FOREST_RESTRICT_ENABLED and not FOREST_ENABLED then
	print("[AutoImprovements] Forest restriction disabled: forest feature or lumber mill tech not found.")
end

-- Improvements this script could have placed (only these may be replaced)
local buildable = {}
for i = 1, #improvementBuilds do buildable[improvementBuilds[i].improvement] = true end

-- Per-city limits on unique improvements: [improvementID] = max per city
-- (only improvements with a limit appear here)
local limitFor = {}
do
	if CONFIG.UNIQUE_LIMIT_ENABLED then
		local default = math.floor(CONFIG.UNIQUE_LIMIT_DEFAULT or -1)
		local overrides = {}
		for name, lim in pairs(CONFIG.UNIQUE_LIMITS or {}) do
			local id = GameInfoTypes[name]
			if id then overrides[id] = math.floor(lim) end
		end
		for impID in pairs(improvementCiv) do
			if buildable[impID] then
				local lim = overrides[impID]
				if lim == nil then lim = default end
				if lim >= 0 then limitFor[impID] = lim end
			end
		end
	end
end
local HAS_LIMITS = next(limitFor) ~= nil

-- True when the city that works this tile is the one with this ID
-- (falls back to true if the engine has no GetWorkingCity)
local function BelongsToCity(pPlot, cityID)
	if not pPlot.GetWorkingCity then return true end
	local c = pPlot:GetWorkingCity()
	return c ~= nil and c:GetID() == cityID
end

-- True when this build must not be used now. counts = nil means there is no
-- city context (outside-range pass): limited improvements are never placed.
local function IsCapped(b, counts, pPlot)
	local lim = limitFor[b.improvement]
	if not lim then return false end
	if counts == nil then return true end
	if (counts[b.improvement] or 0) >= lim then return true end
	return not BelongsToCity(pPlot, counts.city)   -- tile belongs to another city
end

-- Builds that connect each resource: [resourceID] = ordered build list
local connectBuilds = {}
for i = 1, #improvementBuilds do
	local b = improvementBuilds[i]
	local ic = improvementConnects[b.improvement]
	if ic then
		for resID in pairs(ic) do   -- order irrelevant: each list is filled in build order
			connectBuilds[resID] = connectBuilds[resID] or {}
			local list = connectBuilds[resID]
			list[#list + 1] = b
		end
	end
end

-- Resource priority tier: 1 = strategic, 2 = luxury, 3 = everything else
local resourceTier = {}
for row in GameInfo.Resources() do
	local class, usage = row.ResourceClassType, row.ResourceUsage
	if usage == 1 or class == "RESOURCECLASS_RUSH" or class == "RESOURCECLASS_MODERN" then
		resourceTier[row.ID] = 1
	elseif usage == 2 or class == "RESOURCECLASS_LUXURY" then
		resourceTier[row.ID] = 2
	else
		resourceTier[row.ID] = 3
	end
end

-- Improvements that block a Landmark on an antiquity site: anything that
-- connects a strategic or luxury resource, plus the great person improvements
local blocksLandmark = {}   -- [improvementID] = true
for impID, resList in pairs(improvementConnects) do
	for resID in pairs(resList) do
		local tier = resourceTier[resID]
		if tier == 1 or tier == 2 then blocksLandmark[impID] = true end
	end
end
for _, id in ipairs(ToIDList(CONFIG.ANTIQUITY_GREAT_PERSON_IMPROVEMENTS)) do
	blocksLandmark[id] = true
end

local scratchPlots = {}   -- owned tiles within range of the city being processed

-- Per-call scratch buckets for the outer ring, indexed by distance from the
-- city. Always emptied before use, so they carry no state between calls.
local outerBuckets = {}
for d = 1, BUILD_RANGE do outerBuckets[d] = {} end

--------------------------------------------------------------------------
-- HELPERS
--------------------------------------------------------------------------
local function GetActionsPerTurn(iTeam)
	local team = Teams[iTeam]
	local count = CONFIG.BASE_PER_TURN
	for i = 1, #bonusTechIDs do
		if team:IsHasTech(bonusTechIDs[i]) then count = count + 1 end
	end
	return count
end

local function PlayerQualifies(pPlayer)
	if not pPlayer or not pPlayer:IsAlive() then return false end
	if pPlayer:IsBarbarian() then return false end
	if pPlayer:IsMinorCiv() then return CONFIG.APPLY_TO_CITY_STATES end
	if pPlayer:IsHuman() then return CONFIG.APPLY_TO_HUMANS end
	return CONFIG.APPLY_TO_AI
end

-- Builds this player can use right now: ordered list, count, and a set.
-- The set also carries .unique, the ordered list of this player's own
-- unique-improvement builds (string key, cannot clash with numeric build IDs).
local function GetAvailableBuilds(iTeam, iCiv)
	local team = Teams[iTeam]
	local list, n, set = {}, 0, {}
	local unique, nu = {}, 0
	for i = 1, #improvementBuilds do
		local b = improvementBuilds[i]
		local owner = improvementCiv[b.improvement]
		if (owner == nil or owner == iCiv)                 -- unique improvements: owner only
			and (b.tech == nil or team:IsHasTech(b.tech)) then
			n = n + 1
			list[n] = b
			set[b.build] = true
			if owner ~= nil then
				nu = nu + 1
				unique[nu] = b
			end
		end
	end
	set.unique = unique
	return list, n, set
end

local function BlockedByEnemy(pPlot, iTeam)
	local numUnits = pPlot:GetNumUnits()
	if numUnits == 0 then return false end
	local team = Teams[iTeam]
	for i = 0, numUnits - 1 do
		local pUnit = pPlot:GetUnit(i)
		if pUnit and team:IsAtWar(pUnit:GetTeam()) then return true end
	end
	return false
end

-- True when an at-war unit stands on the tile or within `range` tiles of it
local function EnemyNearby(pPlot, iTeam, range)
	local x, y = pPlot:GetX(), pPlot:GetY()
	for dx = -range, range do
		for dy = -range, range do
			local pNear = Map.PlotXYWithRangeCheck(x, y, dx, dy, range)
			if pNear and BlockedByEnemy(pNear, iTeam) then return true end
		end
	end
	return false
end

-- Outer ring (beyond the engine's city tile list), appended nearest first:
-- plots are bucketed by distance, and within one distance they keep the fixed
-- dx,dy scan order. Called through pcall so a missing engine function can
-- only disable the extra range, not the script.
local function CollectOuterPlots(pCity, iPlayer, inner, n)
	local cx, cy = pCity:GetX(), pCity:GetY()

	for d = 1, BUILD_RANGE do
		local bucket = outerBuckets[d]
		for i = #bucket, 1, -1 do bucket[i] = nil end
	end

	for dx = -BUILD_RANGE, BUILD_RANGE do
		for dy = -BUILD_RANGE, BUILD_RANGE do
			local pPlot = Map.PlotXYWithRangeCheck(cx, cy, dx, dy, BUILD_RANGE)
			if pPlot and pPlot:GetOwner() == iPlayer and not pPlot:IsCity() then
				local px, py = pPlot:GetX(), pPlot:GetY()
				if not inner[py * 4096 + px] then
					local bucket = outerBuckets[Map.PlotDistance(cx, cy, px, py)]
					if bucket then bucket[#bucket + 1] = pPlot end
				end
			end
		end
	end

	for d = 1, BUILD_RANGE do
		local bucket = outerBuckets[d]
		for i = 1, #bucket do
			n = n + 1
			scratchPlots[n] = bucket[i]
		end
	end
	return n
end

local rangeWarned = false

-- Fills scratchPlots with the player's owned, non-city tiles near the city,
-- nearest first, and returns the count.
local function CollectCityPlots(pCity, iPlayer)
	local n = 0
	local inner = {}
	local numPlots = pCity:GetNumCityPlots()
	for i = 0, numPlots - 1 do
		local pPlot = pCity:GetCityIndexPlot(i)
		if pPlot then
			inner[pPlot:GetY() * 4096 + pPlot:GetX()] = true
			if pPlot:GetOwner() == iPlayer and not pPlot:IsCity() then
				n = n + 1
				scratchPlots[n] = pPlot
			end
		end
	end

	-- Only scan further out if the engine's list does not already cover the range
	if numPlots < 1 + 3 * BUILD_RANGE * (BUILD_RANGE + 1) then
		local ok, result = pcall(CollectOuterPlots, pCity, iPlayer, inner, n)
		if ok then
			n = result
		elseif not rangeWarned then
			rangeWarned = true
			print("[AutoImprovements] Extended range disabled: " .. tostring(result))
		end
	end
	return n
end

--------------------------------------------------------------------------
-- ANTIQUITY SITES
--------------------------------------------------------------------------

-- True when the team has a tech that reveals at least one site resource
-- (lets the whole feature cost nothing before that tech).
local function AntiquityActive(iTeam)
	if not ANT_ENABLED then return false end
	local team = Teams[iTeam]
	for _, tech in pairs(siteReveal) do
		if tech == false or team:IsHasTech(tech) then return true end
	end
	return false
end

-- ENGINE HOOK: grant one artifact to the player. Return true ONLY if an
-- artifact was really granted (the site is removed on true). I could not
-- verify a Lua call that creates an artifact without a real dig, so this
-- is deliberately a stub: put the working call here. Until then artifact
-- mode leaves the site alone (or builds a Landmark if
-- ANTIQUITY_ARTIFACT_FALLBACK_TO_LANDMARK is on).
local function GrantArtifact(iPlayer, pPlot)
	return false
end

local artifactWarned = false

-- Handles one tile. Returns true when it acted on a site.
local function ProcessSite(pPlot, iPlayer, iTeam, team)
	local resID = pPlot:GetResourceType(iTeam)
	if resID == nil or resID < 0 then return false end
	local tech = siteReveal[resID]
	if tech == nil then return false end                     -- not a site
	if tech and not team:IsHasTech(tech) then return false end -- not revealed yet

	local imp = pPlot:GetImprovementType()
	if imp == DIG_ID or imp == LANDMARK_ID then return false end -- being dug / done
	if SKIP_ENEMY and BlockedByEnemy(pPlot, iTeam) then return false end

	if ANT_ARTIFACT then
		local ok, granted = pcall(GrantArtifact, iPlayer, pPlot)
		if ok and granted then
			pPlot:SetResourceType(-1, 0)
			dprint("Player", iPlayer, "artifact from site", pPlot:GetX(), pPlot:GetY())
			return true
		end
		if not ANT_FALLBACK or LANDMARK_ID == nil then
			if not artifactWarned then
				artifactWarned = true
				print("[AutoImprovements] Artifact could not be granted (GrantArtifact hook); sites left untouched.")
			end
			return false
		end
	end

	-- Strategic/luxury or great person improvement already here: no Landmark,
	-- the site is simply removed
	if blocksLandmark[imp] then
		pPlot:SetResourceType(-1, 0)
		dprint("Player", iPlayer, "site removed (improvement kept)", pPlot:GetX(), pPlot:GetY())
		return true
	end

	pPlot:SetImprovementType(LANDMARK_ID, iPlayer)
	pPlot:SetImprovementPillaged(false)
	if ANT_REMOVE_AFTER_LANDMARK then pPlot:SetResourceType(-1, 0) end
	dprint("Player", iPlayer, "landmark on site", pPlot:GetX(), pPlot:GetY())
	return true
end

-- One city's scratch tiles
local function AntiquityForCity(iPlayer, iTeam, nPlots)
	local team = Teams[iTeam]
	local done = 0
	for i = 1, nPlots do
		if ProcessSite(scratchPlots[i], iPlayer, iTeam, team) then
			done = done + 1
			if done >= ANT_PER_TURN then return end
		end
	end
end

--------------------------------------------------------------------------
-- CHOOSING A BUILD FOR A TILE
-- Returns build, tier (1 strategic, 2 luxury, 3 other) or nil.
-- counts: per-city unique improvement counts (nil = no city context)
--------------------------------------------------------------------------

-- First available build that connects the tile's resource and is legal here
local function ConnectBuild(pPlot, iPlayer, resID, available, counts)
	local list = connectBuilds[resID]
	if list then
		for i = 1, #list do
			local b = list[i]
			if available[b.build] and not IsCapped(b, counts, pPlot)
				and pPlot:CanBuild(b.build, iPlayer) then return b end
		end
	end
	return nil
end

-- Unimproved tile: connect its resource if possible, otherwise the best
-- ranked plain improvement (also acts as a stand-in until the resource's
-- own improvement is unlocked; ChooseUpgrade replaces it later).
-- allowGeneric=false skips the plain-improvement search (used once the
-- "other" quota is already full, or for forests that are still protected).
local function ChooseForEmpty(pPlot, iPlayer, iTeam, builds, nBuilds, available, allowGeneric, counts)
	local resID = pPlot:GetResourceType(iTeam)
	if resID ~= nil and resID >= 0 then
		if siteReveal[resID] ~= nil then return nil end   -- antiquity site: never cover it
		local b = ConnectBuild(pPlot, iPlayer, resID, available, counts)
		if b then return b, resourceTier[resID] or 3 end
	end
	if not allowGeneric then return nil end
	if SKIP_GENERIC_WM then
		local plotType = pPlot:GetPlotType()
		if plotType == PLOT_OCEAN or plotType == PLOT_MOUNTAIN then return nil end
	end
	for i = 1, nBuilds do
		local b = builds[i]
		if not IsCapped(b, counts, pPlot) and pPlot:CanBuild(b.build, iPlayer) then return b, 3 end
	end
	return nil
end

-- Improved tile: replace a non-connecting improvement of ours once the
-- resource's proper improvement is available. On a tile with no resource,
-- a plain improvement is swapped for the civ's unique improvement (if any
-- is legal there, under its per-city cap, and UNIQUE_REPLACE_GENERIC is on).
local function ChooseUpgrade(pPlot, iPlayer, iTeam, imp, available, counts)
	if not buildable[imp] then return nil end
	local resID = pPlot:GetResourceType(iTeam)
	if resID == nil or resID < 0 then
		-- No resource: swap a plain improvement for the civ's unique one
		-- (an Iroquois farm kept on a forest is left alone, otherwise the
		-- Longhouse would immediately replace it)
		if UNIQUE_REPLACE and improvementCiv[imp] == nil
			and not (IROQUOIS_KEEP_FOREST and imp == FARM_ID
				and pPlot:GetFeatureType() == FOREST_ID
				and Players[iPlayer]:GetCivilizationType() == IROQUOIS_ID) then
			local unique = available.unique
			for i = 1, #unique do
				local b = unique[i]
				if not IsCapped(b, counts, pPlot) and pPlot:CanBuild(b.build, iPlayer) then return b, 3 end
			end
		end
		return nil
	end
	local current = improvementConnects[imp]
	if current and current[resID] then return nil end   -- already proper

	local b = ConnectBuild(pPlot, iPlayer, resID, available, counts)
	if b then return b, resourceTier[resID] or 3 end
	return nil
end

--------------------------------------------------------------------------
-- PLACING IMPROVEMENTS
--------------------------------------------------------------------------

-- Places the improvement. A forest/jungle is cleared first, but only when the
-- improvement cannot exist on that feature (a Lumber Mill keeps its forest).
-- Iroquois farms on a forest also keep the forest.
local function PlaceImprovement(pPlot, build, iPlayer)
	local imp = build.improvement
	local feature = pPlot:GetFeatureType()
	if feature ~= nil and clearFeature[feature] then
		local vf = validFeature[imp]
		local keepForest = IROQUOIS_KEEP_FOREST
			and imp == FARM_ID and feature == FOREST_ID
			and Players[iPlayer]:GetCivilizationType() == IROQUOIS_ID
		if not keepForest and not (vf and vf[feature]) then
			pPlot:SetFeatureType(NO_FEATURE, -1)
		end
	end
	pPlot:SetImprovementType(imp, iPlayer)
	pPlot:SetImprovementPillaged(false)
end

-- tiers[1] = strategic, [2] = luxury, [3] = other; each a list of
-- { plot, build }. Applies up to perTurn, best tier first.
local function ApplyTiers(tiers, perTurn, iPlayer)
	local applied = 0
	for t = 1, #tiers do
		local list = tiers[t]
		for i = 1, #list do
			if applied >= perTurn then return end
			local c = list[i]
			-- re-check: an earlier placement this turn may have changed adjacency rules
			if c.plot:CanBuild(c.build.build, iPlayer) then
				PlaceImprovement(c.plot, c.build, iPlayer)
				applied = applied + 1
				if DEBUG then dprint("Player", iPlayer, "tier", t, "built at", c.plot:GetX(), c.plot:GetY()) end
			end
		end
	end
end

--------------------------------------------------------------------------
-- BUILD PASS (one city)
-- Tiles are gathered per tier in scan order, then applied tier 1 -> 3.
-- forestLocked: the player lacks the Lumber Mill tech, so forests farther
-- than FOREST_RANGE from this city get no plain improvement.
--------------------------------------------------------------------------
local function BuildForCity(pCity, iPlayer, iTeam, builds, nBuilds, available, perTurn, nPlots, forestLocked)
	local tiers = { {}, {}, {} }
	local others = tiers[3]
	local cx, cy
	if forestLocked then cx, cy = pCity:GetX(), pCity:GetY() end

	-- Unique improvement counts for this city (rebuilt from the map every time)
	local counts = nil
	if HAS_LIMITS then
		local cityID = pCity:GetID()
		counts = { city = cityID }   -- string key, cannot clash with improvement IDs
		if #available.unique > 0 then
			for i = 1, nPlots do
				local pPlot = scratchPlots[i]
				local imp = pPlot:GetImprovementType()
				if limitFor[imp] and BelongsToCity(pPlot, cityID) then
					counts[imp] = (counts[imp] or 0) + 1
				end
			end
		end
	end

	for i = 1, nPlots do
		local pPlot = scratchPlots[i]
		local imp = pPlot:GetImprovementType()
		local b, tier
		if imp == NO_IMPROVEMENT then
			if not (SKIP_ENEMY and BlockedByEnemy(pPlot, iTeam)) then
				local generic = #others < perTurn
				if generic and forestLocked and pPlot:GetFeatureType() == FOREST_ID
					and Map.PlotDistance(cx, cy, pPlot:GetX(), pPlot:GetY()) > FOREST_RANGE then
					generic = false   -- far forest stays untouched until Lumber Mill
				end
				b, tier = ChooseForEmpty(pPlot, iPlayer, iTeam, builds, nBuilds, available, generic, counts)
			end
		else
			b, tier = ChooseUpgrade(pPlot, iPlayer, iTeam, imp, available, counts)
			if b and SKIP_ENEMY and BlockedByEnemy(pPlot, iTeam) then b = nil end
		end

		if b then
			local list = tiers[tier]
			if #list < perTurn then
				list[#list + 1] = { plot = pPlot, build = b }
				if counts and limitFor[b.improvement] then   -- reserve a slot for this turn
					counts[b.improvement] = (counts[b.improvement] or 0) + 1
				end
				-- Strategic list full: nothing can beat it, stop scanning
				if tier == 1 and #list >= perTurn then break end
			end
		end
	end

	ApplyTiers(tiers, perTurn, iPlayer)
end

--------------------------------------------------------------------------
-- OUTSIDE-RANGE PASS (one player)
-- Strategic / luxury resource tiles (and antiquity sites) anywhere inside the
-- player's borders. City passes run first, so this mostly finds tiles beyond
-- every city's reach. Only connecting improvements are placed here.
-- Capped unique improvements are never placed here (no city to count against).
--------------------------------------------------------------------------

local function ImproveOutsideRange(iPlayer, iTeam, available, perRun, antActive)
	local tiers = { {}, {} }
	local team = Teams[iTeam]
	local antDone, antCap = 0, ANT_PER_TURN * 2

	-- Scan the live map every time: a cached list could differ between
	-- clients (resources can appear mid-game) and cause a desync
	for i = 0, Map.GetNumPlots() - 1 do
		local pPlot = Map.GetPlotByIndex(i)
		if pPlot and pPlot:GetOwner() == iPlayer and not pPlot:IsCity() then
			local resID = pPlot:GetResourceType(iTeam)   -- team view: hidden resources stay hidden
			if resID ~= nil and resID >= 0 then
				if siteReveal[resID] ~= nil then
					if antActive and antDone < antCap
						and ProcessSite(pPlot, iPlayer, iTeam, team) then
						antDone = antDone + 1
					end
				else
					local tier = resourceTier[resID] or 3
					if tier <= 2 and #tiers[tier] < perRun then
						local imp = pPlot:GetImprovementType()
						local wants = (imp == NO_IMPROVEMENT)
						if not wants and buildable[imp] then
							local current = improvementConnects[imp]
							wants = not (current and current[resID])
						end
						if wants and not (SKIP_ENEMY and BlockedByEnemy(pPlot, iTeam)) then
							local b = ConnectBuild(pPlot, iPlayer, resID, available)   -- no counts: capped builds skipped
							if b then
								local list = tiers[tier]
								list[#list + 1] = { plot = pPlot, build = b }
							end
						end
					end
				end
			end
		end
	end

	ApplyTiers(tiers, perRun, iPlayer)
end

--------------------------------------------------------------------------
-- REPAIR PASS (one city): first pillaged tiles in scan order, skipping any
-- with an at-war unit within REPAIR_ENEMY_RANGE tiles
--------------------------------------------------------------------------
local function RepairCity(iPlayer, iTeam, nPlots)
	local repaired = 0
	for i = 1, nPlots do
		local pPlot = scratchPlots[i]
		if pPlot:GetImprovementType() ~= NO_IMPROVEMENT
			and pPlot:IsImprovementPillaged()
			and not EnemyNearby(pPlot, iTeam, REPAIR_ENEMY_RANGE) then
			pPlot:SetImprovementPillaged(false)
			if DEBUG then dprint("Player", iPlayer, "repaired", pPlot:GetX(), pPlot:GetY()) end
			repaired = repaired + 1
			if repaired >= REPAIRS_PER_CITY then return end
		end
	end
end

--------------------------------------------------------------------------
-- ROAD REPAIR PASS (one city): pillaged roads/railroads on the same tiles,
-- with the same enemy rule as RepairCity
--------------------------------------------------------------------------
local roadWarned = false

-- Returns true when the route is no longer pillaged
local function RepairRoute(pPlot)
	if pPlot.SetRoutePillaged then          -- in case your DLL provides it
		pPlot:SetRoutePillaged(false)
	else
		local route = pPlot:GetRouteType()
		pPlot:SetRouteType(route)
		if pPlot:IsRoutePillaged() then     -- still broken: remove and re-lay
			pPlot:SetRouteType(NO_ROUTE)
			pPlot:SetRouteType(route)
		end
	end
	return not pPlot:IsRoutePillaged()
end

local function RepairRoadsCity(iPlayer, iTeam, nPlots)
	local repaired = 0
	for i = 1, nPlots do
		local pPlot = scratchPlots[i]
		if pPlot:GetRouteType() ~= NO_ROUTE
			and pPlot:IsRoutePillaged()
			and not EnemyNearby(pPlot, iTeam, REPAIR_ENEMY_RANGE) then
			if RepairRoute(pPlot) then
				if DEBUG then dprint("Player", iPlayer, "repaired road", pPlot:GetX(), pPlot:GetY()) end
				repaired = repaired + 1
				if repaired >= ROADS_PER_CITY then return end
			elseif not roadWarned then
				roadWarned = true
				print("[AutoImprovements] Road repair had no effect on this game version.")
			end
		end
	end
end

--------------------------------------------------------------------------
-- FALLOUT PASS (one city): first tile with fallout in scan order, not blocked
--------------------------------------------------------------------------
local function ClearFalloutCity(iPlayer, iTeam, nPlots)
	local cleared = 0
	for i = 1, nPlots do
		local pPlot = scratchPlots[i]
		if pPlot:GetFeatureType() == FALLOUT_ID and not BlockedByEnemy(pPlot, iTeam) then
			pPlot:SetFeatureType(NO_FEATURE, -1)
			if DEBUG then dprint("Player", iPlayer, "cleared fallout", pPlot:GetX(), pPlot:GetY()) end
			cleared = cleared + 1
			if cleared >= FALLOUTS_PER_CITY then return end
		end
	end
end

--------------------------------------------------------------------------
-- MAIN
-- A city acts when (turn + cityID) % interval == 0; the outside-range pass
-- runs when (turn + playerID) % interval == 0 (no stored state).
--------------------------------------------------------------------------
local outsideWarned = false

local function DoTurn(iPlayer)
	local pPlayer = Players[iPlayer]
	if not PlayerQualifies(pPlayer) then return end
	if pPlayer:GetNumCities() == 0 then return end

	local iTeam = pPlayer:GetTeam()
	local turn = Game.GetGameTurn()
	local builds, nBuilds, available, perTurn
	local antActive = AntiquityActive(iTeam)
	local forestLocked = FOREST_ENABLED and not Teams[iTeam]:IsHasTech(forestUnlockTech)

	local outsideDue = OUTSIDE_ENABLED and (turn + iPlayer) % OUTSIDE_INTERVAL == 0
	if outsideDue then
		perTurn = GetActionsPerTurn(iTeam)
		builds, nBuilds, available = GetAvailableBuilds(iTeam, pPlayer:GetCivilizationType())
	end

	for pCity in pPlayer:Cities() do
		local key = turn + pCity:GetID()
		local doFallout = FALLOUT_ENABLED and key % FALLOUT_INTERVAL == 0
		local doRepair  = (CONFIG.REPAIR_PILLAGED or CONFIG.REPAIR_ROADS)
			and key % REPAIR_INTERVAL == 0
		local doBuild   = key % BUILD_INTERVAL == 0

		if doFallout or doRepair or doBuild then
			local nPlots = CollectCityPlots(pCity, iPlayer)   -- once per city

			if doFallout then ClearFalloutCity(iPlayer, iTeam, nPlots) end
			if doRepair then
				if CONFIG.REPAIR_PILLAGED then RepairCity(iPlayer, iTeam, nPlots) end
				if CONFIG.REPAIR_ROADS then
					local ok, err = pcall(RepairRoadsCity, iPlayer, iTeam, nPlots)
					if not ok and not roadWarned then
						roadWarned = true
						print("[AutoImprovements] Road repair failed: " .. tostring(err))
					end
				end
			end

			if doBuild then
				if antActive then AntiquityForCity(iPlayer, iTeam, nPlots) end

				if builds == nil then   -- once per player, only when needed
					perTurn = GetActionsPerTurn(iTeam)
					builds, nBuilds, available = GetAvailableBuilds(iTeam, pPlayer:GetCivilizationType())
				end
				if nBuilds > 0 then
					BuildForCity(pCity, iPlayer, iTeam, builds, nBuilds, available, perTurn, nPlots, forestLocked)
				end
			end
		end
	end

	-- Guarded separately: a failure here must not affect the city passes
	if outsideDue and (nBuilds > 0 or antActive) then
		local perRun = OUTSIDE_PER_RUN + (perTurn - CONFIG.BASE_PER_TURN)
		local ok, err = pcall(ImproveOutsideRange, iPlayer, iTeam, available, perRun, antActive)
		if not ok and not outsideWarned then
			outsideWarned = true
			print("[AutoImprovements] Outside-range pass failed: " .. tostring(err))
		end
	end
end

-- Errors are logged instead of breaking the turn for other scripts
local function SafeDoTurn(iPlayer)
	local ok, err = pcall(DoTurn, iPlayer)
	if not ok then
		print("[AutoImprovements] ERROR for player " .. tostring(iPlayer) .. ": " .. tostring(err))
	end
end

-- A reload replaces the old handler instead of doubling it
if AutoImprovements_Handler then
	pcall(GameEvents.PlayerDoTurn.Remove, AutoImprovements_Handler)
end
AutoImprovements_Handler = SafeDoTurn
GameEvents.PlayerDoTurn.Add(SafeDoTurn)

print("AutoImprovements loaded. Range " .. tostring(BUILD_RANGE) .. ", every "
	.. tostring(BUILD_INTERVAL) .. " turns.")