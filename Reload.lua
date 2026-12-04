--[[
	FairPrice: save AHledger's scans for AHledger sync without a blocked call.

	The game writes SavedVariables only at /reload or logout, so a scan stays
	unsent until then. AHledger's "autoUpload" reloads by itself 1.5 seconds
	after you close the auction house, but on Forever ReloadUI() needs a click
	or key press, so the game blocks it (the "blocked a call to Reload()"
	message). FairPrice turns that option off and, when you close the auction
	house with a scan from this session, shows a Reload button instead:
	clicking it is the key press the game wants.

	/fp reload   turn the button on or off
--]]

local FP = FairPrice
local R = {}
FP.Reload = R

local loginTime = time()

-- Add to Blizzard's table, never assign the global itself: writing
-- StaticPopupDialogs (even to the same table) taints it, and the taint then
-- blocks Blizzard's action bars in combat.
local dialogs = _G.StaticPopupDialogs
if dialogs then dialogs["FAIRPRICE_RELOAD"] = {
	text = "Save this session's AHledger scans so AHledger sync can upload them?\n\nThis reloads the interface (a few seconds).",
	button1 = "Reload now",
	button2 = "Later",
	OnAccept = function()
		if not (InCombatLockdown and InCombatLockdown()) then ReloadUI() end
	end,
	timeout = 0,
	whileDead = true,
	hideOnEscape = true,
	preferredIndex = 3,
} end

-- True when a scan from this session hasn't been written to disk yet.
function R.Unsent()
	local db = AHledgerDB
	if type(db) ~= "table" then return false end
	if db.settings and db.settings.contribute == false then return false end
	return (tonumber(db.lastScanAt) or 0) > loginTime
end

function R.Offer()
	if FP.Config().reloadPopup == false then return false end
	if InCombatLockdown and InCombatLockdown() then return false end
	if not R.Unsent() then return false end
	StaticPopup_Show("FAIRPRICE_RELOAD")
	return true
end

-- AHledger's own timed reload is what the game blocks: turn it off once.
function R.TakeOver()
	local c = FP.Config()
	if c.reloadPopup == false then return false end
	local s = AHledgerDB and AHledgerDB.settings
	if s and s.autoUpload then
		s.autoUpload = false
		c.tookAutoUpload = true
		print("|cff66ccffFairPrice|r: turned off AHledger's automatic reload (the game blocks it on Forever). "
			.. "FairPrice shows a Reload button when you close the auction house instead. /fp reload turns that off.")
		return true
	end
	return false
end

local f = CreateFrame("Frame")
f:RegisterEvent("PLAYER_LOGIN")
f:RegisterEvent("AUCTION_HOUSE_CLOSED")
f:SetScript("OnEvent", function(_, event)
	if event == "PLAYER_LOGIN" then
		loginTime = time()
		pcall(R.TakeOver)
	else
		C_Timer.After(1, function() pcall(R.Offer) end)
	end
end)
