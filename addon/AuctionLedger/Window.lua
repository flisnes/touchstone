-- The Ledger window: an item's market, the trade log and the settings as
-- three tabs of one movable window, which opens anywhere (/ledger, the key
-- binding, a shift-click on an item while it is open).
--
-- The Item tab has a search box at the left that lists the items with the
-- typed words in their name, and below it the watched and recently viewed items.
-- At the right it names the item, with the houses to compare and the age of
-- the prices, shows four figures in the order of a decision (what it costs,
-- what it sells for, how fast it sells, where the market is going), states
-- the latest price against its history in a sentence, and draws the chart
-- (Chart.lua). Every figure is read from the data by name; the statistics are
-- computed by the collector, as for the website.
--
-- Saved variables:
--   db.window     = { point, relativePoint, x, y }, where the window was left
--   db.watch      = { itemId, ... }, the watchlist in its order
--   db.recent     = { itemId, ... }, the items viewed, the latest first
--   db.chartRange = 7 or "scans"; nil for every day of the data
local _, ns = ...

local db
local WIDTH, HEIGHT = 760, 520
local EDGE, TOP = 10, 30            -- from the window's edges to its content
local RAIL_WIDTH = 180
local PAD = 8
local ROW_HEIGHT = 34
local MAX_RECENT = 12
local MAX_RESULTS = 200             -- of a search: the list scrolls through them
local TILE_HEIGHT = 64
local FRESH_AGE, STALE_AGE = 26 * 3600, 54 * 3600   -- a release a day: older data has an update waiting

local GOLD = { 1, 0.82, 0 }
local WHITE = { 0.96, 0.95, 0.92 }
local GRAY = { 0.55, 0.53, 0.47 }
local GREEN = { 0.25, 0.82, 0.42 }
local AMBER = { 0.94, 0.66, 0.19 }
local RED = { 1, 0.35, 0.29 }

-- Which way the price goes in each market signal.
local SIGNAL_PRICE = { ["demand-up"] = 1, ["supply-down"] = 1, ["price-up"] = 1,
	["supply-up"] = -1, ["demand-down"] = -1, ["price-down"] = -1 }
local ARROW_UP = "|TInterface\\Buttons\\Arrow-Up-Up:12:12:0:-3|t"
local ARROW_DOWN = "|TInterface\\Buttons\\Arrow-Down-Up:12:12:0:3|t"

local window                        -- made when first shown
-- itemId, house: what the Item tab shows. pick, first: the marked search
-- result and the first one in sight.
local state = { tab = "item" }

local function hex(color)
	return format("|cff%02x%02x%02x", math.floor(color[1] * 255 + 0.5), math.floor(color[2] * 255 + 0.5),
		math.floor(color[3] * 255 + 0.5))
end

local function percentText(change)
	local percent = math.floor(math.abs(change) * 100 + 0.5)
	if percent == 0 then return "0%" end
	return (change > 0 and "+" or "-") .. percent .. "%"
end

-- "12 m 07 s" under an hour, "9 h 14 m" under two days, then "3 d 6 h".
local function ageText(seconds)
	seconds = math.max(math.floor(seconds), 0)
	local minutes, hours = math.floor(seconds / 60), math.floor(seconds / 3600)
	if seconds < 3600 then return format("%d m %02d s", minutes, seconds % 60) end
	if seconds < 2 * 86400 then return format("%d h %02d m", hours, minutes % 60) end
	return format("%d d %d h", math.floor(hours / 24), hours % 24)
end

-- "Today", "Yesterday" or "3 Dec" for a day of the data (UTC).
local function relativeDay(day)
	if day == date("!%Y-%m-%d", time()) then return "Today" end
	if day == date("!%Y-%m-%d", time() - 86400) then return "Yesterday" end
	return ns.chart.dayName(day).short
end

local function latest(entry)
	if not entry then return nil end
	for i = entry.n, 1, -1 do
		if entry.values[i] then return entry.values[i], i end
	end
end

-- An item's name, quality colour and icon. The client does not know the name
-- until it has loaded the item, which asking for it starts: until then the
-- English name of the data stands in. With fromData the client is not asked,
-- for the search results, which change at every key.
local function itemInfo(itemId, fromData)
	local name, quality, icon, _
	if not fromData then
		name, _, quality, _, _, _, _, _, _, icon = ns.getItemInfo(itemId)
	end
	name = name or ns.items.name(itemId)
	quality = quality or ns.items.quality(itemId)
	if not icon then
		local getIcon = C_Item and C_Item.GetItemIconByID or GetItemIcon
		icon = getIcon and getIcon(itemId) or nil
	end
	local color = quality and ITEM_QUALITY_COLORS and ITEM_QUALITY_COLORS[quality]
	return name, color and { color.r, color.g, color.b } or WHITE, icon
end

--------------------------------------------------------------------------
-- Small parts

local function fill(frame, layer, r, g, b, a)
	local texture = frame:CreateTexture(nil, layer)
	texture:SetAllPoints()
	texture:SetColorTexture(r, g, b, a)
	return texture
end

