-- Live prices: the cheapest auction of an item as the auction house shows it,
-- read while the player is at an auctioneer ("connected").
--
-- A price is read from the results of every search for one item's auctions:
-- those the auction house window sends when the player opens an item, those
-- of other addons, and the search sent here when the Touchstone window shows an
-- item (request). The search sent here asks for the item in every variant
-- ("of the Eagle", "of the Owl"), as the price data counts them as one item.
--
-- How the search is sent: with an item key written out here, without an item
-- level, since a key with a level finds one variant only; for weapons and
-- armour with SendSellSearchQuery, which finds every variant, and for the
-- rest with SendSearchQuery. If no results are announced, they are looked for
-- anyway, and then the other of the two searches is tried. /touchstone live
-- prints what was sent and what came back.
--
-- The readings are kept, so that the Touchstone window can show them as the newest
-- price away from the auctioneer too:
--   db.seen = { [house key] = { [itemId] = { price, time } } }
-- A newer reading replaces an older one. A reading is dropped when the price
-- data has a scan that is newer, and when it is 30 days old.
--
-- The whole price list of the last search for an item is kept for the visit
-- as well (ladder), for the chance to sell in the sell view (Sell.lua).
--
-- The house of a reading is the auctioneer's: the house of the auctioneer's
-- faction, or the Blackwater house at an auctioneer without a faction, of the
-- ruleset of the house in use.
local _, ns = ...

local db
local MAX_AGE = 30 * 86400
local NOW_AGE = 300          -- a reading this young is the price now, while connected
local REUSE_AGE = 10         -- a reading this young is not asked for again
local WAIT = 8               -- seconds to wait for the answer to a search
local POLL_AFTER = 1.5       -- seconds without an answer before the results are looked for anyway
local RETRY_AFTER = 3        -- seconds without an answer before the other search is tried
local TRACE_LINES = 40
local TICK = 0.25
local MAX_RESULTS = 200      -- auctions looked at for the cheapest buyout
local MAX_LADDER = 2000      -- results read into a price list

local connectedHouse         -- the key of the auctioneer's house while the auction house is open
local read = {}              -- [itemId] = true: read during this visit
local empty = {}             -- [itemId] = true: the last search of this visit found no auction
local own = {}               -- [itemId] = true: the last search for the item was sent here
local ladders = {}           -- [itemId] = { prices, units, full, time }: the price list read during this visit
local sending                -- the item whose search is being sent
local pending                -- { itemId, key, since, sent, other, retried }: the search asked for
local ticker = CreateFrame("Frame")
local trace = {}             -- the last things sent and received, for /touchstone live

