-- BudgetOverview.lua : read-only economy dashboard for Civ V (BNW)
-- Never changes game state and sends no network messages.
include("InstanceManager")

---------------------------------------------------------------- CONFIG
local TURN_OPTIONS    = { 10, 20, 50, 100 }  -- graph window choices
local defaultWindow   = 4                    -- index into TURN_OPTIONS (4 = 100 turns); the window button was removed, so this is now fixed
local MAX_HISTORY     = 100
local PIE_SIZE        = 160                  -- pixels; legend sits to the right of each pie
local PANEL_W         = 1000                 -- window width (the XML uses the same number)
local CHART_X         = 60                   -- LEFT MARGIN of the pie charts (the three columns re-space themselves)
local CHART_RIGHT     = 0                    -- right margin of the last legend
local COLUMN_W        = math.floor((PANEL_W - CHART_X - CHART_RIGHT) / 3)   -- one pie + legend column
local SUMMARY_GAP     = 28                   -- space between the text under the title and the pie headings
local LEGEND_GAP      = 6                    -- pixels between pie and legend
local LEGEND_ROW      = 15                   -- legend row height
-- Text block under the title (set any of these to false to hide that part)
local SHOW_SUMMARY     = true    -- master switch; false hides the whole block and the window shrinks
local SHOW_STATUS      = true    -- BOOM / STABLE / SLOWDOWN / DEPRESSION RISK / ANARCHY headline
local SHOW_TREND       = false    -- "Last 10 turns: gold income ..., production ..."
local SHOW_TRADE       = false    -- foreign trade route status
local SHOW_UNHAPPINESS = false    -- unhappiness warning (only ever appears when relevant)
local SHOW_OVERVIEW    = true    -- the dynamic overview paragraph (no heading)
local STRIP           = 2                    -- pie row height; 3 = fewer controls
local GRAPH_W, GRAPH_H = 940, 180   -- taller graph = finer detail (XML must match)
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

local MILITARY_COLORS = { {90,190,100}, {70,150,230}, {220,90,80} }   -- Land, Sea, Air

local stripIM  = InstanceManager:new("StripInstance",  "Root",  Controls.ChartStack)
local legendIM = InstanceManager:new("LegendInstance", "Root",  Controls.ChartStack)
local barIM    = InstanceManager:new("BarInstance",    "Box",   Controls.GraphArea)
local hoverIM  = InstanceManager:new("HoverInstance",  "Root",  Controls.HoverArea)
local statIM   = InstanceManager:new("StatInstance",   "Root",  Controls.StatArea)

local windowIndex = defaultWindow
local history = {}   -- [playerID] = { [turn] = {prod=, gold=, net=, expense=} }

---------------------------------------------------------------- HELPERS
local function Call(obj, name, ...)
  local f = obj[name]          -- tolerates methods absent without BNW
  if f then return f(obj, ...) end
  return 0
end

local function Paint(box, c)
  box:SetColor({ x = c[1]/255, y = c[2]/255, z = c[3]/255, w = 1 })
end

local function Place(control, x, y, w, h)
  control:SetOffsetVal(x, y)
  control:SetSizeVal(w, h)
end

local function Num(v) return string.format("%.1f", v) end
local function Whole(v) return string.format("%d", math.floor(v + 0.5)) end

local function Sum(list)
  local t = 0
  for _, e in ipairs(list) do t = t + e.value end
  return t
end

-- Runs an entry point so a bad value is logged to Lua.log instead of breaking the UI.
local function Safe(label, fn, ...)
  local ok, err = pcall(fn, ...)
  if not ok then print("BudgetOverview " .. label .. " failed: " .. tostring(err)) end
  return ok
end

-- The local player, or nil when there is no budget to show (observer, dead, not ready).
local function ActivePlayer()
  local pid = Game.GetActivePlayer()
  local player = Players[pid]
  if not player or not player:IsAlive() then return nil end
  if player.IsObserver and player:IsObserver() then return nil end
  return player, pid
