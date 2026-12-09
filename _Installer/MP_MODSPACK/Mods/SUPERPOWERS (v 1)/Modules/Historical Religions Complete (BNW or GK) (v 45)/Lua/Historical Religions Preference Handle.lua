print("HR Check")

local isBNW = (GameInfoTypes ~= nil and GameInfoTypes.UNITCOMBAT_SUBMARINE ~= nil)

if isBNW then
	-- pcall so a bug in the included script can't abort the rest of this context.
	local bOk, sErr = pcall(include, "Historical Religions Preference")
	if not bOk then
		print("HR: failed to include Historical Religions Preference: " .. tostring(sErr))
	end
end