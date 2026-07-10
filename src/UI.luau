-- UI primitive builders: small, stateless functions that return ready-to-use
-- Instances. `makeSlider` needs the plugin's DockWidgetPluginGui to track the
-- mouse during drag (UserInputService.InputChanged does not fire over plugin
-- GUIs), so all consumers go through `UI.bind(widget)` once and then use the
-- bound table from then on.

local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")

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

local function makeLabel(text: string, parent: Instance, opts: { color: Color3?, font: Enum.Font?, size: number? }?)
	opts = opts or {}
	local l = Instance.new("TextLabel")
	l.BackgroundTransparency = 1
	l.TextColor3 = (opts :: any).color or Color3.fromRGB(220, 220, 220)
	l.Font = (opts :: any).font or Enum.Font.Gotham
	l.TextSize = (opts :: any).size or 14
	l.TextXAlignment = Enum.TextXAlignment.Left
	l.TextYAlignment = Enum.TextYAlignment.Center
	l.Text = text
	l.Size = UDim2.new(1, 0, 0, 22)
	l.Parent = parent
	return l
end

local function makeButton(text: string, parent: Instance, color: Color3?)
	local b = Instance.new("TextButton")
	b.BackgroundColor3 = color or Color3.fromRGB(60, 62, 75)
	b.BorderSizePixel = 0
	b.TextColor3 = Color3.fromRGB(240, 240, 240)
	b.Font = Enum.Font.GothamMedium
	b.TextSize = 14
	b.Text = text
	b.Size = UDim2.new(1, 0, 0, 32)
	b.AutoButtonColor = true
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
	tip.BackgroundColor3 = Color3.fromRGB(18, 20, 25)
	tip.BackgroundTransparency = 0.04
	tip.BorderSizePixel = 0
	tip.TextColor3 = Color3.fromRGB(235, 235, 242)
	tip.Font = Enum.Font.Gotham
	tip.TextSize = 11
	tip.TextWrapped = true
	tip.TextXAlignment = Enum.TextXAlignment.Left
	tip.TextYAlignment = Enum.TextYAlignment.Top
	tip.AnchorPoint = Vector2.new(0.5, 0)
	tip.Position = UDim2.new(0.5, 0, 1, 6)
	tip.Size = UDim2.new(0, 220, 0, 0)
	tip.AutomaticSize = Enum.AutomaticSize.Y
	tip.ZIndex = 100
	corner(tip, 4)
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
	img.ImageColor3 = (opts :: any).color or Color3.fromRGB(240, 240, 240)
	img.Size = UDim2.fromOffset(size, size)
	img.AnchorPoint = Vector2.new(0, 0.5)
	img.Position = UDim2.new(0, inset - padLeft, 0.5, 0)
	img.ZIndex = button.ZIndex + 1
	img.Parent = button
	return img
end

local function makeTextBox(default: string, parent: Instance, width: number?)
	local tb = Instance.new("TextBox")
	tb.BackgroundColor3 = Color3.fromRGB(35, 37, 45)
	tb.BorderSizePixel = 0
	tb.TextColor3 = Color3.fromRGB(240, 240, 240)
	tb.Font = Enum.Font.Code
	tb.TextSize = 14
	tb.Text = default
	tb.ClearTextOnFocus = false
	tb.Size = UDim2.new(0, width or 60, 0, 26)
	corner(tb, 4)
	tb.Parent = parent
	return tb
end

local function makeSection(title: string, parent: Instance, order: number)
	local frame = Instance.new("Frame")
	frame.BackgroundColor3 = Color3.fromRGB(38, 40, 48)
	frame.BorderSizePixel = 0
	frame.Size = UDim2.new(1, 0, 0, 0)
	frame.AutomaticSize = Enum.AutomaticSize.Y
	frame.LayoutOrder = order
	corner(frame, 6)
	stroke(frame, Color3.fromRGB(55, 57, 68), 1)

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

	local header = Instance.new("TextLabel")
	header.BackgroundTransparency = 1
	header.TextColor3 = Color3.fromRGB(170, 180, 200)
	header.Font = Enum.Font.GothamBold
	header.TextSize = 12
	header.TextXAlignment = Enum.TextXAlignment.Left
	header.Text = title:upper()
	header.Size = UDim2.new(1, 0, 0, 16)
	header.LayoutOrder = -1
	header.Parent = frame

	frame.Parent = parent
	return frame
end