end

local specialistIDs          -- the database never changes mid-game, so read it once
local function SpecialistIDs()
  if not specialistIDs then
    local ids = {}
    for info in GameInfo.Specialists() do table.insert(ids, info.ID) end
    specialistIDs = ids
  end
  return specialistIDs
end

---------------------------------------------------------------- HISTORY
-- Stored in the local mod save-data (not synced, so it cannot desync).
local saveData
pcall(function() saveData = Modding.OpenSaveData() end)

local function Key(pid, turn, what) return "BUDGET_" .. pid .. "_" .. turn .. "_" .. what end

local function LoadHistory(pid)
  if history[pid] then return history[pid] end
  local h = {}
  if saveData then
    pcall(function()
      local now = Game.GetGameTurn()
      for turn = math.max(0, now - MAX_HISTORY), now do
        local p = tonumber(saveData.GetValue(Key(pid, turn, "P")))
        local g = tonumber(saveData.GetValue(Key(pid, turn, "G")))
        local n = tonumber(saveData.GetValue(Key(pid, turn, "N")))   -- absent in older saves
        local e = tonumber(saveData.GetValue(Key(pid, turn, "E")))   -- absent in older saves
        if p and g then
          local net = n and n / 100 or nil
          -- older saves have no expense record: derive it as gross income - net
          local expense = e and e / 100 or (net and math.max(0, g / 100 - net) or nil)
          h[turn] = { prod = p / 100, gold = g / 100, net = net, expense = expense }
        end
      end
    end)
  end
  history[pid] = h
  return h
end

local function TotalYields(player)
  local prod, food = 0, 0
  for city in player:Cities() do
    prod = prod + city:GetYieldRate(YieldTypes.YIELD_PRODUCTION)
    food = food + city:GetYieldRate(YieldTypes.YIELD_FOOD)
  end
  return prod, food
end

local function Record()
  local player, pid = ActivePlayer()
  if not player then return end
  local h, turn = LoadHistory(pid), Game.GetGameTurn()
  local prod = TotalYields(player)
  local gold = Call(player, "CalculateGrossGold")
  local net = Call(player, "CalculateGoldRateTimes100") / 100   -- income - expenses
  local gross = Call(player, "CalculateGrossGoldTimes100") / 100
  local expense = math.max(0, gross - net)                      -- total expenses
  h[turn] = { prod = prod, gold = gold, net = net, expense = expense }
  h[turn - MAX_HISTORY - 1] = nil
  for t in pairs(h) do if t > turn then h[t] = nil end end  -- after a reload
  if saveData then
    pcall(function()
      saveData.SetValue(Key(pid, turn, "P"), math.floor(prod * 100))
      saveData.SetValue(Key(pid, turn, "G"), math.floor(gold * 100))
      saveData.SetValue(Key(pid, turn, "N"), math.floor(net * 100))
      saveData.SetValue(Key(pid, turn, "E"), math.floor(expense * 100))
    end)
  end
end

-- % change between the latest sample and the one about 'span' turns earlier
local function Trend(h, field, span)
  local now = Game.GetGameTurn()
  local latest = h[now]
  if not latest then return nil end
  for t = math.max(0, now - span), now - 1 do
    if h[t] and h[t][field] > 0 then
      return (latest[field] - h[t][field]) / h[t][field] * 100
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
  -- The game exposes only a TOTAL unit cost, so split it by unit count.
  local per = total > 0 and unitCost / total or 0
  return { { name = "Land", value = land * per }, { name = "Sea", value = sea * per },
           { name = "Air", value = air * per } }, land + sea + air
end

