-- Buying and selling at the auctioneer, from the Item tab of the Touchstone
-- window: the views "Buy" and "Sell" of an item, which Window.lua shows while
-- the auction house is open and the window shows the auctioneer's house.
--
-- Both views list the item's auctions as Live.lua read them: the price steps
-- of a commodity, or the single auctions of an item, cheapest first.
--
-- The game takes a purchase and a posting only from a click, so nothing is
-- bought or posted without one. What follows a click is done here:
--
--   A commodity is bought by quantity. The auction house first states what
--   that many cost at that moment (a quote). If that is no more than the
--   button said, the purchase is confirmed at once. If it is more, because
--   cheaper ones were sold since the list was read, nothing is bought until
--   the player confirms the new price.
--
--   An item is bought one auction at a time, the cheapest unless another is
--   picked in the list.
--
--   A purchase that fails because someone else was faster makes the auctions
--   be read again and lines up the next: the same quantity of the commodity,
--   or the item's cheapest auction left. The button then states that price,
--   and if it is higher than what was tried, the button reads "Confirm" and
--   rests for a moment, so that a second click made in haste buys nothing.
--
--   An item is posted for a buyout price, a commodity for a price each. The
--   price offered is just under the cheapest auction of another seller, or
--   the player's own price where that is the cheapest; without auctions, what
--   the price data says. For an item with variants ("of the Monkey") only
--   auctions with the same name count. The price follows the auctions as
--   they are read again, until the player writes one.
--
-- Saved variables:
--   db.sellDuration = 1, 2 or 3: how long a posted auction lasts
local _, ns = ...

local ui = ns.ui
local WHITE, GRAY, GREEN, AMBER = ui.WHITE, ui.GRAY, ui.GREEN, ui.AMBER
local RED = { 1, 0.35, 0.29 }

local ANSWER_WAIT = 6        -- seconds to wait for the auction house to answer
local QUOTE_WAIT = 30        -- seconds a price to confirm is kept at most
local RAISE_LOCK = 1         -- seconds the button rests after the price it states went up
local SETTLE = 0.3           -- seconds without a change to the bags before the views are drawn again
local TICK = 0.25
local LIST_WIDTH = 300
local LINE = 18
local NOTE_WIDTH, PRICE_WIDTH = 64, 96

local db
local purchase               -- the purchase under way: { itemId, kind, state, quantity, shown, total, id, link, since }
local posting                -- the posting under way: { itemId, kind, state, location, duration, quantity, price, since }
local lost                   -- a failed purchase until the auctions are read again: { itemId, kind, id, quantity, was, serial, reason }
local notices = {}           -- [itemId] = { text, colour }: what the views say last happened
local raised = {}            -- [itemId] = when the price of the purchase lined up went up
local buying = {}            -- what the Buy view is set to: { itemId, quantity, pick }
local selling = {}           -- what the Sell view is set to: { itemId, variant, quantity, preset, price, edited }
local unlockAt               -- when a button that rests works again

local function ah()
	return type(C_AuctionHouse) == "table" and C_AuctionHouse or nil
end

-- Calls a function of the auction house. Returns whether it ran, and what it returned.
local function call(name, ...)
	local api = ah()
	local fn = api and api[name]
	if not fn then return false, "this game has no " .. name end
	return pcall(fn, ...)
end

-- Calls a function that buys or posts, and notes it for /touchstone live.
local function send(name, ...)
	local ok, result = call(name, ...)
	local parts = {}
	for i = 1, select("#", ...) do
		local value = select(i, ...)
		parts[i] = type(value) == "table" and "item" or tostring(value)
	end
	ns.live.note("%s(%s): %s", name, table.concat(parts, ", "), ok and "sent" or "failed, " .. tostring(result))
	return ok, result
end

-- The smallest difference between two prices: a copper, or a silver where the
-- auction house takes no copper.
local function step()
	local ok, copper = call("SupportsCopperValues")
	return ok and copper == false and 100 or 1
end

local function toStep(copper)
	local unit = step()
	return math.max(math.floor(copper / unit + 0.5) * unit, unit)
end

local function money(copper)
	return ns.formatMoney(copper)
end

local function redraw()
	if ns.window then ns.window.refresh() end
end

local function notify(itemId, text, color)
	notices[itemId] = text and { text, color or WHITE } or nil
end

local function after(seconds, fn)
	if C_Timer and C_Timer.After then
		C_Timer.After(seconds, fn)
	else
		fn()
	end
end

local function errorText(code)
	local util = AuctionHouseUtil
	local text = code ~= nil and type(util) == "table" and util.GetErrorText and util.GetErrorText(code)
	return type(text) == "string" and text ~= "" and text or nil
end

local function nameIn(link)
	return type(link) == "string" and link:match("%[(.-)%]") or nil
end

--------------------------------------------------------------------------
-- The watch: gives up on an answer that does not come

local watcher = CreateFrame("Frame")
local sinceTick = 0
local finishPurchase

local function onTick(_, seconds)
	sinceTick = sinceTick + (seconds or 0)
	if sinceTick < TICK then return end
	sinceTick = 0
	local now = GetTime()
	local p = purchase
	if p and p.state == "confirm" then
		local ok, left = call("GetQuoteDurationRemaining")
		if now - p.since > QUOTE_WAIT or (now - p.since > 1 and ok and (tonumber(left) or 1) <= 0) then
			send("CancelCommoditiesPurchase")
			finishPurchase("The price offered ran out. Nothing was bought.")
		end
	elseif p and now - p.since > ANSWER_WAIT then
		if p.kind == "commodity" then send("CancelCommoditiesPurchase") end
		finishPurchase("The auction house did not answer. Look in your mailbox before you buy again.", AMBER)
	end
	local s = posting
	if s and s.state == "posting" and now - s.since > ANSWER_WAIT then
		posting = nil
		notify(s.itemId, "The auction house did not answer. Look at your auctions before you post again.", AMBER)
		ns.live.request(s.itemId, true)
		redraw()
	end
	if unlockAt and now >= unlockAt then
		unlockAt = nil
		redraw()
	end
	if not purchase and not posting and not unlockAt then watcher:SetScript("OnUpdate", nil) end
