-- BudgetOverview.lua : read-only economy dashboard for Civ V (BNW)
-- Never changes game state and sends no network messages.
-- Hardened: every game call is guarded, a failing section can no longer break the
-- popup, history is keyed per game, and heavy work is cached or reduced.
include("InstanceManager")

---------------------------------------------------------------- CONFIG
local TURN_OPTIONS    = { 10, 20, 50, 100 }  -- graph window choices
local defaultWindow   = 4                    -- index into TURN_OPTIONS (4 = 100 turns)
local PIE_SIZE        = 120                  -- pixels
local STRIP           = 2                    -- pie row height; 3 = fewer controls
local GRAPH_W, GRAPH_H = 860, 180   -- taller graph = finer detail (XML must match)
local TREND_TURNS     = 10
-- Open/close animation (customise here)
local FADE_IN_TIME    = 0.25                 -- seconds to fade in
local FADE_OUT_TIME   = 0.18                 -- seconds to fade out
local SLIDE_IN_TIME   = 0.25                 -- seconds to slide in
local SLIDE_OUT_TIME  = 0.18                 -- seconds to slide out
local SLIDE_DISTANCE  = 40                   -- pixels the window travels (0 = no slide)
local CLOSE_ON_RIGHT_CLICK = true            -- right click closes the panel
local CLOSE_ON_SIDE_BUTTON = true            -- mouse side buttons (back/forward) close it

local COLORS = {
  {230,184, 50}, { 70,150,230}, { 90,190,100}, {220, 90, 80},
  {170,110,210}, { 70,200,200}, {235,135, 50}, {160,160,160},
}

-- History must cover the largest graph window and the trend span.
local MAX_HISTORY = TREND_TURNS
for _, v in ipairs(TURN_OPTIONS) do MAX_HISTORY = math.max(MAX_HISTORY, v) end

local FOOD_PER_POP = GameDefines.FOOD_CONSUMPTION_PER_POPULATION or 2

local stripIM  = InstanceManager:new("StripInstance",  "Box",   Controls.ChartStack)
local legendIM = InstanceManager:new("LegendInstance", "Root",  Controls.ChartStack)
local barIM    = InstanceManager:new("BarInstance",    "Box",   Controls.GraphArea)
local statIM   = InstanceManager:new("StatInstance",   "Root",  Controls.StatArea)

local windowIndex = TURN_OPTIONS[defaultWindow] and defaultWindow or #TURN_OPTIONS
local history = {}   -- [playerID] = { [turn] = {prod=, gold=, net=} }

---------------------------------------------------------------- HELPERS
local function Log(where, err)
  print("BudgetOverview [" .. tostring(where) .. "]: " .. tostring(err))
end

local function Finite(v)
  return type(v) == "number" and v == v and v ~= math.huge and v ~= -math.huge
end

-- Numeric method call; a missing method, an error or a non-number all give 0.
local function Call(obj, name, ...)
  if not obj then return 0 end
  local ok, f = pcall(function() return obj[name] end)   -- tolerates methods absent without BNW
  if not ok or not f then return 0 end
  local ok2, v = pcall(f, obj, ...)
  if ok2 and Finite(v) then return v end
  return 0
end

-- Boolean method call with the same protection.
local function Check(obj, name, ...)
  if not obj then return false end
  local ok, f = pcall(function() return obj[name] end)
  if not ok or not f then return false end
  local ok2, v = pcall(f, obj, ...)
  return ok2 and v and true or false
end

local function Paint(box, c)
  box:SetColor({ x = c[1]/255, y = c[2]/255, z = c[3]/255, w = 1 })
end

local function Place(control, x, y, w, h)
  control:SetOffsetVal(x, y)
  control:SetSizeVal(w, h)
end

local function Num(v)   return string.format("%.1f", Finite(v) and v or 0) end
local function Whole(v) return string.format("%d",   math.floor((Finite(v) and v or 0) + 0.5)) end

local function Sum(list)
  local t = 0
  for _, e in ipairs(list) do
    if Finite(e.value) then t = t + e.value end
  end
  return t
end

---------------------------------------------------------------- HISTORY
-- Stored in the local mod save-data (not synced, so it cannot desync).
-- The save-data is shared by every game, so keys carry a per-game tag; otherwise
-- a new game would pick up the graph of an older one with the same turn numbers.
local saveData
pcall(function() saveData = Modding.OpenSaveData() end)

