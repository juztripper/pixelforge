-- UI primitive builders: small, stateless functions that return ready-to-use
-- Instances, all painted through Theme tokens so the plugin follows Studio's
-- light/dark theme live. `makeSlider` and `makeDropdown` need the plugin's
-- DockWidgetPluginGui (mouse tracking / popup parenting), so all consumers go
-- through `UI.bind(widget)` once and then use the bound table from then on.

local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")

local Theme = require(script.Parent:WaitForChild("Theme"))

local function corner(parent: Instance, radius: number?)
	local c = Instance.new("UICorner")
	c.CornerRadius = UDim.new(0, radius or 4)
	c.Parent = parent
	return c
end

local function stroke(parent: Instance, color: Color3, thickness: number?)
	local s = Instance.new("UIStroke")
	s.Color = color
	s.Thickness = thickness or 1
	s.Parent = parent
	return s
end

-- Theme-registered stroke: repaints with the theme instead of freezing the
-- construction-time colour.
local function themedStroke(parent: Instance, token: string, thickness: number?)
	local s = stroke(parent, Theme.color(token), thickness)
	Theme.apply(s, { Color = token })
	return s
end

local function makeLabel(text: string, parent: Instance, opts: { color: Color3?, font: Enum.Font?, size: number? }?)
	opts = opts or {}
	local l = Instance.new("TextLabel")
	l.BackgroundTransparency = 1
	l.Font = (opts :: any).font or Theme.FONT
	l.TextSize = (opts :: any).size or 14
	l.TextXAlignment = Enum.TextXAlignment.Left
	l.TextYAlignment = Enum.TextYAlignment.Center
	l.Text = text
	l.Size = UDim2.new(1, 0, 0, 22)
	if (opts :: any).color then
		l.TextColor3 = (opts :: any).color
	else
		Theme.apply(l, { TextColor3 = "MainText" })
	end
	l.Parent = parent
	return l
end

-- Default buttons take Studio's neutral button colours; passing `color` makes
-- an accent/pill button that keeps its colour across themes (text stays
-- near-white, which reads on any saturated pill in either theme).
local function makeButton(text: string, parent: Instance, color: Color3?)
	local b = Instance.new("TextButton")
	b.BorderSizePixel = 0
	b.Font = Theme.FONT_MED
	b.TextSize = 14
	b.Text = text
	b.Size = UDim2.new(1, 0, 0, 32)
	b.AutoButtonColor = true
	if color then
		b.BackgroundColor3 = color
		b.TextColor3 = Color3.fromRGB(245, 245, 250)
	else
		Theme.apply(b, { BackgroundColor3 = "Button", TextColor3 = "ButtonText" })
		themedStroke(b, "ButtonBorder", 1)
	end
	corner(b, 4)
	b.Parent = parent
	return b
end

-- Lightweight hover help for controls whose purpose is not obvious from their
-- label alone. The tooltip stays local to the control so it works in every
-- DockWidget without another global overlay or lifecycle dependency.
local function addTooltip(target: GuiObject, text: string)
	local tip = Instance.new("TextLabel")
	tip.Name = "Tooltip"
	tip.Visible = false
	tip.Active = false
	tip.BackgroundTransparency = 0
	tip.BorderSizePixel = 0
	tip.Font = Theme.FONT
	tip.TextSize = 12
	tip.TextWrapped = true
	tip.TextXAlignment = Enum.TextXAlignment.Left
	tip.TextYAlignment = Enum.TextYAlignment.Top
	tip.AnchorPoint = Vector2.new(0.5, 0)
	tip.Position = UDim2.new(0.5, 0, 1, 6)
	tip.Size = UDim2.new(0, 220, 0, 0)
	tip.AutomaticSize = Enum.AutomaticSize.Y
	tip.ZIndex = 100
	tip.Text = text
	Theme.apply(tip, { BackgroundColor3 = "Tooltip", TextColor3 = "MainText" })
	corner(tip, 4)
	themedStroke(tip, "Border", 1)
	local pad = Instance.new("UIPadding")
	pad.PaddingTop = UDim.new(0, 7)
	pad.PaddingBottom = UDim.new(0, 7)
	pad.PaddingLeft = UDim.new(0, 8)
	pad.PaddingRight = UDim.new(0, 8)
	pad.Parent = tip
	tip.Parent = target
	target.MouseEnter:Connect(function() tip.Visible = true end)
	target.MouseLeave:Connect(function() tip.Visible = false end)
	-- A click means the user acted on the control: hide the tip immediately so
	-- it never lingers over a popup the click just opened (the Library kebab
	-- menu used to render under its own tooltip).
	target.InputBegan:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.MouseButton1 then
			tip.Visible = false
		end
	end)
	return tip
