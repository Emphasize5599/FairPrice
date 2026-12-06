--[[
	FairPrice loot roll marker: a line under each Need/Greed roll window
	saying whether the item is an upgrade for you, scored the same way as the
	gear panel (your class/spec weights, hit cap, what you're wearing).

	  Upgrade +3.1 Agi-equiv       better than what you wear
	  Upgrade at level 27 (+2.0)   better, once you can wear it
	  Not an upgrade               you have better (or equal)
	  Can't use                    a weapon or armor type you can't use

	Nothing is shown for things that aren't gear, or while the item's stats
	haven't loaded (it fills in when they do). Needs Pawn for the stats.

	/fp roll on|off   turn the marker on or off (on by default)
--]]

local FP = FairPrice
local LR = {}
FP.LootRoll = LR

local function on() return FP.Config().lootRollMarker ~= false end

-- What the marker says for an item link: text, r, g, b; or nil to show nothing.
function LR.Describe(link)
	local G = FP.Gear
	if not (G and link) then return nil end
	local instant = C_Item.GetItemInfoInstant or GetItemInfoInstant
	local _, _, _, equipLoc, _, classID, subclassID = instant(link)
	if not equipLoc or equipLoc == "" then return nil end
	if classID and (classID == 2 or classID == 4) and not G.Usable(classID, subclassID, UnitLevel("player")) then
		return "Can't use", 0.6, 0.6, 0.6
	end
	if G.IsExcluded and G.IsExcluded(classID, subclassID, equipLoc) then
		return "Left out (your gear options)", 0.6, 0.6, 0.6
	end
	local gain = G.GainForLink(link)
	if gain == nil then return nil end
	if gain <= 0.5 then return "Not an upgrade", 0.75, 0.75, 0.75 end
	local unit = (G.Unit and G.Unit()) or ""
	local amount = string.format("+%.1f%s", gain, unit ~= "" and (" " .. unit) or "")
	local _, _, _, _, reqLevel = C_Item.GetItemInfo(link)
	local level = UnitLevel("player") or 0
	if reqLevel and reqLevel > level then
		return string.format("Upgrade at level %d (%s)", reqLevel, amount), 1, 0.82, 0
	end
	return "Upgrade " .. amount, 0.25, 1, 0.25
end

local function markerFor(frame)
	if frame.FairPriceRollText then return frame.FairPriceRollText end
	local fs = frame:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
	fs:SetPoint("TOP", frame, "BOTTOM", 0, 4)
	if fs.SetShadowOffset then fs:SetShadowOffset(1, -1) end
	frame.FairPriceRollText = fs
	return fs
end

function LR.Update(frame)
	if not frame then return end
	local fs = markerFor(frame)
	local link = on() and frame.rollID and GetLootRollItemLink and GetLootRollItemLink(frame.rollID)
	local text, r, g, b
	if link then
		local ok, t, rr, gg, bb = pcall(LR.Describe, link)
		if ok then text, r, g, b = t, rr, gg, bb end
		frame.FairPricePending = (ok and t == nil) and link or nil -- stats may still be loading
	end
	if text then
		fs:SetText(text)
		fs:SetTextColor(r, g, b)
		fs:Show()
	else
		fs:SetText("")
		fs:Hide()
	end
end

local hooked = {}
local function frames()
	local list = {}
	for i = 1, (NUM_GROUP_LOOT_FRAMES or 4) do
		local f = _G["GroupLootFrame" .. i]
		if f then list[#list + 1] = f end
	end
	return list
end

function LR.HookFrames()
	for _, f in ipairs(frames()) do
		if not hooked[f] then
			hooked[f] = true
			f:HookScript("OnShow", function(self) LR.Update(self) end)
		end
	end
end

function LR.UpdateAll(onlyPending)
	LR.HookFrames()
	for _, f in ipairs(frames()) do
		if f:IsShown() and (not onlyPending or f.FairPricePending) then LR.Update(f) end
	end
end

local ev = CreateFrame("Frame")
ev:RegisterEvent("PLAYER_LOGIN")
ev:RegisterEvent("START_LOOT_ROLL")
ev:RegisterEvent("GET_ITEM_INFO_RECEIVED")
ev:SetScript("OnEvent", function(_, event)
	if event == "GET_ITEM_INFO_RECEIVED" then
		pcall(LR.UpdateAll, true)
	elseif event == "START_LOOT_ROLL" and C_Timer and C_Timer.After then
		-- the frame gets its rollID right after the event
		C_Timer.After(0.1, function() pcall(LR.UpdateAll) end)
	else
		pcall(LR.UpdateAll)
	end
end)
