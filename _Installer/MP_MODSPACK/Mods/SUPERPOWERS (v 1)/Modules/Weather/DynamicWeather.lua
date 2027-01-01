-- Dynamic Weather: visual only. Weather is a pure function of (map, turn).
-- Art technique and clouds.gr2 adapted from Tekamthi's Maritime Weather+.

include("FLuaVector")

---------------- settings (must match for all players) ----------------
local PLOTS_PER_SYSTEM = 300  -- 350 higher = fewer cloud groups (try 250 to 600)
local MIN_LIFETIME = 10        -- shortest life of a cloud group, in turns
local MAX_LIFETIME = 16       -- longest life (not below MIN_LIFETIME)
local TURNS_PER_MOVE = 3      -- turns a group stays put before moving (1 or more)
local TILES_PER_MOVE = 0      -- tiles a group travels each time it moves (0 = never moves)
local SPAWN_GAP = 6           -- clear tiles between a new group and any other (0 = may overlap)
local EDGE_MARGIN = 6         -- rows kept cloud-free at the north and south edges (0 = none)
local LAND_PERCENT = 30       -- share of groups that start over land (0 to 100)
local FOG_GAP = 2             -- no clouds within this many tiles of fog (0 = off, up to 8)
local FOG_INCLUDES_SEEN = false -- false: only unexplored tiles count as fog
                              -- true: explored tiles out of sight count too
local DRAW_CLOUD_ART = false   -- false: hide the fixed cloud model, keep particles
local PUFFS_PER_TILE = 1      -- particle effects per cloud tile (1 to 6)
local SCATTER = 0.35          -- how far puffs stray from centre, in tiles (0 to 1)
local HEIGHT_VARY = 0.15       -- random extra height, in tiles (0 to 1)
local PUFF_HEIGHT = 1.5       -- base height above ground, in tiles (0 to 5)
local DRAW_ON_ALL_TILES = true -- test: also cities, improvements, resources, mountains
local MIN_SIZE = 3            -- smallest group, in tiles (1 or more)
local MAX_SIZE = 8           -- largest group, in tiles (not below MIN_SIZE)
local FADE_TURNS = 0          -- turns to grow at birth and shrink at the end (0 = off)
local START_SIZE = 2          -- tiles on the first and last turn (1 or more)
local SHADOW_FADE = 1.5       -- seconds for shadows to fade in or out (0 = instant)
local RELOAD_EACH_TURN = false -- true: redraw every cloud tile at turn start; false: only changes
-- Load time. 0: replay the whole game on load (slow late in a game).
-- N: clouds are rebuilt from scratch every N turns, so a load only replays
-- the current block. All clouds may rearrange when a new block starts.
local REBUILD_EVERY = 50
------------------------------------------------------------------------

-- engine art IDs: a wrong number may show the wrong graphic or crash
local CLOUD_ART, BIG_ART = 60, 61

-- bad settings are corrected instead of breaking the script
local function whole(v, default, low, high)
  local n = tonumber(v)
  if not n or n ~= n then n = default end -- not a number
  return math.floor(math.max(low, math.min(high or 100000, n)))
end
PLOTS_PER_SYSTEM = whole(PLOTS_PER_SYSTEM, 350, 50)
MIN_LIFETIME = whole(MIN_LIFETIME, 5, 1, 500)
MAX_LIFETIME = whole(MAX_LIFETIME, 15, MIN_LIFETIME, 500)
SHADOW_FADE = math.max(0, math.min(30, tonumber(SHADOW_FADE) or 1.5))
FADE_TURNS = whole(FADE_TURNS, 3, 0)
START_SIZE = whole(START_SIZE, 2, 1)
TURNS_PER_MOVE = whole(TURNS_PER_MOVE, 3, 1)
TILES_PER_MOVE = whole(TILES_PER_MOVE, 1, 0, 20)
SPAWN_GAP = whole(SPAWN_GAP, 2, 0, 50)
EDGE_MARGIN = whole(EDGE_MARGIN, 2, 0, 100)
LAND_PERCENT = whole(LAND_PERCENT, 50, 0, 100)
MIN_SIZE = math.min(40, whole(MIN_SIZE, 6, 1))
MAX_SIZE = math.min(40, whole(MAX_SIZE, 10, MIN_SIZE))

