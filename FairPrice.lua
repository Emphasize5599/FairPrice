--[[
	FairPrice: Auctionator integration.

	After Auctionator searches the item you picked on the Selling tab and fills
	in its undercut price, FairPrice replaces it with a price from the 7-day
	median (AHledger's, or Auctionator's own price history), how many units are
	listed ahead of you and how fast the item sells. Equipment is left to
	Auctionator: gear prices depend on item level and stats.

	/fp                 status and settings
	/fp mode market|undercut
	/fp lean on|off|<0-10>
	/fp maxunder <n>    never more than n% under the median (default 25)
	/fp on|off          turn FairPrice off entirely (Auctionator prices as before)
	/fp options         open the options panel
	/fp greens          random-stat greens from the last full AH scan, and how the read went
	/fp roll on|off     the upgrade line under Need/Greed roll windows
--]]

local P = FairPricePricing
FairPrice = {}
local FP = FairPrice

local function cfg()
	FairPriceDB = FairPriceDB or {}
	for k, v in pairs(P.DEFAULTS) do
		if FairPriceDB[k] == nil then FairPriceDB[k] = v end
	end
	if FairPriceDB.enabled == nil then FairPriceDB.enabled = true end
	return FairPriceDB
end
FP.Config = cfg

local function say(msg) print("|cff66ccffFairPrice|r: " .. msg) end

local function isEquipment(info)
	if not info or info.isCommodity then return false end
	local U = Auctionator and Auctionator.Utilities
	return U and U.IsEquipment and info.classId and U.IsEquipment(info.classId) or false
end

