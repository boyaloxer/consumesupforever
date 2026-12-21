-- Consumes Up Forever: the options window that /cuf opens. It is laid out like
-- Leatrix Plus's: the pages down the left, tick boxes on the right, a darker
-- strip along the bottom. One page of settings, then a page per kind of
-- consumable, each a scrolling list to tick from.
local ADDON, ns = ...
local CP = ns.CP

local Options = {}
ns.Options = Options

local PANEL_NAME = "ConsumesUpForeverOptions"
local PARCHMENT = "Interface\\ACHIEVEMENTFRAME\\UI-GuildAchievement-Parchment-Horizontal-Desaturated.png"
local WIDTH, HEIGHT = 640, 430
local FOOT = 48               -- the strip along the bottom
local MENU = 130              -- the page list down the left
local LEFT, RIGHT = 146, 400  -- where a page's two columns start
local TOP = -72               -- a page's first heading
local ROW = 20
local LIST_TOP = TOP - 24     -- the first line of a list
local LIST_ROWS = math.floor((HEIGHT - FOOT + LIST_TOP - 6) / ROW)
local MAIN_HAND, OFF_HAND = 16, 17

local GetMetadata = (C_AddOns and C_AddOns.GetAddOnMetadata) or GetAddOnMetadata

local panel
local pages = {}      -- in menu order: { frame = the page, button = its entry in the page list, key = the kind of consumable }
local ticks = {}      -- the tick boxes of the settings page, to match them to the settings
local shown = 1       -- the page that is open
local list            -- the page all the kinds of consumable share
local capture

-- ---------------------------------------------------------------------------
-- Parts
-- ---------------------------------------------------------------------------

local function Bar(width, height, anchor, r, g, b, a, crop)
	local bar = panel:CreateTexture(nil, "BORDER")
	bar:SetTexture(PARCHMENT)
	bar:SetSize(width, height)
	bar:SetPoint(anchor)
	bar:SetVertexColor(r, g, b, a)
	if crop then
		bar:SetTexCoord(0.09, 1, 0, 1)
	end
end

-- Tips sit beside the window, on the side that has room.
local function AnchorTip(tooltip)
	tooltip:SetOwner(panel, "ANCHOR_NONE")
	local room = UIParent:GetRight() * UIParent:GetEffectiveScale() - panel:GetRight() * panel:GetEffectiveScale()
	if room < 250 * tooltip:GetEffectiveScale() then
		tooltip:SetPoint("TOPRIGHT", panel, "TOPLEFT", 0, 0)
	else
		tooltip:SetPoint("TOPLEFT", panel, "TOPRIGHT", 0, 0)
	end
end

local function ShowTip(self)
	AnchorTip(GameTooltip)
	GameTooltip:SetText(self.tip, nil, nil, nil, nil, true)
end

local function HideTip()
	GameTooltip:Hide()
end

local function Tip(owner, text)
	owner.tip = text
	owner:SetScript("OnEnter", ShowTip)
	owner:SetScript("OnLeave", HideTip)
end

local function ShowPage(index)
	shown = index
	for i, entry in ipairs(pages) do
		entry.frame:SetShown(entry.frame == pages[index].frame)
		entry.button.Selected:SetShown(i == index)
	end
	Options:Refresh()
end

-- A page's entry in the list on the left. Pages of consumables share one frame.
local function Page(title, frame, key)
	local index = #pages + 1
	if not frame then
		frame = CreateFrame("Frame", nil, panel)
		frame:SetAllPoints(panel)
		frame:Hide()
		local heading = frame:CreateFontString(nil, "ARTWORK", "GameFontNormalLarge")
		heading:SetPoint("TOPLEFT", LEFT, -16)
		heading:SetText(title)
		frame.Heading = heading
	end

	local button = CreateFrame("Button", nil, panel)
	button:SetSize(MENU - 18, ROW)
	button:SetPoint("TOPLEFT", 16, TOP - (index - 1) * ROW)
	local hover = button:CreateTexture(nil, "BACKGROUND")
	hover:SetAllPoints()
	hover:SetColorTexture(0.3, 0.3, 0, 0.8)
	hover:SetAlpha(0.7)
	hover:Hide()
	button.Selected = button:CreateTexture(nil, "BACKGROUND")
	button.Selected:SetAllPoints()
	button.Selected:SetColorTexture(0.3, 0.3, 0, 0.8)
	button.Selected:Hide()
	local label = button:CreateFontString(nil, "ARTWORK", "GameFontNormal")
	label:SetPoint("LEFT", 16, 0)
	label:SetText(title)
	button.Label = label
	button:SetScript("OnEnter", function() hover:Show() end)
	button:SetScript("OnLeave", function() hover:Hide() end)
	button:SetScript("OnClick", function() ShowPage(index) end)

	pages[index] = { frame = frame, button = button, key = key, title = title }
	return frame
