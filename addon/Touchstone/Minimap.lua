-- The button at the minimap, and the entry in the game's list of addons there.
--
-- The button is a round icon in the ring that the game's own minimap buttons
-- have, on the rim of the minimap. A click opens or closes the Touchstone
-- window, a right-click the settings, and dragging moves the button along the
-- rim. The settings and /touchstone minimap hide it.
--
-- The game also lists addons in a menu at the minimap, for which the TOC
-- names Touchstone_OnAddonCompartmentClick. That entry stays when the button
-- is hidden.
--
-- This file loads before VendorPrice.lua: the settings list the on/off
-- settings in the order they were added, and the one for the vendor price
-- marks is last, with its margin below it.
--
-- Saved variables:
--   db.minimap = { hide = true or nil, angle = where the button is on the rim,
--                  in degrees counter-clockwise from the right; nil for the default }
local _, ns = ...

local db
local button                      -- made when first shown
local ICON = "Interface\\AddOns\\Touchstone\\Art\\Minimap"
local DEFAULT_ANGLE = 205         -- at the lower left
local RIM = 5                     -- from the minimap's edge out to the button's centre
local ICON_X, ICON_Y = 6, -6      -- the icon's corner in the button, which centres it in the ring

local function place()
	local angle = math.rad(db.minimap.angle or DEFAULT_ANGLE)
	local x, y = math.cos(angle), math.sin(angle)
	-- An addon that makes the minimap square tells so with this function.
	if GetMinimapShape and GetMinimapShape() == "SQUARE" then
		x = math.max(-1, math.min(x * math.sqrt(2), 1))
		y = math.max(-1, math.min(y * math.sqrt(2), 1))
	end
	button:ClearAllPoints()
	button:SetPoint("CENTER", Minimap, "CENTER", x * (Minimap:GetWidth() / 2 + RIM), y * (Minimap:GetHeight() / 2 + RIM))
end

-- While the button is dragged, it is on the rim where the mouse points.
local function follow()
	local centerX, centerY = Minimap:GetCenter()
	local scale = Minimap:GetEffectiveScale()
	local x, y = GetCursorPosition()
	if not centerX or not scale or scale == 0 then return end
	db.minimap.angle = math.deg(math.atan2(y / scale - centerY, x / scale - centerX)) % 360
	place()
end

local function onClick(_, mouseButton)
	if mouseButton == "RightButton" then
		ns.window.toggle("settings")
	else
		ns.window.toggle()
	end
end

local function onEnter(self)
	if self.dragging then return end
	GameTooltip:SetOwner(self, "ANCHOR_LEFT")
	GameTooltip:AddLine("Touchstone")
	GameTooltip:AddLine("Click to open or close the window", 1, 1, 1)
	GameTooltip:AddLine("Right-click for the settings", 1, 1, 1)
	GameTooltip:AddLine("Drag to move this button", 0.6, 0.6, 0.6)
	GameTooltip:Show()
end

local function create()
	-- The name is for addons that gather the buttons at the minimap.
	local b = CreateFrame("Button", "TouchstoneMinimapButton", Minimap)
	b:SetSize(32, 32)
	b:SetFrameStrata("MEDIUM")
	b:SetFrameLevel(8)
	local back = b:CreateTexture(nil, "BACKGROUND")
	back:SetTexture("Interface\\Minimap\\UI-Minimap-Background")
	back:SetSize(24, 24)
	back:SetPoint("TOPLEFT", ICON_X - 2, ICON_Y + 2)
	b.icon = b:CreateTexture(nil, "ARTWORK")
	b.icon:SetTexture(ICON)
	b.icon:SetSize(20, 20)
	b.icon:SetPoint("TOPLEFT", ICON_X, ICON_Y)
	local ring = b:CreateTexture(nil, "OVERLAY")
	ring:SetTexture("Interface\\Minimap\\MiniMap-TrackingBorder")
	ring:SetSize(54, 54)
	ring:SetPoint("TOPLEFT")
	b:SetHighlightTexture("Interface\\Minimap\\UI-Minimap-ZoomButton-Highlight", "ADD")

	b:RegisterForClicks("LeftButtonUp", "RightButtonUp")
	b:RegisterForDrag("LeftButton")
	b:SetScript("OnClick", onClick)
	b:SetScript("OnEnter", onEnter)
	b:SetScript("OnLeave", GameTooltip_Hide)
	-- The icon gives way under the mouse button, as on the game's buttons.
	b:SetScript("OnMouseDown", function(self) self.icon:SetPoint("TOPLEFT", ICON_X + 1, ICON_Y - 1) end)
	b:SetScript("OnMouseUp", function(self) self.icon:SetPoint("TOPLEFT", ICON_X, ICON_Y) end)
	b:SetScript("OnDragStart", function(self)
		self.dragging = true
		self.icon:SetPoint("TOPLEFT", ICON_X, ICON_Y)
		GameTooltip:Hide()
		self:LockHighlight()
		self:SetScript("OnUpdate", follow)
	end)
	b:SetScript("OnDragStop", function(self)
		self.dragging = nil
		self:UnlockHighlight()
		self:SetScript("OnUpdate", nil)
	end)
	-- The rim moves when the minimap is given another size.
	Minimap:HookScript("OnSizeChanged", function()
		if b:IsShown() then place() end
	end)
	return b
end

local function update()
	if not db then return end
	if db.minimap.hide or not Minimap then
		if button then button:Hide() end
		return
	end
	button = button or create()
	place()
	button:Show()
end

local option = {
	text = "Show a button at the minimap",
	get = function() return db ~= nil and not db.minimap.hide end,
	set = function(on)
		if not db then return end
		db.minimap.hide = not on or nil
		update()
	end,
}
ns.options[#ns.options + 1] = option

ns.commands.minimap = function()
	if not db then return end
	option.set(not option.get())
	ns.say("The button at the minimap is %s.", option.get() and "shown" or "hidden")
end

-- Called by the game for a click on Touchstone in its list of addons at the
-- minimap, with the addon's name and the mouse button.
function Touchstone_OnAddonCompartmentClick(_, mouseButton)
	onClick(nil, mouseButton)
end

ns.onLogin[#ns.onLogin + 1] = function(saved)
	db = saved
	if type(db.minimap) ~= "table" then db.minimap = {} end
	update()
end