local function Gather(player)
  local d = {}
  local gross = Call(player, "CalculateGrossGoldTimes100") / 100
  local net   = Call(player, "CalculateGoldRateTimes100") / 100
  local cities = Call(player, "GetGoldFromCitiesTimes100") / 100
  local citiesNoTrade = cities
  if player.GetGoldFromCitiesMinusTradeRoutesTimes100 then
    citiesNoTrade = player:GetGoldFromCitiesMinusTradeRoutesTimes100() / 100
  end
  local diplo = Call(player, "GetGoldPerTurnFromDiplomacy")

  local income = {
    { name = "Cities:",       value = citiesNoTrade },
    { name = "Trade routes", value = math.max(0, cities - citiesNoTrade) },
    { name = "Connections",  value = Call(player, "GetCityConnectionGoldTimes100") / 100 },
    { name = "Diplomacy",    value = math.max(0, diplo) },
    { name = "Religion",     value = Call(player, "GetGoldPerTurnFromReligion") },
  }
  local other = gross - Sum(income)
  if other > 0.05 then table.insert(income, { name = "Other", value = other }) end
  d.income = income
  d.totalIncome = Sum(income)

  -- Unit supply is no longer shown as its own row; it is folded into "Units"
  -- so the expense total stays correct.
  local unitCost = Call(player, "CalculateUnitCost") + Call(player, "CalculateUnitSupply")
  local expense = {
    { name = "Units",        value = unitCost },
    { name = "Buildings",    value = Call(player, "GetBuildingGoldMaintenance") },
    { name = "Improvements", value = Call(player, "GetImprovementGoldMaintenance") },
    { name = "Diplomacy",    value = math.max(0, -diplo) },
  }
  local rest = (d.totalIncome - net) - Sum(expense)
  if rest > 0.05 then table.insert(expense, { name = "Inflation/other", value = rest }) end
  d.expense = expense
  d.totalExpense = Sum(expense)
  d.net = d.totalIncome - d.totalExpense

  d.military, d.militaryCount = MilitaryByDomain(player, unitCost)
  d.totalMilitary = Sum(d.military)

  d.production, d.food = TotalYields(player)
  d.specialists, d.citizens = 0, 0
  for city in player:Cities() do
    d.citizens = d.citizens + city:GetPopulation()
    for _, id in ipairs(SpecialistIDs()) do
      d.specialists = d.specialists + city:GetSpecialistCount(id)
    end
  end
  d.realPop = Call(player, "GetRealPopulation")   -- game's own Demographics formula
  d.buildings = Call(player, "GetBuildingGoldMaintenance")
  d.treasury = player:GetGold()
  return d
end

---------------------------------------------------------------- SUMMARY
-- Uses only information the player can already see (met civs, public stances).
local function TradeRisk(player)
  local myTeam = Teams[player:GetTeam()]
  local total, risky, gold = 0, 0, 0
  if not player.GetTradeRoutes then return 0, 0, 0 end
  for _, route in ipairs(player:GetTradeRoutes()) do
    if route.ToID and Players[route.ToID] and route.ToID ~= player:GetID() then
      total = total + 1
      local other = Players[route.ToID]
      local otherTeam = other:GetTeam()
      local danger = false
      if not other:IsMinorCiv() then
        danger = other:IsDenouncedPlayer(player:GetID()) or player:IsDenouncedPlayer(route.ToID)
      end
      for i = 0, GameDefines.MAX_CIV_PLAYERS - 1 do
        local third = Players[i]
        if third and third:IsAlive() then
          local t = third:GetTeam()
          if t ~= otherTeam and t ~= player:GetTeam() and myTeam:IsHasMet(t)
             and (Teams[otherTeam]:IsAtWar(t) or myTeam:IsAtWar(t)) then
            danger = true
            break
          end
        end
      end
      if danger then
        risky = risky + 1
        gold = gold + (route.FromGPT or 0) / 100
      end
    end
  end
  return total, risky, gold
end

-- Name (lower case) and % share of the biggest entry in a pie list.
local function Largest(list)
  local best
  for _, e in ipairs(list) do
    if e.value > 0 and (not best or e.value > best.value) then best = e end
  end
  local total = Sum(list)
  if best and total > 0 then return best.name:lower(), best.value / total * 100 end
  return nil
end

