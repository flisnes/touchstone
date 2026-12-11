-- The trade log: what each character bought and sold at the auction house,
-- with totals per item, per item category and overall. Ledger.lua shows it.
--
-- Both sides come from the auction house's mails. "Auction won" has an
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
-- Saved variables:
--   db.trades[character]     = { { t = time, i = item, q = quantity, c = copper }, ... }
--                              i is an item id, or the item's name while its id
--                              is unknown. c is negative for a purchase.
--   db.itemNames[itemId]     = name, to find the id for the name in a sale invoice
--   db.tradeMails[character] = { [mail kind] = recorded mails still in the inbox }
local _, ns = ...

local db
local character          -- "<name>-<realm>"
local nameToId = {}      -- the reverse of db.itemNames

local MAIL_LIFETIME = 30 * 86400    -- an auction house mail expires after 30 days
local ROW_HEIGHT, PADDING = 18, 16
local UNKNOWN_CATEGORY = "Unknown"

local getItemInfoInstant = C_Item and C_Item.GetItemInfoInstant or GetItemInfoInstant

local refreshWindow      -- set below; draws the visible trade views again after a trade

local function own(tbl)
	tbl[character] = tbl[character] or {}
	return tbl[character]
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
	local trades = own(db.trades)
	trades[#trades + 1] = tradeFromMail(index, invoice)
	refreshWindow()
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

-- A posted item's name and id, for the sale invoice that names it later.
local function onPost(itemLocation)
	if not db or not C_Item or not C_Item.GetItemID or not C_Item.GetItemName then return end
	local okId, itemId = pcall(C_Item.GetItemID, itemLocation)
	local okName, name = pcall(C_Item.GetItemName, itemLocation)
	if okId and okName then learnName(itemId, name) end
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

-- The trades that count. An entry with a kind (k) was written by a version
-- that also logs sales to vendors and mail between the player's characters.
-- Such entries stay in the saved variables and are left out here.
local function counted(trades)
	local list = {}
	for _, trade in ipairs(trades) do
		if trade.k == nil then list[#list + 1] = trade end
	end
	return list
end

-- The rows of a view ("items", "categories" or "log") and the overall total,
-- for this character or for all characters.
local function summarize(view, allCharacters)
	local rows, groups, total = {}, {}, newGroup()
	for who, trades in pairs(db.trades) do
		if allCharacters or who == character then
			for _, trade in ipairs(counted(trades)) do
				-- A sale logged by name gets its id once the name is known.
				if type(trade.i) == "string" and nameToId[trade.i] then
					trade.i = nameToId[trade.i]
				end
				addToGroup(total, trade)
				if view == "log" then
					rows[#rows + 1] = { trade = trade, who = who }
				else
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

ns.summarizeTrades = summarize

--------------------------------------------------------------------------
-- The trade view: the table of trades, shown in the /touchstone trades window and
-- in the Touchstone tab of the auction house window (Ledger.lua).

local VIEWS = { { "items", "Items" }, { "categories", "Categories" }, { "log", "Log" } }
-- { header, width, justification } per column. The flex column takes the
-- width a view has beyond BASE_WIDTH.
local LAYOUTS = {
	totals = { flex = 1, { "Item", 213, "LEFT" }, { "Bought", 50, "RIGHT" }, { "Spent", 105, "RIGHT" },
		{ "Sold", 50, "RIGHT" }, { "Earned", 105, "RIGHT" }, { "Net", 105, "RIGHT" } },
	log = { flex = 3, { "Time", 108, "LEFT" }, { "Character", 90, "LEFT" }, { "Item", 185, "LEFT" },
		{ "Qty", 40, "RIGHT" }, { "Each", 100, "RIGHT" }, { "Total", 105, "RIGHT" } },
}
local COLUMNS = 6
local BASE_WIDTH = 628
local views = {}      -- every trade view built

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

local function onRowEnter(row)
	if type(row.item) ~= "number" then return end
	GameTooltip:SetOwner(row, "ANCHOR_RIGHT")
	GameTooltip:SetHyperlink("item:" .. row.item)
	GameTooltip:Show()
end

local function drawRow(row, entry, view)
	local cells = row.cells
	if not entry then
		row.item = nil
		row:Hide()
		return
	end
	if view == "log" then
		local trade = entry.trade
		row.item = trade.i
		cells[1]:SetText(date("%Y-%m-%d %H:%M", trade.t))
		cells[2]:SetText(entry.who:match("^[^-]+") or entry.who)
		cells[3]:SetText(itemLabel(trade.i))
		cells[4]:SetText(trade.q)
		cells[5]:SetText(ns.formatMoney(math.abs(trade.c) / trade.q))
		cells[6]:SetText(signedMoney(trade.c))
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

-- Reads the trades again and draws them. A view button is disabled while its
-- view is shown. All are enabled while f.content is hidden (the settings).
local function rebuild(f)
	local total
	f.entries, total = summarize(f.view, db.tradesAllCharacters)
	local layout = f.view == "log" and LAYOUTS.log or LAYOUTS.totals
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
	f.scope:SetText(db.tradesAllCharacters and "All characters" or (character:match("^[^-]+") or character))
	f.total:SetText(format("Spent %s    Earned %s    Net %s",
		ns.formatMoney(total.spent), ns.formatMoney(total.earned), signedMoney(total.net)))
	draw(f)
end

refreshWindow = function()
	for _, f in ipairs(views) do
		if f:IsVisible() then rebuild(f) end
	end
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
	f.view, f.offset, f.entries = "items", 0, {}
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
	f.scope:SetScript("OnClick", function()
		db.tradesAllCharacters = not db.tradesAllCharacters or nil
		f.offset = 0
		rebuild(f)
	end)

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
		row.cells = createCells(row, "GameFontHighlightSmall")
		f.rows[i] = row
	end

	f.empty = content:CreateFontString(nil, "OVERLAY", "GameFontDisable")
	f.empty:SetPoint("CENTER")
	f.empty:SetWidth(width - 80)
	f.empty:SetText("No trades recorded. A purchase or sale is recorded when you collect its mail.")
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

ns.onLogin[#ns.onLogin + 1] = function(saved)
	db = saved
	db.trades = db.trades or {}
	db.itemNames = db.itemNames or {}
	db.tradeMails = db.tradeMails or {}
	character = (UnitName("player") or "?") .. "-" .. (GetRealmName() or "?")
	for itemId, name in pairs(db.itemNames) do
		nameToId[name] = itemId
	end

	for _, name in ipairs({ "TakeInboxMoney", "TakeInboxItem", "AutoLootMailItem" }) do
		if _G[name] then hooksecurefunc(name, onTake) end
	end
	for _, name in ipairs({ "PostItem", "PostCommodity" }) do
		if C_AuctionHouse and C_AuctionHouse[name] then hooksecurefunc(C_AuctionHouse, name, onPost) end
	end
	local frame = CreateFrame("Frame")
	frame:RegisterEvent("MAIL_INBOX_UPDATE")
	frame:SetScript("OnEvent", forgetTakenMails)
end
