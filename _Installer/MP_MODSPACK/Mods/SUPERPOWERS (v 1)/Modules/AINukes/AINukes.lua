--------------------------------------------------------------------------------
-- AINukeGift.lua
-- Gives AI civs nuclear units once they have completed the Manhattan Project.
--   * Unit type depends on techs (best available wins)
--   * Only gifted while the AI is below a city-based nuke threshold
--   * Requires the AI to own Uranium OR be ranked past a configurable world rank
--   * Runs once every N turns per AI (staggered by player ID to spread load)
--   * Never spawns into a city that is already out of air-unit room
-- Multiplayer safe: gameplay events only, no UI calls, no math.random,
-- only synced Game.Rand, deterministic player/city/unit iteration, and no
-- persistent or cached state (everything is recomputed from game state).
-- World rank is derived from synced player scores, with ties broken by player ID.
--------------------------------------------------------------------------------

-- ---------------------------------------------------------------------------
-- Config
-- ---------------------------------------------------------------------------
local TURN_INTERVAL      = 15   -- run once every N turns per AI
local STAGGER_BY_PLAYER  = true -- spread AIs across different turns (perf)
local CITIES_PER_NUKE    = 3    -- threshold = floor(cities / CITIES_PER_NUKE)
local MIN_THRESHOLD      = 1    -- an AI with at least 1 city can hold 1 nuke
local MAX_THRESHOLD      = 8    -- hard cap on nukes held at once
local MAX_GIFT_PER_RUN   = 2    -- never give more than this in a single run

-- Uranium bypass: an AI without Uranium still qualifies if its world rank
-- (1 = highest score among living major civs) is numerically GREATER than this.
-- With 4, civs ranked 5th or lower qualify without Uranium.
local WORLD_RANK_THRESHOLD = 4
local RANK_BYPASS_ENABLED  = true  -- set false to require Uranium always

-- Only spawn into cities that still have room for air units (conservative:
-- uses the base city air capacity, ignoring airport bonuses).
local RESPECT_AIR_CAPACITY = true

-- Sanitize config so a bad edit can't cause divide-by-zero / modulo-by-zero.
if TURN_INTERVAL < 1 then TURN_INTERVAL = 1 end
if CITIES_PER_NUKE < 1 then CITIES_PER_NUKE = 1 end
if MAX_THRESHOLD < MIN_THRESHOLD then MAX_THRESHOLD = MIN_THRESHOLD end
if MAX_GIFT_PER_RUN < 1 then MAX_GIFT_PER_RUN = 1 end

-- ---------------------------------------------------------------------------
-- Cached lookups (done once at load, not every turn)
-- ---------------------------------------------------------------------------
local PROJECT_MANHATTAN = GameInfoTypes.PROJECT_MANHATTAN_PROJECT
local RESOURCE_URANIUM  = GameInfoTypes.RESOURCE_URANIUM
local MAX_MAJOR         = GameDefines and GameDefines.MAX_MAJOR_CIVS or nil

-- Base air capacity per city; nil disables the capacity check.
local AIR_CAPACITY = nil
if RESPECT_AIR_CAPACITY and GameDefines ~= nil then
	AIR_CAPACITY = GameDefines.BASE_CITY_AIR_STACKING
end

-- Ordered best -> worst. First entry whose tech the AI has is the one given.
-- Entries whose unit or tech doesn't exist in this ruleset are skipped.
local NUKE_TIERS = {}
local function AddTier(unitType, techType)
	local unitID = GameInfoTypes[unitType]
	local techID = GameInfoTypes[techType]
	if unitID ~= nil and techID ~= nil then
		table.insert(NUKE_TIERS, { unit = unitID, tech = techID })
	end
end
AddTier("UNIT_ICBM_MISSILE",    "TECH_INTEGRATED_DEFENSE")
AddTier("UNIT_NUCLEAR_MISSILE", "TECH_ADVANCED_BALLISTICS")
AddTier("UNIT_ATOMIC_BOMB",     "TECH_NUCLEAR_FISSION")

-- Set of every nuke unit ID, used when counting what an AI already owns.
local NUKE_UNIT_SET = {}
for _, tier in ipairs(NUKE_TIERS) do
	NUKE_UNIT_SET[tier.unit] = true
end

-- Bail out entirely if the ruleset is missing what we need.
if PROJECT_MANHATTAN == nil or RESOURCE_URANIUM == nil
	or MAX_MAJOR == nil or #NUKE_TIERS == 0 then
	print("AINukeGift: required project/resource/units/defines not found, script disabled.")
	return
end

-- ---------------------------------------------------------------------------
-- Helpers
-- ---------------------------------------------------------------------------
local function GetBestNukeUnit(pTeamTechs)
	for i = 1, #NUKE_TIERS do
		local tier = NUKE_TIERS[i]
		if pTeamTechs:HasTech(tier.tech) then
			return tier.unit
		end
	end
	return nil
end

-- Counts nukes owned, stopping early once `limit` is reached (we only need to
-- know whether the AI is at/over its threshold, not the exact total).
local function CountNukes(pPlayer, limit)
	local count = 0
	for pUnit in pPlayer:Units() do
		if NUKE_UNIT_SET[pUnit:GetUnitType()] then
			count = count + 1
			if count >= limit then break end
		end
	end
	return count