-- Short plain-language read of the whole economy, built from the numbers above:
--   1) overall position  2) where income comes from / where it goes  3) one notable point
local function Narrative(d, g, p, riskyGold)
  local income, spend = d.totalIncome, d.totalExpense
  local parts = {}

  -- 1) overall position
  if income <= 0 and spend <= 0 then
    table.insert(parts, "The economy has not started to produce gold yet.")
  elseif d.net < 0 then
    if d.treasury > 0 then
      table.insert(parts, string.format(
        "Spending exceeds income by %s gold a turn, and the %s gold treasury covers about %d turns.",
        Num(-d.net), Whole(d.treasury), math.floor(d.treasury / -d.net)))
    else
      table.insert(parts, string.format(
        "Spending exceeds income by %s gold a turn and the treasury is empty.", Num(-d.net)))
    end
  else
    local ratio = income > 0 and spend / income * 100 or 100
    local verdict = ratio >= 90 and "leaves almost no margin"
                 or ratio >= 60 and "is sustainable"
                 or "is very comfortable"
    table.insert(parts, string.format("Spending uses %.0f%% of income, which %s (%+.1f gold a turn).",
      ratio, verdict, d.net))
  end

  -- 2) structure of income and spending
  local inName, inPct = Largest(d.income)
  local exName, exPct = Largest(d.expense)
  if inName then
    local lead = inPct >= 80 and "Income relies almost entirely on %s (%.0f%%)"
              or inPct >= 50 and "Income leans on %s (%.0f%%)"
              or "Income is well spread, led by %s (%.0f%%)"
    local s = string.format(lead, inName, inPct)
    if exName then
      s = s .. string.format(", and the largest cost is %s (%.0f%%).", exName, exPct)
    else
      s = s .. "."
    end
    table.insert(parts, s)
  end

  -- 3) the single most relevant observation
  local milPct = (d.militaryCount > 0 and spend > 0) and d.totalMilitary / spend * 100 or 0
  local note
  if riskyGold > 0 and income > 0 and riskyGold / income >= 0.15 then
    note = string.format("War could cut about %.0f%% of income through exposed trade routes.",
      riskyGold / income * 100)
  elseif milPct >= 40 then
    note = string.format("Military upkeep is about %.0f%% of spending; disbanding obsolete units would free gold.", milPct)
  elseif g and p and g > 5 and p < -5 then
    note = "Gold is growing while production falls; check for lost tiles or idle cities."
  elseif g and p and p > 5 and g < -5 then
    note = "Production is rising but gold income is slipping; more markets or trade would help."
  elseif d.net >= 0 and d.treasury >= 200 and d.treasury >= spend * 20 then
    note = string.format("The %s gold treasury is sitting idle; spending it on buildings or units could speed growth.",
      Whole(d.treasury))
  end
  if note then table.insert(parts, note) end

  return table.concat(parts, " ")
end