end

-- Decorate a button with an icon glyph on the left edge. UIPadding pushes the
-- button's text right so it doesn't overlap the icon (text remains centered
-- inside the padded area). The icon itself is a child of the button so it
-- inherits the same padding; we cancel that with a negative X offset so the
-- icon still sits at the button's true left edge.
local function addLeftIcon(button: GuiButton, assetId: string, opts: { size: number?, color: Color3?, leftInset: number?, gap: number? }?)
	opts = opts or {}
	local size = (opts :: any).size or 16
	local inset = (opts :: any).leftInset or 8
	local gap = (opts :: any).gap or 6
	local padLeft = inset + size + gap

	local pad = Instance.new("UIPadding")
	pad.PaddingLeft = UDim.new(0, padLeft)
	pad.Parent = button

	local img = Instance.new("ImageLabel")
	img.BackgroundTransparency = 1
	img.Image = "rbxassetid://" .. assetId
	img.Size = UDim2.fromOffset(size, size)
	img.AnchorPoint = Vector2.new(0, 0.5)
	img.Position = UDim2.new(0, inset - padLeft, 0.5, 0)
	img.ZIndex = button.ZIndex + 1
	if (opts :: any).color then
		img.ImageColor3 = (opts :: any).color
	else
		Theme.apply(img, { ImageColor3 = "ButtonText" })
	end
	img.Parent = button
	return img
end

local function makeTextBox(default: string, parent: Instance, width: number?)
	local tb = Instance.new("TextBox")
	tb.BorderSizePixel = 0
	tb.Font = Theme.FONT_CODE
	tb.TextSize = 14
	tb.Text = default
	tb.ClearTextOnFocus = false
	tb.Size = UDim2.new(0, width or 60, 0, 26)
	Theme.apply(tb, { BackgroundColor3 = "InputBackground", TextColor3 = "MainText" })
	corner(tb, 4)
	themedStroke(tb, "InputBorder", 1)
	tb.Parent = parent
	return tb
end

local function makeSection(title: string, parent: Instance, order: number)
	local frame = Instance.new("Frame")
	frame.BorderSizePixel = 0
	frame.Size = UDim2.new(1, 0, 0, 0)
	frame.AutomaticSize = Enum.AutomaticSize.Y
	frame.LayoutOrder = order
	Theme.apply(frame, { BackgroundColor3 = "PanelBackground" })
	corner(frame, 4)
	themedStroke(frame, "Border", 1)

	local pad = Instance.new("UIPadding")
	pad.PaddingTop = UDim.new(0, 10)
	pad.PaddingBottom = UDim.new(0, 10)
	pad.PaddingLeft = UDim.new(0, 12)
	pad.PaddingRight = UDim.new(0, 12)
	pad.Parent = frame

	local layout = Instance.new("UIListLayout")
	layout.Padding = UDim.new(0, 8)
	layout.SortOrder = Enum.SortOrder.LayoutOrder
	layout.Parent = frame

	-- Plain title-case bold header, like Studio's own panels (the old version
	-- shouted in ALL-CAPS slate-blue).
	local header = Instance.new("TextLabel")
	header.BackgroundTransparency = 1
	header.Font = Theme.FONT_BOLD
	header.TextSize = 13
	header.TextXAlignment = Enum.TextXAlignment.Left
	header.Text = title
	header.Size = UDim2.new(1, 0, 0, 16)
	header.LayoutOrder = -1
	Theme.apply(header, { TextColor3 = "SubText" })
	header.Parent = frame

	frame.Parent = parent
	return frame
end

