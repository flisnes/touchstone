-- Crafting: the recipes of the data pack, what their materials cost, and the
-- parts of the Ledger window that show them (Window.lua puts them in the
-- Item tab).
--
-- A recipe is what a character learns and uses to craft: the entry in the
-- profession window. It makes an item (none for an enchantment) from
-- materials, and is taught by recipe items (patterns, plans, formulas) or,
-- with none, by a trainer. The recipes come with the price data
-- (collector/build-lua.mjs); the costs are computed here from the prices of
-- the house shown, in the way of the website:
--   a unit of a material costs what units sold for in the last 7 days, or
--   with no sales seen the latest daily median;
--   a recipe costs the sum of its materials, "at least" that when some have
--   no price;
--   the cost of one crafted item, with the mean quantity for a recipe that
--   makes a varying number, is compared with the item's own price.
local _, ns = ...

local ui = ns.ui
local GOLD, WHITE, GRAY, GREEN, AMBER = ui.GOLD, ui.WHITE, ui.GRAY, ui.GREEN, ui.AMBER
local RECENT_DAYS = 7               -- the days a sale price is of (collector/lib/market.mjs)
local QUESTION_MARK = "Interface\\Icons\\INV_Misc_QuestionMark"

--------------------------------------------------------------------------
-- The recipes

-- Made at the first use: recipes[id], and per item id the recipes that make
-- it (craftedBy), that it teaches (teaches) and that use it (usedIn).
local index

