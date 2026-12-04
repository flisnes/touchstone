local _, ns = ...

local DATA            -- AuctionLedger_Data, set on login
local db              -- AuctionLedgerDB
local houseKey        -- key into DATA.houses: a house id or "group:<house name>"
local houseLabel = "" -- "<faction>: <ruleset>" of that house, for the tooltip
local characterKey    -- "<ruleset>-<faction>", the key for the saved house choice
local seriesCache = {}
local scanLabels = {} -- [index into DATA.scanTimes] = the scan's local time, as text
local tooltipItems = setmetatable({}, { __mode = "k" })   -- [tooltip] = the item it shows

local GRAPH_WIDTH = 360
local PANEL_WIDTH, PANEL_HEIGHT = 290, 290
local SOURCE_TEXT = "Source: Blizzard Entertainment. Not affiliated with or endorsed by Blizzard."

local function say(fmt, ...)
	print("|cffe6c34dAuction Ledger|r: " .. format(fmt, ...))
end

-- Newer clients have these under C_CurrencyInfo and C_Item, older ones as globals.
local coinTextureString = C_CurrencyInfo and C_CurrencyInfo.GetCoinTextureString or GetCoinTextureString
local getItemInfo = C_Item and C_Item.GetItemInfo or GetItemInfo

-- The other files of the addon add to these tables while they load.
ns.commands = {}      -- [name] = function(arg), run by /ledger <name> <arg>
ns.onLogin = {}       -- functions called with the saved variables at login
ns.options = {}       -- { text, get, set }: on/off settings, listed in the settings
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

ns.say, ns.formatMoney, ns.getItemInfo = say, formatMoney, getItemInfo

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

-- An item's prices in the active house: one value per day, or with perScan
-- one per scan. Only a development build has scans (DATA.scanTimes, built by
-- tools/dev-sync.ps1). entry.labels names the values.
local function getSeries(itemId, perScan)
	local house = DATA and houseKey and DATA.houses[houseKey]
	local source = house and (perScan and house.scans or not perScan and house.items)
	local raw = source and source[itemId]
	if not raw then return nil end
	local key = (perScan and "scan:" or "day:") .. tostring(houseKey) .. ":" .. itemId
	local entry = seriesCache[key]
	if not entry then
		local values, n
		if perScan then
			local cutoff = time() - (DATA.maxAgeDays or 30) * 86400
			values, n = parseSeries(raw, function(i) return DATA.scanTimes[i] and DATA.scanTimes[i] >= cutoff end)
		else
			local cutoff = cutoffDay()
			values, n = parseSeries(raw, function(i) return DATA.days[i] and DATA.days[i] >= cutoff end)
		end
		entry = { values = values, n = n, labels = perScan and scanLabels or DATA.days, perScan = perScan }
		seriesCache[key] = entry
	end
	return entry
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
				lines[1] = { "Latest scan " .. scanLabels[scanIndex], formatMoney(scanValue), "Latest scan", formatMoney(scanValue) }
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

	tooltip:AddLine("Auction Ledger (" .. houseLabel .. ")", 0.5, 0.5, 0.5)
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
-- (for example "group:Alliance Auction House"). /ledger house pins a house.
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

local function setHouse(key)
	houseKey, houseLabel = key, labelFor(key)
end

-- Sets the house: the one saved with /ledger house, else the detected one.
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
	return DATA.scanTimes ~= nil and db.graphPerDay ~= true
end

-- The series to draw for an item: per scan if that is chosen and the item has
-- visible scans, else per day.
local function graphSeries(itemId)
	local entry = graphsPerScan() and getSeries(itemId, true)
	if entry and latest(entry) then return entry end
	return getSeries(itemId)
end

-- A button that switches the charts between scans and days. Nil if the data
-- has no scans.
local function createModeButton(parent, redraw)
	if not DATA.scanTimes then return nil end
	local button = ns.createButton(parent, "", 80)
	button:SetScript("OnClick", function()
		db.graphPerDay = not db.graphPerDay or nil
		redraw()
	end)
	return button
end

local function setModeText(button, entry)
	if button then button:SetText(entry.perScan and "Per scan" or "Per day") end
end

-- A line chart of an item's prices in a view. The price axis runs from the
-- lowest to the highest price of the series, both named at its left. A column
-- over each day or scan shows its date and price on mouseover.
local AXIS_GAP = 4
local PLOT_INSET = 6      -- room above the highest and below the lowest price
local LINE_COLOR = { 0.9, 0.76, 0.3 }