-- Collapsible section: same card, but the header is a toggle with a ▶/▼
-- chevron and the body can be hidden. One pattern for every collapse in the
-- plugin (Advanced camera and Adjust used to each hand-roll their own).
local function makeCollapseSection(title: string, parent: Instance, order: number, startOpen: boolean?)
	local frame = makeSection("", parent, order)
	-- Replace the plain header makeSection created with a toggle button.
	for _, c in frame:GetChildren() do
		if c:IsA("TextLabel") then c:Destroy() end
	end

	local body = Instance.new("Frame")
	body.BackgroundTransparency = 1
	body.AutomaticSize = Enum.AutomaticSize.Y
	body.Size = UDim2.new(1, 0, 0, 0)
	body.LayoutOrder = 0
	body.Visible = startOpen == true
	local bodyLayout = Instance.new("UIListLayout")
	bodyLayout.Padding = UDim.new(0, 8)
	bodyLayout.SortOrder = Enum.SortOrder.LayoutOrder
	bodyLayout.Parent = body
	body.Parent = frame

	local header = Instance.new("TextButton")
	header.BackgroundTransparency = 1
	header.AutoButtonColor = false
	header.Font = Theme.FONT_BOLD
	header.TextSize = 13
	header.TextXAlignment = Enum.TextXAlignment.Left
	header.Size = UDim2.new(1, 0, 0, 18)
	header.LayoutOrder = -1
	Theme.apply(header, { TextColor3 = "SubText" })
	header.Parent = frame

	local open = startOpen == true
	local function refresh()
		header.Text = (if open then "▼  " else "▶  ") .. title
		body.Visible = open
	end
	refresh()
	local onToggle: ((boolean) -> ())? = nil
	header.MouseButton1Click:Connect(function()
		open = not open
		refresh()
		if onToggle then onToggle(open) end
	end)

	return {
		frame = frame,
		body = body,
		isOpen = function() return open end,
		setOpen = function(v: boolean)
			open = v
			refresh()
		end,
		setOnToggle = function(fn: (boolean) -> ()) onToggle = fn end,
	}
end

