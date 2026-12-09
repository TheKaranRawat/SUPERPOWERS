print("HR Scripts")

--------------------------------------------------------------------------------
-- Historical Religions Preference
--
-- Safety / determinism notes:
--  * This script ONLY touches localization text (Language_* tables). It never
--    changes gameplay data, game state, or RNG, so it cannot cause an MP desync.
--  * Everything iterates players by numeric index (deterministic order).
--  * Every DB / Locale / event call is wrapped in pcall so a failure here can
--    never take down the rest of the UI/gameplay Lua context.
--  * Safe to include more than once (guarded against double-registration).
--------------------------------------------------------------------------------

-- Kept for compatibility with the original file / Handle script.
local isBNW = (GameInfoTypes ~= nil and GameInfoTypes.UNITCOMBAT_SUBMARINE ~= nil)

--Multiple Preferences

-- Multiple preferences work; however, too many people seem to use mods with outdated DLLs 
-- that don't include OnGetReligionToFound. Not worth the hassle on my part having people 
-- constantly complain preferences are broken because of this.

--[[
function IsReligionAvailable(iReligion)
	for iPlayer = 0, GameDefines.MAX_MAJOR_CIVS - 1 do	
		local pPlayer = Players[iPlayer]
		if (pPlayer:IsEverAlive() and pPlayer:HasCreatedReligion() and pPlayer:GetReligionCreatedByPlayer() == iReligion) then
			return false
		end
	end
	return true
end

function OnGetReligionToFound(ePlayer, eCivDefaultReligion, bCivDefaultReligionFounded)
	local sPlayerCivType = GameInfo.Civilizations[Players[ePlayer]:GetCivilizationType()].Type
	for civReligion in GameInfo.Civilization_Religions("CivilizationType='" .. sPlayerCivType .. "'") do
		local iReligion = GameInfoTypes[civReligion.ReligionType]
		if (IsReligionAvailable(iReligion)) then
			return iReligion
		end
	end
	return eCivDefaultReligion
end
GameEvents.GetReligionToFound.Add(OnGetReligionToFound)
--]]

--Rename Religion on Founding

-- Constants
local MYSTERIES_TEXT_TAG = "TXT_KEY_RELIGION_HELLENISM_4_MYSTERIES"
local MYSTERIES_NEW_NAME = "Cult of Waters"

-- Cached lookups (nil if the content isn't loaded; every use below nil-checks)
local rAtanodjuwaja = GameInfoTypes and GameInfoTypes.RELIGION_MYSTERIES or nil
local eNuragic      = GameInfoTypes and GameInfoTypes.CIVILIZATION_DMS_NURAGIC or nil

-- Only rename once per Lua state; reset to false if the rename fails so it can retry.
local bMysteriesRenamed = false

-- Runs one UPDATE against a Language table. Returns true on success.
local function RunLanguageUpdate(sTable)
	local sQuery = "UPDATE " .. sTable .. " SET Text = '" .. MYSTERIES_NEW_NAME ..
		"' WHERE Tag = '" .. MYSTERIES_TEXT_TAG .. "'"
	local bOk = pcall(function()
		for _ in DB.Query(sQuery) do
		end
	end)
	return bOk
end

local function RenameMysteries()
	if bMysteriesRenamed then
		return
	end
	if DB == nil or DB.Query == nil then
		return
	end

	-- Always update English (original behaviour).
	local bDone = RunLanguageUpdate("Language_en_US")

	-- Also update the active language's table if it differs and exists (harmless if it doesn't).
	if Locale ~= nil and Locale.GetCurrentLanguage ~= nil then
		local bOk, tLang = pcall(Locale.GetCurrentLanguage)
		if bOk and tLang ~= nil and type(tLang.Type) == "string" and tLang.Type ~= "en_US"
			and string.match(tLang.Type, "^[%w_]+$") then
			RunLanguageUpdate("Language_" .. tLang.Type)
		end
	end

	if bDone then
		bMysteriesRenamed = true
		-- Refresh the cached text so the new name shows up.
		pcall(function()
			Locale.SetCurrentLanguage(Locale.GetCurrentLanguage().Type)
		end)
	end
end

-- True if this player is the Nuragic civ and founded the Mysteries religion.
local function IsNuragicMysteries(pPlayer, eReligion)
	if pPlayer == nil or eNuragic == nil or rAtanodjuwaja == nil then
		return false
	end
	if eReligion ~= rAtanodjuwaja then
		return false
	end
	return pPlayer:GetCivilizationType() == eNuragic
end

-- Handles already-founded religions (e.g. loading a save).
local function CheckExistingReligions()
	if eNuragic == nil or rAtanodjuwaja == nil then
		return
	end
	if Players == nil or GameDefines == nil or GameDefines.MAX_MAJOR_CIVS == nil then
		return
	end

	for iPlayer = 0, GameDefines.MAX_MAJOR_CIVS - 1 do
		local pPlayer = Players[iPlayer]
		if pPlayer ~= nil
			and pPlayer.GetReligionCreatedByPlayer ~= nil
			and pPlayer:IsEverAlive() then

			if IsNuragicMysteries(pPlayer, pPlayer:GetReligionCreatedByPlayer()) then
				RenameMysteries()
				return -- only one rename is ever needed
			end
		end
	end
end

local bOk, sErr = pcall(CheckExistingReligions)
if not bOk then
	print("HR: CheckExistingReligions failed: " .. tostring(sErr))
end

-- Handles a religion being founded during play.
-- (Global name kept for compatibility with anything else that might reference it.)
function HRMiscNames(ePlayer, holyCityId, eReligion, eBelief1, eBelief2, eBelief3, eBelief4, eBelief5)
	local bHandlerOk, sHandlerErr = pcall(function()
		if Players == nil or ePlayer == nil then
			return
		end
		local pPlayer = Players[ePlayer]
		if IsNuragicMysteries(pPlayer, eReligion) then
			RenameMysteries()
		end
	end)
	if not bHandlerOk then
		print("HR: HRMiscNames failed: " .. tostring(sHandlerErr))
	end
end

-- Register once only, and only if the event exists (older/modified DLLs may lack it).
if not HR_MiscNamesRegistered then
	if GameEvents ~= nil and GameEvents.ReligionFounded ~= nil then
		GameEvents.ReligionFounded.Add(HRMiscNames)
		HR_MiscNamesRegistered = true
	else
		print("HR: GameEvents.ReligionFounded unavailable; live rename disabled.")
	end
end