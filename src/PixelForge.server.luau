--!nocheck
-- PixelForge - Icon Tool - Roblox Studio plugin for generating model icons.
--
-- BUILD:  rojo build default.project.json -o PixelForge.rbxmx
-- INSTALL: copy PixelForge.rbxmx to %LOCALAPPDATA%\Roblox\Plugins\
--          (restart Studio if it was open)
--
-- USAGE:
--   1. Select a Model in the explorer.
--   2. Click "PixelForge" in the Plugins toolbar to open the dock widget.
--   3. Adjust size / camera mode / background mode.
--   4. Click "Center on selection" to frame the model.
--   5. Click "Capture" — runs a two-pass chroma capture for transparent mode,
--      or single-pass for solid color mode.
--   6. Inspect the preview. If happy, click "Upload to Roblox".

local plugin = plugin :: Plugin

local CaptureService = game:GetService("CaptureService")
local AssetService = game:GetService("AssetService")
local Selection = game:GetService("Selection")
local CoreGui = game:GetService("CoreGui")
local Lighting = game:GetService("Lighting")
local Workspace = game:GetService("Workspace")
local StudioService = game:GetService("StudioService")
local TweenService = game:GetService("TweenService")
local UserInputService = game:GetService("UserInputService")

-- =====================================================================
-- Config
-- =====================================================================

local DEFAULT_ICON_SIZE = 256
local DEFAULT_FOV = 50      -- middle ground: a bit wide-ish, slight near-ortho feel
local FOV_MIN = 5            -- near-orthographic at very low FOV
local FOV_MAX = 90
local FRAMING_MARGIN = 1.15
local CENTER_TWEEN_TIME = 0.45

-- Aspect ratio presets. Free = independent W/H. Others snap H to W (or W to H)
-- based on which side changes.
local ASPECT_PRESETS = { "1:1", "4:3", "3:4", "16:9", "9:16", "Free" }
local function aspectRatioValue(name: string): number?
	if name == "1:1" then return 1
	elseif name == "4:3" then return 4 / 3
	elseif name == "3:4" then return 3 / 4
	elseif name == "16:9" then return 16 / 9
	elseif name == "9:16" then return 9 / 16
	else return nil end
end

local DEFAULT_KEY_A = Color3.fromRGB(255, 0, 255)
local DEFAULT_KEY_B = Color3.fromRGB(0, 255, 0)
local DEFAULT_SOLID_BG = Color3.fromRGB(40, 44, 52)

-- Settings persistence keys
local SETTING_PREFIX = "PixelForge_"

-- =====================================================================
-- State
-- =====================================================================

local state = {
	iconWidth = DEFAULT_ICON_SIZE,
	iconHeight = DEFAULT_ICON_SIZE,
	aspectRatio = "1:1",
	fov = DEFAULT_FOV,
	backgroundMode = "Transparent", -- or "Solid"
	solidBg = DEFAULT_SOLID_BG,
	keyA = DEFAULT_KEY_A,
	keyB = DEFAULT_KEY_B,
	lastEditableImage = nil :: EditableImage?,
}

-- =====================================================================
-- Persistence (plugin:GetSetting / SetSetting)
-- =====================================================================

local function loadSettings()
	local function get(key: string, default: any): any
		local ok, v = pcall(function() return plugin:GetSetting(SETTING_PREFIX .. key) end)
		if not ok or v == nil then return default end
		return v
	end
	local function asColor3(t: any, default: Color3): Color3
		if type(t) == "table" and t[1] and t[2] and t[3] then
			return Color3.new(t[1], t[2], t[3])
		end
		return default
	end
	state.iconWidth = get("iconWidth", DEFAULT_ICON_SIZE)
	state.iconHeight = get("iconHeight", DEFAULT_ICON_SIZE)
	state.fov = get("fov", DEFAULT_FOV)
	state.aspectRatio = get("aspectRatio", "1:1")
	state.backgroundMode = get("backgroundMode", "Transparent")
	state.keyA = asColor3(get("keyA", nil), DEFAULT_KEY_A)
	state.keyB = asColor3(get("keyB", nil), DEFAULT_KEY_B)
	state.solidBg = asColor3(get("solidBg", nil), DEFAULT_SOLID_BG)
end

local function saveSettings()
	local function set(key: string, value: any)
		pcall(function() plugin:SetSetting(SETTING_PREFIX .. key, value) end)
	end
	local function fromColor3(c: Color3): { number }
		return { c.R, c.G, c.B }
	end
	set("iconWidth", state.iconWidth)
	set("iconHeight", state.iconHeight)
	set("fov", state.fov)
	set("aspectRatio", state.aspectRatio)
	set("backgroundMode", state.backgroundMode)
	set("keyA", fromColor3(state.keyA))
	set("keyB", fromColor3(state.keyB))
	set("solidBg", fromColor3(state.solidBg))
end

loadSettings()

-- =====================================================================
-- Toolbar + widget
-- =====================================================================

local toolbar = plugin:CreateToolbar("PixelForge")
local toggleButton = toolbar:CreateButton(
	"PixelForge",
	"Open PixelForge - Icon Tool",
	"rbxassetid://127445541434435"
)

-- 3rd arg (InitialEnabledShouldOverrideRestore) = true so the dock always starts
-- closed on Studio launch, regardless of whether the user left it open last session.
local widgetInfo = DockWidgetPluginGuiInfo.new(
	Enum.InitialDockState.Left,
	false,
	true,
	320,
	720,
	280,
	520
)

local widget = plugin:CreateDockWidgetPluginGui("PixelForgeMain", widgetInfo)
widget.Title = "PixelForge - Icon Tool"
widget.Name = "PixelForge"

toggleButton.Click:Connect(function()
	widget.Enabled = not widget.Enabled
end)
widget:GetPropertyChangedSignal("Enabled"):Connect(function()
	toggleButton:SetActive(widget.Enabled)
end)

-- =====================================================================
-- UI primitives
-- =====================================================================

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
local function makeSlider(parent: Instance, opts: {
	label: string,
	min: number,
	max: number,
	default: number,
	suffix: string?,
	format: ((number) -> string)?,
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
	lbl.Size = UDim2.new(0.6, 0, 0, 16)
	lbl.Parent = row

	local valueText = Instance.new("TextLabel")
	valueText.BackgroundTransparency = 1
	valueText.Font = Enum.Font.Code
	valueText.TextSize = 13
	valueText.TextColor3 = Color3.fromRGB(230, 230, 240)
	valueText.TextXAlignment = Enum.TextXAlignment.Right
	valueText.Size = UDim2.new(0.4, 0, 0, 16)
	valueText.Position = UDim2.new(0.6, 0, 0, 0)
	valueText.Parent = row

	local track = Instance.new("Frame")
	track.BackgroundColor3 = Color3.fromRGB(35, 37, 45)
	track.BorderSizePixel = 0
	track.Size = UDim2.new(1, 0, 0, 6)
	track.Position = UDim2.new(0, 0, 0, 26)
	corner(track, 3)
	track.Parent = row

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

	local dragging = false
	local function setFromMouseX(x: number)
		local pos = track.AbsolutePosition
		local size = track.AbsoluteSize
		if size.X <= 0 then return end
		local t = math.clamp((x - pos.X) / size.X, 0, 1)
		setValue(opts.min + (opts.max - opts.min) * t, true)
	end

	track.InputBegan:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.MouseButton1 then
			dragging = true
			setFromMouseX(input.Position.X)
		end
	end)
	thumb.InputBegan:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.MouseButton1 then
			dragging = true
		end
	end)
	UserInputService.InputChanged:Connect(function(input)
		if dragging and input.UserInputType == Enum.UserInputType.MouseMovement then
			setFromMouseX(input.Position.X)
		end
	end)
	UserInputService.InputEnded:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.MouseButton1 then
			dragging = false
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

-- =====================================================================
-- Build widget UI
-- =====================================================================

local root = Instance.new("Frame")
root.BackgroundColor3 = Color3.fromRGB(28, 30, 36)
root.BorderSizePixel = 0
root.Size = UDim2.fromScale(1, 1)
root.Parent = widget