end

local function GetThreshold(pPlayer)
	local threshold = math.floor(pPlayer:GetNumCities() / CITIES_PER_NUKE)
	if threshold < MIN_THRESHOLD then threshold = MIN_THRESHOLD end
	if threshold > MAX_THRESHOLD then threshold = MAX_THRESHOLD end
	return threshold
end

-- Free air-unit slots in a city (large number if the check is disabled).
local function GetAirRoom(pCity)
	if AIR_CAPACITY == nil then return 99 end
	local pPlot = Map.GetPlot(pCity:GetX(), pCity:GetY())
	if pPlot == nil then return 0 end
	local used = 0
	for i = 0, pPlot:GetNumUnits() - 1 do
		local pUnit = pPlot:GetUnit(i)
		if pUnit ~= nil and pUnit:GetDomainType() == DomainTypes.DOMAIN_AIR then
			used = used + 1
		end
	end
	return AIR_CAPACITY - used
end

-- Deterministic list of cities that can accept a unit (needed for a synced
-- random pick). Order follows the engine's city iteration order, which is
-- identical on every client.
local function GetEligibleCities(pPlayer)
	local slots = {}
	for pCity in pPlayer:Cities() do
		local room = GetAirRoom(pCity)
		if room > 0 then
			slots[#slots + 1] = { city = pCity, room = room }
		end
	end
	return slots
end

-- World rank among living major civs, 1 = best score.
-- Ties are broken by lower player ID so every client computes the same rank.
-- Deliberately NOT cached: scores change during a turn, and a cache that is
-- rebuilt at a different moment after a reload/resync could desync clients.
local function GetWorldRank(iPlayer)
	local myScore = Players[iPlayer]:GetScore()
	local rank = 1
	for i = 0, MAX_MAJOR - 1 do
		if i ~= iPlayer then
			local pOther = Players[i]
			if pOther ~= nil and pOther:IsAlive() then
				local otherScore = pOther:GetScore()
				if otherScore > myScore or (otherScore == myScore and i < iPlayer) then
					rank = rank + 1
				end
			end
		end
	end
	return rank
end

-- Uranium owned/imported, or (optionally) ranked past the threshold.
-- Uranium is checked first so the rank loop only runs when needed.
local function MeetsResourceOrRankRequirement(pPlayer, iPlayer)
	if pPlayer:GetNumResourceTotal(RESOURCE_URANIUM, true) > 0 then
		return true
	end
	if RANK_BYPASS_ENABLED and GetWorldRank(iPlayer) > WORLD_RANK_THRESHOLD then
		return true
	end
	return false
end

-- ---------------------------------------------------------------------------
-- Main
-- ---------------------------------------------------------------------------
local function OnPlayerDoTurn(iPlayer)
	-- Cheapest checks first.
	if iPlayer < 0 or iPlayer >= MAX_MAJOR then return end

	local iTurn = Game.GetGameTurn()
	local offset = STAGGER_BY_PLAYER and iPlayer or 0
	if (iTurn + offset) % TURN_INTERVAL ~= 0 then return end

	local pPlayer = Players[iPlayer]
	if pPlayer == nil or not pPlayer:IsAlive() or pPlayer:IsHuman() then return end
	if pPlayer:IsMinorCiv() or pPlayer:IsBarbarian() then return end
	if pPlayer:GetNumCities() <= 0 then return end

	-- 1. Manhattan Project completed by this AI's team
	local pTeam = Teams[pPlayer:GetTeam()]
	if pTeam == nil or pTeam:GetProjectCount(PROJECT_MANHATTAN) <= 0 then return end

	-- 2. Which nuke (if any) does their tech allow?
	local unitID = GetBestNukeUnit(pTeam:GetTeamTechs())
	if unitID == nil then return end

	-- 3. Below the city-based threshold? (cheap unit scan, done before the
	--    more expensive score-based rank check)
	local threshold = GetThreshold(pPlayer)
	local deficit = threshold - CountNukes(pPlayer, threshold)
	if deficit <= 0 then return end
	if deficit > MAX_GIFT_PER_RUN then deficit = MAX_GIFT_PER_RUN end

	-- 4. Must have Uranium OR be ranked worse than WORLD_RANK_THRESHOLD
	if not MeetsResourceOrRankRequirement(pPlayer, iPlayer) then return end

	-- 5. Spawn in cities that have room (synced RNG picks the city so all
	--    clients agree; the number of Game.Rand calls depends only on synced
	--    state, so the RNG stream stays identical everywhere).
	local slots = GetEligibleCities(pPlayer)
	for _ = 1, deficit do
		if #slots == 0 then break end
		local idx = Game.Rand(#slots, "AINukeGift city pick") + 1
		local slot = slots[idx]
		pPlayer:InitUnit(unitID, slot.city:GetX(), slot.city:GetY())
		slot.room = slot.room - 1
		if slot.room <= 0 then
			table.remove(slots, idx)
		end
	end
end

GameEvents.PlayerDoTurn.Add(OnPlayerDoTurn)
print("AINukeGift: loaded.")