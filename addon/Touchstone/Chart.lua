-- The chart of an item's prices, for the Touchstone window and the auction house
-- window, and its small form without axes (a sparkline).
--
-- A chart has a price panel and, below it, a panel with the units sold as
-- bars over the same days. The price axis has ticks at round coin values and
-- spans at least a fifth of the price, so that a steady price looks flat. A
-- band marks the usual range of the lowest listing. A day without a value
-- breaks its line, and a column over each day lists its values on mouseover.
local _, ns = ...

local COLORS = {
	low = { 0.77, 0.59, 0.12 },      -- lowest listing; told apart from the sale price without colour vision too
	sale = { 0.18, 0.68, 0.55 },     -- sale price and units sold
	live = { 0.25, 0.82, 0.42 },     -- a price read from the auction house just now
	text = { 0.55, 0.53, 0.47 },
}
local GRID_ALPHA, BAND_ALPHA, BAR_ALPHA = 0.08, 0.16, 0.55
local MIN_SPAN = 0.2          -- the price axis spans at least this share of the price
local AXIS_GAP = 5
local TOP_PAD = 10
local DATES_HEIGHT = 15
local PANEL_GAP = 14          -- between the price panel and the sold panel
local MIN_BARS_HEIGHT = 150   -- a lower chart has no sold panel
local LIVE_GAP = 5            -- the price from the auction house is drawn at least this far right of the last price
local MONTHS = { "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec" }

-- 12345.6 -> "12,346"
local function countText(n)
	local text = format("%d", math.floor(n + 0.5))
	local grouped
	repeat
		text, grouped = text:gsub("^(%d+)(%d%d%d)", "%1,%2")
	until grouped == 0
	return text
end

-- A step of 1, 2 or 5 times a power of ten that divides span into about
-- target parts.
local function niceStep(span, target)
	local raw = span / target
	local power = 10 ^ math.floor(math.log(raw) / math.log(10) + 1e-9)
	local m = raw / power
	return (m < 1.5 and 1 or m < 3 and 2 or m < 7 and 5 or 10) * power
end

-- The ends and the tick step of a price axis for values from lo to hi copper.
local function priceScale(lo, hi, target)
	local mid = (lo + hi) / 2
	local minSpan = mid * MIN_SPAN
	if hi - lo < minSpan then
		lo, hi = mid - minSpan / 2, mid + minSpan / 2
	end
	local step = math.max(niceStep(math.max(hi - lo, 1), target), 1)
	lo = math.max(math.floor(lo / step) * step, 0)
	hi = math.ceil(hi / step) * step
	if hi <= lo then hi = lo + step end
	return lo, hi, step
end

--------------------------------------------------------------------------
-- The parts of a chart are made once and used again by every drawing.

local function take(chart, kind, make)
	local pool = chart.pools[kind]
	if not pool then
		pool = { used = 0 }
		chart.pools[kind] = pool
	end
	pool.used = pool.used + 1
	local part = pool[pool.used]
	if not part then
		part = make(chart)
		pool[pool.used] = part
	end
	part:Show()
	return part
end

local function makeTexture(layer, level)
	return function(chart)
		local texture = chart:CreateTexture(nil, layer)
		if level and texture.SetDrawLayer then texture:SetDrawLayer(layer, level) end
		return texture
	end
end

local makers = {
	grid = makeTexture("BORDER"),
	band = makeTexture("BACKGROUND"),
	bar = makeTexture("ARTWORK"),
	dot = makeTexture("OVERLAY"),
	line = function(chart)
		return chart:CreateLine(nil, "ARTWORK")
	end,
	label = function(chart)
		local text = chart:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
		if text.SetWordWrap then text:SetWordWrap(false) end
		return text
	end,
}