-- Market prices: AHledger's current, 7-day and 30-day medians and the 30-day
-- high, or (without AHledger) the median of Auctionator's last 7 daily lows.
-- Auctionator's daily history for an item, newest first: lows (copper) and
-- the most units it saw listed each day.
function FP.History(dbKey)
	local db = Auctionator and Auctionator.Database
	local lows, avail = {}, {}
	if not (db and db.GetPriceHistory and dbKey) then return lows, avail end
	local ok, hist = pcall(db.GetPriceHistory, db, dbKey)
	if ok and type(hist) == "table" then
		for i = 1, math.min(15, #hist) do
			if hist[i].minSeen then lows[#lows + 1] = hist[i].minSeen end
			if hist[i].available then avail[#avail + 1] = hist[i].available end
		end
	end
	return lows, avail
end

local function medianOf(list, n)
	local t = {}
	for i = 1, math.min(n, #list) do t[i] = list[i] end
	if #t == 0 then return nil end
	table.sort(t)
	return #t % 2 == 1 and t[(#t + 1) / 2] or math.floor((t[#t / 2] + t[#t / 2 + 1]) / 2)
end

-- Market prices: AHledger's current, 7-day and 30-day medians and 30-day
-- high, or the median of Auctionator's last 7 daily lows; plus the item's
-- usual listed units (median of Auctionator's last 7 days).
function FP.Market(itemID, dbKey)
	local lows, avail = FP.History(dbKey)
	-- usual listed units: FairPrice's record of AHledger's tables, else
	-- Auctionator's full-scan counts
	local usual, days, depthSrc = nil, 0, nil
	if FP.Depth then usual, days = FP.Depth.Usual(itemID) end
	if usual then
		depthSrc = "AHledger tables"
	else
		usual, days = medianOf(avail, 7), #avail
		depthSrc = usual and "Auctionator scans" or nil
	end
	if AHledgerAPI and AHledgerAPI.GetPrice then
		local p = AHledgerAPI.GetPrice(itemID)
		if p and (p.median or p.median7d or p.median30d) then
			return { current = p.median, m7 = p.median7d, m30 = p.median30d, hi30 = p.high30d,
				soldPerDay = p.soldPerDay, source = "AHledger", usualUnits = usual, days = days, depthSrc = depthSrc }
		end
	end
	local m7 = medianOf(lows, 7)
	if m7 then return { m7 = m7, source = "Auctionator history", usualUnits = usual, days = days, depthSrc = depthSrc } end
	return nil
end

-- Current listings by other players, cheapest first: { {price=, qty=}, ... }
function FP.CommodityBook(itemID)
	local book = {}
	local n = C_AuctionHouse.GetNumCommoditySearchResults(itemID) or 0
	for i = 1, n do
		local r = C_AuctionHouse.GetCommoditySearchResultInfo(itemID, i)
		if r and r.unitPrice then
			local qty = (r.quantity or 0) - (r.numOwnerItems or 0)
			if qty > 0 then book[#book + 1] = { price = r.unitPrice, qty = qty } end
		end
	end
	return book
end

function FP.ItemBook(itemKey)
	local book = {}
	local n = C_AuctionHouse.GetNumItemSearchResults(itemKey) or 0
	for i = 1, n do
		local r = C_AuctionHouse.GetItemSearchResultInfo(itemKey, i)
		local price = r and (r.buyoutAmount or r.bidAmount)
		if price and not r.containsOwnerItem then
			book[#book + 1] = { price = price, qty = r.quantity or 1 }
		end
	end
	table.sort(book, function(x, y) return x.price < y.price end)
	return book
end

local function durationHours(sale)
	local v = sale.Duration and sale.Duration.GetValue and tonumber(sale.Duration:GetValue())
	if v and v >= 1 and v <= 72 then return v end
	return 24
end

--[[ The FairPrice panel: its own small window docked to the right edge of
	the auction house (the sale frame has no room for more than a line). It
	shows a headline (price, sell chance, AHledger's verdict and pace),
	the details (median, listings, sales, notes) wrapped to fit, and the
	Undercut button. It belongs to the sale frame, so it hides with it. --]]
local function topFrame(f)
	if AuctionHouseFrame then return AuctionHouseFrame end
	local top = f
	while top.GetParent and top:GetParent() and top:GetParent() ~= UIParent do top = top:GetParent() end
	return top
end

local PANEL_WIDTH = 250
local function layoutPanel(sale)
	local panel = sale.FairPricePanel
	if not (panel and panel.SetHeight) then return end
	local h = 14 + 16 + 6
	if sale.FairPriceHead.GetStringHeight then h = h + (sale.FairPriceHead:GetStringHeight() or 14) end
	h = h + 6
	if sale.FairPriceText.GetStringHeight then h = h + (sale.FairPriceText:GetStringHeight() or 0) end
	h = h + 10 + 24 + 12
	panel:SetHeight(h)
end

local function reasonLine(sale)
	if sale.FairPriceText then return sale.FairPriceText, sale.FairPriceHead end
	local host = topFrame(sale)
	local panel = CreateFrame("Frame", nil, sale, "BackdropTemplate")
	panel:SetPoint("TOPLEFT", host, "TOPRIGHT", 2, -24)
	panel:SetWidth(PANEL_WIDTH)
	panel:SetHeight(140)
	if panel.SetBackdrop then
		panel:SetBackdrop({ bgFile = "Interface\\Tooltips\\UI-Tooltip-Background",
			edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border", tile = true, tileSize = 16, edgeSize = 16,
			insets = { left = 4, right = 4, top = 4, bottom = 4 } })
		panel:SetBackdropColor(0.05, 0.05, 0.08, 0.92)
		panel:SetBackdropBorderColor(0.4, 0.6, 0.8, 1)
	end
	if panel.SetClampedToScreen then panel:SetClampedToScreen(true) end
	if panel.SetFrameStrata then panel:SetFrameStrata("HIGH") end
	sale.FairPricePanel = panel

	local title = panel:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
	title:SetPoint("TOPLEFT", 12, -10)
	title:SetText("|cff66ccffFairPrice|r")

	local head = panel:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
	head:SetPoint("TOPLEFT", title, "BOTTOMLEFT", 0, -6)
	head:SetWidth(PANEL_WIDTH - 24)
	head:SetJustifyH("LEFT")
	head:SetWordWrap(true)
	sale.FairPriceHead = head

	local fs = panel:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
	fs:SetPoint("TOPLEFT", head, "BOTTOMLEFT", 0, -6)
	fs:SetWidth(PANEL_WIDTH - 24)
	fs:SetJustifyH("LEFT")
	fs:SetJustifyV("TOP")
	fs:SetWordWrap(true)
	sale.FairPriceText = fs

	local btn = CreateFrame("Button", nil, panel, "UIPanelButtonTemplate")
	btn:SetSize(PANEL_WIDTH - 24, 22)
	btn:SetPoint("BOTTOMLEFT", 12, 10)
	btn:SetText("Undercut")
	btn:SetScript("OnClick", function() FP.ToggleUndercut(sale) end)
	btn:SetScript("OnEnter", function(self) FP.UndercutTooltip(sale, self) end)
	btn:SetScript("OnLeave", function() if GameTooltip then GameTooltip:Hide() end end)
	sale.FairPriceButton = btn

	-- dim the text once the price is changed by hand or by clicking a listing
	local watcher = CreateFrame("Frame", nil, sale)
	watcher:SetScript("OnUpdate", function()
		if sale.FairPricePrice and sale.Price and sale.Price.GetAmount then
			local a = sale.Price:GetAmount() == sale.FairPricePrice and 1 or 0.4
			fs:SetAlpha(a); head:SetAlpha(a)
		end
		FP.UpdateUndercutButton(sale)
	end)
	return fs, head
end

local function pct(chance) return "|cffffffff" .. math.floor(chance * 100 + 0.5) .. "%|r sell chance" end
local function bright(text) return "|cffffffff" .. text .. "|r" end

-- 1c under the cheapest listing by someone else, held at the vendor floor.
function FP.UndercutPrice(ctx)
	local lowest
	for _, r in ipairs(ctx.book or {}) do
		if not lowest or r.price < lowest then lowest = r.price end
	end
	if not lowest then return nil end
	local price = lowest - 1
	local floorP = P.VendorFloor(ctx.vendorEach or 0, ctx.n or 1, ctx.deposit or 0)
	local held = false
	if price < floorP then price, held = floorP, true end
	local chance = (ctx.soldPerDay or ctx.learned)
		and P.SellChance(ctx.soldPerDay, ctx.hours, P.UnitsAhead(ctx.book, price), ctx.n, ctx.learned) or nil
	return price, chance, held, lowest
end

local function headline(sale)
	local ctx = sale.FairPriceCtx
	local text
	if ctx.undercut then
		text = "|cffffd200Undercut|r " .. bright(P.Money(ctx.undercut.price))
		if ctx.undercut.chance then text = text .. "\n" .. pct(ctx.undercut.chance) end
		text = text .. "\n|cff888888FairPrice was " .. P.Money(ctx.price) .. "|r"
	else
		text = "Post at " .. bright(P.Money(ctx.price))
		if ctx.chance then text = text .. "\n" .. pct(ctx.chance) end
		if ctx.verdictText then text = text .. "\n" .. ctx.verdictText end
	end
	sale.FairPriceHead:SetText(text)
	layoutPanel(sale)
end

-- Always clickable: it sets 1c under the cheapest listing by someone else,
-- even when that's above the price in the box (or goes back from an undercut).
function FP.UpdateUndercutButton(sale)
	local btn = sale.FairPriceButton
	if btn and not btn.fpUsable then
		btn.fpUsable = true
		btn:Enable()
	end
end

function FP.ToggleUndercut(sale)
	local ctx = sale.FairPriceCtx
	if not ctx then return end
	if ctx.undercut then
		ctx.undercut = nil
		sale:UpdateSalesPrice(ctx.price)
	else
		-- the listings as they are now, not as they were when the item was picked
		if ctx.rebook then
			local ok, fresh = pcall(ctx.rebook)
			if ok and type(fresh) == "table" and #fresh > 0 then ctx.book = fresh end
		end
		local price, chance, held, lowest = FP.UndercutPrice(ctx)
		if not price then say("nobody else has this listed - nothing to undercut") return end
		ctx.undercut = { price = price, chance = chance, held = held }
		sale:UpdateSalesPrice(price)
		local got = sale.Price:GetAmount()
		if held then
			say("undercut held at " .. P.Money(price) .. ": under that the vendor pays more (cheapest listing " .. P.Money(lowest) .. ")")
		else
			say("undercut: " .. P.Money(got) .. ", 1c under the cheapest listing by someone else (" .. P.Money(lowest) .. ")"
				.. (got ~= price and (" - the price box changed it from " .. P.Money(price)) or ""))
		end
	end
	sale.FairPricePrice = sale.Price:GetAmount()
	if sale.FairPriceButton then sale.FairPriceButton:SetText(ctx.undercut and "FairPrice" or "Undercut") end
	headline(sale)
end

function FP.UndercutTooltip(sale, owner)
	local ctx = sale.FairPriceCtx
	if not (ctx and GameTooltip) then return end
	GameTooltip:SetOwner(owner, "ANCHOR_RIGHT")
	if ctx.undercut then
		GameTooltip:SetText("Back to FairPrice's price")
		GameTooltip:AddLine(P.Money(ctx.price) .. (ctx.chance and (", " .. math.floor(ctx.chance * 100 + 0.5) .. "% sell chance") or ""), 1, 1, 1)
	else
		local price, chance, held, lowest = FP.UndercutPrice(ctx)
		GameTooltip:SetText("Undercut by 1c")
		if not price then
			GameTooltip:AddLine("Nobody else has any listed.", 1, 1, 1, true)
		else
			GameTooltip:AddLine("Post at " .. P.Money(price) .. (held and " (held at the vendor floor)" or (", 1c under " .. P.Money(lowest))), 1, 1, 1, true)
			if chance then
				GameTooltip:AddLine(math.floor(chance * 100 + 0.5) .. "% sell chance, vs "
					.. (ctx.chance and (math.floor(ctx.chance * 100 + 0.5) .. "%") or "?") .. " at " .. P.Money(ctx.price), 1, 1, 1, true)
			end
			local diff = (ctx.price - price) * (ctx.n or 1)
			if diff > 0 then GameTooltip:AddLine(P.Money(diff) .. " less for the stack if it sells", 1, 0.82, 0, true) end
			GameTooltip:AddLine("Worth it when lots of stock is listed under the median.", 0.6, 0.6, 0.6, true)
		end
	end
	GameTooltip:Show()
end

--[[ AHledger's own verdict, the rule its tooltip uses ("Auction it" when the
	median is at least 1.5x the vendor price; pace from units listed over
	units sold a day: fast < 1 day, steadily <= 3, slowly <= 14, else barely).
	FairPrice shows this verdict so the two never disagree. --]]
FP.AH_OVER_VENDOR = 1.5
function FP.AHledgerVerdict(itemID, vendorEach)
	local api = AHledgerAPI
	if not (api and api.GetPrice and itemID) then return nil end
	local ok, p = pcall(api.GetPrice, itemID)
	if not ok or type(p) ~= "table" then return nil end
	local median = tonumber(p.median)
	local vendor = tonumber(vendorEach)
	if vendor and vendor <= 0 then vendor = nil end
	local verdict
	if median and (not vendor or median >= vendor * FP.AH_OVER_VENDOR) then verdict = "auction"
	elseif vendor and (not median or median < vendor) then verdict = "vendor"
	elseif median then verdict = "either" end
	local pace
	local perDay, qty = tonumber(p.soldPerDay), tonumber(p.quantity) or 0
	if perDay then
		if qty <= 0 then pace = perDay >= 1 and "fast" or "barely"
		else
			local days = perDay > 0 and qty / perDay or nil
			if not days or days > 14 then pace = "barely"
			elseif days < 1 then pace = "fast"
			elseif days <= 3 then pace = "steady"
			else pace = "slow" end
		end
	end
	return verdict, pace
end

--[[ Does a stack of `count` meet FairPrice's sell speed minimum (the "too
	slow below ... sell chance" setting) over a `hours` auction (default 24)?
	Uses AHledger's sales a day and units listed (all counted as ahead of
	you), plus what FairPrice learned from your scans. Returns true/false and
	the chance, or nil when there's no sales data. BagSaver uses this. --]]
function FP.MeetsSellSpeed(itemID, count, hours)
	hours = hours or 24
	local api = AHledgerAPI
	local perDay, qty
	if api and api.GetPrice and itemID then
		local ok, p = pcall(api.GetPrice, itemID)
		if ok and type(p) == "table" then perDay, qty = tonumber(p.soldPerDay), tonumber(p.quantity) end
	end
	local learned
	if FP.Learn and FP.Learn.Rates then
		local ok, sold, inflow, hrs = pcall(FP.Learn.Rates, itemID)
		if ok and sold and hrs and hrs >= 0.25 then learned = { sold = sold, inflow = inflow or 0, hours = hrs } end
	end
	if not perDay and not learned then return nil end
	local chance = P.SellChance(perDay, hours, qty or 0, count or 1, learned)
	return chance * 100 >= (tonumber(cfg().minChance) or 20), chance
end

local PACE_TEXT = { fast = "|cff3ddc6asells fast|r", steady = "|cffededf2sells steadily|r",
	slow = "|cffffd23fsells slowly|r", barely = "|cff9d9d9dbarely sells|r" }

local VERDICT = {
	ok = "",
	slow = " · |cffffaa00slow seller, may expire|r",
	vendor = " · |cffff6060vendor it, the AH doesn't beat it|r",
}

function FP.Apply(sale, book, itemID, dbKeys)
	local c = cfg()
	if not c.enabled then return end
	local info = sale.itemInfo
	if not info or isEquipment(info) then
		if sale.FairPriceText then sale.FairPriceText:SetText("") end
		return
	end
	local undercut = sale.Price and sale.Price.GetAmount and sale.Price:GetAmount() or nil
	if undercut == 0 then undercut = nil end
	local market = FP.Market(itemID, dbKeys and dbKeys[1]) or {}
	if FP.Depth then
		local units = 0
		for _, r in ipairs(book) do units = units + (r.qty or 1) end
		FP.Depth.Add(itemID, units)
	end
	local median, mlabel, note = P.PickMedian(market, book, c)
	local soldPerDay, source = market.soldPerDay, market.source
	local learned
	if FP.Learn then
		local sold, inflow, hrs = FP.Learn.Rates(itemID)
		-- how busy the hours this auction will run usually are
		local factor = FP.Learn.WindowFactor(time(), durationHours(sale))
		if sold and hrs >= 0.25 then learned = { sold = sold * factor, inflow = inflow * factor, hours = hrs, factor = factor } end
		-- AHledger's estimate is a whole-day average: same adjustment
		if soldPerDay then soldPerDay = soldPerDay * factor end
	end
	local n = (sale.Quantity and sale.Quantity.GetNumber and sale.Quantity:GetNumber()) or 1
	if n < 1 then n = 1 end
	local okDep, deposit = pcall(sale.GetDeposit, sale)
	if not okDep or type(deposit) ~= "number" then deposit = 100 end
	local vendorEach = select(11, C_Item.GetItemInfo(info.itemLink)) or 0

	local price, res = P.Compute({
		median = median, book = book, n = n, deposit = deposit, vendorEach = vendorEach,
		soldPerDay = soldPerDay, hours = durationHours(sale), undercutPrice = undercut, medianLabel = mlabel,
		learned = learned,
		settings = c,
	})
	FP.last = { item = info.itemLink, price = price, res = res, median = median, source = source, label = mlabel,
		usual = market.usualUnits, days = market.days, depthSrc = market.depthSrc, learned = learned,
		soldPerDay = soldPerDay, n = n, deposit = deposit, listings = #book,
		ahVerdict = (FP.AHledgerVerdict(itemID, vendorEach)) }
	local fs, head = reasonLine(sale)
	if not price then
		sale.FairPriceCtx = nil
		head:SetText("|cffaaaaaa" .. (res and res.reason or "no data") .. "|r")
		fs:SetText("")
		layoutPanel(sale)
		if sale.FairPriceButton then sale.FairPriceButton.fpUsable = nil; FP.UpdateUndercutButton(sale) end
		return
	end

	sale:UpdateSalesPrice(price)
	sale.FairPricePrice = sale.Price:GetAmount()
	local verdictText
	local ahVerdict, ahPace = FP.AHledgerVerdict(itemID, vendorEach)
	if ahVerdict then
		-- AHledger's verdict and pace, word for word
		local pace = ahPace and (" · " .. PACE_TEXT[ahPace]) or ""
		if ahVerdict == "auction" then
			verdictText = "|cff3ddc6aAuction it|r" .. pace
		elseif ahVerdict == "vendor" then
			verdictText = "|cffffd23fVendor it|r" .. pace
		else
			verdictText = "|cffededf2Auction or vendor|r" .. pace
		end
	end
	sale.FairPriceCtx = {
		price = price, chance = res.chance, verdictText = verdictText,
		book = book, soldPerDay = soldPerDay, learned = learned, hours = durationHours(sale),
		n = n, deposit = deposit, vendorEach = vendorEach, rebook = sale.FairPriceRebook,
	}
	headline(sale)
	local detail = res.reason
	if not ahVerdict and VERDICT[res.verdict] and VERDICT[res.verdict] ~= "" then detail = detail .. VERDICT[res.verdict] end
	if note then detail = detail .. "\n|cffffd200" .. note .. "|r" end
	if source == "AHledger" and AHledgerAPI and AHledgerAPI.CREDIT then
		detail = detail .. "\n|cff888888" .. AHledgerAPI.CREDIT .. "|r"
	end
	fs:SetText((detail:gsub(" · ", "\n")))
	layoutPanel(sale)
	local btn = sale.FairPriceButton
	if btn then
		btn:SetText("Undercut")
		btn.fpUsable = nil
		FP.UpdateUndercutButton(sale)
	end
end

local function afterCommodity(sale, itemID)
	if not sale.itemInfo then return end
	local keys = Auctionator.Utilities.DBKeyFromBrowseResult({ itemKey = C_AuctionHouse.MakeItemKey(itemID) })
	sale.FairPriceRebook = function() return FP.CommodityBook(itemID) end
	local ok, err = pcall(FP.Apply, sale, FP.CommodityBook(itemID), itemID, keys)
	if not ok then say("error: " .. tostring(err)) end
end

local function afterItem(sale, itemKey)
	if not sale.itemInfo then return end
	local keys = Auctionator.Utilities.DBKeyFromBrowseResult({ itemKey = itemKey })
	sale.FairPriceRebook = function() return FP.ItemBook(itemKey) end
	local ok, err = pcall(FP.Apply, sale, FP.ItemBook(itemKey), itemKey.itemID, keys)
	if not ok then say("error: " .. tostring(err)) end
end

-- Hook the mixin (frames made later get it) and any sale frame made already.
local hookedMixin = false
local function hookTable(t)
	if t.FairPriceHooked then return end
	t.FairPriceHooked = true
	hooksecurefunc(t, "ProcessCommodityResults", afterCommodity)
	hooksecurefunc(t, "ProcessItemResults", afterItem)
end

function FP.Install()
	local mixin = AuctionatorSaleItemMixin
	if not mixin or not mixin.ProcessCommodityResults then return false end
	if not hookedMixin then
		hookTable(mixin)
		hookedMixin = true
	end
	local f = EnumerateFrames()
	while f do
		if f.ProcessCommodityResults and f.UpdateSalesPrice and f.Price and f.Quantity
			and not f.FairPriceHooked then
			hookTable(f)
		end
		f = EnumerateFrames(f)
	end
	return true
end

local ev = CreateFrame("Frame")
ev:RegisterEvent("PLAYER_LOGIN")
ev:RegisterEvent("AUCTION_HOUSE_SHOW")
ev:SetScript("OnEvent", function(_, event)
	cfg()
	if event == "AUCTION_HOUSE_SHOW" then
		C_Timer.After(0.5, FP.Install)
	else
		FP.Install()
	end
end)

SLASH_FAIRPRICE1 = "/fp"
SLASH_FAIRPRICE2 = "/fairprice"
SlashCmdList.FAIRPRICE = function(msg)
	local c = cfg()
	local cmd, arg = (msg or ""):lower():match("^%s*(%S*)%s*(.-)%s*$")
	if cmd == "mode" and (arg == "market" or arg == "undercut") then
		c.mode = arg
		say("mode " .. arg)
	elseif cmd == "lean" then
		local v = arg == "on" and c.leanOnValue or arg == "off" and 0 or tonumber(arg)
		if v and v >= 0 and v <= 10 then
			c.lean = v
			if v > 0 then c.leanOnValue = v end
			say(v > 0 and ("lean under median " .. v .. "%") or "lean under median off")
		else
			say("/fp lean on|off|<0-10>")
		end
	elseif cmd == "maxunder" and tonumber(arg) then
		c.maxUnder = math.max(0, math.min(90, tonumber(arg)))
		say("never more than " .. c.maxUnder .. "% under the median")
	elseif cmd == "on" or cmd == "off" then
		c.enabled = cmd == "on"
		say(c.enabled and "on" or "off - Auctionator prices as before")
	elseif cmd == "options" or cmd == "config" then
		if FP.OpenOptions then FP.OpenOptions() end
	elseif cmd == "depth" then
		local d = FairPriceDepthDB or {}
		local days = 0
		for _ in pairs(d.days or {}) do days = days + 1 end
		say("listing depth: " .. days .. " day(s) recorded, last AHledger table "
			.. (d.lastUpdated and date("%m/%d %H:%M", d.lastUpdated) or "none yet")
			.. ". Needs 2 days before the thin-market rule uses it.")
		if FP.Depth then
			local ok, n = FP.Depth.SampleAHledger()
			if ok then say("recorded " .. n .. " items from AHledger's current table") end
		end
	elseif cmd == "roll" then
		if arg == "on" or arg == "off" then FP.Config().lootRollMarker = (arg == "on") end
		say("loot roll upgrade marker " .. (FP.Config().lootRollMarker == false and "off" or "on") .. " - /fp roll on|off")
		if FP.LootRoll then pcall(FP.LootRoll.UpdateAll) end
	elseif cmd == "greens" then
		-- random-stat greens: read the auction house's full listing now, then list them
		local G = FP.Gear
		if not G then return end
		G.OnReplicate(true)
		local store = G.SuffixStore()
		local d = store.diag
		if d then
			say(string.format("last read: %d listings, %d green gear listings read, %d with random stats (%d kinds), %d without, %d still loading%s",
				d.listings or 0, d.greens or 0, d.suffixed or 0, d.kinds or 0, d.noSuffix or 0, d.loading or 0, d.error and (" - error: " .. d.error) or ""))
		end
		local list = {}
		for _, u in ipairs(G.last and G.last.list or {}) do if u.suffix then list[#list + 1] = u end end
		table.sort(list, function(x, y) return x.gain > y.gain end)
		if #list == 0 then
			say("no random-stat green upgrades scored yet. They're read from a full auction house scan (AHledger scans when you open it, at most every 15 minutes), then /fp gear scores them")
		else
			say(#list .. " random-stat green upgrades (also in the gear panel under Type: Random-stat greens):")
			for i = 1, math.min(15, #list) do
				local u = list[i]
				say(string.format("  %s  +%.1f for %s", u.link or ("item " .. u.id), u.gain, P.Money(u.price or 0)))
			end
		end
	elseif cmd == "gear" then
		if not FP.Gear then return end
		local lv = arg:match("^levels%s+(%d+)$")
		local mx = arg:match("^max%s+(%d+)$")
		if mx then
			c.gearWatchMax = math.min(100, tonumber(mx))
			say("AHledger watchlist: at most " .. c.gearWatchMax .. " gear upgrades")
		elseif lv then
			local v = FP.Gear.SetLevelsAhead(tonumber(lv))
			say("gear upgrades up to " .. v .. " level(s) above yours")
		elseif arg:match("^type") then
			local want = arg:match("^type%s+(%S+)")
			local keys = {}
			for _, f in ipairs(FP.WatchPanel and FP.WatchPanel.FILTERS or {}) do
				keys[#keys + 1] = f.key
				if want and f.key == want then c.panelFilter = want end
			end
			say("gear type: " .. tostring(c.panelFilter or "all") .. " (" .. table.concat(keys, ", ") .. "). Applies to /fp gear and the gear value panel.")
		elseif arg:match("^scale") then
			local want = arg:match("^scale%s+(%S+)")
			if want == "pawn" or want == "fairprice" then
				FP.Gear.SetClassSetting("gearScale", want)
				FP.Gear.ResetWeights()
			end
			pcall(FP.Gear.SyncPawn)
			local _, source, unit = FP.Gear.ActiveWeights()
			say("gear is scored with " .. source .. " (gains in " .. unit .. "). Hunters and paladins: /fp gear scale fairprice|pawn")
		elseif arg:match("^hitbonus") then
			local n = tonumber(arg:match("^hitbonus%s+(%S+)"))
			if n and n >= 0 and n <= 20 then FP.Gear.SetClassSetting("gearHitBonus", n); FP.Gear.ResetHit(); pcall(FP.Gear.SyncPawn) end
			say(string.format("hit from outside your gear (racials, talents): %s%%. Set it to your character sheet's Hit Chance minus the hit on your gear: /fp gear hitbonus <n>",
				tonumber(FP.Gear.ClassSetting("gearHitBonus")) or 0))
		elseif arg:match("^hitcap") then
			local n = tonumber(arg:match("^hitcap%s+(%S+)"))
			if n and n >= 0 and n <= 30 then FP.Gear.SetClassSetting("gearHitCap", n); FP.Gear.ResetHit(); pcall(FP.Gear.SyncPawn) end
			local st = FP.Gear.HitState()
			say(string.format("hit target %s%% (counting %.1f%%: %.1f%% from gear, %.1f%% from /fp gear hitbonus): hit counts up to it, nothing past it. "
				.. "/fp gear hitcap <n> - 5 = mobs your level, 8 = bosses 3 levels up", FP.Gear.HitCap(), st.total, st.gear, st.bonus or 0))
			if st.hidden then say("the game hides your total hit from addons, so set any hit from racials or talents with /fp gear hitbonus <n>") end
		elseif arg == "debug" then
			local names = { [1]="head", [2]="neck", [3]="shoulder", [5]="chest", [6]="waist", [7]="legs", [8]="feet", [9]="wrist",
				[10]="hands", [11]="ring 1", [12]="ring 2", [13]="trinket 1", [14]="trinket 2", [15]="back", [16]="main hand", [17]="off hand", [18]="ranged" }
			for slot = 1, 18 do
				if names[slot] then
					local link = GetInventoryItemLink("player", slot)
					local st = FP.Gear.EquippedStats(slot)
					if link then
						local sc = st and FP.Gear.Score(st, FP.Gear.HitRoom({ slot }))
						say(string.format("%s: %s %s", names[slot], link, st and string.format("scores %.1f", sc) or "|cffff6060Pawn can't read it right now|r"))
					end
				end
			end
		elseif arg == "dualwield" then
			c.gearDualWield = c.gearDualWield == false
			say("dual-wield pairs in the gear watch: " .. (c.gearDualWield and "on" or "off")
				.. (FP.Gear.DualWieldKnown() and "" or " (you don't know Dual Wield yet: pairs show once your level range reaches 20)"))
		elseif arg == "watch" then
			c.gearWatch = c.gearWatch == false
			say("keep AHledger's watchlist in step with gear upgrades: " .. (c.gearWatch and "on" or "off"))
		elseif arg == "alerts" then
			c.gearAlerts = not (c.gearAlerts ~= false)
			say("gear deal alerts " .. (c.gearAlerts and "on" or "off"))
		else
			local ok, err = pcall(FP.Gear.Print, tonumber(arg) or 8)
			if not ok then say("gear error: " .. tostring(err)) end
		end
	elseif cmd == "pawn" then
		local c = FP.Config()
		if arg == "on" or arg == "off" then c.pawnMatch = arg == "on" end
		local ok = FP.Gear.SyncPawn()
		if FP.Gear.PawnShouldMatch() then
			say(ok and string.format("Pawn now uses " .. FP.Gear.OwnList().source .. " (scale \"" .. FP.Gear.OwnList().label .. "\"); its own scales for your class are hidden. Hit is worth %.1f per 1%% in Pawn right now (%.1f%% left to your %s%% target). /fp pawn off to undo",
				FP.Gear.pawnHitWeight or 0, math.max(0, FP.Gear.HitRoom()), FP.Gear.HitCap())
				or "Pawn isn't loaded yet - it'll switch to FairPrice's list once it is")
		else
			say("Pawn uses its own scales" .. (c.pawnMatch == false and ". /fp pawn on to make it match FairPrice" or " (FairPrice is using Pawn's scale, or it has no list of its own for your class and talents)"))
		end
	elseif cmd == "diag" then
		if FP.Diag then FP.Diag.Slash(arg)
		else say("the diagnostic file isn't loaded: the game only loads new addon files on a full restart, not /reload") end
	elseif cmd == "itemlog" then
		c.itemLog = c.itemLog == false
		say("item data loading log: " .. (c.itemLog and "on" or "off"))
	elseif cmd == "panel" and arg == "debug" then
		if FP.WatchPanel then FP.WatchPanel.Debug()
		else say("the panel's file isn't loaded: the game only loads new addon files on a full restart, not /reload") end
	elseif cmd == "panel" then
		c.watchPanel = c.watchPanel == false
		say("gear value panel beside AHledger's watchlist: " .. (c.watchPanel and "on" or "off"))
	elseif cmd == "reload" then
		c.reloadPopup = c.reloadPopup == false
		say("Reload button after closing the auction house: " .. (c.reloadPopup and "on" or "off"))
	elseif cmd == "rescan" then
		c.autoRescan = c.autoRescan == false
		say("rescan every 15 minutes while the auction house is open: " .. (c.autoRescan and "on" or "off"))
	elseif cmd == "learn" then
		local d = FairPriceLearnDB or {}
		local n = 0
		for _ in pairs(d.items or {}) do n = n + 1 end
		local slots, hours = FP.Learn.Coverage()
		say("learned from " .. (d.pairs or 0) .. " scan pair(s), " .. n .. " items. Weekly pattern: "
			.. slots .. " of 168 hour slots, " .. math.floor(hours + 0.5) .. " h observed. Last scan used: "
			.. (d.lastTs and date("%m/%d %H:%M", d.lastTs) or "none"))
		if FP.Learn and FP.Learn.ProcessNew(function(pairs_, items)
			say("processed " .. pairs_ .. " new scan pair(s), " .. items .. " items")
		end) then say("processing new AHledger scans...") end
	elseif cmd == "last" then
		local l = FP.last
		if not l then say("nothing priced yet this session") return end
		say(tostring(l.item) .. ": " .. (l.price and P.Money(l.price) or "none") .. ", median "
			.. (l.median and P.Money(l.median) or "?") .. " (" .. tostring(l.label) .. ", " .. tostring(l.source) .. "), sold/day "
			.. tostring(l.soldPerDay) .. ", stack " .. l.n .. ", deposit " .. P.Money(l.deposit)
			.. ", " .. l.listings .. " listings, AHledger verdict " .. tostring(l.ahVerdict)
			.. ", usual listed " .. (l.usual and math.floor(l.usual + 0.5) or "unknown") .. " (" .. tostring(l.days) .. " days, "
			.. tostring(l.depthSrc or "no depth history") .. ")")
		if l.learned then
			say(string.format("learned from your scans (%.1f h): %.0f sold/h, %.0f posted under median/h over this auction's hours (x%.2f for time of week)",
				l.learned.hours, l.learned.sold, l.learned.inflow, l.learned.factor or 1))
		end
	else
		say((c.enabled and "on" or "off") .. ", mode " .. c.mode .. ", lean "
			.. (c.lean > 0 and (c.lean .. "%") or "off") .. ", max " .. c.maxUnder .. "% under median"
			.. ", median from " .. (AHledgerAPI and "AHledger" or "Auctionator history"))
		say("/fp mode market|undercut, /fp lean on|off|<0-10>, /fp maxunder <n>, /fp on|off, /fp last, /fp depth, /fp learn, /fp gear [type <t>|scale fairprice|pawn|hitcap <n>|hitbonus <n>|debug|watch|alerts|dualwield|levels <n>|max <n>], /fp rescan, /fp reload, /fp panel, /fp itemlog, /fp pawn [on|off], /fp diag [now|mark <note>|chat|on|off|clear], /fp options")
	end
end
