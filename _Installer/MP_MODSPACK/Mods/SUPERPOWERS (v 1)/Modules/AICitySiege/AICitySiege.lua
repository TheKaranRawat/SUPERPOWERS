-- AI City Siege: each AI unit attack on a city removes extra city HP.
-- For the VMC DLL, using GameEvents.CombatEnded (see AICitySiege.sql).
-- Multiplayer: every client must run identical files. Uses only synced game
-- state: no random numbers, no active-player checks, no UI events.

local PERCENT = 5              -- extra damage per attack, whole number 0-100
local OF_CURRENT_HP = false    -- false = % of max HP, true = % of remaining HP
local DEBUG = false            -- true = log each hit to Lua.log

local floor, min, max = math.floor, math.min, math.max
local percent = max(0, min(100, floor(tonumber(PERCENT) or 0)))

local function ApplySiege(attackerPlayer, attackerUnit, defenderPlayer,
                          defenderUnit, x, y)
    if not (attackerPlayer and attackerUnit and defenderPlayer and x and y) then return end
    -- only a unit attacking, with no unit as the defender
    if attackerUnit < 0 or (defenderUnit or -1) >= 0 then return end

    local attacker = Players[attackerPlayer]
    if not attacker or attacker:IsHuman() then return end

    local plot = Map.GetPlot(x, y)
    local city = plot and plot:GetPlotCity()
    -- owner differs if the city was just captured
    if not city or city:GetOwner() ~= defenderPlayer then return end

    local maxHP = city.GetMaxHitPoints and city:GetMaxHitPoints()
                  or GameDefines.MAX_CITY_HIT_POINTS
    local hp = maxHP - city:GetDamage()
    local base = OF_CURRENT_HP and hp or maxHP
    local extra = min(floor(base * percent / 100), hp - 1)  -- leave 1 HP
    if extra <= 0 then return end

    city:ChangeDamage(extra)
    if DEBUG then print("AI City Siege: " .. extra .. " extra damage to " .. city:GetName()) end
end

local function OnCombatEnded(iAttackingPlayer, iAttackingUnit, _, _, _,
        iDefendingPlayer, iDefendingUnit, _, _, _, _, _, _, plotX, plotY)
    local ok, err = pcall(ApplySiege, iAttackingPlayer, iAttackingUnit,
                          iDefendingPlayer, iDefendingUnit, plotX, plotY)
    if not ok then print("AI City Siege ERROR: " .. tostring(err)) end
end

GameEvents.CombatEnded.Add(OnCombatEnded)
print("AI City Siege loaded, extra damage " .. percent .. "%")