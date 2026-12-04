--[[
	FairPrice learning from AHledger's own scans.

	AHledger keeps your last 3 full scans per realm (every listing: item, stack,
	buyout, time left). Comparing two scans in a row, and assuming buyers take
	the cheapest units first, tells what happened to every listing that went:
	- bought: gone from the bottom of the price list (or a stack that shrank)
	- reposted: the same stack came back cheaper (an undercut, not a sale)
	- cancelled: gone while cheaper units are still listed
	- expired: as cancelled, but it had under 30 minutes left
	and how many new units were posted at or under the item's median.

	Two things are kept apart:
	- Each item's level: sales and new undercutting units per hour, adjusted
	  for when they were seen (an hour at peak counts less than a quiet one).
	  Half-life 7 days, so a whole week weighs in but a changing market still
	  shows.
	- The market's weekly pattern: sales by day of week and hour (168 slots),
	  pooled over every stackable item. Half-life 28 days, so it builds up over
	  weeks. Slots with too little data fall back to the hour of day, then to 1.
	The sell chance multiplies an item's level by the pattern over the hours
	the auction will run.

	Saved in FairPriceLearnDB.
--]]

local FP = FairPrice
local L = {}
FP.Learn = L

L.HALF_LIFE = 7 * 24 * 3600         -- item levels
L.PATTERN_HALF_LIFE = 28 * 24 * 3600 -- weekly pattern
L.MIN_SLOT_HOURS = 0.5               -- data a slot needs before it's used
L.MAX_GAP = 6 * 3600    -- don't compare scans further apart than this
L.SLICE = 4000          -- listings parsed per frame

local function db()
	FairPriceLearnDB = FairPriceLearnDB or {}
	local d = FairPriceLearnDB
	d.items = d.items or {}
	d.week = d.week or {}   -- [dow*24+hour] = { h, sold, t }
	d.hourly = nil         -- replaced by week
	d.pairs = d.pairs or 0
	return d
end

-- itemID -> { "stack:unit" -> { n = count, tl = lowest time left } }, plus per-item list of units for the median
local function parseScan(data, yield)
	local items = {}
	local k = 0
	for id, stack, buyout, _, tl in data:gmatch("(%d+):(%d+):(%d+):(%d+):(%d+)") do
		stack, buyout = tonumber(stack), tonumber(buyout)
		if stack > 0 and buyout > 0 then
			id = tonumber(id)
			local it = items[id]
			if not it then it = { keys = {}, maxStack = 0 } items[id] = it end
			local unit = math.floor(buyout / stack + 0.5)
			local key = stack .. ":" .. unit
			local e = it.keys[key]
			tl = tonumber(tl)
			if e then
				e.n = e.n + 1
				if tl < e.tl then e.tl = tl end
			else
				it.keys[key] = { n = 1, tl = tl, stack = stack, unit = unit }
			end
			if stack > it.maxStack then it.maxStack = stack end
		end
		k = k + 1
		if yield and k % L.SLICE == 0 then yield() end
	end
	return items
end