FOG_GAP = whole(FOG_GAP, 2, 0, 8)
REBUILD_EVERY = whole(REBUILD_EVERY, 50, 0)
if REBUILD_EVERY > 0 then REBUILD_EVERY = math.max(REBUILD_EVERY, MAX_LIFETIME) end
PUFFS_PER_TILE = whole(PUFFS_PER_TILE, 3, 1, 6)
SCATTER = math.max(0, math.min(1, tonumber(SCATTER) or 0.45))
HEIGHT_VARY = math.max(0, math.min(1, tonumber(HEIGHT_VARY) or 0.2))
PUFF_HEIGHT = math.max(0, math.min(5, tonumber(PUFF_HEIGHT) or 0.3))

local W, H = Map.GetGridSize()
local systems = math.max(3, math.floor(W * H / PLOTS_PER_SYSTEM))

local function mix(...)
  local h = 17
  for _, v in ipairs({...}) do
    h = ((h + v + 1) * 48271) % 2147483647
    h = (h * 69621) % 2147483647
  end
  return h
end

local seed = mix(W, H)
for i = 0, Map.GetNumPlots() - 1, 7 do
  seed = mix(seed, Map.GetPlotByIndex(i):GetPlotType())
end

-- axial hex neighbours
local STEPS = { {1,0}, {-1,0}, {0,1}, {-1,1}, {0,-1}, {1,-1} }