local scroll = Instance.new("ScrollingFrame")
scroll.BackgroundTransparency = 1
scroll.Size = UDim2.new(1, 0, 1, 0)
scroll.CanvasSize = UDim2.new()
scroll.AutomaticCanvasSize = Enum.AutomaticSize.Y
scroll.ScrollBarThickness = 6
scroll.ScrollBarImageColor3 = Color3.fromRGB(80, 80, 90)
scroll.BorderSizePixel = 0
scroll.Parent = root

local mainPad = Instance.new("UIPadding")
mainPad.PaddingTop = UDim.new(0, 12)
mainPad.PaddingBottom = UDim.new(0, 12)
mainPad.PaddingLeft = UDim.new(0, 12)
mainPad.PaddingRight = UDim.new(0, 12)
mainPad.Parent = scroll

local mainList = Instance.new("UIListLayout")
mainList.Padding = UDim.new(0, 10)
mainList.SortOrder = Enum.SortOrder.LayoutOrder
mainList.Parent = scroll

-- Selection section
local selSection = makeSection("Selection", scroll, 1)
local selectionLabel = makeLabel("(nothing selected)", selSection)
selectionLabel.TextColor3 = Color3.fromRGB(180, 180, 190)

-- Size section
local sizeSection = makeSection("Icon size", scroll, 2)

local SIZE_PRESETS = { 64, 128, 256, 512, 1024 }
local presetRow = Instance.new("Frame")
presetRow.BackgroundTransparency = 1
presetRow.Size = UDim2.new(1, 0, 0, 26)
presetRow.Parent = sizeSection
local presetLayout = Instance.new("UIListLayout")
presetLayout.FillDirection = Enum.FillDirection.Horizontal
presetLayout.Padding = UDim.new(0, 4)
presetLayout.SortOrder = Enum.SortOrder.LayoutOrder
presetLayout.Parent = presetRow

-- Aspect-ratio cycle
local aspectCycle
local widthBox, heightBox

local sizeRow = Instance.new("Frame")
sizeRow.BackgroundTransparency = 1
sizeRow.Size = UDim2.new(1, 0, 0, 28)
sizeRow.Parent = sizeSection
widthBox = makeTextBox(tostring(state.iconWidth), sizeRow, 76)
widthBox.Position = UDim2.new(0, 0, 0, 0)
local xSep = Instance.new("TextLabel")
xSep.BackgroundTransparency = 1
xSep.TextColor3 = Color3.fromRGB(200, 200, 210)
xSep.Font = Enum.Font.Gotham
xSep.TextSize = 14
xSep.Text = "×"
xSep.Size = UDim2.new(0, 18, 0, 26)
xSep.Position = UDim2.new(0, 80, 0, 0)
xSep.Parent = sizeRow
heightBox = makeTextBox(tostring(state.iconHeight), sizeRow, 76)
heightBox.Position = UDim2.new(0, 100, 0, 0)

local pxHint = Instance.new("TextLabel")
pxHint.BackgroundTransparency = 1
pxHint.TextColor3 = Color3.fromRGB(120, 122, 135)
pxHint.Font = Enum.Font.Gotham
pxHint.TextSize = 11
pxHint.TextXAlignment = Enum.TextXAlignment.Left
pxHint.Text = "px"
pxHint.Size = UDim2.new(0, 30, 0, 26)
pxHint.Position = UDim2.new(0, 182, 0, 0)
pxHint.Parent = sizeRow

-- Preset buttons: clicking a preset uses it for both width and height; if the
-- aspect is non-Free, the H is then derived from the chosen W.
for _, s in SIZE_PRESETS do
	local btn = Instance.new("TextButton")
	btn.BackgroundColor3 = Color3.fromRGB(55, 57, 68)
	btn.BorderSizePixel = 0
	btn.TextColor3 = Color3.fromRGB(220, 220, 230)
	btn.Font = Enum.Font.Code
	btn.TextSize = 12
	btn.Text = tostring(s)
	btn.Size = UDim2.new(0, 42, 1, 0)
	btn.AutoButtonColor = true
	corner(btn, 4)
	btn.Parent = presetRow
	btn.MouseButton1Click:Connect(function()
		state.iconWidth = s
		local ar = aspectRatioValue(state.aspectRatio)
		if ar then
			state.iconHeight = math.max(16, math.floor(s / ar + 0.5))
		else
			state.iconHeight = s
		end
		widthBox.Text = tostring(state.iconWidth)
		heightBox.Text = tostring(state.iconHeight)
	end)
end

aspectCycle = makeCycle(sizeSection, {
	label = "Aspect ratio",
	options = ASPECT_PRESETS,
	default = state.aspectRatio,
	onChange = function(v)
		state.aspectRatio = v
		local ar = aspectRatioValue(v)
		if ar then
			-- Snap height to match the new ratio, keeping width
			state.iconHeight = math.clamp(math.floor(state.iconWidth / ar + 0.5), 16, 2048)
			heightBox.Text = tostring(state.iconHeight)
		end
	end,
})

-- Camera section: FOV slider replaces the Perspective/Orthographic toggle.
local cameraSection = makeSection("Camera", scroll, 3)
local fovSlider
fovSlider = makeSlider(cameraSection, {
	label = "Field of view",
	min = FOV_MIN,
	max = FOV_MAX,
	default = state.fov,
	suffix = "°",
	onChange = function(v)
		state.fov = v
		-- Live-preview: also push to camera FOV so the user sees the framing change.
		local cam = Workspace.CurrentCamera
		if cam then cam.FieldOfView = v end
	end,
})
local fovHint = Instance.new("TextLabel")
fovHint.BackgroundTransparency = 1
fovHint.TextColor3 = Color3.fromRGB(120, 122, 135)
fovHint.Font = Enum.Font.Gotham
fovHint.TextSize = 11
fovHint.TextXAlignment = Enum.TextXAlignment.Left
fovHint.TextWrapped = true
fovHint.Text = "Low FOV = orthographic look. High FOV = realistic perspective."
fovHint.Size = UDim2.new(1, 0, 0, 28)
fovHint.Parent = cameraSection

-- Background mode section
local bgSection = makeSection("Background", scroll, 4)
local bgRow = Instance.new("Frame")
bgRow.BackgroundTransparency = 1
bgRow.Size = UDim2.new(1, 0, 0, 32)
bgRow.Parent = bgSection
local transparentButton = makeButton("Transparent", bgRow)
transparentButton.Size = UDim2.new(0.5, -3, 1, 0)
transparentButton.Position = UDim2.new(0, 0, 0, 0)
local solidButton = makeButton("Solid color", bgRow)
solidButton.Size = UDim2.new(0.5, -3, 1, 0)
solidButton.Position = UDim2.new(0.5, 3, 0, 0)

-- Color rows: hex input + clickable swatch that cycles through preset
-- key-friendly colors (high-saturation, far apart in RGB space).
local COLOR_PRESETS = {
	Color3.fromRGB(255, 0, 255),  -- magenta
	Color3.fromRGB(0, 255, 0),    -- green
	Color3.fromRGB(0, 255, 255),  -- cyan
	Color3.fromRGB(255, 255, 0),  -- yellow
	Color3.fromRGB(255, 0, 0),    -- red
	Color3.fromRGB(0, 0, 255),    -- blue
	Color3.fromRGB(255, 255, 255),-- white
	Color3.fromRGB(0, 0, 0),      -- black
}

local function parseHex(s: string): Color3?
	s = s:gsub("[#%s]", "")
	if #s == 3 then
		-- "#FA0" → "FFAA00"
		s = s:sub(1, 1):rep(2) .. s:sub(2, 2):rep(2) .. s:sub(3, 3):rep(2)
	end
	if #s ~= 6 then return nil end
	local r = tonumber(s:sub(1, 2), 16)
	local g = tonumber(s:sub(3, 4), 16)
	local b = tonumber(s:sub(5, 6), 16)
	if not r or not g or not b then return nil end
	return Color3.fromRGB(r, g, b)
end