local gameTag
local function GameTag()
  if gameTag then return gameTag end
  local function try(obj, name)
    local ok, v = pcall(function() return obj[name]() end)
    if ok and Finite(v) then return v end
  end
  local seed = try(PreGame, "GetRandomSeed") or try(PreGame, "GetMapRandomSeed")
            or try(Game, "GetMapRandSeed") or try(Game, "GetRandomSeed") or 0
  local w, h = 0, 0
  pcall(function() w, h = Map.GetGridSize() end)
  gameTag = string.format("%d_%d_%d", seed, tonumber(w) or 0, tonumber(h) or 0)
  return gameTag
end

local function Key(pid, turn, what)
  return "BUDGET_" .. GameTag() .. "_" .. pid .. "_" .. turn .. "_" .. what
end

local function LoadHistory(pid)
  if history[pid] then return history[pid] end
  local h = {}
  if saveData then
    pcall(function()
      local now = Game.GetGameTurn()
      for turn = math.max(0, now - MAX_HISTORY), now do
        local p = saveData.GetValue(Key(pid, turn, "P"))
        local g = saveData.GetValue(Key(pid, turn, "G"))
        local n = saveData.GetValue(Key(pid, turn, "N"))   -- absent in older saves
        if Finite(p) and Finite(g) then
          h[turn] = { prod = p / 100, gold = g / 100, net = Finite(n) and n / 100 or nil }
        end
      end
    end)
  end
  history[pid] = h
  return h
end

local function TotalYields(player)
  local prod, food = 0, 0
  pcall(function()
    for city in player:Cities() do
      prod = prod + city:GetYieldRate(YieldTypes.YIELD_PRODUCTION)
      food = food + city:GetYieldRate(YieldTypes.YIELD_FOOD)
    end
  end)
  return prod, food
end

local lastSaved = {}   -- [pid] = "turn:p:g:n" so unchanged samples are not rewritten

local function Record()
  local ok, err = pcall(function()
    local pid = Game.GetActivePlayer()
    local player = Players[pid]
    if not player or not player:IsAlive() or player:IsObserver() then return end
    local h, turn = LoadHistory(pid), Game.GetGameTurn()
    local prod = TotalYields(player)
    local gold = Call(player, "CalculateGrossGoldTimes100") / 100
    local net  = Call(player, "CalculateGoldRateTimes100") / 100   -- income - expenses
    h[turn] = { prod = prod, gold = gold, net = net }
    for t in pairs(h) do   -- drop old turns, and future turns after a reload
      if t > turn or t < turn - MAX_HISTORY then h[t] = nil end
    end
    if saveData then
      local p, g, n = math.floor(prod * 100), math.floor(gold * 100), math.floor(net * 100)
      local sig = turn .. ":" .. p .. ":" .. g .. ":" .. n
      if lastSaved[pid] ~= sig then
        lastSaved[pid] = sig
        pcall(function()
          saveData.SetValue(Key(pid, turn, "P"), p)
          saveData.SetValue(Key(pid, turn, "G"), g)
          saveData.SetValue(Key(pid, turn, "N"), n)
        end)
        -- best effort: stop the save-data growing for ever
        local old = turn - MAX_HISTORY - 1
        if old >= 0 then
          pcall(function()
            saveData.SetValue(Key(pid, old, "P"), nil)
            saveData.SetValue(Key(pid, old, "G"), nil)
            saveData.SetValue(Key(pid, old, "N"), nil)
          end)
        end
      end
    end
  end)
  if not ok then Log("Record", err) end
end

-- % change between the latest sample and the one about 'span' turns earlier
local function Trend(h, field, span)
  local now = Game.GetGameTurn()
  local latest = h[now]
  if not latest or not Finite(latest[field]) then return nil end
  for t = math.max(0, now - span), now - 1 do
    local e = h[t]
    if e and Finite(e[field]) and e[field] > 0 then
      return (latest[field] - e[field]) / e[field] * 100
    end
  end
  return nil
end

---------------------------------------------------------------- DATA
-- Uses the live unit stats (not the database defaults) so civilians are never counted.
local function IsMilitary(unit, info)
  if unit.IsCombatUnit and unit:IsCombatUnit() then return true end
  if unit.GetBaseRangedCombatStrength and unit:GetBaseRangedCombatStrength() > 0 then return true end
  return info ~= nil and (info.NukeDamageLevel or -1) > 0
