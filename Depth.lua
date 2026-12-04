--[[
	FairPrice listing depth: how many units of each item are normally listed,
	for the thin-market rule (under 25% / 50% of usual).

	Built from AHledger's price table, so Auctionator's full scan isn't needed:
	each new table (AHledger sync refreshes it; the game loads it at login or
	/reload) gives the units listed for every item on your market. FairPrice
	also records the units it sees whenever you price an item. It keeps a daily
	average per item for 7 days; "usual" is the median of those days.

	Saved in FairPriceDepthDB: { lastUpdated = n, days = { [day] = { sum = {[id]=n}, cnt = {[id]=n} } } }
--]]

local FP = FairPrice
local D = {}
FP.Depth = D

D.KEEP_DAYS = 7

local function today() return math.floor(time() / 86400) end

local function db()
	FairPriceDepthDB = FairPriceDepthDB or {}
	FairPriceDepthDB.days = FairPriceDepthDB.days or {}
	return FairPriceDepthDB
end

local function prune()
	local d, cut = db(), today() - D.KEEP_DAYS
	for day in pairs(d.days) do
		if tonumber(day) <= cut then d.days[day] = nil end
	end
end

function D.Add(itemID, units, day)
	if not itemID or not units or units < 0 then return end
	day = day or today()
	local d = db()
	local bucket = d.days[day]
	if not bucket then
		bucket = { sum = {}, cnt = {} }
		d.days[day] = bucket
	end
	bucket.sum[itemID] = (bucket.sum[itemID] or 0) + units
	bucket.cnt[itemID] = (bucket.cnt[itemID] or 0) + 1
end

-- Median of the item's daily average units over the kept days. Needs 2 days.
function D.Usual(itemID)
	local means = {}
	for _, bucket in pairs(db().days) do
		local c = bucket.cnt[itemID]
		if c and c > 0 then means[#means + 1] = bucket.sum[itemID] / c end
	end
	if #means < 2 then return nil, #means end
	table.sort(means)
	local m = #means % 2 == 1 and means[(#means + 1) / 2] or (means[#means / 2] + means[#means / 2 + 1]) / 2
	return m, #means
end

-- The raw table text AHledger is using for this market (sync file, else an
-- in-game import). Not the seed that ships with the addon: it's old.
local function tableText(market)
	local src = AHledgerData and AHledgerData[market]
	local imp = AHledgerDB and AHledgerDB.tables and AHledgerDB.tables[market]
	local best
	if src and src.text then best = src end
	if imp and imp.text and (not best or (imp.updated or 0) > (best.updated or 0)) then best = imp end
	return best and best.text, best and best.updated
end

-- Records every item's units from AHledger's table, once per new table.
function D.SampleAHledger()
	if not (AHledgerAPI and AHledgerAPI.GetMarket) then return false, "no AHledger" end
	local market = AHledgerAPI.GetMarket()
	if not market then return false, "no market" end
	local text, updated = tableText(market)
	if not text then return false, "no table" end
	local d = db()
	if d.lastUpdated == updated and d.lastMarket == market then return false, "already sampled" end
	local day = updated and math.floor(updated / 86400) or today()
	if day <= today() - D.KEEP_DAYS then return false, "table too old" end
	local n = 0
	for line in text:gmatch("[^\n;]+") do
		local id, qty = line:match("^(%d+):%d*:%d*:(%d*)")
		if id then
			D.Add(tonumber(id), tonumber(qty) or 0, day)
			n = n + 1
		end
	end
	d.lastUpdated, d.lastMarket = updated, market
	prune()
	return true, n
end

local f = CreateFrame("Frame")
f:RegisterEvent("PLAYER_LOGIN")
f:SetScript("OnEvent", function(self)
	self:UnregisterAllEvents()
	-- after AHledger has settled in
	C_Timer.After(15, function()
		local ok, err = pcall(D.SampleAHledger)
		if not ok then print("|cff66ccffFairPrice|r: depth sample error: " .. tostring(err)) end
	end)
end)
