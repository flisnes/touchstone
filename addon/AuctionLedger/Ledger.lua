-- The ledger view: the trade log (Trades.lua) with the settings as a fourth
-- view. It is shown as the Ledger tab of the auction house window and in a
-- window of its own (/ledger trades, /ledger settings), which also opens away
-- from an auctioneer.
--
-- The tab is added with LibAHTab when another addon has loaded that library
-- (Auctionator and TradeSkillMaster bundle it), so that the tabs of all addons
-- line up. Without the library the tab is added here by the same method as
-- LibAHTab's (MIT licence, plusmouse): a button beside Blizzard's tabs that is
-- not in Blizzard's tab list, and SetDisplayMode({}) to hide Blizzard's view.
-- Adding a tab with Blizzard's PanelTemplates functions taints the window.
local _, ns = ...

local db
local WINDOW_WIDTH, WINDOW_HEIGHT = 660, 406
local AH_WIDTH, AH_HEIGHT = 800, 538      -- used if the window does not tell its size
local PADDING = 16
local MARGIN_STEP = 5
local TAB_ID, TAB_TEXT, TITLE = "AuctionLedger", "Ledger", "Auction Ledger"

-- The key that shows the price history of the item under the mouse. It is a
-- key binding of the game (Bindings.xml), so the game's key binding options
-- list and change it too.
local BINDING = "AUCTIONLEDGER_ITEM"
local MODIFIER_KEYS = { LSHIFT = true, RSHIFT = true, LCTRL = true, RCTRL = true, LALT = true, RALT = true,
	LMETA = true, RMETA = true, UNKNOWN = true }

local function bindingKey()
	return (GetBindingKey(BINDING))
end

-- Binds key in place of the current keys, or with nil removes them.
local function setBindingKey(key)
	if InCombatLockdown and InCombatLockdown() then
		ns.say("Key bindings cannot be changed in combat.")
		return
	end
	for _, old in ipairs({ GetBindingKey(BINDING) }) do
		SetBinding(old)
	end
	if key then
		local action = GetBindingAction and GetBindingAction(key) or ""
		if action ~= "" and action ~= BINDING then
			ns.say("%s was the key for %s. It now shows the price history.", key, _G["BINDING_NAME_" .. action] or action)
		end
		SetBinding(key, BINDING)
	end
	if SaveBindings and GetCurrentBindingSet then SaveBindings(GetCurrentBindingSet()) end
end

