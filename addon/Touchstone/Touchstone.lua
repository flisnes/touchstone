local _, ns = ...

local DATA            -- Touchstone_Data, set by the data pack loaded at login
local packName        -- the data pack in use, or the one the region needs: "Touchstone_Data_EU"
local dataProblem     -- why there is no price data, as a sentence, or nil
local db              -- TouchstoneDB
local houseKey        -- key into DATA.houses: a house id or "group:<house name>"
local houseLabel = "" -- "<faction>: <ruleset>" of that house, for the tooltip
local characterKey    -- "<ruleset>-<faction>", the key for the saved house choice
local seriesCache = {}
local seriesIndex = {} -- [name in DATA.seriesFields] = its position in an item's string
local packAxis        -- the scans of the data pack's hourly prices (makeAxis), or nil
local cache           -- TouchstoneCache while hourly prices are kept, else nil
local cacheAxes = {}  -- [house key] = the scans the cache has of that house (makeAxis)
local tooltipItems = setmetatable({}, { __mode = "k" })   -- [tooltip] = the item it shows

local PANEL_WIDTH, PANEL_HEIGHT = 290, 290
local SOURCE_TEXT = "Source: Blizzard Entertainment. Not affiliated with or endorsed by Blizzard."

local function say(fmt, ...)
	print("|cffe6c34dTouchstone|r: " .. format(fmt, ...))
end

-- Newer clients have these under C_CurrencyInfo and C_Item, older ones as globals.
local coinTextureString = C_CurrencyInfo and C_CurrencyInfo.GetCoinTextureString or GetCoinTextureString
local getItemInfo = C_Item and C_Item.GetItemInfo or GetItemInfo
local loadAddOn = C_AddOns and C_AddOns.LoadAddOn or LoadAddOn

-- The other files of the addon add to these tables while they load.
ns.commands = {}      -- [name] = function(arg), run by /touchstone <name> <arg>
ns.onLogin = {}       -- functions called with the saved variables at login
ns.options = {}       -- { text, get, set, note }: on/off settings, listed in the settings; note() gives a line under one
ns.sourceText = SOURCE_TEXT

local function formatMoney(copper)
	copper = math.floor(copper + 0.5)
	if coinTextureString then
		return coinTextureString(copper)
	end
	local gold, silver, cop = math.floor(copper / 10000), math.floor(copper / 100) % 100, copper % 100
	if gold > 0 then return format("%dg %ds %dc", gold, silver, cop) end
	if silver > 0 then return format("%ds %dc", silver, cop) end
	return format("%dc", cop)
end

-- A price for narrow places and for the axis of the chart: its two largest units.
local function shortMoney(copper)
	if copper >= 1000000 then
		copper = math.floor(copper / 10000 + 0.5) * 10000
	elseif copper >= 10000 then
		copper = math.floor(copper / 100 + 0.5) * 100
	end
	return formatMoney(copper)
end

ns.say, ns.formatMoney, ns.shortMoney, ns.getItemInfo = say, formatMoney, shortMoney, getItemInfo

-- Days before this date (UTC, YYYY-MM-DD) are not shown, so an addon that has
-- not been updated stops displaying data older than the API terms allow.
local function cutoffDay()
	return date("!%Y-%m-%d", time() - (DATA.maxAgeDays or 30) * 86400)
end

-- "120,,130" -> { 120, nil, 130 }, 3. Empty fields are days or scans without
-- listings. shown(n) tells whether field n may be displayed.
local function parseSeries(raw, shown)
	local values, n = {}, 0
	for field in (raw .. ","):gmatch("([^,]*),") do
		n = n + 1
		if shown(n) then
			values[n] = tonumber(field)
		end
	end
	return values, n
end

-- The nth of the parts of raw that ";" separates, or nil.
local function seriesPart(raw, n)
	local i = 0
	for part in (raw .. ";"):gmatch("([^;]*);") do
		i = i + 1
		if i == n then return part end
	end
end

-- Hourly prices: the data pack has one price per scan for its last days.
-- DATA.scanDays lists those days, DATA.scanTimes[d] has the times of the
-- scans of day d, and a house's scans[itemId] is "v,v,,v;v,v;...": the values
-- of a day separated by ",", the days by ";", one part per day
-- (collector/build-lua.mjs). An axis describes such a row of days:
-- axis.days, axis.times (per day), axis.flat (the time of every scan, in
-- order), axis.offsets[d] (the number of scans before day d), axis.n (the
-- number of scans) and axis.labels (their local times, as text).
local function makeAxis(days, times)
	local axis = { days = days, times = times, flat = {}, offsets = {}, n = 0 }
	for d = 1, #days do
		axis.offsets[d] = axis.n
		for _, seconds in ipairs(times[d] or {}) do
			axis.n = axis.n + 1
			axis.flat[axis.n] = seconds
		end
	end
	axis.labels = setmetatable({}, { __index = function(labels, i)
		local seconds = axis.flat[i]
		if not seconds then return nil end
		local text = date("%d %b %H:%M", seconds)
		labels[i] = text
		return text
	end })
	return axis
end

-- "120,,130;;125" on an axis -> { [1] = 120, [3] = 130, ... }, axis.n, with
-- each value at the position of its scan. Scans before cutoff (seconds) are
-- left out.
local function parseScans(raw, axis, cutoff)
	local values, d = {}, 0
	for part in (raw .. ";"):gmatch("([^;]*);") do
		d = d + 1
		local base, times = axis.offsets[d], axis.times[d]
		if base and part ~= "" then
			local i = 0
			for field in (part .. ","):gmatch("([^,]*),") do
				i = i + 1
				if field ~= "" and times[i] and times[i] >= cutoff then
					values[base + i] = tonumber(field)
				end
			end
		end
	end
	return values, axis.n
end

-- The hourly prices of a house: its axis and the strings per item. They come
-- from the cache if it has the house, which then holds the pack's days too,
-- else from the data pack. Nil if there are none.
local function scanSource(house)
	if not DATA or house == nil then return nil end
	local axis = cacheAxes[house]
	if axis then return axis, cache.houses[house].items end
	local data = DATA.houses[house]
	if packAxis and data and data.scans then return packAxis, data.scans end
	return nil
end

-- An item's daily series in a house (default: the active one): one value per
-- day of DATA.days. field is a name in DATA.seriesFields: "median" (default),
-- "low" (the typical lowest listing), "sold" (estimated units) or "sale" (the
-- price it sold for). With perScan it is the price of each scan of the hourly
-- prices (the median of the scan), with entry.times for the scans' times.
-- entry.labels names the values. Nil if the house does not list the item.
local function getSeries(itemId, perScan, field, house)
	house = house or houseKey
	local data = DATA and house and DATA.houses[house]
	if not data then return nil end
	local axis, source
	if perScan then
		axis, source = scanSource(house)
	else
		source = data.items
	end
	local raw = source and source[itemId]
	if not raw then return nil end
	field = perScan and "scan" or field or "median"
	local key = field .. ":" .. tostring(house) .. ":" .. itemId
	local entry = seriesCache[key]
	if not entry then
		local values, n
		if perScan then
			values, n = parseScans(raw, axis, time() - (DATA.maxAgeDays or 30) * 86400)
		else
			local cutoff = cutoffDay()
			local shown = function(i) return DATA.days[i] and DATA.days[i] >= cutoff end
			-- Data without seriesFields has the median only.
			local part = seriesPart(raw, DATA.seriesFields and seriesIndex[field] or field == "median" and 1 or 0)
			values = part and part ~= "" and parseSeries(part, shown) or {}
			n = #DATA.days
			if field == "sold" and DATA.daySales then
				-- On a day with sales estimates, no value means that none sold.
				for i = 1, n do
					if DATA.daySales[i] and shown(i) and not values[i] then values[i] = 0 end
				end
			end
		end
		entry = { values = values, n = n, labels = perScan and axis.labels or DATA.days, perScan = perScan,
			times = perScan and axis.flat or nil }
		seriesCache[key] = entry
	end
	return entry
end