-- A one-pixel frame around a frame, as { top, bottom, left, right }.
local function outline(frame, r, g, b, a)
	local edges = {}
	for i, points in ipairs({ { "TOPLEFT", "TOPRIGHT" }, { "BOTTOMLEFT", "BOTTOMRIGHT" },
		{ "TOPLEFT", "BOTTOMLEFT" }, { "TOPRIGHT", "BOTTOMRIGHT" } }) do
		local edge = frame:CreateTexture(nil, "BORDER")
		edge:SetColorTexture(r, g, b, a)
		edge:SetPoint(points[1])
		edge:SetPoint(points[2])
		if i <= 2 then edge:SetHeight(1) else edge:SetWidth(1) end
		edges[i] = edge
	end
	return edges
end

local function text(parent, font, justify)
	local t = parent:CreateFontString(nil, "OVERLAY", font)
	t:SetJustifyH(justify or "LEFT")
	if t.SetWordWrap then t:SetWordWrap(false) end
	return t
end

-- A flat button, for the rows of choices: one of each row is selected.
local function flatButton(parent, label, width, height, onClick)
	local button = CreateFrame("Button", nil, parent)
	button.back = fill(button, "BACKGROUND", 0.14, 0.11, 0.07, 0.9)
	button.edges = outline(button, 0.3, 0.24, 0.15, 1)
	fill(button, "HIGHLIGHT", 1, 1, 1, 0.07)
	button.label = text(button, "GameFontNormalSmall", "CENTER")
	button.label:SetPoint("CENTER")
	button.label:SetText(label)
	button:SetSize(width or (tonumber((button.label:GetStringWidth())) or 40) + 16, height)
	button:SetScript("OnClick", onClick)
	button.setSelected = function(on)
		button.selected = on
		button.back:SetColorTexture(on and 0.3 or 0.14, on and 0.23 or 0.11, on and 0.12 or 0.07, 0.9)
		local color = on and GOLD or GRAY
		button.label:SetTextColor(color[1], color[2], color[3])
	end
	button.setSelected(false)
	return button
end

--------------------------------------------------------------------------
-- The age of the prices

-- The text, colour and explanation of the pill for the prices on screen: the
-- newest scan in the data. A release comes out daily, so data older than a
-- day and some hours has an update waiting.
local function pillState()
	local last = ns.prices.lastScan()
	if not last then return nil end
	local age = time() - last
	local textNow = "Prices " .. ageText(age) .. " old"
	local pack = ns.prices.pack() or "the data pack"
	if age > STALE_AGE then
		return textNow .. ", update the data", RED, "A data pack with newer prices comes out every day. Update " .. pack .. " to get it."
	elseif age > FRESH_AGE then
		return textNow .. ", newer prices out", AMBER, "A data pack with newer prices is out. Update " .. pack .. " to get it."
	end
	return textNow, WHITE, "The next data pack comes out about an hour after midnight UTC."
end

local function createPill(parent)
	local pill = CreateFrame("Frame", nil, parent)
	pill:SetHeight(20)
	pill.back = fill(pill, "BACKGROUND", 0.12, 0.1, 0.07, 0.95)
	pill.edges = outline(pill, 0.3, 0.25, 0.18, 1)
	pill.label = text(pill, "GameFontHighlightSmall", "CENTER")
	pill.label:SetPoint("CENTER")
	pill:EnableMouse(true)
	pill:SetScript("OnEnter", function(self)
		local last = ns.prices.lastScan()
		if not last then return end
		GameTooltip:SetOwner(self, "ANCHOR_BOTTOMRIGHT")
		GameTooltip:AddLine("Newest scan in the data pack")
		GameTooltip:AddLine(date("%d %b %H:%M", last), 1, 1, 1)
		if self.help then GameTooltip:AddLine(self.help, 0.6, 0.6, 0.6, true) end
		GameTooltip:Show()
	end)
	pill:SetScript("OnLeave", GameTooltip_Hide)
	pill.update = function()
		local label, color, help = pillState()
		pill:SetShown(label ~= nil)
		if not label then return end
		pill.help = help
		pill.label:SetText(label)
		pill.label:SetTextColor(color[1], color[2], color[3])
		for _, edge in ipairs(pill.edges) do
			edge:SetColorTexture(color[1], color[2], color[3], color == WHITE and 0.25 or 0.55)
		end
		pill:SetWidth((tonumber((pill.label:GetStringWidth())) or 120) + 20)
	end
	return pill
end

--------------------------------------------------------------------------
-- The watchlist and the recent items

local function indexOf(list, value)
	for i, v in ipairs(list) do
		if v == value then return i end
	end
end

local function remember(itemId)
	local at = indexOf(db.recent, itemId)
	if at then table.remove(db.recent, at) end
	table.insert(db.recent, 1, itemId)
	while #db.recent > MAX_RECENT do
		table.remove(db.recent)
	end
end

local drawItem, drawRail

local function onRowEnter(row)
	GameTooltip:SetOwner(row, "ANCHOR_RIGHT")
	if GameTooltip.SetHyperlink then GameTooltip:SetHyperlink("item:" .. row.itemId) end
	if row.kind ~= "result" then
		GameTooltip:AddLine("Right-click to remove it from the list", 0.6, 0.6, 0.6)
	end
	GameTooltip:Show()
