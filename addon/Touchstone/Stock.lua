-- The stock: what the characters hold of items that can be traded, and what
-- it is worth. Trades.lua shows it as the view "Stock".
--
-- The game tells an addon what a character holds only where the character
-- can see it: the bags always, the bank at a banker, the mailbox at a mailbox
-- and the auctions at an auctioneer. Each of these places is read while it is
-- open and kept as it was last seen, per character, so the stock of the
-- account is as old as each character's last visit to each place. Two things
-- are counted before they are seen: an item mailed to a character of the
-- account is in that character's mailbox, and an item put up for auction is
-- among the auctions.
--
-- Only items that are not bound are counted, by item id: the price data has
-- one price per item, so the variants of an item ("of the Monkey") share it.
--
-- What was paid for the stock comes from the trade log: the units held are
-- taken to be the ones bought last (openLots in Trades.lua). The player can
-- enter a price for an item instead, for stock bought before the log knew of
-- it. Both are the player's own figures and are kept. The value now comes
-- from the price data, which shows nothing older than 30 days.
--
-- Saved variables:
--   db.stock[holder][place] = { t = time read, items = { [itemId] = count } }
--                             holder: a character, or "*<group>" for a bank
--                             the account shares. place: "bags", "bank",
--                             "mail" or "auctions". t is missing for a place
--                             that was counted but never read.
--   db.paid[group][itemId]  = copper per unit, entered by the player
local _, ns = ...

local db
local character
local bankOpen, mailOpen, auctionsOpen = false, false, false
local bagsDue = false
local trace = {}        -- [place] = what the last reading of it found, for /touchstone stock info

local PLACES = { "bags", "bank", "mail", "auctions" }
local PLACE_TEXT = { bags = "in bags", bank = "in the bank", mail = "in the mailbox", auctions = "on auction" }
local SETTLE = 0.5      -- seconds to let the bags settle before they are read
local DAY = 86400

local function after(seconds, fn)
	if C_Timer and C_Timer.After then
		C_Timer.After(seconds, fn)
	else
		fn()
	end
end

local function changed()
	if ns.trades then ns.trades.stockChanged() end
end

