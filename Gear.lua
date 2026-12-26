--[[
	FairPrice gear watch: upgrades for you on the auction house, scored with
	your class's stat priority (own lists for hunters and Ret paladins), flagged
	when they're listed under their normal price.

	- Listings come from AHledger's newest scan for your faction (every item
	  listed), so it works wherever you are once a scan has been taken.
	- Pawn reads each item's stats (it parses tooltips reliably); FairPrice
	  applies its own weights, not Pawn's scale.
	- Usable by a hunter: cloth or leather (mail from 40), bows, guns,
	  crossbows, axes, swords, polearms, staves, daggers, fist weapons,
	  thrown; jewelry, cloaks, trinkets.
	- Only what you're trained to use (weapon skills, armor types).
	- Required level up to your level + 2 (setting), so you can buy just before.
	- Compared against what you're wearing in that slot (rings and trinkets:
	  the weaker one; two-handers: main hand plus off hand).
	- A deal: listed at least 20% under AHledger's 7-day median for the item.

	Items with random stats ("of the Monkey" and so on) can't be scored from
	the scan, which only has the item number: they're counted and skipped.

	/fp gear          list the best upgrades listed now
	/fp gear alerts   toggle the chat note when a new upgrade deal shows up
	/fp gear watch    toggle keeping AHledger's watchlist in step with your upgrades

	Every upgrade found is put on AHledger's watchlist with a "20% under its
	30-day median" alert (it syncs to your ahledger.com account too). Items
	FairPrice added come off again once they stop being upgrades; items you
	added yourself are never touched.
--]]

local FP = FairPrice
local G = {}
FP.Gear = G

-- Weights in Agility-equivalents, from the stat tier list:
-- S ranged weapon DPS (1 DPS ~ 14 ranged AP ~ 7 Agility), S hit up to the hit target (8% by default)
-- cap, A Agility and crit, B Stamina / Intellect / ranged AP, C armor and
-- Spirit, D Strength and melee.
G.WEIGHTS = {
	RangedDps = 7,
	HitRating = 10,   -- per 1%, until your total hit (gear, racial) reaches the target
	CritRating = 9,   -- per 1%
	Agility = 1,
	Stamina = 0.25,   -- BM leveling: the pet takes the hits and fights are win-or-run, so HP rarely decides them
	Intellect = 0.35,
	Rap = 0.5,
	Ap = 0.5,         -- Classic: counts for ranged too
	Armor = 0.02,
	Spirit = 0.1,
	Strength = 0.1,
	MeleeDps = 0.5,
}
G.HUNTER_WEIGHTS = G.WEIGHTS

-- Retribution paladin, leveling, in Strength-equivalents. Weapon DPS leads by
-- a wide margin (1 DPS = 14 AP = 7 Strength). Forever's Holy Strike,
-- Judgements and Consecration scale with spell power, so that counts too. You
-- take the hits yourself, so Stamina is worth more than on the hunter.
G.PALADIN_WEIGHTS = {
	MeleeDps = 7,
	HitRating = 10,   -- per 1%, until the hit target
	CritRating = 8,   -- per 1%
	ExpertiseRating = 7, -- per 1%
	Strength = 1,
	SpellDamage = 0.7,
	SpellPower = 0.7,
	HolySpellDamage = 0.7,
	Agility = 0.5,    -- crit and dodge; no attack power for paladins
	Stamina = 0.5,
	Ap = 0.45,
	Intellect = 0.4,
	Spirit = 0.3,
	Armor = 0.02,
}

-- FairPrice's own lists. tree: only while that talent tree leads (or before
-- you have talents); on another tree Pawn's scale for it is used instead.
G.CLASS_LISTS = {
	HUNTER = { weights = G.HUNTER_WEIGHTS, source = "FairPrice's hunter leveling list", unit = "Agi-equiv",
		scaleID = "HunterLeveling", label = "Hunter leveling (FairPrice)", color = "abd473" },
	PALADIN = { weights = G.PALADIN_WEIGHTS, source = "FairPrice's Retribution leveling list", unit = "Str-equiv", tree = 3,
		scaleID = "PaladinRetLeveling", label = "Retribution leveling (FairPrice)", color = "f48cba" },
}

-- Settings that belong to a class, not the account (hit from racials and
-- talents, hit target, whose stat list). The hunter keeps the original names.
local function classKey(key)
	local class = UnitClass and select(2, UnitClass("player"))
	if class == nil or class == "HUNTER" then return key end
	return key .. "_" .. class
end
function G.ClassSetting(key) return FP.Config()[classKey(key)] end
function G.SetClassSetting(key, v) FP.Config()[classKey(key)] = v end
G.HIT_CAP = 8 -- default target; /fp gear hitcap <n> (5 = mobs your level, 8 = bosses 3 levels up)
G.SPELL_HIT_CAP = 4

function G.HitCap()
	return tonumber(G.ClassSetting("gearHitCap")) or G.HIT_CAP
end

--[[ Whose stat priority: your class and talent tree.
	- Hunters and Retribution paladins (or a paladin with no talents yet):
	  FairPrice's own leveling lists above, unless /fp gear scale pawn picks
	  Pawn's scale for your tree instead.
	- Everyone else: Pawn's scale for your class and the talent tree you
	  have the most points in (Pawn ships one per tree for Forever; druids get
	  Feral damage for the Feral tree). While you're under 60, Stamina counts
	  at least half as much as your main stat: Pawn's scales are made for level
	  60 raiding, where healers keep you alive.
	Without Pawn, other classes get no gear scores (Pawn also reads the
	stats). --]]
G.PAWN_SPEC = { DRUID = { 1, 2, 4 } } -- talent tree -> Pawn spec, where they differ
G.LEVELING_STAMINA = 0.5

function G.Spec()
	if not GetNumTalentTabs then return nil, 0 end
	local best, bestPts = nil, 0
	for tab = 1, GetNumTalentTabs() or 0 do
		local pts
		if GetTalentTabInfo then
			local r = { GetTalentTabInfo(tab) }
			pts = (type(r[3]) == "number" and r[3]) or (type(r[5]) == "number" and r[5]) or nil
		end
		if not pts and GetNumTalents and GetTalentInfo then
			pts = 0
			for i = 1, GetNumTalents(tab) or 0 do pts = pts + (tonumber((select(5, GetTalentInfo(tab, i)))) or 0) end
		end
		if (pts or 0) > bestPts then best, bestPts = tab, pts end
	end
	return best, bestPts
end

function G.PawnScaleName(class, tab)
	if not class then return nil end
	local spec = tab and ((G.PAWN_SPEC[class] and G.PAWN_SPEC[class][tab]) or tab) or 1
	return '"Classic":' .. class .. spec
end

-- FairPrice's own list for your class and tree, or nil when Pawn's applies.
function G.OwnList()
	local class = UnitClass and select(2, UnitClass("player"))
	local list = G.CLASS_LISTS[class or "HUNTER"]
	if not list or G.ClassSetting("gearScale") == "pawn" then return nil end
	if list.tree then
		local tree = G.Spec()
		if tree and tree ~= list.tree then return nil end
	end
	return list
end

local weightsCache, weightsAt = nil, -1000
function G.ResetWeights() weightsCache = nil end

-- weights, where they come from, and the unit gains are shown in
function G.ActiveWeights()
	local now = GetTime and GetTime() or 0
	if weightsCache and now - weightsAt < 5 then return weightsCache[1], weightsCache[2], weightsCache[3] end
	local class = UnitClass and select(2, UnitClass("player"))
	local w, source, unit
	local own = G.OwnList()
	if own then
		w, source, unit = own.weights, own.source, own.unit
	else
		local name = G.PawnScaleName(class or "HUNTER", (G.Spec()))
		local scale = name and PawnCommon and PawnCommon.Scales and PawnCommon.Scales[name]
		if scale and type(scale.Values) == "table" then
			w = {}
			local main = 0
			for k, v in pairs(scale.Values) do
				if type(v) == "number" and v ~= 0 then w[k] = v end
			end
			for _, k in ipairs({ "Agility", "Strength", "Intellect" }) do main = math.max(main, w[k] or 0) end
			if (UnitLevel and UnitLevel("player") or 60) < 60 and main > 0 then
				w.Stamina = math.max(w.Stamina or 0, main * G.LEVELING_STAMINA)
			end
			source, unit = "Pawn's " .. (scale.LocalizedName or name) .. " scale", "pts"
		elseif G.CLASS_LISTS[class or "HUNTER"] then
			local list = G.CLASS_LISTS[class or "HUNTER"]
			w, source, unit = list.weights, list.source .. " (Pawn's scale isn't loaded)", list.unit
		else
			w, source, unit = {}, "nothing (needs Pawn for your class)", "pts"
		end
	end
	weightsCache, weightsAt = { w, source, unit }, now
	return w, source, unit
end
function G.Unit() return select(3, G.ActiveWeights()) end
G.LEVEL_AHEAD = 3
G.DEAL = 0.20

local SLOTS = {
	INVTYPE_HEAD = { 1 }, INVTYPE_NECK = { 2 }, INVTYPE_SHOULDER = { 3 },
	INVTYPE_CHEST = { 5 }, INVTYPE_ROBE = { 5 }, INVTYPE_WAIST = { 6 },
	INVTYPE_LEGS = { 7 }, INVTYPE_FEET = { 8 }, INVTYPE_WRIST = { 9 },
	INVTYPE_HAND = { 10 }, INVTYPE_FINGER = { 11, 12 }, INVTYPE_TRINKET = { 13, 14 },
	INVTYPE_CLOAK = { 15 }, INVTYPE_WEAPON = { 16 }, INVTYPE_WEAPONMAINHAND = { 16 },
	INVTYPE_WEAPONOFFHAND = { 17 }, INVTYPE_2HWEAPON = { 16 },
	INVTYPE_RANGED = { 18 }, INVTYPE_RANGEDRIGHT = { 18 }, INVTYPE_THROWN = { 18 },
	INVTYPE_SHIELD = { 17 }, INVTYPE_HOLDABLE = { 17 }, INVTYPE_RELIC = { 18 },
}
-- weapon subclasses a hunter can use
local WEAPONS = { [0] = true, [1] = true, [2] = true, [3] = true, [6] = true, [7] = true,
	[8] = true, [10] = true, [13] = true, [15] = true, [16] = true, [18] = true }

