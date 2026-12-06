--[[
	FairPrice options panel (Esc > Options > AddOns > FairPrice, or /fp options).
	Same settings as the slash commands.
--]]

local FP = FairPrice
local panel

local function cfg() return FP.Config() end

local function check(parent, y, label, tip, get, set)
	local b = CreateFrame("CheckButton", nil, parent, "UICheckButtonTemplate")
	b:SetPoint("TOPLEFT", 16, y)
	local text = b.Text or b.text
	if not text then
		text = b:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
		text:SetPoint("LEFT", b, "RIGHT", 2, 0)
	end
	text:SetText(label)
	b:SetScript("OnClick", function(self) set(self:GetChecked() and true or false); parent.refresh() end)
	b:SetScript("OnEnter", function(self)
		GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
		GameTooltip:SetText(label, 1, 1, 1)
		GameTooltip:AddLine(tip, nil, nil, nil, true)
		GameTooltip:Show()
	end)
	b:SetScript("OnLeave", function() GameTooltip:Hide() end)
	b.sync = function() b:SetChecked(get()) end
	return b
end

-- label, value, and -/+ buttons (no slider template, which differs between clients)
local function stepper(parent, y, label, tip, lo, hi, get, set, fmt)
	local f = CreateFrame("Frame", nil, parent)
	f:SetPoint("TOPLEFT", 20, y)
	-- 250 (label) + 24 (-) + 10 + 46 (value) + 6 + 24 (+): the tooltip area ends at the + button
	f:SetSize(360, 24)
	local text = f:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
	text:SetPoint("LEFT", 0, 0)
	text:SetText(label)
	local minus = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
	minus:SetSize(24, 22)
	minus:SetPoint("LEFT", 250, 0)
	minus:SetText("-")
	-- the value: type a number (Enter or click away to apply), or use - and +
	local value = CreateFrame("EditBox", nil, f, "InputBoxTemplate")
	value:SetSize(46, 20)
	value:SetPoint("LEFT", minus, "RIGHT", 10, 0)
	value:SetAutoFocus(false)
	if value.SetJustifyH then value:SetJustifyH("CENTER") end
	if value.SetMaxLetters then value:SetMaxLetters(5) end
	local plus = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
	plus:SetSize(24, 22)
	plus:SetPoint("LEFT", value, "RIGHT", 6, 0)
	plus:SetText("+")
	local function bump(d)
		local v = math.max(lo, math.min(hi, (get() or lo) + d))
		set(v)
		parent.refresh()
	end
	local function typed(self)
		local n = tonumber(((self:GetText() or ""):match("%-?%d+%.?%d*")))
		if n then set(math.max(lo, math.min(hi, math.floor(n + 0.5)))) end
		self:ClearFocus()
		parent.refresh()
	end
	value:SetScript("OnEnterPressed", typed)
	value:SetScript("OnEditFocusLost", function(self) if not self.fpSyncing then typed(self) end end)
	value:SetScript("OnEscapePressed", function(self) self.fpSyncing = true; self:ClearFocus(); self.fpSyncing = false; parent.refresh() end)
	minus:SetScript("OnClick", function() bump(-1) end)
	plus:SetScript("OnClick", function() bump(1) end)
	f:EnableMouse(true)
	local function showTip()
		GameTooltip:SetOwner(f, "ANCHOR_RIGHT")
		GameTooltip:SetText(label, 1, 1, 1)
		GameTooltip:AddLine(tip, nil, nil, nil, true)
		GameTooltip:Show()
	end
	local function hideTip() GameTooltip:Hide() end
	-- the buttons and the value box catch the mouse too: same tooltip on them
	for _, w in ipairs({ f, minus, value, plus }) do
		if w.HookScript then
			w:HookScript("OnEnter", showTip)
			w:HookScript("OnLeave", hideTip)
		else
			w:SetScript("OnEnter", showTip)
			w:SetScript("OnLeave", hideTip)
		end
	end
	f.sync = function(enabled)
		if not (value.HasFocus and value:HasFocus()) then value:SetText(fmt(get())) end
		if value.SetEnabled then value:SetEnabled(enabled ~= false) end
		minus:SetEnabled(enabled ~= false)
		plus:SetEnabled(enabled ~= false)
		text:SetAlpha(enabled == false and 0.5 or 1)
	end
	return f
