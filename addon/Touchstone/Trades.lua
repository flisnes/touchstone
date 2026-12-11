-- The trade log: what the characters bought and sold, with totals per item,
-- per item category and overall, for the account (Account.lua) or for one
-- character. Ledger.lua shows it, with the stock (Stock.lua) as a fourth view.
--
-- Auction house trades come from the auction house's mails. "Auction won" has an
-- invoice of type "buyer" with the price paid, and the item attached.
-- "Auction successful" has one of type "seller" with the price and the
-- auction house's cut. A mail is recorded when money or an item is taken from
-- it: by hand, with Open All or by another addon, which all call the three
-- functions hooked in the login function.
--
-- Mails have no id, so two mails with the same invoice type, item, price and
-- quantity cannot be told apart. The log counts instead: per such kind it
-- keeps the number of recorded mails that are still in the inbox, and records
-- a take only while the inbox holds more mails of the kind than that. A take
-- that failed on full bags and is tried again, and the later attachments of
-- one mail, are therefore recorded once.
--
-- A sale is logged with its proceeds: the price less the cut. Deposits are not
-- tracked. A sale returns its deposit, and no mail states the deposit lost on
-- an expired or cancelled auction.
--
-- A sale to a vendor is recorded from what a visit to the vendor changes: the
-- items that left the bags while the money grew. The money is what the vendor
-- paid; if several items went at once it is split by their vendor prices.
-- Nothing is recorded when an item entered the bags at the same moment (a
-- purchase or a buyback) or when the money did not grow (a repair ate it).
-- Items of Poor quality are left out: the log is for trade goods, not junk.
-- Purchases from vendors are not recorded.
--
-- A mail to another character of the account moves goods or money within the
-- account. It is logged as sent, without an amount, so that the totals of the
-- account do not change, and the stock counts the items as in the receiver's
-- mailbox. Mails to anyone else are not logged.
--
-- Saved variables:
--   db.trades[character]     = { { t = time, i = item, q = quantity, c = copper, k = kind }, ... }
--                              i is an item id, or the item's name while its id
--                              is unknown. c is negative for a purchase. k is
--                              nil for an auction and "v" for a sale to a
--                              vendor. An entry with k = "s" was sent to the
--                              character in "to": it has no c, and for money
--                              m, the copper, in place of i and q.
--   db.itemNames[itemId]     = name, to find the id for the name in a sale invoice
--   db.tradeMails[character] = { [mail kind] = recorded mails still in the inbox }
local _, ns = ...

local db
local character          -- "<name>-<realm>"
local nameToId = {}      -- the reverse of db.itemNames

local MAIL_LIFETIME = 30 * 86400    -- an auction house mail expires after 30 days
local VENDOR_SETTLE = 0.3           -- seconds without a change before a vendor visit is looked at
local ROW_HEIGHT, PADDING = 18, 16
local UNKNOWN_CATEGORY = "Unknown"

local getItemInfoInstant = C_Item and C_Item.GetItemInfoInstant or GetItemInfoInstant

local refreshWindow      -- set below; draws the visible trade views again after a trade

local function own(tbl)
	tbl[character] = tbl[character] or {}
	return tbl[character]
end

