--[[
	FairPrice pricing rules. Pure math, no game calls, so it can be tested
	outside the game.

	Selling chance: buyers take the cheapest listings first. If the market
	sells s units a day and Q units are listed at or under your price,
	a stack of n sells within the auction's time with chance
	    P = min(1, s * hours/24 / (Q + n))
	Expected net. The deposit comes back when an auction sells, so it only
	costs anything on the reposts after expiries:
	    0.95 * price * n - deposit * (1 - P) / P
--]]

FairPricePricing = {}
local M = FairPricePricing

M.AH_CUT = 0.05

M.DEFAULTS = {
	mode = "market",     -- "market" or "undercut"
	-- median weights, fit on AHledger price history (see PickMedian)
	spikeIgnore = 10,    -- current median up to this % above the 7-day: price from the 7-day
	spikeWeight = 0.4,   -- bigger spikes: this much weight on the current median
	thinRatio1 = 0.25,   -- units listed under this share of the usual: weight thinWeight1
	thinWeight1 = 0.4,
	thinRatio2 = 0.5,    -- under this share: weight thinWeight2
	thinWeight2 = 0.7,
	lean = 1,            -- % under the median when the pick is the median (0 = off)
	leanOnValue = 1,     -- what "/fp lean on" sets
	maxUnder = 25,       -- never more than this % under the median
	tieBand = 2,         -- prices within this % of the best expected net count as a tie
	minChance = 75,      -- below this % selling chance the item counts as too slow (a warning)
	targetChance = 90,   -- aim for at least this % chance to sell within the auction (0 = off)
	noSpeedUnder = 5,    -- % under the median when there's no sales speed
}

local floor, ceil, max, min = math.floor, math.ceil, math.max, math.min

-- Smallest unit price where a sale beats the vendor after the 5% cut. The
-- deposit isn't counted here: it comes back when the auction sells, and the
-- risk of losing it to an expiry is in ExpectedNet.
function M.VendorFloor(vendorEach, n, deposit)
	local need = (vendorEach or 0) / (1 - M.AH_CUT)
	return floor(need) + 1
end

-- Units listed at or under a price (book: { {price=, qty=}, ... }, others only).
function M.UnitsAhead(book, price)
	local q = 0
	for _, row in ipairs(book or {}) do
		if row.price <= price then q = q + (row.qty or 1) end
	end
	return q
end

-- Chance a stack of n sells within `hours`, buyers taking the cheapest first.
-- soldPerDay: AHledger's estimate. learned (optional): { sold = per hour,
-- inflow = new units posted at or under the median per hour, hours = observed }
-- from FairPrice's own scan comparisons. New units posted under you during the
-- auction push you back; on average half of them land before you'd sell.
function M.SellChance(soldPerDay, hours, ahead, n, learned)
	hours = hours or 24
	local perHour = (soldPerDay and soldPerDay > 0) and soldPerDay / 24 or nil
	local inflow = 0
	if learned and learned.hours and learned.hours > 0 then
		local w = learned.hours / (learned.hours + 6)
		perHour = perHour and (w * learned.sold + (1 - w) * perHour) or learned.sold
		inflow = (learned.inflow or 0) * w
	end
	if not perHour or perHour <= 0 then return 0 end
	return min(1, perHour * hours / (ahead + max(1, n) + inflow * hours / 2))
end

function M.ExpectedNet(price, n, deposit, chance)
	local gross = (1 - M.AH_CUT) * price * n
	if chance <= 0 then return -math.huge end
	return gross - (deposit or 0) * (1 - chance) / chance
end