end

local function createRow(rail)
	local row = CreateFrame("Button", nil, rail)
	row:SetSize(RAIL_WIDTH - 2 * PAD, ROW_HEIGHT - 2)
	row.selected = fill(row, "BACKGROUND", 1, 0.82, 0, 0.12)
	fill(row, "HIGHLIGHT", 1, 1, 1, 0.06)
	-- Marks the search result that Enter opens.
	row.cursor = row:CreateTexture(nil, "ARTWORK")
	row.cursor:SetColorTexture(1, 0.82, 0, 0.9)
	row.cursor:SetPoint("TOPLEFT")
	row.cursor:SetPoint("BOTTOMLEFT")
	row.cursor:SetWidth(2)
	row.icon = row:CreateTexture(nil, "ARTWORK")
	row.icon:SetSize(22, 22)
	row.icon:SetPoint("LEFT", 3, 0)
	row.name = text(row, "GameFontHighlightSmall")
	row.name:SetPoint("TOPLEFT", 30, -3)
	row.name:SetWidth(RAIL_WIDTH - 2 * PAD - 34)
	row.price = text(row, "GameFontDisableSmall")
	row.price:SetPoint("BOTTOMLEFT", 30, 4)
	row.trend = text(row, "GameFontDisableSmall", "RIGHT")
	row.trend:SetPoint("BOTTOMRIGHT", -4, 4)
	if row.RegisterForClicks then row:RegisterForClicks("LeftButtonUp", "RightButtonUp") end
	row:SetScript("OnClick", function(self, button)
		if button ~= "RightButton" then
			rail.search:ClearFocus()
			ns.window.showItem(self.itemId)
		elseif self.kind ~= "result" then
			local list = self.kind == "watch" and db.watch or db.recent
			local at = indexOf(list, self.itemId)
			if at then table.remove(list, at) end
			drawRail()
		end
	end)
	row:SetScript("OnEnter", onRowEnter)
	row:SetScript("OnLeave", GameTooltip_Hide)
	return row
end

-- What the search box finds: up to MAX_RESULTS item ids and the number of
-- items that match. Nil while the box is empty, and without names in the data.
local function searchResults()
	local entry = strtrim(window.rail.search:GetText() or "")
	if entry == "" or not ns.items.searchable() then return nil end
	local linked = tonumber(entry:match("item:(%d+)"))
	if linked then return { linked }, 1 end
	return ns.items.search(entry, MAX_RESULTS)
end

local function clamp(value, low, high)
	return math.min(math.max(value, low), math.max(high, low))
end

