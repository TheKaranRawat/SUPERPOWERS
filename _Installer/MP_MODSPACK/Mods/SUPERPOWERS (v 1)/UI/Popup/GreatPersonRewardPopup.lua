-------------------------------------------------
-- Great Person "Popup"
-- Modified: no popup window, just a gameplay alert message
-------------------------------------------------

function OnPopup( popupInfo )

	if( popupInfo.Type ~= ButtonPopupTypes.BUTTONPOPUP_GREAT_PERSON_REWARD ) then
		return;
	end

	local iUnitType = popupInfo.Data1;
	local pGreatPersonInfo = GameInfo.Units[iUnitType];

	local iPlayer = Game.GetActivePlayer();
	local pCity = Players[iPlayer]:GetCityByID(popupInfo.Data2);

	if pGreatPersonInfo and pCity then
		local text = Locale.ConvertTextKey("TXT_KEY_GREAT_PERSON_REWARD", pGreatPersonInfo.Description, pCity:GetNameKey());
		Events.GameplayAlertMessage(text);
	end

	-- Tell the engine this popup has been handled so it doesn't stay in the queue
	Events.SerialEventGameMessagePopupProcessed.CallImmediate(ButtonPopupTypes.BUTTONPOPUP_GREAT_PERSON_REWARD, 0);
end
Events.SerialEventGameMessagePopup.Add( OnPopup );