-- Horizontal slider control. Returns { setValue, getValue, frame }.
-- The value readout is an editable TextBox: type an exact number and press
-- Enter for precision the drag can't give. If `step` is set, ± buttons appear
-- flanking the value for nudging. `step` may be a function — evaluated per
-- click so it can depend on state (e.g. yaw/pitch step that scales with FOV).
local function makeSliderImpl(widget: PluginGui, parent: Instance, opts: {
	label: string,
	min: number,
	max: number,
	default: number,
	suffix: string?,
	format: ((number) -> string)?,
	step: (number | (() -> number))?,
	onChange: ((number) -> ())?,
})
	local row = Instance.new("Frame")
	row.BackgroundTransparency = 1
	row.Size = UDim2.new(1, 0, 0, 42)
	row.Parent = parent

	local lbl = Instance.new("TextLabel")
	lbl.BackgroundTransparency = 1
	lbl.Font = Theme.FONT
	lbl.TextSize = 13
	lbl.TextXAlignment = Enum.TextXAlignment.Left
	lbl.Text = opts.label
	lbl.Size = UDim2.new(0.45, 0, 0, 18)
	Theme.apply(lbl, { TextColor3 = "MainText" })
	lbl.Parent = row

	-- Right-anchored container holding optional [-], value box, optional [+].
	local valueGroup = Instance.new("Frame")
	valueGroup.BackgroundTransparency = 1
	valueGroup.AnchorPoint = Vector2.new(1, 0)
	valueGroup.Position = UDim2.new(1, 0, 0, 0)
	valueGroup.Size = UDim2.new(0.55, 0, 0, 18)
	valueGroup.Parent = row
	local valueList = Instance.new("UIListLayout")
	valueList.FillDirection = Enum.FillDirection.Horizontal
	valueList.HorizontalAlignment = Enum.HorizontalAlignment.Right
	valueList.VerticalAlignment = Enum.VerticalAlignment.Center
	valueList.Padding = UDim.new(0, 4)
	valueList.SortOrder = Enum.SortOrder.LayoutOrder
	valueList.Parent = valueGroup

	local valueBox = Instance.new("TextBox")
	valueBox.BackgroundTransparency = 1
	valueBox.BorderSizePixel = 0
	valueBox.Font = Theme.FONT_CODE
	valueBox.TextSize = 13
	valueBox.TextXAlignment = Enum.TextXAlignment.Right
	valueBox.ClearTextOnFocus = false
	valueBox.Size = UDim2.new(0, 64, 1, 0)
	valueBox.LayoutOrder = 2
	Theme.apply(valueBox, { TextColor3 = "MainText" })
	valueBox.Parent = valueGroup

	local track = Instance.new("Frame")
	track.Active = true
	track.BorderSizePixel = 0
	track.Size = UDim2.new(1, 0, 0, 6)
	track.Position = UDim2.new(0, 0, 0, 26)
	Theme.apply(track, { BackgroundColor3 = "InputBackground" })
	corner(track, 3)
	track.Parent = row

	-- Larger invisible hit area for easier clicking/dragging.
	local hit = Instance.new("TextButton")
	hit.Text = ""
	hit.AutoButtonColor = false
	hit.BackgroundTransparency = 1
	hit.Size = UDim2.new(1, 0, 0, 24)
	hit.Position = UDim2.new(0, 0, 0, 17)
	hit.ZIndex = track.ZIndex
	hit.Parent = row

	local fill = Instance.new("Frame")
	fill.BorderSizePixel = 0
	fill.Size = UDim2.new(0, 0, 1, 0)
	Theme.apply(fill, { BackgroundColor3 = "Accent" })
	corner(fill, 3)
	fill.Parent = track

	local thumb = Instance.new("TextButton")
	thumb.Text = ""
	thumb.AutoButtonColor = false
	thumb.BorderSizePixel = 0
	thumb.Size = UDim2.new(0, 14, 0, 14)
	thumb.AnchorPoint = Vector2.new(0.5, 0.5)
	thumb.Position = UDim2.new(0, 0, 0.5, 0)
	Theme.apply(thumb, { BackgroundColor3 = "MainText" })
	corner(thumb, 7)
	themedStroke(thumb, "Border", 1)
	thumb.Parent = track

	local current = opts.default
	local formatter = opts.format or function(v) return string.format("%d%s", math.floor(v + 0.5), opts.suffix or "") end

	local function applyVisual(v: number)
		local t = (v - opts.min) / (opts.max - opts.min)
		t = math.clamp(t, 0, 1)
		fill.Size = UDim2.new(t, 0, 1, 0)
		thumb.Position = UDim2.new(t, 0, 0.5, 0)
		valueBox.Text = formatter(v)
	end

	local function setValue(v: number, fireChange: boolean?)
		v = math.clamp(v, opts.min, opts.max)
		current = v
		applyVisual(v)
		if fireChange and opts.onChange then opts.onChange(v) end
	end
	applyVisual(current)

	-- Typed exact value: parse the leading number out of whatever was typed
	-- (ignoring the suffix), clamp, apply. Garbage reverts to the current value.
	valueBox.FocusLost:Connect(function()
		local n = tonumber(string.match(valueBox.Text, "-?%d+%.?%d*"))
		if n then
			setValue(n, true)
		else
			applyVisual(current)
		end
	end)

	if opts.step then
		local function stepBtn(layoutOrder: number, text: string, direction: number)
			local b = Instance.new("TextButton")
			b.AutoButtonColor = false
			b.Text = text
			b.Font = Theme.FONT_BOLD
			b.TextSize = 14
			b.BorderSizePixel = 0
			b.Size = UDim2.new(0, 20, 0, 18)
			b.LayoutOrder = layoutOrder
			Theme.apply(b, { BackgroundColor3 = "Button", TextColor3 = "ButtonText" })
			corner(b, 3)
			b.Parent = valueGroup
			b.MouseEnter:Connect(function()
				b.BackgroundColor3 = Theme.color("Button", Enum.StudioStyleGuideModifier.Hover)
			end)
			b.MouseLeave:Connect(function()
				b.BackgroundColor3 = Theme.color("Button")
			end)
			b.MouseButton1Click:Connect(function()
				local s = opts.step
				local stepValue: number = if type(s) == "function" then s() else (s :: number)
				setValue(current + direction * stepValue, true)
			end)
		end
		stepBtn(1, "−", -1)
		stepBtn(3, "+", 1)
	end

	local dragging = false
	local dragConn: RBXScriptConnection? = nil

	local function updateFromMouse()
		local size = track.AbsoluteSize
		if size.X <= 0 then return end
		-- widget-relative mouse position works inside plugin DockWidgets where
		-- UserInputService.InputChanged does not fire over the plugin GUI.
		local mouse = widget:GetRelativeMousePosition()
		local t = math.clamp((mouse.X - track.AbsolutePosition.X) / size.X, 0, 1)
		setValue(opts.min + (opts.max - opts.min) * t, true)
	end

	local function stopDrag()
		dragging = false
		if dragConn then
			dragConn:Disconnect()
			dragConn = nil
		end
	end

	local function startDrag()
		if dragging then return end
		dragging = true
		updateFromMouse()
		dragConn = RunService.Heartbeat:Connect(function()
			if not dragging then return end
			updateFromMouse()
		end)
	end

	hit.InputBegan:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.MouseButton1 then
			startDrag()
		end
	end)
	thumb.InputBegan:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.MouseButton1 then
			startDrag()
		end
	end)
	-- Stop on global MouseButton1 release. Listen on multiple sources because
	-- in plugin DockWidget context not all of them fire reliably.
	UserInputService.InputEnded:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.MouseButton1 then
			stopDrag()
		end
	end)
	hit.InputEnded:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.MouseButton1 then
			stopDrag()
		end
	end)
	thumb.InputEnded:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.MouseButton1 then
			stopDrag()
		end
	end)

	return { setValue = setValue, getValue = function() return current end, frame = row }