end

local function MilitaryByDomain(player, unitCost)
  local land, sea, air, total = 0, 0, 0, 0
  pcall(function()
    for unit in player:Units() do
      total = total + 1
      local info = GameInfo.Units[unit:GetUnitType()]
      if IsMilitary(unit, info) then
        local d = unit:GetDomainType()
        if d == DomainTypes.DOMAIN_SEA then sea = sea + 1
        elseif d == DomainTypes.DOMAIN_AIR then air = air + 1
        else land = land + 1 end
      end
    end
  end)
  -- The game exposes only a TOTAL unit cost, so split it by unit count.
  local per = total > 0 and unitCost / total or 0
  return { { name = "Land", value = land * per }, { name = "Sea", value = sea * per },
           { name = "Air", value = air * per } }, land + sea + air
end

local specialistIDs
local function SpecialistIDs()   -- the database is walked once, not once per city
  if not specialistIDs then
    specialistIDs = {}
    pcall(function()
      for info in GameInfo.Specialists() do table.insert(specialistIDs, info.ID) end
    end)
  end
  return specialistIDs
end

local function Gather(player)
  local d = {}
  local gross = Call(player, "CalculateGrossGoldTimes100") / 100
  local net   = Call(player, "CalculateGoldRateTimes100") / 100
  local cities = Call(player, "GetGoldFromCitiesTimes100") / 100
  local citiesNoTrade = cities
  if player.GetGoldFromCitiesMinusTradeRoutesTimes100 then
    citiesNoTrade = Call(player, "GetGoldFromCitiesMinusTradeRoutesTimes100") / 100
  end
  local diplo = Call(player, "GetGoldPerTurnFromDiplomacy")

  local income = {
    { name = "Cities",       value = citiesNoTrade },
    { name = "Trade routes", value = math.max(0, cities - citiesNoTrade) },
    { name = "Connections",  value = Call(player, "GetCityConnectionGoldTimes100") / 100 },
    { name = "Diplomacy",    value = math.max(0, diplo) },
    { name = "Religion",     value = Call(player, "GetGoldPerTurnFromReligion") },
  }
  local other = gross - Sum(income)
  if other > 0.05 then table.insert(income, { name = "Other", value = other }) end
  d.income = income
  d.totalIncome = Sum(income)

  local unitCost = Call(player, "CalculateUnitCost")
  local unitSupply = Call(player, "CalculateUnitSupply")
  local expense = {
    { name = "Units",        value = unitCost },
    { name = "Unit supply",  value = unitSupply },
    { name = "Buildings",    value = Call(player, "GetBuildingGoldMaintenance") },
    { name = "Improvements", value = Call(player, "GetImprovementGoldMaintenance") },
    { name = "Diplomacy",    value = math.max(0, -diplo) },
  }
  local rest = (d.totalIncome - net) - Sum(expense)
  if rest > 0.05 then table.insert(expense, { name = "Inflation/other", value = rest }) end
  d.expense = expense
  d.totalExpense = Sum(expense)
  d.net = net   -- the game's own figure; the breakdown can differ slightly

  d.military, d.militaryCount = MilitaryByDomain(player, unitCost + unitSupply)
  d.totalMilitary = Sum(d.military)

  d.production, d.food = TotalYields(player)
  d.specialists, d.citizens = 0, 0
  pcall(function()
    local ids = SpecialistIDs()
    for city in player:Cities() do
      d.citizens = d.citizens + city:GetPopulation()
      for _, id in ipairs(ids) do
        d.specialists = d.specialists + city:GetSpecialistCount(id)
      end
    end
  end)
  d.realPop = Call(player, "GetRealPopulation")   -- game's own Demographics formula
  d.buildings = Call(player, "GetBuildingGoldMaintenance")
  d.treasury = Call(player, "GetGold")
  return d
end

local function EmptyData()
  return { income = {}, expense = {}, military = {}, militaryCount = 0, totalIncome = 0,
           totalExpense = 0, totalMilitary = 0, net = 0, production = 0, food = 0,
           specialists = 0, citizens = 0, realPop = 0, buildings = 0, treasury = 0 }
end