end

local function watch()
	sinceTick = 0
	watcher:SetScript("OnUpdate", onTick)
end

--------------------------------------------------------------------------
-- Buying

-- What a quantity of a commodity costs, bought cheapest first: the units
-- there are of it, at most the quantity, and their price.
local function quote(rows, quantity)
	local left, units, total = quantity, 0, 0
	for _, row in ipairs(rows) do
		if left <= 0 then break end
		local n = math.min(row.quantity, left)
		units, total, left = units + n, total + n * row.price, left - n
	end
	return units, total
end

local function findAuction(rows, id)
	for _, row in ipairs(rows) do
		if row.id == id then return row end
	end
end

-- The auction picked in the list, else the cheapest that is not the player's own.
local function pickedAuction(rows, pick)
	local first
	for _, row in ipairs(rows) do
		if not row.own then
			first = first or row
			if row.id == pick then return row end
		end
	end
	return first
end

-- Why there are no auctions to show yet.
local function unread(itemId)
	return ns.live.status(itemId) == "reading" and "Reading the auctions."
		or "The auctions were not read. Read them with the button at the top."
end

-- What a click on the button of the Buy view buys now:
-- { kind, quantity, total, id, link }, or nil and why not.
local function offer(itemId)
	local kind, rows = ns.live.auctions(itemId)
	if not rows then return nil, unread(itemId) end
	if not kind or #rows == 0 then return nil, "None for sale now." end
	local wanted = buying.itemId == itemId and buying or {}
	if kind == "commodity" then
		local units, total = quote(rows, wanted.quantity or 1)
		if units == 0 then return nil, "None for sale but your own." end
		return { kind = kind, quantity = units, total = total }
	end
	local row = pickedAuction(rows, wanted.pick)
	if not row then return nil, "None for sale but your own." end
	return { kind = kind, quantity = row.quantity, total = row.price, id = row.id, link = row.link }
end

finishPurchase = function(text, color)
	local p = purchase
	if not p then return end
	purchase = nil
	notify(p.itemId, text, color)
	ns.live.request(p.itemId, true)
	redraw()
end

local function busy(itemId)
	if ns.live.ready() then return false end
	notify(itemId, "The auction house is busy. Try again in a moment.", AMBER)
	redraw()
	return true
end

-- Confirms the price that the auction house quoted for a commodity.
local function confirmPurchase()
	local p = purchase
	if not p or p.kind ~= "commodity" then return end
	p.state, p.since = "buying", GetTime()
	notify(p.itemId, nil)
	local ok, problem = send("ConfirmCommoditiesPurchase", p.itemId, p.quantity)
	if not ok then
		finishPurchase("The purchase could not be confirmed: " .. tostring(problem), RED)
		return
	end
	watch()
	redraw()
end

-- The click on the button of the Buy view.
local function buy(itemId)
	local p = purchase
	if p then
		if p.itemId == itemId and p.state == "confirm" then confirmPurchase() end
		return
	end
	if posting then return end
	local deal = offer(itemId)
	if not deal or deal.total > GetMoney() then return end
	if raised[itemId] and GetTime() - raised[itemId] < RAISE_LOCK then return end
	if busy(itemId) then return end
	raised[itemId] = nil
	notify(itemId, nil)
	purchase = { itemId = itemId, kind = deal.kind, quantity = deal.quantity, shown = deal.total, since = GetTime() }
	local ok, problem
	if deal.kind == "commodity" then
		purchase.state = "quote"
		ok, problem = send("StartCommoditiesPurchase", itemId, deal.quantity, math.ceil(deal.total / deal.quantity))
	else
		purchase.state, purchase.id, purchase.link = "buying", deal.id, deal.link
		ok, problem = send("PlaceBid", deal.id, deal.total)
	end
	if not ok then
		purchase = nil
		notify(itemId, "The purchase could not be started: " .. tostring(problem), RED)
	end
	watch()
	redraw()
end

-- Gives up a purchase that is not confirmed yet. quiet: the views are being
-- drawn or hidden, and are not drawn again for this.
local function cancelPurchase(quiet)
	local p = purchase
	if not p or p.state == "buying" then return end
	send("CancelCommoditiesPurchase")
	purchase = nil
	notify(p.itemId, "Nothing was bought.")
	if quiet ~= true then redraw() end
end

-- The auction house states what the quantity costs now.
local function onQuote(_, total)
	local p = purchase
	if not p or p.kind ~= "commodity" or p.state ~= "quote" then return end
	p.total = tonumber(total) or p.shown
	ns.live.note("price for %d of item %d: %s, the button said %s", p.quantity, p.itemId, tostring(total), tostring(p.shown))
	if p.total <= p.shown then
		confirmPurchase()
		return
	end
	p.state, p.since = "confirm", GetTime()
	notify(p.itemId, format("The price went up since the list was read: %d now cost %s, %s more. Confirm to buy them at that price.",
		p.quantity, money(p.total), money(p.total - p.shown)), AMBER)
	watch()
	redraw()
end

local function onBought(auctionId)
	local p = purchase
	if not p or p.state ~= "buying" then return end
	if p.kind == "item" and auctionId and p.id ~= auctionId then return end
	local what = p.kind == "commodity" and tostring(p.quantity) or (nameIn(p.link) or "it")
	ns.live.note("bought: item %d", p.itemId)
	finishPurchase(format("Bought %s for %s. The mailbox has it.", what, money(p.total or p.shown)), GREEN)
end

-- The purchase did not go through. Whether someone else was faster shows
-- when the auctions are read again (onLive).
local function onLost(reason)
	local p = purchase
	if not p then return end
	purchase = nil
	ns.live.note("purchase of item %d failed: %s", p.itemId, tostring(reason or "no reason given"))
	if p.kind == "commodity" then send("CancelCommoditiesPurchase") end
	lost = { itemId = p.itemId, kind = p.kind, id = p.id, quantity = p.quantity, was = p.total or p.shown,
		serial = ns.live.serial(p.itemId), reason = reason }
	notify(p.itemId, "That did not go through. Reading the auctions again.", AMBER)
	ns.live.request(p.itemId, true)
	redraw()