local function textWidth(fontString)
	return tonumber((fontString:GetStringWidth())) or 40
end

local function onPointEnter(hit)
	local chart = hit.chart
	GameTooltip:SetOwner(hit, "ANCHOR_TOP")
	GameTooltip:AddLine(hit.day)
	GameTooltip:AddLine(hit.value and formatMoney(hit.value) or "No data", 1, 1, 1)
	GameTooltip:Show()
	chart.cursor:ClearAllPoints()
	chart.cursor:SetPoint("BOTTOM", hit, "BOTTOM")
	chart.cursor:SetSize(1, chart.height)
	chart.cursor:Show()
	if hit.value then
		chart.marker:ClearAllPoints()
		chart.marker:SetPoint("CENTER", chart.parent, "BOTTOMLEFT", hit.x, hit.y)
		chart.marker:Show()
	end
end

local function onPointLeave(hit)
	GameTooltip_Hide()
	hit.chart.cursor:Hide()
	hit.chart.marker:Hide()
end

local function createChart(parent)
	local chart = { parent = parent, hits = {}, lines = {}, dots = {}, grid = {} }
	chart.back = parent:CreateTexture(nil, "BORDER")
	chart.back:SetColorTexture(1, 1, 1, 0.04)
	for i = 1, 2 do
		chart.grid[i] = parent:CreateTexture(nil, "BORDER")
		chart.grid[i]:SetColorTexture(1, 1, 1, 0.1)
	end
	chart.high = parent:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
	chart.low = parent:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
	chart.cursor = parent:CreateTexture(nil, "ARTWORK")
	chart.cursor:SetColorTexture(1, 1, 1, 0.25)
	chart.cursor:Hide()
	chart.marker = parent:CreateTexture(nil, "OVERLAY")
	chart.marker:SetColorTexture(1, 1, 1, 1)
	chart.marker:SetSize(5, 5)
	chart.marker:Hide()
	return chart
end

local function hidePool(pool, from)
	for i = from, #pool do
		pool[i]:Hide()
	end
end

local function hideChart(chart)
	hidePool(chart.hits, 1)
	hidePool(chart.lines, 1)
	hidePool(chart.dots, 1)
	hidePool(chart.grid, 1)
	chart.back:Hide()
	chart.cursor:Hide()
	chart.marker:Hide()
	chart.high:SetText("")
	chart.low:SetText("")
end