-- An item's statistics in a house (default: the active one), by the names in
-- DATA.statFields: "days", "quantity", "median.p25", "low.median",
-- "market.soldPerDay", "market.signal" and so on (collector/build-lua.mjs).
-- Fields without a value are nil. Nil if the item has none, or if the oldest
-- day of the data is past the cutoff: unlike a series, a statistic cannot
-- leave out the days that may no longer be shown.
local function getStats(itemId, house)
	house = house or houseKey
	local data = DATA and house and DATA.houses[house]
	local raw = data and data.stats and data.stats[itemId]
	if not raw or not DATA.statFields or DATA.days[1] < cutoffDay() then return nil end
	local key = "stats:" .. tostring(house) .. ":" .. itemId
	local stats = seriesCache[key]
	if not stats then
		stats = {}
		local n = 0
		for field in (raw .. ","):gmatch("([^,]*),") do
			n = n + 1
			local name = DATA.statFields[n]
			if name and field ~= "" then stats[name] = tonumber(field) or field end
		end
		seriesCache[key] = stats
	end
	return stats
end

-- What an item goes for in a house (default: the active one): the price it
-- sold for over the last week ("market.salePrice"), else the median price of
-- the latest day with listings. Nil if the data has neither.
local function getValue(itemId, house)
	local stats = getStats(itemId, house)
	local sale = stats and stats["market.salePrice"]
	if sale then return sale end
	local entry = getSeries(itemId, false, "median", house)
	if not entry then return nil end
	for i = entry.n, 1, -1 do
		if entry.values[i] then return entry.values[i] end
	end
	return nil
end