local function money(c)
	c = floor(c or 0)
	local g, s, cp = floor(c / 10000), floor(c / 100) % 100, c % 100
	local out = {}
	if g > 0 then out[#out + 1] = g .. "g" end
	if s > 0 then out[#out + 1] = s .. "s" end
	if cp > 0 or #out == 0 then out[#out + 1] = cp .. "c" end
	return table.concat(out, " ")
end
M.Money = money

--[[
	in: median, book, n, deposit, vendorEach, soldPerDay, hours,
	    undercutPrice (Auctionator's own pick), settings (DEFAULTS shape)
	out: price, info { reason, verdict ("ok"|"slow"|"vendor"), chance, net }
--]]
function M.Compute(a)
	local cfg = a.settings or M.DEFAULTS
	local n = max(1, a.n or 1)
	local deposit = a.deposit or 0
	local vendorEach = a.vendorEach or 0
	local vendorNet = vendorEach * n
	local hours = a.hours or 24
	local book = a.book or {}
	local median = a.median
	local mlabel = a.medianLabel or "median"
	local vfloor = M.VendorFloor(vendorEach, n, deposit)
	local info = { verdict = "ok" }

	local function finish(price, reason)
		price = max(1, floor(price))
		local ahead = M.UnitsAhead(book, price)
		local chance = (a.soldPerDay or a.learned) and M.SellChance(a.soldPerDay, hours, ahead, n, a.learned) or nil
		info.price, info.chance = price, chance
		info.net = chance and M.ExpectedNet(price, n, deposit, chance) or nil
		if price <= vfloor - 1 then
			info.verdict = "vendor"
		elseif chance and (chance * 100 < (cfg.minChance or 20) or (info.net or 0) <= vendorNet) then
			info.verdict = (info.net or 0) <= vendorNet and "vendor" or "slow"
		end
		info.reason = reason
		return price, info
	end

	-- Undercut mode, or no median to price from: Auctionator's undercut,
	-- held above the vendor floor and (with a median) the max-under floor.
	if cfg.mode == "undercut" or not median or median <= 0 then
		local p = a.undercutPrice
		if not p then
			local lowest = book[1] and book[1].price
			p = lowest and (lowest - 1) or median
		end
		if not p then return nil, { reason = "no price data", verdict = "ok" } end
		local why = (median and median > 0) and "undercut" or "no median, undercut"
		local lo = vfloor
		if median and median > 0 then lo = max(lo, ceil(median * (1 - cfg.maxUnder / 100))) end
		if p < lo then p = lo; why = why .. ", held at floor" end
		return finish(p, why)
	end

	local lo = max(vfloor, ceil(median * (1 - cfg.maxUnder / 100)))
	if lo > median then
		-- even the median loses to the vendor
		local price, res = finish(lo, mlabel .. " " .. money(median) .. " doesn't beat the vendor")
		res.verdict = "vendor"
		return price, res
	end

	local lean = cfg.lean or 0
	local function leaned(p)
		if lean > 0 and p >= median then
			local q = max(lo, floor(median * (1 - lean / 100)))
			return q, true
		end
		return p, false
	end

	if (not a.soldPerDay or a.soldPerDay <= 0) and not a.learned then
		local under = max(cfg.noSpeedUnder or 5, lean)
		local p = max(lo, floor(median * (1 - under / 100)))
		return finish(p, mlabel .. " " .. money(median) .. " · no sales data, " .. under .. "% under")
	end

	-- candidates: the median and 1c under every listing at or under it
	local seen, cands = {}, {}
	local function add(p)
		if p >= lo and p <= median and not seen[p] then seen[p] = true; cands[#cands + 1] = p end
	end
	add(median)
	for _, row in ipairs(book) do
		if row.price <= median then add(row.price - 1) end
	end

	local scored, best = {}, nil
	for _, p in ipairs(cands) do
		local chance = M.SellChance(a.soldPerDay, hours, M.UnitsAhead(book, p), n, a.learned)
		local net = M.ExpectedNet(p, n, deposit, chance)
		scored[#scored + 1] = { p = p, net = net }
		if not best or net > best.net then best = scored[#scored] end
	end

	-- Aim to sell: from AHledger's sold/day (and what FairPrice learned), the
	-- price must have few enough units listed under it that it likely sells
	-- within the auction. Among the prices that reach the target chance, the
	-- best expected net wins; if none does (above the never-more-than-X%-under
	-- floor), the likeliest one. 0 turns this off.
	local target = (cfg.targetChance or 0) / 100
	if target > 0 then
		local hit, likeliest = {}, nil
		for _, c in ipairs(scored) do
			c.chance = M.SellChance(a.soldPerDay, hours, M.UnitsAhead(book, c.p), n, a.learned)
			if c.chance >= target then hit[#hit + 1] = c end
			if not likeliest or c.chance > likeliest.chance or (c.chance == likeliest.chance and c.p > likeliest.p) then likeliest = c end
		end
		if #hit > 0 then
			scored = hit
			best = nil
			for _, c in ipairs(hit) do if not best or c.net > best.net then best = c end end
		else
			scored, best = { likeliest }, likeliest
		end
	end

	-- ties: higher price normally, lower (faster) price when leaning
	local band = math.abs(best.net) * (cfg.tieBand or 2) / 100
	local pick = best
	for _, c in ipairs(scored) do
		if best.net - c.net <= band then
			if lean > 0 then
				if c.p < pick.p then pick = c end
			elseif c.p > pick.p then
				pick = c
			end
		end
	end

	local price, didLean = leaned(pick.p)
	local reason = mlabel .. " " .. money(median) .. " · " .. M.UnitsAhead(book, median) .. " listed at or under it"
	if a.learned then
		reason = reason .. " · ~" .. floor(a.learned.sold * 24 + 0.5) .. " sold/day, +" .. floor(a.learned.inflow * 24 + 0.5) .. " posted under/day"
	elseif a.soldPerDay then
		reason = reason .. " · ~" .. (floor(a.soldPerDay * 10 + 0.5) / 10) .. " sold/day"
	end
	if didLean then
		reason = reason .. " · " .. lean .. "% lean"
	elseif pick.p < median then
		reason = reason .. " · ahead of " .. M.UnitsAhead(book, median) - M.UnitsAhead(book, pick.p) .. " of them"
	end
	return finish(price, reason)
end


--[[
	Which median to price from.

	Fit on AHledger's hourly price history for all 3,926 items on RP-PvP
	Alliance US (Nov 9-14 2026, 98,000 item-hours), scoring each rule by how
	close it lands to the item's median 24 hours later (one auction's time):
	- The current median beats the 7-day almost everywhere, even with 1 unit
	  listed (median error 25% vs 35%). Listing count alone says nothing.
	- Thin relative to the item's usual depth does matter: with under 25% of
	  the usual units listed, the 7-day wins; 25-50%, a blend wins.
	- Drops stuck: a price 10-75% under the 7-day was still there a day later
	  (~100%). So price drops at the current median.
	- Spikes faded: only ~25-45% of a rise over the 7-day was left a day later,
	  and rises under 10% vanished. Posting at a spike's current median landed
	  above the next day's median 83% of the time (52% with these rules).
	Weights blend in log space: median = current^w * m7^(1-w).
	Together: median error 25.0% -> 21.6% / 26.7% -> 24.8% on two halves.

	in:  m { current, m7, m30, hi30, usualUnits }, book (live listings by
	     others), settings
	out: median, label, note
--]]
function M.PickMedian(m, book, cfg)
	cfg = cfg or M.DEFAULTS
	m = m or {}
	local units = 0
	for _, r in ipairs(book or {}) do units = units + (r.qty or 1) end
	local slow = m.m7 or m.m30

	if (units == 0 or not m.current) and slow then
		return slow, (m.m7 and "7-day median" or "30-day median") .. (units == 0 and " (nothing listed)" or ""), nil
	end
	if not m.current then return nil end
	if not slow or slow <= 0 then return m.current, "median", nil end

	local w, why = 1, nil
	local gap = (m.current - slow) / slow * 100
	if gap > 0 then
		if gap <= (cfg.spikeIgnore or 10) then
			w, why = 0, "+" .. floor(gap + 0.5) .. "% vs 7-day, small rises fade"
		else
			w, why = cfg.spikeWeight or 0.4, "spike +" .. floor(gap + 0.5) .. "% vs 7-day, spikes mostly fade"
		end
	elseif gap < -(cfg.spikeIgnore or 10) then
		why = "drop -" .. floor(-gap + 0.5) .. "% vs 7-day, drops stick"
	end
	if m.usualUnits and m.usualUnits > 0 then
		local ratio = units / m.usualUnits
		local tw
		if ratio < (cfg.thinRatio1 or 0.25) then tw = cfg.thinWeight1 or 0.4
		elseif ratio < (cfg.thinRatio2 or 0.5) then tw = cfg.thinWeight2 or 0.7 end
		if tw and tw < w then
			w = tw
			why = (why and (why .. "; ") or "") .. "thin: " .. floor(ratio * 100 + 0.5) .. "% of usual listings"
		end
	end

	local median = floor(math.exp(w * math.log(m.current) + (1 - w) * math.log(slow)) + 0.5)
	local label
	if w >= 1 then label = "median"
	elseif w <= 0 then label = "7-day median"
	else label = "blended median (" .. floor(w * 100 + 0.5) .. "% current)" end
	if why then label = label .. " (" .. why .. ")" end
	if m.hi30 and m.hi30 > 0 and median > m.hi30 then
		median = m.hi30
		label = label .. ", capped at 30-day high"
	end
	return median, label, nil
end