-- The list below the search box: what the box finds while it has text,
-- otherwise the watchlist and the recent items.
drawRail = function()
	local rail = window.rail
	local house = state.house or ns.house.key()
	local used, y = 0, -(PAD + 26)
	local room = rail:GetHeight() - PAD
	local function place(header)
		header:ClearAllPoints()
		header:SetPoint("TOPLEFT", PAD, y - 2)
		header:Show()
		y = y - 18
	end
	-- kind: "watch", "recent" or "result".
	local function add(itemId, kind, marked)
		used = used + 1
		local row = rail.rows[used]
		if not row then
			row = createRow(rail)
			rail.rows[used] = row
		end
		row.itemId, row.kind = itemId, kind
		local name, color, icon = itemInfo(itemId, kind == "result")
		row.icon:SetTexture(icon or "Interface\\Icons\\INV_Misc_QuestionMark")
		row.name:SetText(name or ("Item " .. itemId))
		row.name:SetTextColor(color[1], color[2], color[3])
		local low = latest(ns.prices.series(itemId, "low", house)) or latest(ns.prices.series(itemId, "median", house))
		row.price:SetText(low and ns.shortMoney(low) or "No prices")
		local stats = ns.prices.stats(itemId, house)
		local direction = stats and SIGNAL_PRICE[stats["market.signal"] or ""]
		row.trend:SetText(direction == 1 and ARROW_UP or direction == -1 and ARROW_DOWN or "")
		row.selected:SetShown(itemId == state.itemId)
		row.cursor:SetShown(marked == true)
		row:ClearAllPoints()
		row:SetPoint("TOPLEFT", PAD, y)
		row:Show()
		y = y - ROW_HEIGHT
	end
	local function list(header, items, kind, skip)
		local shown = 0
		for _, itemId in ipairs(items) do
			if not (skip and indexOf(skip, itemId)) and -y + (shown == 0 and 18 or 0) + ROW_HEIGHT <= room then
				if shown == 0 then place(header) end
				shown = shown + 1
				add(itemId, kind)
			end
		end
		if shown > 0 then y = y - 6 end
	end

	rail.watchHeader:Hide()
	rail.recentHeader:Hide()
	rail.resultHeader:Hide()
	local results, count = searchResults()
	rail.results = results
	if results then
		-- The list scrolls to keep the marked item in sight.
		local rows = math.floor((room + y - 18) / ROW_HEIGHT)
		rail.resultRows = rows
		state.pick = clamp(state.pick or 1, 1, #results)
		local first = clamp(state.first or 1, 1, #results - rows + 1)
		first = clamp(first, state.pick - rows + 1, state.pick)
		state.first = first
		local last = math.min(first + rows - 1, #results)
		rail.resultHeader:SetText(count == 0 and "No item has that in its name"
			or count > rows and format("%d-%d of %d items", first, last, count)
			or count == 1 and "1 item" or count .. " items")
		place(rail.resultHeader)
		for i = first, last do
			add(results[i], "result", i == state.pick)
		end
	else
		list(rail.watchHeader, db.watch, "watch")
		list(rail.recentHeader, db.recent, "recent", db.watch)
	end
	for i = used + 1, #rail.rows do
		rail.rows[i]:Hide()
	end
	rail.hint:SetShown(used == 0 and not results)
end

-- The item an entry in the search box names when the list has none for it:
-- a link, an id, or a name that the client knows, which it does for items it
-- has loaded.
local function findItem(entry)
	local itemId = tonumber(entry:match("item:(%d+)") or entry:match("^%s*(%d+)%s*$"))
	if itemId then return itemId end
	local _, link = ns.getItemInfo(entry)
	return link and tonumber(link:match("item:(%d+)")) or nil
end

local function createRail(page)
	local rail = CreateFrame("Frame", nil, page)
	rail:SetPoint("TOPLEFT", EDGE, -TOP)
	rail:SetSize(RAIL_WIDTH, HEIGHT - TOP - EDGE)
	fill(rail, "BACKGROUND", 0, 0, 0, 0.35)
	rail.rows = {}

	local search = CreateFrame("EditBox", nil, rail, "InputBoxTemplate")
	search:SetSize(RAIL_WIDTH - 2 * PAD - 6 - 22, 20)
	search:SetPoint("TOPLEFT", PAD + 6, -PAD)
	search:SetAutoFocus(false)
	search.hint = text(search, "GameFontDisableSmall")
	search.hint:SetPoint("LEFT", 2, 0)
	search.hint:SetText("Name, id or shift-click")
	rail.clear = flatButton(rail, "x", 18, 20, function()
		search:SetText("")
		search:ClearFocus()
	end)
	rail.clear:SetPoint("TOPRIGHT", -PAD, -PAD)
	rail.clear:Hide()
	-- The list follows the text at every key. Enter opens the marked item of
	-- the list and gives the keyboard back to the game.
	search:SetScript("OnTextChanged", function(self)
		local empty = (self:GetText() or "") == ""
		self.hint:SetShown(empty)
		rail.clear:SetShown(not empty)
		state.pick, state.first = 1, 1
		if window then drawRail() end
	end)
	search:SetScript("OnEnterPressed", function(self)
		local entry = strtrim(self:GetText() or "")
		local itemId = entry ~= "" and (rail.results and rail.results[state.pick or 1] or findItem(entry)) or nil
		if itemId then
			-- Without names in the data there is no list to keep.
			if not rail.results then self:SetText("") end
			self:ClearFocus()
			ns.window.showItem(itemId)
		elseif entry == "" then
			self:ClearFocus()
		elseif not rail.results then
			ns.say("The game does not know an item named \"%s\" yet. Shift-click the item, or type its id.", entry)
		end
	end)
	search:SetScript("OnEscapePressed", function(self)
		self:SetText("")
		self:ClearFocus()
	end)
	-- Up and down move the mark, where the client tells of the arrow keys.
	if search.HasScript and search:HasScript("OnArrowPressed") then
		if search.SetAltArrowKeyMode then search:SetAltArrowKeyMode(false) end
		search:SetScript("OnArrowPressed", function(_, key)
			local step = key == "UP" and -1 or key == "DOWN" and 1
			if not step or not rail.results then return end
			state.pick = (state.pick or 1) + step
			drawRail()
		end)
	end
	rail.search = search
	-- The mouse wheel scrolls the results, and takes the mark along.
	if rail.EnableMouseWheel then
		rail:EnableMouseWheel(true)
		rail:SetScript("OnMouseWheel", function(_, delta)
			if not rail.results then return end
			local rows = rail.resultRows or 1
			state.first = clamp((state.first or 1) - delta * 3, 1, #rail.results - rows + 1)
			state.pick = clamp(state.pick or 1, state.first, state.first + rows - 1)
			drawRail()
		end)
	end

	rail.resultHeader = text(rail, "GameFontNormalSmall")
	rail.watchHeader = text(rail, "GameFontNormalSmall")
	rail.watchHeader:SetText("Watchlist")
	rail.recentHeader = text(rail, "GameFontNormalSmall")
	rail.recentHeader:SetText("Recent")
	rail.hint = text(rail, "GameFontDisableSmall")
	rail.hint:SetPoint("TOPLEFT", PAD, -(PAD + 30))
	rail.hint:SetWidth(RAIL_WIDTH - 2 * PAD)
	if rail.hint.SetWordWrap then rail.hint:SetWordWrap(true) end
	rail.hint:SetText("The items you look at are listed here.")
	return rail
end

--------------------------------------------------------------------------
-- The item

local function createTile(parent, primary)
	local tile = CreateFrame("Frame", nil, parent)
	fill(tile, "BACKGROUND", 0, 0, 0, 0.45)
	if primary then
		outline(tile, 0.77, 0.59, 0.12, 0.6)
	else
		outline(tile, 0.3, 0.25, 0.18, 0.6)
	end
	tile.label = text(tile, "GameFontNormalSmall")
	tile.label:SetPoint("TOPLEFT", 8, -7)
	tile.value = text(tile, "GameFontHighlightLarge")
	tile.value:SetPoint("TOPLEFT", 8, -22)
	tile.sub = text(tile, "GameFontDisableSmall")
	tile.sub:SetPoint("BOTTOMLEFT", 8, 6)
	tile.sub:SetPoint("BOTTOMRIGHT", -6, 6)
	tile:EnableMouse(true)
	tile:SetScript("OnEnter", function(self)
		if not self.help then return end
		GameTooltip:SetOwner(self, "ANCHOR_BOTTOM")
		GameTooltip:AddLine(self.title or "")
		GameTooltip:AddLine(self.help, 1, 1, 1, true)
		GameTooltip:Show()
	end)
	tile:SetScript("OnLeave", GameTooltip_Hide)
	tile.set = function(label, value, sub, title, help)
		tile.label:SetText(label)
		tile.value:SetText(value or "-")
		tile.sub:SetText(sub or "")
		tile.title, tile.help = title, help
	end
	return tile
end

-- { swatch width, swatch height, colour, text } per series of the chart.
local function legendEntries(spec)
	local colors = ns.chart.COLORS
	local entries = {}
	for _, line in ipairs(spec.lines) do
		entries[#entries + 1] = { 14, 2, { line.color[1], line.color[2], line.color[3], 1 }, line.name }
	end
	if spec.band then
		entries[#entries + 1] = { 14, 8, { colors.low[1], colors.low[2], colors.low[3], 0.3 }, "Usual lowest" }
	end
	if spec.bars then
		entries[#entries + 1] = { 7, 8, { colors.sale[1], colors.sale[2], colors.sale[3], 0.55 }, "Sold" }
	end
	return entries
end

local function drawLegend(main, spec)
	local entries = spec and legendEntries(spec) or {}
	local x = 0
	for i, entry in ipairs(entries) do
		local item = main.legend[i]
		if not item then
			item = { swatch = main.chartHead:CreateTexture(nil, "ARTWORK"), label = text(main.chartHead, "GameFontDisableSmall") }
			main.legend[i] = item
		end
		item.swatch:ClearAllPoints()
		item.swatch:SetPoint("LEFT", main.chartHead, "LEFT", x, 0)
		item.swatch:SetSize(entry[1], entry[2])
		item.swatch:SetColorTexture(entry[3][1], entry[3][2], entry[3][3], entry[3][4])
		item.swatch:Show()
		item.label:ClearAllPoints()
		item.label:SetPoint("LEFT", main.chartHead, "LEFT", x + entry[1] + 5, 0)
		item.label:SetText(entry[4])
		item.label:Show()
		x = x + entry[1] + 5 + (tonumber((item.label:GetStringWidth())) or 60) + 14
	end
	for i = #entries + 1, #main.legend do
		main.legend[i].swatch:Hide()
		main.legend[i].label:Hide()
	end
end

-- The sentence that puts the latest lowest listing against its history, or
-- nil: without statistics, and in a thin market, where one listing is the price.
local function verdictText(low, stats)
	local ref, index = latest(low)
	local usual = stats and stats["low.median"]
	if not ref or not usual or usual <= 0 or stats["market.signal"] == "thin" then return nil end
	local change = ref / usual - 1
	local cheaper, days = 0, 0
	for i = 1, low.n do
		local value = low.values[i]
		if value then
			days = days + 1
			if value > ref then cheaper = cheaper + 1 end
		end
	end
	local day = relativeDay(ns.prices.days()[index])
	local what = (day == "Today" or day == "Yesterday") and day .. "'s lowest" or "The lowest on " .. day
	local color = stats["low.p25"] and ref < stats["low.p25"] and GREEN
		or stats["low.p75"] and ref > stats["low.p75"] and AMBER or GRAY
	local percent = percentText(change)
	local where = percent == "0%" and "at the usual lowest"
		or percent:sub(2) .. (change < 0 and " below" or " above") .. " the usual lowest"
	return format("%s%s|r  %s is %s, cheaper than %d of the last %d days.", hex(color), percent, what, where, cheaper, days)
end

local function createMain(page)
	local main = CreateFrame("Frame", nil, page)
	main:SetPoint("TOPLEFT", EDGE + RAIL_WIDTH + 6, -TOP)
	main:SetSize(WIDTH - 2 * EDGE - RAIL_WIDTH - 6, HEIGHT - TOP - EDGE)
	fill(main, "BACKGROUND", 0, 0, 0, 0.35)
	local inner = main:GetWidth() - 2 * PAD
	main.inner = inner

	main.empty = text(main, "GameFontDisable", "CENTER")
	main.empty:SetPoint("CENTER")
	main.empty:SetWidth(inner - 40)
	if main.empty.SetWordWrap then main.empty:SetWordWrap(true) end

	-- Everything below is hidden while no item is shown.
	local body = CreateFrame("Frame", nil, main)
	body:SetAllPoints()
	main.body = body

	main.icon = body:CreateTexture(nil, "ARTWORK")
	main.icon:SetSize(36, 36)
	main.icon:SetPoint("TOPLEFT", PAD, -PAD)
	main.name = text(body, "GameFontNormalLarge")
	main.name:SetPoint("TOPLEFT", PAD + 44, -PAD)
	main.pill = createPill(body)
	main.pill:SetPoint("TOPRIGHT", -PAD, -PAD + 1)

	main.houses = {}
	for i = 1, 3 do
		local button = flatButton(body, "", 76, 18, function(self)
			state.house = self.key ~= ns.house.key() and self.key or nil
			ns.window.refresh()
		end)
		button:SetPoint("TOPLEFT", PAD + 44 + (i - 1) * 78, -PAD - 21)
		main.houses[i] = button
	end
	main.rules = text(body, "GameFontDisableSmall")
	main.watch = flatButton(body, "Watch", 70, 18, function()
		local at = indexOf(db.watch, state.itemId)
		if at then
			table.remove(db.watch, at)
		else
			db.watch[#db.watch + 1] = state.itemId
		end
		ns.window.refresh()
	end)
	main.watch:SetPoint("TOPRIGHT", -PAD, -PAD - 21)

	main.tiles = {}
	local tileWidth = (inner - 3 * 6) / 4
	for i = 1, 4 do
		local tile = createTile(body, i == 1)
		tile:SetSize(tileWidth, TILE_HEIGHT)
		tile:SetPoint("TOPLEFT", PAD + (i - 1) * (tileWidth + 6), -PAD - 48)
		main.tiles[i] = tile
	end
	-- The market signal is a phrase, not a number: smaller, on up to two lines.
	local signal = main.tiles[4].value
	if GameFontHighlight then signal:SetFontObject(GameFontHighlight) end
	signal:SetWidth(tileWidth - 14)
	if signal.SetWordWrap then signal:SetWordWrap(true) end

	main.verdict = text(body, "GameFontHighlightSmall")
	main.verdict:SetPoint("TOPLEFT", PAD, -PAD - 48 - TILE_HEIGHT - 8)
	main.verdict:SetWidth(inner)
	if main.verdict.SetWordWrap then main.verdict:SetWordWrap(true) end

	local headTop = PAD + 48 + TILE_HEIGHT + 8 + 30
	main.chartHead = CreateFrame("Frame", nil, body)
	main.chartHead:SetPoint("TOPLEFT", PAD, -headTop)
	main.chartHead:SetSize(inner, 18)
	main.legend = {}
	main.ranges = {}
	main.chart = ns.chart.create(body)
	main.chart:SetPoint("BOTTOMLEFT", PAD, PAD)
	main.chartHeight = main:GetHeight() - headTop - 18 - 6 - PAD
	return main
end

-- The choices of days for the chart: the last week, every day of the data,
-- and in a development build one price per scan.
local function drawRanges(main, spec)
	local options = { { 7, "7 days" }, { nil, #ns.prices.days() .. " days" } }
	if ns.prices.hasScans() then options[3] = { "scans", "Per scan" } end
	local current = spec.perScan and "scans" or db.chartRange ~= "scans" and db.chartRange or nil
	local right = 0
	for i = #options, 1, -1 do
		local option = options[i]
		local button = main.ranges[i]
		if not button then
			button = flatButton(main.chartHead, option[2], nil, 18, function(self)
				db.chartRange = self.range
				ns.window.refresh()
			end)
			main.ranges[i] = button
		end
		button.range = option[1]
		button.label:SetText(option[2])
		button:SetWidth((tonumber((button.label:GetStringWidth())) or 40) + 14)
		button:ClearAllPoints()
		button:SetPoint("RIGHT", main.chartHead, "RIGHT", -right, 0)
		button.setSelected(option[1] == current)
		button:Show()
		right = right + button:GetWidth() + 2
	end
end

drawItem = function()
	local main = window.main
	local itemId = state.itemId
	local loaded = ns.prices.loaded()
	main.body:SetShown(loaded and itemId ~= nil)
	main.empty:SetShown(not (loaded and itemId))
	if not loaded then
		main.empty:SetText(ns.prices.problem() or "No price data is loaded.")
		return
	elseif not itemId then
		main.empty:SetText("Type an item's name or id at the left, shift-click an item, or point at one and press the key set in the settings.")
		return
	end

	local house = state.house or ns.house.key()
	local name, color, icon = itemInfo(itemId)
	main.icon:SetTexture(icon or "Interface\\Icons\\INV_Misc_QuestionMark")
	main.name:SetText(name or ("Item " .. itemId))
	main.name:SetTextColor(color[1], color[2], color[3])
	main.pill.update()
	main.name:SetWidth(math.max(main.inner - 44 - main.pill:GetWidth() - 8, 60))

	local columns, rules = ns.house.columns()
	local x = PAD + 44
	for i, button in ipairs(main.houses) do
		local column = columns[i]
		button:SetShown(column ~= nil)
		if column then
			button.key = column.key
			button.label:SetText(column.label)
			button.setSelected(column.key == house)
			x = x + 78
		end
	end
	main.rules:ClearAllPoints()
	main.rules:SetPoint("TOPLEFT", x + 4, -PAD - 24)
	main.rules:SetText(rules)
	local watched = indexOf(db.watch, itemId) ~= nil
	main.watch.label:SetText(watched and "Watched" or "Watch")
	main.watch.setSelected(watched)

	local prices = ns.prices
	local low = prices.series(itemId, "low", house)
	local stats = prices.stats(itemId, house) or {}
	local lowNow, lowIndex = latest(low)
	if not lowNow then
		-- Data from before the lowest listing was recorded.
		low = prices.series(itemId, "median", house)
		lowNow, lowIndex = latest(low)
	end
	local day = lowIndex and relativeDay(prices.days()[lowIndex])

	local usual = stats["low.median"]
	if usual then
		main.tiles[1].set("Usual lowest", ns.shortMoney(usual), lowNow and (day .. " " .. ns.shortMoney(lowNow)),
			"Usual lowest", "The middle of the daily lowest listings in the data: on half of the days the cheapest auction cost less than this.")
	else
		main.tiles[1].set("Lowest listing", lowNow and ns.shortMoney(lowNow), day,
			"Lowest listing", "The typical cheapest auction of the day. There are too few days with listings for a usual price.")
	end
	local sale = stats["market.salePrice"]
	main.tiles[2].set("Sells for", sale and ns.shortMoney(sale), sale and "Median sale, 7 days" or "No sales seen",
		"Sells for", "The price at which half of the units sold in the last 7 days. Sales are estimated from auctions that disappeared between two scans before they could expire.")
	local perDay, stock = stats["market.soldPerDay"], stats["market.stockDays"]
	local stockText
	if stock then
		stockText = stock * 24 < 48 and format("Stock lasts %d h", math.max(math.floor(stock * 24 + 0.5), 1))
			or format("Stock lasts %d days", math.floor(stock + 0.5))
	end
	main.tiles[3].set("Sold per day", perDay and ("~" .. (perDay < 10 and tostring(perDay) or ns.chart.countText(perDay))), stockText,
		"Sold per day", "Estimated units sold per day in the last 7 days, and how long the listed stock lasts at that rate. Sales between two scans are missed and some cancelled auctions count as sold.")
	local signal = prices.signal(stats["market.signal"])
	local direction = SIGNAL_PRICE[stats["market.signal"] or ""]
	local changes = {}
	if stats["market.priceChange"] then changes[#changes + 1] = "Price " .. percentText(stats["market.priceChange"]) end
	if stats["market.salesChange"] then changes[#changes + 1] = "sales " .. percentText(stats["market.salesChange"]) end
	main.tiles[4].set("Market", signal and ((direction == 1 and ARROW_UP or direction == -1 and ARROW_DOWN or "") .. signal.label),
		#changes > 0 and table.concat(changes, ", ") or (signal and "" or "Too little data"),
		signal and signal.label, signal and (signal.text .. " The last 7 days are compared with the days before."))

	local verdict = low and verdictText(low, stats)
	main.verdict:SetText(verdict or "")

	local spec = ns.chart.itemSpec(itemId, house, db.chartRange)
		or { n = 0, lines = {}, labels = {}, emptyText = "This auction house has no price history for the item." }
	drawLegend(main, spec.n > 0 and spec or nil)
	drawRanges(main, spec)
	ns.chart.draw(main.chart, spec, main.inner, main.chartHeight)
end

--------------------------------------------------------------------------
-- The window

local TABS = { { "item", "Item" }, { "trades", "Trades" }, { "settings", "Settings" } }

local function selectTab(tab)
	state.tab = tab
	local f = window
	if tab == "trades" and not f.pages.trades then
		local page = CreateFrame("Frame", nil, f)
		page:SetAllPoints()
		page:Hide()
		ns.createTradesView(page, WIDTH, HEIGHT, -TOP - 2)
		f.pages.trades = page
	elseif tab == "settings" and not f.pages.settings then
		local page = CreateFrame("Frame", nil, f)
		page:SetAllPoints()
		page:Hide()
		page.settings = ns.createSettings(page, 12 - TOP)
		page.settings:Show()
		f.pages.settings = page
	end
	for key, page in pairs(f.pages) do
		page:SetShown(key == tab)
	end
	for _, button in ipairs(f.tabs) do
		button.setSelected(button.tab == tab)
	end
	if tab == "item" then
		drawItem()
		drawRail()
	elseif tab == "settings" then
		f.pages.settings.settings.refresh()
	end
end

local function createWindow()
	local f = CreateFrame("Frame", "AuctionLedgerWindow", UIParent, "BasicFrameTemplateWithInset")
	f:SetSize(WIDTH, HEIGHT)
	local at = db.window
	if type(at) == "table" and at[1] then
		f:SetPoint(at[1], UIParent, at[2] or at[1], tonumber(at[3]) or 0, tonumber(at[4]) or 0)
	else
		f:SetPoint("CENTER")
	end
	-- The strata of the game's own windows (auction house, bags): of those and
	-- this one, the window clicked last is in front.
	f:SetFrameStrata("MEDIUM")
	if f.SetToplevel then f:SetToplevel(true) end
	f:SetMovable(true)
	if f.SetClampedToScreen then f:SetClampedToScreen(true) end
	f:EnableMouse(true)
	f:RegisterForDrag("LeftButton")
	f:SetScript("OnDragStart", f.StartMoving)
	f:SetScript("OnDragStop", function(self)
		self:StopMovingOrSizing()
		local point, _, relativePoint, x, y = self:GetPoint(1)
		if point then db.window = { point, relativePoint, x, y } end
	end)
	table.insert(UISpecialFrames, "AuctionLedgerWindow")
	f.title = f:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
	f.title:SetPoint("TOP", 0, -5)
	f.title:SetText("Auction Ledger")

	local page = CreateFrame("Frame", nil, f)
	page:SetAllPoints()
	f.pages = { item = page }
	f.rail = createRail(page)
	f.main = createMain(page)

	-- The tabs hang below the window, as those of the auction house window do.
	f.tabs = {}
	for i, tab in ipairs(TABS) do
		local button = flatButton(f, tab[2], 84, 24, function(self) selectTab(self.tab) end)
		button.tab = tab[1]
		button:SetPoint("TOPLEFT", f, "BOTTOMLEFT", 12 + (i - 1) * 87, 1)
		f.tabs[i] = button
	end

	-- The age of the prices counts up, and item names arrive after they are asked for.
	local elapsed = 0
	f:SetScript("OnUpdate", function(_, seconds)
		elapsed = elapsed + (seconds or 0)
		if elapsed < 1 then return end
		elapsed = 0
		if state.tab ~= "item" then return end
		if f.dirty then
			f.dirty = false
			drawItem()
			drawRail()
		else
			f.main.pill.update()
		end
	end)
	f:RegisterEvent("GET_ITEM_INFO_RECEIVED")
	f:SetScript("OnEvent", function() f.dirty = true end)
	-- A house chosen to compare and a search are for one look at the window.
	f:SetScript("OnHide", function()
		state.house = nil
		f.rail.search:SetText("")
	end)
	f:Hide()
	return f
end

local function show(tab)
	if not db then return end
	window = window or createWindow()
	selectTab(tab or state.tab)
	window:Show()
	if window.Raise then window:Raise() end
end

ns.window = {
	-- tab: "item", "trades" or "settings"; default the one last shown.
	show = show,
	hide = function()
		if window then window:Hide() end
	end,
	-- Opens the window on a tab, or closes it if it already shows that tab.
	toggle = function(tab)
		if window and window:IsShown() and (not tab or state.tab == tab) then
			window:Hide()
		else
			show(tab)
		end
	end,
	showItem = function(itemId)
		if not db then return end
		state.itemId = itemId
		remember(itemId)
		show("item")
	end,
	-- Opens the window on the item that text names, or with text in the
	-- search box when several items or none have it in their name.
	search = function(text)
		if not db then return end
		local results, count = ns.items.search(text, 1)
		local name = results[1] and ns.items.name(results[1])
		if name and (count == 1 or name:lower() == strtrim(text):lower()) then
			ns.window.showItem(results[1])
			return
		end
		show("item")
		window.rail.search:SetText(text)
		window.rail.search:SetFocus()
	end,
	-- The item the window shows now, or nil.
	shownItem = function()
		return window and window:IsShown() and state.tab == "item" and state.itemId or nil
	end,
	-- Draws the Item tab again, after a change to what it shows.
	refresh = function()
		if window and window:IsShown() and state.tab == "item" then
			drawItem()
			drawRail()
		end
	end,
}

ns.onLogin[#ns.onLogin + 1] = function(saved)
	db = saved
	db.watch = db.watch or {}
	db.recent = db.recent or {}

	-- A shift-click on an item while the window is open shows it there, unless
	-- the link went into a chat message being typed. With the cursor in the
	-- search box, the item's name goes into the box as well.
	local lastLink, lastTime
	local function onLink(link)
		if not window or not window:IsShown() or type(link) ~= "string" then return end
		local chatBox = ChatFrameUtil and ChatFrameUtil.GetActiveWindow or ChatEdit_GetActiveWindow
		if chatBox and chatBox() then return end
		local itemId = tonumber(link:match("item:(%d+)"))
		if not itemId then return end
		-- Both of the functions hooked below may run for one click.
		local now = GetTime and GetTime() or 0
		if link == lastLink and now == lastTime then return end
		lastLink, lastTime = link, now
		local search = window.rail.search
		if state.tab == "item" and search.HasFocus and search:HasFocus() then
			local name = link:match("%[(.-)%]") or ns.items.name(itemId)
			if name then search:SetText(name) end
		end
		ns.window.showItem(itemId)
	end
	-- Newer clients put a link into chat with ChatFrameUtil.InsertLink and keep
	-- ChatEdit_InsertLink for addons, so the game's own clicks only run the first.
	if ChatFrameUtil and type(ChatFrameUtil.InsertLink) == "function" then
		hooksecurefunc(ChatFrameUtil, "InsertLink", onLink)
	end
	if type(ChatEdit_InsertLink) == "function" then
		hooksecurefunc("ChatEdit_InsertLink", onLink)
	end
end