---------------------------------------------------------------- SUMMARY
-- Uses only information the player can already see (met civs, public stances).
local function TradeRisk(player)
  local total, risky, gold = 0, 0, 0
  pcall(function()
    if not player.GetTradeRoutes then return end
    local pid, myTeamID = player:GetID(), player:GetTeam()
    local myTeam = Teams[myTeamID]

    -- Living teams I have met, collected once (not once per route).
    local metTeams, seen = {}, {}
    for i = 0, (GameDefines.MAX_CIV_PLAYERS or 62) - 1 do
      local third = Players[i]
      if third and third:IsAlive() then
        local t = third:GetTeam()
        if t ~= myTeamID and not seen[t] and myTeam:IsHasMet(t) then
          seen[t] = true
          table.insert(metTeams, t)
        end
      end
    end
    local atWarWithMe = {}
    for _, t in ipairs(metTeams) do atWarWithMe[t] = myTeam:IsAtWar(t) end

    local partnerDanger = {}   -- [otherTeam] = bool, computed once per partner team
    local function WarNear(otherTeam)
      local cached = partnerDanger[otherTeam]
      if cached ~= nil then return cached end
      local danger = false
      local ot = Teams[otherTeam]
      for _, t in ipairs(metTeams) do
        if t ~= otherTeam and (atWarWithMe[t] or (ot and ot:IsAtWar(t))) then
          danger = true
          break
        end
      end
      partnerDanger[otherTeam] = danger
      return danger
    end

    local routes = player:GetTradeRoutes()
    if type(routes) ~= "table" then return end
    for _, route in ipairs(routes) do
      local toID = route.ToID
      local other = toID and Players[toID]
      if other and toID ~= pid then
        total = total + 1
        local danger = false
        if not other:IsMinorCiv() then
          danger = Check(other, "IsDenouncedPlayer", pid) or Check(player, "IsDenouncedPlayer", toID)
        end
        if not danger then danger = WarNear(other:GetTeam()) end
        if danger then
          risky = risky + 1
          gold = gold + (tonumber(route.FromGPT) or 0) / 100
        end
      end
    end
  end)
  return total, risky, gold
end

local function Summary(player, d)
  local h = LoadHistory(player:GetID())
  local g = Trend(h, "gold", TREND_TURNS)
  local p = Trend(h, "prod", TREND_TURNS)
  local lines = {}
  local runway = d.net < 0 and math.floor(d.treasury / -d.net) or nil

  if Check(player, "IsAnarchy") then
    table.insert(lines, "[COLOR_NEGATIVE_TEXT]ANARCHY:[ENDCOLOR] output is disrupted; trends are not meaningful.")
  elseif runway and (runway <= 10 or (g and g < -10 and p and p < -10)) then
    table.insert(lines, "[COLOR_NEGATIVE_TEXT]DEPRESSION RISK:[ENDCOLOR] losing " .. Num(-d.net) ..
      " gold per turn; treasury lasts about " .. runway .. " turns.")
  elseif d.net < 0 or (g and g < -5) or (p and p < -5) then
    table.insert(lines, "[COLOR_WARNING_TEXT]SLOWDOWN:[ENDCOLOR] spending or falling output needs attention.")
  elseif g and p and g > 5 and p > 5 then
    table.insert(lines, "[COLOR_POSITIVE_TEXT]BOOM:[ENDCOLOR] growth is good in both gold and production.")
  else
    table.insert(lines, "[COLOR_POSITIVE_TEXT]STABLE:[ENDCOLOR] the budget is not in deficit.")
  end

  if g and p then
    table.insert(lines, string.format("Last %d turns (or since tracking began): gold income %+.1f%%, production %+.1f%%.",
      TREND_TURNS, g, p))
  else
    table.insert(lines, "Growth trend appears after more turns have been recorded.")
  end

  local total, risky, gold = TradeRisk(player)
  if risky > 0 then
    table.insert(lines, string.format("[COLOR_WARNING_TEXT]Trade at risk:[ENDCOLOR] %d of %d foreign routes (%s gold) face war or hostility.",
      risky, total, Num(gold)))
  elseif total > 0 then
    table.insert(lines, "Foreign trade: no visible war threat to your " .. total .. " routes.")
  else
    table.insert(lines, "No active foreign trade routes.")
  end
  if Check(player, "IsEmpireUnhappy") then
    table.insert(lines, "[COLOR_NEGATIVE_TEXT]Unhappiness is holding back the economy.[ENDCOLOR]")
  end
  return table.concat(lines, "[NEWLINE]")