-- grow a solid blob of hexes, as offsets from its centre: each new hex is
-- one that touches the blob well, so there are no thin arms or holes
local function Shape(s, gen)
  local size = MIN_SIZE + mix(seed, s, gen, 5) % (MAX_SIZE - MIN_SIZE + 1)
  local cells, used = {}, {}
  local function add(q, r)
    cells[#cells + 1] = { q, r }
    used[q * 1000 + r] = true
  end
  add(0, 0)
  while #cells < size do
    local open, seen, best = {}, {}, 0
    for _, c in ipairs(cells) do
      for _, d in ipairs(STEPS) do
        local q, r = c[1] + d[1], c[2] + d[2]
        local key = q * 1000 + r
        if not used[key] and not seen[key] then
          seen[key] = true
          local n = 0
          for _, e in ipairs(STEPS) do
            if used[(q + e[1]) * 1000 + r + e[2]] then n = n + 1 end
          end
          open[#open + 1] = { q, r, n }
          best = math.max(best, n)
        end
      end
    end
    -- fill near-enclosed gaps first, otherwise any hex touching two or more
    local need = best >= 4 and best or math.min(2, best)
    local pick = {}
    for _, c in ipairs(open) do
      if c[3] >= need then pick[#pick + 1] = c end
    end
    local c = pick[mix(seed, s, gen, 100 + #cells) % #pick + 1]
    add(c[1], c[2])
  end
  return cells
end

-- the most central of the first n hexes gets the big cloud
local function Middle(cells, n)
  local mq, mr = 0, 0
  for i = 1, n do mq, mr = mq + cells[i][1] / n, mr + cells[i][2] / n end
  local mid, near = 1, math.huge
  for i = 1, n do
    local dq, dr = cells[i][1] - mq, cells[i][2] - mr
    local dist = dq * dq + dr * dr + dq * dr
    if dist < near then mid, near = i, dist end
  end
  return mid
end

-- tiles showing at this age. Hexes are kept in the order they grew, so the
-- first n are always one connected mass
local function VisibleSize(full, age, life)
  local fade = math.min(FADE_TURNS, math.floor(life / 2))
  local phase = math.min(age + 1, life - age)
  if phase > fade then return full end
  local start = math.min(START_SIZE, full)
  return start + math.floor((full - start) * (phase - 1) / fade)
end

local function Life(s)
  return MIN_LIFETIME + mix(seed, s, 7) % (MAX_LIFETIME - MIN_LIFETIME + 1)
end

-- where a group's centre is at a given age (offset coordinates)
local function Position(g, age)
  -- wind bands: tropics and poles blow west, mid-latitudes east
  local lat = math.abs(g.y - (H - 1) / 2) / (H / 2)
  local dist = math.floor(age / TURNS_PER_MOVE) * TILES_PER_MOVE
  local x = g.x + ((lat > 0.33 and lat < 0.66) and dist or -dist)
  local y = g.y + math.floor(g.slant * dist + 0.5)
  if Map.IsWrapX() then x = x % W end
  return x, math.max(g.lowY, math.min(g.highY, y))
end

-- history[s][gen] = the group, or false if there was no room for it
local history = {}
for s = 1, systems do history[s] = {} end

-- the offset column and row of a group's nth tile
local function TileAt(g, x, y, n)
  local c = g.cells[n]
  local r = y + c[2]
  local col = x - math.floor(y / 2) + c[1] + math.floor(r / 2)
  if Map.IsWrapX() then col = col % W end
  return col, r
end

local function Key(col, r)
  return r * 1000000 + col
end

-- records every tile within SPAWN_GAP of a group. near[key] is the distance
-- to the closest group, so each tile is visited only a few times however
-- many groups there are
local function Block(near, g, x, y)
  local cols, rows = {}, {}
  local function visit(col, r, d)
    local key = Key(col, r)
    if not near[key] or d < near[key] then
      near[key] = d
      cols[#cols + 1], rows[#rows + 1] = col, r
    end
  end
  for n = 1, #g.cells do
    local col, r = TileAt(g, x, y, n)
    visit(col, r, 0)
  end
  local i = 1
  while cols[i] do
    local col, r = cols[i], rows[i]
    local d = near[Key(col, r)]
    if d < SPAWN_GAP then
      local q = col - math.floor(r / 2)
      for _, step in ipairs(STEPS) do
        local nr = r + step[2]
        local nc = q + step[1] + math.floor(nr / 2)
        if Map.IsWrapX() then nc = nc % W end
        visit(nc, nr, d + 1)
      end
    end
    i = i + 1
  end
end

-- same as Block, but each group's area is worked out once per position
local function Mark(near, g, x, y)
  local spot = Key(x, y)
  if g.spot ~= spot then
    local own = {}
    Block(own, g, x, y)
    g.spot, g.area = spot, own
  end
  for key in pairs(g.area) do near[key] = true end
end

-- the blocked tiles around every group alive on this turn
local function Occupied(turn)
  local near = {}
  for o = 1, systems do
    local life = Life(o)
    local t = turn + mix(seed, o) % life
    local g = history[o][math.floor(t / life)]
    if g then
      local x, y = Position(g, t % life)
      Mark(near, g, x, y)
    end
  end
  return near
end

-- creates a new group, keeping its distance from those alive on that turn
local function Spawn(s, gen, near)
  local g = { cells = Shape(s, gen) }
  g.slant = (mix(seed, s, gen, 4) % 5 - 2) / 4

  -- limits for the centre so that no tile enters the edge margin
  local south, north = 0, 0
  for _, c in ipairs(g.cells) do
    south, north = math.min(south, c[2]), math.max(north, c[2])
  end
  g.lowY, g.highY = EDGE_MARGIN - south, H - 1 - EDGE_MARGIN - north
  if g.lowY > g.highY then -- margin too large for this map: use the middle
    g.lowY = math.floor((H - 1) / 2)
    g.highY = g.lowY
  end

  local function Fits(x, y)
    if not near then return true end
    for n = 1, #g.cells do
      if near[Key(TileAt(g, x, y, n))] then return false end
    end
    return true
  end

  -- some groups look for a land tile to start on (same result everywhere)
  local wantLand = mix(seed, s, gen, 8) % 100 < LAND_PERCENT
  local rows = g.highY - g.lowY + 1
  local spareX, spareY
  for try = 0, 59 do
    local x, y
    if try == 0 then
      x, y = mix(seed, s, gen, 1) % W, g.lowY + mix(seed, s, gen, 2) % rows
    else
      x = mix(seed, s, gen, 20, try) % W
      y = g.lowY + mix(seed, s, gen, 60, try) % rows
    end
    if Fits(x, y) then
      if not wantLand or not Map.GetPlot(x, y):IsWater() then
        g.x, g.y = x, y
        return g
      end
      if not spareX then spareX, spareY = x, y end
    end
  end
  -- no suitable land: take a water spot that fits, or skip this group
  if not spareX then return false end
  g.x, g.y = spareX, spareY
  return g
end

-- each new group depends on where the others are, so births are worked
-- out in turn order from the start of the game
local simulated, block = -MAX_LIFETIME - 1, 0
local function Simulate(turn)
  if REBUILD_EVERY > 0 then
    -- the start depends only on the turn, never on when the game was loaded,
    -- so reloads and all multiplayer computers get the same clouds
    local b = math.floor(turn / REBUILD_EVERY)
    if b ~= block then
      block = b
      simulated = b * REBUILD_EVERY - MAX_LIFETIME - 1
      for s = 1, systems do history[s] = {} end
    end
  end
  for now = simulated + 1, turn do
    local near -- built only on turns that have a birth
    for s = 1, systems do
      local life = Life(s)
      local t = now + mix(seed, s) % life
      if t >= 0 and t % life == 0 then
        local gen = t / life
        -- never redo a birth, so a retry after an error gives the same result
        if history[s][gen] == nil then
          if SPAWN_GAP > 0 then near = near or Occupied(now) end
          local g = Spawn(s, gen, near)
          history[s][gen] = g
          if near and g then Mark(near, g, g.x, g.y) end
          history[s][gen - 1] = nil -- finished groups are no longer needed
        end
      end
    end
    simulated = now
  end
end

-- returns { [plotIndex] = kind } for this or a later turn, ignoring fog
local function Forecast(turn)
  Simulate(turn)
  local out = {}
  for s = 1, systems do
    local life = Life(s)
    local t = turn + mix(seed, s) % life
    local gen, age = math.floor(t / life), t % life
    local g = history[s][gen]
    if g then
      local x, y = Position(g, age)
      local q = x - math.floor(y / 2)
      local cells = g.cells
      local count = VisibleSize(#cells, age, life)
      -- very small wisps have no big centre cloud
      local mid = count >= 4 and Middle(cells, count)
      for n = 1, count do
        local c = cells[n]
        local r = y + c[2]
        local col = q + c[1] + math.floor(r / 2)
        if Map.IsWrapX() then col = col % W end
        if col >= 0 and col < W and r >= 0 and r < H then
          local i = Map.GetPlot(col, r):GetPlotIndex()
          -- where groups overlap, the stronger weather wins
          out[i] = math.max(out[i] or 0, n == mid and 2 or 1)
        end
      end
    end
  end
  return out
end

-- computed once per turn and shared; callers must not change the table
local cacheTurn, cache = nil, nil
local function Weather()
  local turn = Game.GetGameTurn()
  if turn ~= cacheTurn then
    cache = Forecast(turn)
    cacheTurn = turn
  end
  return cache
end

-- an error is logged instead of stopping the game's event
local function Safe(name, f)
  return function(...)
    local ok, err = pcall(f, ...)
    if not ok then print("DW: " .. name .. " failed: " .. tostring(err)) end
  end
end

-- true if the team has fog on this plot or within FOG_GAP tiles of it.
-- Visibility is game data, so every computer gets the same answer for a team
local function NearFog(p, team)
  if FOG_GAP == 0 then return false end
  local x, y = p:GetX(), p:GetY()
  local q = x - math.floor(y / 2)
  for dr = -FOG_GAP, FOG_GAP do
    local r = y + dr
    if r >= 0 and r < H then
      for dq = math.max(-FOG_GAP, -FOG_GAP - dr), math.min(FOG_GAP, FOG_GAP - dr) do
        local col = q + dq + math.floor(r / 2)
        if Map.IsWrapX() then col = col % W end
        if col >= 0 and col < W then
          local other = Map.GetPlot(col, r)
          if not other:IsRevealed(team, false)
             or (FOG_INCLUDES_SEEN and not other:IsVisible(team, false)) then
            return true
          end
        end
      end
    end
  end
  return false
end

-- drawing: clouds near the active team's fog are hidden
local artID, drawn, ready = { CLOUD_ART, BIG_ART }, {}, false

local function CanDraw(p)
  if DRAW_ON_ALL_TILES then return true end
  return p:GetImprovementType() == -1 and p:GetResourceType() == -1
     and not p:IsCity() and not p:IsMountain()
end

local function Hex(p)
  return ToHexFromGrid({ x = p:GetX(), y = p:GetY() })
end

-- ground shadow: each darkness step is its own style in Highlights.xml
-- with its own texture, lightest first
local SHADOW_STYLES = { "DWShadow1", "DWShadow2", "DWShadow3", "DWShadow4",
  "DWShadow5", "DWShadow6", "DWShadow7", "DWShadow8", "DWShadow9", "DWShadow" }
local SHADOW_COLOR = Vector4(0, 0, 0, 1)
local shade, fadeClock, redraw = {}, 0, false
local dirty = {} -- steps whose tiles changed since the last draw -- shade[plot] = step 1 to 10

local puffed -- { [plotIndex] = puffs made }; nil before the first clear
local Retry -- defined below

-- a shadow needs a cloud above it: with particles only, wait for a puff
local function Shown(i)
  if not drawn[i] then return false end
  if DRAW_CLOUD_ART or not DWFxSpawn then return true end
  return puffed ~= nil and puffed[i] ~= nil
end

-- redraws the steps that changed, or every step when redraw is set
local function Reshade()
  for step, style in ipairs(SHADOW_STYLES) do
    if redraw or dirty[step] then Events.ClearHexHighlightStyle(style) end
  end
  for i, step in pairs(shade) do
    if redraw or dirty[step] then
      Events.SerialEventHexHighlight(Hex(Map.GetPlotByIndex(i)), true, SHADOW_COLOR, SHADOW_STYLES[step])
    end
  end
  redraw, dirty = false, {}
end

-- moves every shadow one step toward what is on screen; false when done
local function FadeStep()
  local full, changed = #SHADOW_STYLES, false
  local function set(i, old, new)
    shade[i] = new > 0 and new or nil
    dirty[old], dirty[new], changed = true, true, true
  end
  for i in pairs(drawn) do
    local step = shade[i] or 0
    if Shown(i) and step < full then set(i, step, step + 1) end
  end
  for i, step in pairs(shade) do
    if not Shown(i) then set(i, step, step - 1) end
  end
  return changed
end

-- shows the finished shadows at once
local function SnapShadows()
  shade = {}
  for i in pairs(drawn) do
    if Shown(i) then shade[i] = #SHADOW_STYLES end
  end
  redraw = true
  Reshade()
end

local function Remove(i)
  local p = Map.GetPlotByIndex(i)
  -- never remove the graphic of a real improvement built since
  if DRAW_CLOUD_ART and (DRAW_ON_ALL_TILES or p:GetImprovementType() == -1) then
    local h = Hex(p)
    Events.SerialEventImprovementDestroyed(h.x, h.y)
  end
  drawn[i] = nil
end

local function Add(i, kind)
  local h = Hex(Map.GetPlotByIndex(i))
  if DRAW_CLOUD_ART then
    Events.SerialEventImprovementCreated(h.x, h.y, 1, 1, 63, artID[kind], -1, -1, 0, nil)
  end
  drawn[i] = kind
end

local fogChanged, animating = false, false
local Refresh, AfterFog -- defined below

local fogClock = 0

local Animate = function(dt)
  dt = math.min(dt, 0.1) -- a stall must not show everything at once
  fogClock = fogClock + dt
  if fogChanged and fogClock >= 0.25 then -- at most 4 refreshes a second
    fogChanged, fogClock = false, 0
    Refresh(false, true)
    return
  end
  local fading = true
  fadeClock = fadeClock + dt
  if fadeClock >= SHADOW_FADE / #SHADOW_STYLES then
    fadeClock = 0
    fading = FadeStep()
  end
  if redraw or next(dirty) then Reshade() end
  if not fading and not fogChanged then animating = false end
end

local function OnUpdate(dt)
  if DWFxUpkeep then DWFxUpkeep() end -- keeps the particle puffs alive
  if Retry then Retry(dt) end
  if not animating then return end
  local ok, err = pcall(Animate, dt)
  if not ok then
    animating = false
    print("DW: Glide failed: " .. tostring(err))
  end
end

function Refresh(instant, fromFog)
  if not ready then return end
  local want, team = {}, Game.GetActiveTeam()
  local reload = RELOAD_EACH_TURN and fromFog ~= true
  for i, kind in pairs(Weather()) do
    local p = Map.GetPlotByIndex(i)
    if artID[kind] and CanDraw(p) and not NearFog(p, team) then want[i] = kind end
  end
  -- every change is made in the same frame, so a cloud appears as a whole
  local changed = false
  for i in pairs(drawn) do
    if not want[i] then
      Remove(i)
      changed = true
    end
  end
  for i, kind in pairs(want) do
    if reload or drawn[i] ~= kind then
      if drawn[i] then Remove(i) end
      Add(i, kind)
      changed = true
    end
  end
  animating = false
  if instant == true or SHADOW_FADE == 0 then
    SnapShadows()
  else
    animating = true
  end
  if fromFog == true and changed and AfterFog then AfterFog() end
end

local SafeRefresh = Safe("Refresh", Refresh)

Events.LoadScreenClose.Add(function()
  ready = true
  ContextPtr:SetHide(false) -- a hidden context gets no update calls
  ContextPtr:SetUpdate(OnUpdate)
  SafeRefresh(true)
end)
Events.ActivePlayerTurnStart.Add(SafeRefresh)
Events.GameplaySetActivePlayer.Add(SafeRefresh)
-- other screens can wipe highlights, so redraw on the next frame
local RequestReshade = Safe("Reshade", function()
  if ready then
    redraw = true
    animating = true
  end
end)
Events.ClearHexHighlights.Add(RequestReshade)
Events.SerialEventExitCityScreen.Add(RequestReshade)
-- fires once per tile, so only note it and refresh on the next frame
if FOG_GAP > 0 then
  Events.HexFOWStateChanged.Add(Safe("Fog", function()
    if ready then
      fogChanged = true
      animating = true
    end
  end))
end

---------------- unit penalties (changes game state) ----------------
-- GameEvents run on every computer as part of the game itself. Never
-- apply these from the Events.* drawing callbacks above.
local DW_PENALTY = GameInfoTypes["PROMOTION_DW_CLOUD"]
local DW_RANGE = GameInfoTypes["PROMOTION_DW_RANGE"]
-- penalties ignore fog: FOG_GAP only hides clouds on screen
local function InCloud(p)
  return Weather()[p:GetPlotIndex()] ~= nil and CanDraw(p)
end

local function Set(unit, promotion, on)
  if unit:IsHasPromotion(promotion) ~= on then
    unit:SetHasPromotion(promotion, on)
  end
end

local function UpdateUnit(unit)
  local p = unit and unit:GetPlot()
  if not p then return end
  local on = unit:GetDomainType() ~= DomainTypes.DOMAIN_AIR and InCloud(p)
  Set(unit, DW_PENALTY, on)
  -- base range, so range-1 units can still attack
  local info = GameInfo.Units[unit:GetUnitType()]
  Set(unit, DW_RANGE, on and info ~= nil and (info.Range or 0) >= 2)
end

local function UpdatePlayer(player)
  if player and player:IsAlive() then
    for unit in player:Units() do UpdateUnit(unit) end
  end
end

-- decided from game data only, so a rejoining player does the same work
local function FirstAlivePlayer()
  for i = 0, GameDefines.MAX_CIV_PLAYERS do
    if Players[i] and Players[i]:IsAlive() then return i end
  end
end

if DW_PENALTY and DW_RANGE then
  -- the clouds move for everyone when the turn changes, so the first player
  -- updates all units; later players only refresh their own
  GameEvents.PlayerDoTurn.Add(Safe("PlayerDoTurn", function(iPlayer)
    if iPlayer == FirstAlivePlayer() then
      for i = 0, GameDefines.MAX_CIV_PLAYERS do UpdatePlayer(Players[i]) end
    else
      UpdatePlayer(Players[iPlayer])
    end
  end))

  GameEvents.UnitSetXY.Add(Safe("UnitSetXY", function(iPlayer, iUnit)
    local player = Players[iPlayer]
    if player then UpdateUnit(player:GetUnitByID(iUnit)) end
  end))
else
  print("DW: cloud promotions not found, unit penalties are off")
end

-- lets other screens (WorldView) ask whether a plot is under a cloud
LuaEvents.DynamicWeatherQuery.Add(Safe("Query", function(plotIndex, answer)
  local p = Map.GetPlotByIndex(plotIndex)
  answer.clouded = p ~= nil and InCloud(p) and not NearFog(p, Game.GetActiveTeam())
end))

---------------- particle clouds (DWParticles plugin) ----------------
-- at turn start, add effects to newly clouded tiles and remove them from
-- tiles that are now clear
-- a fixed "random" number from 0 to 1 for each tile, puff and use, so
-- puffs stay put when they are respawned (visual only)
local function Noise(i, puff, use)
  local v = math.sin(i * 12.9898 + puff * 78.233 + use * 37.719) * 43758.5453
  return v - math.floor(v)
end

local missing, retries, retryClock = false, 0, 0
local RETRY_SECONDS, MAX_RETRIES = 1, 10

local function Particles()
  if not DWFxSpawn then
    print("DW: DWParticles plugin not loaded")
    return
  end
  local want, team = {}, Game.GetActiveTeam()
  for i in pairs(Weather()) do
    local p = Map.GetPlotByIndex(i)
    if CanDraw(p) and not NearFog(p, team) then want[i] = p end
  end
  -- an older DLL has no DWFxRemove, so everything is respawned instead
  if RELOAD_EACH_TURN or not puffed or not DWFxRemove then
    DWFxClear()
    puffed = {}
  else
    for i in pairs(puffed) do
      if not want[i] then
        DWFxRemove(i)
        puffed[i] = nil
      end
    end
  end
  -- width of one tile in world units
  local x0, y0 = GridToWorld(0, 0)
  local x1, y1 = GridToWorld(1, 0)
  local tile = math.sqrt((x1 - x0) ^ 2 + (y1 - y0) ^ 2)
  local made, total = 0, 0
  for i, p in pairs(want) do
    local have = puffed[i] or 0
    if have < PUFFS_PER_TILE then
      local x, y, z = GridToWorld(p:GetX(), p:GetY())
      for puff = have + 1, PUFFS_PER_TILE do
        local angle = Noise(i, puff, 1) * 2 * math.pi
        local dist = math.sqrt(Noise(i, puff, 2)) * SCATTER * tile
        local lift = Noise(i, puff, 3) * HEIGHT_VARY * tile
        total = total + 1
        if DWFxSpawn(x + math.cos(angle) * dist, y + math.sin(angle) * dist,
                     z + lift + PUFF_HEIGHT * tile, i) then
          made = made + 1
          puffed[i] = (puffed[i] or 0) + 1 -- the rest are retried later
        end
      end
    end
  end
  print("DW: particle clouds " .. made .. "/" .. total)
  missing = made < total
  if made > 0 then animating = true end -- fade in the new shadows
end

local SafeParticles = Safe("Particles", Particles)

-- a turn or fog change starts a fresh set of retries
local function NewRound()
  retries, retryClock = 0, 0
  SafeParticles()
end

function Retry(dt)
  -- a retry must not respawn everything
  if not missing or RELOAD_EACH_TURN or not DWFxRemove then return end
  if retries >= MAX_RETRIES then return end
  retryClock = retryClock + math.min(dt, 0.1)
  if retryClock < RETRY_SECONDS then return end
  retryClock, retries = 0, retries + 1
  SafeParticles()
end

AfterFog = NewRound
Events.LoadScreenClose.Add(NewRound)
Events.ActivePlayerTurnStart.Add(NewRound)