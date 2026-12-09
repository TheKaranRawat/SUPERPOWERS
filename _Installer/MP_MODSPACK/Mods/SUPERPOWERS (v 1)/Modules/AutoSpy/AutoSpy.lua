-- SpyAutomation.lua  (v2: spies are automated BY DEFAULT)
-- UI-context module. Add it to the mod (VFS = true) and call
--     include("SpyAutomation")
-- near the top of your copy of EspionageOverview.lua.
--
-- MULTIPLAYER SAFETY
--   * Runs only in the UI context, only for the local active player.
--   * Never changes game state directly. It only sends the SAME network command the
--     manual "Move" button sends (Network.SendMoveSpy), so every machine processes
--     the identical command in the identical order.
--   * Its flags live only in this UI context (not in gameplay state), so they cannot desync.
--   * No randomness, no pairs() ordering: candidates use a strict total order.
--   * Disabled in hot-seat (flags are per spy slot, not per player).
--
-- VERIFY AGAINST THE BASE EspionageOverview.lua (marked "VERIFY" below):
--   1. Fields of the entries returned by pPlayer:GetEspionageSpies() (CityX / CityY / AgentID)
--   2. The exact argument list of Network.SendMoveSpy

SpyAutomation = {}

-- Default behaviour: a spy is automated unless m_off[i] is set.
local m_off         = {}  -- [spyIndex] = true when automation is switched off for that spy
local m_target      = {}  -- [spyIndex] = "owner:cityID" automation last assigned (or adopted)
local m_targetOwner = {}  -- [spyIndex] = owner of that target
local m_seenFree    = {}  -- [spyIndex] = true once we saw the spy unassigned (since it was last adopted)
local m_sentTurn    = {}  -- [spyIndex] = turn a command was last sent (avoids double sends)

local function GetPlayerAndAgents()
	if Game.IsHotSeat() then return nil, nil end
	local pPlayer = Players[Game.GetActivePlayer()]
	if pPlayer == nil then return nil, nil end
	return pPlayer, pPlayer:GetEspionageSpies()
end

-- Returns "owner:cityID", owner for an assigned spy, or nil for an unassigned spy.
-- VERIFY: unassigned spies have CityX == nil or CityX < 0.
local function GetAgentCity(agent)
	if agent.CityX == nil or agent.CityX < 0 then return nil end
	local plot = Map.GetPlot(agent.CityX, agent.CityY)
	if plot == nil then return nil end
	local city = plot:GetPlotCity()
	if city == nil then return nil end
	return city:GetOwner() .. ":" .. city:GetID(), city:GetOwner()
end

-- Looks at every automated spy and decides whether it was moved by hand.
--  * unassigned spy                       -> remember that we saw it free
--  * assigned, nothing recorded, seen free -> assigned by the player: automation off
--  * assigned, nothing recorded, never seen free (e.g. after load) -> adopt it as ours
--  * assigned somewhere other than our target -> moved by the player: automation off
function SpyAutomation.SyncManual()
	local _, agents = GetPlayerAndAgents()
	if agents == nil then return end
	for i, agent in ipairs(agents) do
		if not m_off[i] then
			local key, owner = GetAgentCity(agent)
			if key == nil then
				m_seenFree[i] = true
			elseif m_target[i] == nil then
				if m_seenFree[i] then
					m_off[i] = true
				else
					m_target[i], m_targetOwner[i] = key, owner
				end
			elseif key ~= m_target[i] then
				m_off[i] = true
			end
		end
	end
end

function SpyAutomation.Run()
	local pPlayer, agents = GetPlayerAndAgents()
	if agents == nil or #agents == 0 then return end
	if not pPlayer:IsAlive() then return end

	SpyAutomation.SyncManual()
	local turn = Game.GetGameTurn()

	-- Spies that need work, and civs that already have one of our spies
	-- (manual spies, automated spies, and commands already sent this turn).
	local todo, covered = {}, {}
	for i, agent in ipairs(agents) do
		local key, owner = GetAgentCity(agent)
		if key ~= nil then
			covered[owner] = true
		elseif m_sentTurn[i] == turn then
			covered[m_targetOwner[i]] = true
		elseif not m_off[i] then
			todo[#todo + 1] = i
		end
	end
	if #todo == 0 then return end  -- nothing to do: no scan, no cost

	-- Best-science city of each eligible civ.
	local myID   = pPlayer:GetID()
	local myTeam = pPlayer:GetTeam()
	local pTeam  = Teams[myTeam]
	local cands  = {}
	for id = 0, GameDefines.MAX_MAJOR_CIVS - 1 do
		local pOther = Players[id]
		if id ~= myID and pOther ~= nil and pOther:IsAlive() and not covered[id]
			and pTeam:IsHasMet(pOther:GetTeam()) then
			-- Skip civs with nothing to steal, if the API is available.
			if pPlayer.GetNumTechsToSteal == nil or pPlayer:GetNumTechsToSteal(id) > 0 then
				local best = nil
				for city in pOther:Cities() do
					if city:GetPlot():IsRevealed(myTeam, false) then
						local sci = city:GetYieldRate(YieldTypes.YIELD_SCIENCE)
						local cid = city:GetID()
						if best == nil or sci > best.sci or (sci == best.sci and cid < best.id) then
							best = { owner = id, id = cid, x = city:GetX(), y = city:GetY(), sci = sci }
						end
					end
				end
				if best ~= nil then cands[#cands + 1] = best end
			end
		end
	end

	-- Strict total order (one candidate per civ, so owner is unique): highest science first.
	table.sort(cands, function(a, b)
		if a.sci ~= b.sci then return a.sci > b.sci end
		return a.owner < b.owner
	end)

	-- Spies in index order take candidates in order, so each civ is used at most once.
	for n, i in ipairs(todo) do
		local c = cands[n]
		if c == nil then break end
		-- VERIFY: argument list must match what the base Move button sends.
		Network.SendMoveSpy(myID, agents[i].AgentID or i, c.x, c.y, false)
		m_target[i]      = c.owner .. ":" .. c.id
		m_targetOwner[i] = c.owner
		m_sentTurn[i]    = turn
	end
end

-- ---------- UI helpers ----------

function SpyAutomation.IsAuto(i)
	return not m_off[i]
end

function SpyAutomation.SetAuto(i, on)
	if on then
		local _, agents = GetPlayerAndAgents()
		if agents == nil or agents[i] == nil then return end
		-- Adopt the spy's current city so it is not mistaken for a manual move.
		local key, owner = GetAgentCity(agents[i])
		m_off[i], m_seenFree[i] = nil, nil
		m_target[i], m_targetOwner[i] = key, owner
		SpyAutomation.Run()
	else
		m_off[i] = true
	end
end

function SpyAutomation.SetAll(on)
	local _, agents = GetPlayerAndAgents()
	if agents == nil then return end
	for i, agent in ipairs(agents) do
		if on then
			local key, owner = GetAgentCity(agent)
			m_off[i], m_seenFree[i] = nil, nil
			m_target[i], m_targetOwner[i] = key, owner
		else
			m_off[i] = true
		end
	end
	if on then SpyAutomation.Run() end
end

function SpyAutomation.AllAuto()
	local _, agents = GetPlayerAndAgents()
	if agents == nil or #agents == 0 then return false end
	for i = 1, #agents do
		if m_off[i] then return false end
	end
	return true
end

-- Every turn for the local player (fires locally on every machine; the resulting
-- network commands are what get synchronized).
Events.ActivePlayerTurnStart.Add(SpyAutomation.Run)