-- Returns two strings: the one-word status (shown centred under the title) and the text block.
local function Summary(player, d)
  if not SHOW_SUMMARY then return "", "" end
  local h = LoadHistory(player:GetID())
  local g = Trend(h, "gold", TREND_TURNS)
  local p = Trend(h, "prod", TREND_TURNS)
  local total, risky, gold = TradeRisk(player)
  local status, lines = "", {}

  if SHOW_STATUS then
    local runway = d.net < 0 and math.floor(d.treasury / -d.net) or nil
    if player:IsAnarchy() then
      status = "[COLOR_NEGATIVE_TEXT]ANARCHY[ENDCOLOR]"
    elseif runway and (runway <= 10 or (g and g < -10 and p and p < -10)) then
      status = "[COLOR_NEGATIVE_TEXT]DEPRESSION RISK[ENDCOLOR]"
    elseif d.net < 0 or (g and g < -5) or (p and p < -5) then
      status = "[COLOR_WARNING_TEXT]SLOWDOWN[ENDCOLOR]"
    elseif g and p and g > 5 and p > 5 then
      status = "[COLOR_POSITIVE_TEXT]BOOM[ENDCOLOR]"
    else
      status = "[COLOR_POSITIVE_TEXT]STABLE[ENDCOLOR]"
    end
  end

  if SHOW_TREND then
    if g and p then
      table.insert(lines, string.format("Last %d turns (or since tracking began): gold income %+.1f%%, production %+.1f%%.",
        TREND_TURNS, g, p))
    else
      table.insert(lines, "Growth trend appears after more turns have been recorded.")
    end
  end

  if SHOW_TRADE then
    if risky > 0 then
      table.insert(lines, string.format("[COLOR_WARNING_TEXT]Trade at risk:[ENDCOLOR] %d of %d foreign routes (%s gold) face war or hostility.",
        risky, total, Num(gold)))
    elseif total > 0 then
      table.insert(lines, "Foreign trade: no visible war threat to your " .. total .. " routes.")
    else
      table.insert(lines, "No active foreign trade routes.")
    end
  end

  if SHOW_UNHAPPINESS and player:IsEmpireUnhappy() then
    table.insert(lines, "[COLOR_NEGATIVE_TEXT]Unhappiness is holding back the economy.[ENDCOLOR]")
  end

  if SHOW_OVERVIEW then
    table.insert(lines, Narrative(d, g, p, gold))
  end
  return status, table.concat(lines, "[NEWLINE]")
end

---------------------------------------------------------------- DRAWING
local function Strip(x, y, w, color, tip)
  local s = stripIM:GetInstance()
  Place(s.Root, x, y, w, STRIP)     -- the (invisible) button carries the hover tooltip
  Place(s.Box, 0, 0, w, STRIP)      -- the box inside it is what you see
  Paint(s.Box, color)
  s.Root:SetToolTipString(tip or "")
end

-- Pie built from horizontal strips; slices run clockwise from 12 o'clock.
-- Hovering a slice shows its name, amount per turn and share.
local EMPTY_SLICE = { color = { 70, 70, 70 } }   -- shared: strips are merged by slice identity