-- The settings, in a frame that covers f. top is the offset of the view
-- buttons from f's top edge.
local function createSettings(f, top)
	local s = CreateFrame("Frame", nil, f)
	s:SetAllPoints(f)
	s:Hide()
	local y = top - 40
	local function text(font, x)
		local t = s:CreateFontString(nil, "OVERLAY", font)
		t:SetPoint("TOPLEFT", x, y)
		t:SetJustifyH("LEFT")
		return t
	end
	local function button(label, width, x)
		local b = ns.createButton(s, label, width)
		b:SetPoint("TOPLEFT", x, y + 5)
		return b
	end

	s.checks = {}
	for i, option in ipairs(ns.options) do
		local check = CreateFrame("CheckButton", nil, s, "UICheckButtonTemplate")
		check:SetSize(24, 24)
		check:SetPoint("TOPLEFT", PADDING - 4, y + 5)
		check:SetScript("OnClick", function(self)
			option.set(self:GetChecked() and true or false)
			s.refresh()
		end)
		check.option = option
		text("GameFontHighlight", PADDING + 26):SetText(option.text)
		s.checks[i] = check
		y = y - 26
	end

	s.less = button("-", 24, PADDING + 26)
	s.more = button("+", 24, PADDING + 52)
	s.margin = text("GameFontHighlight", PADDING + 84)
	s.less:SetScript("OnClick", function()
		ns.vendorMargin(-MARGIN_STEP)
		s.refresh()
	end)
	s.more:SetScript("OnClick", function()
		ns.vendorMargin(MARGIN_STEP)
		s.refresh()
	end)

	y = y - 34
	s.keySet = button("Set key", 90, PADDING)
	s.keyClear = button("Clear", 60, PADDING + 94)
	s.key = text("GameFontHighlight", PADDING + 162)
	-- While a key is awaited, this frame takes every key press.
	s.capturing = false
	s.catcher = CreateFrame("Frame", nil, s)
	s.catcher:EnableKeyboard(false)
	s.stopCapture = function()
		s.capturing = false
		s.catcher:EnableKeyboard(false)
	end
	s.catcher:SetScript("OnKeyDown", function(_, key)
		if not s.capturing or MODIFIER_KEYS[key] then return end
		s.stopCapture()
		if key ~= "ESCAPE" then
			setBindingKey((IsAltKeyDown() and "ALT-" or "") .. (IsControlKeyDown() and "CTRL-" or "")
				.. (IsShiftKeyDown() and "SHIFT-" or "") .. key)
		end
		s.refresh()
	end)
	s.keySet:SetScript("OnClick", function()
		if s.capturing then
			s.stopCapture()
		else
			s.capturing = true
			s.catcher:EnableKeyboard(true)
		end
		s.refresh()
	end)
	s.keyClear:SetScript("OnClick", function()
		s.stopCapture()
		setBindingKey(nil)
		s.refresh()
	end)
	s:SetScript("OnHide", s.stopCapture)

	y = y - 40
	s.house = text("GameFontHighlight", PADDING)
	y = y - 22
	s.houseButtons = { button("Previous", 80, PADDING), button("Next", 80, PADDING + 84),
		button("Detect", 80, PADDING + 168) }
	for i, delta in ipairs({ -1, 1 }) do
		s.houseButtons[i]:SetScript("OnClick", function()
			ns.house.step(delta)
			s.refresh()
		end)
	end
	s.houseButtons[3]:SetScript("OnClick", function()
		ns.house.detect()
		s.refresh()
	end)
	y = y - 32
	s.data = text("GameFontDisableSmall", PADDING)

	local source = s:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
	source:SetPoint("BOTTOMLEFT", PADDING, 14)
	source:SetText(ns.sourceText)

	s.refresh = function()
		for _, check in ipairs(s.checks) do
			check:SetChecked(check.option.get())
		end
		s.margin:SetText("Auctions are marked up to " .. tostring(ns.vendorMargin()) .. "% above the vendor price")
		local key = bindingKey()
		s.keySet:SetText(s.capturing and "Press a key" or "Set key")
		s.keyClear:SetEnabled(key ~= nil)
		s.key:SetText("Key for the price history of the item under the mouse: "
			.. (key and (GetBindingText and GetBindingText(key) or key) or "not set"))
		local house = ns.house.name()
		s.house:SetText("Prices are from: " .. (house or "no auction house"))
		for _, b in ipairs(s.houseButtons) do
			b:SetEnabled(house ~= nil)
		end
		s.data:SetText(ns.house.dataText())
	end
	s:SetScript("OnShow", s.refresh)
	return s
end