end

local function Heading(page, text, x, y)
	local label = page:CreateFontString(nil, "ARTWORK", "GameFontNormal")
	label:SetPoint("TOPLEFT", x, y)
	label:SetText(text)
	return label
end

local function Box(page, x, y)
	local box = CreateFrame("CheckButton", nil, page, "ChatConfigCheckButtonTemplate")
	box:SetPoint("TOPLEFT", x, y)
	return box
end

-- A tick box. get() reads its setting, set(on) changes it.
local function Tick(page, text, tip, x, y, get, set)
	local box = Box(page, x, y)
	box.Label = box:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
	box.Label:SetPoint("LEFT", 24, 0)
	box.Label:SetText(text)
	box:SetHitRectInsets(0, -box.Label:GetStringWidth() - 4, 0, 0) -- the words are clickable too
	box.get = get
	Tip(box, tip)
	box:SetScript("OnClick", function(self)
		set(self:GetChecked() and true or false)
		Options:Refresh() -- a setting that could not change gets its old tick back
	end)
	ticks[#ticks + 1] = box
	return box
end

local function Button(parent, text, width, tip)
	local button = CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
	button:SetSize(width, 22)
	button:SetText(text)
	if tip then
		Tip(button, tip)
	end
	return button
end

-- ---------------------------------------------------------------------------
-- Choosing the key
-- ---------------------------------------------------------------------------

local MODIFIER_KEYS = {
	LSHIFT = true, RSHIFT = true, LCTRL = true, RCTRL = true, LALT = true, RALT = true,
	LMETA = true, RMETA = true, UNKNOWN = true,
}
local MOUSE_KEYS = { MiddleButton = "BUTTON3", Button4 = "BUTTON4", Button5 = "BUTTON5" }

local function WithModifiers(key)
	local prefix = ""
	if IsAltKeyDown() then prefix = prefix .. "ALT-" end
	if IsControlKeyDown() then prefix = prefix .. "CTRL-" end
	if IsShiftKeyDown() then prefix = prefix .. "SHIFT-" end
	return prefix .. key
end

-- Dims the screen and takes the next key (or mouse button 3-5) as the key.
local function BeginKeyCapture()
	if not capture then
		capture = CreateFrame("Frame", nil, UIParent)
		capture:SetFrameStrata("FULLSCREEN_DIALOG")
		capture:SetAllPoints(UIParent)
		capture:EnableMouse(true)
		capture:EnableKeyboard(true)
		capture:SetPropagateKeyboardInput(false)
		local shade = capture:CreateTexture(nil, "BACKGROUND")
		shade:SetAllPoints()
		shade:SetColorTexture(0, 0, 0, 0.6)
		local text = capture:CreateFontString(nil, "OVERLAY", "GameFontNormalHuge")
		text:SetPoint("CENTER", 0, 40)
		text:SetText("Press the key for Consumes Up Forever")
		local sub = capture:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
		sub:SetPoint("TOP", text, "BOTTOM", 0, -10)
		sub:SetText("Modifiers and mouse buttons 3-5 work too. Esc cancels.")
		local function Done(key)
			capture:Hide()
			if key then
				CP:Bind(key)
			end
		end
		capture:SetScript("OnKeyDown", function(_, key)
			if key == "ESCAPE" then
				Done(nil)
			elseif not MODIFIER_KEYS[key] then
				Done(WithModifiers(key))
			end
		end)
		capture:SetScript("OnMouseDown", function(_, button)
			local key = MOUSE_KEYS[button]
			if key then
				Done(WithModifiers(key))
			else
				Done(nil) -- left and right stay for clicking
			end
		end)
		capture:EnableMouseWheel(true)
		capture:SetScript("OnMouseWheel", function(_, delta)
			Done(WithModifiers(delta > 0 and "MOUSEWHEELUP" or "MOUSEWHEELDOWN"))
		end)
	end
	capture:Show()
end

-- ---------------------------------------------------------------------------
-- The settings page
-- ---------------------------------------------------------------------------

local CHECK_LINES = 13

local function BuildSettingsPage()
	local page = Page("Settings")

	Heading(page, "Button", LEFT, TOP)
	Tick(page, "Show the button",
		"If checked, the Consumes Up Forever button is on your screen: its picture is the consumable the next press uses, "
			.. "and the addon's own picture when there is nothing left to use."
			.. "|n|nPoint at it for the list. Hold Shift and drag it with the left button to move it. "
			.. "The key works with the button hidden too.",
		LEFT, TOP - ROW, function()
			return CP.db.button.shown
		end, function(on)
			CP:SetShown(on)
		end)
	Tick(page, "Lock it in place",
		"If checked, Shift + left-drag no longer moves the button.",
		LEFT, TOP - 2 * ROW, function()
			return CP.db.button.locked
		end, function(on)
			CP:SetLocked(on)
		end)
	local reset = Button(page, "Reset its place", 120, "Puts the button back below the middle of the screen.")
	reset:SetPoint("TOPLEFT", LEFT + 2, TOP - 3 * ROW - 4)
	reset:SetScript("OnClick", function()
		CP:ResetPlace()
	end)

	Tick(page, "Show the minimap button",
		"If checked, Consumes Up Forever has a button on the minimap: a click opens this window, and pointing at it "
			.. "lists what is up and what is not.|n|n/cuf opens this window too.",
		LEFT, TOP - 5 * ROW, function()
			return CP:MinimapShown()
		end, function(on)
			CP:SetMinimap(on)
		end)

	Heading(page, "Key", LEFT, TOP - 7 * ROW)
	panel.Key = Button(page, "", 120,
		"Click, then press the key that uses the next consumable. Modifiers and mouse buttons 3-5 work too."
			.. "|n|nThe key is also in the game's Key Bindings, under AddOns.")
	panel.Key:SetPoint("TOPLEFT", LEFT + 2, TOP - 8 * ROW)
	panel.Key:SetScript("OnClick", function()
		BeginKeyCapture()
	end)
	panel.ClearKey = Button(page, "Clear", 56)
	panel.ClearKey:SetPoint("LEFT", panel.Key, "RIGHT", 6, 0)
	panel.ClearKey:SetScript("OnClick", function()
		CP:Bind(nil)
	end)

	Heading(page, "Chat", LEFT, TOP - 10 * ROW)
	Tick(page, "Say why a press did nothing",
		"If checked, a press that uses nothing says why in the chat window: everything is up, or which ticked "
			.. "consumables are not in your bags.",
		LEFT, TOP - 11 * ROW, function()
			return CP.db.chat
		end, function(on)
			CP.db.chat = on
		end)

	-- Renewing early: a slider from 0 (off) to CP.EARLY_MAX minutes.
	Heading(page, "Renew early", LEFT, TOP - 13 * ROW)
	local early = CreateFrame("Slider", nil, page)
	early:SetOrientation("HORIZONTAL")
	early:SetSize(130, 14)
	early:SetPoint("TOPLEFT", LEFT + 4, TOP - 14 * ROW - 2)
	local track = early:CreateTexture(nil, "BACKGROUND")
	track:SetPoint("LEFT")
	track:SetPoint("RIGHT")
	track:SetHeight(6)
	track:SetColorTexture(0, 0, 0, 0.45)
	local thumb = early:CreateTexture(nil, "ARTWORK")
	thumb:SetSize(10, 16)
	thumb:SetColorTexture(0.7, 0.6, 0.2, 0.9)
	early:SetThumbTexture(thumb)
	early:EnableMouse(true)
	early:SetMinMaxValues(0, CP.EARLY_MAX)
	early:SetValueStep(1)
	early:SetObeyStepOnDrag(true)
	early.Label = early:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
	early.Label:SetPoint("LEFT", early, "RIGHT", 8, 0)
	early:SetScript("OnValueChanged", function(_, value)
		CP:SetEarly(value)
		Options:Refresh()
	end)
	early:EnableMouseWheel(true)
	early:SetScript("OnMouseWheel", function(self, delta)
		self:SetValue(CP:Early() + (delta > 0 and 1 or -1))
	end)
	Tip(early, "How much time a buff must have left to count as up. A ticked consumable with less than this left "
		.. "is used again, so that it does not run out in the middle of a fight."
		.. "|n|nOff: a consumable is used only once its buff has run out."
		.. "|n|nA buff is never renewed with more than half of its time left.")
	panel.Early = early

	Heading(page, "Ticked now", RIGHT, TOP)
	panel.Summary = page:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
	panel.Summary:SetPoint("TOPLEFT", RIGHT, TOP - ROW)
	panel.Summary:SetWidth(WIDTH - RIGHT - 16)
	panel.Summary:SetJustifyH("LEFT")
	panel.Check = {}
	for i = 1, CHECK_LINES do
		local name = page:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
		name:SetPoint("TOPLEFT", RIGHT, TOP - ROW - 4 - i * 16)
		name:SetWidth(WIDTH - RIGHT - 16)
		name:SetJustifyH("LEFT")
		name:SetWordWrap(false)
		panel.Check[i] = name
	end
end

local function RefreshSettingsPage()
	for _, box in ipairs(ticks) do
		box:SetChecked(box.get() and true or false)
	end
	local key = CP:BoundKeyText()
	panel.Key:SetText(key and ("Key: " .. key) or "Set a key")
	panel.ClearKey:SetShown(key ~= nil)
	local minutes = CP:Early()
	panel.Early:SetValue(minutes)
	panel.Early.Label:SetText(minutes > 0 and string.format("under %d min left", minutes) or "Off")

	local lines = CP:Lines()
	local sum = CP:Summary()
	if sum.total == 0 then
		panel.Summary:SetText("Nothing yet. Tick your consumables on the pages to the left.")
	elseif sum.ready then
		panel.Summary:SetText("|cff40ff40Everything is up.|r")
	else
		panel.Summary:SetText(string.format("%d of %d up.", sum.done, sum.total))
	end
	for i, fs in ipairs(panel.Check) do
		local line = lines[i]
		if line and i == CHECK_LINES and #lines > CHECK_LINES then
			fs:SetText(string.format("|cff909090... and %d more (/cuf status)|r", #lines - CHECK_LINES + 1))
		elseif line then
			fs:SetText(line.left .. ": " .. line.right)
		else
			fs:SetText("")
		end
	end
end

-- ---------------------------------------------------------------------------
-- The pages of consumables: one list, filled for the page that is open
-- ---------------------------------------------------------------------------

local NAME_X = 44             -- where a line's name starts, after its tick box and picture
local HAND_X = { [MAIN_HAND] = 0, [OFF_HAND] = 26 }

local function RowTip(row)
	local entry = row.entry
	if not entry then return end
	AnchorTip(GameTooltip)
	local ok = GameTooltip.SetItemByID and pcall(GameTooltip.SetItemByID, GameTooltip, entry.id)
	if not ok then
		ok = pcall(GameTooltip.SetHyperlink, GameTooltip, "item:" .. entry.id)
	end
	if not ok then GameTooltip:SetText(entry.name) end
	GameTooltip:AddLine(" ")
	if entry.page == "weapon" then
		GameTooltip:AddLine("Tick MH or OH: Consumes Up Forever puts it on that weapon when the weapon has no "
			.. (entry.imbue and "poison or other imbue" or "stone or oil") .. " on it.", 0.2, 1, 0.6, true)
		GameTooltip:AddLine("A hand takes one stone or oil and one imbue.", 0.6, 0.6, 0.6, true)
	else
		GameTooltip:AddLine("Ticked: Consumes Up Forever uses it when its buff is not on you.", 0.2, 1, 0.6, true)
		if entry.group then
			GameTooltip:AddLine("Only one of the " .. entry.groupName .. " group can be ticked: the game keeps one of "
				.. "them on you.", 0.6, 0.6, 0.6, true)
		end
	end
	GameTooltip:Show()
end

local function MakeRow(index)
	local row = CreateFrame("Frame", nil, list)
	row:SetSize(WIDTH - LEFT - 40, ROW)
	row:SetPoint("TOPLEFT", LEFT, LIST_TOP - (index - 1) * ROW)
	row:EnableMouse(true)
	row:SetScript("OnEnter", RowTip)
	row:SetScript("OnLeave", HideTip)

	row.Boxes = {}
	for slot, x in pairs(HAND_X) do
		local box = Box(row, x, 2)
		box:SetHitRectInsets(0, 0, 0, 0)
		box:SetScript("OnClick", function(self)
			local entry = row.entry
			if not entry then return end
			local on = self:GetChecked() and true or false
			if entry.page == "weapon" then
				CP:SetHandPick(slot, entry.id, on)
			else
				CP:SetPicked(entry.id, on)
			end
			Options:Refresh()
		end)
		box:SetScript("OnEnter", function() RowTip(row) end)
		box:SetScript("OnLeave", HideTip)
		row.Boxes[slot] = box
	end

	row.Icon = row:CreateTexture(nil, "ARTWORK")
	row.Icon:SetSize(16, 16)
	row.Name = row:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
	row.Name:SetJustifyH("LEFT")
	row.Name:SetWordWrap(false)
	row.Group = row:CreateFontString(nil, "ARTWORK", "GameFontDisableSmall")
	row.Group:SetPoint("RIGHT", row, "RIGHT", -64, 0)
	row.Group:SetJustifyH("RIGHT")
	row.Bags = row:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
	row.Bags:SetPoint("RIGHT", row, "RIGHT", 0, 0)
	row.Bags:SetJustifyH("RIGHT")
	return row
end

local function BuildList()
	list = CreateFrame("Frame", nil, panel)
	list:SetAllPoints(panel)
	list:Hide()
	list.Heading = list:CreateFontString(nil, "ARTWORK", "GameFontNormalLarge")
	list.Heading:SetPoint("TOPLEFT", LEFT, -16)
	list.Hint = list:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
	list.Hint:SetPoint("TOPLEFT", LEFT, -42)
	list.Hint:SetWidth(WIDTH - LEFT - 190)
	list.Hint:SetJustifyH("LEFT")
	list.Columns = list:CreateFontString(nil, "ARTWORK", "GameFontNormalSmall")
	list.Columns:SetPoint("TOPLEFT", LEFT + 3, LIST_TOP + 13)
	list.Columns:SetText("MH   OH")
	list.Empty = list:CreateFontString(nil, "ARTWORK", "GameFontDisable")
	list.Empty:SetPoint("TOPLEFT", LEFT, LIST_TOP - ROW)

	local only = Box(list, WIDTH - 178, -38)
	only.Label = only:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
	only.Label:SetPoint("LEFT", 24, 0)
	only.Label:SetText("Only what is in my bags")
	only:SetHitRectInsets(0, -only.Label:GetStringWidth() - 4, 0, 0)
	Tip(only, "If checked, the lists show only the consumables you carry, and the ones you have ticked.")
	only:SetScript("OnClick", function(self)
		CP.db.onlyBags = self:GetChecked() and true or false
		list.offset = 0
		Options:Refresh()
	end)
	list.Only = only

	list.Rows = {}
	for i = 1, LIST_ROWS do
		list.Rows[i] = MakeRow(i)
	end
	list.items, list.offset = {}, 0

	local slider = CreateFrame("Slider", nil, list)
	slider:SetOrientation("VERTICAL")
	slider:SetSize(12, LIST_ROWS * ROW)
	slider:SetPoint("TOPLEFT", WIDTH - 24, LIST_TOP)
	local track = slider:CreateTexture(nil, "BACKGROUND")
	track:SetAllPoints()
	track:SetColorTexture(0, 0, 0, 0.35)
	local thumb = slider:CreateTexture(nil, "ARTWORK")
	thumb:SetSize(12, 28)
	thumb:SetColorTexture(0.7, 0.6, 0.2, 0.9)
	slider:SetThumbTexture(thumb)
	slider:EnableMouse(true)
	slider:SetMinMaxValues(0, 0)
	slider:SetValueStep(1)
	slider:SetValue(0)
	slider:SetScript("OnValueChanged", function(_, value)
		value = math.floor((value or 0) + 0.5)
		if value ~= list.offset then
			list.offset = value
			Options:Refresh()
		end
	end)
	list.Slider = slider

	list:EnableMouseWheel(true)
	list:SetScript("OnMouseWheel", function(_, delta)
		local most = math.max(0, #list.items - LIST_ROWS)
		local offset = math.min(most, math.max(0, list.offset - delta * 3))
		if offset ~= list.offset then
			list.offset = offset
			Options:Refresh()
		end
	end)
end

local function IsTicked(entry)
	if entry.page == "weapon" then
		return CP:HandPick(MAIN_HAND, entry) or CP:HandPick(OFF_HAND, entry)
	end
	return CP:IsPicked(entry.id)
end

local function RefreshList(page)
	local weapons = page.key == "weapon"
	if list.key ~= page.key then
		list.key, list.offset = page.key, 0
	end
	list.Heading:SetText(page.title)
	list.Columns:SetShown(weapons)
	list.Only:SetChecked(CP.db.onlyBags and true or false)
	if weapons then
		list.Hint:SetText("Tick MH or OH for what goes on your main-hand and off-hand weapon.")
	else
		list.Hint:SetText("Tick what the button keeps up on you.")
	end

	wipe(list.items)
	for _, entry in ipairs(ns.Data) do
		if entry.page == page.key and (IsTicked(entry)
			or (CP:Usable(entry) and (not CP.db.onlyBags or CP.ItemCount(entry.id) > 0))) then
			list.items[#list.items + 1] = entry
		end
	end

	local most = math.max(0, #list.items - LIST_ROWS)
	list.offset = math.min(most, math.max(0, list.offset))
	list.Slider:SetMinMaxValues(0, most)
	list.Slider:SetValue(list.offset)
	list.Slider:SetShown(most > 0)
	list.Empty:SetText(#list.items == 0 and (CP.db.onlyBags and "None of these in your bags." or "None for your class and level.") or "")

	for i, row in ipairs(list.Rows) do
		local entry = list.items[list.offset + i]
		row.entry = entry
		row:SetShown(entry ~= nil)
		if entry then
			local bags = CP.ItemCount(entry.id)
			row.Boxes[OFF_HAND]:SetShown(weapons)
			if weapons then
				row.Boxes[MAIN_HAND]:SetChecked(CP:HandPick(MAIN_HAND, entry))
				row.Boxes[OFF_HAND]:SetChecked(CP:HandPick(OFF_HAND, entry))
			else
				row.Boxes[MAIN_HAND]:SetChecked(CP:IsPicked(entry.id))
			end
			local x = weapons and (NAME_X + 26) or NAME_X
			row.Icon:ClearAllPoints()
			row.Icon:SetPoint("LEFT", row, "LEFT", x - 20, 0)
			row.Icon:SetTexture(CP.ItemIcon(entry.id))
			row.Icon:SetDesaturated(bags == 0)
			row.Name:ClearAllPoints()
			row.Name:SetPoint("LEFT", row, "LEFT", x, 0)
			row.Name:SetText(string.format("%s%s|r |cff707070%d|r", bags > 0 and "|cffffffff" or "|cff909090", entry.name, entry.lvl))
			if weapons then
				row.Group:SetText(entry.imbue and "imbue" or "stone or oil")
			else
				row.Group:SetText(entry.groupName or entry.holiday or "")
			end
			row.Bags:SetText(bags > 0 and ("|cff40ff40" .. bags .. " in bags|r") or "")
		end
	end
end

-- ---------------------------------------------------------------------------
-- The window
-- ---------------------------------------------------------------------------

local function Build()
	panel = CreateFrame("Frame", PANEL_NAME, UIParent)
	tinsert(UISpecialFrames, PANEL_NAME) -- Esc closes it
	panel:Hide()
	panel:SetSize(WIDTH, HEIGHT)
	panel:SetPoint("CENTER")
	panel:SetFrameStrata("DIALOG")
	panel:SetClampedToScreen(true)
	panel:EnableMouse(true)
	panel:SetMovable(true)
	panel:RegisterForDrag("LeftButton")
	panel:SetScript("OnDragStart", function(self) self:StartMoving() end)
	panel:SetScript("OnDragStop", function(self) self:StopMovingOrSizing() end)

	local back = panel:CreateTexture(nil, "BACKGROUND")
	back:SetAllPoints()
	back:SetColorTexture(0.05, 0.05, 0.05, 0.9)
	Bar(WIDTH, FOOT, "BOTTOM", 0.5, 0.5, 0.5, 1.0)
	Bar(WIDTH - MENU, HEIGHT - FOOT + 1, "TOPRIGHT", 0.7, 0.7, 0.7, 0.7, true)
	Bar(MENU, HEIGHT - FOOT + 1, "TOPLEFT", 0.7, 0.7, 0.7, 0.7)

	local title = panel:CreateFontString(nil, "ARTWORK", "GameFontNormalLarge")
	title:SetPoint("TOPLEFT", 16, -14)
	title:SetWidth(MENU - 24)                 -- two lines, so it stays out of the page's heading
	title:SetJustifyH("LEFT")
	title:SetWordWrap(true)
	title:SetText("Consumes Up Forever")
	local version = panel:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
	version:SetPoint("TOPLEFT", title, "BOTTOMLEFT", 0, -3)
	local picture = panel:CreateTexture(nil, "ARTWORK")        -- the addon's picture, under the page list
	picture:SetSize(64, 64)
	picture:SetPoint("BOTTOMLEFT", (MENU - 64) / 2, FOOT + 16)
	picture:SetTexture(CP.ICON)
	version:SetText(GetMetadata and GetMetadata(ADDON, "Version") or "")

	local close = CreateFrame("Button", nil, panel)
	close:SetSize(30, 30)
	close:SetPoint("TOPRIGHT", 0, 0)
	close:SetNormalTexture("Interface\\Buttons\\UI-Panel-MinimizeButton-Up")
	close:SetHighlightTexture("Interface\\Buttons\\UI-Panel-MinimizeButton-Highlight")
	close:SetPushedTexture("Interface\\Buttons\\UI-Panel-MinimizeButton-Down")
	close:SetScript("OnClick", function() panel:Hide() end)

	BuildSettingsPage()
	BuildList()
	for _, page in ipairs(ns.PAGES) do
		Page(page.title, list, page.key)
	end

	local hint = panel:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
	hint:SetPoint("BOTTOMLEFT", 16, 18)
	hint:SetText("/cuf help lists the commands. List: " .. (ns.DataVersion or "") .. ".")
	local clear = Button(panel, "Untick everything", 140, "Unticks every consumable, on every page.")
	clear:SetHeight(25)
	clear:SetPoint("BOTTOMRIGHT", -16, 10)
	clear:SetScript("OnClick", function()
		CP:ClearAll()
	end)

	panel:SetScript("OnShow", function()
		Options:Refresh()
	end)
	ShowPage(1)
end

-- Makes the window match the settings and what is up.
function Options:Refresh()
	if not panel or not panel:IsShown() then
		return
	end
	local page = pages[shown]
	if page.key then
		RefreshList(page)
	else
		RefreshSettingsPage()
	end
end

function Options:IsShown()
	return panel ~= nil and panel:IsShown()
end

function Options:Toggle()
	if not CP.db then
		return
	end
	if not panel then
		Build()
	end
	panel:SetShown(not panel:IsShown())
end
