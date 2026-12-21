-- The chance to sell: a table in the sell view of the auction house that
-- tells, for a few prices, how likely an auction at that price sells out
-- within 2, 8 and 24 hours, the lengths an auction can have.
--
-- The sum is the collector's (collector/lib/sell.mjs), with the auctions the
-- auction house shows now:
--
--   queue  = the units that are cheaper, half of those at the same price,
--            and the units to post
--   ratio  = queue / the units the item usually sells in that time
--            ("market.soldPerDay" of the data pack)
--   chance = the share of auctions that sold at that ratio (curve), moved by
--            how the lowest price now compares with the usual lowest price
--            ("low.median", priceShift) and by how the item's auctions did in
--            this house over the last two weeks ("sell.2", "sell.8",
--            "sell.24", or the house's own shift)
--
-- The data pack has the numbers (Touchstone_Data.sell). An item has a table
-- if its auctions were followed in the house of the auctioneer: items that
-- come in variants, and items that are rarely posted, have none.
--
-- The table shows the price in the sell view, the lowest price, one copper
-- under it, and the highest prices that keep the chance for the chosen length
-- at 90, 75, 50 and 25 percent.
local _, ns = ...

local TARGET = 0.75          -- the chance the suggested price keeps
local STEPS = { 0.9, 0.5, 0.25 }
local ROW_HEIGHT, HEADER_HEIGHT, NOTE_HEIGHT = 16, 14, 20
local CELL_WIDTH, AHEAD_WIDTH, GAP = 42, 50, 2
local MAX_ROWS = 6
-- Cell colours by chance, from the highest band down: { least chance, r, g, b }.
local BANDS = {
	{ 0.90, 0.18, 0.42, 0.20 },
	{ 0.75, 0.36, 0.48, 0.16 },
	{ 0.60, 0.49, 0.43, 0.09 },
	{ 0.50, 0.60, 0.37, 0.11 },
	{ 0.25, 0.54, 0.25, 0.13 },
	{ 0, 0.35, 0.16, 0.16 },
}

local tables = {}            -- the tables made, to draw again when something changes
local hooked = {}            -- [sell frame] = true: its inputs are watched
local logs = setmetatable({}, { __mode = "k" })

local function logit(p) return math.log(p / (1 - p)) end
local function clamp(p) return math.min(0.99, math.max(0.01, p)) end

-- The share that sold at a ratio of queue over usual sales, for the length
-- with index window: between two ratios of model.ratios it is interpolated
-- on a logarithmic scale.
local function curveAt(model, window, ratio)
	local ratios, curve = model.ratios, model.curve[window]
	local log = logs[ratios]
	if not log then
		log = {}
		for i, r in ipairs(ratios) do log[i] = math.log(r) end
		logs[ratios] = log
	end
	if not (ratio > ratios[1]) then return curve[1] end
	local x = math.log(ratio)
	for i = 2, #ratios do
		if x <= log[i] then
			return curve[i - 1] + (x - log[i - 1]) / (log[i] - log[i - 1]) * (curve[i] - curve[i - 1])
		end
	end
	return curve[#curve]
end

-- What the data pack knows of the item in the auctioneer's house, or nil if
-- it tells no chance: { model, perDay, usual, shifts }.
local function known(itemId)
	local house = ns.live.connected()
	if type(house) ~= "number" then return nil end
	local model, houseShifts = ns.prices.sell(house)
	local stats = model and ns.prices.stats(itemId, house)
	local perDay = stats and tonumber(stats["market.soldPerDay"])
	if not perDay or perDay <= 0 then return nil end
	local shifts, followed = {}, false
	for window, hours in ipairs(model.hours) do
		local own = tonumber(stats["sell." .. hours])
		followed = followed or own ~= nil
		shifts[window] = own or houseShifts[window] or 0
	end
	if not followed then return nil end
	return { model = model, perDay = perDay, usual = tonumber(stats["low.median"]), shifts = shifts }
end

-- The units in a price list (ns.live.ladder) that sell before an auction at
-- price does: the cheaper ones and half of those at the same price. Nil if
-- the list was not read to that price.
local function unitsAhead(ladder, price)
	if not ladder then return 0 end
	local prices, units = ladder.prices, ladder.units
	if not ladder.full and #prices > 0 and price > prices[#prices] then return nil end
	local ahead = 0
	for i = 1, #prices do
		if prices[i] < price then
			ahead = ahead + units[i]
		elseif prices[i] == price then
			ahead = ahead + units[i] / 2
		else
			break
		end
	end
	return ahead
end

-- The chance per length for an auction of quantity units with `ahead` units
-- before it, and never lower for a longer auction than for a shorter one.
local function chances(item, ahead, lowest, price, quantity)
	local model = item.model
	local bin
	if item.usual and item.usual > 0 then
		local ratio = (lowest or price) / item.usual
		bin = 1
		while bin <= #model.priceEdges and ratio > model.priceEdges[bin] do bin = bin + 1 end
	end
	local out, best = {}, 0
	for window, hours in ipairs(model.hours) do
		local ratio = (ahead + quantity) / (item.perDay * hours / 24)
		local x = logit(clamp(curveAt(model, window, ratio))) + (bin and model.priceShift[window][bin] or 0) + item.shifts[window]
		best = math.max(best, 1 / (1 + math.exp(-x)))
		out[window] = best
	end
	return out
end

-- The rows for the table, at most maxRows, cheapest first, and the row with
-- the highest price that keeps the chance for the length `window` at TARGET,
-- or nil. typed is the price in the sell view, or nil.
local function pickRows(item, ladder, typed, quantity, window, maxRows)
	local lowest = ladder and ladder.prices[1]
	local picked, byPrice = {}, {}
	local function add(price, ahead)
		if not price or price <= 0 then return nil end
		local row = byPrice[price]
		if not row then
			ahead = ahead or unitsAhead(ladder, price)
			row = { price = price, ahead = ahead, chances = ahead and chances(item, ahead, lowest, price, quantity) or nil }
			byPrice[price] = row
		end
		if #picked < maxRows and not row.picked then
			row.picked = true
			picked[#picked + 1] = row
		end
		return row
	end

	-- The price of each auction that is there, with the units before it.
	local levels, below = {}, 0
	if ladder then
		for i, price in ipairs(ladder.prices) do
			levels[i] = { price = price, ahead = below + ladder.units[i] / 2 }
			levels[i].chances = chances(item, levels[i].ahead, lowest, price, quantity)
			below = below + ladder.units[i]
		end
	end
	-- The highest of them that keeps the chance for the length at `least`.
	local function highest(least)
		local found
		for _, level in ipairs(levels) do
			if level.chances[window] >= least then found = level else break end
		end
		return found
	end

	local typedRow = typed and add(typed)
	if typedRow then typedRow.typed = true end
	if lowest then add(lowest, levels[1].ahead) end
	local target = highest(TARGET)
	local best = target and add(target.price, target.ahead)
	if lowest and lowest > 1 then
		local under = add(lowest - 1, 0)
		if not best and under.chances[window] >= TARGET then best = under end
	end
	for _, least in ipairs(STEPS) do
		local level = highest(least)
		if level then add(level.price, level.ahead) end
	end
	for _, level in ipairs(levels) do
		if #picked >= maxRows then break end
		add(level.price, level.ahead)
	end
	table.sort(picked, function(a, b) return a.price < b.price end)
	return picked, best
end

local function bandColor(chance)
	for _, band in ipairs(BANDS) do
		if chance >= band[1] then return band[2], band[3], band[4] end
	end
end

local function unitsText(units)
	units = math.floor(units + 0.5)
	if units >= 10000 then return format("%.0fk", units / 1000) end
	if units >= 1000 then return format("%.1fk", units / 1000) end
	return tostring(units)
end

-- What the sell view asks for: the price, the quantity and the index of the
-- length. sell is the game's sell frame, or true for a sell view that cannot
-- be read: then the price is unknown, the quantity is what the bags hold and
-- the length is the one last chosen in the game's own sell view.
local function asked(sell, itemId)
	local price, quantity, window
	if type(sell) == "table" then
		local ok, value = pcall(function() return sell.PriceInput:GetAmount() end)
		price = ok and tonumber(value) or nil
		ok, value = pcall(sell.GetQuantity, sell)
		quantity = ok and tonumber(value) or nil
		ok, value = pcall(sell.GetDuration, sell)
		window = ok and tonumber(value) or nil
	else
		local count = C_Item and C_Item.GetItemCount or GetItemCount
		local ok, value = pcall(count, itemId)
		quantity = ok and tonumber(value) or nil
		window = GetCVar and tonumber(GetCVar("auctionHouseDurationDropdown")) or nil
	end
	if price and price <= 0 then price = nil end
	return price, math.max(quantity or 1, 1), window
end

local draw

local function redrawAll(itemId)
	for _, t in ipairs(tables) do
		if t:IsVisible() and t.itemId and (itemId == nil or itemId == t.itemId) then
			draw(t, t.itemId, t.sell, t.width, t.maxHeight, t.noteInset)
		end
	end
end

-- Draws the tables again when the price, the quantity or the length changes
-- in a sell frame.
local function watch(sell)
	if type(sell) ~= "table" or hooked[sell] then return end
	hooked[sell] = true
	for _, method in ipairs({ "UpdatePostState", "OnDurationUpdated" }) do
		if type(sell[method]) == "function" then
			hooksecurefunc(sell, method, function() redrawAll() end)
		end
	end
end

local function createRow(t, index)
	local row = CreateFrame("Button", nil, t)
	row:SetHeight(ROW_HEIGHT)
	row.mark = row:CreateTexture(nil, "BACKGROUND")
	row.mark:SetAllPoints()
	row.mark:SetColorTexture(1, 1, 1, 0.08)
	local highlight = row:CreateTexture(nil, "HIGHLIGHT")
	highlight:SetAllPoints()
	highlight:SetColorTexture(1, 1, 1, 0.12)
	row.price = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
	row.price:SetPoint("LEFT", 3, 0)
	row.price:SetJustifyH("LEFT")
	row.ahead = row:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
	row.ahead:SetJustifyH("RIGHT")
	row.cells = {}
	for window = 1, 3 do
		local cell = { fill = row:CreateTexture(nil, "ARTWORK"), text = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall") }
		cell.fill:SetSize(CELL_WIDTH - GAP, ROW_HEIGHT - GAP)
		cell.text:SetPoint("CENTER", cell.fill, "CENTER")
		row.cells[window] = cell
	end
	row:SetScript("OnEnter", function(self)
		if not self.value then return end
		GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
		GameTooltip:SetText(ns.formatMoney(self.value) .. " each", 1, 1, 1)
		if self.aheadUnits then
			GameTooltip:AddLine(format("%s units sell before yours at this price.", unitsText(self.aheadUnits)), nil, nil, nil, true)
		else
			GameTooltip:AddLine("The auction house has not sent the auctions up to this price.", nil, nil, nil, true)
		end
		GameTooltip:Show()
	end)
	row:SetScript("OnLeave", GameTooltip_Hide)
	t.rows[index] = row
	return row
end

local function create(parent)
	local t = CreateFrame("Frame", nil, parent)
	t.rows = {}
	t.heads = {}
	for i = 1, 5 do
		t.heads[i] = t:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
	end
	t.heads[1]:SetText("Price each")
	t.heads[2]:SetText("Ahead")
	t.note = t:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
	t.note:SetJustifyH("LEFT")
	t.note:SetJustifyV("MIDDLE")
	if t.note.SetWordWrap then t.note:SetWordWrap(false) end
	tables[#tables + 1] = t
	return t
end

-- The x offset of the column of a length, from the left of a table as wide as width.
local function cellLeft(width, window)
	return width - (4 - window) * CELL_WIDTH + GAP
end

-- Draws the table of an item in a frame made by create, at most maxHeight
-- high, and returns the height it takes. noteInset keeps the right end of the
-- line below the rows free, for a button of the view.
draw = function(t, itemId, sell, width, maxHeight, noteInset)
	t.itemId, t.sell, t.width, t.maxHeight, t.noteInset = itemId, sell, width, maxHeight, noteInset
	watch(sell)
	local item = known(itemId)
	local ladder = ns.live.ladder(itemId)
	local typed, quantity, window = asked(sell, itemId)
	local hours = item and item.model.hours or {}
	if not window or not hours[window] then window = math.min(2, math.max(#hours, 1)) end

	local maxRows = math.max(math.min(math.floor((maxHeight - HEADER_HEIGHT - NOTE_HEIGHT) / ROW_HEIGHT), MAX_ROWS), 1)
	local rows, best = {}, nil
	if item and ladder then
		rows, best = pickRows(item, ladder, typed, quantity, window, maxRows)
	end

	t.heads[1]:ClearAllPoints()
	t.heads[1]:SetPoint("TOPLEFT", 3, 0)
	t.heads[2]:ClearAllPoints()
	t.heads[2]:SetPoint("TOPRIGHT", t, "TOPLEFT", cellLeft(width, 1) - 6, 0)
	for i = 1, 3 do
		local head = t.heads[i + 2]
		head:SetText(hours[i] and (hours[i] .. " h") or "")
		head:ClearAllPoints()
		head:SetPoint("TOP", t, "TOPLEFT", cellLeft(width, i) + (CELL_WIDTH - GAP) / 2, 0)
		-- The length chosen in the sell view stands out.
		if i == window then head:SetTextColor(1, 0.82, 0) else head:SetTextColor(0.5, 0.5, 0.5) end
	end
	for _, head in ipairs(t.heads) do head:SetShown(#rows > 0) end

	for i = 1, math.max(#rows, #t.rows) do
		local row = t.rows[i] or createRow(t, i)
		local data = rows[i]
		row:SetShown(data ~= nil)
		if data then
			row:ClearAllPoints()
			row:SetPoint("TOPLEFT", 0, -HEADER_HEIGHT - (i - 1) * ROW_HEIGHT)
			row:SetWidth(width)
			row.value, row.aheadUnits = data.price, data.ahead
			row.mark:SetShown(data.typed == true)
			row.price:SetText(ns.formatMoney(data.price))
			row.ahead:ClearAllPoints()
			row.ahead:SetPoint("RIGHT", row, "LEFT", cellLeft(width, 1) - 6, 0)
			row.ahead:SetText(data.ahead and unitsText(data.ahead) or "?")
			for w, cell in ipairs(row.cells) do
				local chance = data.chances and data.chances[w]
				cell.fill:ClearAllPoints()
				cell.fill:SetPoint("LEFT", row, "LEFT", cellLeft(width, w), 0)
				cell.fill:SetShown(hours[w] ~= nil)
				cell.text:SetShown(hours[w] ~= nil)
				if chance then
					cell.fill:SetColorTexture(bandColor(chance))
					cell.text:SetText(format("%d%%", math.floor(chance * 100 + 0.5)))
				else
					cell.fill:SetColorTexture(0.2, 0.2, 0.2)
					cell.text:SetText("?")
				end
				-- The other lengths step back.
				local alpha = w == window and 1 or 0.6
				cell.fill:SetAlpha(alpha)
				cell.text:SetAlpha(w == window and 1 or 0.8)
			end
		end
	end

	local note
	if not item then
		note = "No chance to sell is known for this item."
	elseif not ladder then
		note = "Reading the auctions..."
	elseif #ladder.prices == 0 then
		note = "No other auctions of this item."
	elseif best then
		note = format("Up to %s keeps %d%% in %d h", ns.formatMoney(best.price), TARGET * 100, hours[window])
	else
		note = format("No price keeps %d%% in %d h", TARGET * 100, hours[window])
	end
	if item and type(sell) ~= "table" and quantity > 1 then
		note = note .. format(" (for %s)", unitsText(quantity))
	end
	local height = (#rows > 0 and HEADER_HEIGHT + #rows * ROW_HEIGHT or 0) + NOTE_HEIGHT
	t.note:ClearAllPoints()
	t.note:SetPoint("TOPLEFT", 3, -(height - NOTE_HEIGHT))
	t.note:SetSize(width - 3 - (noteInset or 0), NOTE_HEIGHT)
	t.note:SetText(note)
	t:SetSize(width, height)
	return height
end

ns.sell = {
	-- Whether the data pack tells a chance to sell for the item in the house
	-- of the auctioneer.
	has = function(itemId) return known(itemId) ~= nil end,
	create = create,
	draw = draw,
	-- The height of a table with that many rows.
	height = function(rows) return HEADER_HEIGHT + rows * ROW_HEIGHT + NOTE_HEIGHT end,
	-- From Live.lua: the price list of an item was read.
	liveChanged = function(itemId) redrawAll(itemId) end,
	-- For tests: the sum itself.
	chances = chances,
	unitsAhead = unitsAhead,
	pickRows = pickRows,
}

-- /touchstone sell <item id>: the numbers behind the table of an item, to
-- check them against the auction house.
ns.commands.sell = function(arg)
	local itemId = tonumber(arg)
	if not itemId then
		ns.say("Usage: /touchstone sell <item id>, at an auctioneer.")
		return
	end
	local item = known(itemId)
	if not item then
		ns.say(ns.live.connected() and "No chance to sell is known for item %d in this house." or "Not at an auctioneer.", itemId)
		return
	end
	local ladder = ns.live.ladder(itemId)
	ns.say("Item %d: sells %s a day, usual lowest price %s, shifts %s.", itemId, tostring(item.perDay),
		item.usual and ns.formatMoney(item.usual) or "unknown", table.concat(item.shifts, " / "))
	if not ladder then
		ns.say("Its auctions were not read during this visit.")
		return
	end
	local units = 0
	for _, n in ipairs(ladder.units) do units = units + n end
	ns.say("%d prices with %s units read%s, lowest %s.", #ladder.prices, unitsText(units), ladder.full and "" or " (not all)",
		ladder.prices[1] and ns.formatMoney(ladder.prices[1]) or "none")
end