-- Draws entry in the rectangle at left, bottom of the chart's parent. Returns
-- the left edge of the plot, which is to the right of the axis texts.
local function drawChart(chart, entry, left, bottom, width, height)
	local parent = chart.parent
	local low, high
	for i = 1, entry.n do
		local value = entry.values[i]
		if value then
			low = math.min(low or value, value)
			high = math.max(high or value, value)
		end
	end
	if not low then
		hideChart(chart)
		return left
	end

	chart.high:SetText(shortMoney(high))
	chart.low:SetText(high > low and shortMoney(low) or "")
	local gutter = math.max(textWidth(chart.high), textWidth(chart.low)) + AXIS_GAP
	left, width = left + gutter, math.max(width - gutter, 10)
	chart.height = height

	local span = height - 2 * PLOT_INSET
	local function yOf(value)
		if high == low then return bottom + height / 2 end
		return bottom + PLOT_INSET + span * (value - low) / (high - low)
	end
	chart.back:ClearAllPoints()
	chart.back:SetPoint("BOTTOMLEFT", parent, "BOTTOMLEFT", left, bottom)
	chart.back:SetSize(width, height)
	chart.back:Show()
	local edges = { { chart.high, high }, { chart.low, low } }
	for i, edge in ipairs(edges) do
		local y = yOf(edge[2])
		edge[1]:ClearAllPoints()
		edge[1]:SetPoint("RIGHT", parent, "BOTTOMLEFT", left - AXIS_GAP, y)
		chart.grid[i]:ClearAllPoints()
		chart.grid[i]:SetPoint("BOTTOMLEFT", parent, "BOTTOMLEFT", left, y)
		chart.grid[i]:SetSize(width, 1)
		chart.grid[i]:SetShown(i == 1 or high > low)
	end

	local slot = width / entry.n
	local lines, dots = 0, 0
	local previousX, previousY
	for i = 1, entry.n do
		local hit = chart.hits[i]
		if not hit then
			hit = CreateFrame("Frame", nil, parent)
			hit.chart = chart
			hit:EnableMouse(true)
			hit:SetScript("OnEnter", onPointEnter)
			hit:SetScript("OnLeave", onPointLeave)
			chart.hits[i] = hit
		end
		local value = entry.values[i]
		local x = left + (i - 0.5) * slot
		local y = value and yOf(value)
		hit.day, hit.value, hit.x, hit.y = entry.labels[i], value, x, y
		hit:ClearAllPoints()
		hit:SetPoint("BOTTOMLEFT", parent, "BOTTOMLEFT", left + (i - 1) * slot, bottom)
		hit:SetSize(math.max(slot, 1), height)
		hit:Show()

		if value and previousX and parent.CreateLine then
			lines = lines + 1
			local line = chart.lines[lines]
			if not line then
				line = parent:CreateLine(nil, "ARTWORK")
				line:SetThickness(1.5)
				line:SetColorTexture(LINE_COLOR[1], LINE_COLOR[2], LINE_COLOR[3], 1)
				chart.lines[lines] = line
			end
			line:SetStartPoint("BOTTOMLEFT", parent, previousX, previousY)
			line:SetEndPoint("BOTTOMLEFT", parent, x, y)
			line:Show()
		elseif value and (not parent.CreateLine or not entry.values[i + 1]) then
			-- A price with no price next to it, which no line passes through.
			dots = dots + 1
			local dot = chart.dots[dots]
			if not dot then
				dot = parent:CreateTexture(nil, "ARTWORK")
				dot:SetColorTexture(LINE_COLOR[1], LINE_COLOR[2], LINE_COLOR[3], 1)
				dot:SetSize(3, 3)
				chart.dots[dots] = dot
			end
			dot:ClearAllPoints()
			dot:SetPoint("CENTER", parent, "BOTTOMLEFT", x, y)
			dot:Show()
		end
		previousX, previousY = value and x, y
	end
	hidePool(chart.hits, entry.n + 1)
	hidePool(chart.lines, lines + 1)
	hidePool(chart.dots, dots + 1)
	chart.cursor:Hide()
	chart.marker:Hide()
	return left
end

-- An item view: the item's name, the lines of the tooltip and the chart. It
-- lays itself out for the size it is given, so the same view serves the window
-- of /ledger <item> and of the key binding, the places inside the auction
-- house window and the frame beside it.
local VIEW_PADDING = 8
local ROW_HEIGHT, STACKED_ROW_HEIGHT = 15, 28
local STACKED_BELOW = 230     -- inner width under which a line's price goes below its label
local MIN_PLOT_HEIGHT = 40
local DATES_HEIGHT = 14
local BUTTON_HEIGHT = 22

local drawView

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
	v.firstLabel = v:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
	v.lastLabel = v:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
	v.chart = createChart(v)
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

	local daily = getSeries(itemId)
	local lines = daily and summaryLines(daily, itemId)
	local stacked = inner < STACKED_BELOW
	local rowHeight = stacked and STACKED_ROW_HEIGHT or ROW_HEIGHT
	-- The mode button is between the dates below the chart, or above the chart
	-- in a view too narrow for that.
	local buttonAbove = v.mode and stacked and BUTTON_HEIGHT + 4 or 0
	local below = (v.mode and not stacked) and BUTTON_HEIGHT or DATES_HEIGHT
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
		v.compact:SetWidth(inner)
		v.compact:SetText(compactText(lines))
		y = y - 18
	else
		v.compact:SetText("")
	end

	v.empty:SetShown(not lines)
	if v.mode then v.mode:SetShown(lines ~= nil) end
	if not lines then
		hideChart(v.chart)
		v.firstLabel:SetText("")
		v.lastLabel:SetText("")
		return
	end

	local entry = graphSeries(itemId)
	if v.mode then
		v.mode:ClearAllPoints()
		if stacked then
			v.mode:SetPoint("TOPLEFT", pad, y)
		else
			v.mode:SetPoint("BOTTOM", 0, pad - 3)
		end
		setModeText(v.mode, entry)
	end
	local bottom = pad + below
	local plotLeft = drawChart(v.chart, entry, pad, bottom, inner, math.max(v.height + y - buttonAbove - bottom, 10))
	-- The dates are under the ends of the plot, or of the view if it is narrow.
	local datesY = pad + (below - DATES_HEIGHT) / 2
	v.firstLabel:ClearAllPoints()
	v.firstLabel:SetPoint("BOTTOMLEFT", stacked and pad or plotLeft, datesY)
	v.firstLabel:SetText(entry.labels[1])
	v.lastLabel:ClearAllPoints()
	v.lastLabel:SetPoint("BOTTOMRIGHT", -pad, datesY)
	v.lastLabel:SetText(entry.labels[entry.n])