local function colorToHex(c: Color3): string
	return string.format("#%02X%02X%02X",
		math.floor(c.R * 255 + 0.5),
		math.floor(c.G * 255 + 0.5),
		math.floor(c.B * 255 + 0.5))
end

local function colorRow(parent: Instance, label: string, initial: Color3, onChange: ((Color3) -> ())?)
	local row = Instance.new("Frame")
	row.BackgroundTransparency = 1
	row.Size = UDim2.new(1, 0, 0, 28)
	row.Parent = parent

	local lbl = Instance.new("TextLabel")
	lbl.BackgroundTransparency = 1
	lbl.TextColor3 = Color3.fromRGB(200, 200, 210)
	lbl.Font = Enum.Font.Gotham
	lbl.TextSize = 13
	lbl.TextXAlignment = Enum.TextXAlignment.Left
	lbl.Text = label
	lbl.Size = UDim2.new(0, 50, 1, 0)
	lbl.Parent = row

	local current = initial

	local hexBox = makeTextBox(colorToHex(initial), row, 100)
	hexBox.Position = UDim2.new(0, 54, 0, 1)
	hexBox.Font = Enum.Font.Code

	local swatch = Instance.new("TextButton")
	swatch.Text = ""
	swatch.AutoButtonColor = false
	swatch.BackgroundColor3 = initial
	swatch.BorderSizePixel = 0
	swatch.Size = UDim2.new(0, 26, 0, 26)
	swatch.Position = UDim2.new(0, 160, 0, 1)
	corner(swatch, 4)
	stroke(swatch, Color3.fromRGB(80, 80, 90), 1)
	swatch.Parent = row

	local hint = Instance.new("TextLabel")
	hint.BackgroundTransparency = 1
	hint.TextColor3 = Color3.fromRGB(120, 122, 135)
	hint.Font = Enum.Font.Gotham
	hint.TextSize = 11
	hint.TextXAlignment = Enum.TextXAlignment.Left
	hint.Text = "(click swatch to cycle)"
	hint.Size = UDim2.new(0, 130, 1, 0)
	hint.Position = UDim2.new(0, 194, 0, 0)
	hint.Parent = row

	local function setCurrent(c: Color3)
		current = c
		swatch.BackgroundColor3 = c
		hexBox.Text = colorToHex(c)
		if onChange then onChange(c) end
	end

	hexBox.FocusLost:Connect(function()
		local c = parseHex(hexBox.Text)
		if c then
			setCurrent(c)
		else
			hexBox.Text = colorToHex(current) -- revert
		end
	end)

	-- Click swatch → cycle to next preset
	local presetIndex = 0
	swatch.MouseButton1Click:Connect(function()
		presetIndex = (presetIndex % #COLOR_PRESETS) + 1
		setCurrent(COLOR_PRESETS[presetIndex])
	end)

	local function read(): Color3
		return current
	end
	return read
end

local readKeyA = colorRow(bgSection, "Key A", state.keyA, function(c) state.keyA = c end)
local readKeyB = colorRow(bgSection, "Key B", state.keyB, function(c) state.keyB = c end)
local readSolid = colorRow(bgSection, "Solid", state.solidBg, function(c) state.solidBg = c end)

local keyBLabel = bgSection:FindFirstChildOfClass("Frame") -- placeholder; we'll find labels by walking
-- We don't need to hide Key B in solid mode (it's harmless), just visually subtle.

-- Action buttons
local centerButton = makeButton("Center camera on selection", scroll)
centerButton.LayoutOrder = 5
centerButton.BackgroundColor3 = Color3.fromRGB(70, 100, 130)

local captureButton = makeButton("Capture", scroll)
captureButton.LayoutOrder = 6
captureButton.BackgroundColor3 = Color3.fromRGB(80, 140, 90)

-- Preview area
local previewSection = makeSection("Preview", scroll, 7)
local previewFrame = Instance.new("Frame")
previewFrame.BackgroundColor3 = Color3.fromRGB(20, 22, 28)
previewFrame.BorderSizePixel = 0
previewFrame.Size = UDim2.new(1, 0, 0, 220)
previewFrame.ClipsDescendants = true
corner(previewFrame, 4)
stroke(previewFrame, Color3.fromRGB(55, 57, 68), 1)
previewFrame.Parent = previewSection

-- Build a small checker-pattern EditableImage to show behind the preview
-- (transparent pixels reveal it so the user can verify alpha worked).
local checkerImg = AssetService:CreateEditableImage({ Size = Vector2.new(16, 16) })
do
	local buf = buffer.create(16 * 16 * 4)
	for y = 0, 15 do
		for x = 0, 15 do
			local on = (math.floor(x / 8) + math.floor(y / 8)) % 2 == 0
			local c = if on then 180 else 130
			local i = (y * 16 + x) * 4
			buffer.writeu8(buf, i + 0, c)
			buffer.writeu8(buf, i + 1, c)
			buffer.writeu8(buf, i + 2, c)
			buffer.writeu8(buf, i + 3, 255)
		end
	end
	checkerImg:WritePixelsBuffer(Vector2.zero, Vector2.new(16, 16), buf)
end

local checkerBg = Instance.new("ImageLabel")
checkerBg.BackgroundTransparency = 1
checkerBg.BorderSizePixel = 0
checkerBg.ScaleType = Enum.ScaleType.Tile
checkerBg.TileSize = UDim2.fromOffset(16, 16)
checkerBg.ImageContent = Content.fromObject(checkerImg)
checkerBg.Size = UDim2.new(1, -16, 1, -16)
checkerBg.Position = UDim2.new(0, 8, 0, 8)
checkerBg.Parent = previewFrame

local previewImage = Instance.new("ImageLabel")
previewImage.BackgroundTransparency = 1
previewImage.ScaleType = Enum.ScaleType.Fit
previewImage.Size = UDim2.new(1, -16, 1, -16)
previewImage.Position = UDim2.new(0, 8, 0, 8)
previewImage.Image = ""
previewImage.Parent = previewFrame

local uploadButton = makeButton("Upload to Roblox", scroll)
uploadButton.LayoutOrder = 8
uploadButton.BackgroundColor3 = Color3.fromRGB(140, 100, 60)
uploadButton.AutoButtonColor = false
uploadButton.TextTransparency = 0.5

-- Result section (shown after a successful upload)
local resultSection = makeSection("Last upload", scroll, 9)
resultSection.Visible = false

-- Helper text above the box
local idHint = Instance.new("TextLabel")
idHint.BackgroundTransparency = 1
idHint.TextColor3 = Color3.fromRGB(150, 152, 165)
idHint.Font = Enum.Font.Gotham
idHint.TextSize = 11
idHint.TextXAlignment = Enum.TextXAlignment.Left
idHint.Text = "Click a button below — text will be selected, then Ctrl+C."
idHint.Size = UDim2.new(1, 0, 0, 14)
idHint.Parent = resultSection