local function cfg()
	local c = FP.Config()
	if c.gearAlerts == nil then c.gearAlerts = true end
	return c
end

-- Proficiency spells: an item counts only if you've been trained in it
-- (weapon skills from a weapon master, mail at 40).
G.PROFICIENCY = {
	weapon = {
		[0] = { 196, "Axes" }, [1] = { 197, "Two-Handed Axes" }, [2] = { 264, "Bows" },
		[3] = { 266, "Guns" }, [6] = { 200, "Polearms" }, [7] = { 201, "Swords" },
		[8] = { 202, "Two-Handed Swords" }, [10] = { 227, "Staves" }, [13] = { 15590, "Fist Weapons" },
		[15] = { 1180, "Daggers" }, [16] = { 2567, "Thrown" }, [18] = { 5011, "Crossbows" },
		[4] = { 198, "Maces" }, [5] = { 199, "Two-Handed Maces" }, [19] = { 5009, "Wands" },
	},
	armor = { [1] = { 9078, "Cloth" }, [2] = { 9077, "Leather" }, [3] = { 8737, "Mail" },
		[4] = { 750, "Plate Mail" }, [6] = { 9116, "Shield" } },
}
-- relics (librams, idols, totems): only the class that uses them
G.RELIC_CLASS = { [7] = "PALADIN", [8] = "DRUID", [9] = "SHAMAN" }

local skillCache, skillCacheAt = nil, 0
local function knownSkills()
	local now = GetTime and GetTime() or 0
	if skillCache and now - skillCacheAt < 30 then return skillCache end
	local known = {}
	if GetNumSkillLines and GetSkillLineInfo then
		for i = 1, GetNumSkillLines() do
			local name, isHeader = GetSkillLineInfo(i)
			if name and not isHeader then known[name] = true end
		end
	end
	skillCache, skillCacheAt = known, now
	return known
end

-- Does the game report proficiencies at all? (Every hunter knows some.)
local spellsWorkCache, spellsWorkAt = nil, -1000
local function spellsWork()
	if not IsPlayerSpell then return false end
	local now = GetTime and GetTime() or 0
	if spellsWorkCache ~= nil and now - spellsWorkAt < 30 then return spellsWorkCache end
	local ok = false
	for _, group in pairs(G.PROFICIENCY) do
		for _, e in pairs(group) do
			if IsPlayerSpell(e[1]) then ok = true break end
		end
		if ok then break end
	end
	spellsWorkCache, spellsWorkAt = ok, now
	return ok
end

function G.ResetCaches()
	spellsWorkCache, skillCache = nil, nil
	if G.ResetHit then G.ResetHit() end
	if G.ResetWeights then G.ResetWeights() end
	if G.ResetRequirementCaches then G.ResetRequirementCaches() end
end

-- true / false, or nil when the game can't tell (then nothing is filtered out)
local function trained(entry)
	if not entry then return false end
	local spell, skill = entry[1], entry[2]
	if spellsWork() then return IsPlayerSpell(spell) == true end
	local skills = knownSkills()
	if next(skills) then return skills[skill] == true end
	return nil
end

function G.Usable(classID, subclassID, level)
	local class = UnitClass and select(2, UnitClass("player"))
	local hunter = class == nil or class == "HUNTER"
	if classID == 2 then
		if hunter and not WEAPONS[subclassID] then return false end
		local p = G.PROFICIENCY.weapon[subclassID]
		if not p then return false end
		return trained(p) ~= false
	end
	if classID == 4 then
		if subclassID == 0 then return true end -- rings, necks, trinkets, cloaks, off-hand frills
		if G.RELIC_CLASS[subclassID] then return G.RELIC_CLASS[subclassID] == class end
		if hunter and (subclassID == 3 and (level or 0) < 40 or subclassID == 4 or subclassID == 6) then return false end
		local p = G.PROFICIENCY.armor[subclassID]
		if not p then return false end
		return trained(p) ~= false
	end
	return false
end