local function note(fmt, ...)
	trace[#trace + 1] = date("%H:%M:%S") .. " " .. format(fmt, ...)
	if #trace > TRACE_LINES then table.remove(trace, 1) end
end

local function api()
	return type(C_AuctionHouse) == "table" and C_AuctionHouse or nil
end

local function changed(itemId)
	if ns.window and ns.window.liveChanged then ns.window.liveChanged(itemId) end
	if ns.sell and ns.sell.liveChanged then ns.sell.liveChanged(itemId) end
end

-- Keeps the price list of an item: list has { unit price, units } per result.
-- prices are the distinct prices, cheapest first, and units[i] the units at
-- prices[i]. full: the auction house sent every auction of the item.
local function keepLadder(itemId, list, full)
	table.sort(list, function(a, b) return a[1] < b[1] end)
	local prices, units = {}, {}
	for _, entry in ipairs(list) do
		local n = #prices
		if prices[n] == entry[1] then
			units[n] = units[n] + entry[2]
		else
			prices[n + 1], units[n + 1] = entry[1], entry[2]
		end
	end
	ladders[itemId] = { prices = prices, units = units, full = full, time = time() }
end

-- Whether the auction house says it sent every result: has is the name of
-- the function that tells. A client without it is taken at its word.
local function hasFull(has, key, count)
	local ah = api()
	if count >= MAX_LADDER then return false end
	if not ah or not ah[has] then return true end
	local ok, full = pcall(ah[has], key)
	return not ok or full ~= false
end

-- The key of the house whose auctions the auctioneer shows.
local function auctioneerHouse()
	if not ns.prices.loaded() then return nil end
	local home = ns.house.key()
	if not UnitExists or not UnitExists("npc") then return home end
	local faction = UnitFactionGroup("npc")
	local label = (faction == "Alliance" or faction == "Horde") and faction or "Blackwater"
	for _, column in ipairs(ns.house.columns()) do
		if column.label == label then return column.key end
	end
	return home
end

-- Keeps a price read now, or with price nil that the item has no auction.
-- complete: the search was for every variant of the item. The cheapest
-- auction of one variant only replaces a reading of this visit if it is cheaper.
local function record(itemId, price, complete)
	if not connectedHouse or not db then return end
	local house = db.seen[connectedHouse]
	local old = house and house[itemId]
	if not price then
		if not complete then return end
		if house then house[itemId] = nil end
		read[itemId] = nil
		empty[itemId] = true
	else
		if not complete and old and read[itemId] and old[1] <= price then return end
		if not house then
			house = {}
			db.seen[connectedHouse] = house
		end
		house[itemId] = { price, time() }
		read[itemId] = true
		empty[itemId] = nil
	end
	if pending and pending.itemId == itemId then pending = nil end
	changed(itemId)
end

local function readCommodity(itemId, event)
	local ah = api()
	if type(itemId) ~= "number" or not ah or not ah.GetNumCommoditySearchResults or not ah.GetCommoditySearchResultInfo then return end
	local ok, count = pcall(ah.GetNumCommoditySearchResults, itemId)
	count = ok and tonumber(count) or 0
	local lowest
	local list = {}
	for i = 1, math.min(count, MAX_LADDER) do
		local found, info = pcall(ah.GetCommoditySearchResultInfo, itemId, i)
		local price = found and type(info) == "table" and tonumber(info.unitPrice)
		if price and price > 0 then
			if not lowest or price < lowest then lowest = price end
			list[#list + 1] = { price, math.max(tonumber(info.quantity) or 1, 1) }
		end
	end
	keepLadder(itemId, list, hasFull("HasFullCommoditySearchResults", itemId, count))
	note("%s: item %d, %d results, cheapest %s", event, itemId, count, tostring(lowest))
	record(itemId, lowest, true)
end

local function readItem(itemKey, event)
	local ah = api()
	local itemId = type(itemKey) == "table" and tonumber(itemKey.itemID)
	if not itemId or not ah or not ah.GetNumItemSearchResults or not ah.GetItemSearchResultInfo then return end
	local ok, count = pcall(ah.GetNumItemSearchResults, itemKey)
	count = ok and tonumber(count) or 0
	local lowest
	local list = {}
	for i = 1, math.min(count, MAX_RESULTS) do
		local found, info = pcall(ah.GetItemSearchResultInfo, itemKey, i)
		local price = found and type(info) == "table" and tonumber(info.buyoutAmount)
		if price and price > 0 then
			if not lowest or price < lowest then lowest = price end
			-- The buyout is for one item: quantity counts the auctions that
			-- are alike, which the auction house sends as one result.
			list[#list + 1] = { price, math.max(tonumber(info.quantity) or 1, 1) }
		end
	end
	keepLadder(itemId, list, count <= MAX_RESULTS and hasFull("HasFullItemSearchResults", itemKey, count))
	local complete = own[itemId] == true
		or ((tonumber(itemKey.itemLevel) or 0) == 0 and (tonumber(itemKey.itemSuffix) or 0) == 0)
	note("%s: item %d (level %s, suffix %s), %d results, cheapest buyout %s%s", event, itemId, tostring(itemKey.itemLevel),
		tostring(itemKey.itemSuffix), count, tostring(lowest), complete and "" or ", one variant")
	record(itemId, lowest, complete)
end

-- Whether the item is a weapon or a piece of armour, which come in variants.
local function isGear(itemId)
	local instant = C_Item and C_Item.GetItemInfoInstant or GetItemInfoInstant
	if not instant then return false end
	local ok, _, _, _, _, _, classId = pcall(instant, itemId)
	return ok and (classId == 2 or classId == 4)
end

local function sorts()
	local order = Enum and Enum.AuctionHouseSortOrder
	local by = order and order.Price
	return by ~= nil and { { sortOrder = by, reverseSort = false } } or {}
end

-- Whether the auction house takes a search now.
local function ready()
	local ah = api()
	if not ah.IsThrottledMessageSystemReady then return true end
	local ok, isReady = pcall(ah.IsThrottledMessageSystemReady)
	return not ok or isReady ~= false
end

-- Sends the pending search with the game's function of that name. Returns
-- whether it went out.
local function send(name)
	local search = api()[name]
	local itemId = pending.itemId
	if not search then return false end
	own[itemId] = true
	sending = itemId
	local ok, problem = pcall(search, pending.key, sorts(), false)
	sending = nil
	note("%s for item %d: %s", name, itemId, ok and "sent" or ("failed, " .. tostring(problem)))
	return ok
end

-- Sends the search asked for, if the auction house takes one now.
local function trySend()
	local ah = api()
	if not pending or pending.sent or not connectedHouse then return end
	if not ah or not ah.SendSearchQuery then
		note("item %d: this client has no SendSearchQuery", pending.itemId)
		pending = nil
		return
	end
	if not ready() then
		if not pending.waited then note("item %d: waiting, the auction house takes no search now", pending.itemId) end
		pending.waited = true
		return
	end
	local first, other = "SendSearchQuery", "SendSellSearchQuery"
	if isGear(pending.itemId) and ah.SendSellSearchQuery then first, other = other, first end
	if send(first) then
		pending.sent, pending.other = GetTime(), other
	else
		own[pending.itemId] = nil
		pending = nil
	end
end

-- The results of the pending search, looked for without an event that
-- announces them.
local function poll()
	local ah, itemId, key = api(), pending.itemId, pending.key
	local ok, count = pcall(ah.GetNumCommoditySearchResults, itemId)
	if ok and (tonumber(count) or 0) > 0 then
		readCommodity(itemId, "found without an event, as a commodity")
		return
	end
	ok, count = pcall(ah.GetNumItemSearchResults, key)
	if ok and (tonumber(count) or 0) > 0 then
		readItem(key, "found without an event, as an item")
	end
end

-- Runs while a search is asked for: sends it when it can be sent, looks for
-- an answer that was not announced, and gives up on one that gets no answer.
local sinceTick = 0
local function onTick(_, seconds)
	sinceTick = sinceTick + (seconds or 0)
	if sinceTick < TICK then return end
	sinceTick = 0
	if pending then
		local now = GetTime()
		if now - (pending.sent or pending.since) > WAIT then
			local itemId = pending.itemId
			note("item %d: no answer in %d seconds", itemId, WAIT)
			pending = nil
			changed(itemId)
		elseif not pending.sent then
			trySend()
		else
			if now - pending.sent > POLL_AFTER then poll() end
			if pending and not pending.retried and now - pending.sent > RETRY_AFTER and ready() then
				pending.retried = true
				if api()[pending.other] then send(pending.other) end
			end
		end
	end
	if not pending then ticker:SetScript("OnUpdate", nil) end
end

local function prune()
	local last, now = ns.prices.lastScan(), time()
	for key, house in pairs(db.seen) do
		for itemId, entry in pairs(house) do
			if type(entry) ~= "table" or not tonumber(entry[1]) or not tonumber(entry[2])
				or (last and entry[2] <= last) or now - entry[2] > MAX_AGE then
				house[itemId] = nil
			end
		end
		if not next(house) then db.seen[key] = nil end
	end
end

ns.live = {
	-- The key of the auctioneer's house while the auction house is open, else nil.
	connected = function() return connectedHouse end,
	-- The cheapest auction of the item read in a house (default: the house in
	-- use): its price, when it was read, and whether that is the price now.
	reading = function(itemId, house)
		house = house or ns.house.key()
		local seen = db and house and db.seen[house]
		local entry = seen and seen[itemId]
		if not entry then return nil end
		local now = time()
		if house == connectedHouse and read[itemId] then
			return entry[1], entry[2], now - entry[2] < NOW_AGE
		end
		local last = ns.prices.lastScan()
		if (last and entry[2] <= last) or now - entry[2] > MAX_AGE then
			seen[itemId] = nil
			return nil
		end
		return entry[1], entry[2], false
	end,
	-- Asks the auction house for the item's auctions. The answer arrives
	-- later, and ns.window.liveChanged(itemId) tells of it. A reading made
	-- seconds ago is not asked for again, unless force is set.
	request = function(itemId, force)
		if not connectedHouse or not db or type(itemId) ~= "number" then return end
		local seen = db.seen[connectedHouse]
		local last = seen and seen[itemId]
		if not force and last and read[itemId] and time() - last[2] < REUSE_AGE then return end
		-- Written out: MakeItemKey gives some items an item level.
		pending = { itemId = itemId, since = GetTime(),
			key = { itemID = itemId, itemLevel = 0, itemSuffix = 0, battlePetSpeciesID = 0 } }
		trySend()
		if pending then
			sinceTick = 0
			ticker:SetScript("OnUpdate", onTick)
		end
	end,
	-- The price list of the last search for the item during this visit:
	-- { prices, units, full, time }, see keepLadder. Nil if none was read.
	ladder = function(itemId)
		return connectedHouse and ladders[itemId] or nil
	end,
	-- "reading" while the item's auctions are asked for, "none" if the item
	-- had no auction with a buyout when last read during this visit.
	status = function(itemId)
		if not connectedHouse or not itemId then return nil end
		if pending and pending.itemId == itemId then return "reading" end
		return empty[itemId] and "none" or nil
	end,
	-- For the hook on the game's search functions: whether the search for the
	-- item that was just sent is the one sent here. Another one makes the
	-- item's results the player's own business again.
	searchSent = function(itemId)
		if sending == itemId then return true end
		own[itemId] = nil
		return false
	end,
	-- Whether the item's search results answer a search sent here.
	isOwn = function(itemId) return own[itemId] == true end,
}

ns.onLogin[#ns.onLogin + 1] = function(saved)
	db = saved
	if type(db.seen) ~= "table" then db.seen = {} end

	local pruned = false
	local frame = CreateFrame("Frame")
	frame:SetScript("OnEvent", function(_, event, arg)
		if event == "PLAYER_ENTERING_WORLD" then
			if not pruned and ns.prices.loaded() then
				pruned = true
				prune()
			end
		elseif event == "AUCTION_HOUSE_SHOW" then
			read, empty, own, pending, ladders = {}, {}, {}, nil, {}
			connectedHouse = auctioneerHouse()
			local hasUnit = UnitExists and UnitExists("npc")
			note("auction house opened: %s, house %s",
				hasUnit and ("auctioneer's faction " .. tostring(UnitFactionGroup("npc") or "none")) or "no auctioneer to ask",
				tostring(connectedHouse))
			changed(nil)
		elseif event == "AUCTION_HOUSE_CLOSED" then
			read, empty, own, pending, ladders = {}, {}, {}, nil, {}
			connectedHouse = nil
			note("auction house closed")
			changed(nil)
		elseif event == "COMMODITY_SEARCH_RESULTS_UPDATED" or event == "COMMODITY_SEARCH_RESULTS_ADDED" then
			readCommodity(arg, event)
		elseif event == "ITEM_SEARCH_RESULTS_UPDATED" or event == "ITEM_SEARCH_RESULTS_ADDED" then
			readItem(arg, event)
		elseif event == "AUCTION_HOUSE_THROTTLED_SYSTEM_READY" then
			trySend()
		end
	end)
	-- A client with the older auction house lacks some of these.
	for _, event in ipairs({ "PLAYER_ENTERING_WORLD", "AUCTION_HOUSE_SHOW", "AUCTION_HOUSE_CLOSED",
		"COMMODITY_SEARCH_RESULTS_UPDATED", "COMMODITY_SEARCH_RESULTS_ADDED", "ITEM_SEARCH_RESULTS_UPDATED",
		"ITEM_SEARCH_RESULTS_ADDED", "AUCTION_HOUSE_THROTTLED_SYSTEM_READY" }) do
		pcall(frame.RegisterEvent, frame, event)
	end
end

-- /touchstone live: what was sent to the auction house and what came back, to
-- find out why a price is not read.
ns.commands.live = function()
	ns.say(connectedHouse and "Connected to %s." or "Not at an auctioneer.", connectedHouse and (ns.house.label(connectedHouse) or tostring(connectedHouse)))
	if #trace == 0 then ns.say("Nothing was sent or received yet.") end
	for _, line in ipairs(trace) do
		ns.say(line)
	end
end