end

-- Dropdown: label + a button showing the current value with a ▾ chevron;
-- clicking opens a popup listing EVERY option at once (the old ◀ ▶ cycle
-- forced users to click through options blind). The popup parents to the
-- DockWidget itself so it can overhang its row, and flips above the button
-- when there is no room below. Returns { setValue, getValue, setOptions,
-- frame }.
local function makeDropdownImpl(widget: PluginGui, parent: Instance, opts: {
	label: string,
	options: { string },
	default: string,
	onChange: ((string) -> ())?,
})
	local LABEL_W = 90
	local ROW_H, PAD = 24, 4

	local row = Instance.new("Frame")
	row.BackgroundTransparency = 1
	row.Size = UDim2.new(1, 0, 0, 30)
	row.Parent = parent

	local lbl = Instance.new("TextLabel")
	lbl.BackgroundTransparency = 1
	lbl.Font = Theme.FONT
	lbl.TextSize = 13
	lbl.TextXAlignment = Enum.TextXAlignment.Left
	lbl.Text = opts.label
	lbl.Size = UDim2.new(0, LABEL_W, 1, 0)
	Theme.apply(lbl, { TextColor3 = "MainText" })
	lbl.Parent = row
	if opts.label == "" then
		lbl.Visible = false
	end

	local button = Instance.new("TextButton")
	button.AutoButtonColor = false
	button.BorderSizePixel = 0
	button.Font = Theme.FONT
	button.TextSize = 14
	button.TextXAlignment = Enum.TextXAlignment.Left
	button.TextTruncate = Enum.TextTruncate.AtEnd
	button.Size = UDim2.new(1, if opts.label == "" then 0 else -LABEL_W, 0, 26)
	button.Position = UDim2.new(0, if opts.label == "" then 0 else LABEL_W, 0, 2)
	Theme.apply(button, { BackgroundColor3 = "InputBackground", TextColor3 = "MainText" })
	corner(button, 4)
	themedStroke(button, "InputBorder", 1)
	local bpad = Instance.new("UIPadding")
	bpad.PaddingLeft = UDim.new(0, 8)
	bpad.PaddingRight = UDim.new(0, 22)
	bpad.Parent = button
	button.Parent = row

	local chevron = Instance.new("TextLabel")
	chevron.BackgroundTransparency = 1
	chevron.Font = Theme.FONT
	chevron.TextSize = 12
	chevron.Text = "▼"
	chevron.AnchorPoint = Vector2.new(1, 0.5)
	chevron.Position = UDim2.new(1, 14, 0.5, 0) -- cancels the button's right pad
	chevron.Size = UDim2.new(0, 16, 0, 16)
	Theme.apply(chevron, { TextColor3 = "SubText" })
	chevron.Parent = button

	local currentOptions = opts.options
	local current = opts.default
	button.Text = current

	local function setValue(v: string, fireChange: boolean?)
		current = v
		button.Text = v
		if fireChange and opts.onChange then opts.onChange(v) end
	end

	local popupOpen = false
	local function openPopup()
		if popupOpen then return end
		popupOpen = true

		local catcher = Instance.new("TextButton")
		catcher.Text = ""
		catcher.AutoButtonColor = false
		catcher.BackgroundTransparency = 1
		catcher.BorderSizePixel = 0
		catcher.Size = UDim2.fromScale(1, 1)
		catcher.ZIndex = 149
		catcher.Parent = widget

		local menu = Instance.new("ScrollingFrame")
		menu.BorderSizePixel = 0
		menu.ZIndex = 150
		menu.ScrollBarThickness = 6
		menu.CanvasSize = UDim2.new()
		menu.AutomaticCanvasSize = Enum.AutomaticSize.Y
		Theme.apply(menu, { BackgroundColor3 = "InputBackground", ScrollBarImageColor3 = "ScrollBar" })
		corner(menu, 4)
		themedStroke(menu, "InputBorder", 1)
		local mpad = Instance.new("UIPadding")
		mpad.PaddingTop = UDim.new(0, PAD)
		mpad.PaddingBottom = UDim.new(0, PAD)
		mpad.Parent = menu
		local mlist = Instance.new("UIListLayout")
		mlist.SortOrder = Enum.SortOrder.LayoutOrder
		mlist.Parent = menu

		local function close()
			popupOpen = false
			pcall(function() menu:Destroy() end)
			pcall(function() catcher:Destroy() end)
		end
		catcher.MouseButton1Click:Connect(close)

		for i, option in currentOptions do
			local b = Instance.new("TextButton")
			b.AutoButtonColor = false
			b.BackgroundTransparency = 1
			b.BorderSizePixel = 0
			b.Font = Theme.FONT
			b.TextSize = 14
			b.TextXAlignment = Enum.TextXAlignment.Left
			b.TextTruncate = Enum.TextTruncate.AtEnd
			b.Text = "  " .. option
			b.Size = UDim2.new(1, 0, 0, ROW_H)
			b.ZIndex = 151
			b.LayoutOrder = i
			if option == current then
				b.BackgroundTransparency = 0
				Theme.apply(b, { BackgroundColor3 = "Accent", TextColor3 = "AccentText" })
			else
				Theme.apply(b, { TextColor3 = "MainText" })
				b.MouseEnter:Connect(function()
					b.BackgroundTransparency = 0
					b.BackgroundColor3 = Theme.color("Button", Enum.StudioStyleGuideModifier.Hover)
				end)
				b.MouseLeave:Connect(function()
					b.BackgroundTransparency = 1
				end)
			end
			b.MouseButton1Click:Connect(function()
				close()
				setValue(option, true)
			end)
			b.Parent = menu
		end

		-- Position under the button (widget space), flip above when there is no
		-- room, and cap the height so huge lists scroll instead of overflowing.
		local pos = button.AbsolutePosition
		local size = button.AbsoluteSize
		local widgetH = widget.AbsoluteSize.Y
		local wantH = #currentOptions * ROW_H + PAD * 2
		local maxH = math.min(wantH, 220)
		local yBelow = pos.Y + size.Y + 2
		if yBelow + maxH > widgetH and pos.Y - 2 - maxH >= 0 then
			menu.AnchorPoint = Vector2.new(0, 1)
			menu.Position = UDim2.fromOffset(pos.X, pos.Y - 2)
		else
			menu.Position = UDim2.fromOffset(pos.X, yBelow)
		end
		menu.Size = UDim2.fromOffset(size.X, maxH)
		menu.Parent = widget
	end
	button.MouseButton1Click:Connect(openPopup)

	return {
		setValue = setValue,
		getValue = function() return current end,
		setOptions = function(newOptions: { string })
			currentOptions = newOptions
		end,
		frame = row,
	}