-- A rectangle in the chart, from its bottom left corner.
local function rect(chart, kind, x, y, width, height, r, g, b, a)
	local texture = take(chart, kind, makers[kind])
	texture:ClearAllPoints()
	texture:SetPoint("BOTTOMLEFT", chart, "BOTTOMLEFT", x, y)
	texture:SetSize(math.max(width, 0.5), math.max(height, 0.5))
	texture:SetColorTexture(r, g, b, a)
	return texture
end

local function label(chart, text, point, x, y, color)
	local l = take(chart, "label", makers.label)
	l:ClearAllPoints()
	l:SetPoint(point, chart, "BOTTOMLEFT", x, y)
	l:SetText(text)
	color = color or COLORS.text
	l:SetTextColor(color[1], color[2], color[3])
	return l
end

local function segment(chart, x1, y1, x2, y2, color, thickness)
	local line = take(chart, "line", makers.line)
	line:SetThickness(thickness)
	line:SetColorTexture(color[1], color[2], color[3], color[4] or 1)
	line:SetStartPoint("BOTTOMLEFT", chart, x1, y1)
	line:SetEndPoint("BOTTOMLEFT", chart, x2, y2)
end

local function square(chart, x, y, size, color)
	return rect(chart, "dot", x - size / 2, y - size / 2, size, size, color[1], color[2], color[3], color[4] or 1)
end

--------------------------------------------------------------------------
-- Mouseover

local function onHitEnter(hit)
	local chart, spec, i = hit.chart, hit.chart.spec, hit.index
	chart.cursor:ClearAllPoints()
	if hit.live then
		-- Through the price read from the auction house, wherever in the column it is.
		chart.cursor:SetPoint("BOTTOM", chart, "BOTTOMLEFT", hit.x, hit.base)
	else
		chart.cursor:SetPoint("BOTTOM", hit, "BOTTOM")
	end
	chart.cursor:SetSize(1, hit.height)
	chart.cursor:Show()
	if hit.y then
		chart.marker:ClearAllPoints()
		chart.marker:SetPoint("CENTER", chart, "BOTTOMLEFT", hit.x, hit.y)
		chart.marker:Show()
	end
	GameTooltip:SetOwner(hit, "ANCHOR_TOP")
	if hit.live then
		-- The price read from the auction house, after the last day.
		local title = spec.liveTitle
		if type(title) == "function" then title = title() end
		local c = COLORS.live
		GameTooltip:AddLine(title or "Now")
		GameTooltip:AddDoubleLine(spec.liveName or "Cheapest auction", ns.formatMoney(spec.live), c[1], c[2], c[3], 1, 1, 1)
		GameTooltip:Show()
		return
	end
	GameTooltip:AddLine(spec.labels[i] or "")
	local any = false
	for _, line in ipairs(spec.lines) do
		local value = line.values[i]
		if value then
			any = true
			GameTooltip:AddDoubleLine(line.name, ns.formatMoney(value), line.color[1], line.color[2], line.color[3], 1, 1, 1)
		end
	end
	if not any then
		GameTooltip:AddLine(spec.emptyText or "No listings", 0.6, 0.6, 0.6)
	end
	local sold = spec.bars and spec.bars.values[i]
	if sold then
		GameTooltip:AddDoubleLine(spec.bars.name, countText(sold), 0.6, 0.6, 0.6, 1, 1, 1)
	end
	GameTooltip:Show()
end

local function onHitLeave(hit)
	GameTooltip_Hide()
	hit.chart.cursor:Hide()
	hit.chart.marker:Hide()
end

local function makeHit(chart)
	local hit = CreateFrame("Frame", nil, chart)
	hit.chart = chart
	hit:EnableMouse(true)
	hit:SetScript("OnEnter", onHitEnter)
	hit:SetScript("OnLeave", onHitLeave)
	return hit
end

--------------------------------------------------------------------------

