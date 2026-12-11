-- Marks auctions that cost about what a vendor pays for the item, in
-- Blizzard's auction house window: the browse results and the listings of an
-- opened item. Such a purchase risks little, since the item can be sold to a
-- vendor if its auction price does not rise. A green row costs at most the
-- vendor price, a yellow row up to db.vendorMargin percent more.
--
-- The vendor price is the client's (GetItemInfo), except for items seen in a
-- vendor's buyback list, which shows what the vendor paid. The ForeverForge
-- addon reports that Forever's servers pay less than the client says for some
-- items, so a mark on an item that no character of the account has sold to a
-- vendor is a hint, not a guarantee. Weapons and armour are not learned from
-- the buyback list: a damaged one sells for less, and the list does not show
-- the damage.
--
-- The rows are checked a few times per second instead of through hooks into
-- the list code, which differs between clients.
--
-- Saved variables:
--   db.vendorMarks          = false when the marks are turned off
--   db.vendorMargin         = percent above the vendor price that is still marked
--   db.vendorPrices[itemId] = copper per unit, from a buyback list
local _, ns = ...

local db
local DEFAULT_MARGIN = 10
local INTERVAL = 0.1
local AT_VENDOR = { 0.2, 0.85, 0.3 }
local NEAR_VENDOR = { 0.95, 0.8, 0.2 }
local ITEM_CLASS_WEAPON, ITEM_CLASS_ARMOR = 2, 4

local getItemInfoInstant = C_Item and C_Item.GetItemInfoInstant or GetItemInfoInstant

local marks = setmetatable({}, { __mode = "k" })   -- [row frame] = texture

local function vendorPrice(itemId, link)
	local seen = db.vendorPrices[itemId]
	if seen then return seen end
	local _, _, _, _, _, _, _, _, _, _, price = ns.getItemInfo(link or itemId)
	return price
end

-- For Trades.lua, which splits the money of a vendor visit between the items sold.
ns.vendorPriceOf = function(itemId) return db and vendorPrice(itemId) or nil end

-- The colour for a row of the browse results (minPrice), of a commodity's
-- listings (unitPrice) or of an item's listings (buyoutAmount). Nil for a
-- row that is not marked, which includes auctions without a buyout.
local function colorFor(data, margin)
	local itemId = data.itemID or (data.itemKey and data.itemKey.itemID)
	local price = data.minPrice or data.unitPrice
	if not price and data.buyoutAmount then
		price = data.buyoutAmount / math.max(data.quantity or 1, 1)
	end
	if type(itemId) ~= "number" or type(price) ~= "number" or price <= 0 then return nil end
	local vendor = vendorPrice(itemId, data.itemLink)
	if not vendor or vendor <= 0 then return nil end
	if price <= vendor then return AT_VENDOR end
	if price <= vendor * (1 + margin / 100) then return NEAR_VENDOR end
	return nil
end

ns.vendorColorFor = colorFor

local function markRow(row)
	local data = row.GetRowData and row:GetRowData() or row.rowData
	local color = type(data) == "table" and colorFor(data, db.vendorMargin or DEFAULT_MARGIN)
	local mark = marks[row]
	if not color then
		if mark then mark:Hide() end
		return
	end
	if not mark then
		mark = row:CreateTexture(nil, "BACKGROUND")
		mark:SetAllPoints()
		marks[row] = mark
	end
	mark:SetColorTexture(color[1], color[2], color[3], 0.3)
	mark:Show()
end

local function markList(list)
	local box = list and list.ScrollBox
	if box and box.ForEachFrame and box:IsVisible() then
		box:ForEachFrame(markRow)
	end
end

local function markAll()
	local f = AuctionHouseFrame
	markList(f.BrowseResultsFrame and f.BrowseResultsFrame.ItemList)
	-- The list of a commodity's auctions: beside the buy display, or in it.
	local commodities = f.CommoditiesBuyFrame
	local display = commodities and commodities.BuyDisplay
	if commodities and type(commodities.ItemList) == "table" then
		markList(commodities.ItemList)
	elseif type(display) == "table" then
		markList(display.ItemList)
	end
	markList(f.ItemBuyFrame and f.ItemBuyFrame.ItemList)
end

local function hideMarks()
	for _, mark in pairs(marks) do
		mark:Hide()
	end
end

-- A child of the auction house window, so it runs only while that is shown.
local watcher

local function watch()
	if watcher or not AuctionHouseFrame then return end
	watcher = CreateFrame("Frame", nil, AuctionHouseFrame)
	local elapsed = 0
	watcher:SetScript("OnUpdate", function(_, seconds)
		elapsed = elapsed + seconds
		if elapsed < INTERVAL then return end
		elapsed = 0
		if db.vendorMarks ~= false then markAll() end
	end)
end

-- What the vendor paid for the last items sold to it.
local function learnBuyback()
	if not GetNumBuybackItems or not GetBuybackItemInfo or not GetBuybackItemLink then return end
	for index = 1, GetNumBuybackItems() do
		local _, _, price, quantity = GetBuybackItemInfo(index)
		local link = GetBuybackItemLink(index)
		local itemId = link and tonumber(link:match("item:(%d+)"))
		if itemId and type(price) == "number" and type(quantity) == "number" and quantity > 0 then
			local _, _, _, _, _, classId = getItemInfoInstant(itemId)
			if classId ~= ITEM_CLASS_WEAPON and classId ~= ITEM_CLASS_ARMOR then
				db.vendorPrices[itemId] = math.floor(price / quantity)
			end
		end
	end
end

ns.options[#ns.options + 1] = {
	text = "Mark auctions near the vendor price in the auction house lists",
	get = function() return db.vendorMarks ~= false end,
	set = function(on)
		db.vendorMarks = on
		if not on then hideMarks() end
	end,
}

-- The margin in percent, for the settings. A delta is added to it first.
ns.vendorMargin = function(delta)
	local margin = math.max((db.vendorMargin or DEFAULT_MARGIN) + (delta or 0), 0)
	if delta then db.vendorMargin = margin end
	return margin
end

ns.commands.vendor = function(arg)
	if not db then return end
	local margin = tonumber((arg:gsub("%%$", "")))
	if arg == "" then
		db.vendorMarks = db.vendorMarks == false
	elseif margin and margin >= 0 then
		db.vendorMargin, db.vendorMarks = margin, true
	else
		ns.say("/touchstone vendor turns the marks on or off, /touchstone vendor <percent> sets the margin.")
		return
	end
	if db.vendorMarks == false then
		hideMarks()
		ns.say("Auctions near the vendor price are not marked.")
	else
		ns.say("Auctions are marked green at or below the vendor price, yellow up to %s%% above it.",
			tostring(db.vendorMargin or DEFAULT_MARGIN))
	end
end

ns.onLogin[#ns.onLogin + 1] = function(saved)
	db = saved
	db.vendorPrices = db.vendorPrices or {}

	local frame = CreateFrame("Frame")
	frame:SetScript("OnEvent", function(_, event)
		if event == "MERCHANT_SHOW" or event == "MERCHANT_UPDATE" then
			learnBuyback()
		else
			-- The auction house window is created by an addon loaded on demand.
			watch()
		end
	end)
	for _, event in ipairs({ "MERCHANT_SHOW", "MERCHANT_UPDATE", "ADDON_LOADED", "AUCTION_HOUSE_SHOW" }) do
		pcall(frame.RegisterEvent, frame, event)
	end
	watch()
end
