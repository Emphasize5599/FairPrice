--[[
	FairPrice diagnostics: a detailed log of what the game, the auction house
	server and every addon are doing, to find out why the auction house hangs
	on "Fetching item info" / "Searching...".

	Saved to WTF\Account\<account>\SavedVariables\FairPrice.lua (FairPriceDiagDB)
	whenever you /reload or log out. The last two sessions are kept.

	What it records:
	  CALL   every auction house request any addon (or the game) makes, and who
	  EVENT  every auction house / item key / search event, with its details
	  SRV    each server round trip: request sent -> answer, and how long it took
	  ATR    Auctionator's own internal debug messages (even with its debug off)
	  STALL  a step that's been waiting too long, and when it cleared
	  STATE  a snapshot of Auctionator's request pipeline when something stalls
	  SUM    every 10s: event counts, auction house call counts, item data
	  MEM    every 60s at the auction house: addon memory and growth
	  HITCH  a frame that took over 0.3s
	  ERROR  Lua errors and blocked actions, with the addon
	  MARK   your own notes (/fp diag mark ...)

	Chat only gets a line when something stalls and when it clears.

	/fp diag          status
	/fp diag on|off   turn logging on or off (on by default)
	/fp diag chat     turn the stall lines in chat on or off
	/fp diag now      print what's waiting right now (use it while stuck)
	/fp diag mark <note>  put a note in the log ("stuck posting linen")
	/fp diag clear    empty the log
--]]

local FP = FairPrice
local D = {}
FP.Diag = D

D.MAX_LINES = 5000
D.lines = {}

local function clock() return GetTime and GetTime() or 0 end
local T0 = clock()
local function cfg() return FP.Config() end
local function on() return cfg().diag ~= false end