-- The TextBox holds whichever form (raw id / rbxassetid://) the user picked
-- last. It must be TextEditable so it can receive focus + selection.
local idBox = Instance.new("TextBox")
idBox.BackgroundColor3 = Color3.fromRGB(35, 37, 45)
idBox.BorderSizePixel = 0
idBox.TextColor3 = Color3.fromRGB(240, 240, 240)
idBox.Font = Enum.Font.Code
idBox.TextSize = 14
idBox.Text = ""
idBox.ClearTextOnFocus = false
idBox.TextEditable = true
idBox.MultiLine = false
idBox.TextXAlignment = Enum.TextXAlignment.Left
idBox.Size = UDim2.new(1, 0, 0, 28)
local idBoxPad = Instance.new("UIPadding")
idBoxPad.PaddingLeft = UDim.new(0, 8)
idBoxPad.PaddingRight = UDim.new(0, 8)
idBoxPad.Parent = idBox
corner(idBox, 4)
idBox.Parent = resultSection

local function selectAll()
	idBox:CaptureFocus()
	idBox.CursorPosition = #idBox.Text + 1
	idBox.SelectionStart = 1
end

-- Click the box itself → reselect all
idBox.Focused:Connect(function()
	-- Defer one frame so Roblox doesn't immediately clear the selection
	task.defer(function()
		idBox.CursorPosition = #idBox.Text + 1
		idBox.SelectionStart = 1
	end)
end)

local currentAssetId = ""

local copyRow = Instance.new("Frame")
copyRow.BackgroundTransparency = 1
copyRow.Size = UDim2.new(1, 0, 0, 30)
copyRow.Parent = resultSection
local copyIdButton = makeButton("Select ID", copyRow)
copyIdButton.Size = UDim2.new(0.5, -3, 1, 0)
copyIdButton.Position = UDim2.new(0, 0, 0, 0)
copyIdButton.BackgroundColor3 = Color3.fromRGB(60, 100, 130)
local copyUriButton = makeButton("Select rbxassetid://", copyRow)
copyUriButton.Size = UDim2.new(0.5, -3, 1, 0)
copyUriButton.Position = UDim2.new(0.5, 3, 0, 0)
copyUriButton.BackgroundColor3 = Color3.fromRGB(60, 100, 130)

-- Best-effort clipboard. setclipboard isn't reliable in plugin context, so
-- the box-select-and-Ctrl+C path is the actual guarantee.
local function tryClipboard(text: string): boolean
	if not setclipboard then return false end
	local ok = pcall(setclipboard, text)
	return ok
end

local function flashButton(btn: TextButton, original: Color3, label: string)
	local prevText = btn.Text
	btn.Text = label
	btn.BackgroundColor3 = Color3.fromRGB(80, 150, 90)
	task.delay(1.2, function()
		btn.Text = prevText
		btn.BackgroundColor3 = original
	end)
end

local function setResult(assetId: string?)
	if not assetId or assetId == "" then
		resultSection.Visible = false
		currentAssetId = ""
		return
	end
	currentAssetId = assetId
	idBox.Text = assetId
	resultSection.Visible = true
end

local copyIdOriginal = copyIdButton.BackgroundColor3
local copyUriOriginal = copyUriButton.BackgroundColor3

copyIdButton.MouseButton1Click:Connect(function()
	if currentAssetId == "" then return end
	idBox.Text = currentAssetId
	selectAll()
	local copied = tryClipboard(currentAssetId)
	flashButton(copyIdButton, copyIdOriginal, if copied then "Copied ✓" else "Selected — Ctrl+C")
end)
copyUriButton.MouseButton1Click:Connect(function()
	if currentAssetId == "" then return end
	local uri = "rbxassetid://" .. currentAssetId
	idBox.Text = uri
	selectAll()
	local copied = tryClipboard(uri)
	flashButton(copyUriButton, copyUriOriginal, if copied then "Copied ✓" else "Selected — Ctrl+C")
end)

-- Status text
local status = Instance.new("TextLabel")
status.BackgroundTransparency = 1
status.TextColor3 = Color3.fromRGB(180, 180, 200)
status.Font = Enum.Font.Gotham
status.TextSize = 12
status.TextWrapped = true
status.TextXAlignment = Enum.TextXAlignment.Left
status.TextYAlignment = Enum.TextYAlignment.Top
status.Size = UDim2.new(1, 0, 0, 40)
status.LayoutOrder = 10
status.Text = "Ready."
status.Parent = scroll

local function setStatus(text: string, isError: boolean?)
	status.Text = text
	status.TextColor3 = if isError then Color3.fromRGB(255, 130, 130) else Color3.fromRGB(180, 180, 200)
end

-- =====================================================================
-- Mode highlighting
-- =====================================================================

local function highlightButtons(active: TextButton, inactive: TextButton, activeColor: Color3)
	active.BackgroundColor3 = activeColor
	inactive.BackgroundColor3 = Color3.fromRGB(60, 62, 75)
end

local function refreshButtonStates()
	if state.backgroundMode == "Transparent" then
		highlightButtons(transparentButton, solidButton, Color3.fromRGB(110, 90, 160))
	else
		highlightButtons(solidButton, transparentButton, Color3.fromRGB(110, 90, 160))
	end
end
refreshButtonStates()

transparentButton.MouseButton1Click:Connect(function()
	state.backgroundMode = "Transparent"
	refreshButtonStates()
end)
solidButton.MouseButton1Click:Connect(function()
	state.backgroundMode = "Solid"
	refreshButtonStates()
end)

local function readSizes(changedBox: TextBox?)
	local w = tonumber(widthBox.Text) or DEFAULT_ICON_SIZE
	local h = tonumber(heightBox.Text) or DEFAULT_ICON_SIZE
	w = math.clamp(math.floor(w), 16, 2048)
	h = math.clamp(math.floor(h), 16, 2048)
	local ar = aspectRatioValue(state.aspectRatio)
	if ar then
		if changedBox == heightBox then
			w = math.clamp(math.floor(h * ar + 0.5), 16, 2048)
		else
			h = math.clamp(math.floor(w / ar + 0.5), 16, 2048)
		end
	end
	state.iconWidth, state.iconHeight = w, h
	widthBox.Text = tostring(w)
	heightBox.Text = tostring(h)
end
widthBox.FocusLost:Connect(function() readSizes(widthBox) end)
heightBox.FocusLost:Connect(function() readSizes(heightBox) end)

-- =====================================================================
-- On-screen overlay (icon crop area)
-- =====================================================================

local overlayGui = Instance.new("ScreenGui")
overlayGui.Name = "PixelForgeOverlay"
overlayGui.IgnoreGuiInset = true
overlayGui.DisplayOrder = 5
overlayGui.ResetOnSpawn = false
overlayGui.Enabled = false
overlayGui.Parent = CoreGui

local overlayFrame = Instance.new("Frame")
overlayFrame.BackgroundTransparency = 1
overlayFrame.Size = UDim2.fromScale(1, 1)
overlayFrame.Parent = overlayGui

-- Dim regions (top, bottom, left, right of the icon rectangle)
local function makeDim()
	local f = Instance.new("Frame")
	f.BackgroundColor3 = Color3.new(0, 0, 0)
	f.BackgroundTransparency = 0.55
	f.BorderSizePixel = 0
	f.Parent = overlayFrame
	return f
end
local dimTop = makeDim()
local dimBottom = makeDim()
local dimLeft = makeDim()
local dimRight = makeDim()

local cropOutline = Instance.new("Frame")
cropOutline.BackgroundTransparency = 1
cropOutline.BorderSizePixel = 0
cropOutline.Parent = overlayFrame
stroke(cropOutline, Color3.fromRGB(255, 255, 255), 2)

local function updateOverlay()
	local cam = Workspace.CurrentCamera
	if not cam then return end
	local vp = cam.ViewportSize
	if vp.X <= 0 or vp.Y <= 0 then return end
	local iconAR = state.iconWidth / state.iconHeight
	local vpAR = vp.X / vp.Y
	local cropW, cropH
	if iconAR > vpAR then
		-- Icon is wider relative to viewport: fit width
		cropW = vp.X
		cropH = vp.X / iconAR
	else
		cropH = vp.Y
		cropW = vp.Y * iconAR
	end
	local cropX = (vp.X - cropW) / 2
	local cropY = (vp.Y - cropH) / 2

	cropOutline.Position = UDim2.fromOffset(cropX, cropY)
	cropOutline.Size = UDim2.fromOffset(cropW, cropH)

	dimTop.Position = UDim2.fromOffset(0, 0)
	dimTop.Size = UDim2.fromOffset(vp.X, cropY)
	dimBottom.Position = UDim2.fromOffset(0, cropY + cropH)
	dimBottom.Size = UDim2.fromOffset(vp.X, vp.Y - (cropY + cropH))
	dimLeft.Position = UDim2.fromOffset(0, cropY)
	dimLeft.Size = UDim2.fromOffset(cropX, cropH)
	dimRight.Position = UDim2.fromOffset(cropX + cropW, cropY)
	dimRight.Size = UDim2.fromOffset(vp.X - (cropX + cropW), cropH)
end

local overlayConn = nil :: RBXScriptConnection?
local function setOverlayActive(active: boolean)
	overlayGui.Enabled = active
	if overlayConn then overlayConn:Disconnect() end
	if active then
		updateOverlay()
		overlayConn = game:GetService("RunService").RenderStepped:Connect(updateOverlay)
	else
		overlayConn = nil
	end
end

widget:GetPropertyChangedSignal("Enabled"):Connect(function()
	setOverlayActive(widget.Enabled)
	if not widget.Enabled then
		saveSettings()
	end
end)
setOverlayActive(widget.Enabled)

-- Recompute overlay when size changes
widthBox.FocusLost:Connect(updateOverlay)
heightBox.FocusLost:Connect(updateOverlay)

-- =====================================================================
-- Selection tracking
-- =====================================================================

local function getSelectedModel(): Model?
	local sel = Selection:Get()
	for _, inst in sel do
		if inst:IsA("Model") then
			return inst
		end
	end
	return nil
end

local function refreshSelectionLabel()
	local m = getSelectedModel()
	if m then
		selectionLabel.Text = "Selected: " .. m.Name
		selectionLabel.TextColor3 = Color3.fromRGB(200, 220, 200)
	else
		selectionLabel.Text = "(select a Model in the explorer)"
		selectionLabel.TextColor3 = Color3.fromRGB(180, 180, 190)
	end
end
Selection.SelectionChanged:Connect(refreshSelectionLabel)
refreshSelectionLabel()

-- =====================================================================
-- Camera framing
-- =====================================================================

local function boundingSphereRadius(model: Model): (Vector3, number)
	local cf, size = model:GetBoundingBox()
	local r = math.sqrt(size.X * size.X + size.Y * size.Y + size.Z * size.Z) / 2
	return cf.Position, r
end

local function frameCameraOnSelection()
	local m = getSelectedModel()
	if not m then
		setStatus("Select a Model first.", true)
		return
	end
	local cam = Workspace.CurrentCamera
	if not cam then return end

	local center, radius = boundingSphereRadius(m)
	local fovDeg = state.fov
	local fovRad = math.rad(fovDeg)
	local distance = (radius * FRAMING_MARGIN) / math.tan(fovRad / 2)

	-- Robust direction: use the vector from camera to model so the framing
	-- works even if the camera was looking away (current LookVector might
	-- not point at the model at all). Fall back to a 30°-down angle if the
	-- camera is exactly on the model center.
	local camPos = cam.CFrame.Position
	local toModel = center - camPos
	local dir: Vector3
	if toModel.Magnitude > 0.001 then
		dir = toModel.Unit
	else
		dir = Vector3.new(0, -0.3, -1).Unit
	end
	local newPos = center - dir * distance
	local targetCFrame = CFrame.lookAt(newPos, center, Vector3.yAxis)

	-- Smooth lerp via TweenService so the camera glides into place.
	local tweenInfo = TweenInfo.new(CENTER_TWEEN_TIME, Enum.EasingStyle.Quart, Enum.EasingDirection.Out)
	TweenService:Create(cam, tweenInfo, { FieldOfView = fovDeg, CFrame = targetCFrame }):Play()
	setStatus(string.format("Framed '%s'  (radius=%.1f  dist=%.1f  fov=%d°)", m.Name, radius, distance, fovDeg))
end

centerButton.MouseButton1Click:Connect(frameCameraOnSelection)

-- =====================================================================
-- Backdrop part + lighting management
-- =====================================================================

type LightingSnapshot = {
	effects: { { effect: Instance, enabled: boolean } },
}

-- Surgical: keep Sky (indirect ambient from skybox makes colors vivid), keep
-- Atmosphere (haze is mostly linear and applies equally to both captures),
-- keep ColorCorrection (linear-ish; brightness/contrast/tint are linear,
-- saturation is mildly non-linear but the matte tightening absorbs that
-- error). Disable only effects that break the two-pass math by smearing
-- pixels into their neighbors unevenly between the two captures.
local DISABLE_EFFECT_CLASSES = {
	BloomEffect = true,         -- bright magenta/green backdrop blooms into model edges, different per pass
	DepthOfFieldEffect = true,  -- depth-based blur smears backdrop into model
	SunRaysEffect = true,       -- adds light scatter depending on sun + bright surfaces
	BlurEffect = true,          -- uniform blur smears backdrop into model
}

local function neutralizeLighting(): LightingSnapshot
	local snap: LightingSnapshot = { effects = {} }
	for _, child in Lighting:GetChildren() do
		if DISABLE_EFFECT_CLASSES[child.ClassName] then
			table.insert(snap.effects, { effect = child, enabled = (child :: any).Enabled })
			;(child :: any).Enabled = false
		end
	end
	return snap
end

local function restoreLighting(snap: LightingSnapshot)
	for _, e in snap.effects do
		(e.effect :: any).Enabled = e.enabled
	end
end

-- Hide visible geometry between the camera and the backdrop. Without this,
-- anything occluding the backdrop (a baseplate, a wall) appears in the icon —
-- those pixels look the same in both passes so the alpha math reads them as
-- opaque, including any shadows the model casts onto them.
--
-- Spatial: instead of iterating the whole Workspace (slow on large places),
-- query a sphere covering camera+model+backdrop region with
-- GetPartBoundsInRadius, then walk the children of those parts for any
-- attached Decals / Particles.
type GeometrySnapshot = { restorations: { { obj: any, prop: string, value: any } } }

local function hideOtherGeometry(model: Model, backdrop: Part): GeometrySnapshot
	local snap: GeometrySnapshot = { restorations = {} }
	local function record(obj: Instance, prop: string)
		table.insert(snap.restorations, { obj = obj, prop = prop, value = (obj :: any)[prop] })
	end

	local cam = Workspace.CurrentCamera
	if not cam then return snap end

	local _, radius = boundingSphereRadius(model)
	local camPos = cam.CFrame.Position
	local modelCenter = model:GetBoundingBox().Position
	local searchCenter = (camPos + modelCenter) / 2
	-- Cover the entire camera-to-backdrop axis plus generous lateral margin.
	local searchRadius = (camPos - modelCenter).Magnitude * 0.5 + radius * 8

	local params = OverlapParams.new()
	params.MaxParts = 0  -- no limit
	params.FilterType = Enum.RaycastFilterType.Exclude
	params.FilterDescendantsInstances = { model, backdrop }

	local candidates = Workspace:GetPartBoundsInRadius(searchCenter, searchRadius, params)
	for _, part in candidates do
		if part.Transparency < 1 then
			record(part, "Transparency")
			part.Transparency = 1
		end
		for _, child in part:GetChildren() do
			if (child:IsA("Decal") or child:IsA("Texture")) and child.Transparency < 1 then
				record(child, "Transparency")
				child.Transparency = 1
			elseif child:IsA("ParticleEmitter") or child:IsA("Beam") or child:IsA("Trail") or child:IsA("Fire") or child:IsA("Smoke") or child:IsA("Sparkles") then
				if (child :: any).Enabled then
					record(child, "Enabled")
					;(child :: any).Enabled = false
				end
			end
		end
	end

	-- Terrain decoration (grass) can't be spatially queried, so we just toggle
	-- the global flag. Terrain itself (the ground mesh) has no Transparency.
	pcall(function()
		local terrain = Workspace:FindFirstChildOfClass("Terrain")
		if terrain and terrain.Decoration then
			record(terrain, "Decoration")
			terrain.Decoration = false
		end
	end)

	return snap
end

local function restoreGeometry(snap: GeometrySnapshot)
	for _, r in snap.restorations do
		pcall(function() (r.obj :: any)[r.prop] = r.value end)
	end
end

local function spawnBackdrop(model: Model, color: Color3): Part
	local cam = Workspace.CurrentCamera
	local center = model:GetBoundingBox().Position
	local lookFrom = cam.CFrame.Position
	local dir = (center - lookFrom).Unit

	-- Place backdrop beyond the model, perpendicular to view direction.
	local _, radius = boundingSphereRadius(model)
	local backdropDist = radius * 4
	local backdropCenter = center + dir * backdropDist

	local part = Instance.new("Part")
	part.Name = "PixelForgeBackdrop"
	part.Anchored = true
	part.CanCollide = false
	part.CanQuery = false
	part.CanTouch = false
	part.Massless = true
	-- SmoothPlastic (not Neon) so the backdrop doesn't emit light onto the
	-- model. Neon emission was bleeding magenta/green tints into the pet's
	-- edges. The trade-off is the backdrop's rendered color is now affected
	-- by Lighting, but we compensate by SAMPLING the actual rendered color
	-- from a corner pixel of the capture instead of using Part.Color literally.
	part.Material = Enum.Material.SmoothPlastic
	part.Color = color
	-- Make it big enough to fill viewport from this distance.
	-- At FOV=70, half-width at distance d = d * tan(35°). We're at FOV up to 70,
	-- so use a generous multiplier on the bounding radius + distance.
	local size = math.max(radius * 20, backdropDist * 2)
	part.Size = Vector3.new(size, size, 0.2)
	part.CFrame = CFrame.lookAt(backdropCenter, lookFrom, Vector3.yAxis)
	part.Parent = Workspace
	return part
end

-- =====================================================================
-- Capture (sync wrapper)
-- =====================================================================

local function captureScreenshotSync(): string?
	local done = false
	local result: string? = nil
	local ok, err = pcall(function()
		CaptureService:CaptureScreenshot(function(contentId)
			result = contentId
			done = true
		end)
	end)
	if not ok then
		warn("[PixelForge] CaptureService:CaptureScreenshot failed: " .. tostring(err))
		return nil
	end
	local start = os.clock()
	while not done do
		task.wait()
		if os.clock() - start > 10 then
			warn("[PixelForge] CaptureScreenshot timed out after 10s")
			return nil
		end
	end
	return result
end

-- =====================================================================
-- EditableImage helpers
-- =====================================================================

local function loadEditableFromContent(contentId: string): EditableImage?
	local ok, result = pcall(function()
		return AssetService:CreateEditableImageAsync(Content.fromUri(contentId))
	end)
	if not ok then
		warn("[PixelForge] CreateEditableImageAsync failed: " .. tostring(result))
		return nil
	end
	return result
end

-- Crop region (in source pixels) → write into a new EditableImage at target size.
-- Uses bilinear sampling. `pixelsBuf` is RGBA8.
local function resizeAndCrop(
	srcBuf: buffer,
	srcW: number,
	srcH: number,
	cropX: number,
	cropY: number,
	cropW: number,
	cropH: number,
	targetW: number,
	targetH: number
): buffer
	local out = buffer.create(targetW * targetH * 4)
	for y = 0, targetH - 1 do
		local fy = cropY + ((y + 0.5) / targetH) * cropH - 0.5
		local y0 = math.floor(fy)
		local y1 = math.min(y0 + 1, srcH - 1)
		local ty = fy - y0
		y0 = math.max(0, math.min(y0, srcH - 1))
		for x = 0, targetW - 1 do
			local fx = cropX + ((x + 0.5) / targetW) * cropW - 0.5
			local x0 = math.floor(fx)
			local x1 = math.min(x0 + 1, srcW - 1)
			local tx = fx - x0
			x0 = math.max(0, math.min(x0, srcW - 1))

			local i00 = (y0 * srcW + x0) * 4
			local i01 = (y0 * srcW + x1) * 4
			local i10 = (y1 * srcW + x0) * 4
			local i11 = (y1 * srcW + x1) * 4

			for c = 0, 3 do
				local a = buffer.readu8(srcBuf, i00 + c)
				local b = buffer.readu8(srcBuf, i01 + c)
				local d = buffer.readu8(srcBuf, i10 + c)
				local e = buffer.readu8(srcBuf, i11 + c)
				local top = a + (b - a) * tx
				local bot = d + (e - d) * tx
				local v = top + (bot - top) * ty
				buffer.writeu8(out, (y * targetW + x) * 4 + c, math.clamp(math.floor(v + 0.5), 0, 255))
			end
		end
	end
	return out
end

-- Two-pass alpha extraction.
-- For each pixel: D = colorA - colorB (constant vector in RGB).
-- (1 - alpha) = ((P_A - P_B) · D) / (D · D)
-- foreground = (P_A - (1 - alpha) * colorA) / alpha
-- Sample the actual rendered backdrop color from corners of the capture.
-- The crop is always centered so the corners are guaranteed to be pure
-- backdrop, never model. Average four small patches (one per corner) to
-- catch any lighting gradient across the face and to reduce per-pixel noise.
local function sampleBackdropColor(buf: buffer, width: number, height: number): Color3
	local r, g, b, n = 0, 0, 0, 0
	local PATCH = 10
	local MARGIN = 4
	local function sampleRect(x0: number, y0: number)
		local xs, xe = math.max(0, x0), math.min(width - 1, x0 + PATCH - 1)
		local ys, ye = math.max(0, y0), math.min(height - 1, y0 + PATCH - 1)
		for y = ys, ye do
			for x = xs, xe do
				local i = (y * width + x) * 4
				r += buffer.readu8(buf, i + 0)
				g += buffer.readu8(buf, i + 1)
				b += buffer.readu8(buf, i + 2)
				n += 1
			end
		end
	end
	sampleRect(MARGIN, MARGIN)
	sampleRect(width - MARGIN - PATCH, MARGIN)
	sampleRect(MARGIN, height - MARGIN - PATCH)
	sampleRect(width - MARGIN - PATCH, height - MARGIN - PATCH)
	if n == 0 then return Color3.new(1, 0, 1) end
	return Color3.new(r / n / 255, g / n / 255, b / n / 255)
end

local function extractAlpha(
	bufA: buffer,
	bufB: buffer,
	width: number,
	height: number,
	colorA: Color3,
	colorB: Color3
): buffer
	local out = buffer.create(width * height * 4)
	local dR = colorA.R * 255 - colorB.R * 255
	local dG = colorA.G * 255 - colorB.G * 255
	local dB = colorA.B * 255 - colorB.B * 255
	local dDotD = dR * dR + dG * dG + dB * dB
	if dDotD < 1e-3 then
		warn("[PixelForge] Key colors A and B are too similar; falling back to opaque.")
		buffer.copy(out, 0, bufA, 0, width * height * 4)
		for i = 0, width * height - 1 do
			buffer.writeu8(out, i * 4 + 3, 255)
		end
		return out
	end

	for i = 0, width * height - 1 do
		local pA_r = buffer.readu8(bufA, i * 4 + 0)
		local pA_g = buffer.readu8(bufA, i * 4 + 1)
		local pA_b = buffer.readu8(bufA, i * 4 + 2)
		local pB_r = buffer.readu8(bufB, i * 4 + 0)
		local pB_g = buffer.readu8(bufB, i * 4 + 1)
		local pB_b = buffer.readu8(bufB, i * 4 + 2)

		local diffR = pA_r - pB_r
		local diffG = pA_g - pB_g
		local diffB = pA_b - pB_b

		-- (1 - alpha) = (diff · d) / (d · d), clamped to [0, 1].
		local oneMinusA = (diffR * dR + diffG * dG + diffB * dB) / dDotD
		oneMinusA = math.clamp(oneMinusA, 0, 1)
		local alpha = 1 - oneMinusA

		-- Matte tightening: in practice, opaque pixels come out at ~0.85–0.95
		-- because the Neon backdrop emits light onto the model differently
		-- between the two captures, and the math interprets that diff as
		-- partial transparency. Snap near-opaque to fully opaque and
		-- near-transparent to fully transparent; stretch the middle to
		-- preserve genuine anti-aliased edges.
		local LO, HI = 0.05, 0.85
		if alpha < LO then
			alpha = 0
		elseif alpha > HI then
			alpha = 1
		else
			alpha = (alpha - LO) / (HI - LO)
		end
		-- Recompute (1-alpha) for foreground unmix so it stays consistent.
		oneMinusA = 1 - alpha

		local fr, fg, fb
		if alpha < 1e-3 then
			fr, fg, fb = 0, 0, 0
		else
			-- foreground = (P_A - (1-a) * colorA) / alpha
			fr = (pA_r - oneMinusA * colorA.R * 255) / alpha
			fg = (pA_g - oneMinusA * colorA.G * 255) / alpha
			fb = (pA_b - oneMinusA * colorA.B * 255) / alpha
		end

		buffer.writeu8(out, i * 4 + 0, math.clamp(math.floor(fr + 0.5), 0, 255))
		buffer.writeu8(out, i * 4 + 1, math.clamp(math.floor(fg + 0.5), 0, 255))
		buffer.writeu8(out, i * 4 + 2, math.clamp(math.floor(fb + 0.5), 0, 255))
		buffer.writeu8(out, i * 4 + 3, math.clamp(math.floor(alpha * 255 + 0.5), 0, 255))
	end
	return out
end

-- =====================================================================
-- Capture pipeline
-- =====================================================================

local function computeCrop(srcW: number, srcH: number): (number, number, number, number)
	local iconAR = state.iconWidth / state.iconHeight
	local vpAR = srcW / srcH
	local cropW, cropH
	if iconAR > vpAR then
		cropW = srcW
		cropH = srcW / iconAR
	else
		cropH = srcH
		cropW = srcH * iconAR
	end
	local cropX = (srcW - cropW) / 2
	local cropY = (srcH - cropH) / 2
	return cropX, cropY, cropW, cropH
end

local function runCapture()
	local model = getSelectedModel()
	if not model then
		setStatus("Select a Model first.", true)
		return
	end
	captureButton.AutoButtonColor = false
	captureButton.Text = "Capturing..."

	state.keyA = readKeyA()
	state.keyB = readKeyB()
	state.solidBg = readSolid()

	-- Hide overlay during capture
	local hadOverlay = overlayGui.Enabled
	overlayGui.Enabled = false

	-- Hide Studio's selection wireframe by clearing selection during capture.
	local prevSelection = Selection:Get()
	Selection:Set({})

	local snap = neutralizeLighting()
	local backdrop: Part? = nil
	local backdrop2: Part? = nil
	local edit: EditableImage? = nil
	local geomSnap: GeometrySnapshot? = nil

	local ok, err = pcall(function()
		if state.backgroundMode == "Solid" then
			backdrop = spawnBackdrop(model, state.solidBg)
			geomSnap = hideOtherGeometry(model, backdrop)
			task.wait(0.1) -- let render settle
			local contentId = captureScreenshotSync()
			if not contentId then error("CaptureScreenshot returned nil") end
			local srcEdit = loadEditableFromContent(contentId)
			if not srcEdit then error("Failed to load capture into EditableImage") end
			local sz = srcEdit.Size
			local pixels = srcEdit:ReadPixelsBuffer(Vector2.zero, sz)
			srcEdit:Destroy()
			local cropX, cropY, cropW, cropH = computeCrop(sz.X, sz.Y)
			local outBuf = resizeAndCrop(pixels, sz.X, sz.Y, cropX, cropY, cropW, cropH, state.iconWidth, state.iconHeight)
			-- Force alpha=255
			for i = 0, state.iconWidth * state.iconHeight - 1 do
				buffer.writeu8(outBuf, i * 4 + 3, 255)
			end
			edit = AssetService:CreateEditableImage({ Size = Vector2.new(state.iconWidth, state.iconHeight) })
			edit:WritePixelsBuffer(Vector2.zero, Vector2.new(state.iconWidth, state.iconHeight), outBuf)
		else
			-- Transparent: two-pass.
			backdrop = spawnBackdrop(model, state.keyA)
			geomSnap = hideOtherGeometry(model, backdrop)
			task.wait(0.1)
			local idA = captureScreenshotSync()
			if not idA then error("CaptureScreenshot A returned nil") end
			backdrop.Color = state.keyB
			task.wait(0.05)
			local idB = captureScreenshotSync()
			if not idB then error("CaptureScreenshot B returned nil") end

			local editA = loadEditableFromContent(idA)
			local editB = loadEditableFromContent(idB)
			if not editA or not editB then error("Failed to load captures into EditableImages") end
			if editA.Size ~= editB.Size then error("Captured images differ in size") end

			local sz = editA.Size
			local bufA = editA:ReadPixelsBuffer(Vector2.zero, sz)
			local bufB = editB:ReadPixelsBuffer(Vector2.zero, sz)
			editA:Destroy()
			editB:Destroy()

			-- Use the actually-rendered backdrop color (post-lighting) as the
			-- chroma key, not the part's authored Color3.
			local sampledA = sampleBackdropColor(bufA, sz.X, sz.Y)
			local sampledB = sampleBackdropColor(bufB, sz.X, sz.Y)
			local combined = extractAlpha(bufA, bufB, sz.X, sz.Y, sampledA, sampledB)
			local cropX, cropY, cropW, cropH = computeCrop(sz.X, sz.Y)
			local outBuf = resizeAndCrop(combined, sz.X, sz.Y, cropX, cropY, cropW, cropH, state.iconWidth, state.iconHeight)

			edit = AssetService:CreateEditableImage({ Size = Vector2.new(state.iconWidth, state.iconHeight) })
			edit:WritePixelsBuffer(Vector2.zero, Vector2.new(state.iconWidth, state.iconHeight), outBuf)
		end
	end)

	-- Cleanup
	if backdrop then backdrop:Destroy() end
	if backdrop2 then backdrop2:Destroy() end
	if geomSnap then restoreGeometry(geomSnap) end
	restoreLighting(snap)
	overlayGui.Enabled = hadOverlay
	Selection:Set(prevSelection)

	captureButton.AutoButtonColor = true
	captureButton.Text = "Capture"

	if not ok then
		setStatus("Capture failed: " .. tostring(err), true)
		return
	end
	if not edit then
		setStatus("Capture failed: no EditableImage produced", true)
		return
	end

	-- Cleanup previous
	if state.lastEditableImage then
		pcall(function() state.lastEditableImage:Destroy() end)
	end
	state.lastEditableImage = edit
	previewImage.ImageContent = Content.fromObject(edit)

	uploadButton.AutoButtonColor = true
	uploadButton.TextTransparency = 0
	setStatus(string.format("Captured %d×%d. Preview ready.", state.iconWidth, state.iconHeight))
end

captureButton.MouseButton1Click:Connect(function()
	task.spawn(runCapture)
end)

-- =====================================================================
-- Upload to Roblox
-- =====================================================================

uploadButton.MouseButton1Click:Connect(function()
	if not state.lastEditableImage then
		setStatus("Nothing to upload. Capture first.", true)
		return
	end
	uploadButton.AutoButtonColor = false
	uploadButton.Text = "Uploading..."
	setStatus("Uploading to Roblox...")

	task.spawn(function()
		local model = getSelectedModel()
		local assetName = if model then "Icon_" .. model.Name else "Icon"
		local description = "Generated by PixelForge - Icon Tool"
		local img = state.lastEditableImage :: any

		-- API signature: (asset, Enum.AssetType, propertiesDict).
		-- Roblox accepts only specific Instance classes per AssetType. For
		-- Image, Decal was rejected ("cannot be used to create image asset").
		-- Try the other plausible image-bearing classes in order until one
		-- works. Each attempt uses a fresh wrapper to avoid stale references.
		local function attemptWith(makeWrapper, label)
			local wrapper = makeWrapper()
			local ok, result = pcall(function()
				return AssetService:CreateAssetAsync(wrapper, Enum.AssetType.Image, {
					Name = assetName,
					Description = description,
				})
			end)
			wrapper:Destroy()
			return ok, result, label
		end

		local attempts = {
			{ label = "EditableImage", make = function() return img end },
			{ label = "ImageLabel", make = function()
				local w = Instance.new("ImageLabel")
				w.ImageContent = Content.fromObject(img)
				return w
			end },
			{ label = "ImageButton", make = function()
				local w = Instance.new("ImageButton")
				w.ImageContent = Content.fromObject(img)
				return w
			end },
			{ label = "Texture", make = function()
				local w = Instance.new("Texture")
				w.TextureContent = Content.fromObject(img)
				return w
			end },
		}

		-- Try to extract a usable asset id from arbitrary return shapes.
		local function findAssetId(value): string?
			if value == nil then return nil end
			local t = typeof(value)
			if t == "number" or t == "string" then
				local s = tostring(value)
				if s ~= "" and s ~= "0" then return s end
				return nil
			end
			if t == "Instance" or t == "table" then
				for _, key in { "AssetId", "Id", "assetId", "id", "ContentId", "ContentID" } do
					local ok, v = pcall(function() return (value :: any)[key] end)
					if ok then
						local id = findAssetId(v)
						if id then return id end
					end
				end
			end
			return nil
		end

		local ok, lastLabel, returns, assetId
		local errors = {}
		for _, a in attempts do
			local wrapper = a.make()
			local r = table.pack(pcall(function()
				return AssetService:CreateAssetAsync(wrapper, Enum.AssetType.Image, {
					Name = assetName,
					Description = description,
				})
			end))
			if wrapper ~= img and wrapper.Destroy then wrapper:Destroy() end
			ok = r[1]
			lastLabel = a.label
			if ok then
				returns = { table.unpack(r, 2, r.n) }
				for _, ret in returns do
					assetId = findAssetId(ret)
					if assetId then break end
				end
				break
			end
			table.insert(errors, ("%s: %s"):format(a.label, tostring(r[2])))
		end
		local result = if ok then (assetId or "(no id found in return)") else table.concat(errors, " | ")

		uploadButton.AutoButtonColor = true
		uploadButton.Text = "Upload to Roblox"
		if not ok then
			setStatus("Upload failed: " .. tostring(result), true)
			return
		end
		-- Always print raw return values to Output so we can learn the
		-- exact shape and refine extraction next iteration.
		print("[PixelForge] CreateAssetAsync via " .. tostring(lastLabel) .. " returned:")
		if returns then
			for i, ret in returns do
				print(("  [%d] type=%s value=%s"):format(i, typeof(ret), tostring(ret)))
				if typeof(ret) == "Instance" then
					for _, key in { "AssetId", "Id", "ContentId", "Name" } do
						local okp, v = pcall(function() return (ret :: any)[key] end)
						if okp and v ~= nil then
							print(("      .%s = %s"):format(key, tostring(v)))
						end
					end
				end
			end
		end
		if assetId then
			setResult(assetId)
			setStatus(("Uploaded via %s (moderation may take a few minutes)."):format(lastLabel or "?"))
			tryClipboard(assetId) -- best-effort; fallback is the buttons
		else
			setResult(nil)
			setStatus(("Uploaded via %s but no ID found in return. Full return printed in Output."):format(lastLabel or "?"), true)
		end
	end)
end)

-- =====================================================================
-- Cleanup
-- =====================================================================

plugin.Unloading:Connect(function()
	saveSettings()
	if overlayConn then overlayConn:Disconnect() end
	if overlayGui then overlayGui:Destroy() end
	if state.lastEditableImage then
		pcall(function() state.lastEditableImage:Destroy() end)
	end
end)

-- =====================================================================
-- First-run welcome dialog
-- =====================================================================

local WELCOME_SETTING = SETTING_PREFIX .. "WelcomeShown"

local function showWelcomeDialog()
	local info = DockWidgetPluginGuiInfo.new(
		Enum.InitialDockState.Float,
		true, true,
		500, 380, 420, 320
	)
	local w = plugin:CreateDockWidgetPluginGui("PixelForgeWelcome", info)
	w.Title = "Welcome to PixelForge"
	w.Name = "PixelForgeWelcome"

	local bg = Instance.new("Frame")
	bg.BackgroundColor3 = Color3.fromRGB(28, 30, 36)
	bg.BorderSizePixel = 0
	bg.Size = UDim2.fromScale(1, 1)
	bg.Parent = w

	local pad = Instance.new("UIPadding")
	pad.PaddingTop = UDim.new(0, 20)
	pad.PaddingBottom = UDim.new(0, 20)
	pad.PaddingLeft = UDim.new(0, 20)
	pad.PaddingRight = UDim.new(0, 20)
	pad.Parent = bg

	local list = Instance.new("UIListLayout")
	list.Padding = UDim.new(0, 12)
	list.SortOrder = Enum.SortOrder.LayoutOrder
	list.HorizontalAlignment = Enum.HorizontalAlignment.Center
	list.Parent = bg

	local title = Instance.new("TextLabel")
	title.BackgroundTransparency = 1
	title.Font = Enum.Font.GothamBold
	title.TextSize = 20
	title.TextColor3 = Color3.fromRGB(240, 240, 240)
	title.TextXAlignment = Enum.TextXAlignment.Center
	title.TextWrapped = true
	title.Text = "Thank you for purchasing PixelForge!"
	title.Size = UDim2.new(1, 0, 0, 26)
	title.LayoutOrder = 1
	title.Parent = bg

	local subtitle = Instance.new("TextLabel")
	subtitle.BackgroundTransparency = 1
	subtitle.Font = Enum.Font.Gotham
	subtitle.TextSize = 13
	subtitle.TextColor3 = Color3.fromRGB(180, 180, 200)
	subtitle.TextXAlignment = Enum.TextXAlignment.Center
	subtitle.TextWrapped = true
	subtitle.Text = "We hope you enjoy creating icons with it."
	subtitle.Size = UDim2.new(1, 0, 0, 20)
	subtitle.LayoutOrder = 2
	subtitle.Parent = bg

	local card = Instance.new("Frame")
	card.BackgroundColor3 = Color3.fromRGB(38, 40, 48)
	card.BorderSizePixel = 0
	card.Size = UDim2.new(1, 0, 0, 0)
	card.AutomaticSize = Enum.AutomaticSize.Y
	card.LayoutOrder = 3
	corner(card, 6)
	stroke(card, Color3.fromRGB(180, 140, 60), 1)
	card.Parent = bg

	local cardPad = Instance.new("UIPadding")
	cardPad.PaddingTop = UDim.new(0, 12)
	cardPad.PaddingBottom = UDim.new(0, 12)
	cardPad.PaddingLeft = UDim.new(0, 14)
	cardPad.PaddingRight = UDim.new(0, 14)
	cardPad.Parent = card

	local cardList = Instance.new("UIListLayout")
	cardList.Padding = UDim.new(0, 6)
	cardList.SortOrder = Enum.SortOrder.LayoutOrder
	cardList.Parent = card

	local heading = Instance.new("TextLabel")
	heading.BackgroundTransparency = 1
	heading.Font = Enum.Font.GothamBold
	heading.TextSize = 13
	heading.TextColor3 = Color3.fromRGB(220, 180, 100)
	heading.TextXAlignment = Enum.TextXAlignment.Left
	heading.TextWrapped = true
	heading.Text = "Important — enable this Studio Beta:"
	heading.Size = UDim2.new(1, 0, 0, 18)
	heading.Parent = card

	local body = Instance.new("TextLabel")
	body.BackgroundTransparency = 1
	body.Font = Enum.Font.Gotham
	body.TextSize = 13
	body.TextColor3 = Color3.fromRGB(220, 220, 230)
	body.TextXAlignment = Enum.TextXAlignment.Left
	body.TextYAlignment = Enum.TextYAlignment.Top
	body.TextWrapped = true
	body.Text = "Open  File → Beta Features  and enable\n\"Allow CreateAssetAsync to be used in Studio\", then restart Studio.\n\nWithout this beta enabled, the Upload to Roblox button will not work."
	body.Size = UDim2.new(1, 0, 0, 0)
	body.AutomaticSize = Enum.AutomaticSize.Y
	body.Parent = card

	local btn = makeButton("Got it", bg)
	btn.LayoutOrder = 4
	btn.Size = UDim2.new(0, 140, 0, 36)
	btn.BackgroundColor3 = Color3.fromRGB(80, 140, 90)
	btn.MouseButton1Click:Connect(function()
		w:Destroy()
	end)
end

do
	local ok, shown = pcall(function() return plugin:GetSetting(WELCOME_SETTING) end)
	if not ok or not shown then
		pcall(function() plugin:SetSetting(WELCOME_SETTING, true) end)
		task.delay(0.5, function()
			pcall(showWelcomeDialog)
		end)
	end
end

setStatus("Ready. Select a model and click 'Center camera on selection'.")