end

-- Legacy cycle picker (label + ◀ value ▶). Superseded by makeDropdown for
-- new work; kept only until every call site is migrated.
local function makeCycle(parent: Instance, opts: {
	label: string,
	options: { string },
	default: string,
	onChange: ((string) -> ())?,
})
	local row = Instance.new("Frame")
	row.BackgroundTransparency = 1
	row.Size = UDim2.new(1, 0, 0, 30)
	row.Parent = parent

	local lbl = Instance.new("TextLabel")
	lbl.BackgroundTransparency = 1
	lbl.Font = Theme.FONT
	lbl.TextSize = 13
	lbl.TextXAlignment = Enum.TextXAlignment.Left
	lbl.Text = opts.label
	lbl.Size = UDim2.new(0, 90, 1, 0)
	Theme.apply(lbl, { TextColor3 = "MainText" })
	lbl.Parent = row

	local function arrowBtn(x: UDim2, text: string)
		local b = Instance.new("TextButton")
		b.BorderSizePixel = 0
		b.Font = Theme.FONT_BOLD
		b.TextSize = 14
		b.Text = text
		b.Size = UDim2.new(0, 26, 0, 26)
		b.Position = x
		Theme.apply(b, { BackgroundColor3 = "Button", TextColor3 = "ButtonText" })
		corner(b, 4)
		b.Parent = row
		return b
	end
	local prevBtn = arrowBtn(UDim2.new(0, 90, 0, 2), "◀")
	local nextBtn = arrowBtn(UDim2.new(1, -26, 0, 2), "▶")

	local valueText = Instance.new("TextLabel")
	valueText.BorderSizePixel = 0
	valueText.Font = Theme.FONT_MED
	valueText.TextSize = 14
	valueText.Text = opts.default
	valueText.TextTruncate = Enum.TextTruncate.AtEnd
	valueText.Size = UDim2.new(1, -90 - 26 - 26 - 8, 0, 26)
	valueText.Position = UDim2.new(0, 90 + 26 + 4, 0, 2)
	Theme.apply(valueText, { BackgroundColor3 = "InputBackground", TextColor3 = "MainText" })
	corner(valueText, 4)
	valueText.Parent = row

	local current = opts.default
	local function indexOf(v: string): number
		for i, o in opts.options do if o == v then return i end end
		return 1
	end
	local function setValue(v: string, fireChange: boolean?)
		current = v
		valueText.Text = v
		if fireChange and opts.onChange then opts.onChange(v) end
	end
	prevBtn.MouseButton1Click:Connect(function()
		local i = indexOf(current)
		i = ((i - 2) % #opts.options) + 1
		setValue(opts.options[i], true)
	end)
	nextBtn.MouseButton1Click:Connect(function()
		local i = indexOf(current)
		i = (i % #opts.options) + 1
		setValue(opts.options[i], true)
	end)

	return { setValue = setValue, getValue = function() return current end, frame = row }
end

local UI = {
	Theme = Theme,
	corner = corner,
	stroke = stroke,
	themedStroke = themedStroke,
	makeLabel = makeLabel,
	makeButton = makeButton,
	addTooltip = addTooltip,
	addLeftIcon = addLeftIcon,
	makeTextBox = makeTextBox,
	makeSection = makeSection,
	makeCollapseSection = makeCollapseSection,
	makeCycle = makeCycle,
}

-- Returns the same primitives plus `makeSlider`/`makeDropdown` bound to the
-- given widget (mouse tracking / popup parenting need the DockWidget).
function UI.bind(widget: PluginGui)
	local bound = {}
	for k, v in UI :: any do
		if k ~= "bind" then bound[k] = v end
	end
	bound.makeSlider = function(parent, opts) return makeSliderImpl(widget, parent, opts) end
	bound.makeDropdown = function(parent, opts) return makeDropdownImpl(widget, parent, opts) end
	return bound
end

return UI