end

-- Lines up the next purchase after one that failed, from auctions read anew.
local function lineUp(l)
	local itemId = l.itemId
	local kind, rows = ns.live.auctions(itemId)
	rows = rows or {}
	if l.kind == "item" and findAuction(rows, l.id) then
		-- The auction is still there: it was not sold, the purchase was refused.
		notify(itemId, l.reason or "The auction house refused the purchase.", RED)
		return
	end
	local shown = buying.itemId == itemId
	local units, total
	if kind == "commodity" then
		units, total = quote(rows, l.quantity)
		if shown and units > 0 then buying.quantity = units end
	elseif kind == "item" then
		local row = pickedAuction(rows)
		if row then units, total = row.quantity, row.price end
		if shown then buying.pick = row and row.id or nil end
	end
	local faster = l.kind == "item" and "That auction was sold before your purchase arrived."
		or "Others bought before your purchase arrived."
	if not units or units == 0 then
		notify(itemId, faster .. " There is none left for sale.", AMBER)
		return
	end
	local dearer = total / units > l.was / l.quantity
	local text
	if l.kind == "item" then
		text = "The next one costs " .. money(total)
	elseif units < l.quantity then
		text = format("Only %d are left, for %s", units, money(total))
	else
		text = format("%d now cost %s", units, money(total))
	end
	if dearer and units == l.quantity then text = text .. ", " .. money(total - l.was) .. " more" end
	notify(itemId, faster .. " " .. text .. ".", dearer and AMBER or WHITE)
	if dearer then
		raised[itemId] = GetTime()
		unlockAt = GetTime() + RAISE_LOCK
		watch()
	end
end

--------------------------------------------------------------------------
-- Selling