local function record(trade)
	local trades = own(db.trades)
	trades[#trades + 1] = trade
	refreshWindow()
end

local function after(seconds, fn)
	if C_Timer and C_Timer.After then
		C_Timer.After(seconds, fn)
	else
		fn()
	end
end

local function learnName(itemId, name)
	if type(itemId) ~= "number" or type(name) ~= "string" or name == "" then return end
	db.itemNames[itemId] = name
	nameToId[name] = itemId
end

-- The item id for the name in a sale invoice: learned from a purchase or a
-- posting, or from the client, which finds an item by name only once it has
-- loaded that item.
local function idForName(name)
	local itemId = nameToId[name]
	if itemId then return itemId end
	local _, link = ns.getItemInfo(name)
	itemId = link and tonumber(link:match("item:(%d+)"))
	if itemId then learnName(itemId, name) end
	return itemId
end

-- The invoice of an auction house purchase or sale, and the kind of its mail.
-- Nil for any other mail, including "Sale Pending" (seller_temp_invoice),
-- which is followed by the mail with the money.
local function readInvoice(index)
	local invoiceType, itemName, _, bid, _, _, consignment, _, _, _, count = GetInboxInvoiceInfo(index)
	if invoiceType ~= "buyer" and invoiceType ~= "seller" then return nil end
	if type(itemName) ~= "string" or type(bid) ~= "number" then return nil end
	count = tonumber(count) or 0
	local invoice = { type = invoiceType, itemName = itemName, bid = bid,
		consignment = tonumber(consignment) or 0, count = count }
	return invoice, format("%s|%s|%d|%d", invoiceType, itemName, bid, count)
end

-- [mail kind] = number of such mails in the inbox.
local function inboxKinds()
	local kinds = {}
	for index = 1, GetInboxNumItems() do
		local _, kind = readInvoice(index)
		if kind then kinds[kind] = (kinds[kind] or 0) + 1 end
	end
	return kinds
end

local function tradeFromMail(index, invoice)
	local _, _, _, subject, _, _, daysLeft = GetInboxHeaderInfo(index)
	local now = time()
	-- The time the mail arrived. A sale's mail arrives an hour after the sale.
	local when = type(daysLeft) == "number" and math.floor(now + daysLeft * 86400 - MAIL_LIFETIME) or now
	if when > now then when = now end

	local item, quantity, copper
	if invoice.type == "seller" then
		-- A client without the invoice count has it in the subject: "... (20)".
		quantity = invoice.count > 0 and invoice.count
			or tonumber(type(subject) == "string" and subject:match("%((%d+)%)%s*$")) or 1
		copper = invoice.bid - invoice.consignment
	else
		local attached = 0
		for slot = 1, ATTACHMENTS_MAX_RECEIVE or 16 do
			local name, itemId, _, itemCount = GetInboxItem(index, slot)
			if type(itemId) == "number" then
				item = item or itemId
				learnName(itemId, name)
				attached = attached + (tonumber(itemCount) or 1)
			end
		end
		if item then learnName(item, invoice.itemName) end
		quantity = invoice.count > 0 and invoice.count or (attached > 0 and attached) or 1
		copper = -invoice.bid
	end
	item = item or idForName(invoice.itemName) or invoice.itemName
	return { t = when, i = item, q = quantity, c = copper }
end

local function onTake(index)
	if not db or type(index) ~= "number" then return end
	local invoice, kind = readInvoice(index)
	if not invoice then return end
	local recorded = own(db.tradeMails)
	if (recorded[kind] or 0) >= (inboxKinds()[kind] or 0) then return end
	recorded[kind] = (recorded[kind] or 0) + 1
	local trade = tradeFromMail(index, invoice)
	-- A sold item is no longer among the character's auctions.
	if invoice.type == "seller" then ns.stock.add(character, "auctions", trade.i, -trade.q) end
	record(trade)
end

-- Mails that have left the inbox no longer need to be counted.
local function forgetTakenMails()
	local recorded = db.tradeMails[character]
	if not recorded then return end
	local kinds = inboxKinds()
	for kind, count in pairs(recorded) do
		local left = math.min(count, kinds[kind] or 0)
		recorded[kind] = left > 0 and left or nil
	end
end

-- A posted item's name and id, for the sale invoice that names it later. The
-- stock counts the item among the auctions from here on.
local function onPost(itemLocation, _, quantity)
	if not db or not C_Item or not C_Item.GetItemID or not C_Item.GetItemName then return end
	local okId, itemId = pcall(C_Item.GetItemID, itemLocation)
	local okName, name = pcall(C_Item.GetItemName, itemLocation)
	if okId and okName then learnName(itemId, name) end
	if okId then ns.stock.add(character, "auctions", itemId, tonumber(quantity) or 1) end
end

--------------------------------------------------------------------------
-- Mail to the other characters of the account

local outgoing      -- the mail being sent: { to = character, items = { [itemId] = count }, money = copper }

-- Called after SendMail, while the mail is still in the send form.
local function onSendMail(recipient)
	outgoing = nil
	if not db or not GetSendMailItem then return end
	local to = ns.account.find(recipient)
	if not to or to == character then return end
	if GetSendMailCOD and (tonumber(GetSendMailCOD()) or 0) > 0 then return end
	local mail = { to = to, items = {}, money = GetSendMailMoney and tonumber(GetSendMailMoney()) or 0 }
	for slot = 1, ATTACHMENTS_MAX_SEND or 12 do
		-- Newer clients: name, item id, texture, count. Older: name, texture, count.
		local _, second, third, fourth = GetSendMailItem(slot)
		local link = GetSendMailItemLink and GetSendMailItemLink(slot)
		local itemId = link and tonumber(link:match("item:(%d+)"))
		local count = fourth
		if not itemId then
			itemId = type(second) == "number" and type(fourth) == "number" and second or nil
		elseif second ~= itemId then
			count = third
		end
		if itemId then
			mail.items[itemId] = (mail.items[itemId] or 0) + (tonumber(count) or 1)
		end
	end
	if next(mail.items) or mail.money > 0 then outgoing = mail end
end

local function onMailSent()
	local mail = outgoing
	outgoing = nil
	if not mail then return end
	local now = time()
	for itemId, count in pairs(mail.items) do
		ns.stock.add(mail.to, "mail", itemId, count)
		record({ t = now, k = "s", to = mail.to, i = itemId, q = count })
	end
	if mail.money > 0 then
		record({ t = now, k = "s", to = mail.to, m = mail.money })
	end
end

--------------------------------------------------------------------------
-- Sales to vendors

local visit         -- during a visit to a vendor: { counts = the bags, money = copper } as last looked at
local visitTurn = 0

-- Looks at what changed since the last look, and records the items sold.
local function settleVisit()
	if not visit then return end
	local counts, money = ns.stock.counts(), GetMoney()
	local gained = money - visit.money
	local sold, worth, bought = {}, 0, false
	for itemId, before in pairs(visit.counts) do
		local n = before - (counts[itemId] or 0)
		if n > 0 then
			local value = n * (ns.vendorPriceOf(itemId) or 0)
			sold[#sold + 1] = { item = itemId, q = n, value = value }
			worth = worth + value
		end
	end
	for itemId, count in pairs(counts) do
		if count > (visit.counts[itemId] or 0) then bought = true end
	end
	visit.counts, visit.money = counts, money
	if bought or gained <= 0 or #sold == 0 then return end
	local now = time()
	for _, entry in ipairs(sold) do
		local copper = #sold == 1 and gained or worth > 0 and math.floor(entry.value * gained / worth + 0.5) or 0
		local _, _, quality = ns.getItemInfo(entry.item)
		if copper > 0 and quality ~= 0 then
			record({ t = now, i = entry.item, q = entry.q, c = copper, k = "v" })
		end
	end
end

-- The bags and the money change one after the other: the visit is looked at
-- once both have been quiet for a moment.
local function visitChanged()
	if not visit then return end
	visitTurn = visitTurn + 1
	local turn = visitTurn
	after(VENDOR_SETTLE, function()
		if turn == visitTurn then settleVisit() end
	end)
end

local function onVendor(event)
	if event == "MERCHANT_SHOW" then
		settleVisit()
		visit = { counts = ns.stock.counts(), money = GetMoney() }
	elseif event == "MERCHANT_CLOSED" then
		-- The last sale may be confirmed after the window has closed.
		local closing = visit
		after(1, function()
			if visit ~= closing then return end
			settleVisit()
			visit = nil
		end)
	else
		visitChanged()
	end
end

--------------------------------------------------------------------------
-- Totals

local function categoryOf(item)
	if type(item) == "number" and getItemInfoInstant then
		local _, itemType = getItemInfoInstant(item)
		if itemType then return itemType end
	end
	return UNKNOWN_CATEGORY
end

local function itemLabel(item)
	if type(item) == "string" then return item end
	local name, link = ns.getItemInfo(item)
	return link or name or db.itemNames[item] or ("Item " .. item)
end

local function newGroup(key)
	return { key = key, boughtQty = 0, spent = 0, soldQty = 0, earned = 0, net = 0 }
end

local function addToGroup(group, trade)
	if trade.c < 0 then
		group.boughtQty = group.boughtQty + trade.q
		group.spent = group.spent - trade.c
	else
		group.soldQty = group.soldQty + trade.q
		group.earned = group.earned + trade.c
	end
	group.net = group.net + trade.c
end

-- The rows of a view ("items", "categories" or "log") and the overall total,
-- for the account or for this character (ns.account.shows). What was sent
-- within the account is in the log only.
local function summarize(view)
	local rows, groups, total = {}, {}, newGroup()
	for who, trades in pairs(db.trades) do
		if ns.account.shows(who) then
			for _, trade in ipairs(trades) do
				-- A sale logged by name gets its id once the name is known.
				if type(trade.i) == "string" and nameToId[trade.i] then
					trade.i = nameToId[trade.i]
				end
				local sent = trade.k == "s"
				if not sent then addToGroup(total, trade) end
				if view == "log" then
					rows[#rows + 1] = { trade = trade, who = who }
				elseif not sent then
					local key = view == "categories" and categoryOf(trade.i) or trade.i
					local group = groups[key]
					if not group then
						group = newGroup(key)
						groups[key] = group
						rows[#rows + 1] = group
					end
					addToGroup(group, trade)
				end
			end
		end
	end
	if view == "log" then
		table.sort(rows, function(a, b) return a.trade.t > b.trade.t end)
	else
		table.sort(rows, function(a, b)
			if a.net ~= b.net then return a.net > b.net end
			return tostring(a.key) < tostring(b.key)
		end)
	end
	return rows, total
end

-- What the account paid for the units it bought and has not sold since, per
-- item: { [itemId] = { { q = units, each = copper }, ... } }, oldest purchase
-- first. A sale takes from the oldest purchase, so what is left are the
-- units bought last. For the stock (Stock.lua).
local function openLots()
	local list = {}
	for who, trades in pairs(db.trades) do
		if ns.account.inAccount(who) then
			for _, trade in ipairs(trades) do
				local item = type(trade.i) == "string" and nameToId[trade.i] or trade.i
				if type(item) == "number" and trade.c and trade.q > 0 then
					list[#list + 1] = { t = trade.t, i = item, q = trade.q, c = trade.c }
				end
			end
		end
	end
	table.sort(list, function(a, b) return a.t < b.t end)
	local lots = {}
	for _, trade in ipairs(list) do
		local open = lots[trade.i]
		if trade.c < 0 then
			if not open then
				open = {}
				lots[trade.i] = open
			end
			open[#open + 1] = { q = trade.q, each = -trade.c / trade.q }
		else
			local left = trade.q
			while open and open[1] and left > 0 do
				local n = math.min(open[1].q, left)
				open[1].q, left = open[1].q - n, left - n
				if open[1].q == 0 then table.remove(open, 1) end
			end
		end
	end
	return lots
end

--------------------------------------------------------------------------
-- The trade view: the table of trades or of the stock, shown in the
-- /touchstone trades window and in the Touchstone tab of the auction house window
-- (Ledger.lua).

local VIEWS = { { "items", "Items" }, { "categories", "Categories" }, { "log", "Log" }, { "stock", "Stock" } }
-- { header, width, justification } per column. The flex column takes the
-- width a view has beyond BASE_WIDTH.
local LAYOUTS = {
	totals = { flex = 1, { "Item", 213, "LEFT" }, { "Bought", 50, "RIGHT" }, { "Spent", 105, "RIGHT" },
		{ "Sold", 50, "RIGHT" }, { "Earned", 105, "RIGHT" }, { "Net", 105, "RIGHT" } },
	log = { flex = 3, { "Time", 108, "LEFT" }, { "Character", 90, "LEFT" }, { "Item", 185, "LEFT" },
		{ "Qty", 40, "RIGHT" }, { "Each", 100, "RIGHT" }, { "Total", 105, "RIGHT" } },
	stock = { flex = 1, { "Item", 203, "LEFT" }, { "Held", 50, "RIGHT" }, { "Paid each", 100, "RIGHT" },
		{ "Price now", 100, "RIGHT" }, { "Value", 105, "RIGHT" }, { "Change", 70, "RIGHT" } },
}
local COLUMNS = 6
local BASE_WIDTH = 628
local GRAY_TEXT = "|cff9d9d9d%s|r"
local NO_TRADES = "No trades recorded. A purchase or sale is recorded when you collect its mail."
local NO_STOCK = "Nothing to show yet. The addon counts what is in your bags, and what is in your bank, your mailbox and your auctions when you open them, on each character."
local PAID_POPUP = "TOUCHSTONE_PAID"
local views = {}      -- every trade view built
local firstView = "items"   -- the view a new trade view starts with

local function signedMoney(copper)
	if copper < 0 then return "|cffff6060-" .. ns.formatMoney(-copper) .. "|r" end
	if copper > 0 then return "|cff60ff60+" .. ns.formatMoney(copper) .. "|r" end
	return ns.formatMoney(0)
end

local function createCells(parent, fontObject)
	local cells = {}
	for i = 1, COLUMNS do
		cells[i] = parent:CreateFontString(nil, "OVERLAY", fontObject)
		if cells[i].SetWordWrap then cells[i]:SetWordWrap(false) end
	end
	return cells
end

local function layoutCells(cells, parent, layout, extra)
	local left = 0
	for i, cell in ipairs(cells) do
		local width = layout[i][2] + (i == layout.flex and extra or 0)
		cell:ClearAllPoints()
		cell:SetPoint("LEFT", parent, "LEFT", left, 0)
		cell:SetWidth(width - 6)
		cell:SetJustifyH(layout[i][3])
		left = left + width
	end
end

local function signedPercent(change)
	local percent = math.floor(change * 100 + 0.5)
	if percent < 0 then return format("|cffff6060%d%%|r", percent) end
	if percent > 0 then return format("|cff60ff60+%d%%|r", percent) end
	return "0%"
end

local function onRowEnter(row)
	if type(row.item) ~= "number" then return end
	GameTooltip:SetOwner(row, "ANCHOR_RIGHT")
	GameTooltip:SetHyperlink("item:" .. row.item)
	if row.stock then
		GameTooltip:AddLine(" ")
		for _, line in ipairs(ns.stock.describe(row.stock)) do
			GameTooltip:AddLine(line, 1, 1, 1, true)
		end
	end
	GameTooltip:Show()
end

-- "12g 50s 3c", to show an amount in an edit box.
local function plainMoney(copper)
	local parts = {}
	if copper >= 10000 then parts[#parts + 1] = math.floor(copper / 10000) .. "g" end
	if copper % 10000 >= 100 then parts[#parts + 1] = math.floor(copper / 100) % 100 .. "s" end
	if copper % 100 > 0 or #parts == 0 then parts[#parts + 1] = copper % 100 .. "c" end
	return table.concat(parts, " ")
end

-- The copper in "12g 50s", "12.5g" or "12" (gold). Nil for no text, false for
-- text that is not an amount.
local function parseMoney(text)
	text = strtrim(text or ""):lower():gsub(",", ".")
	if text == "" then return nil end
	local gold = tonumber(text)
	if gold then return gold >= 0 and math.floor(gold * 10000 + 0.5) or false end
	local total, rest = 0, text
	for number, unit in text:gmatch("([%d%.]+)%s*([gsc])") do
		local n = tonumber(number)
		if not n then return false end
		total = total + n * (unit == "g" and 10000 or unit == "s" and 100 or 1)
	end
	rest = rest:gsub("[%d%.]+%s*[gsc]", ""):gsub("%s", "")
	if rest ~= "" then return false end
	return math.floor(total + 0.5)
end

-- The popup that asks what the player paid for an item of the stock.
local function popupBox(popup)
	return popup.GetEditBox and popup:GetEditBox() or popup.editBox or popup.EditBox
end

local function acceptPaid(popup, itemId)
	local box = popupBox(popup)
	local copper = parseMoney(box and box:GetText())
	if copper == false then
		ns.say("That is not an amount. Write it as 12g 50s, or as gold: 12.5")
		return
	end
	ns.stock.setPaid(itemId, copper)
end

StaticPopupDialogs[PAID_POPUP] = {
	text = "What did you pay for each %s? For example 12g 50s. Leave it empty to go by the trade log.",
	button1 = ACCEPT or "Accept",
	button2 = CANCEL or "Cancel",
	hasEditBox = true,
	timeout = 0,
	whileDead = true,
	hideOnEscape = true,
	OnShow = function(popup, itemId)
		local box = popupBox(popup)
		local paid = ns.stock.paid(itemId or popup.data)
		if box then
			box:SetText(paid and plainMoney(paid) or "")
			if box.HighlightText then box:HighlightText() end
		end
	end,
	OnAccept = function(popup, itemId)
		acceptPaid(popup, itemId or popup.data)
	end,
	EditBoxOnEnterPressed = function(box)
		local popup = box:GetParent()
		acceptPaid(popup, popup.data)
		popup:Hide()
	end,
	EditBoxOnEscapePressed = function(box)
		box:GetParent():Hide()
	end,
}

-- A click on a row shows the item's prices in the Touchstone window. A right
-- click on a row of the stock asks what was paid for the item.
local function onRowClick(row, button)
	if type(row.item) ~= "number" then return end
	if button == "RightButton" then
		if row.stock then StaticPopup_Show(PAID_POPUP, itemLabel(row.item), nil, row.item) end
	else
		ns.window.showItem(row.item)
	end
end

local function drawRow(row, entry, view)
	local cells = row.cells
	row.stock = nil
	if not entry then
		row.item = nil
		row:Hide()
		return
	end
	if view == "stock" then
		row.item, row.stock = entry.item, entry
		cells[1]:SetText(itemLabel(entry.item))
		cells[2]:SetText(entry.held)
		cells[3]:SetText(entry.each and ns.formatMoney(entry.each) or "")
		cells[4]:SetText(entry.price and ns.formatMoney(entry.price) or format(GRAY_TEXT, "no price"))
		cells[5]:SetText(entry.value and ns.formatMoney(entry.value) or "")
		cells[6]:SetText(entry.change and signedPercent(entry.change) or "")
	elseif view == "log" then
		local trade = entry.trade
		row.item = trade.i
		cells[1]:SetText(date("%Y-%m-%d %H:%M", trade.t))
		cells[2]:SetText(ns.account.name(entry.who))
		if trade.k == "s" then
			-- Sent to another character of the account: goods, or money.
			cells[3]:SetText(trade.i and itemLabel(trade.i) or "Money")
			cells[4]:SetText(trade.q or "")
			cells[5]:SetText(trade.m and ns.formatMoney(trade.m) or "")
			cells[6]:SetText(format(GRAY_TEXT, "to " .. ns.account.name(trade.to or "?")))
		else
			cells[3]:SetText(itemLabel(trade.i) .. (trade.k == "v" and " " .. format(GRAY_TEXT, "(vendor)") or ""))
			cells[4]:SetText(trade.q)
			cells[5]:SetText(ns.formatMoney(math.abs(trade.c) / trade.q))
			cells[6]:SetText(signedMoney(trade.c))
		end
	else
		row.item = view == "items" and entry.key or nil
		cells[1]:SetText(view == "items" and itemLabel(entry.key) or entry.key)
		cells[2]:SetText(entry.boughtQty > 0 and entry.boughtQty or "")
		cells[3]:SetText(entry.spent > 0 and ns.formatMoney(entry.spent) or "")
		cells[4]:SetText(entry.soldQty > 0 and entry.soldQty or "")
		cells[5]:SetText(entry.earned > 0 and ns.formatMoney(entry.earned) or "")
		cells[6]:SetText(signedMoney(entry.net))
	end
	row:Show()
end

local function draw(f)
	local rows = #f.rows
	f.offset = math.min(math.max(f.offset, 0), math.max(#f.entries - rows, 0))
	for i, row in ipairs(f.rows) do
		drawRow(row, f.entries[f.offset + i], f.view)
	end
	f.empty:SetShown(#f.entries == 0)
	if #f.entries > rows then
		f.position:SetText(format("%d-%d of %d", f.offset + 1, f.offset + rows, #f.entries))
	else
		f.position:SetText("")
	end
end

-- Reads the trades or the stock again and draws them. A view button is
-- disabled while its view is shown. All are enabled while f.content is hidden
-- (the settings).
local function rebuild(f)
	local total
	local stock = f.view == "stock"
	if stock then
		f.entries, total = ns.stock.rows()
	else
		f.entries, total = summarize(f.view)
	end
	local layout = LAYOUTS[f.view] or LAYOUTS.totals
	layoutCells(f.headers, f.header, layout, f.extraWidth)
	for i, header in ipairs(f.headers) do
		header:SetText(i == 1 and f.view == "categories" and "Category" or layout[i][1])
	end
	for _, row in ipairs(f.rows) do
		layoutCells(row.cells, row, layout, f.extraWidth)
	end
	for _, button in ipairs(f.viewButtons) do
		button:SetEnabled(button.view ~= f.view or not f.content:IsShown())
	end
	f.scope:SetText(ns.account.wide() and "All characters" or ns.account.name(character))
	if stock then
		local text = "Stock value " .. ns.formatMoney(total.value)
		if total.cost > 0 then
			text = text .. format("    Paid %s for stock now worth %s (%s)", ns.formatMoney(total.cost),
				ns.formatMoney(total.worth), signedPercent((total.worth - total.cost) / total.cost))
		end
		f.total:SetText(text)
	else
		f.total:SetText(format("Spent %s    Earned %s    Net %s",
			ns.formatMoney(total.spent), ns.formatMoney(total.earned), signedMoney(total.net)))
	end
	f.empty:SetText(stock and NO_STOCK or NO_TRADES)
	draw(f)
end

refreshWindow = function()
	for _, f in ipairs(views) do
		if f:IsVisible() then rebuild(f) end
	end
end

-- Who the views count, for the tooltip of the button that changes it.
local function onScopeEnter(button)
	GameTooltip:SetOwner(button, "ANCHOR_BOTTOMRIGHT")
	local names = {}
	for i, who in ipairs(ns.account.members()) do
		names[i] = ns.account.name(who)
	end
	if ns.account.wide() then
		GameTooltip:SetText("All characters")
		GameTooltip:AddLine(format("Your characters of %s count as one: %s. What they send each other is neither spent nor earned.",
			ns.account.describe(), table.concat(names, ", ")), 1, 1, 1, true)
		GameTooltip:AddLine("Click to show " .. ns.account.name(character) .. " alone.", 0.6, 0.6, 0.6, true)
	else
		GameTooltip:SetText(ns.account.name(character))
		GameTooltip:AddLine("Only what this character traded and holds.", 1, 1, 1, true)
		GameTooltip:AddLine(format("Click to show all your characters of %s.", ns.account.describe()), 0.6, 0.6, 0.6, true)
	end
	GameTooltip:Show()
end

local function createButton(parent, text, width)
	local button = CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
	button:SetSize(width, 22)
	button:SetText(text)
	return button
end

-- Builds a trade view in frame f, which is width by height. The view buttons
-- are placed at the offset top from the frame's top edge and the table below
-- them. The table is in f.content, which a caller can hide to show something
-- else. A click on a view button shows it again and calls f.onView.
local function createView(f, width, height, top)
	local rows = math.max(math.floor((height + top - 70 - ROW_HEIGHT) / ROW_HEIGHT), 1)
	f.view, f.offset, f.entries = firstView, 0, {}
	f.extraWidth = math.max(width - 2 * PADDING - BASE_WIDTH, 0)
	f.content = CreateFrame("Frame", nil, f)
	f.content:SetAllPoints(f)
	local content = f.content

	f.viewButtons = {}
	for i, view in ipairs(VIEWS) do
		local button = createButton(f, view[2], 90)
		button:SetPoint("TOPLEFT", PADDING + (i - 1) * 94, top)
		button.view = view[1]
		button:SetScript("OnClick", function()
			f.view, f.offset = view[1], 0
			content:Show()
			if f.onView then f.onView() end
			rebuild(f)
		end)
		f.viewButtons[i] = button
	end
	f.scope = createButton(content, "", 130)
	f.scope:SetPoint("TOPRIGHT", -PADDING, top)
	f.scope:SetScript("OnClick", function(self)
		ns.account.toggle()
		f.offset = 0
		refreshWindow()
		if GameTooltip.IsOwned and GameTooltip:IsOwned(self) then onScopeEnter(self) end
	end)
	f.scope:SetScript("OnEnter", onScopeEnter)
	f.scope:SetScript("OnLeave", GameTooltip_Hide)

	f.header = CreateFrame("Frame", nil, content)
	f.header:SetPoint("TOPLEFT", PADDING, top - 30)
	f.header:SetSize(width - 2 * PADDING, ROW_HEIGHT)
	f.headers = createCells(f.header, "GameFontNormalSmall")

	f.rows = {}
	for i = 1, rows do
		local row = CreateFrame("Frame", nil, content)
		row:SetPoint("TOPLEFT", PADDING, top - 30 - i * ROW_HEIGHT)
		row:SetSize(width - 2 * PADDING, ROW_HEIGHT)
		row:EnableMouse(true)
		row:SetScript("OnEnter", onRowEnter)
		row:SetScript("OnLeave", GameTooltip_Hide)
		row:SetScript("OnMouseUp", onRowClick)
		row.cells = createCells(row, "GameFontHighlightSmall")
		f.rows[i] = row
	end

	f.empty = content:CreateFontString(nil, "OVERLAY", "GameFontDisable")
	f.empty:SetPoint("CENTER")
	f.empty:SetWidth(width - 80)
	f.empty:SetText(NO_TRADES)
	f.total = content:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
	f.total:SetPoint("BOTTOMLEFT", PADDING, 14)
	f.position = content:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
	f.position:SetPoint("BOTTOMRIGHT", -PADDING, 14)

	f:EnableMouseWheel(true)
	f:SetScript("OnMouseWheel", function(_, delta)
		f.offset = f.offset - delta * 3
		draw(f)
	end)
	-- Item names and links arrive after the first request for an item.
	f:RegisterEvent("GET_ITEM_INFO_RECEIVED")
	f:SetScript("OnEvent", function()
		if f:IsVisible() then draw(f) end
	end)
	f:SetScript("OnShow", function()
		rebuild(f)
	end)
	views[#views + 1] = f
	return f
end

ns.createTradesView, ns.refreshTradesView, ns.createButton = createView, rebuild, createButton
ns.parseMoney, ns.plainMoney = parseMoney, plainMoney

-- For Stock.lua.
ns.trades = {
	openLots = openLots,
	-- The stock changed: the views that show it are drawn again.
	stockChanged = function()
		for _, f in ipairs(views) do
			if f.view == "stock" and f:IsVisible() then rebuild(f) end
		end
	end,
	-- Opens the Touchstone window on a view of the trades: "items", "categories",
	-- "log" or "stock".
	show = function(view)
		firstView = view
		for _, f in ipairs(views) do
			f.view, f.offset = view, 0
		end
		ns.window.show("trades")
		refreshWindow()
	end,
}

ns.onLogin[#ns.onLogin + 1] = function(saved)
	db = saved
	db.trades = db.trades or {}
	db.itemNames = db.itemNames or {}
	db.tradeMails = db.tradeMails or {}
	character = ns.account.character()
	for itemId, name in pairs(db.itemNames) do
		nameToId[name] = itemId
	end

	for _, name in ipairs({ "TakeInboxMoney", "TakeInboxItem", "AutoLootMailItem" }) do
		if _G[name] then hooksecurefunc(name, onTake) end
	end
	for _, name in ipairs({ "PostItem", "PostCommodity" }) do
		if C_AuctionHouse and C_AuctionHouse[name] then hooksecurefunc(C_AuctionHouse, name, onPost) end
	end
	if SendMail then hooksecurefunc("SendMail", onSendMail) end
	local frame = CreateFrame("Frame")
	frame:SetScript("OnEvent", function(_, event)
		if event == "MAIL_INBOX_UPDATE" then
			forgetTakenMails()
		elseif event == "MAIL_SEND_SUCCESS" then
			onMailSent()
		elseif event == "MAIL_FAILED" then
			outgoing = nil
		else
			onVendor(event)
		end
	end)
	-- A client lacks some of these.
	for _, event in ipairs({ "MAIL_INBOX_UPDATE", "MAIL_SEND_SUCCESS", "MAIL_FAILED", "MERCHANT_SHOW",
		"MERCHANT_CLOSED", "BAG_UPDATE", "PLAYER_MONEY" }) do
		pcall(frame.RegisterEvent, frame, event)
	end
end
