--[[
	FairPrice item data log: a chat line while the game is loading item data
	from the server in the background, and which addon asked for it.

	The game fetches an item's name, level and stats from the server the
	first time anything asks about it. The auction house waits on the same
	queue for its "loading item info", so a flood of requests from addons
	can stall it.

	Every 5 seconds with activity:
	  FairPrice: item data: 42 arrived (3 failed) in 5s - asked by FairPrice 30, Auctionator 12
	and once it goes quiet: "item data loading finished (N items)".

	"arrived" counts every item the server sent, whoever asked (the game's
	GET_ITEM_INFO_RECEIVED). "asked by" counts explicit load requests
	(C_Item.RequestLoadItemData...), by addon folder. Items asked for
	implicitly, by calling GetItemInfo on an unknown item, show up only in
	"arrived".

	Also logs the auction house's throttle: when the server queues or drops
	your searches, and when it's ready again.

	/fp itemlog   turn the log on or off (on by default)
--]]

local FP = FairPrice
local IL = {}
FP.ItemLog = IL

IL.INTERVAL = 5

local arrived, failed, total = 0, 0, 0
local askedBy = {}
local active = false

local function on() return FP.Config().itemLog ~= false end

-- Which addon a request came from: the first AddOns folder on the stack
-- that isn't Blizzard's own.
function IL.Caller(stack)
	stack = stack or (debugstack and debugstack(3, 6, 0)) or ""
	for name in stack:gmatch("AddOns[/\\]([^/\\]+)[/\\]") do
		if not name:match("^Blizzard_") then return name end
	end
	return "the game"
end

local function noteRequest()
	if not on() then return end
	local who = IL.Caller()
	askedBy[who] = (askedBy[who] or 0) + 1
end

if C_Item then
	if C_Item.RequestLoadItemDataByID then hooksecurefunc(C_Item, "RequestLoadItemDataByID", noteRequest) end
	if C_Item.RequestLoadItemData then hooksecurefunc(C_Item, "RequestLoadItemData", noteRequest) end
end

function IL.Summary()
	local parts = {}
	for who, n in pairs(askedBy) do parts[#parts + 1] = { who, n } end
	table.sort(parts, function(a, b) return a[2] > b[2] end)
	local list = {}
	for _, p in ipairs(parts) do list[#list + 1] = p[1] .. " " .. p[2] end
	local text = string.format("item data: %d arrived%s in %ds", arrived,
		failed > 0 and string.format(" (%d failed)", failed) or "", IL.INTERVAL)
	if #list > 0 then text = text .. " - asked by " .. table.concat(list, ", ") end
	return text
end

function IL.Tick()
	if not on() then
		arrived, failed, askedBy = 0, 0, {}
		return nil
	end
	local busy = arrived > 0 or failed > 0 or next(askedBy) ~= nil
	local line
	if busy then
		line = IL.Summary()
		total = total + arrived
		active = true
	elseif active then
		line = string.format("item data loading finished (%d items)", total)
		active, total = false, 0
	end
	if line then print("|cff66ccffFairPrice|r: " .. line) end
	arrived, failed, askedBy = 0, 0, {}
	return line
end

-- The auction house's own throttle: the server queues (or drops) searches
-- when too many are sent, for a while after a full scan too. Logged as it
-- happens, and once when it's ready again.
local ahQueued, ahDropped, ahThrottled, ahSince = 0, 0, false, nil
function IL.AHEvent(event)
	if not on() then return nil end
	local line
	if event == "AUCTION_HOUSE_THROTTLED_MESSAGE_QUEUED" then
		ahQueued = ahQueued + 1
		if not ahThrottled then
			ahThrottled = true
			ahSince = GetTime and GetTime()
			line = "auction house is throttling your searches (the server queued one) - they'll go through, just slowly"
		end
	elseif event == "AUCTION_HOUSE_THROTTLED_MESSAGE_DROPPED" then
		ahDropped = ahDropped + 1
		line = "auction house dropped a search (too many at once) - click refresh or search again"
	elseif event == "AUCTION_HOUSE_THROTTLED_SYSTEM_READY" and ahThrottled then
		line = string.format("auction house throttle cleared (%d queued, %d dropped)", ahQueued, ahDropped)
		if ahSince and GetTime then line = line .. string.format(" after %.0fs", GetTime() - ahSince) end
		ahThrottled, ahQueued, ahDropped = false, 0, 0
	end
	if line then print("|cff66ccffFairPrice|r: " .. line) end
	return line
end

local f = CreateFrame("Frame")
f:RegisterEvent("GET_ITEM_INFO_RECEIVED")
for _, e in ipairs({ "AUCTION_HOUSE_THROTTLED_MESSAGE_QUEUED", "AUCTION_HOUSE_THROTTLED_MESSAGE_DROPPED",
	"AUCTION_HOUSE_THROTTLED_SYSTEM_READY" }) do
	pcall(f.RegisterEvent, f, e)
end
f:SetScript("OnEvent", function(_, event, _, success)
	if event == "GET_ITEM_INFO_RECEIVED" then
		if success == false then failed = failed + 1 else arrived = arrived + 1 end
	else
		IL.AHEvent(event)
	end
end)
if C_Timer and C_Timer.NewTicker then C_Timer.NewTicker(IL.INTERVAL, function() pcall(IL.Tick) end) end

function IL.Count(n, bad) arrived, failed = arrived + (n or 0), failed + (bad or 0) end -- for tests
function IL.Ask(who, n) askedBy[who] = (askedBy[who] or 0) + (n or 1) end -- for tests