local function itemMedian(keys)
	local list, total = {}, 0
	for _, e in pairs(keys) do
		list[#list + 1] = e
		total = total + e.stack * e.n
	end
	if total == 0 then return nil end
	table.sort(list, function(x, y) return x.unit < y.unit end)
	local half, acc = total / 2, 0
	for _, e in ipairs(list) do
		acc = acc + e.stack * e.n
		if acc >= half then return e.unit end
	end
	return list[#list].unit
end

-- Classifies what happened to one item's listings between scans a and b.
function L.ClassifyItem(a, b)
	local out = { sold = 0, repost = 0, cancel = 0, expired = 0, added = 0, addedUnder = 0 }
	local bk = b and b.keys or {}
	-- multiset differences
	local removed, added = {}, {}
	-- cheapest price that still has units listed in both scans (a partly
	-- bought stack counts: what's left of it is still cheaper than the rest)
	local unitsB = {}
	for _, e in pairs(bk) do unitsB[e.unit] = true end
	local minSurvivor
	for key, e in pairs(a.keys) do
		local nb = bk[key] and bk[key].n or 0
		if unitsB[e.unit] and (not minSurvivor or e.unit < minSurvivor) then minSurvivor = e.unit end
		for _ = 1, e.n - math.min(e.n, nb) do removed[#removed + 1] = e end
	end
	for key, e in pairs(bk) do
		local na = a.keys[key] and a.keys[key].n or 0
		if e.n > na then added[#added + 1] = { stack = e.stack, unit = e.unit, n = e.n - na } end
	end
	table.sort(removed, function(x, y) return x.unit < y.unit end)
	local function take(pred)
		local best
		for _, ad in ipairs(added) do
			if ad.n > 0 and pred(ad) and (not best or pred(ad, best)) then best = ad end
		end
		if best then best.n = best.n - 1 end
		return best
	end
	for _, r in ipairs(removed) do
		-- a stack that shrank at the same price: part of it was bought
		local part = take(function(ad, other)
			if other then return ad.stack > other.stack end
			return ad.unit == r.unit and ad.stack < r.stack
		end)
		if part then
			out.sold = out.sold + (r.stack - part.stack)
		else
			local repost = take(function(ad, other)
				if other then return ad.unit > other.unit end
				return ad.stack == r.stack and ad.unit < r.unit
			end)
			if repost then
				out.repost = out.repost + r.stack
			elseif minSurvivor and minSurvivor < r.unit then
				if r.tl == 1 then out.expired = out.expired + r.stack else out.cancel = out.cancel + r.stack end
			else
				out.sold = out.sold + r.stack
			end
		end
	end
	local median = itemMedian(a.keys)
	for _, ad in ipairs(added) do
		if ad.n > 0 then
			out.added = out.added + ad.stack * ad.n
			if median and ad.unit <= median then out.addedUnder = out.addedUnder + ad.stack * ad.n end
		end
	end
	return out
end

local function decayed(rec, now)
	if rec.t and now > rec.t then
		local f = 0.5 ^ ((now - rec.t) / L.HALF_LIFE)
		rec.h, rec.sold, rec.inflow = rec.h * f, rec.sold * f, rec.inflow * f
		rec.gone, rec.notSold = (rec.gone or 0) * f, (rec.notSold or 0) * f
	end
	rec.t = now
	return rec
end

local function slotOf(ts)
	return tonumber(date("%w", ts)) * 24 + tonumber(date("%H", ts))
end
L.SlotOf = slotOf

local function decaySlot(r, now)
	if r.t and now > r.t then
		local f = 0.5 ^ ((now - r.t) / L.PATTERN_HALF_LIFE)
		r.h, r.sold = r.h * f, r.sold * f
	end
	r.t = now
end

-- Market sales in a slot (day of week * 24 + hour) relative to the average
-- hour: 1 = average, 2 = twice as busy. Falls back to the same hour on any
-- day, then to 1.
function L.Index(slot)
	local d = db()
	local totS, totH = 0, 0
	local hourS, hourH = 0, 0
	local hour = slot % 24
	for k, r in pairs(d.week) do
		totS, totH = totS + r.sold, totH + r.h
		if k % 24 == hour then hourS, hourH = hourS + r.sold, hourH + r.h end
	end
	if totH <= 0 or totS <= 0 then return 1, "none" end
	local avg = totS / totH
	local r = d.week[slot]
	if r and r.h >= L.MIN_SLOT_HOURS then
		return math.max(0.2, math.min(5, (r.sold / r.h) / avg)), "week"
	end
	if hourH >= L.MIN_SLOT_HOURS then
		return math.max(0.2, math.min(5, (hourS / hourH) / avg)), "hour"
	end
	return 1, "none"
end

-- Average index over the hours an auction posted now would run.
function L.WindowFactor(now, hours)
	local sum, n = 0, 0
	for k = 0, math.max(1, math.floor(hours + 0.5)) - 1 do
		sum = sum + L.Index(slotOf(now + k * 3600))
		n = n + 1
	end
	return n > 0 and sum / n or 1
end

-- Adds one pair of scans (parsed) to the learned rates.
function L.AddPair(A, B, t0, t1, yield)
	local hours = (t1 - t0) / 3600
	if hours <= 0 then return 0 end
	local d = db()
	-- how busy this time usually is, from the pattern so far
	local mid = math.floor((t0 + t1) / 2)
	local idx = L.Index(slotOf(mid))
	local n, marketSold = 0, 0
	for id, a in pairs(A) do
		local b = B[id]
		local stackable = a.maxStack > 1 or (b and b.maxStack > 1)
		if stackable then
			local o = L.ClassifyItem(a, b)
			local rec = d.items[id] or { h = 0, sold = 0, inflow = 0 }
			decayed(rec, t1)
			rec.h = rec.h + hours
			rec.sold = rec.sold + o.sold / idx
			rec.inflow = rec.inflow + o.addedUnder / idx
			rec.gone = (rec.gone or 0) + o.sold + o.repost + o.cancel + o.expired
			rec.notSold = (rec.notSold or 0) + o.repost + o.cancel + o.expired
			d.items[id] = rec
			marketSold = marketSold + o.sold
			n = n + 1
			if yield and n % 300 == 0 then yield() end
		end
	end
	-- the market's weekly pattern: spread over the hours the pair covers
	local t = t0
	while t < t1 do
		local nextHour = (math.floor(t / 3600) + 1) * 3600
		local seg = math.min(t1, nextHour) - t
		local slot = slotOf(t)
		local r = d.week[slot] or { h = 0, sold = 0 }
		decaySlot(r, t1)
		r.h = r.h + seg / 3600
		r.sold = r.sold + marketSold * seg / (t1 - t0)
		d.week[slot] = r
		t = t + seg
	end
	d.pairs = d.pairs + 1
	return n
end

-- An item's learned level: sold per average hour, new units under the median
-- per average hour, hours observed. nil before any observation.
function L.Rates(itemID, now)
	local rec = db().items[itemID]
	if not rec or not rec.h or rec.h <= 0 then return nil end
	decayed(rec, now or time())
	if rec.h < 0.01 then return nil end
	return rec.sold / rec.h, rec.inflow / rec.h, rec.h
end

-- Pattern coverage: slots with enough data (of 168), hours observed.
function L.Coverage()
	local slots, hours = 0, 0
	for _, r in pairs(db().week) do
		hours = hours + r.h
		if r.h >= L.MIN_SLOT_HOURS then slots = slots + 1 end
	end
	return slots, hours
end

-- Scans for this realm and faction, oldest first.
local function myScans()
	local list = {}
	local scans = AHledgerDB and AHledgerDB.scans
	if type(scans) ~= "table" then return list end
	-- AHledger's realm string can differ from GetRealmName(), so match on
	-- faction here and only compare scans that share a realm string
	local faction = UnitFactionGroup and UnitFactionGroup("player")
	for _, s in ipairs(scans) do
		if type(s) == "table" and s.full and type(s.data) == "string" and s.ts
			and (not s.faction or not faction or s.faction == faction) then
			list[#list + 1] = s
		end
	end
	table.sort(list, function(x, y) return x.ts < y.ts end)
	return list
end

-- Processes any scans not seen yet (each against the scan before it).
local running = false
function L.ProcessNew(onDone)
	if running then return false end
	local d = db()
	local list = myScans()
	local todo = {}
	for i = 2, #list do
		local a, b = list[i - 1], list[i]
		if b.ts > (d.lastTs or 0) and b.ts - a.ts <= L.MAX_GAP and a.realm == b.realm
			-- AHledger 0.15.1 saves the GUID server number; game build 71037 gives no realm
			-- name, so "" == "" alone would pair two different realms' scans.
			and a.server == b.server then todo[#todo + 1] = { a, b } end
	end
	if #list > 0 and #todo == 0 then
		d.lastTs = math.max(d.lastTs or 0, list[#list].ts)
		return false
	end
	if #todo == 0 then return false end
	running = true
	local co = coroutine.create(function()
		local cache = {}
		local function parsed(s)
			if not cache[s.ts] then cache[s.ts] = parseScan(s.data, coroutine.yield) end
			return cache[s.ts]
		end
		local items = 0
		for _, pair in ipairs(todo) do
			local A, B = parsed(pair[1]), parsed(pair[2])
			items = L.AddPair(A, B, pair[1].ts, pair[2].ts, coroutine.yield)
			cache[pair[1].ts] = nil
			d.lastTs = math.max(d.lastTs or 0, pair[2].ts)
		end
		return #todo, items
	end)
	local ticker
	ticker = C_Timer.NewTicker(0, function()
		local ok, a, b = coroutine.resume(co)
		if not ok then
			ticker:Cancel(); running = false
			print("|cff66ccffFairPrice|r: learning error: " .. tostring(a))
		elseif coroutine.status(co) == "dead" then
			ticker:Cancel(); running = false
			if onDone then onDone(a, b) end
		end
	end)
	return true
end

-- AHledger only auto-scans when the auction house is opened. While it stays
-- open, ask AHledger for a new scan once the server's 15 minutes have passed
-- (the same as clicking its Scan button), at most one try every 5 minutes.
L.RESCAN_AFTER = 15 * 60 + 15
L.RETRY_EVERY = 5 * 60
local lastTry = 0
function L.MaybeRescan(nowTs)
	nowTs = nowTs or time()
	local c = FP.Config()
	if c.autoRescan == false then return false end
	local run = SlashCmdList and SlashCmdList.AHLEDGER
	if not run or not AHledgerDB then return false end
	if InCombatLockdown and InCombatLockdown() then return false end
	local last = tonumber(AHledgerDB.lastScanAt) or 0
	if nowTs - last < L.RESCAN_AFTER or nowTs - lastTry < L.RETRY_EVERY then return false end
	-- a full scan makes every other auction house search crawl: only start one
	-- when you haven't searched, bought or posted for a couple of minutes
	if nowTs - L.lastActivity < L.IDLE_BEFORE_RESCAN then return false end
	lastTry = nowTs
	print("|cff66ccffFairPrice|r: you've been idle at the auction house - asking AHledger for a full scan. "
		.. "Searches and posting are slow until it finishes. /fp rescan turns this off.")
	pcall(run, "scan")
	return true
end

-- Your own auction house use (searches, results, posting), so a rescan never
-- starts while you're working.
L.IDLE_BEFORE_RESCAN = 120
L.lastActivity = 0
do
	local act = CreateFrame("Frame")
	for _, e in ipairs({ "AUCTION_HOUSE_BROWSE_RESULTS_UPDATED", "COMMODITY_SEARCH_RESULTS_UPDATED",
		"ITEM_SEARCH_RESULTS_UPDATED", "AUCTION_HOUSE_AUCTION_CREATED", "AUCTION_HOUSE_SHOW",
		"COMMODITY_PURCHASE_SUCCEEDED", "BAG_UPDATE_DELAYED" }) do
		pcall(act.RegisterEvent, act, e)
	end
	act:SetScript("OnEvent", function() L.lastActivity = time() end)
end

-- Check at login and every minute while the auction house is open.
local f = CreateFrame("Frame")
f:RegisterEvent("PLAYER_LOGIN")
f:RegisterEvent("AUCTION_HOUSE_SHOW")
f:RegisterEvent("AUCTION_HOUSE_CLOSED")
local poll
f:SetScript("OnEvent", function(_, event)
	if event == "PLAYER_LOGIN" then
		C_Timer.After(20, function() L.ProcessNew() end)
	elseif event == "AUCTION_HOUSE_SHOW" then
		if not poll then
			poll = C_Timer.NewTicker(60, function()
				L.ProcessNew()
				L.MaybeRescan()
			end)
		end
	elseif event == "AUCTION_HOUSE_CLOSED" then
		if poll then poll:Cancel(); poll = nil end
		C_Timer.After(5, function() L.ProcessNew() end)
	end
end)