-- Builds the trade view and the settings in frame f. f.showTrades and
-- f.showSettings switch between them.
local function createLedger(f, width, height, top)
	ns.createTradesView(f, width, height, top)
	local settings = createSettings(f, top)
	local button = ns.createButton(f, "Settings", 90)
	button:SetPoint("TOPLEFT", PADDING + #f.viewButtons * 94, top)
	f.settings = settings

	f.onView = function()
		settings:Hide()
		button:SetEnabled(true)
	end
	f.showTrades = function()
		f.content:Show()
		f.onView()
		ns.refreshTradesView(f)
	end
	f.showSettings = function()
		f.content:Hide()
		settings:Show()
		settings.refresh()
		button:SetEnabled(false)
		ns.refreshTradesView(f)     -- enables every view button
	end
	button:SetScript("OnClick", f.showSettings)
end

-- The window

local window

local function createWindow()
	local f = CreateFrame("Frame", "AuctionLedgerTrades", UIParent, "BasicFrameTemplateWithInset")
	f:SetSize(WINDOW_WIDTH, WINDOW_HEIGHT)
	f:SetPoint("CENTER")
	f:SetFrameStrata("DIALOG")
	f:SetMovable(true)
	f:EnableMouse(true)
	f:RegisterForDrag("LeftButton")
	f:SetScript("OnDragStart", f.StartMoving)
	f:SetScript("OnDragStop", f.StopMovingOrSizing)
	table.insert(UISpecialFrames, "AuctionLedgerTrades")
	f.title = f:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
	f.title:SetPoint("TOP", 0, -5)
	f.title:SetText(TITLE)
	createLedger(f, WINDOW_WIDTH, WINDOW_HEIGHT, -30)
	f:Hide()
	return f
end

-- Opens the window on the trades or on the settings, or closes it if it
-- already shows that.
local function toggleWindow(wantSettings)
	if not db then return end
	window = window or createWindow()
	if window:IsShown() and window.settings:IsShown() == wantSettings then
		window:Hide()
		return
	end
	if wantSettings then window.showSettings() else window.showTrades() end
	window:Show()
end

ns.commands.trades = function() toggleWindow(false) end
ns.commands.settings = function() toggleWindow(true) end

-- The tab of the auction house window

local host

-- Used without LibAHTab. False if the client's auction house window is not
-- built as expected, in which case there is no tab.
local function createOwnTab()
	local tabs = AuctionHouseFrame.Tabs
	local last = type(tabs) == "table" and tabs[#tabs]
	if not last or not AuctionHouseFrame.SetDisplayMode or not PanelTemplates_SelectTab then return false end
	local ok, tab = pcall(CreateFrame, "Button", "AuctionLedgerTabButton", AuctionHouseFrame,
		"AuctionHouseFrameDisplayModeTabTemplate")
	if not ok or not tab then return false end
	tab:SetText(TAB_TEXT)
	if PanelTemplates_TabResize then PanelTemplates_TabResize(tab, 20, nil, 70) end
	tab:SetPoint("TOPLEFT", last, "TOPRIGHT", 3, 0)
	PanelTemplates_DeselectTab(tab)
	tab:SetScript("OnClick", function()
		AuctionHouseFrame:SetDisplayMode({})
		AuctionHouseFrame.displayMode = nil
		for _, other in ipairs(tabs) do
			PanelTemplates_DeselectTab(other)
		end
		PanelTemplates_SelectTab(tab)
		if AuctionHouseFrame.SetTitle then AuctionHouseFrame:SetTitle(TITLE) end
		host:Show()
	end)
	hooksecurefunc(AuctionHouseFrame, "SetDisplayMode", function(_, mode)
		if mode ~= nil and #mode > 0 then
			host:Hide()
			PanelTemplates_DeselectTab(tab)
		end
	end)
	return true
end

local function createTab()
	if host or not AuctionHouseFrame then return end
	local width, height = AuctionHouseFrame:GetWidth(), AuctionHouseFrame:GetHeight()
	if not width or not height or width < 100 or height < 100 then
		width, height = AH_WIDTH, AH_HEIGHT
	end
	-- The area below the title bar and above the row of tabs.
	host = CreateFrame("Frame", "AuctionLedgerTab", AuctionHouseFrame)
	host:SetPoint("TOPLEFT", 4, -24)
	host:SetPoint("BOTTOMRIGHT", -4, 27)
	host:EnableMouse(true)
	local background = host:CreateTexture(nil, "BACKGROUND")
	background:SetAllPoints()
	background:SetColorTexture(0, 0, 0, 0.45)
	-- The view buttons start below the portrait in the window's corner.
	createLedger(host, width - 8, height - 51, -40)
	host:Hide()

	local lib = LibStub and LibStub("LibAHTab-1-0", true)
	if lib then
		lib:CreateTab(TAB_ID, host, TAB_TEXT, TITLE)
	else
		createOwnTab()
	end
end

ns.onLogin[#ns.onLogin + 1] = function(saved)
	db = saved
	local frame = CreateFrame("Frame")
	-- The auction house window exists once it has been opened.
	frame:SetScript("OnEvent", createTab)
	pcall(frame.RegisterEvent, frame, "AUCTION_HOUSE_SHOW")
end