-- The containers of the bags, of the character's bank and of a bank that the
-- account shares. Newer clients name them in Enum.BagIndex, older ones
-- number them.
local function containers()
	local bags, bank, shared = {}, {}, {}
	local index = Enum and Enum.BagIndex
	if type(index) == "table" then
		for name, id in pairs(index) do
			if type(name) == "string" and type(id) == "number" then
				if name == "Backpack" or name:find("^Bag_") or name == "ReagentBag" then
					bags[#bags + 1] = id
				elseif name == "Bank" or name:find("^BankBag_") or name == "Reagentbank" or name:find("^CharacterBankTab_") then
					bank[#bank + 1] = id
				elseif name:find("^AccountBankTab_") then
					shared[#shared + 1] = id
				end
			end
		end
	end
	local carried = NUM_BAG_SLOTS or 4
	if #bags == 0 then
		for id = 0, carried do
			bags[#bags + 1] = id
		end
	end
	if #bank == 0 then
		bank[1] = BANK_CONTAINER or -1
		for id = carried + 1, carried + (NUM_BANKBAGSLOTS or 6) do
			bank[#bank + 1] = id
		end
	end
	table.sort(bags)
	table.sort(bank)
	table.sort(shared)
	return bags, bank, shared
end

-- The item in a slot: its id, the number in the stack, whether it is bound,
-- and its link. Nil for an empty slot.
local function slotItem(bag, slot)
	local itemId, count, bound, link
	if C_Container and C_Container.GetContainerItemInfo then
		local info = C_Container.GetContainerItemInfo(bag, slot)
		if type(info) ~= "table" then return nil end
		itemId, count, bound, link = info.itemID, info.stackCount, info.isBound, info.hyperlink
	elseif GetContainerItemInfo then
		local _, stack, _, _, _, _, itemLink, _, _, id = GetContainerItemInfo(bag, slot)
		link = itemLink
		itemId, count = id or (link and tonumber(link:match("item:(%d+)"))), stack
	end
	if type(itemId) ~= "number" then return nil end
	if bound == nil and C_Item and C_Item.IsBound and ItemLocation and ItemLocation.CreateFromBagAndSlot then
		local ok, value = pcall(function()
			return C_Item.IsBound(ItemLocation:CreateFromBagAndSlot(bag, slot))
		end)
		if ok then bound = value end
	end
	return itemId, tonumber(count) or 1, bound and true or false, link
end

-- The items in the bags that are not bound, slot by slot:
-- { bag, slot, item, count, link }. For selling them (Auctions.lua).
local function bagSlots()
	local numSlots = C_Container and C_Container.GetContainerNumSlots or GetContainerNumSlots
	local list = {}
	for _, bag in ipairs((containers())) do
		for slot = 1, numSlots and tonumber(numSlots(bag)) or 0 do
			local itemId, count, bound, link = slotItem(bag, slot)
			if itemId and not bound then
				list[#list + 1] = { bag = bag, slot = slot, item = itemId, count = count, link = link }
			end
		end
	end
	return list
end

-- What the containers hold: the items that are not bound, all items, and the
-- number of slots looked at. No slots means that the containers cannot be
-- read from where the character is.
local function readContainers(ids)
	local numSlots = C_Container and C_Container.GetContainerNumSlots or GetContainerNumSlots
	local free, all, slots = {}, {}, 0
	for _, bag in ipairs(ids) do
		for slot = 1, numSlots and tonumber(numSlots(bag)) or 0 do
			slots = slots + 1
			local itemId, count, bound = slotItem(bag, slot)
			if itemId then
				all[itemId] = (all[itemId] or 0) + count
				if not bound then free[itemId] = (free[itemId] or 0) + count end
			end
		end
	end
	return free, all, slots
end

local function kinds(items)
	local n = 0
	for _ in pairs(items) do
		n = n + 1
	end
	return n
end

local function store(holder, place, items, slots)
	db.stock[holder] = db.stock[holder] or {}
	db.stock[holder][place] = { t = time(), items = items }
	trace[holder == character and place or "shared bank"] = format("%d items%s, read %s", kinds(items),
		slots and format(" in %d slots", slots) or "", date("%H:%M:%S"))
	changed()
end

local function readBags()
	bagsDue = false
	local bags, bank, shared = containers()
	local items, _, slots = readContainers(bags)
	if slots > 0 then store(character, "bags", items, slots) end
	if bankOpen then
		items, _, slots = readContainers(bank)
		if slots > 0 then store(character, "bank", items, slots) end
		items, _, slots = readContainers(shared)
		if slots > 0 then store("*" .. ns.account.group(), "bank", items, slots) end
	end
end

-- The bags change in bursts: they are read once the burst is over.
local function bagsChanged()
	if bagsDue or not character then return end
	bagsDue = true
	after(SETTLE, readBags)
end

-- The items in the mailbox. A mail to be paid for on delivery is not the
-- character's yet.
local function readMail()
	if not mailOpen or not GetInboxNumItems or not GetInboxHeaderInfo or not GetInboxItem then return end
	local items = {}
	for index = 1, GetInboxNumItems() do
		local _, _, _, _, _, cod = GetInboxHeaderInfo(index)
		if (tonumber(cod) or 0) == 0 then
			for slot = 1, ATTACHMENTS_MAX_RECEIVE or 16 do
				local _, itemId, _, count = GetInboxItem(index, slot)
				if type(itemId) == "number" then
					items[itemId] = (items[itemId] or 0) + (tonumber(count) or 1)
				end
			end
		end
	end
	store(character, "mail", items)
end

-- The character's auctions that have not sold.
local function readAuctions()
	local api = C_AuctionHouse
	if not auctionsOpen or not api or not api.GetNumOwnedAuctions or not api.GetOwnedAuctionInfo then return end
	if api.HasFullOwnedAuctionResults and not api.HasFullOwnedAuctionResults() then return end
	local sold = Enum and Enum.AuctionStatus and Enum.AuctionStatus.Sold
	if sold == nil then sold = 1 end
	local items = {}
	for index = 1, api.GetNumOwnedAuctions() do
		local info = api.GetOwnedAuctionInfo(index)
		local itemId = type(info) == "table" and type(info.itemKey) == "table" and info.itemKey.itemID
		if type(itemId) == "number" and info.status ~= sold then
			items[itemId] = (items[itemId] or 0) + (tonumber(info.quantity) or 1)
		end
	end
	store(character, "auctions", items)
end

-- Asks the auction house for the character's auctions, as its window does
-- when the player opens the list of them. The answer is read in readAuctions.
local function askAuctions()
	local api = C_AuctionHouse
	if not auctionsOpen or not api or not api.QueryOwnedAuctions then return end
	if api.IsThrottledMessageSystemReady and not api.IsThrottledMessageSystemReady() then return end
	pcall(api.QueryOwnedAuctions, {})
end

--------------------------------------------------------------------------
-- What the stock cost and what it is worth

-- What the newest of the lots cost that make up the units held: the number
-- of units the lots account for, and their cost.
local function lotCost(lots, held)
	local known, cost = 0, 0
	for i = #(lots or {}), 1, -1 do
		local n = math.min(lots[i].q, held - known)
		if n <= 0 then break end
		known, cost = known + n, cost + n * lots[i].each
	end
	return known, cost
end

-- The rows of the Stock view and their totals. A row has the item, the units
-- held and who holds them where, the price now and the value, and what was
-- paid: each, for known of the units, and whether the player entered it.
-- Items without a price and without a purchase are left out. total.value is
-- the value of everything with a price; total.cost was paid for the units
-- whose purchase is known, which are worth total.worth now.
local function rows()
	local group = ns.account.group()
	local held = {}
	for holder, places in pairs(db.stock) do
		local shown
		if holder:sub(1, 1) == "*" then
			shown = holder:sub(2) == group and ns.account.wide()
		else
			shown = ns.account.shows(holder)
		end
		for _, place in ipairs(shown and PLACES or {}) do
			for itemId, count in pairs(places[place] and places[place].items or {}) do
				local entry = held[itemId]
				if not entry then
					entry = { count = 0, holders = {} }
					held[itemId] = entry
				end
				entry.count = entry.count + count
				entry.holders[holder] = entry.holders[holder] or {}
				entry.holders[holder][place] = count
			end
		end
	end

	local lots = ns.trades.openLots()
	local entered = db.paid[group] or {}
	local list, total = {}, { value = 0, cost = 0, worth = 0 }
	for itemId, entry in pairs(held) do
		local price = ns.prices.value(itemId)
		local known, cost
		if entered[itemId] then
			known, cost = entry.count, entered[itemId] * entry.count
		else
			known, cost = lotCost(lots[itemId], entry.count)
		end
		if price or known > 0 then
			local row = { item = itemId, held = entry.count, holders = entry.holders, price = price,
				value = price and price * entry.count or nil, known = known,
				each = known > 0 and cost / known or nil, entered = entered[itemId] ~= nil }
			if price then
				total.value = total.value + row.value
				if known > 0 then
					total.cost, total.worth = total.cost + cost, total.worth + price * known
					if row.each > 0 then row.change = (price - row.each) / row.each end
				end
			end
			list[#list + 1] = row
		end
	end
	table.sort(list, function(a, b)
		if (a.value or -1) ~= (b.value or -1) then return (a.value or -1) > (b.value or -1) end
		return a.item < b.item
	end)
	return list, total
end

-- Lines for the tooltip of a row: who holds the item where, and what is
-- known of its cost.
local function describe(row)
	local lines, now = {}, time()
	local holders = {}
	for holder in pairs(row.holders) do
		holders[#holders + 1] = holder
	end
	table.sort(holders)
	for _, holder in ipairs(holders) do
		local parts = {}
		for _, place in ipairs(PLACES) do
			local count = row.holders[holder][place]
			if count then
				local read = db.stock[holder][place].t
				local days = read and math.floor((now - read) / DAY) or 0
				parts[#parts + 1] = format("%d %s%s", count, PLACE_TEXT[place],
					days >= 1 and format(" (seen %d day%s ago)", days, days == 1 and "" or "s") or "")
			end
		end
		local who = holder:sub(1, 1) == "*" and "The account" or ns.account.name(holder)
		lines[#lines + 1] = who .. ": " .. table.concat(parts, ", ")
	end
	if row.entered then
		lines[#lines + 1] = format("You entered what you paid: %s each.", ns.formatMoney(row.each))
	elseif row.known >= row.held then
		lines[#lines + 1] = format("Bought for %s each, by the trade log.", ns.formatMoney(row.each))
	elseif row.known > 0 then
		lines[#lines + 1] = format("The trade log has the purchase of %d of them, for %s each.", row.known,
			ns.formatMoney(row.each))
	else
		lines[#lines + 1] = "The trade log has no purchase of it."
	end
	lines[#lines + 1] = "Right-click to enter what you paid."
	return lines
end

ns.stock = {
	rows = rows,
	describe = describe,
	bagSlots = bagSlots,
	-- Every item in the bags now, bound or not: { [itemId] = count }.
	counts = function()
		local _, all = readContainers((containers()))
		return all
	end,
	-- Counts n more (or fewer) of an item in a place before the place is read.
	add = function(holder, place, itemId, n)
		if not db or type(itemId) ~= "number" or type(n) ~= "number" then return end
		db.stock[holder] = db.stock[holder] or {}
		local entry = db.stock[holder][place]
		if not entry then
			entry = { items = {} }
			db.stock[holder][place] = entry
		end
		local count = (entry.items[itemId] or 0) + n
		entry.items[itemId] = count > 0 and count or nil
		changed()
	end,
	-- What the player says a unit of the item cost, in copper, or nil.
	paid = function(itemId)
		local group = ns.account.group()
		return db.paid[group] and db.paid[group][itemId] or nil
	end,
	setPaid = function(itemId, copper)
		local group = ns.account.group()
		db.paid[group] = db.paid[group] or {}
		db.paid[group][itemId] = copper
		if not next(db.paid[group]) then db.paid[group] = nil end
		changed()
	end,
}

-- /touchstone stock opens the view. /touchstone stock info tells what was read, to
-- find out why an item is not counted.
ns.commands.stock = function(arg)
	if strtrim(arg or ""):lower() ~= "info" then
		ns.trades.show("stock")
		return
	end
	local bags, bank, shared = containers()
	ns.say("The stock counts for %s. Containers: bags %s, bank %s%s.", ns.account.describe(),
		table.concat(bags, " "), table.concat(bank, " "),
		#shared > 0 and (", shared bank " .. table.concat(shared, " ")) or "")
	for _, place in ipairs({ "bags", "bank", "shared bank", "mail", "auctions" }) do
		ns.say("%s: %s", place, trace[place] or "not read since you logged in")
	end
end

ns.onLogin[#ns.onLogin + 1] = function(saved)
	db = saved
	db.stock = db.stock or {}
	db.paid = db.paid or {}
	character = ns.account.character()

	local frame = CreateFrame("Frame")
	frame:SetScript("OnEvent", function(_, event)
		if event == "BANKFRAME_OPENED" then
			bankOpen = true
			bagsChanged()
		elseif event == "BANKFRAME_CLOSED" then
			bankOpen = false
		elseif event == "MAIL_SHOW" then
			mailOpen = true
		elseif event == "MAIL_CLOSED" then
			mailOpen = false
		elseif event == "MAIL_INBOX_UPDATE" then
			readMail()
		elseif event == "AUCTION_HOUSE_SHOW" then
			auctionsOpen = true
			after(1.5, askAuctions)
		elseif event == "AUCTION_HOUSE_CLOSED" then
			auctionsOpen = false
		elseif event == "OWNED_AUCTIONS_UPDATED" then
			readAuctions()
		else
			bagsChanged()
		end
	end)
	-- A client lacks some of these.
	for _, event in ipairs({ "PLAYER_ENTERING_WORLD", "BAG_UPDATE", "BAG_UPDATE_DELAYED", "PLAYERBANKSLOTS_CHANGED",
		"PLAYERBANKBAGSLOTS_CHANGED", "BANKFRAME_OPENED", "BANKFRAME_CLOSED", "MAIL_SHOW", "MAIL_CLOSED",
		"MAIL_INBOX_UPDATE", "AUCTION_HOUSE_SHOW", "AUCTION_HOUSE_CLOSED", "OWNED_AUCTIONS_UPDATED" }) do
		pcall(frame.RegisterEvent, frame, event)
	end
end