local function push(map, key, value)
	local list = map[key]
	if not list then
		list = {}
		map[key] = list
	end
	list[#list + 1] = value
end

local function byProfession(a, b)
	local pa, pb = a.profession and a.profession.name or "", b.profession and b.profession.name or ""
	if pa ~= pb then return pa < pb end
	if a.name ~= b.name then return a.name < b.name end
	return a.id < b.id
end

local function byId(a, b) return a.id < b.id end

-- A recipe of the data is "profession;crafted item;min;max;skill;reagents;
-- recipe items;name", a profession "icon;name" (collector/build-lua.mjs).
local function load()
	if index then return index end
	local recipes, professions, texts = ns.recipeData()
	if not recipes then return nil end
	local built = { recipes = {}, craftedBy = {}, teaches = {}, usedIn = {}, made = {} }
	local known = {}
	for id, raw in pairs(professions) do
		local icon, name = raw:match("^(%d*);(.*)$")
		if name then known[id] = { id = id, name = name, icon = tonumber(icon) } end
	end
	for id, raw in pairs(recipes) do
		local profession, crafted, low, high, skill, reagents, taughtBy, name =
			raw:match("^(%d*);(%d*);(%d*);(%d*);(%d*);([%d,]*);([%d,]*);(.*)$")
		if name then
			local recipe = {
				id = id, name = name, profession = known[tonumber(profession)], crafted = tonumber(crafted),
				min = tonumber(low) or 1, max = tonumber(high) or tonumber(low) or 1, skill = tonumber(skill),
				reagents = {}, taughtBy = {}, description = texts[id],
			}
			local itemId
			for field in reagents:gmatch("%d+") do
				if itemId then
					recipe.reagents[#recipe.reagents + 1] = { id = itemId, qty = tonumber(field) }
					itemId = nil
				else
					itemId = tonumber(field)
				end
			end
			for field in taughtBy:gmatch("%d+") do
				recipe.taughtBy[#recipe.taughtBy + 1] = tonumber(field)
			end
			built.recipes[id] = recipe
			if recipe.crafted then push(built.craftedBy, recipe.crafted, recipe) end
			local seen = {}
			for _, reagent in ipairs(recipe.reagents) do
				if not seen[reagent.id] then push(built.usedIn, reagent.id, recipe) end
				seen[reagent.id] = true
			end
			for _, item in ipairs(recipe.taughtBy) do
				push(built.teaches, item, recipe)
			end
		end
	end
	for _, list in pairs(built.craftedBy) do table.sort(list, byId) end
	for _, list in pairs(built.teaches) do table.sort(list, byId) end
	for _, list in pairs(built.usedIn) do table.sort(list, byProfession) end
	index = built
	return index
end

local NONE = {}

-- What a unit of an item costs in a house: the price it sold for in the last
-- days, else its latest daily median. Nil if the house does not list it.
local function priceOf(itemId, house)
	local stats = ns.prices.stats(itemId, house)
	local sale = stats and stats["market.salePrice"]
	if sale then return sale end
	local entry = ns.prices.series(itemId, "median", house)
	if not entry then return nil end
	for i = entry.n, 1, -1 do
		if entry.values[i] then return entry.values[i] end
	end
	return nil
end

-- The cost of a recipe's materials, and how many of them have no price.
local function materialCost(recipe, house)
	local total, missing = 0, 0
	for _, reagent in ipairs(recipe.reagents) do
		local each = priceOf(reagent.id, house)
		if each then
			total = total + each * reagent.qty
		else
			missing = missing + 1
		end
	end
	return total, missing
end

-- "2" or "1-3": how many items a recipe makes.
local function makesText(recipe)
	return recipe.min == recipe.max and tostring(recipe.min) or recipe.min .. "-" .. recipe.max
end

-- For the other files. A recipe is { id, name, profession = { id, name, icon }
-- or nil, crafted (item id or nil), min, max, skill (or nil), reagents =
-- { { id, qty }, ... }, taughtBy = { item id, ... }, description (or nil) }.
ns.recipes = {
	-- Whether the data has recipes.
	available = function() return load() ~= nil end,
	get = function(id)
		local data = load()
		return data and data.recipes[id] or nil
	end,
	-- The recipes of an item: those that make it, then those it teaches, and
	-- the number of the first kind.
	of = function(itemId)
		local data = load()
		if not data or not itemId then return NONE, 0 end
		local list = data.made[itemId]
		if not list then
			local crafted = data.craftedBy[itemId] or NONE
			list = { crafts = #crafted }
			for _, recipe in ipairs(crafted) do list[#list + 1] = recipe end
			for _, recipe in ipairs(data.teaches[itemId] or NONE) do
				if recipe.crafted ~= itemId then list[#list + 1] = recipe end
			end
			data.made[itemId] = list
		end
		return list, list.crafts
	end,
	-- The recipes that an item is a material of, by profession and name.
	usedIn = function(itemId)
		local data = load()
		return data and itemId and data.usedIn[itemId] or NONE
	end,
	price = priceOf,
	cost = materialCost,
}

--------------------------------------------------------------------------
-- An item in a recipe

local function setColor(fontString, color)
	fontString:SetTextColor(color[1], color[2], color[3])
end

-- The width of a text that is not cut off.
local function textWidth(fontString)
	local measure = fontString.GetUnboundedStringWidth or fontString.GetStringWidth
	return tonumber((measure(fontString))) or 80
end

local function money(copper)
	return copper and ns.shortMoney(copper) or "-"
end

-- An item's icon and name, which open the item in the window. The item that
-- the window shows already is plain text.
local function createLink(parent)
	local link = CreateFrame("Button", nil, parent)
	link.glow = ui.fill(link, "HIGHLIGHT", 1, 1, 1, 0.07)
	link.icon = link:CreateTexture(nil, "ARTWORK")
	link.icon:SetPoint("LEFT")
	link.name = ui.text(link, "GameFontHighlightSmall")
	link.name:SetPoint("LEFT", link.icon, "RIGHT", 4, 0)
	link:SetScript("OnClick", function(self)
		if not self.current then ns.window.follow(self.itemId) end
	end)
	link:SetScript("OnEnter", function(self)
		GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
		if GameTooltip.SetHyperlink then GameTooltip:SetHyperlink("item:" .. self.itemId) end
		if not self.current then GameTooltip:AddLine("Click to open it", 0.6, 0.6, 0.6) end
		GameTooltip:Show()
	end)
	link:SetScript("OnLeave", GameTooltip_Hide)
	-- Returns the width it takes, which is at most maxWidth.
	link.set = function(itemId, current, height, maxWidth)
		link.itemId, link.current = itemId, current
		local name, color, icon = ui.itemInfo(itemId)
		link.icon:SetSize(height - 2, height - 2)
		link.icon:SetTexture(icon or QUESTION_MARK)
		link.name:SetWidth(0)
		link.name:SetText(name or ("Item " .. itemId))
		setColor(link.name, color)
		local width = math.max(math.min(textWidth(link.name) + 2, maxWidth - height - 2), 20)
		link.name:SetWidth(width)
		link:SetSize(height + 2 + width, height)
		link.glow:SetAlpha(current and 0 or 1)
		link:Show()
		return height + 2 + width
	end
	return link
end

--------------------------------------------------------------------------
-- A recipe: what it makes, how it is learned, and its materials with the
-- price of each, their sum and the comparison with buying the item.

local HEAD_HEIGHT, FACT_HEIGHT, LINE_HEIGHT = 34, 18, 16
local FACT_LABEL = 84               -- the width of "Learned from"
local PRICE_WIDTH = 104             -- of the columns "Each" and "Total"
local MIN_ROW, MAX_ROW = 14, 20

-- The lines below the materials: { left, right, colour of the left, lines }.
local function footLines(recipe, current, house)
	local lines = {}
	local total, missing = materialCost(recipe, house)
	local count = #recipe.reagents
	if count == 0 then return lines end
	if missing == count then
		lines[#lines + 1] = { "Cost to craft", "-" }
	elseif missing > 0 then
		lines[#lines + 1] = { format("Cost to craft, without %d unpriced material%s", missing, missing > 1 and "s" or ""),
			"at least " .. money(total) }
	else
		lines[#lines + 1] = { "Cost to craft", money(total) }
	end
	lines[1][3] = WHITE

	local crafted = recipe.crafted
	if crafted and missing == 0 then
		local made = (recipe.min + recipe.max) / 2
		local unit = total / made
		if made ~= 1 then
			lines[#lines + 1] = { format("Cost per item (makes %s)", makesText(recipe)), money(unit) }
		end
		local market = priceOf(crafted, house)
		if market and market > 0 then
			lines[#lines + 1] = { crafted == current and "Auction price per item" or "Auction price of the crafted item", money(market) }
			local change = unit / market - 1
			local percent = math.floor(math.abs(change) * 100 + 0.5)
			if percent == 0 then
				lines[#lines + 1] = { "Crafting costs about the same as buying", nil, GRAY }
			elseif change < 0 then
				lines[#lines + 1] = { format("Crafting is %d%% cheaper than buying", percent), nil, GREEN }
			else
				lines[#lines + 1] = { format("Crafting costs %d%% more than buying", percent), nil, AMBER }
			end
		end
	end
	if crafted then
		-- How the crafted item sells, so that a cheap craft that nobody buys is
		-- not taken for a profit.
		local what = crafted == current and "It" or "The crafted item"
		local stats = ns.prices.stats(crafted, house)
		local perDay = stats and stats["market.soldPerDay"]
		if not ns.prices.series(crafted, "median", house) then
			lines[#lines + 1] = { format("%s was not listed here in the last %d days, so there are no sales to go by.",
				what, #ns.prices.days()), nil, AMBER, 2 }
		elseif perDay == 0 then
			lines[#lines + 1] = { format("No sales of %s seen in the last %d days.", what == "It" and "it" or "the crafted item",
				RECENT_DAYS), nil, AMBER }
		elseif perDay then
			local sells = format("%s sells about %s a day here (last %d days, estimated).", what,
				perDay < 10 and tostring(perDay) or ns.chart.countText(perDay), RECENT_DAYS)
			if stats["market.signal"] == "thin" then
				lines[#lines + 1] = { sells .. " A thin market: a listing can wait days for a buyer.", nil, AMBER, 2 }
			else
				lines[#lines + 1] = { sells, nil, GRAY }
			end
		end
	end
	return lines
end

local function createCard(parent, width)
	local card = CreateFrame("Frame", nil, parent)
	card:SetSize(width, 10)

	card.icon = card:CreateTexture(nil, "ARTWORK")
	card.icon:SetSize(28, 28)
	card.icon:SetPoint("TOPLEFT", 0, -1)
	card.title = ui.text(card, "GameFontNormal")
	card.title:SetPoint("TOPLEFT", 36, -1)
	card.sub = ui.text(card, "GameFontDisableSmall")
	card.sub:SetPoint("TOPLEFT", 36, -17)
	card.sub:SetWidth(width - 36)
	-- With several recipes for one item: which of them, and the way to the others.
	card.next = ui.flatButton(card, ">", 20, 18, function() card.onPage(1) end)
	card.next:SetPoint("TOPRIGHT", 0, -1)
	card.prev = ui.flatButton(card, "<", 20, 18, function() card.onPage(-1) end)
	card.page = ui.text(card, "GameFontDisableSmall", "CENTER")
	card.page:SetPoint("RIGHT", card.next, "LEFT", -4, 0)
	card.prev:SetPoint("RIGHT", card.page, "LEFT", -4, 0)

	card.facts, card.rows, card.foot = {}, {}, {}

	-- The heading of the materials tells on mouseover what the prices are.
	local head = CreateFrame("Frame", nil, card)
	head:SetSize(width, LINE_HEIGHT)
	head.name = ui.text(head, "GameFontNormalSmall")
	head.name:SetPoint("LEFT")
	head.name:SetText("Materials")
	head.each = ui.text(head, "GameFontDisableSmall", "RIGHT")
	head.each:SetPoint("RIGHT", -PRICE_WIDTH, 0)
	head.each:SetText("Each")
	head.total = ui.text(head, "GameFontDisableSmall", "RIGHT")
	head.total:SetPoint("RIGHT")
	head.total:SetText("Total")
	head.rule = head:CreateTexture(nil, "ARTWORK")
	head.rule:SetColorTexture(0.3, 0.25, 0.18, 0.8)
	head.rule:SetPoint("BOTTOMLEFT")
	head.rule:SetPoint("BOTTOMRIGHT")
	head.rule:SetHeight(1)
	head:EnableMouse(true)
	head:SetScript("OnEnter", function(self)
		GameTooltip:SetOwner(self, "ANCHOR_TOPRIGHT")
		GameTooltip:AddLine("What the materials cost")
		GameTooltip:AddLine(format("A unit costs what units sold for in %s over the last %d days, or the latest daily median for an item with no sales seen.",
			card.houseLabel or "this auction house", RECENT_DAYS), 1, 1, 1, true)
		GameTooltip:AddLine("Materials that vendors sell can cost less there.", 0.6, 0.6, 0.6, true)
		GameTooltip:Show()
	end)
	head:SetScript("OnLeave", GameTooltip_Hide)
	card.head = head
	card.rule = card:CreateTexture(nil, "ARTWORK")
	card.rule:SetColorTexture(0.3, 0.25, 0.18, 0.8)
	card.rule:SetSize(width, 1)

	local function factRow(i)
		local row = card.facts[i]
		if not row then
			row = CreateFrame("Frame", nil, card)
			row.label = ui.text(row, "GameFontDisableSmall")
			row.label:SetPoint("TOPLEFT", 0, -3)
			row.value = ui.text(row, "GameFontHighlightSmall")
			row.value:SetWidth(width - FACT_LABEL)
			row.links = {}
			row:EnableMouse(true)
			row:SetScript("OnEnter", function(self)
				if not self.help then return end
				GameTooltip:SetOwner(self, "ANCHOR_TOPRIGHT")
				GameTooltip:AddLine(self.help, 1, 1, 1, true)
				GameTooltip:Show()
			end)
			row:SetScript("OnLeave", GameTooltip_Hide)
			card.facts[i] = row
		end
		return row
	end

	local function materialRow(i)
		local row = card.rows[i]
		if not row then
			row = CreateFrame("Frame", nil, card)
			row.qty = ui.text(row, "GameFontHighlightSmall", "RIGHT")
			row.qty:SetPoint("LEFT")
			row.qty:SetWidth(26)
			row.link = createLink(row)
			row.link:SetPoint("LEFT", 32, 0)
			row.each = ui.text(row, "GameFontHighlightSmall", "RIGHT")
			row.each:SetPoint("RIGHT", -PRICE_WIDTH, 0)
			row.total = ui.text(row, "GameFontHighlightSmall", "RIGHT")
			row.total:SetPoint("RIGHT")
			card.rows[i] = row
		end
		return row
	end

	local function footRow(i)
		local row = card.foot[i]
		if not row then
			row = { left = ui.text(card, "GameFontHighlightSmall"), right = ui.text(card, "GameFontHighlightSmall", "RIGHT") }
			if row.left.SetWordWrap then row.left:SetWordWrap(true) end
			if row.left.SetJustifyV then row.left:SetJustifyV("TOP") end
			card.foot[i] = row
		end
		return row
	end

	-- options: house (the key of the house the prices are of), current (the
	-- item the window shows, or nil), height (the room there is), index and
	-- count (which of the item's recipes this is) with onPage(step), and
	-- teaches (the item shown is a recipe item that teaches this recipe).
	card.set = function(recipe, options)
		local house, current = options.house, options.current
		local profession = recipe.profession
		local professionName = profession and profession.name or "Profession"
		card:SetHeight(options.height)
		card.houseLabel = ns.house.label(house)
		card.onPage = options.onPage

		local icon
		if recipe.crafted then
			local _, _, itemIcon = ui.itemInfo(recipe.crafted)
			icon = itemIcon
		end
		card.icon:SetTexture(icon or profession and profession.icon or QUESTION_MARK)
		local several = (options.count or 1) > 1 and options.onPage ~= nil
		card.prev:SetShown(several)
		card.next:SetShown(several)
		card.page:SetShown(several)
		local pager = 0
		if several then
			card.page:SetText(format("Recipe %d of %d", options.index, options.count))
			pager = 48 + textWidth(card.page) + 8
		end
		card.title:SetWidth(width - 36 - pager)
		card.title:SetText(recipe.name)
		local sub = professionName .. " recipe"
		if recipe.skill then sub = sub .. format(", requires %s (%d)", professionName, recipe.skill) end
		card.sub:SetText(sub)

		local y = HEAD_HEIGHT
		local facts = 0
		-- A fact is a label with a text or with items after it.
		local function fact(label, value, items, after, help)
			facts = facts + 1
			local row = factRow(facts)
			row.label:SetText(label)
			row.help = help
			local x = FACT_LABEL
			local used = 0
			for _, itemId in ipairs(items or NONE) do
				used = used + 1
				local link = row.links[used]
				if not link then
					link = createLink(row)
					row.links[used] = link
				end
				link:ClearAllPoints()
				link:SetPoint("TOPLEFT", x, 0)
				x = x + link.set(itemId, itemId == current, FACT_HEIGHT, (width - FACT_LABEL) / #items - 8) + 10
			end
			for i = used + 1, #row.links do
				row.links[i]:Hide()
			end
			-- The text: after the items, or in their place on up to four lines.
			local textLeft = used > 0 and x - 4 or FACT_LABEL
			local room = math.max(width - textLeft, 40)
			row.value:ClearAllPoints()
			row.value:SetPoint("TOPLEFT", textLeft, -3)
			row.value:SetWidth(room)
			if row.value.SetWordWrap then row.value:SetWordWrap(used == 0) end
			row.value:SetText(used > 0 and (after or "") or value or "")
			local lines = 1
			if used == 0 then lines = math.max(math.min(math.ceil(textWidth(row.value) / (room - 20)), 4), 1) end
			local height = lines > 1 and lines * 12 + 6 or FACT_HEIGHT
			row.value:SetHeight(lines * 12)
			row:ClearAllPoints()
			row:SetPoint("TOPLEFT", 0, -y)
			row:SetSize(width, height)
			row:Show()
			y = y + height
		end
		local makes = makesText(recipe)
		if recipe.crafted and recipe.crafted ~= current then
			fact("Creates", nil, { recipe.crafted }, makes ~= "1" and "x " .. makes or nil)
		elseif recipe.crafted and makes ~= "1" then
			fact("Makes", makes .. " in one go")
		elseif not recipe.crafted and recipe.description then
			fact("Effect", recipe.description)
		end
		if #recipe.taughtBy > 0 then
			fact("Learned from", nil, recipe.taughtBy)
		else
			fact("Learned from", "A trainer", nil, nil,
				"No recipe item teaches this recipe: it is learned from a trainer, or for a few recipes, from a quest.")
		end
		for i = facts + 1, #card.facts do
			card.facts[i]:Hide()
		end
		y = y + 4

		-- The rows share the room that the lines above and below them leave.
		local lines = footLines(recipe, current, house)
		local footHeight = 4
		for _, line in ipairs(lines) do
			footHeight = footHeight + (line[4] == 2 and 26 or LINE_HEIGHT)
		end
		local count = #recipe.reagents
		local rowHeight = MAX_ROW
		if count > 0 then
			rowHeight = math.max(math.min(math.floor((options.height - y - LINE_HEIGHT - 2 - footHeight) / count), MAX_ROW), MIN_ROW)
		end

		card.head:SetShown(count > 0)
		card.rule:SetShown(count > 0)
		if count > 0 then
			card.head:ClearAllPoints()
			card.head:SetPoint("TOPLEFT", 0, -y)
			y = y + LINE_HEIGHT + 1
		end
		for i, reagent in ipairs(recipe.reagents) do
			local row = materialRow(i)
			local each = priceOf(reagent.id, house)
			row.qty:SetText(reagent.qty .. "x")
			row.link.set(reagent.id, reagent.id == current, rowHeight, width - 32 - 2 * PRICE_WIDTH)
			row.each:SetText(money(each))
			row.total:SetText(money(each and each * reagent.qty))
			setColor(row.each, each and WHITE or GRAY)
			setColor(row.total, each and WHITE or GRAY)
			row:ClearAllPoints()
			row:SetPoint("TOPLEFT", 0, -y)
			row:SetSize(width, rowHeight)
			row:Show()
			y = y + rowHeight
		end
		for i = count + 1, #card.rows do
			card.rows[i]:Hide()
		end
		if count > 0 then
			card.rule:ClearAllPoints()
			card.rule:SetPoint("TOPLEFT", 0, -y - 1)
			y = y + 4
		end

		for i, line in ipairs(lines) do
			local row = footRow(i)
			local height = line[4] == 2 and 26 or LINE_HEIGHT
			row.left:ClearAllPoints()
			row.left:SetPoint("TOPLEFT", 0, -y - 2)
			row.left:SetSize(line[2] and width - PRICE_WIDTH - 40 or width, height - 2)
			row.left:SetText(line[1])
			setColor(row.left, line[3] or GRAY)
			row.left:Show()
			row.right:ClearAllPoints()
			row.right:SetPoint("TOPRIGHT", 0, -y - 2)
			row.right:SetText(line[2] or "")
			setColor(row.right, line[3] or WHITE)
			row.right:SetShown(line[2] ~= nil)
			y = y + height
		end
		for i = #lines + 1, #card.foot do
			card.foot[i].left:Hide()
			card.foot[i].right:Hide()
		end
		card.used = y
	end
	return card
end

--------------------------------------------------------------------------
-- The recipes an item is a material of: a list that the mouse wheel scrolls.

local USED_ROW = 20
local PROFESSION_WIDTH, NEEDS_WIDTH, PRICE_COLUMN = 110, 44, 96

local function createUsedIn(parent, width)
	local list = CreateFrame("Frame", nil, parent)
	list:SetSize(width, 10)
	list.rows = {}
	list.first = 1
	local inner = width - 8           -- beside the mark of the position

	list.title = ui.text(list, "GameFontNormalSmall")
	list.title:SetPoint("TOPLEFT", 0, -2)
	local function column(label, right)
		local head = ui.text(list, "GameFontDisableSmall", "RIGHT")
		head:SetPoint("TOPRIGHT", list, "TOPLEFT", inner - right, -2)
		head:SetText(label)
		return head
	end
	list.columns = { column("Needs", PRICE_COLUMN), column("Price", 0) }
	list.rule = list:CreateTexture(nil, "ARTWORK")
	list.rule:SetColorTexture(0.3, 0.25, 0.18, 0.8)
	list.rule:SetPoint("TOPLEFT", 0, -LINE_HEIGHT - 1)
	list.rule:SetSize(inner, 1)
	-- Where the rows in sight are in the list.
	list.track = list:CreateTexture(nil, "BACKGROUND")
	list.track:SetColorTexture(1, 1, 1, 0.06)
	list.track:SetWidth(3)
	list.thumb = list:CreateTexture(nil, "ARTWORK")
	list.thumb:SetColorTexture(1, 0.82, 0, 0.5)
	list.thumb:SetWidth(3)

	local draw

	local function createRow()
		local row = CreateFrame("Button", nil, list)
		row:SetSize(inner, USED_ROW)
		ui.fill(row, "HIGHLIGHT", 1, 1, 1, 0.07)
		row.icon = row:CreateTexture(nil, "ARTWORK")
		row.icon:SetSize(USED_ROW - 4, USED_ROW - 4)
		row.icon:SetPoint("LEFT", 1, 0)
		row.name = ui.text(row, "GameFontHighlightSmall")
		row.name:SetPoint("LEFT", USED_ROW + 2, 0)
		row.name:SetWidth(inner - USED_ROW - 2 - PROFESSION_WIDTH - NEEDS_WIDTH - PRICE_COLUMN - 8)
		row.profession = ui.text(row, "GameFontDisableSmall")
		row.profession:SetPoint("LEFT", inner - PROFESSION_WIDTH - NEEDS_WIDTH - PRICE_COLUMN, 0)
		row.profession:SetWidth(PROFESSION_WIDTH)
		row.needs = ui.text(row, "GameFontHighlightSmall", "RIGHT")
		row.needs:SetPoint("RIGHT", -PRICE_COLUMN, 0)
		row.price = ui.text(row, "GameFontHighlightSmall", "RIGHT")
		row.price:SetPoint("RIGHT")
		row:SetScript("OnClick", function(self) ns.window.showRecipe(self.recipe.id) end)
		row:SetScript("OnEnter", function(self)
			local recipe = self.recipe
			GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
			if recipe.crafted and GameTooltip.SetHyperlink then
				GameTooltip:SetHyperlink("item:" .. recipe.crafted)
				GameTooltip:AddLine("Click to see what crafting it costs", 0.6, 0.6, 0.6)
			else
				GameTooltip:AddLine(recipe.name)
				GameTooltip:AddLine((recipe.profession and recipe.profession.name or "Profession") .. " recipe", 0.6, 0.6, 0.6)
				if recipe.description then GameTooltip:AddLine(recipe.description, 1, 0.82, 0, true) end
				GameTooltip:AddLine("Click to see its materials", 0.6, 0.6, 0.6)
			end
			GameTooltip:Show()
		end)
		row:SetScript("OnLeave", GameTooltip_Hide)
		return row
	end

	draw = function()
		local recipes = ns.recipes.usedIn(list.itemId)
		local count = #recipes
		local rows = math.max(math.floor((list.height - LINE_HEIGHT - 4) / USED_ROW), 1)
		list.visible = rows
		list.first = math.max(math.min(list.first, count - rows + 1), 1)
		local last = math.min(list.first + rows - 1, count)
		list.title:SetText(count > rows and format("Used in %d recipes, %d-%d shown", count, list.first, last)
			or count == 1 and "Used in 1 recipe" or format("Used in %d recipes", count))
		local used = 0
		for i = list.first, last do
			local recipe = recipes[i]
			used = used + 1
			local row = list.rows[used]
			if not row then
				row = createRow()
				list.rows[used] = row
			end
			row.recipe = recipe
			local name, color, icon = recipe.name, GOLD, recipe.profession and recipe.profession.icon
			if recipe.crafted then
				local itemName, itemColor, itemIcon = ui.itemInfo(recipe.crafted)
				name, color, icon = itemName or name, itemColor, itemIcon or icon
			end
			row.icon:SetTexture(icon or QUESTION_MARK)
			row.name:SetText(name)
			setColor(row.name, color)
			row.profession:SetText(recipe.profession and recipe.profession.name or "")
			local needs = 1
			for _, reagent in ipairs(recipe.reagents) do
				if reagent.id == list.itemId then needs = reagent.qty end
			end
			row.needs:SetText(needs .. "x")
			local price = recipe.crafted and priceOf(recipe.crafted, list.house)
			row.price:SetText(recipe.crafted and money(price) or "")
			setColor(row.price, price and WHITE or GRAY)
			row:ClearAllPoints()
			row:SetPoint("TOPLEFT", 0, -LINE_HEIGHT - 3 - (used - 1) * USED_ROW)
			row:Show()
		end
		for i = used + 1, #list.rows do
			list.rows[i]:Hide()
		end
		local scrolls = count > rows
		list.track:SetShown(scrolls)
		list.thumb:SetShown(scrolls)
		if scrolls then
			local room = rows * USED_ROW
			list.track:ClearAllPoints()
			list.track:SetPoint("TOPRIGHT", 0, -LINE_HEIGHT - 3)
			list.track:SetHeight(room)
			list.thumb:ClearAllPoints()
			list.thumb:SetPoint("TOPRIGHT", 0, -LINE_HEIGHT - 3 - room * (list.first - 1) / count)
			list.thumb:SetHeight(math.max(room * rows / count, 8))
		end
	end

	if list.EnableMouseWheel then
		list:EnableMouseWheel(true)
		list:SetScript("OnMouseWheel", function(_, delta)
			if not list.itemId then return end
			list.first = list.first - delta * 3
			draw()
		end)
	end

	-- The recipes that use an item, with the prices of a house, in a room of
	-- a height. The list starts at its top for another item than the last.
	list.set = function(itemId, house, height)
		if itemId ~= list.itemId then list.first = 1 end
		list.itemId, list.house, list.height = itemId, house, height
		list:SetHeight(height)
		draw()
	end
	return list
end

ns.crafting = { createCard = createCard, createUsedIn = createUsedIn }
