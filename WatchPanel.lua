--[[
	FairPrice panel beside AHledger's watchlist.

	Opens on the right edge of the AHledger window whenever its Watchlist tab
	is showing, and lists the gear on your watchlist that's an upgrade for this
	character, with what each piece is worth to you:
	  Gain    Agility-equivalents over what you wear (our stat priority)
	  Price   lowest buyout in the newest scan (or the median, greyed, when
	          nobody is selling it)
	  Value   gain per gold: how much upgrade each gold buys
	  vs med  how far the price is under (green) or over AHledger's median
	Sorted by value; click a column name to sort by it. Click a row to search
	the auction house for it (when it's open), shift-click to link it.

	/fp panel   turn the panel on or off
--]]

local FP = FairPrice
local P = {}
FP.WatchPanel = P

local ROWS, ROW_H, WIDTH = 24, 18, 380
local COLS = {
	{ key = "name", label = "Item", x = 8, w = 150, justify = "LEFT" },
	{ key = "gain", label = "Gain", x = 160, w = 44, justify = "RIGHT" },
	{ key = "price", label = "Price", x = 206, w = 70, justify = "RIGHT" },
	{ key = "value", label = "Value", x = 278, w = 44, justify = "RIGHT" },
	{ key = "under", label = "vs med", x = 324, w = 48, justify = "RIGHT" },
}

-- Gear type filter, like Auctionator's categories.
P.FILTERS = {
	{ key = "all", label = "All gear" },
	{ key = "ranged", label = "Ranged weapons", locs = { INVTYPE_RANGED = true, INVTYPE_RANGEDRIGHT = true, INVTYPE_THROWN = true } },
	{ key = "dual", label = "Dual-wield pairs", bundlesOnly = true, locs = { INVTYPE_WEAPON = true } },
	{ key = "melee", label = "Melee weapons", locs = { INVTYPE_WEAPON = true, INVTYPE_WEAPONMAINHAND = true, INVTYPE_WEAPONOFFHAND = true, INVTYPE_2HWEAPON = true } },
	{ key = "offhand", label = "Shields & off-hands", locs = { INVTYPE_SHIELD = true, INVTYPE_HOLDABLE = true } },
	{ key = "greens", label = "Random-stat greens", suffixOnly = true },
	{ key = "armor", label = "All armor", locs = { INVTYPE_HEAD = true, INVTYPE_SHOULDER = true, INVTYPE_CHEST = true, INVTYPE_ROBE = true,
		INVTYPE_WAIST = true, INVTYPE_LEGS = true, INVTYPE_FEET = true, INVTYPE_WRIST = true, INVTYPE_HAND = true, INVTYPE_CLOAK = true } },
	{ key = "head", label = "Head", locs = { INVTYPE_HEAD = true } },
	{ key = "neck", label = "Neck", locs = { INVTYPE_NECK = true } },
	{ key = "shoulder", label = "Shoulder", locs = { INVTYPE_SHOULDER = true } },
	{ key = "back", label = "Back", locs = { INVTYPE_CLOAK = true } },
	{ key = "chest", label = "Chest", locs = { INVTYPE_CHEST = true, INVTYPE_ROBE = true } },
	{ key = "wrist", label = "Wrist", locs = { INVTYPE_WRIST = true } },
	{ key = "hands", label = "Hands", locs = { INVTYPE_HAND = true } },
	{ key = "waist", label = "Waist", locs = { INVTYPE_WAIST = true } },
	{ key = "legs", label = "Legs", locs = { INVTYPE_LEGS = true } },
	{ key = "feet", label = "Feet", locs = { INVTYPE_FEET = true } },
	{ key = "finger", label = "Finger", locs = { INVTYPE_FINGER = true } },
	{ key = "trinket", label = "Trinket", locs = { INVTYPE_TRINKET = true } },
}
local function currentFilter()
	local key = FP.Config().panelFilter or "all"
	for _, f in ipairs(P.FILTERS) do if f.key == key then return f end end
	return P.FILTERS[1]
end
P.CurrentFilter = currentFilter

local frame, rows, offset = nil, {}, 0
local data = {}
local sortKey, sortDesc = "value", true

local function money(c) return FairPricePricing.Money(c) end

-- AHledger's window. Its event frame and its window share the global name
-- "AHledgerFrame", so the global may point at the wrong one: find the frame
-- that has AHledger's tab bodies, and remember it.
local cachedWindow, lastSearch = nil, -10
local function isAHWindow(f)
	return type(f) == "table" and type(f.bodies) == "table" and type(f.tabButtons) == "table" and f.IsShown ~= nil
end
local function ahWindow()
	if cachedWindow then return cachedWindow end
	if isAHWindow(_G.AHledgerFrame) then cachedWindow = _G.AHledgerFrame return cachedWindow end
	local now = GetTime and GetTime() or 0
	if now - lastSearch < 2 then return nil end
	lastSearch = now
	local f = EnumerateFrames()
	while f do
		if isAHWindow(f) then cachedWindow = f return f end
		f = EnumerateFrames(f)
	end
	return nil
end
P.FindWindow = ahWindow

-- The Watchlist tab is up: its body is shown (its tab button is disabled
-- while selected, which also counts).
local function watchShowing()
	local w = ahWindow()
	if not (w and w:IsShown()) then return false end
	local body = w.bodies.watch
	if body and body:IsShown() then return true end
	local b = w.tabButtons.watch
	return b ~= nil and b.IsEnabled ~= nil and not b:IsEnabled()
end
P.WatchShowing = watchShowing

function P.Debug()
	local w = ahWindow()
	local say = function(m) print("|cff66ccffFairPrice|r: " .. m) end
	say("panel setting: " .. tostring(FP.Config().watchPanel ~= false))
	say("AHledger window found: " .. tostring(w ~= nil) .. (w and (", shown: " .. tostring(w:IsShown())) or ""))
	if w then
		local keys = {}
		for k in pairs(w.bodies) do keys[#keys + 1] = tostring(k) end
		say("tabs: " .. table.concat(keys, ", ") .. "; watchlist showing: " .. tostring(watchShowing()))
	end
	say("panel built: " .. tostring(frame ~= nil) .. (frame and (", shown: " .. tostring(frame:IsShown())) or "")
		.. (P.lastError and (", last error: " .. P.lastError) or ""))
end

function P.Rows()
	local out = {}
	local watch = AHledgerDB and AHledgerDB.watch
	if type(watch) ~= "table" or not FP.Gear then return out end
	local G = FP.Gear
	local hitRoom = G.HitRoom()
	local instant = C_Item.GetItemInfoInstant or GetItemInfoInstant
	local filter = currentFilter()
	local pairGain = G.bundleGainById or {}
	-- the level cap: nothing that needs more than your level + levels ahead
	local maxLevel = (UnitLevel("player") or 0) + G.LevelsAhead()
	-- (only from item data already loaded: no new requests to the server)
	local cachedFn = C_Item.IsItemDataCachedByID
	local function tooHigh(id, req)
		if not req and (not cachedFn or cachedFn(id)) then req = select(5, C_Item.GetItemInfo(id)) end
		return req ~= nil and req > maxLevel
	end
	-- dual-wield pairs: one row each, from the last gear check
	if not filter.suffixOnly and (not filter.locs or filter.locs.INVTYPE_WEAPON) then
		for i, b in ipairs(G.last and G.last.bundles or {}) do
			if i > G.BUNDLE_SHOW then break end
			if not (tooHigh(b.main.id) or tooHigh(b.off.id)) then
			local p1, p2 = G.LowestListed(b.main.id), G.LowestListed(b.off.id)
			local price = (p1 and p2) and (b.main.id == b.off.id and p1 * 2 or p1 + p2) or nil
			local cost = price or b.price
			local n1 = C_Item.GetItemInfo(b.main.id) or ("item " .. b.main.id)
			local n2 = C_Item.GetItemInfo(b.off.id) or ("item " .. b.off.id)
			out[#out + 1] = {
				bundle = b, id = b.main.id, link = "|cff66ccff2x|r " .. b.link, name = n1 .. " + " .. n2,
				names = { n1, n2 },
				gain = b.gain, price = cost, median = b.median, listed = price ~= nil,
				value = cost and cost > 0 and b.gain / (cost / 10000) or nil,
				under = (cost and b.median and b.median > 0) and (b.median - cost) / b.median or nil,
			}
			end
		end
	end
	local seen = {} -- watched items, listed or not
	for id, w in pairs((filter.bundlesOnly or filter.suffixOnly) and {} or watch) do
		local _, _, _, equipLoc = instant(id)
		if equipLoc and equipLoc ~= "" and equipLoc ~= "INVTYPE_BAG"
			and (not filter.locs or filter.locs[equipLoc]) and not tooHigh(id) and not G.IsExcludedItem(id) then
			local name, link = C_Item.GetItemInfo(id)
			local gain = G.GainFor(id, hitRoom)
			-- a one-hander that's only worth it as half of a pair
			local pairOnly = (gain == nil or gain <= 0.5) and pairGain[id] ~= nil
			seen[id] = true
			-- Only what this character can use and gains from ("..." while loading).
			if G.Eligible(id) and (pairOnly or gain == nil or gain > 0.5) then
			local price = G.LowestListed(id)
			local median
			if AHledgerAPI and AHledgerAPI.GetPrice then
				local pr = AHledgerAPI.GetPrice(id)
				median = pr and (pr.median7d or pr.median)
			end
			local cost = price or median
			out[#out + 1] = {
				id = id, link = link, name = name or w.name or ("item " .. id),
				gain = (not pairOnly) and gain or nil, pairOnly = pairOnly, price = price, median = median, listed = price ~= nil,
				value = (not pairOnly and gain and cost and cost > 0) and gain / (cost / 10000) or nil,
				under = (price and median and median > 0) and (median - price) / median or nil,
			}
			end
		end
	end
	-- upgrades from the last gear check that aren't on the watchlist (the
	-- watchlist keeps only the best few per slot), and random-stat greens
	if not filter.bundlesOnly then
		local shown = seen
		for _, u in ipairs(G.last and G.last.list or {}) do
			local _, _, _, equipLoc = instant(u.id)
			if (u.suffix or not shown[u.id]) and (not filter.locs or filter.locs[equipLoc])
				and (not filter.suffixOnly or u.suffix) and not tooHigh(u.id, u.reqLevel) then
				if not u.suffix then shown[u.id] = true end
				local price = u.suffix and u.price or (G.LowestListed(u.id) or u.price)
				local name = (u.link and u.link:match("%[(.-)%]")) or C_Item.GetItemInfo(u.id) or ("item " .. u.id)
				out[#out + 1] = {
					id = u.id, link = u.link, name = name, suffix = u.suffix,
					gain = u.gain, price = price, median = u.median, listed = true,
					value = price and price > 0 and u.gain / (price / 10000) or nil,
					under = (not u.suffix and price and u.median and u.median > 0) and (u.median - price) / u.median or nil,
				}
			end
		end
	end
	table.sort(out, function(a, b)
		local x, y = a[sortKey], b[sortKey]
		if sortKey == "price" then x, y = a.price or a.median, b.price or b.median end
		if sortKey == "name" then x, y = a.name, b.name end
		if x == nil and y == nil then return a.name < b.name end
		if x == nil then return false end
		if y == nil then return true end
		if sortDesc then return x > y end
		return x < y
	end)
	return out
end

local function draw()
	if not frame then return end
	for i = 1, ROWS do
		local r, d = rows[i], data[i + offset]
		if d then
			r.d = d
			r.cells.name:SetText(d.link or d.name)
			r.cells.gain:SetText(d.pairOnly and "|cff66ccffpair|r" or (d.gain and string.format("%+.0f", d.gain) or "|cff888888...|r"))
			r.cells.price:SetText(d.listed and money(d.price) or (d.median and ("|cff888888" .. money(d.median) .. "|r") or "|cff888888-|r"))
			local v = d.value
			r.cells.value:SetText(v and ((v >= 10 and "|cff40ff40" or "") .. string.format(v >= 10 and "%.0f" or "%.1f", v) .. "|r") or "|cff888888-|r")
			r.cells.under:SetText(d.under and (d.under >= 0 and string.format("|cff40ff40-%d%%|r", math.floor(d.under * 100 + 0.5))
				or string.format("|cffaaaaaa+%d%%|r", math.floor(-d.under * 100 + 0.5))) or "")
			r:Show()
		else
			r.d = nil
			r:Hide()
		end
	end
	frame.filterButton:SetText("Type: " .. currentFilter().label)
	if frame.levelText then
		local v = FP.Gear.LevelsAhead()
		frame.levelText:SetText(string.format("|cffffffff+%d|r  (up to level %d)", v, (UnitLevel("player") or 0) + v))
	end
	frame.footer:SetText(#data == 0 and (currentFilter().suffixOnly and "|cff888888No random-stat green upgrades read yet: they come from AHledger's full scan when you open the auction house. /fp greens says how the last read went.|r"
		or currentFilter().locs and "|cff888888Nothing of this type on the watchlist.|r"
		or "|cff888888No gear on the watchlist yet. /fp gear finds upgrades and adds them.|r")
		or string.format("|cff888888%d gear items. Value = gain per gold. Gain from %s (%s).|r", #data, select(2, FP.Gear.ActiveWeights()), FP.Gear.Unit()))
end

function P.Refresh()
	if not frame or not frame:IsShown() then return end
	-- tidy the watchlist first, so what's shown is all worth having
	if FP.Gear and FP.Gear.PruneWatchlist then
		local n = FP.Gear.PruneWatchlist()
		if n > 0 then
			print("|cff66ccffFairPrice|r: removed " .. n .. " gear item(s) from the watchlist that aren't upgrades for you")
		end
	end
	data = P.Rows()
	offset = math.max(0, math.min(offset, #data - ROWS))
	draw()
end

local function searchAH(d)
	local ah = AuctionHouseFrame
	if not (ah and ah:IsShown() and d.name) then return false end
	if ah.SearchBar and ah.SearchBar.SearchBox then
		if ah.SetDisplayMode and AuctionHouseFrameDisplayMode then pcall(ah.SetDisplayMode, ah, AuctionHouseFrameDisplayMode.Buy) end
		ah.SearchBar.SearchBox:SetText(d.name)
		if ah.SearchBar.StartSearch then pcall(ah.SearchBar.StartSearch, ah.SearchBar) end
		return true
	end
	return false
end

local function build()
	frame = CreateFrame("Frame", "FairPriceWatchPanel", UIParent, "BackdropTemplate")
	frame:SetSize(WIDTH, 620)
	frame:SetBackdrop({
		bgFile = "Interface/DialogFrame/UI-DialogBox-Background",
		edgeFile = "Interface/DialogFrame/UI-DialogBox-Border",
		tile = true, tileSize = 32, edgeSize = 24,
		insets = { left = 8, right = 8, top = 8, bottom = 8 },
	})
	frame:SetFrameStrata("DIALOG")
	frame:EnableMouseWheel(true)
	frame:SetScript("OnMouseWheel", function(_, delta)
		offset = math.max(0, math.min(offset - delta * 3, #data - ROWS))
		draw()
	end)
	local title = frame:CreateFontString(nil, "OVERLAY", "GameFontNormal")
	title:SetPoint("TOPLEFT", 16, -14)
	title:SetText("|cff66ccffFairPrice|r  gear value")

	-- gear type filter: a button that opens a short list
	local fb = CreateFrame("Button", nil, frame, "UIPanelButtonTemplate")
	fb:SetSize(170, 22)
	fb:SetPoint("TOPLEFT", 14, -40)
	frame.filterButton = fb
	local menu = CreateFrame("Frame", nil, frame, "BackdropTemplate")
	menu:SetBackdrop({ bgFile = "Interface/Tooltips/UI-Tooltip-Background", edgeFile = "Interface/Tooltips/UI-Tooltip-Border",
		tile = true, tileSize = 16, edgeSize = 12, insets = { left = 3, right = 3, top = 3, bottom = 3 } })
	menu:SetBackdropColor(0, 0, 0, 0.95)
	menu:SetFrameStrata("FULLSCREEN_DIALOG")
	menu:SetPoint("TOPLEFT", fb, "BOTTOMLEFT", 0, -2)
	menu:SetSize(170, #P.FILTERS * 16 + 10)
	for i, f in ipairs(P.FILTERS) do
		local b = CreateFrame("Button", nil, menu)
		b:SetPoint("TOPLEFT", 6, -5 - (i - 1) * 16)
		b:SetSize(158, 16)
		local fs = b:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
		fs:SetAllPoints()
		fs:SetJustifyH("LEFT")
		fs:SetText(f.label)
		local hl = b:CreateTexture(nil, "HIGHLIGHT")
		hl:SetAllPoints()
		hl:SetColorTexture(1, 1, 1, 0.15)
		b:SetScript("OnClick", function()
			FP.Config().panelFilter = f.key
			menu:Hide()
			offset = 0
			P.Refresh()
		end)
	end
	menu:Hide()
	frame.filterMenu = menu
	fb:SetScript("OnClick", function() if menu:IsShown() then menu:Hide() else menu:Show() end end)

	-- level cap, under the type filter: - and + change how far above your
	-- level to look; the list follows right away and again after the recheck
	local lvLabel = frame:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
	lvLabel:SetPoint("TOPLEFT", fb, "BOTTOMLEFT", 2, -10)
	lvLabel:SetText("Levels above yours:")
	local minus = CreateFrame("Button", nil, frame, "UIPanelButtonTemplate")
	minus:SetSize(22, 20)
	minus:SetPoint("LEFT", lvLabel, "RIGHT", 6, 0)
	minus:SetText("-")
	local lvText = frame:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
	lvText:SetPoint("LEFT", minus, "RIGHT", 6, 0)
	lvText:SetWidth(110)
	lvText:SetJustifyH("LEFT")
	frame.levelText = lvText
	local plus = CreateFrame("Button", nil, frame, "UIPanelButtonTemplate")
	plus:SetSize(22, 20)
	plus:SetPoint("LEFT", lvText, "RIGHT", 2, 0)
	plus:SetText("+")
	local function bump(d)
		menu:Hide()
		offset = 0
		FP.Gear.SetLevelsAhead(FP.Gear.LevelsAhead() + d)
		draw()
	end
	minus:SetScript("OnClick", function() bump(-1) end)
	plus:SetScript("OnClick", function() bump(1) end)

	-- column headers (click to sort)
	for _, col in ipairs(COLS) do
		local b = CreateFrame("Button", nil, frame)
		b:SetPoint("TOPLEFT", col.x + 8, -104)
		b:SetSize(col.w, ROW_H)
		local fs = b:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
		fs:SetAllPoints()
		fs:SetJustifyH(col.justify)
		fs:SetText(col.label)
		b:SetScript("OnClick", function()
			if sortKey == col.key then sortDesc = not sortDesc else sortKey, sortDesc = col.key, col.key ~= "name" end
			P.Refresh()
		end)
	end
	for i = 1, ROWS do
		local r = CreateFrame("Button", nil, frame)
		r:SetPoint("TOPLEFT", 8, -104 - i * ROW_H)
		r:SetSize(WIDTH - 24, ROW_H)
		r:RegisterForClicks("LeftButtonUp")
		local hl = r:CreateTexture(nil, "HIGHLIGHT")
		hl:SetAllPoints()
		hl:SetColorTexture(1, 1, 1, 0.08)
		r.cells = {}
		for _, col in ipairs(COLS) do
			local fs = r:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
			fs:SetPoint("LEFT", col.x, 0)
			fs:SetWidth(col.w)
			fs:SetJustifyH(col.justify)
			fs:SetWordWrap(false)
			r.cells[col.key] = fs
		end
		r:SetScript("OnEnter", function(self)
			if not self.d then return end
			GameTooltip:SetOwner(self, "ANCHOR_LEFT")
			local b = self.d.bundle
			if b then
				GameTooltip:SetText("Dual-wield pair")
				GameTooltip:AddDoubleLine("Main hand", b.main.link)
				GameTooltip:AddDoubleLine("Off hand", b.off.link)
				GameTooltip:AddLine(string.format("+%.0f %s over the weapons you hold now", b.gain, FP.Gear.Unit()), 1, 1, 1)
				GameTooltip:AddLine("Off-hand melee damage counts half (off-hand hits do half damage).", 0.6, 0.6, 0.6, true)
				if FP.Gear.DualWieldKnown and not FP.Gear.DualWieldKnown() then
					GameTooltip:AddLine("You don't know Dual Wield yet: learn it from your class trainer.", 1, 0.82, 0, true)
				end
				GameTooltip:AddLine(" ")
				GameTooltip:AddLine("Click: search the auction house for one, click again for the other. Shift-click: link both.", 0.6, 0.6, 0.6, true)
				GameTooltip:Show()
				return
			end
			if self.d.suffix and self.d.link and GameTooltip.SetHyperlink then
				GameTooltip:SetHyperlink(self.d.link)
			else
				GameTooltip:SetItemByID(self.d.id)
			end
			if self.d.pairOnly then
				GameTooltip:AddLine("Only an upgrade as half of a dual-wield pair (see the pair rows).", 0.4, 0.8, 1, true)
			end
			GameTooltip:AddLine(" ")
			GameTooltip:AddLine("Click: search the auction house. Shift-click: link it.", 0.6, 0.6, 0.6, true)
			GameTooltip:Show()
		end)
		r:SetScript("OnLeave", function() GameTooltip:Hide() end)
		r:SetScript("OnClick", function(self)
			if not self.d then return end
			local b = self.d.bundle
			if b then
				if IsModifiedClick and IsModifiedClick("CHATLINK") then
					ChatEdit_InsertLink(b.main.link .. " + " .. b.off.link)
				else
					self.d.nextHand = (self.d.nextHand or 0) % 2 + 1
					local name = self.d.names[self.d.nextHand]
					if not searchAH({ name = name }) then
						print("|cff66ccffFairPrice|r: open the auction house to search for " .. (self.d.nextHand == 1 and b.main.link or b.off.link))
					end
				end
				return
			end
			if IsModifiedClick and IsModifiedClick("CHATLINK") and self.d.link then
				ChatEdit_InsertLink(self.d.link)
			elseif not searchAH(self.d) then
				print("|cff66ccffFairPrice|r: open the auction house to search for " .. (self.d.link or self.d.name))
			end
		end)
		rows[i] = r
	end
	frame.footer = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
	frame.footer:SetPoint("BOTTOMLEFT", 16, 16)
	frame.footer:SetWidth(WIDTH - 32)
	frame.footer:SetJustifyH("LEFT")
	frame:Hide()
end

-- Follow AHledger's window: show beside it while its Watchlist tab is up.
local lastRefresh, watchCount = 0, -1
local follower = CreateFrame("Frame")
local function follow()
	local want = FP.Config().watchPanel ~= false and watchShowing()
	if want then
		if not frame then build() end
		local w = ahWindow()
		frame:ClearAllPoints()
		frame:SetPoint("TOPLEFT", w, "TOPRIGHT", -6, 0)
		frame:SetHeight(w:GetHeight())
		if not frame:IsShown() then
			frame:Show()
			P.Refresh()
		else
			-- the watchlist changed (added or removed in AHledger): redraw
			local n = 0
			for _ in pairs(AHledgerDB and AHledgerDB.watch or {}) do n = n + 1 end
			if n ~= watchCount then watchCount = n; P.Refresh() end
		end
	elseif frame and frame:IsShown() then
		frame:Hide()
	end
end

local reported = false
follower:SetScript("OnUpdate", function(_, elapsed)
	lastRefresh = lastRefresh + elapsed
	if lastRefresh < 0.25 then return end
	lastRefresh = 0
	local ok, err = pcall(follow)
	if not ok then
		P.lastError = tostring(err)
		if not reported then
			reported = true
			print("|cff66ccffFairPrice|r: gear value panel error: " .. P.lastError)
		end
	end
end)