local function create(parent)
	local chart = CreateFrame("Frame", nil, parent)
	chart.pools = {}
	chart.cursor = chart:CreateTexture(nil, "ARTWORK")
	chart.cursor:SetColorTexture(1, 1, 1, 0.3)
	chart.cursor:Hide()
	chart.marker = chart:CreateTexture(nil, "OVERLAY")
	chart.marker:SetColorTexture(1, 1, 1, 1)
	chart.marker:SetSize(5, 5)
	chart.marker:Hide()
	chart.empty = chart:CreateFontString(nil, "OVERLAY", "GameFontDisable")
	chart.empty:SetPoint("CENTER")
	chart.empty:Hide()
	return chart
end

-- Draws spec in the chart, which is made width by height. Returns whether
-- there was a price to draw.
--
-- spec.n            number of days (or scans); spec.first: the first one drawn (default 1)
-- spec.labels[i]    the name of day i, for the mouseover
-- spec.ticks[i]     the text under day i, for the days that get a date
-- spec.lines        { { name, color, values }, ... }, the first on top; values[i] in copper or nil
-- spec.band         { low, high }: the usual range, or nil
-- spec.bars         { name, values }: units per day in the lower panel, or nil
-- spec.live         a price read from the auction house, for a marker after the last day, or nil
-- spec.livePos      where on the time axis that price belongs, counted in days (or scans) like
--                   an index: 12 is the middle of day 12, 12.5 where day 13 begins. Without it
--                   the marker is to the right of the plot.
-- spec.slots        the number of days (or scans) the plot has room for, if more than spec.n:
--                   the days after the data up to the one of spec.live
-- spec.liveSlot     the day (or scan) that spec.live falls in
-- spec.extraTicks   { { position, text }, ... }: dates after the last day
-- spec.liveLabel    the text at that marker (default "Now")
-- spec.liveTitle    the heading of its mouseover, or a function that gives it (default "Now")
-- spec.liveName     what the price is, in its mouseover (default "Cheapest auction")
-- spec.compact      a sparkline: the first line and the band only, no axes
-- spec.emptyText    shown instead of a chart without prices
local function draw(chart, spec, width, height)
	chart.spec = spec
	chart:SetSize(width, height)
	for _, pool in pairs(chart.pools) do
		pool.used = 0
	end
	chart.cursor:Hide()
	chart.marker:Hide()

	local first = math.max(spec.first or 1, 1)
	local compact = spec.compact
	-- The price from the auction house has its place on the time axis.
	local inPlot = spec.live and spec.livePos and not compact
	local count = math.max(inPlot and spec.slots or spec.n, spec.n) - first + 1
	local lines = spec.lines
	local lo, hi
	local function see(value)
		if value then
			lo = math.min(lo or value, value)
			hi = math.max(hi or value, value)
		end
	end
	for index, line in ipairs(lines) do
		if not compact or index == 1 then
			for i = first, spec.n do
				see(line.values[i])
			end
		end
	end
	local drawn = lo ~= nil and count > 0
	if drawn then
		if spec.band then
			see(spec.band[1])
			see(spec.band[2])
		end
		see(spec.live)

		-- The panels, from the bottom: dates, units sold, prices.
		local bars = not compact and spec.bars and height >= MIN_BARS_HEIGHT and spec.bars or nil
		local barsBottom = compact and 0 or DATES_HEIGHT
		local barsHeight = bars and math.min(math.max(math.floor(height * 0.2), 28), 46) or 0
		local priceBottom = compact and 2 or barsBottom + barsHeight + (bars and PANEL_GAP or 4)
		local priceHeight = math.max(height - priceBottom - (compact and 2 or TOP_PAD), 10)
		local scaleLo, scaleHi, step = priceScale(lo, hi, priceHeight < 90 and 2 or 3)
		local function yOf(value)
			return priceBottom + priceHeight * (value - scaleLo) / (scaleHi - scaleLo)
		end

		-- The price axis, which sets the left edge of the plot.
		local plotLeft, plotRight = 0, width - (spec.live and 14 or 2)
		if not compact then
			local texts, gutter = {}, 0
			local value = scaleLo
			while value <= scaleHi + step / 2 do
				local text = label(chart, ns.shortMoney(value), "RIGHT", 0, yOf(value))
				texts[#texts + 1] = { text, value }
				gutter = math.max(gutter, tonumber((text:GetStringWidth())) or 40)
				value = value + step
			end
			local soldText
			if bars then
				local most = 0
				for i = first, spec.n do
					most = math.max(most, bars.values[i] or 0)
				end
				bars.top = most > 0 and math.ceil(most / niceStep(most, 4)) * niceStep(most, 4) or 1
				soldText = label(chart, countText(bars.top), "RIGHT", 0, barsBottom + barsHeight - 4)
				gutter = math.max(gutter, tonumber((soldText:GetStringWidth())) or 30)
			end
			plotLeft = gutter + AXIS_GAP
			-- Right of the plot: the band's name, or the price from the auction
			-- house if it has no place in the plot, or half of its label.
			plotRight = width - (spec.live and not inPlot and 46 or spec.band and 32 or inPlot and 16 or 6)
			for _, entry in ipairs(texts) do
				local y = yOf(entry[2])
				entry[1]:ClearAllPoints()
				entry[1]:SetPoint("RIGHT", chart, "BOTTOMLEFT", gutter, y)
				rect(chart, "grid", plotLeft, y, plotRight - plotLeft, 1, 1, 1, 1, GRID_ALPHA)
			end
			if soldText then
				soldText:ClearAllPoints()
				soldText:SetPoint("RIGHT", chart, "BOTTOMLEFT", gutter, barsBottom + barsHeight - 4)
			end
		end
		local plotWidth = math.max(plotRight - plotLeft, 10)
		local slot = plotWidth / count
		-- The last price of the first line.
		local lastIndex
		for i = spec.n, first, -1 do
			if lines[1].values[i] then
				lastIndex = i
				break
			end
		end
		-- The price from the auction house is drawn clear of that price: where
		-- the slots are too narrow for that, the plot gets some more of them.
		while inPlot and lastIndex and count < 5000
			and plotLeft + (lastIndex - first + 0.5) * slot + LIVE_GAP + 2 > plotRight do
			count = count + 1
			slot = plotWidth / count
		end
		local function xOf(i)
			return plotLeft + (i - first + 0.5) * slot
		end

		if spec.band then
			local low, high = yOf(spec.band[1]), yOf(spec.band[2])
			local c = COLORS.low
			rect(chart, "band", plotLeft, low, plotWidth, high - low, c[1], c[2], c[3], BAND_ALPHA)
			if not compact then
				label(chart, "usual", "LEFT", plotRight + 4, (low + high) / 2, { c[1], c[2], c[3] })
			end
		end

		-- Dates, each with a faint line through both panels.
		if not compact and spec.ticks then
			local lastRight
			local function tick(x, text)
				rect(chart, "grid", x, barsBottom, 1, priceBottom + priceHeight - barsBottom, 1, 1, 1, GRID_ALPHA)
				local half = #text * 3
				if not lastRight or x - half > lastRight + 6 then
					label(chart, text, "BOTTOM", x, 0)
					lastRight = x + half
				end
			end
			for i = first, spec.n do
				if spec.ticks[i] then tick(xOf(i), spec.ticks[i]) end
			end
			for _, extra in ipairs(inPlot and spec.extraTicks or {}) do
				if xOf(extra[1]) <= plotRight then tick(xOf(extra[1]), extra[2]) end
			end
		end

		if bars then
			local c = COLORS.sale
			rect(chart, "grid", plotLeft, barsBottom, plotWidth, 1, 1, 1, 1, 0.16)
			local barWidth = math.max(slot - 2, 1)
			for i = first, spec.n do
				local value = bars.values[i]
				if value and value > 0 then
					rect(chart, "bar", xOf(i) - barWidth / 2, barsBottom + 1, barWidth,
						math.max(barsHeight * value / bars.top, 1), c[1], c[2], c[3], BAR_ALPHA)
				end
			end
		end

		-- The lines, the first one last so that it is on top.
		local thickness = compact and 1.5 or 2
		for index = compact and 1 or #lines, 1, -1 do
			local line = lines[index]
			local previousX, previousY
			for i = first, spec.n do
				local value = line.values[i]
				local x, y = xOf(i), value and yOf(value)
				if value and previousX and chart.CreateLine then
					segment(chart, previousX, previousY, x, y, line.color, thickness)
				elseif value and (not chart.CreateLine or i == spec.n or not line.values[i + 1]) then
					-- A price with no price next to it, which no line passes through.
					square(chart, x, y, 4, line.color)
				end
				previousX, previousY = value and x, y
			end
		end

		-- A mark on the last price of the first line, and the price now after it.
		if lastIndex and not compact then
			square(chart, xOf(lastIndex), yOf(lines[1].values[lastIndex]), 6, lines[1].color)
		end
		local level = chart.GetFrameLevel and tonumber((chart:GetFrameLevel())) or 1
		local liveX, liveY
		if spec.live then
			local x, y = plotRight + (compact and 7 or 16), yOf(spec.live)
			if inPlot then
				-- At its time, but not on top of the last price of the line or left of it.
				x = xOf(spec.livePos)
				if lastIndex then x = math.max(x, xOf(lastIndex) + LIVE_GAP) end
				x = math.min(x, plotRight - 2)
			end
			liveX, liveY = x, y
			if lastIndex and chart.CreateLine then
				local c = COLORS.live
				segment(chart, xOf(lastIndex), yOf(lines[1].values[lastIndex]), x, y, { c[1], c[2], c[3], 0.6 }, 1)
			end
			square(chart, x, y, compact and 6 or 8, COLORS.live)
			square(chart, x, y, compact and 2 or 4, { 0.07, 0.06, 0.04 })
			if not compact then
				local above = y + 16 < height
				label(chart, spec.liveLabel or "Now", above and "BOTTOM" or "TOP", x, above and y + 6 or y - 6, COLORS.live)
				-- Its mouseover, in front of the columns of the days.
				local hit = take(chart, "hit", makeHit)
				hit.index, hit.live, hit.height, hit.base = nil, true, priceHeight, priceBottom
				hit.x, hit.y = x, y
				hit:ClearAllPoints()
				hit:SetPoint("BOTTOMLEFT", chart, "BOTTOMLEFT", x - 8, priceBottom)
				hit:SetSize(16, priceHeight)
				if hit.SetFrameLevel then hit:SetFrameLevel(level + 2) end
			end
		end

		-- A column over each day for the mouseover.
		if not compact then
			local hitBottom = bars and barsBottom or priceBottom
			local hitHeight = priceBottom + priceHeight - hitBottom
			for i = first, spec.n do
				local hit = take(chart, "hit", makeHit)
				local value = lines[1].values[i]
				hit.index, hit.live, hit.height, hit.base = i, nil, hitHeight, hitBottom
				hit.x, hit.y = xOf(i), value and yOf(value)
				if liveX and inPlot and i == spec.liveSlot then
					-- A day with nothing but the price from the auction house tells that price.
					local empty = true
					for _, line in ipairs(lines) do
						if line.values[i] then empty = false end
					end
					if empty then hit.live, hit.x, hit.y = true, liveX, liveY end
				end
				if hit.SetFrameLevel then hit:SetFrameLevel(level + 1) end
				hit:ClearAllPoints()
				hit:SetPoint("BOTTOMLEFT", chart, "BOTTOMLEFT", plotLeft + (i - first) * slot, hitBottom)
				hit:SetSize(math.max(slot, 1), hitHeight)
			end
		end
	end

	for _, pool in pairs(chart.pools) do
		for i = pool.used + 1, #pool do
			pool[i]:Hide()
		end
	end
	chart.empty:SetText(spec.emptyText or "No price history for this item.")
	chart.empty:SetWidth(math.max(width - 16, 10))
	chart.empty:SetShown(not drawn and not compact)
	return drawn
end

--------------------------------------------------------------------------
-- The chart of an item

-- "2026-11-16" -> "Monday 16 Nov", "16 Nov", whether it is a Monday.
local dayNames = {}

local function dayName(day)
	local name = dayNames[day]
	if not name then
		local year, month, dayOfMonth = day:match("^(%d+)-(%d+)-(%d+)$")
		local short = day
		local long, monday = day, false
		if year then
			short = tonumber(dayOfMonth) .. " " .. (MONTHS[tonumber(month)] or month)
			local seconds = time({ year = tonumber(year), month = tonumber(month), day = tonumber(dayOfMonth), hour = 12 })
			long = date("%A", seconds) .. " " .. short
			monday = date("*t", seconds).wday == 2
		end
		name = { long = long, short = short, monday = monday }
		dayNames[day] = name
	end
	return name
end

-- "2026-12-06" -> the number of that day, counted from 1 January 1970.
local function dayNumber(day)
	local year, month, dayOfMonth = day:match("^(%d+)-(%d+)-(%d+)$")
	year, month, dayOfMonth = tonumber(year), tonumber(month), tonumber(dayOfMonth)
	if not year then return nil end
	if month <= 2 then year = year - 1 end
	local era = math.floor(year / 400)
	local yearOfEra = year - era * 400
	local dayOfYear = math.floor((153 * (month + (month > 2 and -3 or 9)) + 2) / 5) + dayOfMonth - 1
	return era * 146097 + yearOfEra * 365 + math.floor(yearOfEra / 4) - math.floor(yearOfEra / 100) + dayOfYear - 719468
end

local MAX_EXTRA_DAYS = 31     -- days after the data that the plot is extended by for a price read later

-- Gives a price read from the auction house at liveTime its place in a chart
-- with a value per day, the last of them day n (days[n]): in the slot of its
-- day (UTC, as the days of the data), as far into it as the time of day. The
-- plot gets a slot for each day after the data up to that day.
local function placeInDays(spec, days, n, first, liveTime, everyDay)
	local last = dayNumber(days[n])
	local slot = last and n + math.floor(liveTime / 86400) - last
	if not slot or slot < first or slot - n > MAX_EXTRA_DAYS then return end
	spec.livePos = slot - 0.5 + (liveTime % 86400) / 86400
	spec.liveSlot = slot
	spec.slots = math.max(slot, n)
	spec.extraTicks = {}
	for extra = n + 1, slot do
		local name = dayName(date("!%Y-%m-%d", (last + extra - n) * 86400 + 43200))
		if name.monday or everyDay then spec.extraTicks[#spec.extraTicks + 1] = { extra, name.short } end
	end
end

-- The same in a chart with a value per scan: after the last scan by as many
-- slots as scans would have been made in that time, at the pace of the last
-- day of scans. A date goes under each midnight (local time, as the labels
-- of the scans) between the last scan and the price.
local function placeInScans(spec, scans, first, liveTime)
	local n, times = scans.n, scans.times
	if n < 1 then return end
	local gaps = {}
	for i = math.max(n - 24, first) + 1, n do
		gaps[#gaps + 1] = times[i] - times[i - 1]
	end
	table.sort(gaps)
	local pace = math.min(math.max(gaps[math.ceil(#gaps / 2)] or 3600, 600), 6 * 3600)
	local after = math.max(liveTime - times[n], 0) / pace
	if after > MAX_EXTRA_DAYS * 24 then return end
	spec.livePos = n + after
	spec.liveSlot = math.floor(spec.livePos + 0.5)
	spec.slots = math.max(math.ceil(spec.livePos), n)
	spec.extraTicks = {}
	local clock = date("*t", liveTime)
	local midnight = liveTime - (clock.hour * 3600 + clock.min * 60 + clock.sec)
	local ticks = {}
	while midnight > times[n] do
		table.insert(ticks, 1, { n + (midnight - times[n]) / pace, (date("%d %b", midnight + 43200):gsub("^0", "")) })
		midnight = midnight - 86400
	end
	spec.extraTicks = ticks
end

-- The spec of an item's chart in a house (default: the active one), or nil if
-- the house does not list the item. live is the cheapest auction read from
-- the auction house at liveTime, or nil. range is the number of days drawn, or
-- for the hourly prices, one price per scan: "scans" for their last
-- HOURLY_RANGE_DAYS days and "scans-all" for all of them, which is more only
-- when hourly prices are kept (see the settings). A house without hourly
-- prices of the item gets the daily chart.
local HOURLY_RANGE_DAYS = 7
local function itemSpec(itemId, house, range, live, liveTime)
	local prices = ns.prices
	if range == "scans" or range == "scans-all" then
		local scans = prices.scans(itemId, house)
		if scans then
			local first = 1
			if range == "scans" and scans.n > 0 then
				local since = scans.times[scans.n] - HOURLY_RANGE_DAYS * 86400
				while first < scans.n and scans.times[first] <= since do
					first = first + 1
				end
			end
			local ticks, lastDay = {}, nil
			for i = first, scans.n do
				local day = scans.labels[i] and scans.labels[i]:match("^0?(%d+ %a+)")
				if day ~= lastDay then
					ticks[i], lastDay = day, day
				end
			end
			local spec = {
				n = scans.n, first = first, labels = scans.labels, ticks = ticks, live = live, perScan = true, range = range,
				lines = { { name = "Median of the scan", color = COLORS.low, values = scans.values } },
				emptyText = "No hourly prices of this item.",
			}
			if live and liveTime then placeInScans(spec, scans, first, liveTime) end
			return spec
		end
		range = nil
	end

	local low = prices.series(itemId, "low", house)
	if not low then return nil end
	local sale = prices.series(itemId, "sale", house)
	local sold = prices.series(itemId, "sold", house)
	local median = prices.series(itemId, "median", house)
	local stats = prices.stats(itemId, house)
	local days = prices.days()
	local n = low.n
	local first = math.max(n - (tonumber(range) or n) + 1, 1)
	local everyDay = n - first < 10
	local labels, ticks = {}, {}
	for i = 1, n do
		local name = dayName(days[i])
		labels[i] = name.long
		if name.monday or everyDay then ticks[i] = name.short end
	end

	-- Data from before the lowest listing was recorded has the median only.
	local hasLow = false
	for i = 1, n do
		if low.values[i] then
			hasLow = true
			break
		end
	end
	local lines
	if hasLow then
		lines = { { name = "Lowest listing", color = COLORS.low, values = low.values },
			{ name = "Sale price", color = COLORS.sale, values = sale.values } }
	else
		lines = { { name = "Median", color = COLORS.low, values = median.values } }
	end
	local band = hasLow and stats and stats["low.p25"] and stats["low.p75"] and { stats["low.p25"], stats["low.p75"] } or nil
	local spec = {
		n = n, first = first, labels = labels, ticks = ticks, lines = lines, band = band, live = live,
		bars = { name = "Sold (estimate)", values = sold.values },
	}
	if live and liveTime then placeInDays(spec, days, n, first, liveTime, everyDay) end
	return spec
end

ns.chart = {
	create = create,
	draw = draw,
	itemSpec = itemSpec,
	HOURLY_RANGE_DAYS = HOURLY_RANGE_DAYS,
	dayName = dayName,
	countText = countText,
	COLORS = COLORS,
}