-- For the other files. house is a key of DATA.houses, default the active one.
ns.prices = {
	-- One price for an item, see getValue.
	value = getValue,
	-- { values, n, labels }: one value per day, see getSeries.
	series = function(itemId, field, house) return getSeries(itemId, false, field, house) end,
	stats = getStats,
	-- What tells the chance that a new auction sells in a house (Sell.lua,
	-- collector/lib/sell.mjs): DATA.sell and the house's shift per length of
	-- an auction. Nil if the data has none for the house.
	sell = function(house)
		local data = DATA and DATA.sell and house and DATA.houses[house]
		if not data or type(data.sell) ~= "string" then return nil end
		local shifts = {}
		for field in (data.sell .. ","):gmatch("([^,]*),") do
			shifts[#shifts + 1] = tonumber(field) or 0
		end
		return DATA.sell, shifts
	end,
	-- { label, text } of a "market.signal" value.
	signal = function(key) return DATA and DATA.signals and key and DATA.signals[key] or nil end,
	-- The time of the newest scan in the data, in seconds since the epoch.
	lastScan = function() return DATA and (DATA.lastScan or DATA.generated) or nil end,
	-- The days of the series, "YYYY-MM-DD", oldest first.
	days = function() return DATA and DATA.days or {} end,
	-- The hourly prices: one price per scan with entry.labels and entry.times
	-- (seconds since the epoch), or nil if the house has none of the item.
	scans = function(itemId, house) return DATA and getSeries(itemId, true, nil, house) or nil end,
	-- Whether a house (default: the active one) has hourly prices, and the
	-- number of days they cover.
	hasScans = function(house) return scanSource(house or houseKey) ~= nil end,
	scanDays = function(house)
		local axis = scanSource(house or houseKey)
		return axis and #axis.days or 0
	end,
	-- Whether the addon has price data at all.
	loaded = function() return DATA ~= nil and DATA.houses ~= nil and houseKey ~= nil end,
	-- The name of the data pack, for messages: "Touchstone_Data_EU", or nil.
	pack = function() return packName end,
	-- Why there is no price data, as a sentence, or nil.
	problem = function() return dataProblem end,
}

-- The English names of the listed items and of the items that recipes refer
-- to (DATA.names), for the search: the client only knows the names of items
-- it has loaded. Nil in data without names, and once every day of the data is
-- past the cutoff.
local function itemNames()
	if not DATA or not DATA.names or DATA.days[#DATA.days] < cutoffDay() then return nil end
	return DATA.names
end

local searchIndex     -- { { itemId, name in lower case }, ... } by name, made at the first search

-- The names the data lacks. Blizzard's item API does not have every item, the
-- newest ones least of all, so some listed items come without a name. The
-- client knows them, in its own language, once it has loaded the item, which
-- asking for it starts: at login the addon asks for each, a few at a time.
local clientNames = {}      -- [itemId] = name
local clientQualities = {}  -- [itemId] = quality as the game numbers it
local nameless              -- [itemId] = true for the items still without a name
local NAMES_PER_TICK = 20   -- items asked for every tenth of a second

-- Takes an item's name from the client if it has it. Returns whether it did.
local function learnName(itemId)
	local name, _, quality = getItemInfo(itemId)
	if not name or name == "" then return false end
	clientNames[itemId], clientQualities[itemId] = name, quality
	nameless[itemId] = nil
	searchIndex = nil
	return true
end

local nameEvents = CreateFrame("Frame")
nameEvents:SetScript("OnEvent", function(_, _, itemId, success)
	if not nameless or not nameless[itemId] then return end
	if success then
		learnName(itemId)
	else
		nameless[itemId] = nil
	end
	if not next(nameless) then nameEvents:UnregisterEvent("GET_ITEM_INFO_RECEIVED") end
end)

-- Asks the client for the names of the listed items that the data has none
-- for. Called once, at login.
local function learnMissingNames()
	local names = itemNames()
	if not names or not C_Timer or not C_Timer.NewTicker then return end
	local queue = {}
	nameless = {}
	for _, house in pairs(DATA.houses) do
		for itemId in pairs(house.items or {}) do
			if not names[itemId] and not nameless[itemId] then
				nameless[itemId] = true
				queue[#queue + 1] = itemId
			end
		end
	end
	if #queue == 0 then return end
	nameEvents:RegisterEvent("GET_ITEM_INFO_RECEIVED")
	local at = 0
	local ticker
	ticker = C_Timer.NewTicker(0.1, function()
		for _ = 1, NAMES_PER_TICK do
			at = at + 1
			local itemId = queue[at]
			if not itemId then
				ticker:Cancel()
				return
			end
			-- Without the name the client now loads the item, and tells when it has.
			if nameless[itemId] then learnName(itemId) end
		end
	end)
end

-- Whether term starts a word of name.
local function startsWord(name, term)
	local from = 1
	while true do
		local at = name:find(term, from, true)
		if not at then return false end
		if at == 1 or not name:find("^[%w']", at - 1) then return true end
		from = at + 1
	end
end

-- The items whose name has every word of text in it, anywhere and in any
-- order, as the search of the website: up to limit item ids, and the number
-- of items that match. First the names that start with the text, then those
-- in which every word of it starts a word, then the rest, each by name. A
-- number is also the id of an item, which then comes first.
local function searchItems(text, limit)
	local names = itemNames()
	local query = strtrim(text or ""):lower()
	if not names or query == "" then return {}, 0 end
	if not searchIndex then
		searchIndex = {}
		for itemId, name in pairs(names) do
			searchIndex[#searchIndex + 1] = { itemId, name:lower() }
		end
		for itemId, name in pairs(clientNames) do
			if not names[itemId] then searchIndex[#searchIndex + 1] = { itemId, name:lower() } end
		end
		table.sort(searchIndex, function(a, b)
			if a[2] ~= b[2] then return a[2] < b[2] end
			return a[1] < b[1]
		end)
	end
	local terms = {}
	for term in query:gmatch("%S+") do
		terms[#terms + 1] = term
	end
	query = table.concat(terms, " ")

	local byId = tonumber(query:match("^%d+$"))
	if byId and not names[byId] and not clientNames[byId] then byId = nil end
	local ranks = { {}, {}, {} }
	local count = byId and 1 or 0
	for _, entry in ipairs(searchIndex) do
		local name = entry[2]
		local found = entry[1] ~= byId
		for i = 1, found and #terms or 0 do
			if not name:find(terms[i], 1, true) then
				found = false
				break
			end
		end
		if found then
			count = count + 1
			local rank = name:sub(1, #query) == query and 1 or 2
			for i = 1, rank == 2 and #terms or 0 do
				if not startsWord(name, terms[i]) then
					rank = 3
					break
				end
			end
			if #ranks[rank] < limit then ranks[rank][#ranks[rank] + 1] = entry[1] end
		end
	end
	local results = { byId }
	for _, list in ipairs(ranks) do
		for _, itemId in ipairs(list) do
			if #results < limit then results[#results + 1] = itemId end
		end
	end
	return results, count
end

-- For the other files: what the data tells of an item besides its prices.
ns.items = {
	-- The English name, or the client's for an item the data has no name for, or nil.
	name = function(itemId)
		local names = itemNames()
		return names and (names[itemId] or clientNames[itemId]) or nil
	end,
	-- The quality as the game numbers it (1 is Common), or nil without a name.
	quality = function(itemId)
		local names = itemNames()
		if not names then return nil end
		if not names[itemId] then return clientQualities[itemId] end
		return DATA.qualities and DATA.qualities[itemId] or 1
	end,
	search = searchItems,
	-- Whether the data has names to search.
	searchable = function() return itemNames() ~= nil end,
}

-- For Crafting.lua: the recipes of the data, its professions and the
-- descriptions of the recipes that make no item (DATA.recipes,
-- DATA.professions and DATA.recipeTexts, see collector/build-lua.mjs). Nil in
-- data without recipes, and like the names once the data is past the cutoff.
ns.recipeData = function()
	if not DATA or type(DATA.recipes) ~= "table" or type(DATA.professions) ~= "table" then return nil end
	if DATA.days[#DATA.days] < cutoffDay() then return nil end
	return DATA.recipes, DATA.professions, DATA.recipeTexts or {}
end

local function average(entry, fromIndex)
	local sum, count = 0, 0
	for i = math.max(fromIndex, 1), entry.n do
		local v = entry.values[i]
		if v then
			sum, count = sum + v, count + 1
		end
	end
	if count == 0 then return nil end
	return sum / count
end

local function latest(entry)
	for i = entry.n, 1, -1 do
		if entry.values[i] then return entry.values[i], i end
	end
end

-- { label, price, short label, short price } for the tooltip and the views:
-- the latest scan if the data has scans, the latest daily median and the
-- averages. entry is the item's daily series. Nil if it has no visible day.
local function summaryLines(entry, itemId)
	if entry.lines == nil then
		local last, lastIndex = latest(entry)
		if not last then
			entry.lines = false
		else
			local lines = {}
			local scans = getSeries(itemId, true)
			local scanValue, scanIndex
			if scans then scanValue, scanIndex = latest(scans) end
			if scanValue then
				lines[1] = { "Latest scan " .. scans.labels[scanIndex], formatMoney(scanValue), "Latest scan", formatMoney(scanValue) }
			end
			lines[#lines + 1] = { "Median " .. DATA.days[lastIndex], formatMoney(last), "Median", formatMoney(last) }
			local avg7 = average(entry, entry.n - 6)
			if avg7 then
				lines[#lines + 1] = { "7-day average", formatMoney(avg7), "7-day avg", shortMoney(avg7) }
			end
			local avg = average(entry, 1)
			lines[#lines + 1] = { format("%d-day average", entry.n), formatMoney(avg), format("%d-day avg", entry.n), shortMoney(avg) }
			entry.lines = lines
		end
	end
	return entry.lines or nil
end

local function addTooltipLines(tooltip, itemId)
	if not itemId or not tooltip.AddDoubleLine or db.tooltips == false then return end
	local entry = getSeries(itemId)
	local lines = entry and summaryLines(entry, itemId)
	if not lines then return end

	tooltip:AddLine("Touchstone (" .. houseLabel .. ")", 0.5, 0.5, 0.5)
	for _, line in ipairs(lines) do
		tooltip:AddDoubleLine(line[1], line[2], 0.9, 0.76, 0.3, 1, 1, 1)
	end
end

local function hookTooltips()
	if TooltipDataProcessor and Enum and Enum.TooltipDataType then
		TooltipDataProcessor.AddTooltipPostCall(Enum.TooltipDataType.Item, function(tooltip, data)
			tooltipItems[tooltip] = data and data.id
			addTooltipLines(tooltip, data and data.id)
		end)
		-- So that the key binding does not take the item of an earlier tooltip.
		for _, tooltip in ipairs({ GameTooltip, ItemRefTooltip }) do
			if tooltip and tooltip.HookScript then
				pcall(tooltip.HookScript, tooltip, "OnTooltipCleared", function(self) tooltipItems[self] = nil end)
			end
		end
		return
	end
	local function onTooltipSetItem(tooltip)
		local _, link = tooltip:GetItem()
		addTooltipLines(tooltip, link and tonumber(link:match("item:(%d+)")))
	end
	for _, tooltip in ipairs({ GameTooltip, ItemRefTooltip, ShoppingTooltip1, ShoppingTooltip2 }) do
		if tooltip then tooltip:HookScript("OnTooltipSetItem", onTooltipSetItem) end
	end
end

-- Forever has no realms: all characters of a ruleset and faction in a region
-- share one auction house. The house ids per ruleset, as { Alliance, Horde,
-- Blackwater }, are from a post in Blizzard's API forum (topic 60822,
-- 2026-11-26), not from Blizzard. The Normal Horde house was confirmed against
-- an in-game scan on 2026-11-28. Hardcore has not opened; its houses are empty.
local RULESET_HOUSES = {
	["PvP"] = { 110, 113, 116 },
	["Normal"] = { 111, 114, 117 },
	["Hardcore"] = { 112, 115, 118 },
	["RP"] = { 119, 120, 121 },
	["RP-PvP"] = { 123, 124, 125 },
}
local FACTION_INDEX = { Alliance = 1, Horde = 2 }
local HOUSE_FACTIONS = { "Alliance", "Horde", "Blackwater" }

-- The character's ruleset, or nil on a client without game rules.
local function ruleset()
	local rules, active = Enum and Enum.GameRule, C_GameRules and C_GameRules.IsGameRuleActive
	if not rules or not active then return nil end
	local function on(rule)
		if rule == nil then return false end
		local ok, value = pcall(active, rule)
		return ok and value and true or false
	end
	-- Hardcore first, in case it has the PvP rule on as well.
	if on(rules.HardcoreRuleset) then return "Hardcore" end
	local pvp, rp = on(rules.PvPRuleset), on(rules.RPRuleset)
	if rp then return pvp and "RP-PvP" or "RP" end
	return pvp and "PvP" or "Normal"
end

-- Adds the ruleset to the names of the single houses: "... #114 (Normal)".
local function nameHouses()
	for name, ids in pairs(RULESET_HOUSES) do
		for _, id in ipairs(ids) do
			local house = DATA.houses[id]
			if house and house.name then house.name = house.name .. " (" .. name .. ")" end
		end
	end
end

-- The house of the character's ruleset and faction. Without game rules, or
-- when the data lacks that house, the group of all houses of the faction
-- (for example "group:Alliance Auction House"). /touchstone house pins a house.
local function detectHouse()
	local ids = RULESET_HOUSES[ruleset() or ""]
	local id = ids and ids[FACTION_INDEX[UnitFactionGroup("player") or ""] or 0]
	if id and DATA.houses[id] then return id end
	local faction = (UnitFactionGroup("player") or ""):lower()
	local fallback
	for key in pairs(DATA.houses) do
		if type(key) == "string" and key:sub(1, 6) == "group:" then
			if faction ~= "" and key:lower():find(faction, 1, true) then
				return key
			end
			fallback = fallback or key
		end
	end
	return fallback or next(DATA.houses)
end

-- "Horde: Normal" for a single house, "Horde: all rulesets" for a group.
local function labelFor(key)
	for name, ids in pairs(RULESET_HOUSES) do
		for i, id in ipairs(ids) do
			if id == key then return HOUSE_FACTIONS[i] .. ": " .. name end
		end
	end
	local faction = type(key) == "string" and key:match("^group:(%S+)")
	if faction then return faction .. ": all rulesets" end
	return DATA.houses[key].name or tostring(key)
end

-- Keeping hourly prices: the data pack has them for its last days only. With
-- the setting on, the addon copies the hourly prices of the active house
-- into TouchstoneCache each time it finds new ones in the pack, and keeps
-- them until they are as old as the data may get (cutoffDay). A house stays
-- in the cache once it is there, and is updated from the pack at every
-- login. The cache is the saved variable of an addon of its own,
-- Touchstone_Cache, which is loaded only while the setting is on:
--   TouchstoneCache = { format, region, field, houses = { [house key] = {
--     days = { "2026-11-10", ... }, times = { { seconds, ... }, ... },
--     items = { [itemId] = "v,v;v,,v;..." } } } }
-- with one part per day in an item's string, as in the pack. Whole days are
-- merged: a day of the pack replaces the cache's copy if it has other scans.
local CACHE_ADDON = "Touchstone_Cache"
local CACHE_FORMAT = 1
local cacheProblem   -- why hourly prices cannot be kept, as a sentence, or nil
local entered = false -- whether the character has entered the world, so that its ruleset is known
local packBytes      -- [house key] = the size of the pack's hourly prices of that house, in bytes

local function clearSeries()
	for key in pairs(seriesCache) do
		seriesCache[key] = nil
	end
end

-- raw without its first count parts.
local function skipParts(raw, count)
	local pos = 0
	for _ = 1, count do
		pos = raw:find(";", pos + 1, true)
		if not pos then return "" end
	end
	return raw:sub(pos + 1)
end

-- raw without its last count parts.
local function dropParts(raw, count)
	for _ = 1, count do
		raw = raw:match("^(.*);") or ""
	end
	return raw
end

local function sameTimes(a, b)
	return a ~= nil and #a == #b and a[1] == b[1] and a[#a] == b[#b]
end

-- Brings the cache's copy of a house up to date: drops the days that are too
-- old and takes the days of the pack that the cache lacks or has with other
-- scans, and every day after the first such day. A pack older than the cache
-- adds nothing. Returns whether the cache changed.
local function mergeHouse(key)
	local entry = cache.houses[key] or { days = {}, times = {}, items = {} }
	local days, cutoff = entry.days, cutoffDay()
	local expired = 0
	while days[expired + 1] and days[expired + 1] < cutoff do
		expired = expired + 1
	end

	local scans = packAxis and DATA.houses[key] and DATA.houses[key].scans
	local packDays = packAxis and packAxis.days or {}
	local from   -- the first day of the pack to take
	if scans and #packDays > 0 and (#days == 0 or packDays[#packDays] >= days[#days]) then
		local index = {}
		for i, day in ipairs(days) do
			index[day] = i
		end
		for p, day in ipairs(packDays) do
			if day >= cutoff and not sameTimes(index[day] and entry.times[index[day]], packAxis.times[p]) then
				from = p
				break
			end
		end
	end
	if expired == 0 and not from then return false end

	-- The cache keeps its days expired + 1 to kept, in nKeep parts, and gets
	-- nTake parts of the pack after them.
	local kept = #days
	while from and kept > 0 and days[kept] >= packDays[from] do
		kept = kept - 1
	end
	local dropped = #days - kept
	local nKeep = math.max(kept - expired, 0)
	local nTake = from and #packDays - from + 1 or 0
	local newDays, newTimes = {}, {}
	for i = expired + 1, kept do
		newDays[#newDays + 1], newTimes[#newTimes + 1] = days[i], entry.times[i]
	end
	for p = from or 1, from and #packDays or 0 do
		local times = {}
		for i, seconds in ipairs(packAxis.times[p]) do
			times[i] = seconds
		end
		newDays[#newDays + 1], newTimes[#newTimes + 1] = packDays[p], times
	end

	local items = entry.items
	local emptyKeep, emptyTake = string.rep(";", nKeep - 1), string.rep(";", nTake - 1)
	for itemId, raw in pairs(items) do
		local merged
		if nKeep > 0 then
			merged = skipParts(dropParts(raw, dropped), expired)
		end
		if nTake > 0 then
			local tail = scans[itemId] and skipParts(scans[itemId], from - 1) or emptyTake
			merged = merged and (merged .. ";" .. tail) or tail
		end
		-- An item without a price in any of the days is left out.
		items[itemId] = merged and merged:find("%d") and merged or nil
	end
	if nTake > 0 then
		for itemId, raw in pairs(scans) do
			if items[itemId] == nil then
				local tail = skipParts(raw, from - 1)
				if tail:find("%d") then
					items[itemId] = nKeep > 0 and (emptyKeep .. ";" .. tail) or tail
				end
			end
		end
	end

	if #newDays == 0 then
		cache.houses[key] = nil
	else
		entry.days, entry.times = newDays, newTimes
		cache.houses[key] = entry
	end
	return true
end

-- Loads the cache if the setting is on, and brings its houses and the active
-- house up to date. Not before the character has entered the world: until
-- then the active house may be a guess.
local function updateCache()
	if not entered or not db or not db.keepHourly or not DATA then return end
	if not cache then
		local ok, reason = loadAddOn(CACHE_ADDON)
		if not ok then
			cacheProblem = reason == "MISSING" and "The folder " .. CACHE_ADDON .. " is not installed. It comes with Touchstone: install the addon again."
				or reason == "DISABLED" and "The addon " .. CACHE_ADDON .. " is disabled. Enable it in the AddOns list at the character selection."
				or format("The addon %s could not be loaded (%s).", CACHE_ADDON, tostring(reason))
			return
		end
		cacheProblem = nil
		local saved, field = TouchstoneCache, DATA.scanField or "median"
		if type(saved) ~= "table" or saved.format ~= CACHE_FORMAT or saved.region ~= DATA.region
			or saved.field ~= field or type(saved.houses) ~= "table" then
			saved = { format = CACHE_FORMAT, region = DATA.region, field = field, houses = {} }
			TouchstoneCache = saved
		end
		cache = saved
	end
	local keys = {}
	for key in pairs(cache.houses) do
		keys[key] = true
	end
	if houseKey ~= nil then keys[houseKey] = true end
	for key in pairs(keys) do
		mergeHouse(key)
	end
	cacheAxes = {}
	for key, entry in pairs(cache.houses) do
		cacheAxes[key] = makeAxis(entry.days, entry.times)
	end
	clearSeries()
end

-- Stops keeping hourly prices and deletes the kept ones: the game writes the
-- saved variable without them when the character logs out.
local function dropCache()
	if cache then TouchstoneCache = nil end
	cache, cacheAxes = nil, {}
	clearSeries()
end

-- The pack's hourly prices are most of what it takes in memory. This frees
-- those of the houses the character cannot use: every house outside the
-- ruleset of the active house, except the houses chosen with /touchstone house.
-- Such a house, chosen later, shows daily prices until the next login.
local function dropUnusedScans()
	if not packAxis then return end
	local keep
	for _, ids in pairs(RULESET_HOUSES) do
		for _, id in ipairs(ids) do
			if id == houseKey then
				keep = {}
				for _, other in ipairs(ids) do
					keep[other] = true
				end
			end
		end
	end
	if not keep then return end
	for _, key in pairs(db.houses) do
		keep[key] = true
	end
	for key, house in pairs(DATA.houses) do
		if house.scans and not keep[key] then house.scans = nil end
	end
end

-- For the settings: how much memory and disk space a house's hourly prices
-- take for all the days they are kept, estimated from the pack, in bytes, or
-- nil if the pack has none of the active house.
local function cacheEstimate()
	local data = packAxis and houseKey ~= nil and DATA.houses[houseKey]
	if not data or not data.scans or #packAxis.days == 0 then return nil end
	packBytes = packBytes or {}
	if not packBytes[houseKey] then
		local bytes = 0
		for _, raw in pairs(data.scans) do
			bytes = bytes + #raw
		end
		packBytes[houseKey] = bytes
	end
	return packBytes[houseKey] / #packAxis.days * (DATA.maxAgeDays or 30)
end

-- For the settings: the number of houses in the cache, their size in bytes
-- and their oldest day.
local function cacheUse()
	local houses, bytes, oldest = 0, 0, nil
	for _, entry in pairs(cache and cache.houses or {}) do
		houses = houses + 1
		for _, raw in pairs(entry.items) do
			bytes = bytes + #raw
		end
		if entry.days[1] and (not oldest or entry.days[1] < oldest) then oldest = entry.days[1] end
	end
	return houses, bytes, oldest
end

local function setHouse(key)
	houseKey, houseLabel = key, labelFor(key)
	updateCache()
end

-- Sets the house: the one saved with /touchstone house, else the detected one.
-- A saved choice applies to the ruleset and faction.
local function chooseHouse()
	characterKey = (ruleset() or GetRealmName() or "?") .. "-" .. (UnitFactionGroup("player") or "?")
	local saved = db.houses[characterKey]
	if saved ~= nil and DATA.houses[saved] then
		setHouse(saved)
	else
		setHouse(detectHouse())
	end
end

local function sortedHouses()
	local list = {}
	for key, house in pairs(DATA.houses) do
		list[#list + 1] = { key = key, name = house.name or tostring(key) }
	end
	table.sort(list, function(a, b) return a.name < b.name end)
	return list
end

-- Whether the charts show one price per scan instead of one per day.
local function graphsPerScan()
	return packAxis ~= nil and db.graphPerDay ~= true
end

-- The chart of an item in the views of the auction house window: one price
-- per scan if that is chosen and the item has visible scans, else the days.
local function viewSpec(itemId)
	local scans = graphsPerScan() and getSeries(itemId, true)
	return ns.chart.itemSpec(itemId, nil, scans and latest(scans) and "scans" or nil)
end

-- A button that switches the charts between scans and days. Nil if the data
-- has no hourly prices.
local function createModeButton(parent, redraw)
	if not packAxis then return nil end
	local button = ns.createButton(parent, "", 80)
	button:SetScript("OnClick", function()
		db.graphPerDay = not db.graphPerDay or nil
		redraw()
	end)
	return button
end

local function setModeText(button, spec)
	if button then button:SetText(spec.perScan and "Hourly" or "Daily") end
end

-- An item view: the item's name, the lines of the tooltip and the chart
-- (Chart.lua). It lays itself out for the size it is given, so the same view
-- serves the places inside the auction house window and the frame beside it.
--
-- In a sell view (v.sell) of an item whose chance to sell is known, it has
-- the table of Sell.lua as well: above the chart in the frame beside the
-- window, and in place of the chart inside the window, where a button
-- switches between the two (db.sellHistory: the player chose the chart).
local VIEW_PADDING = 8
local ROW_HEIGHT, STACKED_ROW_HEIGHT = 15, 28
local STACKED_BELOW = 230     -- inner width under which a line's price goes below its label
local MIN_PLOT_HEIGHT = 60
local BUTTON_HEIGHT = 22

local drawView

local function createPageButton(v)
	local button = ns.createButton(v, "", 64)
	button:SetHeight(18)
	button:SetScript("OnClick", function()
		db.sellHistory = not db.sellHistory or nil
		drawView(v, v.itemId)
	end)
	return button
end

local function createView(parent, name)
	local v = CreateFrame("Frame", name, parent)
	v.background = v:CreateTexture(nil, "BACKGROUND")
	v.background:SetAllPoints()
	v.background:SetColorTexture(0, 0, 0, 0)
	v.item = v:CreateFontString(nil, "OVERLAY", "GameFontNormal")
	v.item:SetJustifyH("LEFT")
	if v.item.SetWordWrap then v.item:SetWordWrap(false) end
	v.house = v:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
	v.rows = {}
	for i = 1, 4 do
		v.rows[i] = { label = v:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall"),
			value = v:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall") }
	end
	-- The lines on one line, for a view without a header.
	v.compact = v:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
	v.compact:SetJustifyH("LEFT")
	if v.compact.SetWordWrap then v.compact:SetWordWrap(false) end
	v.empty = v:CreateFontString(nil, "OVERLAY", "GameFontDisable")
	v.empty:SetPoint("CENTER")
	v.empty:SetText("No price history for this item.")
	v.chart = ns.chart.create(v)
	v.mode = createModeButton(v, function() drawView(v, v.itemId) end)
	return v
end

-- header: whether the view names the item and the house and lists the lines
-- below each other. Without it the lines are on one line above the chart.
-- headerInset keeps the item's name clear of a button in the view's top right
-- corner.
local function sizeView(v, width, height, header, headerInset)
	v.width, v.height, v.header, v.headerInset = width, height, header, headerInset or 0
	v:SetSize(width, height)
	v.empty:SetWidth(width - 2 * VIEW_PADDING)
end

-- "Latest scan 37s   7-day avg 18s 73c   30-day avg 18s 73c": the first line
-- and the last two.
local function compactText(lines)
	local parts = {}
	for i, line in ipairs(lines) do
		if i == 1 or i > #lines - 2 then
			parts[#parts + 1] = "|cffe6c34d" .. line[3] .. "|r " .. line[4]
		end
	end
	return table.concat(parts, "   ")
end

drawView = function(v, itemId)
	v.itemId = itemId
	local pad = VIEW_PADDING
	local inner = v.width - 2 * pad
	local y = -pad
	v.item:SetShown(v.header)
	v.house:SetShown(v.header)
	if v.header then
		local _, link = getItemInfo(itemId)
		v.item:ClearAllPoints()
		v.item:SetPoint("TOPLEFT", pad, y)
		v.item:SetWidth(inner - v.headerInset)
		v.item:SetText(link or ("Item " .. itemId))
		v.house:ClearAllPoints()
		v.house:SetPoint("TOPLEFT", pad, y - 16)
		v.house:SetText(houseLabel)
		y = y - 34
	end

	local chances = v.sell and ns.sell and ns.sell.has(itemId)
	if v.table then v.table:Hide() end
	if v.page then v.page:Hide() end
	if chances then
		v.table = v.table or ns.sell.create(v)
		v.table:ClearAllPoints()
		v.table:SetPoint("TOPLEFT", pad, y)
	end
	if chances and not v.header then
		v.page = v.page or createPageButton(v)
		v.page:ClearAllPoints()
		v.page:Show()
		if not db.sellHistory then
			for _, row in ipairs(v.rows) do
				row.label:SetText("")
				row.value:SetText("")
			end
			v.compact:SetText("")
			v.empty:Hide()
			v.chart:Hide()
			if v.mode then v.mode:Hide() end
			v.table:Show()
			ns.sell.draw(v.table, itemId, v.sell, inner, v.height - 2 * pad, 70)
			-- Beside the line below the table's rows.
			v.page:SetText("History")
			v.page:SetPoint("BOTTOMRIGHT", v.table, "BOTTOMRIGHT", 0, 1)
			return
		end
		v.page:SetText("Chances")
		v.page:SetPoint("TOPRIGHT", -pad, -pad + 3)
	elseif chances then
		-- As many rows as leave room for the chart.
		local room = v.height + y - pad - MIN_PLOT_HEIGHT - pad
		if room >= ns.sell.height(2) then
			v.table:Show()
			y = y - ns.sell.draw(v.table, itemId, v.sell, inner, room, 0) - pad
		end
	end

	local daily = getSeries(itemId)
	local lines = daily and summaryLines(daily, itemId)
	local stacked = inner < STACKED_BELOW
	local rowHeight = stacked and STACKED_ROW_HEIGHT or ROW_HEIGHT
	-- The mode button is below the chart, or above it in a narrow view.
	local buttonAbove = v.mode and stacked and BUTTON_HEIGHT + 4 or 0
	local below = (v.mode and not stacked) and BUTTON_HEIGHT or 0
	-- As many lines as leave room for the chart.
	local shown = 0
	if lines and v.header then
		local room = v.height + y - pad - buttonAbove - MIN_PLOT_HEIGHT - below - pad
		shown = math.max(math.min(#lines, math.floor(room / rowHeight)), 0)
	end
	for i, row in ipairs(v.rows) do
		local line = i <= shown and lines[i] or nil
		row.label:SetText(line and line[1] or "")
		row.value:SetText(line and line[2] or "")
		if line then
			local top = y - (i - 1) * rowHeight
			row.label:ClearAllPoints()
			row.label:SetPoint("TOPLEFT", pad, top)
			row.value:ClearAllPoints()
			row.value:SetPoint("TOPRIGHT", -pad, stacked and top - 13 or top)
		end
	end
	y = y - shown * rowHeight - (shown > 0 and pad or 0)
	if lines and not v.header then
		v.compact:ClearAllPoints()
		v.compact:SetPoint("TOPLEFT", pad, y)
		v.compact:SetWidth(inner - (v.page and v.page:IsShown() and 70 or 0))
		v.compact:SetText(compactText(lines))
		y = y - 18
	else
		v.compact:SetText("")
	end

	local spec = lines and viewSpec(itemId)
	v.empty:SetShown(not spec)
	v.chart:SetShown(spec ~= nil)
	if v.mode then v.mode:SetShown(spec ~= nil) end
	if not spec then return end

	if v.mode then
		v.mode:ClearAllPoints()
		if stacked then
			v.mode:SetPoint("TOPLEFT", pad, y)
		else
			v.mode:SetPoint("BOTTOM", 0, pad - 3)
		end
		setModeText(v.mode, spec)
	end
	local bottom = pad + below
	v.chart:ClearAllPoints()
	v.chart:SetPoint("BOTTOMLEFT", pad, bottom)
	ns.chart.draw(v.chart, spec, inner, math.max(v.height + y - buttonAbove - bottom, 10))
end

-- The item a tooltip shows, or nil.
local function tooltipItem(tooltip)
	if not tooltip or not tooltip.IsShown or not tooltip:IsShown() then return nil end
	local ok, _, link, itemId
	if TooltipUtil and TooltipUtil.GetDisplayedItem then
		ok, _, link, itemId = pcall(TooltipUtil.GetDisplayedItem, tooltip)
	elseif tooltip.GetItem then
		ok, _, link = pcall(tooltip.GetItem, tooltip)
	end
	if ok and type(itemId) ~= "number" and type(link) == "string" then
		itemId = tonumber(link:match("item:(%d+)"))
	end
	if type(itemId) == "number" then return itemId end
	return tooltipItems[tooltip]
end

-- The key binding (Bindings.xml): shows the Touchstone window (Window.lua) for the
-- item under the mouse, which is the item of the tooltip, or else for the item
-- link last opened from the chat. Pressed again for the same item, it closes
-- the window.
function Touchstone_ShowHoveredItem()
	if not DATA or not DATA.houses then
		say(dataProblem or "No price data loaded.")
		return
	end
	local itemId = tooltipItem(GameTooltip) or tooltipItem(ItemRefTooltip)
	if not itemId then
		say("Point at an item and press the key again.")
		return
	end
	if ns.window.shownItem() == itemId then
		ns.window.hide()
		return
	end
	ns.window.showItem(itemId)
end
BINDING_NAME_TOUCHSTONE_ITEM = "Price history of the item under the mouse"

-- The auction house window shows the view of the item in focus: the item
-- whose auctions are open, or the item in the sell slot.
--
-- Where: in the free space below the Buy button while a commodity's auctions
-- are open, and below the button that posts the auction in the sell views, if
-- there is enough. The view of an item that is not a commodity has no free
-- space, so there it is on top of the category list at the left. Otherwise,
-- as in the tabs of other addons, in a frame beside the window, which is also
-- where it is with the setting "beside the window".
local dock       -- the frame beside the window
local inside     -- the view inside the window
local focusItem
local focusSelling  -- the item in focus is in the sell view of another addon
local dismissed  -- the item whose view the player closed, until another comes into focus

local function child(key)
	local c = AuctionHouseFrame[key]
	return type(c) == "table" and c or nil
end

local function visible(key)
	local c = child(key)
	return c and c.IsVisible and c:IsVisible() and c or nil
end

-- Which of Blizzard's views is open: "buy" (an item's auctions, with the
-- category list beside them), "sell" (also returns the sell frame), "browse"
-- (search results, no item in focus) or "other" (the owned auctions and the
-- tabs of other addons).
local function auctionContext()
	if visible("CategoriesList") and (visible("ItemBuyFrame") or visible("CommoditiesBuyFrame")) then
		return "buy"
	end
	local sell = visible("ItemSellFrame") or visible("CommoditiesSellFrame")
	if sell then return "sell", sell end
	if visible("BrowseResultsFrame") then return "browse" end
	return "other"
end

local function hideAuctionViews()
	if dock then dock:Hide() end
	if inside then inside:Hide() end
end

-- A frame's size along one axis, or fallback if the client does not tell.
local function measure(value, fallback)
	value = tonumber(value)
	return value and value > 50 and value or fallback
end

-- The height of the empty space in frame under its button, or nil if it is
-- too low for a chart.
local MIN_SPACE = 100

local function spaceBelow(button, frame)
	if type(button) ~= "table" or not button.GetBottom or not frame.GetBottom then return nil end
	local top, bottom = tonumber((button:GetBottom())), tonumber((frame:GetBottom()))
	if not top or not bottom then return nil end
	local space = top - bottom - 16
	return space >= MIN_SPACE and space or nil
end

-- The frame with the free space for the view and the height of that space, or
-- nil: the left half of a commodity's auctions, or the sell frame.
local function freeSpace(context, sell)
	if context == "sell" then
		local space = spaceBelow(sell.PostButton, sell)
		return space and sell, space
	end
	local buy = context == "buy" and visible("CommoditiesBuyFrame")
	local display = buy and buy.BuyDisplay
	if type(display) ~= "table" then return nil end
	local space = spaceBelow(display.BuyButton, display)
	return space and display, space
end

-- The item in a sell frame's slot, or nil.
local function sellItem(sell)
	if not sell.GetItem or not C_Item or not C_Item.GetItemID then return nil end
	local ok, location = pcall(sell.GetItem, sell)
	if not ok or not location then return nil end
	local found, itemId = pcall(C_Item.GetItemID, location)
	return found and tonumber(itemId) or nil
end

local function createDock()
	local f = CreateFrame("Frame", "TouchstonePanel", AuctionHouseFrame, "BasicFrameTemplateWithInset")
	f:SetSize(PANEL_WIDTH, PANEL_HEIGHT)
	f:SetPoint("TOPLEFT", AuctionHouseFrame, "TOPRIGHT", 2, 0)
	f:EnableMouse(true)
	f.title = f:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
	f.title:SetPoint("TOP", 0, -5)
	f.title:SetText("Touchstone")
	f.view = createView(f)
	f.view:SetPoint("TOPLEFT", 8, -26)
	sizeView(f.view, PANEL_WIDTH - 16, PANEL_HEIGHT - 26 - 8, true)
	return f
end

local function createInside()
	local v = createView(AuctionHouseFrame, "TouchstoneInside")
	v:EnableMouse(true)
	v.close = CreateFrame("Button", nil, v, "UIPanelCloseButton")
	v.close:SetSize(22, 22)
	v.close:SetPoint("TOPRIGHT", 1, 1)
	-- The category list is back until another item is opened.
	v.close:SetScript("OnClick", function()
		dismissed = focusItem
		v:Hide()
	end)
	return v
end

local function showAuctionItem(itemId)
	focusItem = itemId
	if itemId ~= dismissed then dismissed = nil end
	local context, sell = auctionContext()
	if context == "browse" then
		hideAuctionViews()
		return
	end
	local host, space
	if not db.ahPanelBeside then host, space = freeSpace(context, sell) end
	-- The sell view the item is in: the game's sell frame, or true for the
	-- sell view of another addon, whose price and quantity cannot be read.
	local sellView = context == "sell" and sell or (context == "other" and focusSelling) or nil
	if host then
		inside = inside or createInside()
		inside.sell = sellView
		inside:ClearAllPoints()
		inside:SetPoint("BOTTOMLEFT", host, "BOTTOMLEFT", 8, 8)
		inside:SetFrameLevel((tonumber((host:GetFrameLevel())) or 1) + 30)
		sizeView(inside, measure(host:GetWidth(), 363) - 16, space, false)
		inside.background:SetColorTexture(0, 0, 0, 0.3)
		inside.close:Hide()
	elseif context == "buy" and not db.ahPanelBeside then
		-- This one covers the category list, so the player can close it.
		if dismissed then
			hideAuctionViews()
			return
		end
		local list = AuctionHouseFrame.CategoriesList
		inside = inside or createInside()
		inside.sell = nil
		inside:ClearAllPoints()
		inside:SetPoint("TOPLEFT", list, "TOPLEFT")
		inside:SetFrameLevel((tonumber((list:GetFrameLevel())) or 1) + 30)
		sizeView(inside, measure(list:GetWidth(), 168), measure(list:GetHeight(), 438), true, 16)
		inside.background:SetColorTexture(0.04, 0.04, 0.04, 0.97)
		inside.close:Show()
	else
		if inside then inside:Hide() end
		dock = dock or createDock()
		dock.view.sell = sellView
		drawView(dock.view, itemId)
		dock:Show()
		return
	end
	if dock then dock:Hide() end
	drawView(inside, itemId)
	inside:Show()
end

-- selling: whether the item is in the sell view of another addon, if the
-- caller knows. A caller that does not leaves it as it is for the same item.
local function onAuctionItem(itemId, selling)
	if type(itemId) ~= "number" or not db or db.ahPanel == false or not DATA or not DATA.houses then return end
	if not AuctionHouseFrame or not AuctionHouseFrame:IsShown() then return end
	-- Auctionator's undercut scan searches every owned auction in turn.
	if AuctionatorCancellingFrame and AuctionatorCancellingFrame:IsShown() then return end
	if selling ~= nil then
		focusSelling = selling
	elseif itemId ~= focusItem then
		focusSelling = false
	end
	showAuctionItem(itemId)
end

-- Blizzard's view changed: move the view to its place in the new one, or hide
-- it if the new one has no item in focus.
local function onDisplayMode()
	if not db or db.ahPanel == false or not DATA or not DATA.houses then return end
	local context, sell = auctionContext()
	local itemId = context == "buy" and focusItem or context == "sell" and sellItem(sell) or nil
	if itemId then
		showAuctionItem(itemId)
	else
		focusItem, focusSelling, dismissed = nil, false, nil
		hideAuctionViews()
	end
end

-- Auctionator's tabs tell which item was clicked, before any search is sent.
local function hookAuctionator()
	local bus = type(Auctionator) == "table" and Auctionator.EventBus
	if type(bus) ~= "table" or not bus.Register then return end
	local buying = Auctionator.Buying and Auctionator.Buying.Events or {}
	local selling = Auctionator.Selling and Auctionator.Selling.Events or {}
	local names = {}
	for _, name in pairs({ buying.ShowItemBuy, buying.ShowCommodityBuy, selling.BagItemClicked }) do
		names[#names + 1] = name
	end
	if #names == 0 then return end
	local listener = {
		ReceiveEvent = function(_, name, info)
			if type(info) ~= "table" then return end
			local link = type(info.itemLink) == "string" and info.itemLink:match("item:(%d+)")
			onAuctionItem(tonumber(type(info.itemKey) == "table" and info.itemKey.itemID or info.itemID or link),
				selling.BagItemClicked ~= nil and name == selling.BagItemClicked)
		end,
	}
	pcall(bus.Register, bus, listener, names)
end

-- An item comes into focus when its row is clicked in Blizzard's search
-- results, when it is put in the sell slot, and when a search for it is sent,
-- which is what every tab does to open an item, those of other addons
-- included. The results of that search are a last resort, for a client whose
-- window lacks the functions hooked here.
local function hookAuctionWindow()
	if AuctionHouseFrame.SelectBrowseResult then
		hooksecurefunc(AuctionHouseFrame, "SelectBrowseResult", function(_, result)
			onAuctionItem(result and result.itemKey and result.itemKey.itemID)
		end)
	end
	if AuctionHouseFrame.SetDisplayMode then
		hooksecurefunc(AuctionHouseFrame, "SetDisplayMode", onDisplayMode)
	end
	for _, key in ipairs({ "ItemSellFrame", "CommoditiesSellFrame" }) do
		local sell = child(key)
		if sell and sell.SetItem then
			hooksecurefunc(sell, "SetItem", function()
				local itemId = sellItem(sell)
				if itemId then
					onAuctionItem(itemId)
				elseif auctionContext() == "sell" then
					focusItem = nil
					hideAuctionViews()
				end
			end)
		end
	end
	hookAuctionator()
end

local function hookAuctionHouse()
	-- Not for the searches that Live.lua sends for the Touchstone window, nor for
	-- their results: those items are not in focus in this window.
	local onSearch = function(itemKey)
		local itemId = type(itemKey) == "table" and itemKey.itemID or nil
		if itemId and ns.live.searchSent(itemId) then return end
		onAuctionItem(itemId)
	end
	for _, name in ipairs({ "SendSearchQuery", "SendSellSearchQuery" }) do
		if C_AuctionHouse and C_AuctionHouse[name] then hooksecurefunc(C_AuctionHouse, name, onSearch) end
	end

	local hooked = false
	local frame = CreateFrame("Frame")
	frame:SetScript("OnEvent", function(_, event, arg)
		if not hooked and AuctionHouseFrame then
			hooked = true
			hookAuctionWindow()
		end
		if event == "AUCTION_HOUSE_CLOSED" then
			focusItem, focusSelling = nil, false
			hideAuctionViews()
		elseif event == "ITEM_SEARCH_RESULTS_UPDATED" or event == "COMMODITY_SEARCH_RESULTS_UPDATED" then
			local itemId = type(arg) == "table" and arg.itemID or arg
			if not ns.live.isOwn(itemId) then onAuctionItem(itemId) end
		end
	end)
	-- A client with the older auction house lacks the search events.
	for _, event in ipairs({ "AUCTION_HOUSE_SHOW", "AUCTION_HOUSE_CLOSED",
		"ITEM_SEARCH_RESULTS_UPDATED", "COMMODITY_SEARCH_RESULTS_UPDATED" }) do
		pcall(frame.RegisterEvent, frame, event)
	end
end

local function handleHouseCommand(arg)
	local list = sortedHouses()
	if arg == "" then
		for i, house in ipairs(list) do
			say("%d. %s%s", i, house.name, house.key == houseKey and " (active)" or "")
		end
		local rules = ruleset()
		say(rules and ("Your ruleset is " .. rules .. ".") or "The client does not tell the ruleset.")
		say("/touchstone house <number> selects a house, /touchstone house auto detects it.")
	elseif arg == "auto" then
		db.houses[characterKey] = nil
		setHouse(detectHouse())
		say("Using %s.", DATA.houses[houseKey].name)
	else
		local choice = list[tonumber(arg) or 0]
		if not choice then
			say("No house number %s. Type /touchstone house to list them.", arg)
			return
		end
		db.houses[characterKey] = choice.key
		setHouse(choice.key)
		say("Using %s.", choice.name)
	end
end

local function dataText()
	if not DATA or not DATA.houses then return dataProblem or "No price data loaded." end
	local text = format("Price data %s to %s, built %s.", DATA.days[1], DATA.days[#DATA.days],
		DATA.generated and date("%Y-%m-%d %H:%M", DATA.generated) or "?")
	if packAxis and packAxis.n > 0 then
		text = text .. format(" Hourly prices from %s to %s.", packAxis.labels[1], packAxis.labels[packAxis.n])
	end
	return text
end

-- For the settings and the Touchstone window: the house in use and ways to change it.
ns.house = {
	dataText = dataText,
	-- The key of the active house in the price data.
	key = function() return houseKey end,
	-- The houses to compare the active one with, as { key, label } in the
	-- order Alliance, Horde, Blackwater, and what they share: the houses of
	-- the active house's ruleset ("Normal"), or the groups over all rulesets.
	columns = function()
		local ids, rules
		for name, list in pairs(RULESET_HOUSES) do
			for _, id in ipairs(list) do
				if id == houseKey then ids, rules = list, name end
			end
		end
		local columns = {}
		for i, faction in ipairs(HOUSE_FACTIONS) do
			local key = ids and ids[i]
			if not ids then
				for candidate in pairs(DATA.houses) do
					if type(candidate) == "string" and candidate:lower():find("group:" .. faction:lower(), 1, true) == 1 then
						key = candidate
					end
				end
			end
			if key and DATA.houses[key] then
				columns[#columns + 1] = { key = key, label = faction }
			end
		end
		return columns, rules or "all rulesets"
	end,
	-- Nil without price data.
	name = function()
		return DATA and DATA.houses and houseKey and DATA.houses[houseKey].name
	end,
	-- "Horde: Normal" for the house with that key, or nil.
	label = function(key)
		return DATA and DATA.houses and DATA.houses[key] and labelFor(key) or nil
	end,
	-- Selects the house delta places further down the list of /touchstone house.
	step = function(delta)
		local list = sortedHouses()
		local index = 1
		for i, house in ipairs(list) do
			if house.key == houseKey then index = i end
		end
		local choice = list[(index - 1 + delta) % #list + 1]
		db.houses[characterKey] = choice.key
		setHouse(choice.key)
	end,
	detect = function()
		db.houses[characterKey] = nil
		setHouse(detectHouse())
	end,
}

local tooltipOption = {
	text = "Show prices in item tooltips",
	get = function() return db.tooltips ~= false end,
	set = function(on) db.tooltips = on end,
}
local panelOption = {
	text = "Show the price history of the item in focus in the auction house window",
	get = function() return db.ahPanel ~= false end,
	set = function(on)
		db.ahPanel = on
		if not on then hideAuctionViews() end
	end,
}
local besideOption = {
	text = "Show it beside the auction house window, not inside it",
	get = function() return db.ahPanelBeside == true end,
	set = function(on)
		db.ahPanelBeside = on or nil
		local shown = dock and dock:IsShown() or inside and inside:IsShown()
		if shown and focusItem then showAuctionItem(focusItem) end
	end,
}
local function megabytes(bytes)
	return format(bytes >= 10e6 and "%.0f MB" or "%.1f MB", bytes / 1e6)
end
local hourlyOption = {
	text = "Keep the hourly prices for a month, not only for the last days",
	-- A line under the setting: what it costs, or what it holds now.
	note = function()
		if not DATA or not packAxis then return "This data pack has no hourly prices." end
		if cacheProblem then return cacheProblem end
		if cache then
			local houses, bytes, oldest = cacheUse()
			if houses == 0 then return "Nothing kept yet: this auction house has no hourly prices." end
			return format("Keeps %s for %d auction house%s, from %s on. Turning it off deletes them.",
				megabytes(bytes), houses, houses == 1 and "" or "s", ns.chart.dayName(oldest).long)
		end
		local estimate = cacheEstimate()
		return format("The data pack has them for %d days. Keeping %d days takes about %s of memory and disk space for each auction house you use, and makes logging in and out slower.",
			#packAxis.days, DATA.maxAgeDays or 30, estimate and megabytes(estimate) or "20 MB")
	end,
	get = function() return db.keepHourly == true end,
	set = function(on)
		db.keepHourly = on or nil
		if on then
			updateCache()
		else
			dropCache()
		end
		if ns.window and ns.window.refresh then ns.window.refresh() end
	end,
}
ns.options[#ns.options + 1] = tooltipOption
ns.options[#ns.options + 1] = panelOption
ns.options[#ns.options + 1] = besideOption
-- hourlyOption is not listed: hourly prices are held back from this release.
-- The data packs come without them, so the charts are daily and nothing is
-- kept; the folder Touchstone_Cache is not shipped.

SLASH_TOUCHSTONE1, SLASH_TOUCHSTONE2 = "/touchstone", "/tstone"
SlashCmdList.TOUCHSTONE = function(msg)
	msg = strtrim(msg or "")
	local cmd, arg = msg:match("^(%S*)%s*(.-)$")
	local command = ns.commands[cmd:lower()]
	if command then
		command(arg)
		return
	end
	if not DATA then
		say(dataProblem or "No price data loaded.")
		say("/touchstone trades, /touchstone settings and /touchstone vendor work without it.")
		return
	end
	if cmd:lower() == "house" then
		handleHouseCommand(arg)
		return
	end
	if cmd:lower() == "ah" then
		panelOption.set(not panelOption.get())
		say("The price history in the auction house window is %s.", panelOption.get() and "on" or "off")
		return
	end
	local itemId = tonumber(msg:match("item:(%d+)") or msg:match("^(%d+)$"))
	if itemId then
		ns.window.showItem(itemId)
		return
	end
	if msg == "" then
		ns.window.toggle()
		return
	end
	if cmd:lower() ~= "help" and ns.items.searchable() then
		ns.window.search(msg)
		return
	end
	-- /touchstone help, and without item names anything else that is not a command.
	say("%s House: %s.", dataText(), DATA.houses[houseKey].name)
	say("/touchstone opens the Touchstone window. /touchstone <item name, link or id> opens it on an item, as does the key set in the settings with the mouse on an item.")
	say("/touchstone house lists auction houses. /touchstone ah turns the price history in the auction house window on or off.")
	say("/touchstone trades shows what you bought and sold, /touchstone settings the settings. Both are also in the Touchstone tab of the auction house window.")
	say("/touchstone vendor marks auctions near the vendor price. /touchstone live tells what was read from the auction house.")
	say("/touchstone minimap shows or hides the button at the minimap.")
	say(SOURCE_TEXT)
end

-- The price data comes in data packs: one addon per region, named
-- Touchstone_Data_<region> and loaded on demand (collector/build-lua.mjs
-- writes them). Each sets Touchstone_Data. Only the pack of the player's
-- region is loaded; a client that does not tell its region gets the first
-- pack installed. A pack's format says which layout of Touchstone_Data it
-- has: this version reads formats DATA_FORMAT_MIN to DATA_FORMAT_MAX.
local DATA_FORMAT_MIN, DATA_FORMAT_MAX = 1, 1
-- The regions with a data pack. KR and TW are held back from this release.
local PACK_REGIONS = { "EU", "US" }
local REGION_CODES = { [1] = "US", [2] = "KR", [3] = "EU", [4] = "TW", [5] = "CN" }

-- The player's region, "EU", or nil.
local function regionCode()
	if GetCurrentRegionName then
		local ok, name = pcall(GetCurrentRegionName)
		if ok and type(name) == "string" and name ~= "" then return name:upper() end
	end
	if GetCurrentRegion then
		local ok, id = pcall(GetCurrentRegion)
		if ok then return REGION_CODES[id] end
	end
	return nil
end

local function packFor(region) return "Touchstone_Data_" .. region end

local function hasPack(region)
	for _, code in ipairs(PACK_REGIONS) do
		if code == region then return true end
	end
	return false
end

-- Why a pack did not load, from the reason LoadAddOn gives.
local function loadFailure(name, reason)
	if reason == "MISSING" then
		return format("The data pack %s is not installed, so there are no prices. Install it next to Touchstone.", name)
	elseif reason == "DISABLED" then
		return format("The data pack %s is disabled. Enable it in the AddOns list at the character selection.", name)
	elseif reason == "INTERFACE_VERSION" then
		return format("The data pack %s is out of date for this client. Update it.", name)
	end
	return format("The data pack %s could not be loaded (%s).", name, tostring(reason))
end

-- Loads the data pack of the player's region. Returns Touchstone_Data, or
-- nil and why there is none, as a sentence. Sets packName.
local function loadDataPack()
	local region = regionCode()
	if region then
		packName = packFor(region)
		local ok, reason = loadAddOn(packName)
		if not ok and reason == "MISSING" and not hasPack(region) then
			return nil, format("There is no data pack for the region %s yet, so there are no prices.", region)
		end
		if not ok then return nil, loadFailure(packName, reason) end
	else
		for _, code in ipairs(PACK_REGIONS) do
			if loadAddOn(packFor(code)) then
				packName = packFor(code)
				say("The client does not tell its region. Using the prices of %s.", code)
				break
			end
		end
		if not packName then
			return nil, "No data pack is installed, so there are no prices. Install the one of your region (Touchstone_Data_EU or _US) next to Touchstone."
		end
	end
	local data = Touchstone_Data
	if type(data) ~= "table" or not data.houses then
		return nil, format("The data pack %s has no price data. Update it.", packName)
	end
	local version = tonumber(data.format) or 0
	if version > DATA_FORMAT_MAX then
		return nil, format("The data pack %s needs a newer version of Touchstone. Update the addon.", packName)
	elseif version < DATA_FORMAT_MIN then
		return nil, format("The data pack %s is older than this version of Touchstone can read. Update the data pack.", packName)
	end
	return data
end

local events = CreateFrame("Frame")
events:RegisterEvent("PLAYER_LOGIN")
events:RegisterEvent("PLAYER_ENTERING_WORLD")
events:SetScript("OnEvent", function(_, event)
	if event == "PLAYER_ENTERING_WORLD" then
		-- Again, in case the game rules were not loaded at login. The house
		-- is then certain, so the hourly prices are sorted out here.
		if db and DATA and DATA.houses then
			local first = not entered
			entered = true
			chooseHouse()
			if first then dropUnusedScans() end
		end
		return
	end
	TouchstoneDB = TouchstoneDB or {}
	db = TouchstoneDB
	db.houses = db.houses or {}
	for _, init in ipairs(ns.onLogin) do
		init(db)
	end
	DATA, dataProblem = loadDataPack()
	if not DATA then
		say(dataProblem)
		return
	end
	if DATA.days[#DATA.days] < cutoffDay() then
		say("The price data is more than %d days old and is hidden. Update %s.", DATA.maxAgeDays or 30, packName)
	end
	if type(DATA.scanDays) == "table" and type(DATA.scanTimes) == "table" and type(DATA.scanTimes[1]) == "table" then
		packAxis = makeAxis(DATA.scanDays, DATA.scanTimes)
	end
	for i, name in ipairs(DATA.seriesFields or {}) do
		seriesIndex[name] = i
	end
	nameHouses()
	chooseHouse()
	hookTooltips()
	hookAuctionHouse()
	learnMissingNames()
end)