end

-- The window with an item's view, for /ledger <item> and the key binding. It
-- opens anywhere, not only at an auctioneer.
local WINDOW_HEIGHT = 330
local window

local function createWindow()
	local f = CreateFrame("Frame", "AuctionLedgerGraph", UIParent, "BasicFrameTemplateWithInset")
	f:SetSize(GRAPH_WIDTH + 40, WINDOW_HEIGHT)
	f:SetPoint("CENTER")
	f:SetFrameStrata("DIALOG")
	f:SetMovable(true)
	f:EnableMouse(true)
	f:RegisterForDrag("LeftButton")
	f:SetScript("OnDragStart", f.StartMoving)
	f:SetScript("OnDragStop", f.StopMovingOrSizing)
	table.insert(UISpecialFrames, "AuctionLedgerGraph")

	f.title = f:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
	f.title:SetPoint("TOP", 0, -5)
	f.title:SetText("Auction Ledger")
	f.source = f:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
	f.source:SetPoint("BOTTOM", 0, 12)
	f.source:SetText(SOURCE_TEXT)
	f.view = createView(f)
	f.view:SetPoint("TOPLEFT", 12, -28)
	sizeView(f.view, GRAPH_WIDTH + 16, WINDOW_HEIGHT - 28 - 30, true)
	return f
end

local function showItem(itemId)
	window = window or createWindow()
	drawView(window.view, itemId)
	window:Show()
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

-- The key binding (Bindings.xml): shows the window for the item under the
-- mouse, which is the item of the tooltip, or else for the item link last
-- opened from the chat. Pressed again for the same item, it closes the window.
function AuctionLedger_ShowHoveredItem()
	if not DATA or not DATA.houses then
		say("This build contains no price data.")
		return
	end
	local itemId = tooltipItem(GameTooltip) or tooltipItem(ItemRefTooltip)
	if not itemId then
		say("Point at an item and press the key again.")
		return
	end
	if window and window:IsShown() and window.view.itemId == itemId then
		window:Hide()
		return
	end
	showItem(itemId)
end
BINDING_NAME_AUCTIONLEDGER_ITEM = "Price history of the item under the mouse"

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
	local f = CreateFrame("Frame", "AuctionLedgerPanel", AuctionHouseFrame, "BasicFrameTemplateWithInset")
	f:SetSize(PANEL_WIDTH, PANEL_HEIGHT)
	f:SetPoint("TOPLEFT", AuctionHouseFrame, "TOPRIGHT", 2, 0)
	f:EnableMouse(true)
	f.title = f:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
	f.title:SetPoint("TOP", 0, -5)
	f.title:SetText("Auction Ledger")
	f.view = createView(f)
	f.view:SetPoint("TOPLEFT", 8, -26)
	sizeView(f.view, PANEL_WIDTH - 16, PANEL_HEIGHT - 26 - 8, true)
	return f
end

local function createInside()
	local v = createView(AuctionHouseFrame, "AuctionLedgerInside")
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
	if host then
		inside = inside or createInside()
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
		inside:ClearAllPoints()
		inside:SetPoint("TOPLEFT", list, "TOPLEFT")
		inside:SetFrameLevel((tonumber((list:GetFrameLevel())) or 1) + 30)
		sizeView(inside, measure(list:GetWidth(), 168), measure(list:GetHeight(), 438), true, 16)
		inside.background:SetColorTexture(0.04, 0.04, 0.04, 0.97)
		inside.close:Show()
	else
		if inside then inside:Hide() end
		dock = dock or createDock()
		drawView(dock.view, itemId)
		dock:Show()
		return
	end
	if dock then dock:Hide() end
	drawView(inside, itemId)
	inside:Show()
end