-- What the player has of an item in the bags, one lot per name (the variants
-- of an item differ in it): { name, link, bag, slot, count }.
local function holdings(itemId)
	local lots, byName = {}, {}
	for _, slot in ipairs(ns.stock.bagSlots()) do
		if slot.item == itemId then
			local name = nameIn(slot.link) or ""
			local lot = byName[name]
			if not lot then
				lot = { name = name ~= "" and name or nil, link = slot.link, bag = slot.bag, slot = slot.slot, count = 0 }
				byName[name] = lot
				lots[#lots + 1] = lot
			end
			lot.count = lot.count + slot.count
		end
	end
	table.sort(lots, function(a, b) return (a.name or "") < (b.name or "") end)
	return lots
end

local function held(itemId)
	local total = 0
	for _, lot in ipairs(holdings(itemId)) do
		total = total + lot.count
	end
	return total
end

-- The items in the bags that are not bound: their ids by name, and
-- { [itemId] = count }.
local function bagItems()
	local counts, ids = {}, {}
	for _, slot in ipairs(ns.stock.bagSlots()) do
		if not counts[slot.item] then ids[#ids + 1] = slot.item end
		counts[slot.item] = (counts[slot.item] or 0) + slot.count
	end
	local names = {}
	for _, itemId in ipairs(ids) do
		names[itemId] = ui.itemInfo(itemId) or ""
	end
	table.sort(ids, function(a, b)
		if names[a] ~= names[b] then return names[a] < names[b] end
		return a < b
	end)
	return ids, counts
end

local function locationOf(lot)
	if type(ItemLocation) ~= "table" or not ItemLocation.CreateFromBagAndSlot then return nil end
	local ok, location = pcall(ItemLocation.CreateFromBagAndSlot, ItemLocation, lot.bag, lot.slot)
	return ok and location or nil
end

-- The price to ask for a lot: just under the cheapest auction of another
-- seller, or the player's own price if that is the cheapest (second value
-- true). Nil without an auction to go by.
local function undercut(itemId, lot)
	local kind, rows = ns.live.auctions(itemId)
	if not kind then return nil end
	local unit = step()
	for _, row in ipairs(rows) do
		if kind == "commodity" then
			if row.own > 0 then return row.price, true end
			if row.quantity > 0 then return math.max(row.price - unit, unit), false end
		elseif not lot.name or not row.link or nameIn(row.link) == lot.name then
			if row.own then return row.price, true end
			return math.max(row.price - unit, unit), false
		end
	end
	return nil
end

-- The prices on offer for a lot: { label, price, help } each.
local function presets(itemId, lot, house)
	local list = {}
	local price, mine = undercut(itemId, lot)
	if price then
		list[#list + 1] = { label = mine and "Yours" or "Undercut", price = price,
			help = mine and "Your own auction is the cheapest: the same price."
				or "Just under the cheapest auction of another seller." }
	end
	local stats = ns.prices.stats(itemId, house) or {}
	if stats["low.median"] then
		list[#list + 1] = { label = "Usual", price = toStep(stats["low.median"]),
			help = "The usual lowest listing: on half of the days the cheapest auction cost less." }
	end
	if stats["market.salePrice"] then
		list[#list + 1] = { label = "Sells for", price = toStep(stats["market.salePrice"]),
			help = "The price at which half of the units sold in the last 7 days." }
	end
	return list
end

-- What a click on the button of the Sell view posts now: { kind, lot, lots,
-- location, max, quantity, price, total, deposit, duration, presets, preset
-- (the one of them that the price is) }, or nil and why not. The price is the
-- one written, else that of the preset chosen, else that of the first.
local function plan(itemId, house)
	local lots = holdings(itemId)
	if #lots == 0 then return nil, "You have none of it in your bags that can be sold." end
	local wanted = selling.itemId == itemId and selling or {}
	local lot = lots[math.min(math.max(wanted.variant or 1, 1), #lots)]
	local location = locationOf(lot)
	if not location then return nil, "This game does not let the addon post an item." end
	local known, valid = call("IsSellItemValid", location, false)
	if known and valid == false then return nil, "The auction house does not take this item." end

	local status = Enum and Enum.ItemCommodityStatus or {}
	local answered, how = call("GetItemCommodityStatus", location)
	local kind = answered and how == (status.Commodity or 2) and "commodity"
		or answered and how == (status.Item or 1) and "item" or (ns.live.auctions(itemId))
	if not kind then return nil, "The game has not told yet how this item is sold. Try again in a moment." end

	local p = { kind = kind, lot = lot, lots = lots, location = location, max = 1, duration = db.sellDuration }
	if kind == "commodity" then
		local counted, count = call("GetAvailablePostCount", location)
		p.max = counted and (tonumber(count) or 0) > 0 and count or lot.count
	end
	p.quantity = math.min(math.max(wanted.quantity or p.max, 1), p.max)
	p.presets = presets(itemId, lot, house)
	if wanted.edited then
		p.price = wanted.price
		for _, preset in ipairs(p.presets) do
			if preset.price == p.price then p.preset = p.preset or preset end
		end
	else
		p.preset = p.presets[1]
		for _, preset in ipairs(p.presets) do
			if preset.label == wanted.preset then p.preset = preset end
		end
		p.price = p.preset and p.preset.price or nil
	end
	p.total = p.price and p.price * p.quantity or nil
	local ok, deposit
	if kind == "commodity" then
		ok, deposit = call("CalculateCommodityDeposit", itemId, p.duration, p.quantity)
	else
		ok, deposit = call("CalculateItemDeposit", location, p.duration, p.quantity)
	end
	p.deposit = ok and tonumber(deposit) or nil
	return p
end

-- The click on the button of the Sell view.
local function post(itemId, house)
	local s = posting
	if s then
		if s.itemId ~= itemId or s.state ~= "confirm" then return end
		s.state, s.since = "posting", GetTime()
		notify(itemId, nil)
		if s.kind == "commodity" then
			send("ConfirmPostCommodity", s.location, s.duration, s.quantity, s.price)
		else
			send("ConfirmPostItem", s.location, s.duration, s.quantity, nil, s.price)
		end
		watch()
		redraw()
		return
	end
	if purchase then return end
	local p = plan(itemId, house)
	if not p or not p.price or p.price <= 0 then return end
	if p.deposit and p.deposit > GetMoney() then return end
	if busy(itemId) then return end
	notify(itemId, nil)
	posting = { itemId = itemId, kind = p.kind, state = "posting", location = p.location, duration = p.duration,
		quantity = p.quantity, price = p.price, since = GetTime() }
	local ok, needsConfirmation
	if p.kind == "commodity" then
		ok, needsConfirmation = send("PostCommodity", p.location, p.duration, p.quantity, p.price)
	else
		ok, needsConfirmation = send("PostItem", p.location, p.duration, p.quantity, nil, p.price)
	end
	if not ok then
		posting = nil
		notify(itemId, "The posting could not be started: " .. tostring(needsConfirmation), RED)
	elseif needsConfirmation then
		posting.state = "confirm"
		notify(itemId, "The auction house asks you to confirm this posting.", AMBER)
		-- The auction house window asks too, about a posting of its own that
		-- it does not have: its question would confirm nothing.
		after(0.1, function()
			if StaticPopup_Hide then StaticPopup_Hide("AUCTION_HOUSE_POST_WARNING") end
		end)
	end
	watch()
	redraw()
end

local function onPosted()
	local s = posting
	if not s then return end
	posting = nil
	ns.live.note("posted: item %d", s.itemId)
	if selling.itemId == s.itemId then selling.quantity = nil end
	notify(s.itemId, s.kind == "commodity" and format("Posted %d for %s each.", s.quantity, money(s.price))
		or format("Posted for %s.", money(s.price)), GREEN)
	ns.live.request(s.itemId, true)
	redraw()
end

local function onPostFailed(reason)
	local s = posting
	if not s then return end
	posting = nil
	ns.live.note("posting of item %d failed: %s", s.itemId, tostring(reason or "no reason given"))
	notify(s.itemId, reason or "The auction house refused the posting.", RED)
	redraw()
end

--------------------------------------------------------------------------
-- What the auction house and Live.lua tell

-- A reading of the item's auctions arrived or was given up, or with nil the
-- auction house was opened or closed.
local function onLive(itemId)
	if itemId == nil then
		purchase, posting, lost, unlockAt = nil, nil, nil, nil
		notices, raised = {}, {}
		return
	end
	local l = lost
	if not l or l.itemId ~= itemId then return end
	if ns.live.serial(itemId) ~= l.serial then
		lost = nil
		lineUp(l)
	elseif ns.live.status(itemId) ~= "reading" then
		lost = nil
		notify(itemId, "That did not go through, and the auctions could not be read again. Read them with the button at the top.", AMBER)
	end
end

local function onEvent(_, event, first, second)
	if event == "COMMODITY_PRICE_UPDATED" then
		onQuote(first, second)
	elseif event == "COMMODITY_PURCHASE_SUCCEEDED" then
		if purchase and purchase.kind == "commodity" then onBought() end
	elseif event == "AUCTION_HOUSE_PURCHASE_COMPLETED" then
		if purchase and purchase.kind == "item" then onBought(first) end
	elseif event == "COMMODITY_PURCHASE_FAILED" or event == "COMMODITY_PRICE_UNAVAILABLE" then
		if purchase and purchase.kind == "commodity" then onLost() end
	elseif event == "COMMODITY_PRICE_UNAVAILABLE_SELF_FOUND" then
		if purchase and purchase.kind == "commodity" then
			send("CancelCommoditiesPurchase")
			finishPurchase(ERR_PLAYER_IS_SELF_FOUND_CANNOT_USE_AUCTION_HOUSE or "This character cannot use the auction house.", RED)
		end
	elseif event == "AUCTION_HOUSE_SHOW_ERROR" then
		if purchase and purchase.state == "buying" then
			onLost(errorText(first))
		elseif posting then
			onPostFailed(errorText(first))
		end
	elseif event == "AUCTION_HOUSE_AUCTION_CREATED" then
		onPosted()
	elseif event == "AUCTION_HOUSE_POST_ERROR" then
		onPostFailed()
	end
end

--------------------------------------------------------------------------
-- The list of auctions

local function setColor(fontString, color)
	fontString:SetTextColor(color[1], color[2], color[3])
end

-- A list of an item's auctions. onPick(row, units) is called at a click on a
-- row, with the units for sale up to and including a price step.
local function createList(parent, width, onPick)
	local list = CreateFrame("Frame", nil, parent)
	list:SetSize(width, 10)
	list.rows, list.first, list.data = {}, 1, {}
	local inner = width - 8           -- beside the mark of the position

	list.heads = { ui.text(list, "GameFontDisableSmall"), ui.text(list, "GameFontDisableSmall", "RIGHT") }
	list.heads[1]:SetPoint("TOPLEFT", 2, -2)
	list.heads[2]:SetPoint("TOPRIGHT", list, "TOPLEFT", inner - NOTE_WIDTH, -2)
	list.rule = list:CreateTexture(nil, "ARTWORK")
	list.rule:SetColorTexture(0.3, 0.25, 0.18, 0.8)
	list.rule:SetPoint("TOPLEFT", 0, -LINE - 1)
	list.rule:SetSize(inner, 1)
	list.track = list:CreateTexture(nil, "BACKGROUND")
	list.track:SetColorTexture(1, 1, 1, 0.06)
	list.track:SetWidth(3)
	list.thumb = list:CreateTexture(nil, "ARTWORK")
	list.thumb:SetColorTexture(1, 0.82, 0, 0.5)
	list.thumb:SetWidth(3)
	list.empty = ui.text(list, "GameFontDisableSmall")
	list.empty:SetPoint("TOPLEFT", 2, -LINE - 8)
	list.empty:SetWidth(inner - 4)
	if list.empty.SetWordWrap then list.empty:SetWordWrap(true) end

	local function createRow()
		local row = CreateFrame("Button", nil, list)
		row:SetSize(inner, LINE)
		row.marked = ui.fill(row, "BACKGROUND", 1, 0.82, 0, 0.12)
		ui.fill(row, "HIGHLIGHT", 1, 1, 1, 0.07)
		row.left = ui.text(row, "GameFontHighlightSmall")
		row.left:SetPoint("LEFT", 2, 0)
		row.left:SetWidth(inner - NOTE_WIDTH - PRICE_WIDTH - 4)
		row.mid = ui.text(row, "GameFontHighlightSmall", "RIGHT")
		row.mid:SetPoint("RIGHT", -NOTE_WIDTH, 0)
		row.mid:SetWidth(PRICE_WIDTH)
		row.note = ui.text(row, "GameFontDisableSmall", "RIGHT")
		row.note:SetPoint("RIGHT", -2, 0)
		row.note:SetWidth(NOTE_WIDTH - 4)
		row:SetScript("OnClick", function(self)
			if onPick and self.entry then onPick(self.entry, self.units) end
		end)
		row:SetScript("OnEnter", function(self)
			local link = self.entry and self.entry.link
			if not link or not GameTooltip.SetHyperlink then return end
			GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
			GameTooltip:SetHyperlink(link)
			GameTooltip:Show()
		end)
		row:SetScript("OnLeave", GameTooltip_Hide)
		return row
	end

	local function draw()
		local data, kind = list.data, list.kind
		local count = #data
		local rows = math.max(math.floor((list.height - LINE - 4) / LINE), 1)
		list.first = math.max(math.min(list.first, count - rows + 1), 1)
		local last = math.min(list.first + rows - 1, count)
		list.heads[1]:SetText(kind == "item" and "Auction" or "Each")
		list.heads[2]:SetText(kind == "item" and "Buyout" or "For sale")
		-- The units for sale before each price step, for the steps that a
		-- quantity reaches.
		local before, sum = {}, 0
		for i = 1, last do
			before[i] = sum
			sum = sum + (data[i].quantity or 0)
		end
		local used = 0
		for i = list.first, last do
			local entry = data[i]
			used = used + 1
			local row = list.rows[used]
			if not row then
				row = createRow()
				list.rows[used] = row
			end
			row.entry, row.units = entry, before[i] + (entry.quantity or 0)
			local mine = entry.own == true or (kind == "commodity" and entry.quantity == 0)
			if kind == "item" then
				row.left:SetText(entry.link or "Auction")
				row.mid:SetText(money(entry.price))
				row.note:SetText(entry.own and "yours" or "")
				row.marked:SetShown(entry.id ~= nil and entry.id == list.pick)
			else
				row.left:SetText(money(entry.price))
				row.mid:SetText(entry.quantity + entry.own)
				row.note:SetText(entry.own > 0 and (entry.quantity > 0 and entry.own .. " yours" or "yours") or "")
				row.marked:SetShown(list.reach ~= nil and entry.quantity > 0 and before[i] < list.reach)
			end
			setColor(row.left, mine and GRAY or WHITE)
			setColor(row.mid, mine and GRAY or WHITE)
			row:ClearAllPoints()
			row:SetPoint("TOPLEFT", 0, -LINE - 3 - (used - 1) * LINE)
			row:Show()
		end
		for i = used + 1, #list.rows do
			list.rows[i]:Hide()
		end
		list.empty:SetShown(count == 0)
		list.empty:SetText(list.emptyText or "")
		local scrolls = count > rows
		list.track:SetShown(scrolls)
		list.thumb:SetShown(scrolls)
		if scrolls then
			local room = rows * LINE
			list.track:ClearAllPoints()
			list.track:SetPoint("TOPRIGHT", 0, -LINE - 3)
			list.track:SetHeight(room)
			list.thumb:ClearAllPoints()
			list.thumb:SetPoint("TOPRIGHT", 0, -LINE - 3 - room * (list.first - 1) / count)
			list.thumb:SetHeight(math.max(room * rows / count, 8))
		end
	end

	if list.EnableMouseWheel then
		list:EnableMouseWheel(true)
		list:SetScript("OnMouseWheel", function(_, delta)
			list.first = list.first - delta * 3
			draw()
		end)
	end

	-- options: height, emptyText, pick (the id of the auction marked) or reach
	-- (the quantity whose price steps are marked), key (the list starts at its
	-- top when this changes).
	list.set = function(kind, rows, options)
		if options.key ~= list.key then list.first = 1 end
		list.key, list.kind, list.data = options.key, kind, rows or {}
		list.height, list.emptyText, list.pick, list.reach = options.height, options.emptyText, options.pick, options.reach
		list:SetHeight(options.height)
		draw()
	end
	return list
end

--------------------------------------------------------------------------
-- The parts that both views have

-- How a price each stands against the usual lowest listing: the text, and
-- -1 below it, 1 above, 0 at it. Nil without statistics.
local function againstUsual(each, itemId, house)
	local stats = ns.prices.stats(itemId, house)
	local usual = stats and stats["low.median"]
	if not usual or usual <= 0 then return nil end
	local change = each / usual - 1
	local percent = math.floor(math.abs(change) * 100 + 0.5)
	if percent == 0 then return "At the usual lowest price", 0 end
	return format("%d%% %s the usual lowest", percent, change < 0 and "below" or "above"), change < 0 and -1 or 1
end

local function createBox(parent, width, numeric)
	local box = CreateFrame("EditBox", nil, parent, "InputBoxTemplate")
	box:SetSize(width, 20)
	box:SetAutoFocus(false)
	if numeric and box.SetNumeric then box:SetNumeric(true) end
	box:SetScript("OnEnterPressed", function(self) self:ClearFocus() end)
	box:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
	return box
end

-- Writes into a box that the player is not typing in.
local function fillBox(box, value)
	if box.HasFocus and box:HasFocus() then return end
	if (box:GetText() or "") ~= value then box:SetText(value) end
end

local function wrapped(parent, font, width)
	local t = ui.text(parent, font)
	t:SetWidth(width)
	if t.SetWordWrap then t:SetWordWrap(true) end
	if t.SetJustifyV then t:SetJustifyV("TOP") end
	return t
end

local function showNotice(fontString, itemId)
	local notice = notices[itemId]
	fontString:SetText(notice and notice[1] or "")
	if notice then setColor(fontString, notice[2]) end
end

local function createSide(card, width)
	local side = CreateFrame("Frame", nil, card)
	side:SetPoint("TOPLEFT", LIST_WIDTH + 14, 0)
	side:SetSize(width - LIST_WIDTH - 14, 10)
	return side, width - LIST_WIDTH - 14
end

--------------------------------------------------------------------------
-- The Buy view

local function createBuy(parent, width)
	local card = CreateFrame("Frame", nil, parent)
	card:SetSize(width, 10)
	local side, room = createSide(card, width)

	card.list = createList(card, LIST_WIDTH, function(row, units)
		local itemId = card.itemId
		if card.kind == "commodity" then
			if units < 1 then return end
			buying.quantity = units
			card.quantity:ClearFocus()
		elseif not row.own then
			buying.pick = row.id
		end
		raised[itemId] = nil
		redraw()
	end)
	card.list:SetPoint("TOPLEFT")

	card.quantityLabel = ui.text(side, "GameFontNormalSmall")
	card.quantityLabel:SetPoint("TOPLEFT", 0, -5)
	card.quantityLabel:SetText("Quantity")
	card.quantity = createBox(side, 64, true)
	card.quantity:SetPoint("TOPLEFT", 76, 0)
	card.quantity:SetScript("OnTextChanged", function(self, byPlayer)
		if not byPlayer then return end
		buying.quantity = math.max(math.floor(tonumber(self:GetText()) or 1), 1)
		raised[card.itemId] = nil
		redraw()
	end)
	card.name = ui.text(side, "GameFontHighlightSmall")
	card.name:SetPoint("TOPLEFT", 0, -5)
	card.name:SetWidth(room)
	card.cost = ui.text(side, "GameFontHighlight")
	card.cost:SetPoint("TOPLEFT", 0, -30)
	card.each = ui.text(side, "GameFontDisableSmall")
	card.each:SetPoint("TOPLEFT", 0, -48)
	card.verdict = ui.text(side, "GameFontHighlightSmall")
	card.verdict:SetPoint("TOPLEFT", 0, -64)
	card.verdict:SetWidth(room)
	card.button = ns.createButton(side, "Buy", room)
	card.button:SetPoint("TOPLEFT", 0, -86)
	card.button:SetScript("OnClick", function() buy(card.itemId) end)
	card.cancel = ns.createButton(side, "Cancel", 64)
	card.cancel:SetPoint("TOPRIGHT", side, "TOPLEFT", room, -86)
	card.cancel:SetScript("OnClick", function() cancelPurchase() end)
	card.notice = wrapped(side, "GameFontHighlightSmall", room)
	card.notice:SetPoint("TOPLEFT", 0, -118)
	card:SetScript("OnHide", function()
		-- A price to confirm is not kept for a view that is not looked at.
		if purchase and purchase.state == "confirm" then cancelPurchase(true) end
	end)

	-- The auctions of an item and what buying costs, with the statistics of a
	-- house, in a room of a height.
	card.set = function(itemId, house, height)
		if buying.itemId ~= itemId then buying = { itemId = itemId, quantity = 1 } end
		if purchase and purchase.state == "confirm" and purchase.itemId ~= itemId then cancelPurchase(true) end
		card.itemId = itemId
		card:SetHeight(height)
		side:SetHeight(height)
		local kind, rows = ns.live.auctions(itemId)
		card.kind = kind
		local deal, reason = offer(itemId)
		local p = purchase and purchase.itemId == itemId and purchase or nil
		local commodity = kind == "commodity"
		card.list.set(kind, rows, { height = height, key = itemId, emptyText = reason,
			pick = deal and deal.id, reach = commodity and deal and deal.quantity or nil })

		card.quantityLabel:SetShown(commodity)
		card.quantity:SetShown(commodity)
		if commodity then fillBox(card.quantity, tostring(buying.quantity or 1)) end
		card.name:SetShown(not commodity and deal ~= nil)
		card.name:SetText(deal and (deal.link or ui.itemInfo(itemId)) or "")

		local label, enabled, verdict, verdictColor = "Buy", false, "", GRAY
		if deal then
			local each = deal.total / deal.quantity
			card.cost:SetText(commodity and format("%d cost %s", deal.quantity, money(deal.total)) or "Buyout " .. money(deal.total))
			card.each:SetText(commodity and deal.quantity > 1 and money(math.ceil(each)) .. " each" or "")
			local text, where = againstUsual(each, itemId, house)
			verdict, verdictColor = text or "", where == -1 and GREEN or where == 1 and AMBER or GRAY
			if commodity and deal.quantity < (buying.quantity or 1) then
				verdict, verdictColor = format("Only %d are for sale.", deal.quantity), AMBER
			end
			local resting = raised[itemId] and GetTime() - raised[itemId] < RAISE_LOCK
			label = (raised[itemId] and "Confirm " or commodity and format("Buy %d for ", deal.quantity) or "Buy for ") .. money(deal.total)
			enabled = not purchase and not posting and not resting
			if deal.total > GetMoney() then
				enabled, verdict, verdictColor = false, "You have " .. money(GetMoney()) .. ".", RED
			end
		else
			card.cost:SetText("")
			card.each:SetText("")
		end
		if p and p.state == "confirm" then
			label, enabled = "Confirm " .. money(p.total), true
		elseif p then
			label, enabled = p.state == "quote" and "Asking the price" or "Buying", false
		end
		card.verdict:SetText(verdict)
		setColor(card.verdict, verdictColor)
		local confirming = p ~= nil and p.state == "confirm"
		card.cancel:SetShown(confirming)
		card.button:SetWidth(confirming and room - 68 or room)
		card.button:SetText(label)
		card.button:SetEnabled(enabled)
		showNotice(card.notice, itemId)
	end
	return card
end

--------------------------------------------------------------------------
-- The Sell view

local function durationLabels()
	return { AUCTION_DURATION_ONE or "Short", AUCTION_DURATION_TWO or "Medium", AUCTION_DURATION_THREE or "Long" }
end

local function createSell(parent, width)
	local card = CreateFrame("Frame", nil, parent)
	card:SetSize(width, 10)
	local side, room = createSide(card, width)

	-- A click on an auction asks its price, less the smallest difference.
	card.list = createList(card, LIST_WIDTH, function(row)
		local mine = row.own == true or (card.kind == "commodity" and row.own > 0)
		selling.price, selling.edited = mine and row.price or math.max(row.price - step(), step()), true
		card.price:ClearFocus()
		redraw()
	end)
	card.list:SetPoint("TOPLEFT")

	card.have = ui.text(side, "GameFontHighlightSmall")
	card.have:SetPoint("TOPLEFT", 0, -5)
	card.have:SetWidth(room - 44)
	local function turn(by)
		selling.variant = ((selling.variant or 1) - 1 + by) % math.max(card.lots or 1, 1) + 1
		selling.quantity, selling.preset, selling.price, selling.edited = nil, nil, nil, false
		redraw()
	end
	card.next = ui.flatButton(side, ">", 20, 18, function() turn(1) end)
	card.next:SetPoint("TOPRIGHT", side, "TOPLEFT", room, -2)
	card.prev = ui.flatButton(side, "<", 20, 18, function() turn(-1) end)
	card.prev:SetPoint("RIGHT", card.next, "LEFT", -2, 0)
	card.reason = wrapped(side, "GameFontDisableSmall", room)
	card.reason:SetPoint("TOPLEFT", 0, -5)

	-- Everything below is hidden while there is nothing to post.
	local form = CreateFrame("Frame", nil, side)
	form:SetAllPoints()
	card.form = form
	card.quantityLabel = ui.text(form, "GameFontNormalSmall")
	card.quantityLabel:SetPoint("TOPLEFT", 0, -31)
	card.quantityLabel:SetText("Quantity")
	card.quantity = createBox(form, 64, true)
	card.quantity:SetPoint("TOPLEFT", 76, -26)
	card.quantity:SetScript("OnTextChanged", function(self, byPlayer)
		if not byPlayer then return end
		selling.quantity = math.max(math.floor(tonumber(self:GetText()) or 1), 1)
		redraw()
	end)
	card.all = ui.flatButton(form, "All", 36, 20, function()
		selling.quantity = nil
		card.quantity:ClearFocus()
		redraw()
	end)
	card.all:SetPoint("LEFT", card.quantity, "RIGHT", 6, 0)
	card.priceLabel = ui.text(form, "GameFontNormalSmall")
	card.priceLabel:SetPoint("TOPLEFT", 0, -57)
	card.price = createBox(form, 110)
	card.price:SetPoint("TOPLEFT", 76, -52)
	card.price:SetScript("OnTextChanged", function(self, byPlayer)
		if not byPlayer then return end
		local copper = ns.parseMoney(self:GetText())
		selling.price, selling.edited = copper and copper > 0 and toStep(copper) or nil, true
		redraw()
	end)

	card.presets = {}
	for i = 1, 3 do
		local button = ui.flatButton(form, "", 60, 18, function(self)
			selling.preset, selling.price, selling.edited = self.preset, nil, false
			card.price:ClearFocus()
			redraw()
		end)
		button:SetScript("OnEnter", function(self)
			GameTooltip:SetOwner(self, "ANCHOR_BOTTOM")
			GameTooltip:AddLine(money(self.price))
			GameTooltip:AddLine(self.help, 1, 1, 1, true)
			GameTooltip:Show()
		end)
		button:SetScript("OnLeave", GameTooltip_Hide)
		card.presets[i] = button
	end
	card.durations = {}
	local labels = durationLabels()
	local durationWidth = math.floor((room - 4) / 3)
	for i = 1, 3 do
		local button = ui.flatButton(form, labels[i], durationWidth, 18, function()
			db.sellDuration = i
			redraw()
		end)
		button:SetPoint("TOPLEFT", (i - 1) * (durationWidth + 2), -102)
		button:SetScript("OnEnter", function(self)
			GameTooltip:SetOwner(self, "ANCHOR_BOTTOM")
			GameTooltip:AddLine("How long the auction lasts")
			GameTooltip:Show()
		end)
		button:SetScript("OnLeave", GameTooltip_Hide)
		card.durations[i] = button
	end
	card.sum = ui.text(form, "GameFontHighlightSmall")
	card.sum:SetPoint("TOPLEFT", 0, -128)
	card.verdict = ui.text(form, "GameFontHighlightSmall")
	card.verdict:SetPoint("TOPLEFT", 0, -144)
	card.verdict:SetWidth(room)
	card.button = ns.createButton(form, "Post", room)
	card.button:SetPoint("TOPLEFT", 0, -164)
	card.button:SetScript("OnClick", function() post(card.itemId, card.house) end)
	card.notice = wrapped(side, "GameFontHighlightSmall", room)

	-- What the player has of an item, the form to post it and the auctions it
	-- would stand among, with the statistics of a house, in a room of a height.
	card.set = function(itemId, house, height)
		if selling.itemId ~= itemId then selling = { itemId = itemId, variant = 1 } end
		card.itemId, card.house = itemId, house
		card:SetHeight(height)
		side:SetHeight(height)
		local kind, rows = ns.live.auctions(itemId)
		card.kind = kind
		card.list.set(kind, rows, { height = height, key = itemId,
			emptyText = not rows and unread(itemId) or "None for sale now: yours would be the only one." })

		local p, reason = plan(itemId, house)
		local s = posting and posting.itemId == itemId and posting or nil
		card.form:SetShown(p ~= nil)
		card.reason:SetShown(p == nil)
		card.reason:SetText(reason or "")
		card.have:SetShown(p ~= nil)
		card.lots = p and #p.lots or 0
		card.prev:SetShown(card.lots > 1)
		card.next:SetShown(card.lots > 1)
		card.notice:ClearAllPoints()
		card.notice:SetPoint("TOPLEFT", 0, p and -196 or -44)
		showNotice(card.notice, itemId)
		if not p then return end

		local commodity = p.kind == "commodity"
		if card.lots > 1 then
			card.have:SetText(format("%s (%d of %d)", p.lot.link or p.lot.name or "Item", selling.variant or 1, card.lots))
		else
			card.have:SetText(commodity and "In your bags: " .. p.max or (p.lot.link or "In your bags"))
		end
		card.quantityLabel:SetShown(commodity)
		card.quantity:SetShown(commodity)
		card.all:SetShown(commodity)
		if commodity then fillBox(card.quantity, tostring(p.quantity)) end
		card.priceLabel:SetText(commodity and "Price each" or "Buyout")
		fillBox(card.price, p.price and ns.plainMoney(p.price) or "")

		local x = 0
		for i, button in ipairs(card.presets) do
			local preset = p.presets[i]
			button:SetShown(preset ~= nil)
			if preset then
				button.preset, button.price, button.help = preset.label, preset.price, preset.help
				button.label:SetText(preset.label)
				button:SetWidth((tonumber((button.label:GetStringWidth())) or 40) + 14)
				button:ClearAllPoints()
				button:SetPoint("TOPLEFT", x, -78)
				button.setSelected(preset == p.preset)
				x = x + button:GetWidth() + 2
			end
		end
		for i, button in ipairs(card.durations) do
			button.setSelected(i == p.duration)
		end

		local sum = p.total and "Total " .. money(p.total) or ""
		if p.deposit and p.deposit > 0 then
			sum = sum .. (sum ~= "" and "    " or "") .. "Deposit " .. money(p.deposit)
		end
		card.sum:SetText(sum)
		local verdict, verdictColor = "", GRAY
		local vendor = ns.vendorPriceOf(itemId)
		if p.deposit and p.deposit > GetMoney() then
			verdict, verdictColor = "The deposit is more than you have.", RED
		elseif p.price and vendor and p.price < vendor then
			verdict, verdictColor = "A vendor pays more: " .. money(vendor) .. ".", RED
		elseif p.price then
			verdict = againstUsual(p.price, itemId, house) or ""
		end
		card.verdict:SetText(verdict)
		setColor(card.verdict, verdictColor)

		local label, enabled
		if s and s.state == "confirm" then
			label, enabled = "Confirm the posting", true
		elseif s then
			label, enabled = "Posting", false
		elseif not p.price then
			label, enabled = "Set a price", false
		else
			label = commodity and format("Post %d for %s", p.quantity, money(p.total)) or "Post for " .. money(p.total)
			enabled = not purchase and not posting and not (p.deposit and p.deposit > GetMoney())
		end
		card.button:SetText(label)
		card.button:SetEnabled(enabled)
	end
	return card
end

-- For Window.lua, and for tests.
ns.auctions = { createBuy = createBuy, createSell = createSell, held = held, bagItems = bagItems,
	offer = offer, plan = plan, buy = buy, post = post }

ns.onLogin[#ns.onLogin + 1] = function(saved)
	db = saved
	local duration = tonumber(db.sellDuration) or tonumber(GetCVar and GetCVar("auctionHouseDurationDropdown")) or 2
	db.sellDuration = math.min(math.max(math.floor(duration), 1), 3)
	ns.live.listen(onLive)

	local frame = CreateFrame("Frame")
	frame:SetScript("OnEvent", onEvent)
	local turn = 0
	local changes = CreateFrame("Frame")
	-- The bags and the money change what the views offer. Drawn again once
	-- they have been quiet for a moment, and only at an auctioneer.
	changes:SetScript("OnEvent", function()
		if not ns.live.connected() then return end
		turn = turn + 1
		local mine = turn
		after(SETTLE, function()
			if mine == turn then redraw() end
		end)
	end)
	-- A client with the older auction house lacks some of these.
	for _, event in ipairs({ "COMMODITY_PRICE_UPDATED", "COMMODITY_PRICE_UNAVAILABLE", "COMMODITY_PRICE_UNAVAILABLE_SELF_FOUND",
		"COMMODITY_PURCHASE_SUCCEEDED", "COMMODITY_PURCHASE_FAILED", "AUCTION_HOUSE_PURCHASE_COMPLETED",
		"AUCTION_HOUSE_SHOW_ERROR", "AUCTION_HOUSE_AUCTION_CREATED", "AUCTION_HOUSE_POST_ERROR" }) do
		pcall(frame.RegisterEvent, frame, event)
	end
	for _, event in ipairs({ "BAG_UPDATE", "PLAYER_MONEY", "AUCTION_HOUSE_THROTTLED_SYSTEM_READY" }) do
		pcall(changes.RegisterEvent, changes, event)
	end
end