end

---------------------------------------------------------------- DRAWING
local function Strip(x, y, w, color)
  local s = stripIM:GetInstance()
  Place(s.Box, x, y, w, STRIP)
  Paint(s.Box, color)
end

-- Pie built from horizontal strips; slices run clockwise from 12 o'clock.
local EMPTY_COLOR = { 70, 70, 70 }   -- one shared table: strips are merged by identity

-- The pie shape never changes, so the angle of every cell is computed once
-- (the old code ran atan2 about 20,000 times on every refresh).
local pieRows
local function BuildPieGeometry()
  pieRows = {}
  local r = PIE_SIZE / 2
  for row = 0, PIE_SIZE - STRIP, STRIP do
    local dy = row + STRIP / 2 - r
    local half = math.floor(math.sqrt(math.max(0, r * r - dy * dy)) + 0.5)
    local angles = {}
    for i = 1, 2 * half do
      local dx = i - 1 - half
      angles[i] = (math.atan2(dx + 0.5, -dy) / (2 * math.pi)) % 1
    end
    table.insert(pieRows, { row = row, half = half, angles = angles })
  end
end

local function DrawPie(left, top, data, colorOffset)
  if not pieRows then BuildPieGeometry() end
  local total = Sum(data)
  local bounds, acc = {}, 0
  for i, e in ipairs(data) do
    if total > 0 and Finite(e.value) and e.value > 0 then
      acc = acc + e.value / total
      table.insert(bounds, { upto = acc, color = COLORS[(i - 1 + colorOffset) % #COLORS + 1] })
    end
  end
  local r = PIE_SIZE / 2
  local function ColorAt(a)
    if #bounds == 0 then return EMPTY_COLOR end
    for _, b in ipairs(bounds) do
      if a <= b.upto then return b.color end
    end
    return bounds[#bounds].color
  end
  for _, g in ipairs(pieRows) do
    local half, angles, y = g.half, g.angles, top + g.row
    local start, current = -half, nil
    for i = 1, 2 * half do
      local dx = i - 1 - half
      local c = ColorAt(angles[i])
      if current and c ~= current then
        Strip(left + r + start, y, dx - start, current)
        start = dx
      end
      current = c
    end
    if current then Strip(left + r + start, y, half - start, current) end
  end
end

local function DrawLegend(left, top, data, colorOffset)
  local total = Sum(data)
  for i, e in ipairs(data) do
    local item = legendIM:GetInstance()
    item.Root:SetOffsetVal(left, top + (i - 1) * 15)
    Paint(item.Swatch, COLORS[(i - 1 + colorOffset) % #COLORS + 1])
    local pct = total > 0 and e.value / total * 100 or 0
    item.Text:SetText(string.format("%s: %s (%.0f%%)", e.name, Whole(e.value), pct))
  end
end

local function DrawGraph(pid)
  barIM:ResetInstances()
  local h = LoadHistory(pid)
  local span, now = TURN_OPTIONS[windowIndex], Game.GetGameTurn()
  local first = now - span + 1
  local points, peak = {}, 5
  for turn = first, now do
    local cur = h[turn]
    if cur and Finite(cur.net) then
      table.insert(points, { slot = turn - first, net = cur.net })
      peak = math.max(peak, math.ceil(math.abs(cur.net)))
    end
  end
  local mid = GRAPH_H / 2
  local function Bar(x, y, w, ht, color)
    local b = barIM:GetInstance()
    Place(b.Box, x, y, w, ht)
    Paint(b.Box, color)
  end
  Bar(0, mid, GRAPH_W, 1, { 200, 200, 200 })
  local slotW = GRAPH_W / span
  for _, pt in ipairs(points) do
    local ht = math.floor(math.abs(pt.net) / peak * (mid - 2) + 0.5)
    if ht > 0 then
      local x0 = math.floor(pt.slot * slotW + 0.5)
      local x1 = math.floor((pt.slot + 1) * slotW + 0.5)   -- next slot's edge: no gaps
      Bar(x0, pt.net >= 0 and mid - ht or mid + 1, math.max(1, x1 - x0), ht,
          pt.net >= 0 and COLORS[3] or COLORS[4])
    end
  end
  Controls.GraphTitle:SetText(string.format(
    "Net gold per turn, last %d turns (scale +/-%d)   Green: gain   Red: loss%s",
    span, peak, #points == 0 and "   - collecting data -" or ""))
  Controls.AxisStart:SetText("Turn " .. math.max(0, first))
  Controls.AxisEnd:SetText("Turn " .. now)
  Controls.WindowButton:SetText("Window: " .. span .. " turns")
end

local function DrawStats(d)
  statIM:ResetInstances()
  local millions = d.realPop / 1000000
  local function Per(v, n) return n > 0 and string.format("%.2f", v / n) or "-" end
  local function PerWhole(v, n) return n > 0 and Whole(v / n) or "-" end
  local milPct = 0
  if d.militaryCount > 0 and d.totalExpense > 0 then
    milPct = d.totalMilitary / d.totalExpense * 100
  end
  local rows = {
    { { "[ICON_GOLD] Per Capita Income", PerWhole(d.totalIncome, millions) },
      { "[ICON_PRODUCTION] Per Capita Production", PerWhole(d.production, millions) },
      { "[ICON_WAR] Military Expense Share", string.format("%.0f%% (est.)", milPct) },
      { "[ICON_WONDER] Building Upkeep", Whole(d.buildings) .. " [ICON_GOLD]" },
      { "Specialists (no gold upkeep)", Whole(d.specialists) .. ", eat " ..
          Whole(d.specialists * FOOD_PER_POP) .. " [ICON_FOOD]" } },
    { { "Food harvested per turn", Whole(d.food) .. " [ICON_FOOD]" },
      { "Production per turn", Whole(d.production) .. " [ICON_PRODUCTION]" },
      { "Population", string.format("%.2f million", millions) },
      { "Gold income per citizen", Per(d.totalIncome, d.citizens) },
      { "Treasury / net per turn", Whole(d.treasury) .. " / " .. string.format("%+.1f", d.net) } },
  }
  for r, row in ipairs(rows) do
    for c, s in ipairs(row) do
      local tile = statIM:GetInstance()
      tile.Root:SetOffsetVal((c - 1) * 173, (r - 1) * 52)
      tile.Name:SetText(s[1])
      tile.Value:SetText(s[2])
    end
  end
end

-- Each section is isolated: if one fails the others still draw and the popup still opens.
local function Section(name, fn, ...)
  local ok, err = pcall(fn, ...)
  if not ok then Log(name, err) end
  return ok
end

local function Refresh()
  local pid = Game.GetActivePlayer()
  local player = Players[pid]
  if not player or not player:IsAlive() or player:IsObserver() then return end
  Record()

  local ok, d = pcall(Gather, player)
  if not ok or type(d) ~= "table" then
    Log("Gather", d)
    d = EmptyData()
  end

  Section("Summary", function() Controls.SummaryText:SetText(Summary(player, d)) end)

  Section("Charts", function()
    stripIM:ResetInstances()
    legendIM:ResetInstances()
    local charts = { { d.income, 0 }, { d.expense, 0 }, { d.military, 1 } }
    for i, chart in ipairs(charts) do
      local left = (i - 1) * 295
      DrawPie(left + 75, 0, chart[1], chart[2])
      DrawLegend(left + 40, PIE_SIZE + 24, chart[1], chart[2])
    end
    Controls.IncomeTotal:SetText("Total income: " .. Whole(d.totalIncome) .. " [ICON_GOLD]")
    Controls.ExpenseTotal:SetText("Total expense: " .. Whole(d.totalExpense) .. " [ICON_GOLD]")
    Controls.MilitaryTotal:SetText("Total military: " .. Whole(d.totalMilitary) .. " [ICON_GOLD]")
  end)

  Section("Graph", DrawGraph, pid)
  Section("Stats", DrawStats, d)
end

---------------------------------------------------------------- UI EVENTS
-- Fade + slide animation. The per-frame update is only registered while animating.
local isOpen   = false   -- logical state (true while open or opening)
local progress = 0       -- fade: 0 = fully hidden, 1 = fully shown
local slide    = 0       -- slide: 0 = fully offset, 1 = in place

local function Ease(p) return 1 - (1 - p) * (1 - p) end   -- ease-out

local function ApplyProgress()
  Controls.Popup:SetAlpha(Ease(progress))
  Controls.Popup:SetOffsetVal(0, math.floor((1 - Ease(slide)) * SLIDE_DISTANCE + 0.5))
end

local function OnUpdate(dt)
  dt = math.min(tonumber(dt) or 0.05, 0.05)          -- a heavy Refresh must not skip the animation
  if isOpen then
    progress = math.min(1, progress + dt / math.max(FADE_IN_TIME, 0.001))
    slide    = math.min(1, slide    + dt / math.max(SLIDE_IN_TIME, 0.001))
  else
    progress = math.max(0, progress - dt / math.max(FADE_OUT_TIME, 0.001))
    slide    = math.max(0, slide    - dt / math.max(SLIDE_OUT_TIME, 0.001))
  end
  ApplyProgress()
  local done = isOpen and (progress >= 1 and slide >= 1) or (not isOpen and progress <= 0 and slide <= 0)
  if done then
    ContextPtr:ClearUpdate()
    if not isOpen then Controls.Popup:SetHide(true) end
  end
end

local function Close()
  if not isOpen then return end
  isOpen = false
  ContextPtr:SetUpdate(OnUpdate)
end

local function CloseInstant()
  isOpen, progress, slide = false, 0, 0
  ContextPtr:ClearUpdate()
  ApplyProgress()
  Controls.Popup:SetHide(true)
end

local function Open()
  local player = Players[Game.GetActivePlayer()]
  if not player or not player:IsAlive() or player:IsObserver() then return end
  isOpen = true
  Controls.Popup:SetHide(false)
  if FADE_IN_TIME <= 0 and SLIDE_IN_TIME <= 0 then progress, slide = 1, 1 end
  -- Refresh can no longer stop the animation from starting (the popup would stay invisible).
  Section("Refresh", Refresh)
  ContextPtr:SetUpdate(OnUpdate)
end

local function Toggle()
  if isOpen then Close() else Open() end
end

if Controls.CloseButton then
  Controls.CloseButton:RegisterCallback(Mouse.eLClick, Close)
end
if Controls.WindowButton then
  Controls.WindowButton:RegisterCallback(Mouse.eLClick, function()
    windowIndex = windowIndex % #TURN_OPTIONS + 1
    Section("Graph", DrawGraph, Game.GetActivePlayer())
  end)
end

local VK_XBUTTON1, VK_XBUTTON2 = 0x05, 0x06   -- mouse side buttons, if delivered as keys

ContextPtr:SetInputHandler(function(uiMsg, wParam)
  if not isOpen then return false end
  if uiMsg == KeyEvents.KeyDown then
    if wParam == Keys.VK_ESCAPE then Close() return true end
    if CLOSE_ON_SIDE_BUTTON and (wParam == VK_XBUTTON1 or wParam == VK_XBUTTON2) then Close() return true end
  end
  if CLOSE_ON_RIGHT_CLICK and MouseEvents then
    -- swallow the press too so the right click never orders a selected unit
    if uiMsg == MouseEvents.RButtonDown then return true end
    if uiMsg == MouseEvents.RButtonUp then Close() return true end
  end
  if CLOSE_ON_SIDE_BUTTON and MouseEvents then
    local down, up = MouseEvents.XButtonDown, MouseEvents.XButtonUp
    if (down and uiMsg == down) or (up and uiMsg == up) then
      if uiMsg == up then Close() end
      return true
    end
  end
  return false
end)

-- Also catch right click directly on the panel, in case the box swallows it before the context sees it
if CLOSE_ON_RIGHT_CLICK then
  pcall(function() Controls.Panel:RegisterCallback(Mouse.eRClick, Close) end)
end

-- Entry in the top-right "Additional Information" drop-down
pcall(function()
  LuaEvents.AdditionalInformationDropdownGatherEntries.Add(function(entries)
    table.insert(entries, { text = "Budget Overview", art = "DC45_EconomicOverview.dds", call = Open })
  end)
  LuaEvents.RequestRefreshAdditionalInformationDropdownEntries()
end)

-- One cheap snapshot per turn; heavy work happens only while the popup is open.
Events.ActivePlayerTurnStart.Add(function()
  if isOpen then Section("Refresh", Refresh) else Record() end
end)
Events.GameplaySetActivePlayer.Add(function()   -- hotseat: never show another player's budget
  Section("CloseInstant", CloseInstant)
end)
Record()
Controls.Popup:SetHide(true)
ApplyProgress()   -- start fully transparent