--[[ Profession and class requirements, from the item's tooltip:
	"Requires Engineering (100)" needs that profession at that skill or more,
	"Classes: Mage" needs your class. Read only for items the game already has
	(reading an unknown item's tooltip would ask the server for it), and
	remembered per item. --]]
local function toPattern(fmt)
	fmt = fmt:gsub("([%(%)%.%+%-%*%?%[%]%^%$])", "%%%1")
	fmt = fmt:gsub("%%%d%$", "%%") -- "%1$s" style
	fmt = fmt:gsub("%%s", "(.+)"):gsub("%%d", "(%%d+)")
	return "^" .. fmt .. "$"
end
local SKILL_PATTERN = toPattern(ITEM_MIN_SKILL or "Requires %s (%d)")
local CLASS_PATTERN = toPattern(ITEM_CLASSES_ALLOWED or "Classes: %s")
G.SKILL_PATTERN, G.CLASS_PATTERN = SKILL_PATTERN, CLASS_PATTERN

local function tooltipLines(id)
	local cached = C_Item.IsItemDataCachedByID
	if cached and not cached(id) then return nil end
	if C_TooltipInfo and C_TooltipInfo.GetItemByID then
		local ok, data = pcall(C_TooltipInfo.GetItemByID, id)
		if ok and data and data.lines then
			local out = {}
			for _, l in ipairs(data.lines) do if l.leftText then out[#out + 1] = l.leftText end end
			return out
		end
	end
	if not CreateFrame then return nil end
	G.scanTip = G.scanTip or CreateFrame("GameTooltip", "FairPriceScanTip", nil, "GameTooltipTemplate")
	local tip = G.scanTip
	tip:SetOwner(WorldFrame, "ANCHOR_NONE")
	tip:ClearLines()
	if not pcall(tip.SetItemByID, tip, id) then return nil end
	local out = {}
	for i = 1, tip:NumLines() or 0 do
		local fs = _G["FairPriceScanTipTextLeft" .. i]
		local t = fs and fs:GetText()
		if t then out[#out + 1] = t end
	end
	tip:Hide()
	return out
end
G.TooltipLines = function(id)
	local ok, lines = pcall(tooltipLines, id)
	return ok and lines or nil
end

local reqCache = {}
local profCache, profCacheAt = nil, -1000
-- A tooltip still loading has only the item's name or a "Retrieving" line; read
-- as it is, it would look like an item with no requirements.
local function tooltipReady(lines)
	if not lines or #lines < 3 then return false end
	for _, text in ipairs(lines) do
		if text == (RETRIEVING_ITEM_INFO or "Retrieving item information") then return false end
	end
	return true
end
-- {skill = "Engineering", rank = 100, classes = "Mage"}, false for none, nil
-- when the item isn't loaded yet.
function G.Requirements(id)
	if reqCache[id] ~= nil then return reqCache[id] end
	local lines = G.TooltipLines(id)
	if not tooltipReady(lines) then return nil end
	local req = {}
	for _, text in ipairs(lines) do
		text = text:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", "")
		local skill, rank = text:match(SKILL_PATTERN)
		if skill and tonumber(rank) then req.skill, req.rank = skill, tonumber(rank) end
		local classes = text:match(CLASS_PATTERN)
		if classes then req.classes = classes end
	end
	if not req.skill and not req.classes then req = false end
	reqCache[id] = req
	return req
end

function G.ResetRequirementCaches()
	reqCache = {}
	profCache = nil
end

-- Your professions and their skill: {Engineering = 85, ...}, nil if the game
-- won't say.
function G.Professions()
	local now = GetTime and GetTime() or 0
	if profCache and now - profCacheAt < 30 then return profCache end
	local known, any = {}, false
	if GetProfessions and GetProfessionInfo then
		local list = { GetProfessions() }
		for i = 1, 6 do
			local index = list[i]
			if index then
				local name, _, rank = GetProfessionInfo(index)
				if name then known[name] = rank or 0; any = true end
			end
		end
	end
	if GetNumSkillLines and GetSkillLineInfo then
		for i = 1, GetNumSkillLines() do
			local name, isHeader, _, rank = GetSkillLineInfo(i)
			if name and not isHeader then
				known[name] = math.max(known[name] or 0, rank or 0)
				any = true
			end
		end
	end
	profCache, profCacheAt = any and known or nil, now
	return profCache
end

-- Can you use it, as far as professions and class go? true / false, or nil
-- when the item isn't loaded yet (then nothing is filtered out).
function G.MeetsRequirements(id)
	local req = G.Requirements(id)
	if req == nil then return nil end
	if req == false then return true end
	if req.classes then
		local className = UnitClass and UnitClass("player")
		local found = false
		if className then
			for c in req.classes:gmatch("[^,]+") do
				if c:match("^%s*(.-)%s*$") == className then found = true end
			end
		end
		if not found then return false end
	end
	if req.skill then
		local profs = G.Professions()
		if not profs then return nil end
		if (profs[req.skill] or 0) < req.rank then return false end
	end
	return true
end

-- The gear check scores items up to this many levels above you, whatever the
-- level cap, so changing the cap is only a filter (see G.ApplyLevelCap).
G.EVAL_AHEAD = 10

-- How far above your level to look (setting, default 3).
function G.LevelsAhead()
	local v = tonumber(FP.Config().gearLevelsAhead)
	if v == nil then return G.LEVEL_AHEAD end
	return math.max(0, math.min(10, v))
end

-- Change how far above your level to look, from the gear panel, the options
-- or /fp gear levels. Uses what the last gear check already scored (it covers
-- up to G.EVAL_AHEAD levels above you), so nothing is asked of the server:
-- the list, the dual-wield pairs, the watchlist and the panel just refilter.
function G.SetLevelsAhead(v)
	v = math.max(0, math.min(10, math.floor(tonumber(v) or G.LEVEL_AHEAD)))
	FP.Config().gearLevelsAhead = v
	if G.last and G.last.all then
		G.ApplyLevelCap()
		pcall(G.SyncWatchlist, G.last.list)
	elseif G.CheckNew then
		pcall(G.CheckNew) -- no gear check yet this session
	end
	local panel = FP.WatchPanel
	if panel and panel.Refresh then pcall(panel.Refresh) end
	return v
end

--[[ Gear types you've left out of the gear finder, per class (the options
	page lists the types your class can use). Left-out types are still scored
	by the gear check, so switching one back on needs no new data; they're
	filtered out of the upgrade list, the dual-wield pairs, the watchlist, the
	panel and the loot roll marker. Hunters leave out thrown weapons by
	default: Auto Shot and the hunter shots need a bow, gun or crossbow. --]]
G.EXCLUDABLE = {
	{ key = "w2", label = "Bows", classID = 2, sub = 2 },
	{ key = "w3", label = "Guns", classID = 2, sub = 3 },
	{ key = "w18", label = "Crossbows", classID = 2, sub = 18 },
	{ key = "w16", label = "Thrown", classID = 2, sub = 16 },
	{ key = "w19", label = "Wands", classID = 2, sub = 19 },
	{ key = "w0", label = "One-hand axes", classID = 2, sub = 0 },
	{ key = "w7", label = "One-hand swords", classID = 2, sub = 7 },
	{ key = "w4", label = "One-hand maces", classID = 2, sub = 4 },
	{ key = "w15", label = "Daggers", classID = 2, sub = 15 },
	{ key = "w13", label = "Fist weapons", classID = 2, sub = 13 },
	{ key = "w1", label = "Two-hand axes", classID = 2, sub = 1 },
	{ key = "w8", label = "Two-hand swords", classID = 2, sub = 8 },
	{ key = "w5", label = "Two-hand maces", classID = 2, sub = 5 },
	{ key = "w6", label = "Polearms", classID = 2, sub = 6 },
	{ key = "w10", label = "Staves", classID = 2, sub = 10 },
	{ key = "a1", label = "Cloth armor", classID = 4, sub = 1 },
	{ key = "a2", label = "Leather armor", classID = 4, sub = 2 },
	{ key = "a3", label = "Mail armor", classID = 4, sub = 3 },
	{ key = "a4", label = "Plate armor", classID = 4, sub = 4 },
	{ key = "a6", label = "Shields", classID = 4, sub = 6 },
	{ key = "held", label = "Held in off-hand", equipLoc = "INVTYPE_HOLDABLE" },
}
G.DEFAULT_EXCLUDE = { HUNTER = { w16 = true } }

local function playerClass() return (UnitClass and select(2, UnitClass("player"))) or "HUNTER" end

-- This class's left-out set (a table of key = true).
function G.ExcludedSet()
	local c = FP.Config()
	c.gearExclude = c.gearExclude or {}
	local class = playerClass()
	if c.gearExclude[class] == nil then
		local d = {}
		for k, v in pairs(G.DEFAULT_EXCLUDE[class] or {}) do d[k] = v end
		c.gearExclude[class] = d
	end
	return c.gearExclude[class]
end

function G.ExcludeKey(classID, subclassID, equipLoc)
	if equipLoc == "INVTYPE_HOLDABLE" then return "held" end
	if classID == 2 then return "w" .. tostring(subclassID) end
	if classID == 4 and subclassID and subclassID ~= 0 then return "a" .. tostring(subclassID) end
	return nil
end

function G.IsExcluded(classID, subclassID, equipLoc)
	local key = G.ExcludeKey(classID, subclassID, equipLoc)
	return key ~= nil and G.ExcludedSet()[key] == true
end

-- From an item id or link (GetItemInfoInstant: no server request).
function G.IsExcludedItem(item)
	local instant = C_Item.GetItemInfoInstant or GetItemInfoInstant
	local _, _, _, equipLoc, _, classID, subclassID = instant(item)
	return G.IsExcluded(classID, subclassID, equipLoc)
end

-- Turn a type on or off for this class; everything refilters right away.
function G.SetExcluded(key, on)
	G.ExcludedSet()[key] = on and true or nil
	if G.last and G.last.all then
		G.ApplyLevelCap()
		pcall(G.SyncWatchlist, G.last.list)
	end
	local panel = FP.WatchPanel
	if panel and panel.Refresh then pcall(panel.Refresh) end
end

-- Types your class can use at all (by level 60), for the options page.
function G.ExcludableForClass()
	local out = {}
	for _, t in ipairs(G.EXCLUDABLE) do
		if t.equipLoc or G.Usable(t.classID, t.sub, 60) then out[#out + 1] = t end
	end
	return out
end

-- Usable by you and within the level range.
function G.Eligible(id)
	local instant = C_Item and C_Item.GetItemInfoInstant or GetItemInfoInstant
	local _, _, _, equipLoc, _, classID, subclassID = instant(id)
	if not SLOTS[equipLoc] then return false end
	if G.IsExcluded(classID, subclassID, equipLoc) then return false end
	local level = UnitLevel("player")
	if not G.Usable(classID, subclassID, level) then return false end
	local _, _, _, _, reqLevel = C_Item.GetItemInfo(id)
	if reqLevel and reqLevel > level + G.LevelsAhead() then return false end
	if G.MeetsRequirements(id) == false then return false end
	return true
end

local function statsOf(link)
	if not (PawnGetItemData and link) then return nil end
	local ok, item = pcall(PawnGetItemData, link)
	if not ok or not item or not item.Link then return nil end
	return item.UnenchantedStats or item.Stats
end

-- Hit from gear you're wearing (to apply the cap).
function G.EquippedHit()
	local hit, spell = 0, 0
	for slot = 1, 18 do
		local s = statsOf(GetInventoryItemLink("player", slot))
		if s and s.HitRating then hit = hit + s.HitRating end
		if s and s.SpellHitRating then spell = spell + s.SpellHitRating end
	end
	G.spellHitRoom = G.SPELL_HIT_CAP - spell
	return hit
end

--[[ Hit: your total from the game (gear plus racials and talents: a Dwarf's
	+1% shows up here), and how much of it each equipped item gives. An item's
	hit counts only up to the cap, measured without the item it would replace:
	swapping +1% gloves for +2% ones at 7% total is worth +1%, not +0. --]]
local hitState, hitStateAt = nil, -1000
function G.ResetHit() hitState = nil end
function G.HitState()
	local now = GetTime and GetTime() or 0
	if hitState and now - hitStateAt < 2 then return hitState end
	local per, gear, spell = {}, 0, 0
	for slot = 1, 18 do
		local st = statsOf(GetInventoryItemLink("player", slot))
		local h = st and tonumber(st.HitRating) or 0
		per[slot] = h
		gear = gear + h
		if st and st.SpellHitRating then spell = spell + st.SpellHitRating end
	end
	-- The game's own number, where addons may read it. Forever marks it a
	-- "secret value" (addons can't compare or add it), so it's checked with
	-- issecretvalue first, and only ever used inside a pcall.
	local game, hidden = 0, false
	for _, fn in ipairs({ "GetHitModifier", "GetRangedHitModifier" }) do
		local f = _G[fn]
		if f then
			local ok, v = pcall(f)
			if ok and v ~= nil then
				if issecretvalue and issecretvalue(v) then
					hidden = true
				elseif type(v) == "number" then
					local okCmp, bigger = pcall(function() return v > game end)
					if okCmp and bigger then game = v end
				end
			end
		end
	end
	-- hit from outside gear (racials, talents) that you've told FairPrice about
	local bonus = tonumber(G.ClassSetting("gearHitBonus")) or 0
	G.spellHitRoom = G.SPELL_HIT_CAP - spell
	hitState, hitStateAt = { total = math.max(gear + bonus, game), gear = gear, bonus = bonus, per = per, hidden = hidden }, now
	return hitState
end

-- % of hit still useful, with the items in these slots taken off
function G.HitRoom(slots)
	local st = G.HitState()
	local base = st.total
	for _, slot in ipairs(slots or {}) do base = base - (st.per[slot] or 0) end
	return G.HitCap() - base
end

-- Score in Agility-equivalents. hitRoom: % of hit still under the cap.
function G.Score(stats, hitRoom)
	if not stats then return 0 end
	local total = 0
	for stat, w in pairs((G.ActiveWeights())) do
		local v = stats[stat]
		if type(v) == "number" then
			if stat == "HitRating" then v = math.min(v, math.max(0, hitRoom or G.HitRoom())) end
			if stat == "SpellHitRating" then v = math.min(v, math.max(0, G.spellHitRoom or G.SPELL_HIT_CAP)) end
			total = total + v * w
		end
	end
	return total
end

-- Stats of what you're wearing in a slot: false for an empty slot, nil when
-- Pawn can't read it right now (then that slot isn't compared at all, rather
-- than treating your item as worth nothing). Tries the item's link, Pawn's
-- own inventory reader (without enchants), then the plain item.
function G.EquippedStats(slot)
	local link = GetInventoryItemLink("player", slot)
	if not link then return false end
	local st = statsOf(link)
	if st then return st end
	if PawnGetItemDataForInventorySlot then
		local ok, item = pcall(PawnGetItemDataForInventorySlot, slot, true)
		if ok and item and (item.UnenchantedStats or item.Stats) then return item.UnenchantedStats or item.Stats end
	end
	local id = tonumber(link:match("item:(%d+)"))
	local plain = id and select(2, C_Item.GetItemInfo(id))
	if plain then
		st = statsOf(plain)
		if st then return st end
	end
	return nil
end

local function equippedScore(slot, hitRoom)
	local st = G.EquippedStats(slot)
	if st == false then return 0 end
	if st == nil then return nil end
	return G.Score(st, hitRoom)
end

-- Score of what the item would replace.
-- The score of what an item would replace (the weakest of ring/trinket
-- slots), and the hit room to score the new item with: the room without the
-- replaced item(s).
function G.CurrentFor(equipLoc, hitRoom)
	local slots = SLOTS[equipLoc]
	if not slots then return nil end
	if equipLoc == "INVTYPE_2HWEAPON" then
		local room = G.HitRoom({ 16, 17 })
		local a, b = equippedScore(16, room), equippedScore(17, room)
		if a == nil or b == nil then return nil end
		return a + b, room
	end
	local worst, worstRoom
	for _, slot in ipairs(slots) do
		local room = G.HitRoom({ slot })
		local s = equippedScore(slot, room)
		if s == nil then return nil end -- can't read what you wear there: don't guess
		if not worst or s < worst then worst, worstRoom = s, room end
	end
	return worst, worstRoom
end

local function replaceGain(stats, equipLoc)
	local current, room = G.CurrentFor(equipLoc)
	if current == nil then
		G.unreadable = (G.unreadable or 0) + 1
		return nil
	end
	return G.Score(stats, room) - current
end

local function newestScan()
	local scans = AHledgerDB and AHledgerDB.scans
	if type(scans) ~= "table" then return nil end
	local faction = UnitFactionGroup and UnitFactionGroup("player")
	local best
	for _, s in ipairs(scans) do
		if type(s) == "table" and type(s.data) == "string" and s.ts
			and (not s.faction or not faction or s.faction == faction)
			and (not best or s.ts > best.ts) then
			best = s
		end
	end
	return best
end

-- Lowest buyout and count per item for gear a hunter could use.
local function gearListings(data)
	local out = {}
	local instant = C_Item and C_Item.GetItemInfoInstant or GetItemInfoInstant
	local level = UnitLevel("player")
	for id, stack, buyout in data:gmatch("(%d+):(%d+):(%d+):%d+:%d+") do
		id, stack, buyout = tonumber(id), tonumber(stack), tonumber(buyout)
		if stack == 1 and buyout > 0 then
			local o = out[id]
			if o then
				o.count = o.count + 1
				if buyout < o.price then o.price = buyout end
			elseif o == nil then
				local _, _, _, equipLoc, _, classID, subclassID = instant(id)
				if SLOTS[equipLoc] and G.Usable(classID, subclassID, level) then
					out[id] = { price = buyout, count = 1, equipLoc = equipLoc }
				else
					out[id] = false
				end
			end
		end
	end
	return out
end

-- Lowest buyout and count per item in the newest scan (any item), cached
-- per scan. Used by the watchlist panel.
local lowestCache = { ts = nil, map = nil }
function G.LowestListed(id)
	local scan = newestScan()
	if not scan then return nil end
	if lowestCache.ts ~= scan.ts then
		local map = {}
		for iid, stack, buyout in scan.data:gmatch("(%d+):(%d+):(%d+):%d+:%d+") do
			iid, stack, buyout = tonumber(iid), tonumber(stack), tonumber(buyout)
			if stack > 0 and buyout > 0 then
				local unit = math.floor(buyout / stack + 0.5)
				local e = map[iid]
				if not e then map[iid] = { price = unit, count = 1 }
				else
					e.count = e.count + 1
					if unit < e.price then e.price = unit end
				end
			end
		end
		lowestCache.ts, lowestCache.map = scan.ts, map
	end
	local e = lowestCache.map[id]
	return e and e.price, e and e.count, scan.ts
end

-- Required level from Questie's item database, which is on disk, so items
-- far above your level are skipped without asking the server about them.
local questieDB
function G.QuestieRequiredLevel(id)
	if questieDB == nil then
		questieDB = false
		if QuestieLoader and QuestieLoader.ImportModule then
			local ok, db = pcall(QuestieLoader.ImportModule, QuestieLoader, "QuestieDB")
			if ok and db and db.QueryItemSingle then questieDB = db end
		end
	end
	if not questieDB then return nil end
	local ok, lv = pcall(questieDB.QueryItemSingle, id, "requiredLevel")
	if ok and type(lv) == "number" then return lv end
	return nil
end

function G.AHOpen()
	local ah = _G.AuctionHouseFrame or _G.AuctionFrame
	return ah ~= nil and ah.IsShown ~= nil and ah:IsShown() and true or false
end

G.MAX_REQUESTS = 150 -- server requests per check; the rest wait for the next one

--[[ Random-stat greens ("... of the Monkey"). AHledger's table keeps only
	item numbers, so these have no stats there. But a full scan
	(C_AuctionHouse.ReplicateItems, which AHledger runs) gives every listing's
	whole item link, suffix included. When one finishes, FairPrice reads the
	links of single green gear listings with a suffix, keeps the cheapest of
	each kind, and scores them like any other item (Pawn reads stats from the
	link). Shown in /fp gear and the panel; not put on AHledger's watchlist,
	which watches an item number, every suffix at once. Kept 3 hours. --]]
G.SUFFIX_MAX_AGE, G.SUFFIX_CHUNK = 3 * 3600, 300
-- What makes this listing's stats its own. Classic links carry a random
-- suffix ID in field 7; WoW Forever's carry it as a bonus ID instead
-- ("item:6570::::::::25:1485:::1:12718" = Shimmering Sash of the Eagle).
function G.SuffixOf(link)
	if type(link) ~= "string" then return nil end
	local body = link:match("item:([%-%d:]+)")
	if not body then return nil end
	local f = {}
	for v in (body .. ":"):gmatch("([^:]*):") do f[#f + 1] = v end
	-- f[1] id, f[2] enchant, f[3..6] gems, f[7] suffix, f[8] unique, f[9] level,
	-- f[10] spec, f[11] modifiers, f[12] context, f[13] bonus count, f[14..] bonuses
	local suffix = f[7]
	if suffix and suffix ~= "" and suffix ~= "0" then return suffix end
	local n = tonumber(f[13] or "")
	if n and n > 0 then
		local b = {}
		for i = 14, 13 + n do if f[i] and f[i] ~= "" then b[#b + 1] = f[i] end end
		if #b > 0 then return "b" .. table.concat(b, ".") end
	end
	return nil
end

function G.SuffixStore()
	local c = cfg()
	c.suffixGear = c.suffixGear or { ts = 0, items = {} }
	return c.suffixGear
end

local function sayG(msg) print("|cff66ccffFairPrice|r: " .. msg) end
local function qualityOf(itemID, q)
	if q and q >= 0 then return q end
	if C_Item.GetItemQualityByID then
		local ok, v = pcall(C_Item.GetItemQualityByID, itemID)
		if ok and v and v >= 0 then return v end
	end
	local _, _, v = C_Item.GetItemInfo(itemID)
	return v
end

--[[ Reading the full listing. The game fills it in over many seconds after
	a scan (one REPLICATE_ITEM_LIST_UPDATE per listing whose data arrives,
	tens of thousands of them), and clears it when the auction house closes.
	So FairPrice reads as it fills: the first pass goes through every
	listing; listings whose quality or link hasn't loaded yet are kept and
	looked at again every few seconds until they have, while the auction
	house stays open. What's found is saved after every pass. --]]
local rep = nil  -- { count, pending = {indexes}, found, diag, busy }

local function classify(index, found, diag)
	local getInfo = C_AuctionHouse.GetReplicateItemInfo
	local _, _, stack, quality, _, _, _, _, _, buyout, _, _, _, _, _, _, itemID = getInfo(index)
	if not itemID or itemID <= 0 then return "wait" end
	local _, _, _, equipLoc = (C_Item.GetItemInfoInstant or GetItemInfoInstant)(itemID)
	if not SLOTS[equipLoc] or (stack or 1) ~= 1 or (buyout or 0) <= 0 then return "done" end
	local q = qualityOf(itemID, quality)
	if q == nil then return "wait" end
	if q ~= 2 then return "done" end
	local link = C_AuctionHouse.GetReplicateItemLink(index)
	if not link then return "wait" end
	diag.greens = (diag.greens or 0) + 1
	local suffix = G.SuffixOf(link)
	if not suffix then
		diag.noSuffix = (diag.noSuffix or 0) + 1
		if diag.noSuffix <= 3 then diag["plain" .. diag.noSuffix] = link:gsub("|", "||") end
		return "done"
	end
	diag.suffixed = (diag.suffixed or 0) + 1
	if diag.suffixed <= 3 then diag["sample" .. diag.suffixed] = link:gsub("|", "||") end
	local key = itemID .. ":" .. suffix
	local e = found[key]
	if not e then found[key] = { id = itemID, link = link, price = buyout, count = 1, equipLoc = equipLoc }
	else
		e.count = e.count + 1
		if buyout < e.price then e.price, e.link = buyout, link end
	end
	return "done"
end

-- one pass: every listing the first time, then only the ones still loading
function G.ReplicatePass(manual, sync)
	if not (C_AuctionHouse and C_AuctionHouse.GetNumReplicateItems and C_AuctionHouse.GetReplicateItemLink) then return end
	local count = C_AuctionHouse.GetNumReplicateItems() or 0
	if count <= 0 then
		if manual then sayG("no full auction house scan to read - open the auction house and let AHledger scan (or /ahl scan), and keep it open until FairPrice says how many it read") end
		return
	end
	if rep and rep.busy then rep.again = true return end
	if not rep or rep.count ~= count then
		local all = {}
		for i = 0, count - 1 do all[#all + 1] = i end
		rep = { count = count, pending = all, found = {}, diag = { listings = count }, passes = 0 }
	end
	local todo, waiting, pos = rep.pending, {}, 1
	rep.busy = true
	local function finish()
		rep.busy = false
		rep.pending = waiting
		rep.passes = rep.passes + 1
		local d = rep.diag
		d.loading, d.passes = #waiting, rep.passes
		local n = 0
		for _ in pairs(rep.found) do n = n + 1 end
		d.kinds = n
		local store = G.SuffixStore()
		store.ts = (GetServerTime and GetServerTime()) or time()
		store.items = rep.found
		store.diag = d
		if manual or (#waiting == 0 and not rep.told) then
			rep.told = #waiting == 0
			sayG(string.format("random-stat greens: %d kinds read from %d listings%s", n, count,
				#waiting > 0 and string.format(" (%d listings still loading - keep the auction house open)", #waiting) or ""))
		end
		if n ~= (rep.lastKinds or 0) and G.CheckNew then rep.lastKinds = n; pcall(G.CheckNew) end
		-- look again at what's still loading, for up to about 2 minutes
		if (#waiting > 0 or rep.again) and rep.passes < 40 and C_Timer and C_Timer.After then
			rep.again = false
			local mine = rep
			C_Timer.After(3, function()
				if rep == mine and (not AuctionHouseFrame or AuctionHouseFrame:IsShown()) then G.ReplicatePass() end
			end)
		end
	end
	local function step()
		local stop = math.min(#todo, pos + G.SUFFIX_CHUNK - 1)
		for k = pos, stop do
			local index = todo[k]
			local ok, res = pcall(classify, index, rep.found, rep.diag)
			if not ok then rep.diag.error = tostring(res) elseif res == "wait" then waiting[#waiting + 1] = index end
		end
		pos = stop + 1
		if pos <= #todo and not sync and C_Timer and C_Timer.After then
			C_Timer.After(0, step)
		elseif pos <= #todo then
			step()
		else
			finish()
		end
	end
	step()
end

-- kept for /fp greens and older callers
function G.OnReplicate(manual) G.ReplicatePass(manual) end

do
	local rf = CreateFrame("Frame")
	pcall(rf.RegisterEvent, rf, "REPLICATE_ITEM_LIST_UPDATE")
	pcall(rf.RegisterEvent, rf, "AUCTION_HOUSE_CLOSED")
	rf:SetScript("OnEvent", function(_, event)
		if event == "AUCTION_HOUSE_CLOSED" then
			rep = nil -- the listing is gone; what was found stays saved
			return
		end
		-- start reading on the first update; later passes are timed, not per event
		if not rep and C_Timer and C_Timer.After then
			rep = { count = -1, busy = true }
			C_Timer.After(1, function() rep = nil; G.ReplicatePass() end)
		elseif not rep then
			G.ReplicatePass()
		end
	end)
end

-- Evaluates the newest scan. Returns list sorted by improvement, and counts.
--[[ Dual wield. Hunters can fight with a one-hander in each hand once they
	know Dual Wield (Classic: the class trainer at level 20). FairPrice then
	looks at pairs of one-handers too, as a bundle: main hand + off hand
	against what you hold now (a two-hander, or your current pair).
	Off-hand hits do half damage, so an off-hand weapon's melee DPS counts
	half; everything else (Agility, Stamina...) counts in full.
	Considered when you know Dual Wield, or as a hunter whose level range
	(your level + the levels-ahead setting) reaches 20. Setting gearDualWield
	(/fp gear dualwield) turns it off. --]]
G.DUAL_WIELD_SPELL = 674
G.OFFHAND_MELEE = 0.5
G.BUNDLE_TOP, G.BUNDLE_SHOW = 12, 5
local ONE_HAND = { INVTYPE_WEAPON = "both", INVTYPE_WEAPONMAINHAND = "main", INVTYPE_WEAPONOFFHAND = "off" }
G.ONE_HAND = ONE_HAND

function G.DualWieldKnown()
	if CanDualWield then
		local ok, v = pcall(CanDualWield)
		if ok and v then return true end
	end
	if IsPlayerSpell and IsPlayerSpell(G.DUAL_WIELD_SPELL) then return true end
	if IsSpellKnown and IsSpellKnown(G.DUAL_WIELD_SPELL) then return true end
	return false
end

function G.DualWield()
	if cfg().gearDualWield == false then return false end
	if G.DualWieldKnown() then return true end
	local class = UnitClass and select(2, UnitClass("player"))
	return (class == "HUNTER" or class == "WARRIOR") and (UnitLevel("player") + G.LevelsAhead()) >= 20
end

-- An item's score in one hand: off-hand melee DPS counts at half.
function G.HandScore(stats, hand, hitRoom)
	local s = G.Score(stats, hitRoom)
	if hand == "off" and stats and stats.MeleeDps then
		s = s - stats.MeleeDps * ((G.ActiveWeights()).MeleeDps or 0) * (1 - G.OFFHAND_MELEE)
	end
	return s
end

-- What you hold now: main-hand score, off-hand score, and whether the main
-- hand is a two-hander.
-- slots: score both hands against the room without these slots' items
-- (default: each hand without itself)
function G.CurrentWeapons(hitRoom, slots)
	local instant = C_Item.GetItemInfoInstant or GetItemInfoInstant
	local mLink = GetInventoryItemLink("player", 16)
	local oLink = GetInventoryItemLink("player", 17)
	local mLoc = mLink and select(4, instant(mLink))
	local mStats, oStats = G.EquippedStats(16), G.EquippedStats(17)
	if mStats == nil or oStats == nil then return nil, nil, mLoc == "INVTYPE_2HWEAPON" end
	local main = mStats and G.HandScore(mStats, "main", G.HitRoom(slots or { 16 })) or 0
	local off = oStats and G.HandScore(oStats, "off", G.HitRoom(slots or { 17 })) or 0
	return main, off, mLoc == "INVTYPE_2HWEAPON"
end

-- Gain of one item over what it would replace, or nil when it can't stand
-- alone (an off-hand weapon while you hold a two-hander: only useful in a pair).
local OFF_ONLY = { INVTYPE_SHIELD = true, INVTYPE_HOLDABLE = true }
function G.ItemGain(stats, equipLoc, hitRoom)
	if OFF_ONLY[equipLoc] then
		local _, off, twoHand = G.CurrentWeapons()
		if twoHand or off == nil then return nil end -- would mean giving up the two-hander
		return G.Score(stats, G.HitRoom({ 17 })) - off
	end
	local hand = ONE_HAND[equipLoc]
	if hand then
		if not G.DualWield() then
			if hand == "off" then return 0 end -- can't hold it without Dual Wield
			return replaceGain(stats, equipLoc)
		end
		local main, off, twoHand = G.CurrentWeapons()
		if main == nil then return nil end
		local best
		if hand ~= "off" then
			-- holding a two-hander, a one-hander replaces both hands
			best = G.HandScore(stats, "main", G.HitRoom(twoHand and { 16, 17 } or { 16 })) - main
		end
		if hand ~= "main" and not twoHand then
			local g = G.HandScore(stats, "off", G.HitRoom({ 17 })) - off
			if not best or g > best then best = g end
		end
		return best
	end
	if equipLoc == "INVTYPE_2HWEAPON" then
		local main, off = G.CurrentWeapons(nil, { 16, 17 })
		if main == nil then return nil end
		return G.Score(stats, G.HitRoom({ 16, 17 })) - (main + off)
	end
	return replaceGain(stats, equipLoc)
end

local function medianOf(id)
	if AHledgerAPI and AHledgerAPI.GetPrice then
		local p = AHledgerAPI.GetPrice(id)
		return p and (p.median7d or p.median)
	end
end

-- Pairs of listed one-handers: the best main hand with the best off hand,
-- kept when the pair beats either half on its own. cands: {id, link, price,
-- count, reqLevel, sMain, sOff, single}. Returns bundles sorted by gain, and
-- sets G.bundleGainById (each item's best pair gain, so it isn't pruned).
function G.Bundles(cands, hitRoom, money)
	local out, best = {}, {}
	G.bundleGainById = best
	if not G.DualWield() or #cands == 0 then return out end
	local main, off = G.CurrentWeapons(nil, { 16, 17 })
	if main == nil then return out end
	local current = main + off
	local function top(field)
		local t = {}
		for _, c in ipairs(cands) do if c[field] then t[#t + 1] = c end end
		table.sort(t, function(a, b) return a[field] > b[field] end)
		for i = #t, G.BUNDLE_TOP + 1, -1 do t[i] = nil end
		return t
	end
	local seen = {}
	for _, a in ipairs(top("sMain")) do
		for _, b in ipairs(top("sOff")) do
			local same = a.id == b.id
			local key = math.min(a.id, b.id) .. ":" .. math.max(a.id, b.id)
			if (not same or (a.count or 1) >= 2) and not seen[key] then
				local gain = a.sMain + b.sOff - current
				local alone = math.max(a.single or -math.huge, b.single or -math.huge)
				if gain > 0.5 and gain > alone + 0.5 then
					seen[key] = true
					local price = a.price + b.price
					local m1, m2 = medianOf(a.id), medianOf(b.id)
					local med = (m1 and m2) and (m1 + m2) or nil
					out[#out + 1] = {
						bundle = true, main = a, off = b, id = a.id, link = a.link .. " + " .. b.link,
						gain = gain, price = price, median = med,
						under = (med and med > 0) and (med - price) / med or nil,
						perGold = gain / math.max(price / 10000, 0.01),
						affordable = price <= (money or math.huge),
						reqLevel = math.max(a.reqLevel or 0, b.reqLevel or 0),
					}
					if not best[a.id] or gain > best[a.id] then best[a.id] = gain end
					if not best[b.id] or gain > best[b.id] then best[b.id] = gain end
				end
			end
		end
	end
	table.sort(out, function(x, y) return x.gain > y.gain end)
	return out
end

function G.Evaluate(yield)
	local scan = newestScan()
	if not scan then return nil, "no AHledger scan yet" end
	if not PawnGetItemData then return nil, "Pawn isn't loaded (FairPrice uses it to read item stats)" end
	local level = UnitLevel("player")
	G.ResetHit()
	local hitRoom = G.HitRoom()
	local pairRoom = G.HitRoom({ 16, 17 })
	local money = GetMoney and GetMoney() or math.huge
	G.unreadable = 0
	local list, pending, randomStats, locked = {}, 0, 0, 0
	local cands = {}
	local dual = G.DualWield()
	local waitInfo, waitStats = 0, 0
	local listings = gearListings(scan.data)
	if yield then yield() end
	local done = 0
	-- while the auction house is open, don't ask the server for item data: the
	-- auction house needs that same queue for its own item info
	local requests, skippedHigh = 0, 0
	local maxRequests = G.AHOpen() and 0 or G.MAX_REQUESTS
	for id, o in pairs(listings) do
		local qLevel = o and G.QuestieRequiredLevel(id)
		if qLevel and qLevel > level + G.EVAL_AHEAD then
			skippedHigh = skippedHigh + 1
			o = nil
		end
		if o then
			done = done + 1
			if yield and done % 40 == 0 then yield() end
			local cachedFn = C_Item.IsItemDataCachedByID
			local name, link, quality, _, reqLevel
			-- once enough requests are out, don't even call GetItemInfo on
			-- uncached items (that call asks the server too)
			if not (requests >= maxRequests and cachedFn and not cachedFn(id)) then
				name, link, quality, _, reqLevel = C_Item.GetItemInfo(id)
			end
			if not name and requests >= maxRequests then
				pending = pending + 1
				waitInfo = waitInfo + 1
			elseif not name then
				requests = requests + 1
				-- the client hasn't seen this item yet: ask the server (answers arrive over a few seconds)
				pending = pending + 1
				waitInfo = waitInfo + 1
				if C_Item.RequestLoadItemDataByID then C_Item.RequestLoadItemDataByID(id) end
			elseif reqLevel > level + G.EVAL_AHEAD then
				-- above the level range
			elseif G.MeetsRequirements(id) == false then
				locked = locked + 1 -- a profession you don't have (or not enough skill), or another class
			elseif G.MeetsRequirements(id) == nil then
				-- can't tell yet whether you can use it: wait, don't recommend it
				pending = pending + 1
				waitInfo = waitInfo + 1
			else
				local stats = statsOf(link)
				if not stats then
					-- item known, but Pawn couldn't read its tooltip yet
					pending = pending + 1
					waitStats = waitStats + 1
				else
					local score = G.Score(stats, hitRoom)
					local hasPrimary = stats.Agility or stats.Stamina or stats.Intellect or stats.Spirit
						or stats.Strength or stats.HitRating or stats.CritRating or stats.Ap or stats.Rap
					if quality and quality >= 2 and not hasPrimary and not stats.RangedDps and not stats.Dps then
						randomStats = randomStats + 1 -- a green with no stats: random suffix
					else
						local gain = G.ItemGain(stats, o.equipLoc, hitRoom)
						local hand = dual and ONE_HAND[o.equipLoc]
						if hand then
							cands[#cands + 1] = {
								id = id, link = link, price = o.price, count = o.count, reqLevel = reqLevel,
								sMain = hand ~= "off" and G.HandScore(stats, "main", pairRoom) or nil,
								sOff = hand ~= "main" and G.HandScore(stats, "off", pairRoom) or nil,
								single = gain,
							}
						end
						if gain and gain > 0.5 then
							local median
							if AHledgerAPI and AHledgerAPI.GetPrice then
								local p = AHledgerAPI.GetPrice(id)
								median = p and (p.median7d or p.median)
							end
							local under = median and median > 0 and (median - o.price) / median or nil
							list[#list + 1] = {
								id = id, link = link, price = o.price, count = o.count, reqLevel = reqLevel,
								gain = gain, median = median, under = under,
								deal = under ~= nil and under >= G.DEAL,
								affordable = o.price <= money,
								perGold = gain / math.max(o.price / 10000, 0.01),
							}
						end
					end
				end
			end
		end
	end
	-- random-stat greens read from the last full scan's links
	local suffixRead, suffixSeen = 0, 0
	local store = G.SuffixStore()
	local now = (GetServerTime and GetServerTime()) or time()
	if store.ts and now - store.ts <= G.SUFFIX_MAX_AGE then
		for key, e in pairs(store.items or {}) do
			suffixSeen = suffixSeen + 1
			local _, _, _, _, _, classID, subclassID = (C_Item.GetItemInfoInstant or GetItemInfoInstant)(e.id)
			local name, _, quality, _, reqLevel = C_Item.GetItemInfo(e.link)
			if name and G.Usable(classID, subclassID, level) and (reqLevel or 0) <= level + G.EVAL_AHEAD
				and G.MeetsRequirements(e.id) then
				local stats = statsOf(e.link)
				if stats then
					suffixRead = suffixRead + 1
					local gain = G.ItemGain(stats, e.equipLoc, hitRoom)
					if gain and gain > 0.5 then
						list[#list + 1] = {
							id = e.id, link = e.link, price = e.price, count = e.count, reqLevel = reqLevel or 0,
							gain = gain, suffix = key, affordable = e.price <= money,
							perGold = gain / math.max(e.price / 10000, 0.01),
						}
					end
				end
			end
		end
	end
	table.sort(list, function(x, y)
		if x.affordable ~= y.affordable then return x.affordable end
		return x.gain > y.gain
	end)
	G.last = { ts = scan.ts, all = list, cands = cands, pending = pending, randomStats = randomStats,
		waitInfo = waitInfo, waitStats = waitStats, skippedHigh = skippedHigh, locked = locked,
		suffixRead = suffixRead, suffixSeen = suffixSeen, unreadable = G.unreadable }
	G.ApplyLevelCap(hitRoom, money)
	return G.last.list, pending, randomStats, scan.ts
end

-- The check scores everything up to G.EVAL_AHEAD levels above you; the level
-- cap (the panel's -/+, the options, /fp gear levels) only filters those
-- results. So changing it needs no new item data: G.last.list and the
-- dual-wield pairs are rebuilt from what the last check already scored.
function G.ApplyLevelCap(hitRoom, money)
	local last = G.last
	if not last or not last.all then return end
	local cap = UnitLevel("player") + G.LevelsAhead()
	local list, cands = {}, {}
	for _, u in ipairs(last.all) do
		if (u.reqLevel or 0) <= cap and not G.IsExcludedItem(u.id) then list[#list + 1] = u end
	end
	for _, c in ipairs(last.cands or {}) do
		if (c.reqLevel or 0) <= cap and not G.IsExcludedItem(c.id) then cands[#cands + 1] = c end
	end
	last.list = list
	last.bundles = G.Bundles(cands, hitRoom or G.HitRoom(), money or (GetMoney and GetMoney()) or math.huge)
end

local function say(msg) print("|cff66ccffFairPrice|r: " .. msg) end

-- Runs Evaluate a little each frame so a big scan doesn't freeze the game;
-- calls back with Evaluate's results.
local busy = false
function G.EvaluateAsync(callback)
	if busy then return false end
	busy = true
	local co = coroutine.create(function() return G.Evaluate(coroutine.yield) end)
	local ticker
	ticker = C_Timer.NewTicker(0, function()
		local ok, a, b, c2, d = coroutine.resume(co)
		if not ok then
			ticker:Cancel(); busy = false
			say("gear check error: " .. tostring(a))
		elseif coroutine.status(co) == "dead" then
			ticker:Cancel(); busy = false
			if callback then callback(a, b, c2, d) end
		end
	end)
	return true
end

-- How much an item would add over what you wear (Agi-equiv), or nil when its
-- data isn't loaded.
function G.GainFor(id, hitRoom)
	local _, link, _, _, _, _, _, _, equipLoc = C_Item.GetItemInfo(id)
	if not link then return nil end
	local stats = statsOf(link)
	if not stats then return nil end
	return G.ItemGain(stats, equipLoc, hitRoom)
end

-- Same, from an item link (keeps random stats such as "of the Monkey"),
-- for gear in your bags. nil when it can't be scored: not a slot FairPrice
-- knows (shirts, tabards, bags), or stats not loaded yet.
function G.GainForLink(link, hitRoom)
	if not link then return nil end
	local _, _, _, _, _, _, _, _, equipLoc = C_Item.GetItemInfo(link)
	if not equipLoc or not SLOTS[equipLoc] then return nil end
	local stats = statsOf(link)
	if not stats then return nil end
	return G.ItemGain(stats, equipLoc, hitRoom), equipLoc
end

-- Is this bag item an upgrade you could use (trained, within the level
-- range)? true / false, or nil when it can't be told.
function G.IsUpgradeLink(link, itemID)
	local gain, equipLoc = G.GainForLink(link)
	if gain == nil then
		-- an off-hand weapon while you hold a two-hander: only useful in a pair
		if equipLoc and ONE_HAND[equipLoc] then return false end
		return nil
	end
	-- a weapon or armor type you're not trained in is never an upgrade; gear
	-- above your level that would be one later counts as an upgrade (kept)
	local instant = C_Item.GetItemInfoInstant or GetItemInfoInstant
	local _, _, _, equipLoc2, _, classID, subclassID = instant(link)
	if classID and not G.Usable(classID, subclassID, UnitLevel("player")) then return false end
	if G.IsExcluded(classID, subclassID, equipLoc2) then return false end
	local id = itemID or (instant(link))
	if id and G.MeetsRequirements(id) == false then return false end
	return gain > 0.5
end

G.WATCH_BY_GAIN, G.WATCH_BY_VALUE = 2, 3

--[[ Each character has a watchlist of its own. AHledger keeps one for the whole
	account, and ahledger-sync keeps that one level with ahledger.com from the
	saved file: something missing there counts as removed, and the site's list
	comes back at login. So the saved file always holds everyone's items:
	  login   (after AHledger has applied what sync brought) AHledger's list is
	          cut down to this character's. Something new came from the site or
	          was added without FairPrice: it goes to this character. Something
	          gone was removed on the site: it comes off every list.
	  logout  (and /reload) the other characters' items are put back.
	The lists are in FairPriceDB.watchLists, by character name. --]]
local function me() return (UnitName and UnitName("player")) or "?" end
local function copyList(list)
	local out = {}
	for id, w in pairs(list) do
		local e = {}
		for k, v in pairs(type(w) == "table" and w or {}) do e[k] = v end
		out[id] = e
	end
	return out
end

local watchSplit = false
function G.SplitWatchlist()
	local db = AHledgerDB
	if watchSplit or type(db) ~= "table" or type(db.watch) ~= "table" then return false end
	local c = cfg()
	local lists = c.watchLists
	if type(lists) ~= "table" then
		-- 1.35 noted who wants each item instead
		lists = {}
		for id, owners in pairs(c.gearWatchOwner or {}) do
			if db.watch[id] then
				for who in pairs(owners) do
					lists[who] = lists[who] or {}
					lists[who][id] = copyList({ db.watch[id] })[1]
				end
			end
		end
		c.watchLists = lists
	elseif c.watchMerged ~= nil and db.fairPriceMerged == c.watchMerged then
		-- (without that mark AHledger's list isn't the one we saved, for example
		-- after its saved data was lost: then nothing missing counts as removed)
		for _, list in pairs(lists) do
			for id in pairs(list) do if not db.watch[id] then list[id] = nil end end
		end
	end
	c.gearWatchOwner = nil
	local mine, owned = lists[me()] or {}, {}
	for _, list in pairs(lists) do for id in pairs(list) do owned[id] = true end end
	for id, w in pairs(copyList(db.watch)) do if not owned[id] then mine[id] = w end end
	lists[me()] = mine
	db.watch = copyList(mine)
	watchSplit = true
	return true
end

function G.MergeWatchlist()
	local db = AHledgerDB
	if not watchSplit or type(db) ~= "table" or type(db.watch) ~= "table" then return false end
	local c = cfg()
	c.watchLists[me()] = copyList(db.watch)
	for who, list in pairs(c.watchLists) do
		if who ~= me() then
			for id, w in pairs(copyList(list)) do
				if not db.watch[id] then db.watch[id] = w end
				-- removed here, but another character still wants it
				if db.watchRemoved then db.watchRemoved[id] = nil end
			end
		end
	end
	c.watchMerged = me() .. ":" .. tostring((GetServerTime and GetServerTime()) or time())
	db.fairPriceMerged = c.watchMerged
	watchSplit = false
	return true
end

local wf = CreateFrame("Frame")
wf:RegisterEvent("PLAYER_LOGIN")
wf:RegisterEvent("PLAYER_LOGOUT")
wf:SetScript("OnEvent", function(_, event)
	if event == "PLAYER_LOGOUT" then
		G.MergeWatchlist()
	else
		-- next frame: every addon's own login work, AHledger's sync included, is done
		C_Timer.After(0, function()
			G.SplitWatchlist()
			local panel = FP.WatchPanel
			if panel and panel.Refresh then pcall(panel.Refresh) end
		end)
	end
end)

-- Puts upgrades on AHledger's watchlist and takes FairPrice's own entries off
-- once they're no longer upgrades. Returns added, removed.
function G.SyncWatchlist(list)
	local c = cfg()
	if c.gearWatch == false then return 0, 0 end
	local db = AHledgerDB
	if type(db) ~= "table" then return 0, 0 end
	db.watch = db.watch or {}
	c.gearWatched = c.gearWatched or {}
	local now = (GetServerTime and GetServerTime()) or time()
	local want, added, removed = {}, 0, 0
	-- only the best few per slot, and a cap overall, so the list stays short
	-- per slot: the biggest gains and the best value per gold (what you can
	-- afford), so a cheap upgrade isn't pushed out by pricier, bigger ones
	local maxTotal = tonumber(c.gearWatchMax) or 1000
	local picked, pickedSet = {}, {}
	local function pick(sortFn, perSlotMax, onlyAffordable)
		local sorted, perSlot = {}, {}
		for _, u in ipairs(list or {}) do
			if not u.suffix and (not onlyAffordable or u.affordable) then sorted[#sorted + 1] = u end
		end
		table.sort(sorted, sortFn)
		for _, u in ipairs(sorted) do
			local _, _, _, equipLoc = (C_Item.GetItemInfoInstant or GetItemInfoInstant)(u.id)
			local slot = SLOTS[equipLoc] and SLOTS[equipLoc][1] or 0
			perSlot[slot] = (perSlot[slot] or 0) + 1
			if perSlot[slot] <= perSlotMax and #picked < maxTotal and not pickedSet[u.id] then
				picked[#picked + 1] = u
				pickedSet[u.id] = true
			end
		end
	end
	pick(function(x, y) return x.gain > y.gain end, G.WATCH_BY_GAIN)
	pick(function(x, y) return (x.perGold or 0) > (y.perGold or 0) end, G.WATCH_BY_VALUE, true)
	for _, u in ipairs(picked) do
		want[u.id] = true
		if not db.watch[u.id] then
			local name = C_Item.GetItemInfo(u.id)
			db.watch[u.id] = { name = name, addedAt = now, pctBelow = math.floor(G.DEAL * 100 + 0.5) }
			if db.watchRemoved then db.watchRemoved[u.id] = nil end
			c.gearWatched[u.id] = true
			added = added + 1
		end
	end
	-- both halves of the best dual-wield pairs
	for i, b in ipairs(G.last and G.last.bundles or {}) do
		if i > 3 then break end
		for _, part in ipairs({ b.main, b.off }) do
			want[part.id] = true
			if not db.watch[part.id] then
				local name = C_Item.GetItemInfo(part.id)
				db.watch[part.id] = { name = name, addedAt = now, pctBelow = math.floor(G.DEAL * 100 + 0.5) }
				if db.watchRemoved then db.watchRemoved[part.id] = nil end
				c.gearWatched[part.id] = true
				added = added + 1
			end
		end
	end
	-- a listed upgrade that didn't make the per-slot cut comes off too
	local cut = {}
	for _, u in ipairs(list or {}) do if not want[u.id] and not u.suffix then cut[u.id] = true end end
	removed = G.PruneWatchlist(want, cut)
	return added, removed
end
local money = function(c) return FairPricePricing.Money(c) end

-- An entry with alerts beyond FairPrice's own "20% under median" was set up
-- by hand: never touched.
local function customized(w)
	return type(w) == "table" and (w.below or w.above or w.qtyBelow or w.appears
		or (w.pctBelow and w.pctBelow ~= math.floor(G.DEAL * 100 + 0.5)))
end

-- Takes gear off AHledger's watchlist that's no use to you: no gain (or a
-- loss) over what you wear, a weapon or armor type you're not trained in, or
-- above the level range. Covers every gear entry, whoever added it (AHledger
-- sync can put old ones back from ahledger.com), except ones with alerts you
-- set yourself. keep: ids to leave alone; cut: ids to drop regardless.
-- Returns how many were removed.
function G.PruneWatchlist(keep, cut)
	local c = cfg()
	if c.gearWatch == false then return 0 end
	local db = AHledgerDB
	if type(db) ~= "table" or type(db.watch) ~= "table" then return 0 end
	c.gearWatched = c.gearWatched or {}
	local instant = C_Item.GetItemInfoInstant or GetItemInfoInstant
	local hitRoom = G.HitRoom()
	local now = (GetServerTime and GetServerTime()) or time()
	local removed = 0
	for id, w in pairs(db.watch) do
		local _, _, _, equipLoc = instant(id)
		if SLOTS[equipLoc] and not (keep and keep[id]) and not customized(w) then
			local drop = cut and cut[id]
			if not drop then
				if not G.Eligible(id) then
					drop = true
				else
					local gain = G.GainFor(id, hitRoom)
					local pair = G.bundleGainById and G.bundleGainById[id]
					if pair and (gain == nil or pair > gain) then gain = pair end
					if gain == nil and not G.AHOpen() and C_Item.RequestLoadItemDataByID then C_Item.RequestLoadItemDataByID(id) end
					drop = gain ~= nil and gain <= 0.5
				end
			end
			if drop then
				db.watch[id] = nil
				db.watchRemoved = db.watchRemoved or {}
				db.watchRemoved[id] = now
				c.gearWatched[id] = nil
				removed = removed + 1
			end
		end
	end
	return removed
end

-- Item data the client hasn't cached comes from the server a batch at a time.
-- Instead of printing "still loading", keep checking every 2 seconds while
-- the count is still dropping (up to ~30 s), then print.
G.WAIT_STEP, G.WAIT_TRIES = 2, 30
local printing = false
function G.Print(max)
	if printing then say("still checking gear - the list will print when it's ready") return end
	printing = true
	local tries, lastPending, told, firstPending = 0, nil, false, 0
	local startedAt = GetTime and GetTime() or 0
	local function step()
		local started = G.EvaluateAsync(function(list, pending, randomStats, ts)
			tries = tries + 1
			-- give the server a few rounds before deciding it has stalled
			local progressing = tries <= 3 or (type(pending) == "number" and lastPending ~= nil and pending < lastPending)
			if list and pending > 0 and tries < G.WAIT_TRIES and progressing then
				if not told then
					told = true
					firstPending = pending
					say(string.format("loading %d items from the server first (%d the game hadn't seen, %d waiting on Pawn; %d above your level skipped using Questie's data)...",
						pending, G.last.waitInfo or 0, G.last.waitStats or 0, G.last.skippedHigh or 0))
				else
					say(string.format("  ...%d of %d loaded, %d to go, %d upgrades found so far",
						firstPending - pending, firstPending, pending, #list))
				end
				lastPending = pending
				C_Timer.After(G.WAIT_STEP, step)
			else
				printing = false
				if told then
					say(string.format("  ...done in %ds", math.floor((GetTime and GetTime() or 0) - startedAt + 0.5)))
				end
				G.PrintResults(max, list, pending, randomStats, ts)
			end
		end)
		if not started then C_Timer.After(1, step) end
	end
	step()
end

function G.PrintResults(max, list, pending, randomStats, ts)
	if not list then say(pending) return end
	local added, removed = G.SyncWatchlist(list)
	if added > 0 or removed > 0 then
		say(string.format("AHledger watchlist: %d upgrade(s) added, %d no longer upgrades removed", added, removed))
	end
	local filter = FP.WatchPanel and FP.WatchPanel.CurrentFilter and FP.WatchPanel.CurrentFilter()
	if filter and filter.locs then
		local kept = {}
		local instant = C_Item.GetItemInfoInstant or GetItemInfoInstant
		for _, u in ipairs(list) do
			local _, _, _, loc = instant(u.id)
			if filter.locs[loc] then kept[#kept + 1] = u end
		end
		list = filter.bundlesOnly and {} or kept
	end
	say(string.format("gear upgrades on the AH (scan %s, scored with " .. select(2, G.ActiveWeights()) .. "%s):", date("%m/%d %H:%M", ts),
		(filter and filter.locs) and (", " .. filter.label) or ""))
	if #list == 0 then say("  none right now") end
	for i = 1, math.min(max or 8, #list) do
		local u = list[i]
		local tag = u.deal and string.format(" |cff40ff40DEAL %d%% under median|r", math.floor(u.under * 100 + 0.5)) or
			(u.under and u.under < 0 and string.format(" |cffaaaaaa%d%% over median|r", math.floor(-u.under * 100 + 0.5)) or "")
		local req = u.reqLevel > UnitLevel("player") and (" |cffffd200(at " .. u.reqLevel .. ")|r") or ""
		local broke = u.affordable and "" or " |cffff6060(can't afford)|r"
		say(string.format("  %s +%.0f %s for %s%s%s%s", u.link, u.gain, G.Unit(), money(u.price), tag, req, broke))
	end
	local bundles = G.last and G.last.bundles or {}
	if #bundles > 0 and (not filter or not filter.locs or filter.locs.INVTYPE_WEAPON or filter.bundlesOnly) then
		say("dual-wield pairs (main hand + off hand, against the weapons you hold now)"
			.. (G.DualWieldKnown() and ":" or " - |cffffd200learn Dual Wield from your class trainer first|r:"))
		for i = 1, math.min(G.BUNDLE_SHOW, #bundles) do
			local b = bundles[i]
			local tag = (b.under and b.under >= G.DEAL) and string.format(" |cff40ff40DEAL %d%% under median|r", math.floor(b.under * 100 + 0.5)) or ""
			local req = b.reqLevel > UnitLevel("player") and (" |cffffd200(at " .. b.reqLevel .. ")|r") or ""
			local broke = b.affordable and "" or " |cffff6060(can't afford)|r"
			say(string.format("  %s +%.0f %s for %s%s%s%s", b.link, b.gain, G.Unit(), money(b.price), tag, req, broke))
		end
	end
	if pending > 0 and G.AHOpen() then
		say(string.format("  %d items not loaded yet - FairPrice doesn't ask the server while the auction house is open (it needs that queue). Run /fp gear again after closing it.", pending))
	elseif pending > 0 then
		say(string.format("  %d items never finished loading (%d unknown to the game, %d Pawn couldn't read) - they're left out",
			pending, G.last.waitInfo or 0, G.last.waitStats or 0))
	end
	if (G.last and G.last.unreadable or 0) > 0 then
		say("  |cffffd200some of your equipped gear couldn't be read by Pawn just now, so " .. G.last.unreadable
			.. " items for those slots weren't compared. /fp gear debug shows which; /fp gear again in a moment|r")
	end
	local sr = G.last and G.last.suffixRead or 0
	if sr > 0 then
		say("  random-stat greens: " .. sr .. " read from the last full auction house scan (each suffix scored on its own stats)")
	elseif randomStats > 0 then
		say("  " .. randomStats .. " random-stat greens not scored yet: their stats come from a full auction house scan (AHledger's), read while the auction house is open")
	end
	if (G.last and G.last.locked or 0) > 0 then
		say("  " .. G.last.locked .. " left out: they need a profession you don't have (or more skill in it), or another class")
	end
end

-- After each new scan: one chat line when an upgrade deal you can afford appears.
local alerted = {}
function G.CheckNew()
	G.EvaluateAsync(G.CheckResults)
end

function G.CheckResults(list)
	if not list then return end
	G.SyncWatchlist(list)
	if not cfg().gearAlerts then return end
	for _, u in ipairs(list) do
		if u.deal and u.affordable and u.reqLevel <= UnitLevel("player") + G.LevelsAhead() then
			local key = u.id .. ":" .. u.price
			if not alerted[key] then
				alerted[key] = true
				say(string.format("upgrade deal: %s +%.0f " .. G.Unit() .. " for %s, %d%% under median. /fp gear for more",
					u.link, u.gain, money(u.price), math.floor(u.under * 100 + 0.5)))
				return
			end
		end
	end
end

-- One-time clean-up (1.12): the first gear watch put every upgrade on
-- AHledger's watchlist (692 items). Empty it once; the removal notes make
-- AHledger sync drop them from the ahledger.com list too.
function G.ResetWatchlistOnce()
	local c = cfg()
	if c.watchResetDone then return 0 end
	local db = AHledgerDB
	if type(db) ~= "table" or type(db.watch) ~= "table" then return 0 end
	local now = (GetServerTime and GetServerTime()) or time()
	db.watchRemoved = db.watchRemoved or {}
	local n = 0
	for id in pairs(db.watch) do
		db.watchRemoved[id] = now
		n = n + 1
	end
	db.watch = {}
	c.gearWatched = {}
	c.watchResetDone = true
	if n > 0 then
		say("cleared AHledger's watchlist (" .. n .. " items). From now on it keeps the best 2 gear upgrades per slot there.")
	end
	return n
end

local lastSeen
local f = CreateFrame("Frame")
f:RegisterEvent("PLAYER_LOGIN")
f:RegisterEvent("AUCTION_HOUSE_CLOSED")
f:SetScript("OnEvent", function(_, event)
	if event == "PLAYER_LOGIN" then pcall(G.ResetWatchlistOnce) end
	-- give item data a moment to load, then check
	C_Timer.After(30, function()
		local scan = newestScan()
		if scan and scan.ts ~= lastSeen then
			lastSeen = scan.ts
			G.EvaluateAsync(function() -- warms item data
				C_Timer.After(5, function() pcall(G.CheckNew) end)
			end)
		end
	end)
end)

--[[ Pawn matches FairPrice. While you're scored with one of FairPrice's own
	lists (G.CLASS_LISTS), FairPrice adds that list to Pawn as a scale, shows it
	and hides Pawn's own scales for your class, so Pawn's upgrade arrows and
	percentages agree with FairPrice. The scales it hid are remembered per
	character (Pawn shows and hides scales per character) and shown again when
	you turn this off (/fp pawn off) or switch FairPrice to Pawn's scale
	(/fp gear scale pawn). Pawn can't cap a stat, so its hit weight is adjusted
	to your hit total instead (G.PawnHitWeight). --]]
G.PAWN_PROVIDER = "FairPrice"
function G.PawnScaleKey(list) return '"' .. G.PAWN_PROVIDER .. '":' .. list.scaleID end

-- Pawn keeps its "initialized" flag to itself; it sets PawnPlayerFullName
-- and loads its class scales once it's ready, so that's the sign.
local function pawnReady()
	return PawnAddPluginScaleProvider and PawnAddPluginScale and PawnSetScaleVisible and PawnIsScaleVisible
		and PawnCommon and PawnCommon.Scales and PawnPlayerFullName ~= nil
		and next(PawnCommon.Scales) ~= nil
end

function G.PawnShouldMatch()
	return FP.Config().pawnMatch ~= false and G.OwnList() ~= nil
end

--[[ Pawn has no caps: it counts every point of a stat the same. So the hit
	weight in FairPrice's Pawn scale follows how far you are from your hit
	target: full while you're 2% or more under it, tapering over the last 2%,
	zero once you're there. Updated when your gear changes. --]]
G.PAWN_HIT_TAPER = 2
function G.PawnHitWeight()
	local list = G.OwnList()
	local room = G.HitRoom()
	local share = math.max(0, math.min(1, room / G.PAWN_HIT_TAPER))
	return (list and list.weights.HitRating or 0) * share
end

local function addScale()
	local list = G.OwnList()
	if not list then return end
	local key, values = G.PawnScaleKey(list), {}
	for k, v in pairs(list.weights) do values[k] = v end
	values.HitRating = G.PawnHitWeight()
	PawnAddPluginScale(G.PAWN_PROVIDER, list.scaleID, list.label, list.color, values)
	G.pawnHitWeight = values.HitRating
	-- Pawn works out a scale's totals and best gems when it starts up; a
	-- scale added later needs the same, or Pawn can't value items with it
	if PawnRecalculateScaleTotal then pcall(PawnRecalculateScaleTotal, key) end
	if PawnInvalidateBestItemsForScale then pcall(PawnInvalidateBestItemsForScale, key) end
	-- only the calculated values: wiping Pawn's whole cache (stats too) made it
	-- re-read every item, and your equipped items came back empty for a while
	if PawnClearCacheValuesOnly then pcall(PawnClearCacheValuesOnly) end
	if PawnResetTooltips then pcall(PawnResetTooltips) end
	if PawnResetBags then pcall(PawnResetBags) end
end

local function classScale(name, class)
	return type(name) == "string" and name:find('^"Classic":' .. class .. "%d*$") ~= nil
end

-- One-time repair (1.35): the list of hidden scales used to be shared by the
-- account, so logging in on another class showed the hunter's scales there.
local function hideForeignScales(c, class)
	c.pawnForeignFixed = c.pawnForeignFixed or {}
	if c.pawnForeignFixed[me()] then return end
	for name in pairs(PawnCommon.Scales) do
		if type(name) == "string" and name:find('^"Classic":') and not classScale(name, class) and PawnIsScaleVisible(name) then
			PawnSetScaleVisible(name, false)
		end
	end
	c.pawnForeignFixed[me()] = true
end

function G.SyncPawn()
	if not pawnReady() then return false end
	local c = FP.Config()
	local class = UnitClass and select(2, UnitClass("player"))
	if not class then return false end
	if c.pawnHidden then
		if class == "HUNTER" then -- only the hunter ever filled the old shared list
			c.pawnHiddenBy = c.pawnHiddenBy or {}
			c.pawnHiddenBy[me()] = c.pawnHiddenBy[me()] or c.pawnHidden
			c.pawnHidden = nil
		end
	end
	hideForeignScales(c, class)
	local match = G.PawnShouldMatch()
	local own = match and G.PawnScaleKey(G.OwnList()) or nil
	-- FairPrice's other lists never show on this character
	for _, list in pairs(G.CLASS_LISTS) do
		local key = G.PawnScaleKey(list)
		if key ~= own and PawnCommon.Scales[key] then PawnSetScaleVisible(key, false) end
	end
	c.pawnHiddenBy = c.pawnHiddenBy or {}
	if match then
		PawnAddPluginScaleProvider(G.PAWN_PROVIDER, "FairPrice", addScale)
		addScale() -- keep the values current
		local hidden = c.pawnHiddenBy[me()] or {}
		c.pawnHiddenBy[me()] = hidden
		for name in pairs(PawnCommon.Scales) do
			if classScale(name, class) and PawnIsScaleVisible(name) then
				hidden[name] = true
				PawnSetScaleVisible(name, false)
			end
		end
		PawnSetScaleVisible(own, true)
		return true
	end
	-- not matching: give Pawn its own scales back
	local hidden = c.pawnHiddenBy[me()]
	if hidden then
		for name in pairs(PawnCommon.Scales) do
			if classScale(name, class) and (hidden[name] or next(hidden) == nil) then PawnSetScaleVisible(name, true) end
		end
		c.pawnHiddenBy[me()] = nil
	end
	return false
end

do
	local f = CreateFrame("Frame")
	f:RegisterEvent("PLAYER_LOGIN")
	f:RegisterEvent("PLAYER_EQUIPMENT_CHANGED")
	f:RegisterEvent("CHARACTER_POINTS_CHANGED")
	local pending = false
	f:SetScript("OnEvent", function(_, event)
		if not (C_Timer and C_Timer.After) then return end
		if event == "PLAYER_LOGIN" then
			-- Pawn finishes setting up its scales a moment after login
			C_Timer.After(3, function() pcall(G.SyncPawn) end)
			C_Timer.After(15, function() pcall(G.SyncPawn) end)
		elseif not pending then
			-- gear changed: hit total moved, so Pawn's hit weight follows;
			-- talents changed: another tree may now lead
			pending = true
			C_Timer.After(1, function()
				pending = false
				G.ResetHit()
				G.ResetWeights()
				pcall(G.SyncPawn)
			end)
		end
	end)
end
