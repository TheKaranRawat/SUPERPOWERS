--------------------------------------------------------------------
-- QoL Mass Orders (simple)
--   Ctrl/Shift + CLICK on the Sleep / Alert / Upgrade button in the unit
--   panel applies the same order to all your other units, then shows a
--   message with how many units were affected.
--
-- The unit panel belongs to the base game and can't be hooked directly,
-- so on Ctrl/Shift+click we remember the selected unit's state. When the
-- game reports the unit changed (slept / sentried / gold spent on upgrade),
-- we apply the same order to all your other units.
--------------------------------------------------------------------

local MAX_ORDERS = 250
local CLICK_WINDOW = 1.5   -- seconds to wait for the click's effect

local ACTIONS = {
	sleep   = "MISSION_SLEEP",
	alert   = "MISSION_ALERT",
	upgrade = "COMMAND_UPGRADE",
}

local actionCache = {}
local busy = false
local pending = nil   -- { unitID, activity, gold, canUpgrade, time }

local function GetActionIndex(typeName)
	if actionCache[typeName] ~= nil then return actionCache[typeName] or nil end
	actionCache[typeName] = false
	for i = 0, #GameInfoActions do
		local action = GameInfoActions[i]
		if action and action.Type == typeName then
			actionCache[typeName] = i
			return i
		end
	end
	print("QoLMassOrders: action not found: " .. typeName)
	return nil
end

local function ShouldProcess(unit, mode)
	if unit:IsDelayedDeath() or unit:IsAutomated() then return false end
	if mode == "sleep" then
		return unit:GetActivityType() ~= ActivityTypes.ACTIVITY_SLEEP
	elseif mode == "alert" then
		return unit:GetActivityType() ~= ActivityTypes.ACTIVITY_SENTRY
	else
		return unit:CanUpgradeRightNow()
	end
end

local function UpgradeCost(unit)
	local ok, cost = pcall(function()
		return unit:UpgradePrice(unit:GetUpgradeUnitType())
	end)
	return (ok and cost) or 0
end

-- returns the number of orders issued
local function DoWork(mode, skipUnitID)
	local player = Players[Game.GetActivePlayer()]
	if player == nil or not player:IsAlive() or not player:IsHuman() then return 0 end
	if not player:IsTurnActive() then return 0 end

	local actionIdx = GetActionIndex(ACTIONS[mode])
	if actionIdx == nil then return 0 end

	local previous = UI.GetHeadSelectedUnit()
	local prevID = previous and previous:GetID()
	local gold = player:GetGold()
	local issued = 0

	for unit in player:Units() do
		if issued >= MAX_ORDERS then break end
		if unit:GetID() ~= skipUnitID and ShouldProcess(unit, mode) then
			local cost = (mode == "upgrade") and UpgradeCost(unit) or 0
			if cost <= gold then
				UI.ClearSelectionList()
				UI.SelectUnit(unit)
				if Game.CanHandleAction(actionIdx) then
					Game.HandleAction(actionIdx)
					gold = gold - cost
					issued = issued + 1
				end
			end
		end
	end

	UI.ClearSelectionList()
	if prevID then
		local u = player:GetUnitByID(prevID)
		if u then UI.SelectUnit(u) end
	end
	return issued
end

local function Notify(mode, count)
	local text
	if mode == "sleep" then
		text = (count == 1) and "1 unit was put on sleep"
			or (count .. " units were put on sleep")
	elseif mode == "alert" then
		text = (count == 1) and "1 unit was put on alert"
			or (count .. " units were put on alert")
	else
		text = (count == 1) and "1 unit was upgraded"
			or (count .. " units were upgraded")
	end
	Events.GameplayAlertMessage(text)
end

local function Run(mode, skipUnitID)
	if busy then return end
	busy = true
	local ok, result = pcall(DoWork, mode, skipUnitID)
	busy = false
	if not ok then
		print("QoLMassOrders error: " .. tostring(result))
		return
	end
	-- +1 for the unit you actually clicked, which the game already handled
	local total = result + 1
	Notify(mode, total)
end

---------------------------------------------------------------- clicks
local function SnapshotClick()
	pending = nil
	if not (UIManager:GetControl() or UIManager:GetShift()) then return end
	local unit = UI.GetHeadSelectedUnit()
	local playerID = Game.GetActivePlayer()
	if unit == nil or unit:GetOwner() ~= playerID then return end
	pending = {
		unitID = unit:GetID(),
		activity = unit:GetActivityType(),
		gold = Players[playerID]:GetGold(),
		canUpgrade = unit:CanUpgradeRightNow(),
		time = os.clock(),
	}
end

local function CheckPending()
	if pending == nil or busy then return end
	if os.clock() - pending.time > CLICK_WINDOW then pending = nil return end

	local player = Players[Game.GetActivePlayer()]
	if player == nil then pending = nil return end

	-- upgrade clicked: gold dropped and the unit could upgrade before
	if pending.canUpgrade and player:GetGold() < pending.gold then
		pending = nil
		Run("upgrade")
		return
	end

	local unit = player:GetUnitByID(pending.unitID)
	if unit == nil then return end
	local act = unit:GetActivityType()
	if act ~= pending.activity then
		local id = pending.unitID
		if act == ActivityTypes.ACTIVITY_SLEEP then
			pending = nil
			Run("sleep", id)
		elseif act == ActivityTypes.ACTIVITY_SENTRY then
			pending = nil
			Run("alert", id)
		end
	end
end

Events.SerialEventUnitInfoDirty.Add(CheckPending)

function InputHandler(uiMsg, wParam, lParam)
	if uiMsg == MouseEvents.LButtonDown then
		SnapshotClick()
	end
	return false   -- never swallow input
end
ContextPtr:SetInputHandler(InputHandler)
print("QoLMassOrders: loaded")