local function DrawPie(left, top, data, palette, colorOffset, note)
  local total = Sum(data)
  local bounds, acc = {}, 0
  for i, e in ipairs(data) do
    if total > 0 and e.value > 0 then
      local share = e.value / total
      acc = acc + share
      table.insert(bounds, {
        upto  = acc,
        color = palette[(i - 1 + colorOffset) % #palette + 1],
        tip   = string.format("%s: %s [ICON_GOLD] per turn (%.1f%%)%s", e.name, Num(e.value), share * 100, note or ""),
      })
    end
  end
  local r = PIE_SIZE / 2
  local function SliceAt(dx, dy)
    if #bounds == 0 then return EMPTY_SLICE end
    local a = (math.atan2(dx, -dy) / (2 * math.pi)) % 1
    for _, b in ipairs(bounds) do
      if a <= b.upto then return b end
    end
    return bounds[#bounds]
  end
  for row = 0, PIE_SIZE - STRIP, STRIP do
    local dy = row + STRIP / 2 - r
    local half = math.floor(math.sqrt(r * r - dy * dy) + 0.5)
    local start, current = -half, nil
    for dx = -half, half - 1 do
      local c = SliceAt(dx + 0.5, dy)
      if current and c ~= current then
        Strip(left + r + start, top + row, dx - start, current.color, current.tip)
        start = dx
      end
      current = c
    end
    if current then Strip(left + r + start, top + row, half - start, current.color, current.tip) end
  end
end

local function DrawLegend(left, top, data, palette, colorOffset)
  local total = Sum(data)
  for i, e in ipairs(data) do
    local item = legendIM:GetInstance()
    item.Root:SetOffsetVal(left, top + (i - 1) * LEGEND_ROW)
    Paint(item.Swatch, palette[(i - 1 + colorOffset) % #palette + 1])
    local pct = total > 0 and e.value / total * 100 or 0
    item.Text:SetText(string.format("%s %s (%.0f%%)", e.name, Whole(e.value), pct))   -- compact: no colon
  end
end

-- Upper half: net gold gain (green, never drawn below the axis).
-- Lower half: total expenses (red, growing downward). Shared X axis and shared scale.
local function DrawGraph(pid)
  barIM:ResetInstances()
  hoverIM:ResetInstances()
  local h = LoadHistory(pid)
  local span, now = TURN_OPTIONS[windowIndex], Game.GetGameTurn()
  local first = now - span + 1
  local points, peak = {}, 5
  for turn = first, now do
    local cur = h[turn]
    if cur and cur.net then
      local gain = math.max(0, cur.net)
      local cost = cur.expense or 0
      table.insert(points, { slot = turn - first, turn = turn, net = cur.net, gain = gain, cost = cost })
      peak = math.max(peak, math.ceil(gain), math.ceil(cost))
    end
  end
  local mid = GRAPH_H / 2
  local function Bar(x, y, w, ht, color)
    local b = barIM:GetInstance()
    Place(b.Box, x, y, w, ht)
    Paint(b.Box, color)
  end
  -- invisible hover area carrying a tooltip (these sit in HoverArea, above the bars)
  local function Hover(x, y, w, ht, tip)
    local b = hoverIM:GetInstance()
    Place(b.Root, x, y, w, ht)
    b.Root:SetToolTipString(tip)
  end
  Bar(0, mid, GRAPH_W, 1, { 200, 200, 200 })
  local slotW = GRAPH_W / span
  for _, pt in ipairs(points) do
    local x0 = math.floor(pt.slot * slotW + 0.5)
    local x1 = math.floor((pt.slot + 1) * slotW + 0.5)   -- next slot's edge: no gaps
    local w = math.max(1, x1 - x0)
    local up   = math.floor(pt.gain / peak * (mid - 2) + 0.5)
    local down = math.floor(pt.cost / peak * (mid - 2) + 0.5)
    if up > 0 then Bar(x0, mid - up, w, up, COLORS[3]) end
    if down > 0 then Bar(x0, mid + 1, w, down, COLORS[4]) end
    -- the whole upper half of this turn's column shows net gold, the lower half shows expenses
    Hover(x0, 0, w, mid,
      string.format("Turn %d[NEWLINE]Net gold: %+.1f [ICON_GOLD] per turn", pt.turn, pt.net))
    Hover(x0, mid, w, GRAPH_H - mid,
      string.format("Turn %d[NEWLINE]Expenses: %.1f [ICON_GOLD] per turn", pt.turn, pt.cost))
  end
  Controls.GraphTitle:SetText(string.format(
    "Net gold per turn (green, up) and total expenses (red, down), last %d turns - scale up to %d%s",
    span, peak, #points == 0 and "   - collecting data -" or ""))
  Controls.AxisStart:SetText("Turn " .. math.max(0, first))
  Controls.AxisEnd:SetText("Turn " .. now)
end

local function DrawStats(d)
  statIM:ResetInstances()
  local millions = d.realPop / 1000000
  local function Per(v, n) return n > 0 and string.format("%.2f", v / n) or "-" end
  local function Whole(v) return string.format("%d", math.floor(v + 0.5)) end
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
      { "Specialists (no gold upkeep)", d.specialists .. ", eat " ..
          (d.specialists * GameDefines.FOOD_CONSUMPTION_PER_POPULATION) .. " [ICON_FOOD]" } },
    { { "Food harvested per turn", d.food .. " [ICON_FOOD]" },
      { "Production per turn", d.production .. " [ICON_PRODUCTION]" },
      { "Population", string.format("%.2f million", millions) },
      { "Gold income per citizen", Per(d.totalIncome, d.citizens) },
      { "Treasury / net per turn", string.format("%d / %+.1f", d.treasury, d.net) } },
  }
  for r, row in ipairs(rows) do
    for c, s in ipairs(row) do
      local tile = statIM:GetInstance()
      tile.Root:SetOffsetVal((c - 1) * 188, (r - 1) * 52)
      tile.Name:SetText(s[1])
      tile.Value:SetText(s[2])
    end
  end
end

---------------------------------------------------------------- LAYOUT
local LOWER_H  = 348   -- graph + axis labels + stat tiles (matches the XML "Lower" container)

-- Height of the wrapped summary text: measured from the label, with an estimate as a fallback.
local function SummaryHeight(text)
  local ok, h = pcall(function() return Controls.SummaryText:GetSizeY() end)
  if ok and h and h > 0 then return h end
  local lines = 0
  for part in (text .. "[NEWLINE]"):gmatch("(.-)%[NEWLINE%]") do
    local plain = part:gsub("%[[%w_]+%]", "")
    lines = lines + math.max(1, math.ceil(#plain / 105))
  end
  return lines * 19
end

-- Positions the heading/total labels from PIE_SIZE and moves everything below the summary
-- up or down so the window is exactly as tall as it needs to be.
local STATUS_H = 26   -- height reserved for the centred status word

local function Layout(hasStatus, summaryH)
  local y = 50
  if hasStatus then
    Controls.StatusText:SetOffsetVal(0, y)
    y = y + STATUS_H
  end
  if summaryH > 0 then
    Controls.SummaryText:SetOffsetVal(30, y + 2)
    y = y + 2 + summaryH
  end
  Controls.Divider:SetOffsetVal(30, y + math.floor(SUMMARY_GAP / 2))   -- midway between text and headings
  local bodyTop  = y + SUMMARY_GAP
  local chartTop = 26
  local totalsY  = chartTop + PIE_SIZE + 4
  local lowerTop = totalsY + 22
  local panelH   = bodyTop + lowerTop + LOWER_H

  local heads  = { Controls.IncomeHead, Controls.ExpenseHead, Controls.MilitaryHead }
  local totals = { Controls.IncomeTotal, Controls.ExpenseTotal, Controls.MilitaryTotal }
  for i = 1, 3 do
    -- heading and total are centred over the pie (offset is measured from the panel centre)
    local x = math.floor(CHART_X + (i - 1) * COLUMN_W + PIE_SIZE / 2 - PANEL_W / 2)
    heads[i]:SetOffsetVal(x, 0)
    totals[i]:SetOffsetVal(x, totalsY)
  end
  Controls.ChartStack:SetOffsetVal(CHART_X, chartTop)
  Controls.Body:SetOffsetVal(0, bodyTop)
  Controls.Body:SetSizeVal(PANEL_W, lowerTop + LOWER_H)
  Controls.Lower:SetOffsetVal(0, lowerTop)

  Controls.Popup:SetSizeVal(PANEL_W, panelH)
  Controls.Panel:SetSizeVal(PANEL_W, panelH)
  if Controls.Frame then Controls.Frame:SetSizeVal(PANEL_W + 26, panelH + 24) end     -- side and bottom borders sit outside the panel
  if Controls.Background then Controls.Background:SetSizeVal(PANEL_W - 8, panelH - 54) end
  pcall(function() Controls.Popup:ReprocessAnchoring() end)
  pcall(function() Controls.Panel:ReprocessAnchoring() end)
end

local drawnCharts   -- what the pies and legends currently show

local function Refresh()
  local player, pid = ActivePlayer()
  if not player then error("no active player") end
  Safe("history", Record)
  local d = Gather(player)

  local status, body = Summary(player, d)
  Controls.StatusText:SetHide(status == "")
  Controls.StatusText:SetText(status)
  Controls.SummaryText:SetHide(body == "")
  Controls.SummaryText:SetText(body)
  Layout(status ~= "", body == "" and 0 or SummaryHeight(body))

  local charts = { { d.income, COLORS, 0 }, { d.expense, COLORS, 0 }, { d.military, MILITARY_COLORS, 0, "  (estimated split)" } }
  -- Pies are the costly part (every pixel is classified), so redraw only when a number changes.
  local parts = {}
  for _, chart in ipairs(charts) do
    for _, e in ipairs(chart[1]) do table.insert(parts, e.name .. "=" .. e.value) end
    table.insert(parts, "|")
  end
  local signature = table.concat(parts, ";")
  if signature ~= drawnCharts then
    drawnCharts = nil
    stripIM:ResetInstances()
    legendIM:ResetInstances()
    for i, chart in ipairs(charts) do
      local left = (i - 1) * COLUMN_W
      DrawPie(left, 0, chart[1], chart[2], chart[3], chart[4])
      -- legend to the right of the pie, vertically centred on it
      local legendTop = math.max(0, math.floor((PIE_SIZE - #chart[1] * LEGEND_ROW) / 2))
      DrawLegend(left + PIE_SIZE + LEGEND_GAP, legendTop, chart[1], chart[2], chart[3])
    end
    drawnCharts = signature
  end
  Controls.IncomeTotal:SetText("Total income: " .. Whole(d.totalIncome) .. " [ICON_GOLD]")
  Controls.ExpenseTotal:SetText("Total expense: " .. Whole(d.totalExpense) .. " [ICON_GOLD]")
  Controls.MilitaryTotal:SetText("Total military: " .. Whole(d.totalMilitary) .. " [ICON_GOLD]")
  DrawGraph(pid)
  DrawStats(d)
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
  dt = math.min(dt, 0.05)                            -- a heavy Refresh must not skip the animation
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

-- If the animation ever errors, stop it rather than repeating the error every frame.
local function SafeUpdate(dt)
  if not Safe("animation", OnUpdate, dt) then
    ContextPtr:ClearUpdate()
    Controls.Popup:SetAlpha(1)
    Controls.Popup:SetOffsetVal(0, 0)
    if not isOpen then Controls.Popup:SetHide(true) end
  end
end

local function Close()
  if not isOpen then return end
  isOpen = false
  ContextPtr:SetUpdate(SafeUpdate)
end

local function CloseInstant()
  isOpen, progress, slide = false, 0, 0
  ContextPtr:ClearUpdate()
  ApplyProgress()
  Controls.Popup:SetHide(true)
end

local function Open()
  if not ActivePlayer() then return end
  isOpen = true
  Controls.Popup:SetHide(false)
  if FADE_IN_TIME <= 0 and SLIDE_IN_TIME <= 0 then progress, slide = 1, 1 end
  if not Safe("refresh", Refresh) then CloseInstant() return end   -- never show a half-drawn window
  ContextPtr:SetUpdate(SafeUpdate)
end

local function Toggle()
  if isOpen then Close() else Open() end
end

Controls.CloseButton:RegisterCallback(Mouse.eLClick, Close)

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
local function OnGatherEntries(entries)
  table.insert(entries, { text = "Budget Overview", art = "DC45_EconomicOverview.dds", call = Open })
end
LuaEvents.AdditionalInformationDropdownGatherEntries.Add(OnGatherEntries)
LuaEvents.RequestRefreshAdditionalInformationDropdownEntries()

-- One cheap snapshot per turn; heavy work happens only while the popup is open.
local function OnTurnStart()
  if isOpen then
    if not Safe("refresh", Refresh) then CloseInstant() end
  else
    Safe("history", Record)
  end
end
Events.ActivePlayerTurnStart.Add(OnTurnStart)
Events.GameplaySetActivePlayer.Add(CloseInstant)   -- hotseat: never show another player's budget

-- Unregister on unload, so loading another game does not call into this dead context.
ContextPtr:SetShutdown(function()
  Events.ActivePlayerTurnStart.Remove(OnTurnStart)
  Events.GameplaySetActivePlayer.Remove(CloseInstant)
  LuaEvents.AdditionalInformationDropdownGatherEntries.Remove(OnGatherEntries)
end)

Safe("history", Record)
ApplyProgress()   -- start fully transparent