local function onAuctionItem(itemId)
	if type(itemId) ~= "number" or not db or db.ahPanel == false or not DATA or not DATA.houses then return end
	if not AuctionHouseFrame or not AuctionHouseFrame:IsShown() then return end
	-- Auctionator's undercut scan searches every owned auction in turn.
	if AuctionatorCancellingFrame and AuctionatorCancellingFrame:IsShown() then return end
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
		focusItem, dismissed = nil, nil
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
		ReceiveEvent = function(_, _, info)
			if type(info) ~= "table" then return end
			local link = type(info.itemLink) == "string" and info.itemLink:match("item:(%d+)")
			onAuctionItem(tonumber(type(info.itemKey) == "table" and info.itemKey.itemID or info.itemID or link))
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
	local onSearch = function(itemKey)
		onAuctionItem(type(itemKey) == "table" and itemKey.itemID or nil)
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
			focusItem = nil
			hideAuctionViews()
		elseif event == "ITEM_SEARCH_RESULTS_UPDATED" then
			onAuctionItem(type(arg) == "table" and arg.itemID or nil)
		elseif event == "COMMODITY_SEARCH_RESULTS_UPDATED" then
			onAuctionItem(arg)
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
		say("/ledger house <number> selects a house, /ledger house auto detects it.")
	elseif arg == "auto" then
		db.houses[characterKey] = nil
		setHouse(detectHouse())
		say("Using %s.", DATA.houses[houseKey].name)
	else
		local choice = list[tonumber(arg) or 0]
		if not choice then
			say("No house number %s. Type /ledger house to list them.", arg)
			return
		end
		db.houses[characterKey] = choice.key
		setHouse(choice.key)
		say("Using %s.", choice.name)
	end
end

local function dataText()
	if not DATA or not DATA.houses then return "No price data loaded." end
	local text = format("Price data %s to %s, built %s.", DATA.days[1], DATA.days[#DATA.days],
		DATA.generated and date("%Y-%m-%d %H:%M", DATA.generated) or "?")
	if DATA.scanTimes then
		text = text .. format(" %d scans from %s to %s.", #scanLabels, scanLabels[1], scanLabels[#scanLabels])
	end
	return text
end

-- For the settings: the house in use and ways to change it.
ns.house = {
	dataText = dataText,
	-- Nil without price data.
	name = function()
		return DATA and DATA.houses and houseKey and DATA.houses[houseKey].name
	end,
	-- Selects the house delta places further down the list of /ledger house.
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
ns.options[#ns.options + 1] = tooltipOption
ns.options[#ns.options + 1] = panelOption
ns.options[#ns.options + 1] = besideOption

SLASH_AUCTIONLEDGER1 = "/ledger"
SlashCmdList.AUCTIONLEDGER = function(msg)
	msg = strtrim(msg or "")
	local cmd, arg = msg:match("^(%S*)%s*(.-)$")
	local command = ns.commands[cmd:lower()]
	if command then
		command(arg)
		return
	end
	if not DATA then
		say("This build contains no price data.")
		say("/ledger trades, /ledger settings and /ledger vendor work without it.")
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
		showItem(itemId)
		return
	end
	say("%s House: %s.", dataText(), DATA.houses[houseKey].name)
	say("/ledger <item link or id> shows an item's price history, as does the key set in the settings with the mouse on an item.")
	say("/ledger house lists auction houses. /ledger ah turns the price history in the auction house window on or off.")
	say("/ledger trades shows what you bought and sold, /ledger settings the settings. Both are in the Ledger tab of the auction house window.")
	say("/ledger vendor marks auctions near the vendor price.")
	say(SOURCE_TEXT)
end

local events = CreateFrame("Frame")
events:RegisterEvent("PLAYER_LOGIN")
events:RegisterEvent("PLAYER_ENTERING_WORLD")
events:SetScript("OnEvent", function(_, event)
	if event == "PLAYER_ENTERING_WORLD" then
		-- Again, in case the game rules were not loaded at login.
		if db and DATA and DATA.houses then chooseHouse() end
		return
	end
	AuctionLedgerDB = AuctionLedgerDB or {}
	db = AuctionLedgerDB
	db.houses = db.houses or {}
	for _, init in ipairs(ns.onLogin) do
		init(db)
	end
	DATA = AuctionLedger_Data
	if not DATA or not DATA.houses then
		say("No price data loaded. Update the addon to get the latest release.")
		return
	end
	if DATA.days[#DATA.days] < cutoffDay() then
		say("The price data is more than %d days old and is hidden. Update the addon.", DATA.maxAgeDays or 30)
	end
	for i, seconds in ipairs(DATA.scanTimes or {}) do
		scanLabels[i] = date("%d %b %H:%M", seconds)
	end
	nameHouses()
	chooseHouse()
	hookTooltips()
	hookAuctionHouse()
end)