-- Horizontal slider control. Returns { setValue, getValue, frame }.
-- If `step` is set, ± buttons appear flanking the value for precise nudging.
-- `step` may be a function — evaluated per click so it can depend on state
-- (e.g. yaw/pitch step that scales with FOV).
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
	lbl.Font = Enum.Font.Gotham
	lbl.TextSize = 13
	lbl.TextColor3 = Color3.fromRGB(200, 200, 210)
	lbl.TextXAlignment = Enum.TextXAlignment.Left
	lbl.Text = opts.label
	lbl.Size = UDim2.new(0.45, 0, 0, 18)
	lbl.Parent = row

	-- Right-anchored container holding optional [-], value text, optional [+].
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

	local valueText = Instance.new("TextLabel")
	valueText.BackgroundTransparency = 1
	valueText.Font = Enum.Font.Code
	valueText.TextSize = 13
	valueText.TextColor3 = Color3.fromRGB(230, 230, 240)
	valueText.TextXAlignment = Enum.TextXAlignment.Right
	valueText.AutomaticSize = Enum.AutomaticSize.X
	valueText.Size = UDim2.new(0, 0, 1, 0)
	valueText.LayoutOrder = 2
	valueText.Parent = valueGroup

	local track = Instance.new("Frame")
	track.Active = true
	track.BackgroundColor3 = Color3.fromRGB(35, 37, 45)
	track.BorderSizePixel = 0
	track.Size = UDim2.new(1, 0, 0, 6)
	track.Position = UDim2.new(0, 0, 0, 26)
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
	fill.BackgroundColor3 = Color3.fromRGB(80, 130, 200)
	fill.BorderSizePixel = 0
	fill.Size = UDim2.new(0, 0, 1, 0)
	corner(fill, 3)
	fill.Parent = track

	local thumb = Instance.new("TextButton")
	thumb.Text = ""
	thumb.AutoButtonColor = false
	thumb.BackgroundColor3 = Color3.fromRGB(230, 230, 240)
	thumb.BorderSizePixel = 0
	thumb.Size = UDim2.new(0, 14, 0, 14)
	thumb.AnchorPoint = Vector2.new(0.5, 0.5)
	thumb.Position = UDim2.new(0, 0, 0.5, 0)
	corner(thumb, 7)
	stroke(thumb, Color3.fromRGB(50, 50, 60), 1)
	thumb.Parent = track

	local current = opts.default
	local formatter = opts.format or function(v) return string.format("%d%s", math.floor(v + 0.5), opts.suffix or "") end

	local function applyVisual(v: number)
		local t = (v - opts.min) / (opts.max - opts.min)
		t = math.clamp(t, 0, 1)
		fill.Size = UDim2.new(t, 0, 1, 0)
		thumb.Position = UDim2.new(t, 0, 0.5, 0)
		valueText.Text = formatter(v)
	end

	local function setValue(v: number, fireChange: boolean?)
		v = math.clamp(v, opts.min, opts.max)
		current = v
		applyVisual(v)
		if fireChange and opts.onChange then opts.onChange(v) end
	end
	applyVisual(current)

	if opts.step then
		local function stepBtn(layoutOrder: number, text: string, direction: number)
			local b = Instance.new("TextButton")
			b.AutoButtonColor = false
			b.Text = text
			b.Font = Enum.Font.GothamBold
			b.TextSize = 14
			b.TextColor3 = Color3.fromRGB(230, 230, 240)
			b.BackgroundColor3 = Color3.fromRGB(48, 50, 60)
			b.BorderSizePixel = 0
			b.Size = UDim2.new(0, 20, 0, 18)
			b.LayoutOrder = layoutOrder
			corner(b, 3)
			b.Parent = valueGroup
			b.MouseEnter:Connect(function() b.BackgroundColor3 = Color3.fromRGB(64, 66, 78) end)
			b.MouseLeave:Connect(function() b.BackgroundColor3 = Color3.fromRGB(48, 50, 60) end)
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

-- Cycle picker: a label + ◀ button + value text + ▶ button.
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
	lbl.Font = Enum.Font.Gotham
	lbl.TextSize = 13
	lbl.TextColor3 = Color3.fromRGB(200, 200, 210)
	lbl.TextXAlignment = Enum.TextXAlignment.Left
	lbl.Text = opts.label
	lbl.Size = UDim2.new(0, 90, 1, 0)
	lbl.Parent = row

	local prevBtn = Instance.new("TextButton")
	prevBtn.BackgroundColor3 = Color3.fromRGB(55, 57, 68)
	prevBtn.BorderSizePixel = 0
	prevBtn.TextColor3 = Color3.fromRGB(220, 220, 230)
	prevBtn.Font = Enum.Font.GothamBold
	prevBtn.TextSize = 14
	prevBtn.Text = "◀"
	prevBtn.Size = UDim2.new(0, 26, 0, 26)
	prevBtn.Position = UDim2.new(0, 90, 0, 2)
	corner(prevBtn, 4)
	prevBtn.Parent = row

	local valueText = Instance.new("TextLabel")
	valueText.BackgroundColor3 = Color3.fromRGB(35, 37, 45)
	valueText.BorderSizePixel = 0
	valueText.TextColor3 = Color3.fromRGB(240, 240, 240)
	valueText.Font = Enum.Font.GothamMedium
	valueText.TextSize = 14
	valueText.Text = opts.default
	-- Long option names (user preset names in Batch Export) must show an
	-- ellipsis, not clip silently on both sides.
	valueText.TextTruncate = Enum.TextTruncate.AtEnd
	valueText.Size = UDim2.new(1, -90 - 26 - 26 - 8, 0, 26)
	valueText.Position = UDim2.new(0, 90 + 26 + 4, 0, 2)
	corner(valueText, 4)
	valueText.Parent = row

	local nextBtn = Instance.new("TextButton")
	nextBtn.BackgroundColor3 = Color3.fromRGB(55, 57, 68)
	nextBtn.BorderSizePixel = 0
	nextBtn.TextColor3 = Color3.fromRGB(220, 220, 230)
	nextBtn.Font = Enum.Font.GothamBold
	nextBtn.TextSize = 14
	nextBtn.Text = "▶"
	nextBtn.Size = UDim2.new(0, 26, 0, 26)
	nextBtn.Position = UDim2.new(1, -26, 0, 2)
	corner(nextBtn, 4)
	nextBtn.Parent = row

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
	corner = corner,
	stroke = stroke,
	makeLabel = makeLabel,
	makeButton = makeButton,
	addTooltip = addTooltip,
	addLeftIcon = addLeftIcon,
	makeTextBox = makeTextBox,
	makeSection = makeSection,
	makeCycle = makeCycle,
}

-- Returns the same primitives plus a `makeSlider` bound to the given widget.
function UI.bind(widget: PluginGui)
	local bound = {}
	for k, v in UI :: any do
		if k ~= "bind" then bound[k] = v end
	end
	bound.makeSlider = function(parent, opts) return makeSliderImpl(widget, parent, opts) end
	return bound
end

return UI