local last, lastCount = nil, 0
function D.Log(kind, fmt, ...)
	if not on() then return end
	local ok, text = pcall(string.format, fmt, ...)
	if not ok then text = tostring(fmt) end
	local key = kind .. " " .. text
	local lines = D.lines
	if key == last and #lines > 0 then
		lastCount = lastCount + 1
		lines[#lines] = lines[#lines]:gsub(" %(x%d+%)$", "") .. " (x" .. lastCount .. ")"
		return
	end
	last, lastCount = key, 1
	local stamp = (date and date("%H:%M:%S") or "") .. string.format(" %8.2f", clock() - T0)
	lines[#lines + 1] = stamp .. " " .. kind .. " " .. text
	if #lines > D.MAX_LINES then table.remove(lines, 1) end
end

function D.Chat(text)
	D.Log("CHAT", "%s", text)
	if cfg().diagChat ~= false then print("|cff66ccffFairPrice diag|r: " .. text) end
end

-- Readable values -------------------------------------------------------------

local function plain(s)
	s = s:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", ""):gsub("|H.-|h(.-)|h", "%1"):gsub("\n", " / ")
	if #s > 100 then s = s:sub(1, 100) .. "..." end
	return s
end

local function A(v, deep)
	local t = type(v)
	if t == "table" then
		if v.itemID then
			return string.format("key{%s,%s,%s,%s}", tostring(v.itemID), tostring(v.itemLevel or 0),
				tostring(v.itemSuffix or 0), tostring(v.battlePetSpeciesID or 0))
		end
		if v.GetBagAndSlot then
			local ok, b, s = pcall(v.GetBagAndSlot, v)
			if ok then return string.format("bag{%s,%s}", tostring(b), tostring(s)) end
		end
		if deep then return "{..}" end
		local parts, n = {}, 0
		for k, x in pairs(v) do
			n = n + 1
			if n > 6 then parts[#parts + 1] = "..."; break end
			parts[#parts + 1] = tostring(k) .. "=" .. A(x, true)
		end
		return "{" .. table.concat(parts, ",") .. "}"
	elseif t == "string" then
		return '"' .. plain(v) .. '"'
	elseif t == "function" then
		return "fn"
	end
	return tostring(v)
end
D.A = A

local function args(...)
	local n = select("#", ...)
	local t = {}
	for i = 1, math.min(n, 8) do t[i] = A((select(i, ...))) end
	if n > 8 then t[#t + 1] = "..." end
	return table.concat(t, ", ")
end
D.Args = args

-- An item's name only if the game already has it, so logging never asks the
-- server for more item data.
function D.Name(id)
	id = tonumber(id)
	if not id then return "?" end
	local cached = C_Item and C_Item.IsItemDataCachedByID and C_Item.IsItemDataCachedByID(id)
	if cached then
		local get = (C_Item and C_Item.GetItemInfo) or GetItemInfo
		local name = get and get(id)
		if name then return name .. " (" .. id .. ")" end
	end
	return "item " .. id
end

-- Which addon is calling: the stack without this file's own lines.
function D.Who(stack)
	stack = stack or (debugstack and debugstack(2, 14, 0)) or ""
	stack = stack:gsub("[^\n]*FairPrice[/\\]Diag%.lua[^\n]*\n?", "")
	return FP.ItemLog and FP.ItemLog.Caller(stack) or "?"
end
local who = function() return D.Who() end

-- Auction house requests, from anyone ----------------------------------------

D.AH_FUNCS = {
	"SendSearchQuery", "SendSellSearchQuery", "SendBrowseQuery", "RequestMoreBrowseResults",
	"RequestMoreCommoditySearchResults", "RequestMoreItemSearchResults",
	"RefreshCommoditySearchResults", "RefreshItemSearchResults",
	"SearchForFavorites", "SearchForItemKeys", "QueryOwnedAuctions", "QueryBids",
	"ReplicateItems", "PostItem", "PostCommodity", "CancelAuction",
	"StartCommoditiesPurchase", "ConfirmCommoditiesPurchase", "PlaceBid", "CloseAuctionHouse",
}

local calls, events = {}, {}      -- counts since the last summary
local pending = {}                -- [itemID] = {t, by, kind} searches with no results yet
local itemKeyCalls = 0

function D.OnCall(name, ...)
	if not on() then return end
	local by = who()
	calls[name .. " by " .. by] = (calls[name .. " by " .. by] or 0) + 1
	D.Log("CALL", "%s(%s) by %s", name, args(...), by)
	if name == "SendSearchQuery" or name == "SendSellSearchQuery" then
		local key = ...
		local id = type(key) == "table" and key.itemID
		if id then pending[id] = { t = clock(), by = by, name = name } end
	end
end

if C_AuctionHouse then
	for _, name in ipairs(D.AH_FUNCS) do
		if C_AuctionHouse[name] then
			hooksecurefunc(C_AuctionHouse, name, function(...) pcall(D.OnCall, name, ...) end)
		end
	end
	-- Called every frame by Auctionator while it waits, so only counted.
	if C_AuctionHouse.GetItemKeyInfo then
		hooksecurefunc(C_AuctionHouse, "GetItemKeyInfo", function() itemKeyCalls = itemKeyCalls + 1 end)
	end
end

-- Events ----------------------------------------------------------------------

D.FULL = {
	GET_ITEM_INFO_RECEIVED = false, -- counted; failures logged below
	UI_ERROR_MESSAGE = true, CHAT_MSG_SYSTEM = true, ADDON_ACTION_BLOCKED = true,
	ADDON_ACTION_FORBIDDEN = true, LUA_WARNING = true, PLAYER_ENTERING_WORLD = true,
	LOADING_SCREEN_ENABLED = true, LOADING_SCREEN_DISABLED = true, PLAYER_LOGOUT = true,
}
local fullCache = {}
local function wantFull(e)
	local v = fullCache[e]
	if v == nil then
		v = D.FULL[e]
		if v == nil then
			v = (e:find("^AUCTION_") or e:find("^ITEM_KEY_") or e:find("SEARCH_RESULTS")
				or e:find("^OWNED_AUCTION") or e:find("^REPLICATE_") or e:find("^COMMODITY_")
				or e:find("^BIDS_") or e:find("^ITEM_SEARCH")) and true or false
		end
		fullCache[e] = v
	end
	return v
end

-- Server round trips: the game says when it sends a throttled request and when
-- the answer comes back.
local outstanding, sentAt = 0, {}
local ahOpen = false
local throttleSince = nil

function D.OnEvent(event, ...)
	if not on() then return end
	events[event] = (events[event] or 0) + 1
	if event == "GET_ITEM_INFO_RECEIVED" then
		local id, success = ...
		if success == false then D.Log("EVENT", "item data FAILED for %s", D.Name(id)) end
		return
	end
	if not wantFull(event) then return end

	if event == "AUCTION_HOUSE_THROTTLED_MESSAGE_SENT" then
		outstanding = outstanding + 1
		sentAt[#sentAt + 1] = clock()
		D.Log("SRV", "request sent (%d waiting for an answer)", outstanding)
		return
	elseif event == "AUCTION_HOUSE_THROTTLED_MESSAGE_RESPONSE_RECEIVED" then
		local t = table.remove(sentAt, 1)
		outstanding = math.max(0, outstanding - 1)
		D.Log("SRV", "answer received after %s (%d still waiting)", t and string.format("%.2fs", clock() - t) or "?", outstanding)
		return
	elseif event == "AUCTION_HOUSE_SHOW" then
		ahOpen = true
	elseif event == "AUCTION_HOUSE_CLOSED" then
		ahOpen = false
		outstanding, sentAt, pending = 0, {}, {}
		D.ClearStalls()
	elseif event == "COMMODITY_SEARCH_RESULTS_UPDATED" or event == "ITEM_SEARCH_RESULTS_UPDATED" then
		local key = ...
		local id = type(key) == "table" and key.itemID or key
		local p = pending[id]
		if p then
			D.Log("SRV", "results for %s after %.2fs (search by %s)", D.Name(id), clock() - p.t, p.by)
			pending[id] = nil
		end
	elseif event == "ITEM_KEY_ITEM_INFO_RECEIVED" then
		D.Log("EVENT", "%s %s", event, D.Name((...)))
		return
	end
	D.Log("EVENT", "%s(%s)", event, args(...))
end

local ef = CreateFrame("Frame")
if ef.RegisterAllEvents then pcall(ef.RegisterAllEvents, ef) end
ef:SetScript("OnEvent", function(_, event, ...) pcall(D.OnEvent, event, ...) end)

-- Auctionator's internals -----------------------------------------------------

local atrPerSecond, atrSecond, atrDropped = 0, 0, 0
D.ATR_SKIP = { ["AuctionatorEventBusMixin:Register"] = true, ["AuctionatorEventBusMixin:Unregister"] = true }

function D.OnAtrDebug(message, ...)
	if not on() or D.ATR_SKIP[message] then return end
	local s = math.floor(clock())
	if s ~= atrSecond then
		if atrDropped > 0 then D.Log("ATR", "(%d more Auctionator messages that second not logged)", atrDropped) end
		atrSecond, atrPerSecond, atrDropped = s, 0, 0
	end
	atrPerSecond = atrPerSecond + 1
	if atrPerSecond > 40 then atrDropped = atrDropped + 1; return end
	D.Log("ATR", "%s %s", tostring(message), args(...))
end

if Auctionator and Auctionator.Debug and Auctionator.Debug.Message then
	hooksecurefunc(Auctionator.Debug, "Message", function(...) pcall(D.OnAtrDebug, ...) end)
end

-- The sell box, remembered when it searches so a snapshot can show it.
local saleBox
if AuctionatorSaleItemMixin and AuctionatorSaleItemMixin.DoSearch then
	hooksecurefunc(AuctionatorSaleItemMixin, "DoSearch", function(self, itemInfo)
		saleBox = self
		pcall(D.Log, "ATR", "sell box searching for %s", itemInfo and plain(tostring(itemInfo.itemLink or itemInfo.itemID)) or "?")
	end)
end

local function atr()
	local I = Auctionator and Auctionator.AH and Auctionator.AH.Internals
	return I, Auctionator and Auctionator.AH and Auctionator.AH.Queue
end

-- What Auctionator is waiting on: item key info, the search scan, the queue.
function D.AtrWaits()
	local I, Q = atr()
	local w = { keyInfo = {}, scanWaiting = false, queue = 0 }
	if I and I.itemKeyLoader and I.itemKeyLoader.waiting then
		for id in pairs(I.itemKeyLoader.waiting) do w.keyInfo[#w.keyInfo + 1] = id end
		table.sort(w.keyInfo)
	end
	local scan = I and I.searchScan
	if scan and scan.GetScript then
		local ok, upd = pcall(scan.GetScript, scan, "OnUpdate")
		w.scanWaiting = ok and upd ~= nil
		w.scanKey = scan.itemKey
	end
	if Q and Q.queue then w.queue = #Q.queue end
	return w
end

function D.Snapshot()
	local out = {}
	local ready = C_AuctionHouse and C_AuctionHouse.IsThrottledMessageSystemReady and C_AuctionHouse.IsThrottledMessageSystemReady()
	out[#out + 1] = string.format("auction house %s; throttle %s; %d request(s) sent with no answer yet%s",
		ahOpen and "open" or "closed", ready and "ready" or "NOT ready", outstanding,
		sentAt[1] and string.format(" (oldest %.1fs)", clock() - sentAt[1]) or "")
	local w = D.AtrWaits()
	local names = {}
	for _, id in ipairs(w.keyInfo) do names[#names + 1] = D.Name(id) end
	out[#out + 1] = "Auctionator waiting for item key info: " .. (#names > 0 and table.concat(names, ", ") or "nothing")
	out[#out + 1] = string.format("Auctionator search: %s; queue: %d waiting",
		w.scanWaiting and ("waiting for item info before searching " .. A(w.scanKey)) or "not waiting", w.queue)
	local p = {}
	for id, x in pairs(pending) do p[#p + 1] = string.format("%s %.0fs (by %s)", D.Name(id), clock() - x.t, x.by) end
	out[#out + 1] = "searches with no results yet: " .. (#p > 0 and table.concat(p, ", ") or "none")
	if saleBox then
		local info = saleBox.itemInfo
		out[#out + 1] = string.format("sell box: %s, expecting %s",
			info and plain(tostring(info.itemLink or info.itemID)) or "empty", A(saleBox.expectedItemKey))
	end
	return out
end

-- Stalls ------------------------------------------------------------------------

local stalls = {}
function D.ClearStalls() stalls = {} end

local function watch(key, active, desc, after)
	local s = stalls[key]
	if active then
		if not s then
			stalls[key] = { since = clock(), desc = desc, after = after }
		elseif not s.warned and clock() - s.since >= s.after then
			s.warned = true
			D.Chat(string.format("%s (%ds so far)", s.desc, s.after))
			for _, line in ipairs(D.Snapshot()) do D.Log("STATE", "%s", line) end
		end
	elseif s then
		local dur = clock() - s.since
		if s.warned then D.Chat(string.format("cleared after %.0fs: %s", dur, s.desc)) end
		if dur >= 1 then D.Log("STALL", "%.1fs: %s", dur, s.desc) end
		stalls[key] = nil
	end
end

function D.CheckStalls()
	if not on() or not ahOpen then return end
	local ready = not C_AuctionHouse or not C_AuctionHouse.IsThrottledMessageSystemReady
		or C_AuctionHouse.IsThrottledMessageSystemReady()
	if not ready and not throttleSince then
		throttleSince = clock()
		D.Log("SRV", "throttle: not ready")
	elseif ready and throttleSince then
		D.Log("SRV", "throttle: ready again after %.1fs", clock() - throttleSince)
		throttleSince = nil
	end
	watch("throttle", not ready, "the auction house server is throttling you", 5)
	watch("server", outstanding > 0, "the auction house server hasn't answered a request", 8)

	local w = D.AtrWaits()
	local seen = {}
	for _, id in ipairs(w.keyInfo) do
		seen["key" .. id] = true
		watch("key" .. id, true, "Auctionator is waiting for the server's item key info for " .. D.Name(id), 5)
	end
	watch("scan", w.scanWaiting, "Auctionator's search is waiting for item info first", 5)
	watch("queue", w.queue > 0, "Auctionator has requests queued behind the throttle", 5)
	for id in pairs(pending) do
		seen["search" .. id] = true
		watch("search" .. id, true, "no results yet for the search for " .. D.Name(id), 10)
	end
	for key in pairs(stalls) do
		if (key:find("^key") or key:find("^search")) and not seen[key] then watch(key, false) end
	end
end

-- Summaries, memory, hitches ---------------------------------------------------

local function top(t, n)
	local list = {}
	for k, v in pairs(t) do list[#list + 1] = { k, v } end
	table.sort(list, function(a, b) return a[2] > b[2] end)
	local out = {}
	for i = 1, math.min(n, #list) do out[i] = list[i][1] .. " " .. list[i][2] end
	return table.concat(out, ", ")
end

local hitches = 0
function D.Summary()
	if not on() then calls, events, itemKeyCalls, hitches = {}, {}, 0, 0; return end
	if next(events) or next(calls) then
		local fps = GetFramerate and string.format("%.0f", GetFramerate()) or "?"
		D.Log("SUM", "10s: fps %s, hitches %d, item key lookups %d | AH calls: %s | events: %s",
			fps, hitches, itemKeyCalls, next(calls) and top(calls, 10) or "none", top(events, 15))
	end
	calls, events, itemKeyCalls, hitches = {}, {}, 0, 0
end

local lastMem = {}
function D.Memory()
	if not on() or not ahOpen or not UpdateAddOnMemoryUsage or not GetAddOnMemoryUsage then return end
	UpdateAddOnMemoryUsage()
	local n = (C_AddOns and C_AddOns.GetNumAddOns and C_AddOns.GetNumAddOns()) or (GetNumAddOns and GetNumAddOns()) or 0
	local list = {}
	for i = 1, n do
		local name = (C_AddOns and C_AddOns.GetAddOnInfo and C_AddOns.GetAddOnInfo(i)) or (GetAddOnInfo and GetAddOnInfo(i))
		local kb = GetAddOnMemoryUsage(i) or 0
		if name and kb > 0 then
			list[#list + 1] = { name, kb, kb - (lastMem[name] or kb) }
			lastMem[name] = kb
		end
	end
	table.sort(list, function(a, b) return a[2] > b[2] end)
	local out = {}
	for i = 1, math.min(8, #list) do
		out[i] = string.format("%s %.1fMB (%+.0fKB)", list[i][1], list[i][2] / 1024, list[i][3])
	end
	D.Log("MEM", "%s", table.concat(out, ", "))
end

local uf = CreateFrame("Frame")
uf:SetScript("OnUpdate", function(_, elapsed)
	if elapsed and elapsed > 0.3 and on() then
		hitches = hitches + 1
		D.Log("HITCH", "frame took %.2fs%s", elapsed, ahOpen and " (auction house open)" or "")
	end
end)

-- Lua errors, from any addon.
if geterrorhandler and seterrorhandler then
	local prev = geterrorhandler()
	seterrorhandler(function(msg, ...)
		pcall(D.Log, "ERROR", "%s | %s", plain(tostring(msg)), who())
		if prev then return prev(msg, ...) end
	end)
end

if C_Timer and C_Timer.NewTicker then
	C_Timer.NewTicker(1, function() pcall(D.CheckStalls) end)
	C_Timer.NewTicker(10, function() pcall(D.Summary) end)
	C_Timer.NewTicker(60, function() pcall(D.Memory) end)
end

-- Saving: the log goes into FairPriceDiagDB when the game loads FairPrice's
-- saved variables, and keeps the previous session alongside.
local sf = CreateFrame("Frame")
sf:RegisterEvent("ADDON_LOADED")
sf:SetScript("OnEvent", function(_, _, name)
	if name ~= "FairPrice" then return end
	local old = FairPriceDiagDB
	local prev = old and old.lines and { started = old.started, lines = old.lines } or nil
	FairPriceDiagDB = { started = date and date("%Y-%m-%d %H:%M:%S") or "", lines = D.lines, prev = prev }
	D.Log("MARK", "session started (FairPrice %s)", (C_AddOns and C_AddOns.GetAddOnMetadata and C_AddOns.GetAddOnMetadata("FairPrice", "Version")) or "")
end)

-- Slash ---------------------------------------------------------------------------

function D.Slash(arg)
	local c = cfg()
	local sub, rest = (arg or ""):match("^(%S*)%s*(.-)$")
	if sub == "on" or sub == "off" then
		c.diag = sub == "on"
		print("|cff66ccffFairPrice|r: diagnostic log " .. sub)
	elseif sub == "chat" then
		c.diagChat = c.diagChat == false
		print("|cff66ccffFairPrice|r: stall lines in chat " .. (c.diagChat and "on" or "off"))
	elseif sub == "now" then
		D.Log("MARK", "/fp diag now")
		for _, line in ipairs(D.Snapshot()) do
			D.Log("STATE", "%s", line)
			print("|cff66ccffFairPrice diag|r: " .. line)
		end
	elseif sub == "mark" then
		D.Log("MARK", "%s", rest ~= "" and rest or "(mark)")
		print("|cff66ccffFairPrice|r: noted in the log")
	elseif sub == "clear" then
		for i = #D.lines, 1, -1 do D.lines[i] = nil end
		last = nil
		print("|cff66ccffFairPrice|r: diagnostic log cleared")
	else
		print(string.format("|cff66ccffFairPrice|r: diagnostic log %s, %d lines. It's saved when you /reload or log out. /fp diag now|mark <note>|chat|on|off|clear",
			on() and "on" or "off", #D.lines))
	end
end
