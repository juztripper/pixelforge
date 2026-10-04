--!nocheck
-- PixelForge v2 component kit. Imperative (no React), Studio-native, live-themed
-- through Theme.luau role marks.
--
-- Contracts preserved from the v1 kit (hard-won Studio plugin knowledge):
--  * Every stateful control returns { setValue(v, fireChange?), getValue, frame }
--    and only fires onChange when explicitly asked — controllers can resync UI
--    from state without feedback loops.
--  * Drags inside a DockWidgetPluginGui poll RunService.Heartbeat +
--    host:GetRelativeMousePosition(), because UserInputService.InputChanged
--    does NOT fire over plugin dock GUIs. Drag stop listens on multiple
--    sources (UIS.InputEnded + the hit target's InputEnded) — not all fire
--    reliably in dock context. In CoreGui ScreenGuis the same poll works with
--    UserInputService:GetMouseLocation() minus the topbar inset.
--  * Popups (menus, tooltips) parent to the GUI ROOT to escape
--    ClipsDescendants, then tie their lifetime to the owner's .Destroying so
--    rebuilt rows never orphan floating UI.
--
-- Binding: UI.bind(host, rootFrame?) returns the kit bound to a PluginGui
-- (dock) or a ScreenGui (CoreGui overlay); the binding decides how the mouse
-- is read and where popups live.

local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local GuiService = game:GetService("GuiService")

local Theme = require(script.Parent.Theme)
local Icons = require(script.Parent.Icons)
local Colors = require(script.Parent.Colors)

local UI = {}

-- ---------------------------------------------------------------------------
-- User interface scale
--
-- Dock roots opt in through registerScaleRoot(). The viewport HUD deliberately
-- does not register its root: capture-frame coordinates must remain a physical
-- 1:1 match with Camera.ViewportSize. A registered root is made into a logical
-- canvas by shrinking its parent-relative Size by the inverse scale and then
-- applying UIScale, so it still covers the complete physical PluginGui.

local USER_SCALE_MIN = 0.75
local USER_SCALE_MAX = 2
local userScale = 1
local scaleRoots = setmetatable({}, { __mode = "k" })
local scaleListeners = {}

local function sanitizeUserScale(value: any): number
	local n = tonumber(value) or 1
	if n ~= n or math.abs(n) == math.huge then n = 1 end
	return math.clamp(n, USER_SCALE_MIN, USER_SCALE_MAX)
end

local function applyScaleRoot(root: GuiObject, record)
	if not root.Parent then return end
	local scale = userScale
	-- UIScale affects its parent as well as descendants. The inverse logical
	-- Size keeps the rendered root exactly as large as its physical host.
	root.Size = UDim2.fromScale(1 / scale, 1 / scale)
	record.uiScale.Scale = scale
end

function UI.setUserScale(value: any)
	local nextScale = sanitizeUserScale(value)
	if math.abs(nextScale - userScale) < 0.0001 then return end
	userScale = nextScale
	for root, record in scaleRoots do
		if root.Parent then
			applyScaleRoot(root, record)
		else
			if record.destroying then record.destroying:Disconnect() end
			scaleRoots[root] = nil
		end
	end
	for callback in scaleListeners do
		pcall(callback, userScale)
	end
end

function UI.getUserScale(): number
	return userScale
end

function UI.onUserScaleChanged(callback): () -> ()
	scaleListeners[callback] = true
	return function()
		scaleListeners[callback] = nil
	end
end

function UI.registerScaleRoot(root: GuiObject): () -> ()
	local existing = scaleRoots[root]
	if existing then
		applyScaleRoot(root, existing)
		return function() end
	end

	local scaler = Instance.new("UIScale")
	scaler.Name = "PixelForgeUserScale"
	scaler.Parent = root
	local record = { uiScale = scaler, destroying = nil }
	scaleRoots[root] = record
	applyScaleRoot(root, record)

	local removed = false
	local function unregister(restore: boolean?)
		if removed then return end
		removed = true
		if record.destroying then
			record.destroying:Disconnect()
			record.destroying = nil
		end
		scaleRoots[root] = nil
		if scaler.Parent then scaler:Destroy() end
		if restore and root.Parent then
			root.Size = UDim2.fromScale(1, 1)
		end
	end
	record.destroying = root.Destroying:Connect(function()
		unregister(false)
	end)

	return function()
		unregister(true)
	end
end

function UI.getScaleFor(instance: Instance?): number
	local current = instance
	while current do
		local record = scaleRoots[current]
		if record then return record.uiScale.Scale end
		current = current.Parent
	end
	return 1
end

-- AbsolutePosition/AbsoluteSize are physical pixels after UIScale. Positions
-- assigned with UDim2 offsets and CanvasPosition are logical pixels, so every
-- popup, drag, and slider calculation must cross this boundary explicitly.
function UI.getLogicalAbsoluteSize(instance: GuiObject): Vector2
	return instance.AbsoluteSize / UI.getScaleFor(instance)
end

function UI.getLogicalPosition(instance: GuiObject, root: GuiObject): Vector2
	local scale = UI.getScaleFor(root)
	return (instance.AbsolutePosition - root.AbsolutePosition) / scale
end

function UI.absoluteToLogical(root: GuiObject, absolutePosition: Vector2): Vector2
	return (absolutePosition - root.AbsolutePosition) / UI.getScaleFor(root)
end

-- ---------------------------------------------------------------------------
-- Platform shortcut names
--
-- Copy fallbacks tell the user which keys to press, so macOS must read Cmd.
-- Studio runs only on Windows and macOS. Plugin access to the platform probes
-- varies by Studio build, so each is pcall'd; if neither answers, the first
-- Command (Meta) key press UserInputService sees settles it.
local isMac = false
do
	local known = false
	local okPlatform, platform = pcall(function()
		return UserInputService:GetPlatform()
	end)
	if okPlatform and (platform == Enum.Platform.OSX or platform == Enum.Platform.Windows) then
		isMac = platform == Enum.Platform.OSX
		known = true
	else
		local okWindows, isWindows = pcall(function()
			return GuiService.IsWindows
		end)
		if okWindows and type(isWindows) == "boolean" then
			isMac = not isWindows
			known = true
		end
	end
	if not known then
		local metaConn
		metaConn = UserInputService.InputBegan:Connect(function(input)
			if input.KeyCode == Enum.KeyCode.LeftMeta or input.KeyCode == Enum.KeyCode.RightMeta then
				isMac = true
				metaConn:Disconnect()
			end
		end)
	end
end

-- "Cmd+C" on macOS, "Ctrl+C" elsewhere.
function UI.shortcut(key: string): string
	return (if isMac then "Cmd+" else "Ctrl+") .. key
end

UI.makeIcon = Icons.make
UI.setIcon = Icons.set
UI.ICONS = Icons.IDS

-- ---------------------------------------------------------------------------
-- Primitives

local function corner(parent: Instance, radius: number?): UICorner
	local c = Instance.new("UICorner")
	c.CornerRadius = UDim.new(0, radius or 2)
	c.Parent = parent
	return c
end

local function stroke(parent: Instance, color: Color3, thickness: number?): UIStroke
	local s = Instance.new("UIStroke")
	s.Color = color
	s.Thickness = thickness or 1
	s.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
	s.Parent = parent
	return s
end

-- Themed stroke: painted now and on every theme flip.
local function themedStroke(parent: Instance, role: string?, thickness: number?): UIStroke
	local s = stroke(parent, Theme.get().border, thickness)
	Theme.mark(s, role or "border")
	return s
end

local function applyFont(textObject: Instance, weight: Enum.FontWeight?)
	textObject.Font = Enum.Font.SourceSans
	pcall(function()
		textObject.FontFace = Font.fromName("SourceSansPro", weight or Enum.FontWeight.Regular, Enum.FontStyle.Normal)
	end)
end

-- Re-assert a computed color on theme flips, tied to the instance lifetime.
local function onTheme(instance: Instance, paint: () -> ())
	paint()
	local un = Theme.onChanged(function()
		if instance.Parent then
			paint()
		end
	end)
	instance.Destroying:Connect(un)
end

local function padding(parent: Instance, l: number, t: number?, r: number?, b: number?): UIPadding
	local p = Instance.new("UIPadding")
	p.PaddingLeft = UDim.new(0, l)
	p.PaddingRight = UDim.new(0, r or l)
	p.PaddingTop = UDim.new(0, t or l)
	p.PaddingBottom = UDim.new(0, b or t or l)
	p.Parent = parent
	return p
end

local function vlist(parent: Instance, gap: number?): UIListLayout
	local l = Instance.new("UIListLayout")
	l.FillDirection = Enum.FillDirection.Vertical
	l.SortOrder = Enum.SortOrder.LayoutOrder
	l.Padding = UDim.new(0, gap or 6)
	l.Parent = parent
	return l
end

local function hlist(parent: Instance, gap: number?, verticalCenter: boolean?): UIListLayout
	local l = Instance.new("UIListLayout")
	l.FillDirection = Enum.FillDirection.Horizontal
	l.SortOrder = Enum.SortOrder.LayoutOrder
	l.Padding = UDim.new(0, gap or 6)
	if verticalCenter ~= false then
		l.VerticalAlignment = Enum.VerticalAlignment.Center
	end
	l.Parent = parent
	return l
end

UI.corner = corner
UI.stroke = stroke
UI.themedStroke = themedStroke
UI.applyFont = applyFont
UI.onTheme = onTheme
UI.padding = padding
UI.vlist = vlist
UI.hlist = hlist

-- Live token access for one-off reads (returns the CURRENT table; re-read
-- after theme flips rather than caching colors).
function UI.tokens()
	return Theme.get()
end

-- Legacy-shaped live proxy: transitional modules read ui.theme.main / .text /
-- etc. The metamethod resolves against live tokens so those sites re-theme.
UI.theme = setmetatable({}, {
	__index = function(_, k)
		local t = Theme.get()
		local map = {
			main = t.main,
			title = t.titlebar,
			header = t.header,
			border = t.border,
			separator = t.separator,
			button = t.button,
			buttonHover = t.buttonHover,
			buttonPressed = t.buttonPressed,
			buttonBorder = t.buttonBorder,
			buttonText = t.buttonText,
			text = t.text,
			subText = t.subText,
			dimText = t.dimText,
			input = t.input,
			inputBorder = t.inputBorder,
			selected = t.selected,
			link = t.link,
			error = t.error,
			warning = t.warning,
			success = t.success,
			surface = t.surface,
			accent = t.accent,
			accentText = t.accentText,
		}
		return map[k]
	end,
})

-- ---------------------------------------------------------------------------
-- Text

-- opts: { size?, weight?, role? ("text"|"subText"|"dimText"|...), wrap?, mono?,
--         xAlign?, height?, autoHeight? }
local function makeLabel(text: string, parent: Instance, opts): TextLabel
	opts = opts or {}
	local l = Instance.new("TextLabel")
	l.BackgroundTransparency = 1
	l.Text = text
	l.TextSize = opts.size or 13
	l.TextXAlignment = opts.xAlign or Enum.TextXAlignment.Left
	l.TextTruncate = if opts.wrap then Enum.TextTruncate.None else Enum.TextTruncate.AtEnd
	l.TextWrapped = opts.wrap == true
	if opts.autoHeight then
		l.AutomaticSize = Enum.AutomaticSize.Y
		l.Size = UDim2.new(1, 0, 0, 0)
	else
		l.Size = UDim2.new(1, 0, 0, opts.height or 18)
	end
	if opts.mono then
		l.Font = Enum.Font.Code
	else
		applyFont(l, opts.weight)
	end
	Theme.mark(l, opts.role or "text")
	l.Parent = parent
	return l
end

UI.makeLabel = makeLabel

-- ---------------------------------------------------------------------------
-- Buttons

-- variant: "default" | "primary" | "danger" | "ghost"
-- opts: { variant?, size?, height?, width?, weight? }
local function makeButton(text: string, parent: Instance, opts): TextButton
	opts = opts or {}
	local variant = opts.variant or "default"
	local b = Instance.new("TextButton")
	b.Text = text
	b.TextSize = opts.size or 13
	b.AutoButtonColor = true
	b.BorderSizePixel = 0
	b.Size = if opts.width
		then UDim2.new(0, opts.width, 0, opts.height or 26)
		else UDim2.new(1, 0, 0, opts.height or 26)
	applyFont(b, opts.weight or Enum.FontWeight.SemiBold)
	corner(b, 2)
	if variant == "primary" then
		Theme.mark(b, "accentBg")
		onTheme(b, function()
			b.TextColor3 = Theme.get().accentText
		end)
	elseif variant == "danger" then
		Theme.mark(b, "buttonBg")
		onTheme(b, function()
			b.TextColor3 = Theme.get().error
		end)
		themedStroke(b, "buttonBorder")
	elseif variant == "ghost" then
		b.BackgroundTransparency = 1
		Theme.mark(b, "subText")
	else
		Theme.mark(b, "buttonBg")
		onTheme(b, function()
			b.TextColor3 = Theme.get().buttonText
		end)
		themedStroke(b, "buttonBorder")
	end
	b.Parent = parent
	return b
end

UI.makeButton = makeButton

-- Glyph → Icons.luau name. Call sites keep passing the text glyph; the kit
-- upgrades any it recognizes to the image asset (font symbols render
-- inconsistently across platforms/DPI).
local GLYPH_ICONS = {
	["✕"] = "close",
	["⋯"] = "kebab",
	["⚙"] = "gear",
	["✓"] = "check",
	["▾"] = "chevronDown",
	["▸"] = "chevronRight",
	["‹"] = "chevronLeft",
	["ⓘ"] = "info",
}

-- Small square button carrying a glyph (✕ ⋯ ▸ ▾ ⓘ …). Known glyphs render as
-- tinted icon images; unknown ones fall back to text.
-- opts: { size?=22, glyphSize?, variant? ("ghost" default) }
local function makeGlyphButton(glyph: string, parent: Instance, opts): TextButton
	opts = opts or {}
	local size = opts.size or 22
	local ghost = (opts.variant or "ghost") == "ghost"
	local b = Instance.new("TextButton")
	b.Size = UDim2.fromOffset(size, size)
	b.AutoButtonColor = true
	b.BorderSizePixel = 0
	applyFont(b, Enum.FontWeight.SemiBold)
	local iconName = GLYPH_ICONS[glyph]
	if iconName then
		b.Text = ""
		local img = Icons.make(iconName, b, {
			size = opts.glyphSize or 12,
			role = if ghost then "imageSubText" else "imageButtonText",
		})
		img.AnchorPoint = Vector2.new(0.5, 0.5)
		img.Position = UDim2.fromScale(0.5, 0.5)
	else
		b.Text = glyph
		b.TextSize = opts.glyphSize or 14
	end
	if ghost then
		b.BackgroundTransparency = 1
		Theme.mark(b, "subText")
	else
		Theme.mark(b, "buttonBg")
		onTheme(b, function()
			b.TextColor3 = Theme.get().buttonText
		end)
		themedStroke(b, "buttonBorder")
		corner(b, 2)
	end
	b.Parent = parent
	return b
end

UI.makeGlyphButton = makeGlyphButton

-- Tinted icon at the left edge of a kit text button; the text is padded right
-- of it so icon + label read as one composition.
-- opts: { size?=13, role? (default follows the button's variant text color),
--         pad?=8 }
local function addButtonIcon(btn: TextButton, name: string, opts): ImageLabel
	opts = opts or {}
	local size = opts.size or 13
	local pad = opts.pad or 8
	local img = Icons.make(name, btn, { size = size, role = opts.role or "imageButtonText" })
	img.AnchorPoint = Vector2.new(0, 0.5)
	-- The padding below shifts children too, so pull the icon back left by the
	-- padding amount: it must hug the button edge while only the TEXT centers
	-- in the remaining region (otherwise icon and text collide).
	img.Position = UDim2.new(0, -size, 0.5, 0)
	local p = Instance.new("UIPadding")
	p.PaddingLeft = UDim.new(0, pad + size)
	p.Parent = btn
	return img
end

UI.addButtonIcon = addButtonIcon

-- Kit button that opens a menu: chevron-down icon docked at the right edge.
local function makeMenuButton(text: string, parent: Instance, opts): TextButton
	local b = makeButton(text, parent, opts)
	local arrow = Icons.make("chevronDown", b, { size = 9, role = "imageButtonText" })
	arrow.AnchorPoint = Vector2.new(1, 0.5)
	-- PaddingRight shifts children left too; push the arrow back out so it
	-- docks near the edge, clear of the text-centering region.
	arrow.Position = UDim2.new(1, 11, 0.5, 0)
	local p = Instance.new("UIPadding")
	p.PaddingRight = UDim.new(0, 18)
	p.Parent = b
	return b
end

UI.makeMenuButton = makeMenuButton

-- ---------------------------------------------------------------------------
-- Inputs

-- opts: { width?, height?, mono?, placeholder?, textSize?, clearOnFocus?, fullWidth? }
local function makeTextBox(default: string, parent: Instance, opts): TextBox
	opts = opts or {}
	local t = Instance.new("TextBox")
	t.Text = default or ""
	t.PlaceholderText = opts.placeholder or ""
	t.TextSize = opts.textSize or 13
	t.ClearTextOnFocus = opts.clearOnFocus == true
	t.Size = if opts.fullWidth
		then UDim2.new(1, 0, 0, opts.height or 24)
		else UDim2.new(0, opts.width or 60, 0, opts.height or 24)
	t.BorderSizePixel = 0
	t.TextXAlignment = Enum.TextXAlignment.Left
	t.TextTruncate = Enum.TextTruncate.AtEnd
	if opts.mono ~= false then
		t.Font = Enum.Font.Code
	else
		applyFont(t)
	end
	Theme.mark(t, "inputBg")
	onTheme(t, function()
		t.TextColor3 = Theme.get().text
		t.PlaceholderColor3 = Theme.get().dimText
	end)
	padding(t, 6, 2, 6, 2)
	corner(t, 2)
	themedStroke(t, "inputBorder")
	t.Parent = parent
	return t
end

UI.makeTextBox = makeTextBox

-- Numeric entry box. onCommit(n) fires on FocusLost with a validated number.
-- opts: { width?, min?, max?, integer?, onCommit? }
local function makeNumberBox(default: number, parent: Instance, opts)
	opts = opts or {}
	local box = makeTextBox(tostring(default), parent, { width = opts.width or 52 })
	box.TextXAlignment = Enum.TextXAlignment.Center
	local current = default
	box.FocusLost:Connect(function()
		local n = tonumber((box.Text:gsub("[^%d%+%-%.]", "")))
		if n then
			if opts.min then
				n = math.max(opts.min, n)
			end
			if opts.max then
				n = math.min(opts.max, n)
			end
			if opts.integer ~= false then
				n = math.floor(n + 0.5)
			end
			current = n
			box.Text = tostring(n)
			if opts.onCommit then
				opts.onCommit(n)
			end
		else
			box.Text = tostring(current)
		end
	end)
	return {
		box = box,
		getValue = function()
			return current
		end,
		setValue = function(v, fireChange)
			current = v
			box.Text = tostring(v)
			if fireChange and opts.onCommit then
				opts.onCommit(v)
			end
		end,
	}
end

UI.makeNumberBox = makeNumberBox

-- Checkbox row. opts: { label, default, onChange? }
local function makeCheckbox(parent: Instance, opts)
	opts = opts or {}
	local row = Instance.new("TextButton")
	row.Text = ""
	row.BackgroundTransparency = 1
	row.Size = UDim2.new(1, 0, 0, 22)
	row.Parent = parent

	local box = Instance.new("Frame")
	box.Size = UDim2.fromOffset(15, 15)
	box.Position = UDim2.new(0, 0, 0.5, 0)
	box.AnchorPoint = Vector2.new(0, 0.5)
	box.BorderSizePixel = 0
	corner(box, 2)
	local boxStroke = stroke(box, Theme.get().inputBorder)
	box.Parent = row

	local check = Icons.make("check", box, { size = 11, role = "imageAccentText" })
	check.AnchorPoint = Vector2.new(0.5, 0.5)
	-- +1px vertical bias: the check art's optical weight sits high, so true
	-- centering reads as floating above the box's middle.
	check.Position = UDim2.new(0.5, 0, 0.5, 1)

	local label = makeLabel(opts.label or "", row, { size = 13 })
	label.Position = UDim2.new(0, 22, 0, 0)
	label.Size = UDim2.new(1, -22, 1, 0)

	local value = opts.default == true
	local function paint()
		local t = Theme.get()
		if value then
			box.BackgroundColor3 = t.accent
			boxStroke.Color = t.accent
			check.Visible = true
		else
			box.BackgroundColor3 = t.input
			boxStroke.Color = t.inputBorder
			check.Visible = false
		end
	end
	onTheme(row, paint)

	local function setValue(v, fireChange)
		value = v == true
		paint()
		if fireChange and opts.onChange then
			opts.onChange(value)
		end
	end
	row.MouseButton1Click:Connect(function()
		setValue(not value, true)
	end)
	return {
		setValue = setValue,
		getValue = function()
			return value
		end,
		frame = row,
	}
end

UI.makeCheckbox = makeCheckbox

-- Segmented control (2-4 options in one row of equal-width buttons).
-- opts: { options: {string}, default, onChange?, height? }
local function makeSegmented(parent: Instance, opts)
	opts = opts or {}
	local options = opts.options or {}
	local row = Instance.new("Frame")
	row.Size = UDim2.new(1, 0, 0, opts.height or 24)
	row.BorderSizePixel = 0
	Theme.mark(row, "inputBg")
	corner(row, 2)
	themedStroke(row, "inputBorder")
	row.Parent = parent
	padding(row, 2, 2, 2, 2)
	hlist(row, 2)

	local value = opts.default or options[1]
	local buttons = {}
	local function paint()
		local t = Theme.get()
		for name, b in buttons do
			if name == value then
				b.BackgroundTransparency = 0
				b.BackgroundColor3 = t.accent
				b.TextColor3 = t.accentText
			else
				b.BackgroundTransparency = 1
				b.TextColor3 = t.subText
			end
		end
	end

	local n = #options
	for _, name in options do
		local b = Instance.new("TextButton")
		b.Text = name
		b.TextSize = 12
		b.AutoButtonColor = false
		b.BorderSizePixel = 0
		b.Size = UDim2.new(1 / n, -2, 1, 0)
		applyFont(b, Enum.FontWeight.SemiBold)
		corner(b, 2)
		b.Parent = row
		buttons[name] = b
		b.MouseButton1Click:Connect(function()
			if value ~= name then
				value = name
				paint()
				if opts.onChange then
					opts.onChange(value)
				end
			end
		end)
	end
	onTheme(row, paint)

	return {
		frame = row,
		getValue = function()
			return value
		end,
		setValue = function(v, fireChange)
			if buttons[v] then
				value = v
				paint()
				if fireChange and opts.onChange then
					opts.onChange(value)
				end
			end
		end,
	}
end

UI.makeSegmented = makeSegmented

-- ---------------------------------------------------------------------------
-- Panels

-- Card-style section: bordered surface with an optional title row and a
-- content frame using a vertical list. Returns { frame, content, titleRow,
-- setCollapsed?, isCollapsed? }.
-- opts: { title?, order?, collapsible?, startCollapsed?, onToggle?, gap?, pad? }
local function makePanel(parent: Instance, opts)
	opts = opts or {}
	local card = Instance.new("Frame")
	card.AutomaticSize = Enum.AutomaticSize.Y
	card.Size = UDim2.new(1, 0, 0, 0)
	card.BorderSizePixel = 0
	card.LayoutOrder = opts.order or 0
	Theme.mark(card, "surfaceBg")
	corner(card, 3)
	themedStroke(card, "border")
	card.Parent = parent

	padding(card, opts.pad or 8)
	vlist(card, opts.gap or 6)

	local api = { frame = card }

	local titleLabel = nil
	if opts.title then
		local titleRow = Instance.new("Frame")
		titleRow.BackgroundTransparency = 1
		titleRow.Size = UDim2.new(1, 0, 0, 20)
		titleRow.LayoutOrder = -1
		titleRow.Parent = card
		api.titleRow = titleRow

		if opts.collapsible then
			local toggleBtn = Instance.new("TextButton")
			toggleBtn.BackgroundTransparency = 1
			toggleBtn.Size = UDim2.new(1, 0, 1, 0)
			toggleBtn.Text = ""
			toggleBtn.Parent = titleRow
			local caret = Icons.make("chevronDown", toggleBtn, { size = 10, role = "imageSubText" })
			caret.AnchorPoint = Vector2.new(0, 0.5)
			caret.Position = UDim2.new(0, 0, 0.5, 0)
			titleLabel = makeLabel(opts.title, toggleBtn, { size = 13, weight = Enum.FontWeight.SemiBold })
			titleLabel.Position = UDim2.new(0, 16, 0, 0)
			titleLabel.Size = UDim2.new(1, -16, 1, 0)
			api._toggleBtn = toggleBtn
			api._caret = caret
		else
			titleLabel = makeLabel(opts.title, titleRow, { size = 13, weight = Enum.FontWeight.SemiBold })
			titleLabel.Size = UDim2.new(1, 0, 1, 0)
		end
	end

	local content = Instance.new("Frame")
	content.BackgroundTransparency = 1
	content.AutomaticSize = Enum.AutomaticSize.Y
	content.Size = UDim2.new(1, 0, 0, 0)
	content.LayoutOrder = 0
	content.Parent = card
	vlist(content, opts.gap or 6)
	api.content = content

	if opts.collapsible and api._toggleBtn then
		local collapsed = opts.startCollapsed == true
		local function refresh()
			content.Visible = not collapsed
			Icons.set(api._caret, if collapsed then "chevronRight" else "chevronDown")
		end
		refresh()
		api._toggleBtn.MouseButton1Click:Connect(function()
			collapsed = not collapsed
			refresh()
			if opts.onToggle then
				opts.onToggle(not collapsed)
			end
		end)
		api.setCollapsed = function(v)
			collapsed = v == true
			refresh()
		end
		api.isCollapsed = function()
			return collapsed
		end
	end

	return api
end

UI.makePanel = makePanel

-- Thin horizontal divider for list contexts.
local function makeDivider(parent: Instance, order: number?): Frame
	local d = Instance.new("Frame")
	d.BorderSizePixel = 0
	d.Size = UDim2.new(1, 0, 0, 1)
	d.LayoutOrder = order or 0
	Theme.mark(d, "headerBg")
	d.Parent = parent
	return d
end

UI.makeDivider = makeDivider

-- Status pill: small label used for readiness states.
-- setState(kind, text) with kind ∈ "success"|"info"|"warning"|"error"|"dim".
local function makePill(parent: Instance)
	local pill = Instance.new("TextLabel")
	pill.AutomaticSize = Enum.AutomaticSize.X
	pill.Size = UDim2.new(0, 0, 0, 18)
	pill.BackgroundTransparency = 1
	pill.TextSize = 11
	pill.Text = ""
	applyFont(pill, Enum.FontWeight.SemiBold)
	pill.Parent = parent
	local kind = "dim"
	local function paint()
		local t = Theme.get()
		local map = { success = t.success, info = t.link, warning = t.warning, error = t.error, dim = t.dimText }
		pill.TextColor3 = map[kind] or t.dimText
	end
	onTheme(pill, paint)
	return {
		label = pill,
		setState = function(k, text)
			kind = k
			pill.Text = text
			paint()
		end,
	}
end

UI.makePill = makePill

-- ---------------------------------------------------------------------------
-- Host-bound kit: mouse reading, popups, tooltips, sliders, dropdowns.

-- host: a PluginGui (dock widget) or a ScreenGui in CoreGui.
-- rootFrame: the full-size Frame popups are parented to and clamped within.
function UI.bind(host: Instance, rootFrame: GuiObject?)
	local bound = setmetatable({}, { __index = UI })
	local isPluginGui = host:IsA("PluginGui")

	local function popupRoot(): GuiObject?
		if rootFrame then
			return rootFrame
		end
		return host:FindFirstChildWhichIsA("Frame")
	end

	-- Manual UIScale layers (the physical 1:1 HUD's action bar/flyout) are not
	-- registered scale roots. Popups escape those ancestors, so carry only the
	-- scale between their anchor and popup root into popup metrics.
	local function relativeVisualScale(instance: Instance, root: Instance?): number
		local scale = 1
		local current: Instance? = instance
		while current and current ~= root do
			for _, child in current:GetChildren() do
				if child:IsA("UIScale") then scale *= child.Scale end
			end
			current = current.Parent
		end
		return math.max(scale, 0.01)
	end

	local function getMouse(): Vector2
		local physical
		if isPluginGui then
			physical = host:GetRelativeMousePosition()
		else
			-- ScreenGui with IgnoreGuiInset=false: shift into gui space.
			local inset = GuiService:GetGuiInset()
			local m = UserInputService:GetMouseLocation()
			physical = Vector2.new(m.X - inset.X, m.Y - inset.Y)
		end
		return physical / UI.getScaleFor(popupRoot())
	end
	bound.getMouse = getMouse

	local function applyPopupChrome(frame: GuiObject)
		local edge = stroke(frame, Theme.get().subText, 1)
		edge.Transparency = 0.5
		onTheme(frame, function()
			if edge.Parent then edge.Color = Theme.get().subText end
		end)
		-- UIShadow is a newer Studio capability. Keep creation guarded so the
		-- plugin still opens on Studio builds where the beta is unavailable.
		pcall(function()
			local shadow = Instance.new("UIShadow")
			shadow.BlurRadius = UDim.new(0, 9)
			shadow.Offset = UDim2.fromOffset(0, 3)
			shadow.Spread = UDim2.fromOffset(2, 2)
			shadow.Color = Color3.new(0, 0, 0)
			shadow.Transparency = 0.72
			shadow.ZIndex = -1
			shadow.Parent = frame
		end)
	end

	local function closeOnAncestorScroll(anchor: GuiObject, close): { RBXScriptConnection }
		local connections = {}
		local parent = anchor.Parent
		while parent do
			if parent:IsA("ScrollingFrame") then
				table.insert(connections, parent:GetPropertyChangedSignal("CanvasPosition"):Connect(close))
			end
			if parent == popupRoot() then break end
			parent = parent.Parent
		end
		return connections
	end

	-- Forward-declared so tooltips can see menu state: a tooltip must never
	-- appear over (or under) an open menu — hovering the anchor of an already
	-- open dropdown kept popping its hint.
	local activeMenuClose: (() -> ())? = nil
	local activeTipHide: (() -> ())? = nil

	-- Hiding the host (a dock closed by its own button, the HUD set aside)
	-- fires no MouseLeave, so a shown tooltip would come back with the next
	-- open. Hide it with the host, and never show a pending one while hidden.
	local hostIsLayer = host:IsA("LayerCollector")
	if hostIsLayer then
		host:GetPropertyChangedSignal("Enabled"):Connect(function()
			if not host.Enabled and activeTipHide then
				activeTipHide()
			end
		end)
	end

	-- Tooltip: appears below the target by default, or above when requested;
	-- parented to the root to escape clipping; destroyed with its owner.
	function bound.addTooltip(target: GuiObject, text: string, placement: string?)
		local tip: TextLabel? = nil
		local tipPadding: UIPadding? = nil
		local hoverToken = 0
		local function hide()
			hoverToken += 1
			if tip then
				tip.Visible = false
			end
			if activeTipHide == hide then
				activeTipHide = nil
			end
		end
		target.MouseEnter:Connect(function()
			hoverToken += 1
			local token = hoverToken
			task.delay(0.4, function()
				if token ~= hoverToken then
					return
				end
				if activeMenuClose then
					return
				end
				if hostIsLayer and not host.Enabled then
					return
				end
				local root = popupRoot()
				if not root or not target.Parent then
					return
				end
				if not tip then
					tip = Instance.new("TextLabel")
					tip.TextWrapped = true
					tip.TextSize = 12
					tip.TextXAlignment = Enum.TextXAlignment.Left
					tip.AutomaticSize = Enum.AutomaticSize.Y
					tip.Size = UDim2.fromOffset(220, 0)
					tip.ZIndex = 300
					tip.BorderSizePixel = 0
					applyFont(tip)
					Theme.mark(tip, "titlebarBg")
					onTheme(tip, function()
						if tip then
							tip.TextColor3 = Theme.get().text
						end
					end)
					tipPadding = padding(tip, 8, 6)
					corner(tip, 3)
					themedStroke(tip, "border")
					tip.Text = text
					tip.Parent = root
					target.Destroying:Connect(function()
						if tip then
							tip:Destroy()
							tip = nil
						end
					end)
				end
				local popupScale = relativeVisualScale(target, root)
				tip.TextSize = 12 * popupScale
				tip.Size = UDim2.fromOffset(220 * popupScale, 0)
				if tipPadding then
					tipPadding.PaddingLeft = UDim.new(0, 8 * popupScale)
					tipPadding.PaddingRight = UDim.new(0, 8 * popupScale)
					tipPadding.PaddingTop = UDim.new(0, 6 * popupScale)
					tipPadding.PaddingBottom = UDim.new(0, 6 * popupScale)
				end
				local pos = UI.getLogicalPosition(target, root)
				local rootSize = UI.getLogicalAbsoluteSize(root)
				local targetSize = UI.getLogicalAbsoluteSize(target)
				local gap = 4 * popupScale
				local x = math.clamp(pos.X, gap, math.max(gap, rootSize.X - 228 * popupScale))
				if placement == "above" then
					tip.AnchorPoint = Vector2.new(0, 1)
					tip.Position = UDim2.fromOffset(x, math.max(gap, pos.Y - gap))
				else
					tip.AnchorPoint = Vector2.zero
					tip.Position = UDim2.fromOffset(x, pos.Y + targetSize.Y + gap)
				end
				tip.Visible = true
				activeTipHide = hide
			end)
		end)
		target.MouseLeave:Connect(hide)
		target.Destroying:Connect(hide)
	end

	-- Generic floating menu. Entries may also carry trailing text actions:
	-- { label = "Preset", onClick = ..., actions = { { label = "Rename", onClick = ... } } }
	-- Only one menu open at a time per binding. (activeMenuClose is declared
	-- above addTooltip so tooltips can suppress themselves while a menu is up.)
	function bound.closeMenus()
		if activeMenuClose then
			local f = activeMenuClose
			activeMenuClose = nil
			f()
		end
	end
	function bound.openMenu(anchor: GuiObject, entries, widthPx: number?, alignment: string?)
		bound.closeMenus()
		if activeTipHide then
			activeTipHide()
		end
		local root = popupRoot()
		if not root then
			return
		end
		local popupScale = relativeVisualScale(anchor, root)
		local width = (widthPx or 160) * popupScale

		local catcher = Instance.new("TextButton")
		catcher.Text = ""
		catcher.BackgroundTransparency = 1
		catcher.Size = UDim2.fromScale(1, 1)
		catcher.ZIndex = 250
		catcher.Parent = root

		local menu = Instance.new("ScrollingFrame")
		menu.Name = "PixelForgePopupMenu"
		menu.ZIndex = 251
		menu.BorderSizePixel = 0
		menu.ScrollBarThickness = math.max(4, math.floor(4 * popupScale + 0.5))
		menu.AutomaticCanvasSize = Enum.AutomaticSize.Y
		menu.CanvasSize = UDim2.new()
		Theme.mark(menu, "titlebarBg")
		corner(menu, 3)
		applyPopupChrome(menu)
		menu.Parent = root
		vlist(menu, 0)
		padding(menu, 2 * popupScale, 2 * popupScale, 2 * popupScale, 2 * popupScale)

		-- Reserve a left icon column only when some entry is checked, so plain
		-- action menus don't carry a dead gutter.
		local hasChecks = false
		for _, e in entries do
			if e.checked then
				hasChecks = true
				break
			end
		end

		local rowH = 24 * popupScale
		local count = 0
		for _, e in entries do
			count += 1
			local r = Instance.new("TextButton")
			r.Text = e.label
			r.TextXAlignment = Enum.TextXAlignment.Left
			r.TextSize = 12 * popupScale
			r.BorderSizePixel = 0
			r.BackgroundTransparency = 1
			r.AutoButtonColor = false
			r.Size = UDim2.new(1, 0, 0, rowH)
			r.ZIndex = 252
			applyFont(r)
			local actionWidth = 0
			for _, action in e.actions or {} do
				actionWidth += (action.width or 54) * popupScale
			end
			padding(r, (if hasChecks then 26 else 8) * popupScale, 0, 8 * popupScale + actionWidth, 0)
			if e.checked then
				-- Negative offset draws inside the padding gutter.
				local chk = Icons.make("check", r, {
					size = 11 * popupScale, role = "imageText", zindex = 252,
				})
				chk.AnchorPoint = Vector2.new(0, 0.5)
				chk.Position = UDim2.new(0, -18 * popupScale, 0.5, 0)
			end
			local t = Theme.get()
			r.TextColor3 = if e.disabled then t.dimText elseif e.danger then t.error else t.text
			r.Parent = menu
			if not e.disabled and e.actions then
				local xOffset = 0
				for i = #e.actions, 1, -1 do
					local action = e.actions[i]
					local actionW = (action.width or 54) * popupScale
					local actionBtn = makeButton(if action.icon then "" else action.label, r, {
						width = actionW - 4 * popupScale,
						height = rowH - 4 * popupScale,
						size = 10 * popupScale,
						variant = if action.danger then "danger" else "ghost",
					})
					actionBtn.AnchorPoint = Vector2.new(1, 0.5)
					-- UIPadding shrinks the coordinate space used by descendants;
					-- compensate for the reserved right gutter so actions hug the row edge.
					actionBtn.Position = UDim2.new(1, 6 * popupScale + actionWidth - xOffset, 0.5, 0)
					actionBtn.ZIndex = 253
					if action.icon then
						local icon = Icons.make(action.icon, actionBtn, {
							size = (action.iconSize or 12) * popupScale,
							role = if action.danger then "imageError" else "imageText",
							zindex = 254,
						})
						icon.AnchorPoint = Vector2.new(0.5, 0.5)
						icon.Position = UDim2.fromScale(0.5, 0.5)
					end
					actionBtn.MouseButton1Click:Connect(function()
						bound.closeMenus()
						if action.onClick then action.onClick() end
					end)
					xOffset += actionW
				end
			end
			if not e.disabled then
				r.MouseEnter:Connect(function()
					r.BackgroundTransparency = 0
					r.BackgroundColor3 = Theme.get().selected
				end)
				r.MouseLeave:Connect(function()
					r.BackgroundTransparency = 1
				end)
				r.MouseButton1Click:Connect(function()
					bound.closeMenus()
					if e.onClick then
						e.onClick()
					end
				end)
			end
		end

		local menuH = math.min(count, 12) * rowH + 4
		menu.Size = UDim2.fromOffset(width, menuH)

		-- Position under the anchor. Most menus preserve the historical
		-- right-alignment; individual callers can request centered placement.
		local aPos = UI.getLogicalPosition(anchor, root)
		local anchorSize = UI.getLogicalAbsoluteSize(anchor)
		local rootSize = UI.getLogicalAbsoluteSize(root)
		local idealX = if alignment == "center"
			then aPos.X + (anchorSize.X - width) / 2
			else aPos.X + anchorSize.X - width
		local x = math.clamp(idealX, 4, math.max(4, rootSize.X - width - 4))
		local y = aPos.Y + anchorSize.Y + 2
		if y + menuH > rootSize.Y - 4 then
			y = math.max(4, aPos.Y - menuH - 2)
		end
		menu.Position = UDim2.fromOffset(x, y)

		local scrollConnections = {}
		local function close()
			for _, connection in scrollConnections do connection:Disconnect() end
			table.clear(scrollConnections)
			if catcher then
				catcher:Destroy()
			end
			if menu then
				menu:Destroy()
			end
		end
		scrollConnections = closeOnAncestorScroll(anchor, bound.closeMenus)
		activeMenuClose = close
		catcher.MouseButton1Click:Connect(function()
			bound.closeMenus()
		end)
		anchor.Destroying:Connect(function()
			if activeMenuClose == close then
				activeMenuClose = nil
			end
			close()
		end)
	end

	-- Full Studio-native HSV picker. Roblox plugins cannot open the operating
	-- system's native colour dialog, so this popup provides the expected 2D
	-- saturation/value field, hue rail, hex/RGB entry, swatches, live preview,
	-- Apply, and Cancel in a host-safe implementation.
	function bound.openColorPicker(anchor: GuiObject, initial: Color3, onChange)
		bound.closeMenus()
		if activeTipHide then activeTipHide() end
		local root = popupRoot()
		if not root then return end

		local original = initial
		local h, s, v = initial:ToHSV()
		local committed = false
		local dragging = nil
		local dragConn = nil
		local dragInputConn = nil

		local catcher = Instance.new("TextButton")
		catcher.Text = ""
		catcher.BackgroundTransparency = 1
		catcher.Size = UDim2.fromScale(1, 1)
		catcher.ZIndex = 350
		catcher.Parent = root

		local popup = Instance.new("Frame")
		popup.Name = "PixelForgeColorPicker"
		popup.Size = UDim2.fromOffset(300, 354)
		popup.BorderSizePixel = 0
		popup.ZIndex = 351
		Theme.mark(popup, "titlebarBg")
		corner(popup, 4)
		applyPopupChrome(popup)
		popup.Parent = root

		local title = makeLabel("Choose color", popup, { size = 13, weight = Enum.FontWeight.SemiBold })
		title.Position = UDim2.fromOffset(12, 8)
		title.Size = UDim2.fromOffset(180, 20)
		title.ZIndex = 352

		local preview = Instance.new("Frame")
		preview.Position = UDim2.fromOffset(248, 8)
		preview.Size = UDim2.fromOffset(40, 24)
		preview.BorderSizePixel = 0
		preview.ZIndex = 352
		corner(preview, 3)
		themedStroke(preview, "inputBorder")
		preview.Parent = popup

		local sv = Instance.new("TextButton")
		sv.Text = ""
		sv.AutoButtonColor = false
		sv.Position = UDim2.fromOffset(12, 42)
		sv.Size = UDim2.fromOffset(240, 160)
		sv.BorderSizePixel = 0
		sv.ZIndex = 352
		sv.Parent = popup
		corner(sv, 3)

		local white = Instance.new("Frame")
		white.BackgroundColor3 = Color3.new(1, 1, 1)
		white.Size = UDim2.fromScale(1, 1)
		white.BorderSizePixel = 0
		white.ZIndex = 353
		white.Parent = sv
		local whiteGrad = Instance.new("UIGradient")
		whiteGrad.Transparency = NumberSequence.new({ NumberSequenceKeypoint.new(0, 0), NumberSequenceKeypoint.new(1, 1) })
		whiteGrad.Parent = white

		local black = Instance.new("Frame")
		black.BackgroundColor3 = Color3.new(0, 0, 0)
		black.Size = UDim2.fromScale(1, 1)
		black.BorderSizePixel = 0
		black.ZIndex = 354
		black.Parent = sv
		local blackGrad = Instance.new("UIGradient")
		blackGrad.Rotation = 90
		blackGrad.Transparency = NumberSequence.new({ NumberSequenceKeypoint.new(0, 1), NumberSequenceKeypoint.new(1, 0) })
		blackGrad.Parent = black

		local svMarker = Instance.new("Frame")
		svMarker.AnchorPoint = Vector2.new(0.5, 0.5)
		svMarker.Size = UDim2.fromOffset(10, 10)
		svMarker.BackgroundTransparency = 1
		svMarker.ZIndex = 356
		stroke(svMarker, Color3.new(1, 1, 1), 2)
		corner(svMarker, 5)
		svMarker.Parent = sv

		local hue = Instance.new("TextButton")
		hue.Text = ""
		hue.AutoButtonColor = false
		hue.Position = UDim2.fromOffset(264, 42)
		hue.Size = UDim2.fromOffset(24, 160)
		hue.BorderSizePixel = 0
		hue.ZIndex = 352
		hue.Parent = popup
		corner(hue, 3)
		local hueGrad = Instance.new("UIGradient")
		hueGrad.Rotation = 90
		hueGrad.Color = ColorSequence.new({
			ColorSequenceKeypoint.new(0, Color3.fromHSV(0, 1, 1)),
			ColorSequenceKeypoint.new(1/6, Color3.fromHSV(1/6, 1, 1)),
			ColorSequenceKeypoint.new(2/6, Color3.fromHSV(2/6, 1, 1)),
			ColorSequenceKeypoint.new(3/6, Color3.fromHSV(3/6, 1, 1)),
			ColorSequenceKeypoint.new(4/6, Color3.fromHSV(4/6, 1, 1)),
			ColorSequenceKeypoint.new(5/6, Color3.fromHSV(5/6, 1, 1)),
			ColorSequenceKeypoint.new(1, Color3.fromHSV(1, 1, 1)),
		})
		hueGrad.Parent = hue
		local hueMarker = Instance.new("Frame")
		hueMarker.AnchorPoint = Vector2.new(0.5, 0.5)
		hueMarker.Size = UDim2.new(1, 6, 0, 3)
		hueMarker.BackgroundColor3 = Color3.new(1, 1, 1)
		hueMarker.BorderSizePixel = 0
		hueMarker.ZIndex = 356
		stroke(hueMarker, Color3.new(0, 0, 0), 1)
		hueMarker.Parent = hue

		local fields = Instance.new("Frame")
		fields.BackgroundTransparency = 1
		fields.Position = UDim2.fromOffset(12, 254)
		fields.Size = UDim2.fromOffset(276, 44)
		fields.ZIndex = 352
		fields.Parent = popup

		local function field(labelText, x, width)
			local label = makeLabel(labelText, fields, { size = 10, role = "dimText" })
			label.Position = UDim2.fromOffset(x, 0)
			label.Size = UDim2.fromOffset(width, 14)
			label.ZIndex = 353
			local box = makeTextBox("", fields, { width = width, height = 24, textSize = 11 })
			box.Position = UDim2.fromOffset(x, 16)
			box.ZIndex = 353
			return box
		end
		local hexBox = field("HEX", 0, 78)
		local rBox = field("R", 86, 58)
		local gBox = field("G", 152, 58)
		local bBox = field("B", 218, 58)

		local function color(): Color3 return Color3.fromHSV(h, s, v) end
		local function refresh(fire)
			local c = color()
			preview.BackgroundColor3 = c
			sv.BackgroundColor3 = Color3.fromHSV(h, 1, 1)
			svMarker.Position = UDim2.fromScale(s, 1 - v)
			hueMarker.Position = UDim2.fromScale(0.5, h)
			if not hexBox:IsFocused() then hexBox.Text = Colors.toHex(c) end
			if not rBox:IsFocused() then rBox.Text = tostring(math.floor(c.R * 255 + 0.5)) end
			if not gBox:IsFocused() then gBox.Text = tostring(math.floor(c.G * 255 + 0.5)) end
			if not bBox:IsFocused() then bBox.Text = tostring(math.floor(c.B * 255 + 0.5)) end
			if fire then onChange(c) end
		end

		local function updateDrag()
			if not dragging then return end
			local m = getMouse()
			if dragging == "sv" then
				local svPos = UI.getLogicalPosition(sv, root)
				local svSize = UI.getLogicalAbsoluteSize(sv)
				s = math.clamp((m.X - svPos.X) / math.max(1, svSize.X), 0, 1)
				v = 1 - math.clamp((m.Y - svPos.Y) / math.max(1, svSize.Y), 0, 1)
			else
				local huePos = UI.getLogicalPosition(hue, root)
				local hueSize = UI.getLogicalAbsoluteSize(hue)
				h = math.clamp((m.Y - huePos.Y) / math.max(1, hueSize.Y), 0, 1)
			end
			refresh(true)
		end
		local function stopDrag()
			dragging = nil
			if dragConn then dragConn:Disconnect(); dragConn = nil end
			if dragInputConn then dragInputConn:Disconnect(); dragInputConn = nil end
		end
		local function beginDrag(kind, input)
			stopDrag()
			dragging = kind
			updateDrag()
			dragConn = RunService.Heartbeat:Connect(updateDrag)
			dragInputConn = input:GetPropertyChangedSignal("UserInputState"):Connect(function()
				if input.UserInputState == Enum.UserInputState.End
					or input.UserInputState == Enum.UserInputState.Cancel
				then
					stopDrag()
				end
			end)
		end
		sv.InputBegan:Connect(function(input)
			if input.UserInputType == Enum.UserInputType.MouseButton1 then beginDrag("sv", input) end
		end)
		hue.InputBegan:Connect(function(input)
			if input.UserInputType == Enum.UserInputType.MouseButton1 then beginDrag("hue", input) end
		end)
		sv.InputEnded:Connect(function(input)
			if input.UserInputType == Enum.UserInputType.MouseButton1 then stopDrag() end
		end)
		hue.InputEnded:Connect(function(input)
			if input.UserInputType == Enum.UserInputType.MouseButton1 then stopDrag() end
		end)
		local inputEndedConn = UserInputService.InputEnded:Connect(function(input)
			if input.UserInputType == Enum.UserInputType.MouseButton1 then stopDrag() end
		end)

		local swatches = Instance.new("Frame")
		swatches.BackgroundTransparency = 1
		swatches.Position = UDim2.fromOffset(12, 214)
		swatches.Size = UDim2.fromOffset(276, 28)
		swatches.ZIndex = 352
		swatches.Parent = popup
		hlist(swatches, 6)
		for _, preset in Colors.PRESETS do
			local c = preset
			local button = Instance.new("TextButton")
			button.Text = ""
			button.Size = UDim2.fromOffset(28, 24)
			button.BackgroundColor3 = c
			button.BorderSizePixel = 0
			button.ZIndex = 353
			corner(button, 3)
			themedStroke(button, "inputBorder")
			button.Parent = swatches
			button.MouseButton1Click:Connect(function()
				h, s, v = c:ToHSV()
				refresh(true)
			end)
		end

		local function commitHex()
			local c = Colors.parseHex(hexBox.Text)
			if c then h, s, v = c:ToHSV(); refresh(true) else refresh(false) end
		end
		hexBox.FocusLost:Connect(commitHex)
		local function commitRgb()
			local rr = math.clamp(tonumber(rBox.Text) or 0, 0, 255)
			local gg = math.clamp(tonumber(gBox.Text) or 0, 0, 255)
			local bb = math.clamp(tonumber(bBox.Text) or 0, 0, 255)
			h, s, v = Color3.fromRGB(rr, gg, bb):ToHSV()
			refresh(true)
		end
		rBox.FocusLost:Connect(commitRgb)
		gBox.FocusLost:Connect(commitRgb)
		bBox.FocusLost:Connect(commitRgb)

		local cancelBtn = makeButton("Cancel", popup, { width = 86, height = 28 })
		cancelBtn.Position = UDim2.fromOffset(108, 314)
		cancelBtn.ZIndex = 352
		local applyBtn = makeButton("Apply", popup, { width = 86, height = 28, variant = "primary" })
		applyBtn.Position = UDim2.fromOffset(202, 314)
		applyBtn.ZIndex = 352

		local scrollConnections = {}
		local function close()
			for _, connection in scrollConnections do connection:Disconnect() end
			table.clear(scrollConnections)
			stopDrag()
			if inputEndedConn then inputEndedConn:Disconnect(); inputEndedConn = nil end
			if not committed then onChange(original) end
			if catcher then catcher:Destroy() end
			if popup then popup:Destroy() end
		end
		activeMenuClose = close
		scrollConnections = closeOnAncestorScroll(anchor, bound.closeMenus)
		catcher.MouseButton1Click:Connect(bound.closeMenus)
		cancelBtn.MouseButton1Click:Connect(bound.closeMenus)
		applyBtn.MouseButton1Click:Connect(function()
			if hexBox:IsFocused() then
				commitHex()
			elseif rBox:IsFocused() or gBox:IsFocused() or bBox:IsFocused() then
				commitRgb()
			end
			committed = true
			bound.closeMenus()
		end)
		anchor.Destroying:Connect(function()
			if activeMenuClose == close then activeMenuClose = nil end
			close()
		end)

		local aPos = UI.getLogicalPosition(anchor, root)
		local anchorSize = UI.getLogicalAbsoluteSize(anchor)
		local rootSize = UI.getLogicalAbsoluteSize(root)
		local x = math.clamp(aPos.X, 4, math.max(4, rootSize.X - 304))
		local y = aPos.Y + anchorSize.Y + 4
		if y + 354 > rootSize.Y - 4 then y = math.max(4, aPos.Y - 358) end
		popup.Position = UDim2.fromOffset(x, y)
		refresh(false)
	end

	-- Anchored one-field prompt for lightweight rename flows.
	function bound.openTextPrompt(anchor: GuiObject, title: string, defaultValue: string, onSubmit, widthPx: number?, alignment: string?)
		local submitted = false
		bound.openMenu(anchor, {
			{ label = title, disabled = true },
			-- The row is only a layout host for the TextBox below. Marking it
			-- disabled prevents the menu's blue row-hover treatment showing
			-- through the focused input.
			{ label = "", disabled = true },
		}, widthPx or 240, alignment)
		local root = popupRoot()
		if not root then return end
		local menu = root:FindFirstChild("PixelForgePopupMenu")
		if not menu then return end
		local rows = {}
		for _, child in menu:GetChildren() do
			if child:IsA("TextButton") then table.insert(rows, child) end
		end
		table.sort(rows, function(a, b) return a.LayoutOrder < b.LayoutOrder end)
		local host = rows[2]
		if not host then return end
		local popupScale = relativeVisualScale(anchor, root)
		local box = makeTextBox(defaultValue, host, {
			fullWidth = true, height = 20 * popupScale, textSize = 12 * popupScale,
		})
		box.Position = UDim2.fromOffset(4 * popupScale, 2 * popupScale)
		box.Size = UDim2.new(1, -8 * popupScale, 0, 20 * popupScale)
		box.ZIndex = 254
		local function submit()
			if submitted then return end
			submitted = true
			local value = box.Text
			bound.closeMenus()
			onSubmit(value)
		end
		box.FocusLost:Connect(function(enterPressed)
			if enterPressed then submit() end
		end)
		box:CaptureFocus()
		box.CursorPosition = #box.Text + 1
		box.SelectionStart = 1
	end

	-- Dropdown: label? + value button opening a menu of options.
	-- opts: { label?, options: {string} | () -> {string}, default, onChange?,
	--         labelScale?, enabled? }
	function bound.makeDropdown(parent: Instance, opts)
		opts = opts or {}
		local row = Instance.new("Frame")
		row.BackgroundTransparency = 1
		row.Size = UDim2.new(1, 0, 0, 24)
		row.Parent = parent

		local labelScale = opts.labelScale or (opts.label and 0.4 or 0)
		if opts.label then
			local l = makeLabel(opts.label, row, { size = 13 })
			l.Size = UDim2.new(labelScale, -4, 1, 0)
		end

		local btn = Instance.new("TextButton")
		btn.Text = ""
		btn.AutoButtonColor = true
		btn.BorderSizePixel = 0
		btn.Position = UDim2.new(labelScale, 0, 0, 0)
		btn.Size = UDim2.new(1 - labelScale, 0, 1, 0)
		Theme.mark(btn, "inputBg")
		corner(btn, 2)
		themedStroke(btn, "inputBorder")
		btn.Parent = row

		local valueLabel = makeLabel(tostring(opts.default or ""), btn, { size = 12 })
		valueLabel.Position = UDim2.new(0, 8, 0, 0)
		valueLabel.Size = UDim2.new(1, -26, 1, 0)

		local arrow = Icons.make("chevronDown", btn, { size = 9, role = "imageDimText" })
		arrow.AnchorPoint = Vector2.new(1, 0.5)
		arrow.Position = UDim2.new(1, -7, 0.5, 0)

		local value = opts.default
		local enabled = opts.enabled ~= false
		local function setEnabled(nextEnabled)
			enabled = nextEnabled == true
			btn.Active = enabled
			btn.AutoButtonColor = enabled
			valueLabel.TextTransparency = if enabled then 0 else 0.45
			arrow.ImageTransparency = if enabled then 0 else 0.55
		end
		local function setValue(v, fireChange)
			value = v
			valueLabel.Text = tostring(v)
			if fireChange and opts.onChange then
				opts.onChange(v)
			end
		end
		btn.MouseButton1Click:Connect(function()
			if not enabled then return end
			local options = if typeof(opts.options) == "function" then opts.options() else opts.options
			local entries = {}
			for _, o in options or {} do
				table.insert(entries, {
					label = tostring(o),
					checked = o == value,
					onClick = function()
						setValue(o, true)
					end,
				})
			end
			local root = popupRoot()
			local localScale = if root then relativeVisualScale(btn, root) else 1
			local logicalWidth = UI.getLogicalAbsoluteSize(btn).X / localScale
			bound.openMenu(btn, entries, math.max(logicalWidth, 120))
		end)
		setEnabled(enabled)
		return {
			frame = row,
			setValue = setValue,
			getValue = function()
				return value
			end,
			button = btn,
			setEnabled = setEnabled,
		}
	end

	-- Slider with editable value box.
	-- opts: { label, min, max, default, step? (number | () -> number), suffix?,
	--         format?, onChange?, labelScale? }
	function bound.makeSlider(parent: Instance, opts)
		opts = opts or {}
		local min, max = opts.min or 0, opts.max or 1
		local value = math.clamp(opts.default or min, min, max)
		local labelScale = opts.labelScale or 0.42

		local row = Instance.new("Frame")
		row.BackgroundTransparency = 1
		row.Size = UDim2.new(1, 0, 0, 30)
		row.Parent = parent

		local label = makeLabel(opts.label or "", row, { size = 12, role = "subText" })
		label.Size = UDim2.new(labelScale, -4, 0, 16)

		local valueBox = Instance.new("TextBox")
		valueBox.Text = ""
		valueBox.TextSize = 12
		valueBox.Font = Enum.Font.Code
		valueBox.ClearTextOnFocus = false
		valueBox.BorderSizePixel = 0
		valueBox.TextXAlignment = Enum.TextXAlignment.Right
		valueBox.AnchorPoint = Vector2.new(1, 0)
		valueBox.Position = UDim2.new(1, 0, 0, 0)
		valueBox.Size = UDim2.fromOffset(58, 16)
		valueBox.BackgroundTransparency = 1
		onTheme(valueBox, function()
			valueBox.TextColor3 = Theme.get().text
		end)
		valueBox.Parent = row

		local track = Instance.new("Frame")
		track.BorderSizePixel = 0
		track.Position = UDim2.new(0, 0, 0, 22)
		track.Size = UDim2.new(1, 0, 0, 4)
		Theme.mark(track, "inputBg")
		corner(track, 2)
		track.Parent = row

		local fill = Instance.new("Frame")
		fill.BorderSizePixel = 0
		fill.Size = UDim2.new(0, 0, 1, 0)
		Theme.mark(fill, "accentBg")
		corner(fill, 2)
		fill.Parent = track

		local thumb = Instance.new("Frame")
		thumb.AnchorPoint = Vector2.new(0.5, 0.5)
		thumb.Size = UDim2.fromOffset(12, 12)
		thumb.BorderSizePixel = 0
		thumb.ZIndex = 2
		onTheme(thumb, function()
			thumb.BackgroundColor3 = Theme.get().text
		end)
		corner(thumb, 6)
		themedStroke(thumb, "border")
		thumb.Parent = track

		-- Oversized invisible hit area (easier to grab than a 4px track).
		local hit = Instance.new("TextButton")
		hit.Text = ""
		hit.BackgroundTransparency = 1
		hit.Position = UDim2.new(0, 0, 0, 14)
		hit.Size = UDim2.new(1, 0, 0, 18)
		hit.Parent = row

		local function fmt(v: number): string
			if opts.format then
				return opts.format(v)
			end
			local s = if math.abs(v - math.floor(v + 0.5)) < 0.005
				then tostring(math.floor(v + 0.5))
				else string.format("%.2f", v)
			return s .. (opts.suffix or "")
		end

		local function paint()
			local frac = if max > min then (value - min) / (max - min) else 0
			fill.Size = UDim2.new(frac, 0, 1, 0)
			thumb.Position = UDim2.new(frac, 0, 0.5, 0)
			valueBox.Text = fmt(value)
		end

		local function setValue(v, fireChange)
			value = math.clamp(v, min, max)
			paint()
			if fireChange and opts.onChange then
				opts.onChange(value)
			end
		end
		paint()

		valueBox.FocusLost:Connect(function()
			local n = tonumber((valueBox.Text:gsub("[^%d%+%-%.]", "")))
			if n then
				setValue(n, true)
			else
				paint()
			end
		end)

		-- Drag: Heartbeat poll in logical root coordinates. Works in dock
		-- widgets (InputChanged never fires there), scaled roots, and the
		-- unscaled CoreGui capture HUD.
		local dragging = false
		local dragConn: RBXScriptConnection? = nil
		local function stopDrag()
			dragging = false
			if dragConn then
				dragConn:Disconnect()
				dragConn = nil
			end
		end
		local function applyMouse()
			local m = getMouse()
			local root = popupRoot()
			if not root then return end
			local trackPos = UI.getLogicalPosition(track, root)
			local trackSize = UI.getLogicalAbsoluteSize(track)
			if trackSize.X <= 0 then
				return
			end
			local frac = math.clamp((m.X - trackPos.X) / trackSize.X, 0, 1)
			local v = min + frac * (max - min)
			local step = opts.step
			if typeof(step) == "function" then
				step = step()
			end
			if typeof(step) == "number" and step > 0 then
				v = min + math.floor((v - min) / step + 0.5) * step
			end
			setValue(v, true)
		end
		local function beginDrag()
			if dragging then
				return
			end
			dragging = true
			applyMouse()
			dragConn = RunService.Heartbeat:Connect(function()
				if not dragging then
					return
				end
				applyMouse()
			end)
		end
		hit.InputBegan:Connect(function(input)
			if input.UserInputType == Enum.UserInputType.MouseButton1 then
				beginDrag()
			end
		end)
		-- Stop on multiple sources: not all fire reliably in dock context. The
		-- global listener is disconnected with the row so rebuilt UIs don't
		-- accumulate connections.
		hit.InputEnded:Connect(function(input)
			if input.UserInputType == Enum.UserInputType.MouseButton1 then
				stopDrag()
			end
		end)
		local globalEnd = UserInputService.InputEnded:Connect(function(input)
			if input.UserInputType == Enum.UserInputType.MouseButton1 then
				stopDrag()
			end
		end)
		row.Destroying:Connect(function()
			stopDrag()
			globalEnd:Disconnect()
		end)

		return {
			frame = row,
			setValue = setValue,
			getValue = function()
				return value
			end,
		}
	end

	return bound
end

return UI