end

local function build()
	panel = CreateFrame("Frame")
	panel.name = "FairPrice"

	local title = panel:CreateFontString(nil, "ARTWORK", "GameFontNormalLarge")
	title:SetPoint("TOPLEFT", 16, -16)
	title:SetText("FairPrice")
	local sub = panel:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
	sub:SetPoint("TOPLEFT", title, "BOTTOMLEFT", 0, -6)
	sub:SetWidth(560)
	sub:SetJustifyH("LEFT")
	sub:SetText("Prices Auctionator's sell box from the 7-day median, the listings ahead of you and how fast the item sells. "
		.. "It never posts below what the vendor pays or too far under the median. Gear is left to Auctionator.")

	local controls = {}
	local function add(c) controls[#controls + 1] = c; return c end

	add(check(panel, -70, "Enable FairPrice",
		"Off: Auctionator prices items exactly as it did before.",
		function() return cfg().enabled end, function(v) cfg().enabled = v end))

	add(check(panel, -100, "Plain undercut mode",
		"Use Auctionator's undercut instead of market pricing. FairPrice still keeps the price above the vendor floor and the max-under-median limit.",
		function() return cfg().mode == "undercut" end, function(v) cfg().mode = v and "undercut" or "market" end))

	local leanBox = add(check(panel, -130, "Lean under the median",
		"When FairPrice would post at the median, post a little under it so your auction sits in front of the median listings, and break close calls toward the cheaper, faster-selling price. Fewer expired auctions for a few percent of the sale.",
		function() return (cfg().lean or 0) > 0 end,
		function(v) local c = cfg(); c.lean = v and (c.leanOnValue or 3) or 0 end))

	local leanAmt = add(stepper(panel, -162, "Lean amount",
		"How far under the median to post when leaning (1-10%).", 1, 10,
		function() return cfg().leanOnValue or 1 end,
		function(v) local c = cfg(); c.leanOnValue = v; if (c.lean or 0) > 0 then c.lean = v end end,
		function(v) return v .. "%" end))

	add(stepper(panel, -196, "Never more than ... under the median",
		"FairPrice won't follow someone dumping cheap stock further than this below the median.", 0, 90,
		function() return cfg().maxUnder end, function(v) cfg().maxUnder = v end,
		function(v) return v .. "%" end))

	add(stepper(panel, -230, "Too slow below ... sell chance",
		"A warning only: below this chance of selling per listing, FairPrice says the item may expire. (BagSaver also uses it as its sell speed minimum.)", 1, 90,
		function() return cfg().minChance end, function(v) cfg().minChance = v end,
		function(v) return v .. "%" end))

	add(stepper(panel, -264, "Aim for at least ... sell chance",
		"FairPrice prices low enough (under the listings ahead of you) that the stack has at least this chance to sell before the auction ends, "
		.. "from the sales per day. It never goes further under the median than the limit above. 0% turns this off.", 0, 99,
		function() return cfg().targetChance or 90 end, function(v) cfg().targetChance = v end,
		function(v) return v == 0 and "off" or (v .. "%") end))

	add(stepper(panel, -298, "Gear: levels above yours",
		"The gear watch (and the AHledger watchlist entries it keeps) includes upgrades up to this many levels above your level.", 0, 10,
		function() return FP.Gear and FP.Gear.LevelsAhead and FP.Gear.LevelsAhead() or tonumber(cfg().gearLevelsAhead) or 3 end, function(v)
			if FP.Gear and FP.Gear.SetLevelsAhead then FP.Gear.SetLevelsAhead(v) else cfg().gearLevelsAhead = v end
		end,
		function(v) return "+" .. v end))

	-- gear types to leave out, for this class
	local y = -334
	local G = FP.Gear
	local types = G and G.ExcludableForClass and G.ExcludableForClass() or {}
	if #types > 0 then
		local head = panel:CreateFontString(nil, "ARTWORK", "GameFontNormal")
		head:SetPoint("TOPLEFT", 16, y)
		local className = UnitClass and UnitClass("player") or "your class"
		head:SetText("Gear finder: leave out (" .. className .. ")")
		y = y - 20
		local COLS, COLW, ROWH = 3, 190, 24
		for i, t in ipairs(types) do
			local b = CreateFrame("CheckButton", nil, panel, "UICheckButtonTemplate")
			b:SetSize(24, 24)
			b:SetPoint("TOPLEFT", 16 + ((i - 1) % COLS) * COLW, y - math.floor((i - 1) / COLS) * ROWH)
			local text = b.Text or b.text
			if not text then
				text = b:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
				text:SetPoint("LEFT", b, "RIGHT", 2, 0)
			end
			text:SetText(t.label)
			b:SetScript("OnClick", function(self) G.SetExcluded(t.key, self:GetChecked() and true or false) end)
			b:SetScript("OnEnter", function(self)
				GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
				GameTooltip:SetText("Leave out " .. t.label:lower(), 1, 1, 1)
				GameTooltip:AddLine("Checked: never shown as an upgrade in the gear panel (All gear included), the AHledger watchlist or the loot roll marker. "
					.. "For this class only. The list updates right away.", nil, nil, nil, true)
				GameTooltip:Show()
			end)
			b:SetScript("OnLeave", function() GameTooltip:Hide() end)
			b.sync = function() b:SetChecked(G.ExcludedSet()[t.key] == true) end
			add(b)
		end
		y = y - math.ceil(#types / COLS) * ROWH - 12
	end

	local rules = panel:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
	rules:SetPoint("TOPLEFT", 16, y)
	rules:SetWidth(560)
	rules:SetJustifyH("LEFT")
	rules:SetText("Which median (fit on 5 days of AHledger history for every item on RP-PvP Alliance US): "
		.. "the current median, because drops stick; most of a spike fades, so spikes blend toward the 7-day median; "
		.. "when far fewer units are listed than usual, it leans on the 7-day median too; with nothing listed, the 7-day median.")

	local src = panel:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
	src:SetPoint("TOPLEFT", rules, "BOTTOMLEFT", 0, -10)
	src:SetWidth(560)
	src:SetJustifyH("LEFT")

	panel.refresh = function()
		for _, c in ipairs(controls) do
			if c == leanAmt then c.sync((cfg().lean or 0) > 0) else c.sync() end
		end
		src:SetText(AHledgerAPI and ("Median and sales speed: AHledger. " .. (AHledgerAPI.CREDIT or ""))
			or "Median: Auctionator's price history (install AHledger for sales speed).")
	end
	panel:SetScript("OnShow", panel.refresh)

	if Settings and Settings.RegisterCanvasLayoutCategory then
		local cat = Settings.RegisterCanvasLayoutCategory(panel, panel.name)
		Settings.RegisterAddOnCategory(cat)
		FP.settingsCategory = cat
	elseif InterfaceOptions_AddCategory then
		InterfaceOptions_AddCategory(panel)
	end
end

function FP.OpenOptions()
	if not panel then build() end
	local cat = FP.settingsCategory
	if Settings and Settings.OpenToCategory and cat then
		Settings.OpenToCategory(cat.GetID and cat:GetID() or cat.ID)
	elseif InterfaceOptionsFrame_OpenToCategory then
		InterfaceOptionsFrame_OpenToCategory(panel)
		InterfaceOptionsFrame_OpenToCategory(panel)
	end
end

local f = CreateFrame("Frame")
f:RegisterEvent("PLAYER_LOGIN")
f:SetScript("OnEvent", function(self)
	if not panel then pcall(build) end
	self:UnregisterAllEvents()
end)
