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
--   5. Click "Capture": runs a two-pass chroma capture for transparent mode,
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
local RunService = game:GetService("RunService")

-- Sibling ModuleScripts (Rojo maps `src/` as the root, so the .luau files in
-- that folder become children of this Script). Keeping them as standalone
-- modules so this entry-point file stays focused on orchestration.
local UIModule = require(script:WaitForChild("UI"))
local Colors = require(script:WaitForChild("Colors"))
local CaptureMath = require(script:WaitForChild("CaptureMath"))
local Presets = require(script:WaitForChild("Presets"))

-- =====================================================================
-- Config
-- =====================================================================

local DEFAULT_ICON_SIZE = 256
local DEFAULT_FOV = 50      -- middle ground: a bit wide-ish, slight near-ortho feel
local FOV_MIN = 5            -- near-orthographic at very low FOV
local FOV_MAX = 90
-- < 1.0 = camera tighter than the bounding sphere fit (model fills the frame
-- more aggressively; corners of the bounding sphere may clip but most models
-- don't actually fill their bounding sphere so this looks fine for icons).
local FRAMING_MARGIN = 0.9
local CENTER_TWEEN_TIME = 0.45

-- Orbit sliders: angles in degrees around the model bounding-sphere center.
-- Distance is a multiplier of the auto-fit distance (1.0 = nicely framed).
local DEFAULT_ORBIT_YAW = 0
local DEFAULT_ORBIT_PITCH = -15
local DEFAULT_ORBIT_DISTANCE = 1.0
local DEFAULT_PAN_X = 0
local DEFAULT_PAN_Y = 0
local ORBIT_YAW_MIN, ORBIT_YAW_MAX = -180, 180
local ORBIT_PITCH_MIN, ORBIT_PITCH_MAX = -89, 89
local ORBIT_DISTANCE_MIN, ORBIT_DISTANCE_MAX = 0.3, 4.0
-- Pan range is a multiplier of the model's bounding-sphere radius, so it
-- scales sensibly across small/large models. ±2 lets the model travel ~two
-- radii off-center on screen.
local PAN_MIN, PAN_MAX = -2.0, 2.0

-- Target on-screen movement per ± click for FOV-dependent sliders (yaw/pitch).
-- 0.04 ≈ 4% of viewport: precise but visible.
local STEP_SCREEN_FRACTION = 0.04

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
	orbitYaw = DEFAULT_ORBIT_YAW,
	orbitPitch = DEFAULT_ORBIT_PITCH,
	orbitDistance = DEFAULT_ORBIT_DISTANCE,
	panX = DEFAULT_PAN_X,
	panY = DEFAULT_PAN_Y,
	-- "Model" / "PrimaryPart" / "Custom". Custom uses centerCustomPart (in
	-- memory only; Instance refs can't survive across sessions).
	centerMode = "Model",
	centerCustomPart = nil :: BasePart?,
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
	state.orbitYaw = get("orbitYaw", DEFAULT_ORBIT_YAW)
	state.orbitPitch = get("orbitPitch", DEFAULT_ORBIT_PITCH)
	state.orbitDistance = get("orbitDistance", DEFAULT_ORBIT_DISTANCE)
	state.panX = get("panX", DEFAULT_PAN_X)
	state.panY = get("panY", DEFAULT_PAN_Y)
	local mode = get("centerMode", "Model")
	-- Coming back as "Custom" is fine; with no part picked yet we just fall
	-- back to Model framing inside getFramingTarget.
	if mode == "Model" or mode == "PrimaryPart" or mode == "Custom" then
		state.centerMode = mode
	end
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
	set("orbitYaw", state.orbitYaw)
	set("orbitPitch", state.orbitPitch)
	set("orbitDistance", state.orbitDistance)
	set("panX", state.panX)
	set("panY", state.panY)
	set("centerMode", state.centerMode)
	set("aspectRatio", state.aspectRatio)
	set("backgroundMode", state.backgroundMode)
	set("keyA", fromColor3(state.keyA))
	set("keyB", fromColor3(state.keyB))
	set("solidBg", fromColor3(state.solidBg))
end

loadSettings()

-- Presets are stored as a single JSON-encoded list under one settings key.
-- Each entry is a `Presets.Preset` (name + serialized values).
local SETTING_PRESETS = "presets"
local presets: { Presets.Preset } = {}

local function loadPresets()
	local ok, raw = pcall(function() return plugin:GetSetting(SETTING_PREFIX .. SETTING_PRESETS) end)
	if not ok or type(raw) ~= "table" then return end
	for _, p in raw do
		local clean = Presets.sanitize(p)
		if clean then table.insert(presets, clean) end
	end
end

local function savePresets()
	pcall(function() plugin:SetSetting(SETTING_PREFIX .. SETTING_PRESETS, presets) end)
end

loadPresets()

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
-- Initial floating size sized to fit either tab without scrolling. Min keeps
-- some flexibility so the widget can dock comfortably.
local widgetInfo = DockWidgetPluginGuiInfo.new(
	Enum.InitialDockState.Left,
	false,
	true,
	340,
	1120,
	300,
	520
)

local widget = plugin:CreateDockWidgetPluginGui("PixelForgeMain", widgetInfo)
widget.Title = "PixelForge - Icon Tool"
widget.Name = "PixelForge"

-- =====================================================================
-- Studio state snapshot
--
-- The plugin is meant to be temporary: anything it touches in Studio while
-- it's open must be reversible when the user closes the widget, the plugin
-- is unloaded, or Studio is closing. We never modify saved place data;
-- only live runtime state (camera + a handful of dev-only Studio settings).
-- =====================================================================

type CameraSnapshot = { cframe: CFrame, fov: number, cameraType: Enum.CameraType, archivable: boolean, instance: Camera }
type StudioSnapshot = { camera: CameraSnapshot?, showDevGui: boolean? }

local studioSnapshot: StudioSnapshot? = nil

local function takeStudioSnapshot()
	if studioSnapshot then return end
	local snap: StudioSnapshot = {}
	local cam = Workspace.CurrentCamera
	if cam then
		snap.camera = {
			cframe = cam.CFrame,
			fov = cam.FieldOfView,
			cameraType = cam.CameraType,
			archivable = cam.Archivable,
			instance = cam,
		}
		-- Mark the Camera non-archivable while the plugin owns it. Studio
		-- excludes Archivable=false instances from the saved place file, so if
		-- plugin.Unloading fails to fire on Studio close (it's unreliable when
		-- the close happens before the autosave), our camera tweaks don't
		-- accidentally end up persisted. Studio recreates a default Camera on
		-- next load if none is found in the file.
		pcall(function() cam.Archivable = false end)
	end
	pcall(function()
		snap.showDevGui = game:GetService("StarterGui").ShowDevelopmentGui
	end)
	studioSnapshot = snap
end

local function restoreStudioSnapshot()
	local snap = studioSnapshot
	if not snap then return end
	-- Clear first so a partial failure doesn't loop.
	studioSnapshot = nil

	local cam = Workspace.CurrentCamera
	if cam and snap.camera then
		-- Wrap each property in pcall so a single failure (e.g. Camera was
		-- replaced) doesn't block restoring the rest.
		pcall(function()
			-- Setting CFrame on a non-Scriptable camera in edit mode is
			-- sometimes ignored; flip to Scriptable, write, then restore type.
			cam.CameraType = Enum.CameraType.Scriptable
			cam.CFrame = snap.camera.cframe
			cam.FieldOfView = snap.camera.fov
			cam.CameraType = snap.camera.cameraType
		end)
	end
	-- Restore Archivable on the original camera instance (might no longer be
	-- CurrentCamera if it was swapped during the session).
	if snap.camera and snap.camera.instance then
		pcall(function() snap.camera.instance.Archivable = snap.camera.archivable end)
	end
	if snap.showDevGui ~= nil then
		pcall(function()
			game:GetService("StarterGui").ShowDevelopmentGui = snap.showDevGui
		end)
	end
end

toggleButton.Click:Connect(function()
	widget.Enabled = not widget.Enabled
end)
widget:GetPropertyChangedSignal("Enabled"):Connect(function()
	toggleButton:SetActive(widget.Enabled)
	if widget.Enabled then
		takeStudioSnapshot()
	else
		restoreStudioSnapshot()
	end
end)

-- =====================================================================
-- UI primitives (provided by the UI module; bound to `widget` so makeSlider
-- can read the mouse position via PluginGui:GetRelativeMousePosition()).
-- =====================================================================

local UI = UIModule.bind(widget)
local corner = UI.corner
local stroke = UI.stroke
local makeLabel = UI.makeLabel
local makeButton = UI.makeButton
local makeTextBox = UI.makeTextBox
local makeSection = UI.makeSection
local makeSlider = UI.makeSlider
local makeCycle = UI.makeCycle

-- =====================================================================
-- Build widget UI
-- =====================================================================

local root = Instance.new("Frame")
root.BackgroundColor3 = Color3.fromRGB(28, 30, 36)
root.BorderSizePixel = 0
root.Size = UDim2.fromScale(1, 1)
root.Parent = widget

-- Layout: tab bar (top) + tab content (fills) + status bar (bottom, persistent).
local TAB_BAR_H = 34
local STATUS_BAR_H = 44

local tabBar = Instance.new("Frame")
tabBar.BackgroundColor3 = Color3.fromRGB(22, 24, 30)
tabBar.BorderSizePixel = 0
tabBar.Size = UDim2.new(1, 0, 0, TAB_BAR_H)
tabBar.Parent = root

local tabBarList = Instance.new("UIListLayout")
tabBarList.FillDirection = Enum.FillDirection.Horizontal
tabBarList.SortOrder = Enum.SortOrder.LayoutOrder
tabBarList.Parent = tabBar

local TAB_INACTIVE = Color3.fromRGB(34, 36, 44)
local TAB_ACTIVE = Color3.fromRGB(58, 88, 130)

local function makeTabPage(): ScrollingFrame
	local s = Instance.new("ScrollingFrame")
	s.BackgroundTransparency = 1
	s.Position = UDim2.new(0, 0, 0, TAB_BAR_H)
	s.Size = UDim2.new(1, 0, 1, -TAB_BAR_H - STATUS_BAR_H)
	s.CanvasSize = UDim2.new()
	s.AutomaticCanvasSize = Enum.AutomaticSize.Y
	s.ScrollBarThickness = 6
	s.ScrollBarImageColor3 = Color3.fromRGB(80, 80, 90)
	s.BorderSizePixel = 0
	s.Parent = root
	local p = Instance.new("UIPadding")
	p.PaddingTop = UDim.new(0, 12)
	p.PaddingBottom = UDim.new(0, 12)
	p.PaddingLeft = UDim.new(0, 12)
	p.PaddingRight = UDim.new(0, 12)
	p.Parent = s
	local l = Instance.new("UIListLayout")
	l.Padding = UDim.new(0, 10)
	l.SortOrder = Enum.SortOrder.LayoutOrder
	l.Parent = s
	return s
end

local tabSetup = makeTabPage()
local tabCapture = makeTabPage()
tabCapture.Visible = false

local function makeTabButton(text: string, order: number): TextButton
	local b = Instance.new("TextButton")
	b.AutoButtonColor = false
	b.Text = text
	b.Font = Enum.Font.GothamMedium
	b.TextSize = 13
	b.TextColor3 = Color3.fromRGB(230, 230, 240)
	b.BackgroundColor3 = TAB_INACTIVE
	b.BorderSizePixel = 0
	b.Size = UDim2.new(0.5, 0, 1, 0)
	b.LayoutOrder = order
	b.Parent = tabBar
	return b
end

local setupTabBtn = makeTabButton("Setup", 1)
local captureTabBtn = makeTabButton("Capture", 2)
setupTabBtn.BackgroundColor3 = TAB_ACTIVE

local function setActiveTab(which: string)
	tabSetup.Visible = (which == "Setup")
	tabCapture.Visible = (which == "Capture")
	setupTabBtn.BackgroundColor3 = if which == "Setup" then TAB_ACTIVE else TAB_INACTIVE
	captureTabBtn.BackgroundColor3 = if which == "Capture" then TAB_ACTIVE else TAB_INACTIVE
end
setupTabBtn.MouseButton1Click:Connect(function() setActiveTab("Setup") end)
captureTabBtn.MouseButton1Click:Connect(function() setActiveTab("Capture") end)

-- Persistent status bar pinned to the bottom of the dock, visible on both tabs.
local statusBar = Instance.new("Frame")
statusBar.AnchorPoint = Vector2.new(0, 1)
statusBar.Position = UDim2.new(0, 0, 1, 0)
statusBar.Size = UDim2.new(1, 0, 0, STATUS_BAR_H)
statusBar.BackgroundColor3 = Color3.fromRGB(22, 24, 30)
statusBar.BorderSizePixel = 0
statusBar.Parent = root
local statusPad = Instance.new("UIPadding")
statusPad.PaddingTop = UDim.new(0, 6)
statusPad.PaddingBottom = UDim.new(0, 6)
statusPad.PaddingLeft = UDim.new(0, 12)
statusPad.PaddingRight = UDim.new(0, 12)
statusPad.Parent = statusBar

-- Presets section (populated later, once all dependencies exist).
local presetsSection = makeSection("Presets", tabSetup, 1)

-- Selection section
local selSection = makeSection("Selection", tabSetup, 2)
local selectionLabel = makeLabel("(nothing selected)", selSection)
selectionLabel.TextColor3 = Color3.fromRGB(180, 180, 190)

-- Size section
local sizeSection = makeSection("Icon size", tabSetup, 3)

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

-- Camera section: FOV plus orbit (yaw/pitch/distance) around the model.
-- Forward declarations so frameCameraOnSelection (later) can sync visuals.
local fovSlider, yawSlider, pitchSlider, distanceSlider, panXSlider, panYSlider
local applyOrbit: () -> ()

-- Angular step (deg) that produces ~STEP_SCREEN_FRACTION of viewport movement
-- at the current FOV. Narrow FOV → smaller step (so a ±click doesn't sweep
-- the model across the screen); wide FOV → larger step.
local function fovStepDegrees(): number
	return math.deg(STEP_SCREEN_FRACTION * 2 * math.tan(math.rad(state.fov) / 2))
end
local cameraSection = makeSection("Camera", tabSetup, 4)

-- Framing target: what point in the world the camera centers on.
local customRow
local customLabel
local function updateCustomLabel()
	local p = state.centerCustomPart
	if customLabel then
		customLabel.Text = if p and p.Parent then "Custom part: " .. p.Name else "Custom part: (none, pick one)"
	end
end

local targetCycle = makeCycle(cameraSection, {
	label = "Target",
	options = { "Model", "PrimaryPart", "Custom" },
	default = state.centerMode,
	onChange = function(v)
		state.centerMode = v
		if customRow then customRow.Visible = (v == "Custom") end
		if applyOrbit then applyOrbit() end
	end,
})

customRow = Instance.new("Frame")
customRow.BackgroundTransparency = 1
customRow.Size = UDim2.new(1, 0, 0, 26)
customRow.Visible = (state.centerMode == "Custom")
customRow.Parent = cameraSection

customLabel = Instance.new("TextLabel")
customLabel.BackgroundTransparency = 1
customLabel.Font = Enum.Font.Gotham
customLabel.TextSize = 12
customLabel.TextColor3 = Color3.fromRGB(180, 180, 195)
customLabel.TextXAlignment = Enum.TextXAlignment.Left
customLabel.TextTruncate = Enum.TextTruncate.AtEnd
customLabel.Size = UDim2.new(1, -110, 1, 0)
customLabel.Position = UDim2.new(0, 0, 0, 0)
customLabel.Parent = customRow
updateCustomLabel()

local pickBtn = makeButton("Pick selected", customRow)
pickBtn.Size = UDim2.new(0, 106, 1, 0)
pickBtn.Position = UDim2.new(1, -106, 0, 0)
pickBtn.TextSize = 12
pickBtn.BackgroundColor3 = Color3.fromRGB(70, 100, 130)
pickBtn.MouseButton1Click:Connect(function()
	for _, inst in Selection:Get() do
		if inst:IsA("BasePart") then
			state.centerCustomPart = inst
			updateCustomLabel()
			if applyOrbit then applyOrbit() end
			return
		end
	end
	customLabel.Text = "Custom part: select a BasePart in Explorer first"
end)

fovSlider = makeSlider(cameraSection, {
	label = "Field of view",
	min = FOV_MIN,
	max = FOV_MAX,
	default = state.fov,
	suffix = "°",
	step = 1,
	onChange = function(v)
		state.fov = v
		local cam = Workspace.CurrentCamera
		if cam then cam.FieldOfView = v end
		-- If we already drive the camera, distance is FOV-dependent, so reapply.
		if cam and cam.CameraType == Enum.CameraType.Scriptable then
			if applyOrbit then applyOrbit() end
		end
	end,
})
yawSlider = makeSlider(cameraSection, {
	label = "Yaw",
	min = ORBIT_YAW_MIN,
	max = ORBIT_YAW_MAX,
	default = state.orbitYaw,
	format = function(v) return string.format("%.1f°", v) end,
	step = fovStepDegrees,
	onChange = function(v)
		state.orbitYaw = v
		if applyOrbit then applyOrbit() end
	end,
})
pitchSlider = makeSlider(cameraSection, {
	label = "Pitch",
	min = ORBIT_PITCH_MIN,
	max = ORBIT_PITCH_MAX,
	default = state.orbitPitch,
	format = function(v) return string.format("%.1f°", v) end,
	step = fovStepDegrees,
	onChange = function(v)
		state.orbitPitch = v
		if applyOrbit then applyOrbit() end
	end,
})
distanceSlider = makeSlider(cameraSection, {
	label = "Distance",
	min = ORBIT_DISTANCE_MIN,
	max = ORBIT_DISTANCE_MAX,
	default = state.orbitDistance,
	format = function(v) return string.format("%.2fx", v) end,
	step = 0.05,
	onChange = function(v)
		state.orbitDistance = v
		if applyOrbit then applyOrbit() end
	end,
})
panXSlider = makeSlider(cameraSection, {
	label = "Pan X (←→)",
	min = PAN_MIN,
	max = PAN_MAX,
	default = state.panX,
	format = function(v) return string.format("%+.2f", v) end,
	step = 0.05,
	onChange = function(v)
		state.panX = v
		if applyOrbit then applyOrbit() end
	end,
})
panYSlider = makeSlider(cameraSection, {
	label = "Pan Y (↑↓)",
	min = PAN_MIN,
	max = PAN_MAX,
	default = state.panY,
	format = function(v) return string.format("%+.2f", v) end,
	step = 0.05,
	onChange = function(v)
		state.panY = v
		if applyOrbit then applyOrbit() end
	end,
})

local centerButton = makeButton("Center camera on selection", cameraSection)
centerButton.Size = UDim2.new(1, 0, 0, 32)
centerButton.BackgroundColor3 = Color3.fromRGB(70, 100, 130)

local fovHint = Instance.new("TextLabel")
fovHint.BackgroundTransparency = 1
fovHint.TextColor3 = Color3.fromRGB(120, 122, 135)
fovHint.Font = Enum.Font.Gotham
fovHint.TextSize = 11
fovHint.TextXAlignment = Enum.TextXAlignment.Left
fovHint.TextWrapped = true
fovHint.Text = "Yaw/Pitch orbit the model. Distance scales auto-fit (FOV-aware). Pan slides view without rotating. Studio camera is restored when you close the plugin."
fovHint.Size = UDim2.new(1, 0, 0, 44)
fovHint.Parent = cameraSection

-- Background mode section
local bgSection = makeSection("Background", tabCapture, 1)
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
-- key-friendly colors (high-saturation, far apart in RGB space). The
-- parser/formatter/palette live in the Colors module.
local COLOR_PRESETS = Colors.PRESETS
local parseHex = Colors.parseHex
local colorToHex = Colors.toHex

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

	local function setCurrent(c: Color3, silent: boolean?)
		current = c
		swatch.BackgroundColor3 = c
		hexBox.Text = colorToHex(c)
		if not silent and onChange then onChange(c) end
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
	return read, setCurrent
end

local readKeyA, setKeyA = colorRow(bgSection, "Key A", state.keyA, function(c) state.keyA = c end)
local readKeyB, setKeyB = colorRow(bgSection, "Key B", state.keyB, function(c) state.keyB = c end)
local readSolid, setSolid = colorRow(bgSection, "Solid", state.solidBg, function(c) state.solidBg = c end)

local keyBLabel = bgSection:FindFirstChildOfClass("Frame") -- placeholder; we'll find labels by walking
-- We don't need to hide Key B in solid mode (it's harmless), just visually subtle.

-- Capture button lives on the Capture tab, just above the preview.
local captureButton = makeButton("Capture", tabCapture)
captureButton.LayoutOrder = 2
captureButton.Size = UDim2.new(1, 0, 0, 44)
captureButton.TextSize = 16
captureButton.BackgroundColor3 = Color3.fromRGB(80, 140, 90)

-- Preview area
local previewSection = makeSection("Preview", tabCapture, 3)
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

local uploadButton = makeButton("Upload to Roblox", tabCapture)
uploadButton.LayoutOrder = 4
uploadButton.BackgroundColor3 = Color3.fromRGB(140, 100, 60)
uploadButton.AutoButtonColor = false
uploadButton.TextTransparency = 0.5

-- Result section (shown after a successful upload)
local resultSection = makeSection("Last upload", tabCapture, 5)
resultSection.Visible = false

-- Helper text above the box
local idHint = Instance.new("TextLabel")
idHint.BackgroundTransparency = 1
idHint.TextColor3 = Color3.fromRGB(150, 152, 165)
idHint.Font = Enum.Font.Gotham
idHint.TextSize = 11
idHint.TextXAlignment = Enum.TextXAlignment.Left
idHint.Text = "Click a button below: text will be selected, then Ctrl+C."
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
	flashButton(copyIdButton, copyIdOriginal, if copied then "Copied ✓" else "Selected, press Ctrl+C")
end)
copyUriButton.MouseButton1Click:Connect(function()
	if currentAssetId == "" then return end
	local uri = "rbxassetid://" .. currentAssetId
	idBox.Text = uri
	selectAll()
	local copied = tryClipboard(uri)
	flashButton(copyUriButton, copyUriOriginal, if copied then "Copied ✓" else "Selected, press Ctrl+C")
end)

-- Status text lives in the persistent status bar at the bottom of the dock.
local status = Instance.new("TextLabel")
status.BackgroundTransparency = 1
status.TextColor3 = Color3.fromRGB(180, 180, 200)
status.Font = Enum.Font.Gotham
status.TextSize = 12
status.TextWrapped = true
status.TextXAlignment = Enum.TextXAlignment.Left
status.TextYAlignment = Enum.TextYAlignment.Center
status.Size = UDim2.new(1, 0, 1, 0)
status.Text = "Ready."
status.Parent = statusBar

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
-- IgnoreGuiInset must be false so the overlay's coordinate origin matches
-- Camera.ViewportSize (below the topbar). Otherwise the crop rectangle and
-- dim regions get shifted up by the topbar inset.
overlayGui.IgnoreGuiInset = false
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
		overlayConn = RunService.RenderStepped:Connect(updateOverlay)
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

-- Full-model bounding sphere; used by backdrop sizing and geometry hiding
-- which always need to cover the entire visible model.
local function modelBoundingSphere(model: Model): (Vector3, number)
	local cf, size = model:GetBoundingBox()
	local r = math.sqrt(size.X * size.X + size.Y * size.Y + size.Z * size.Z) / 2
	return cf.Position, r
end

-- The framing target depends on state.centerMode. PrimaryPart / Custom both
-- collapse to "Model" when their referenced part is unavailable, so the
-- camera always has something sensible to look at.
local function partBoundingSphere(p: BasePart): (Vector3, number)
	local s = p.Size
	return p.Position, math.sqrt(s.X * s.X + s.Y * s.Y + s.Z * s.Z) / 2
end

local function getFramingTarget(model: Model): (Vector3, number)
	if state.centerMode == "PrimaryPart" and model.PrimaryPart then
		return partBoundingSphere(model.PrimaryPart)
	elseif state.centerMode == "Custom" then
		local p = state.centerCustomPart
		if p and p.Parent then
			return partBoundingSphere(p)
		end
	end
	return modelBoundingSphere(model)
end

local activeCameraTween: Tween? = nil

local function orbitTargetCFrame(model: Model): (CFrame, number, Vector3, number)
	local center, radius = getFramingTarget(model)
	local fovRad = math.rad(state.fov)
	local autoDist = (radius * FRAMING_MARGIN) / math.tan(fovRad / 2)
	local dist = autoDist * state.orbitDistance
	local yaw = math.rad(state.orbitYaw)
	local pitch = math.rad(state.orbitPitch)
	local cy, sy = math.cos(yaw), math.sin(yaw)
	local cp, sp = math.cos(pitch), math.sin(pitch)
	-- Offset from target: yaw rotates around +Y, pitch tilts up/down.
	-- At yaw=0/pitch=0 the camera sits on +Z, looking toward -Z (toward model).
	local offset = Vector3.new(cp * sy, sp, cp * cy) * dist
	local basePos = center + offset
	local baseCF = CFrame.lookAt(basePos, center, Vector3.yAxis)
	-- Pan slides both camera + target along the view's right/up axes by the
	-- same vector, so rotation is preserved.
	local shift = baseCF.RightVector * (state.panX * radius) + baseCF.UpVector * (state.panY * radius)
	return CFrame.lookAt(basePos + shift, center + shift, Vector3.yAxis), dist, center, radius
end

-- Snap-apply orbit driven by the sliders. Used while dragging the orbit
-- controls. Puts the camera into Scriptable so Studio doesn't fight us.
applyOrbit = function()
	local m = getSelectedModel()
	if not m then return end
	local cam = Workspace.CurrentCamera
	if not cam then return end
	local target = orbitTargetCFrame(m)
	if cam.CameraType ~= Enum.CameraType.Scriptable then
		cam.CameraType = Enum.CameraType.Scriptable
	end
	cam.CFrame = target
	cam.FieldOfView = state.fov
end

-- Tweened variant for state changes the user expects to feel deliberate (e.g.
-- applying a preset). Snapping there is jarring when the framing flips far.
local function applyOrbitTweened()
	local m = getSelectedModel()
	if not m then return false end
	local cam = Workspace.CurrentCamera
	if not cam then return false end
	local target = orbitTargetCFrame(m)
	cam.CameraType = Enum.CameraType.Scriptable
	local tweenInfo = TweenInfo.new(CENTER_TWEEN_TIME, Enum.EasingStyle.Quart, Enum.EasingDirection.Out)
	local tween = TweenService:Create(cam, tweenInfo, { FieldOfView = state.fov, CFrame = target })
	activeCameraTween = tween
	tween.Completed:Connect(function()
		if activeCameraTween == tween then activeCameraTween = nil end
	end)
	tween:Play()
	return true
end

local function frameCameraOnSelection()
	local m = getSelectedModel()
	if not m then
		setStatus("Select a Model first.", true)
		return
	end
	local cam = Workspace.CurrentCamera
	if not cam then return end

	-- Preserve the user's current viewing angle: derive yaw/pitch from the
	-- camera's current position relative to the framing target. Reset distance
	-- and pan so the target lands nicely framed (the angle-only fix).
	local center, radius = getFramingTarget(m)
	local offset = cam.CFrame.Position - center
	if offset.Magnitude < 0.001 then
		state.orbitYaw = DEFAULT_ORBIT_YAW
		state.orbitPitch = DEFAULT_ORBIT_PITCH
	else
		local horiz = math.sqrt(offset.X * offset.X + offset.Z * offset.Z)
		state.orbitYaw = math.deg(math.atan2(offset.X, offset.Z))
		state.orbitPitch = math.clamp(math.deg(math.atan2(offset.Y, horiz)), ORBIT_PITCH_MIN, ORBIT_PITCH_MAX)
	end
	state.orbitDistance = DEFAULT_ORBIT_DISTANCE
	state.panX = DEFAULT_PAN_X
	state.panY = DEFAULT_PAN_Y
	yawSlider.setValue(state.orbitYaw, false)
	pitchSlider.setValue(state.orbitPitch, false)
	distanceSlider.setValue(state.orbitDistance, false)
	panXSlider.setValue(state.panX, false)
	panYSlider.setValue(state.panY, false)

	local targetCFrame, distance = orbitTargetCFrame(m)
	cam.CameraType = Enum.CameraType.Scriptable

	local tweenInfo = TweenInfo.new(CENTER_TWEEN_TIME, Enum.EasingStyle.Quart, Enum.EasingDirection.Out)
	local tween = TweenService:Create(cam, tweenInfo, { FieldOfView = state.fov, CFrame = targetCFrame })
	activeCameraTween = tween
	tween.Completed:Connect(function()
		if activeCameraTween == tween then
			activeCameraTween = nil
		end
	end)
	tween:Play()
	setStatus(string.format("Framed '%s'  (radius=%.1f  dist=%.1f  fov=%d°)", m.Name, radius, distance, state.fov))
end

centerButton.MouseButton1Click:Connect(frameCameraOnSelection)

-- =====================================================================
-- Presets: populate the Presets section UI.
--
-- A preset is a snapshot of every user-tweakable field that affects the
-- icon (size, aspect, FOV, orbit, pan, target mode, background mode + colors).
-- Apply a preset to a different Model to reproduce the same icon style.
-- centerCustomPart is intentionally not stored — Instance refs can't survive
-- across sessions, and the picked part is model-specific anyway.
-- =====================================================================

-- List container (each row added as a child later by rebuildPresetsList).
local presetsList = Instance.new("Frame")
presetsList.BackgroundTransparency = 1
presetsList.AutomaticSize = Enum.AutomaticSize.Y
presetsList.Size = UDim2.new(1, 0, 0, 0)
presetsList.LayoutOrder = 1
presetsList.Parent = presetsSection
local presetsListLayout = Instance.new("UIListLayout")
presetsListLayout.Padding = UDim.new(0, 4)
presetsListLayout.SortOrder = Enum.SortOrder.LayoutOrder
presetsListLayout.Parent = presetsList

local presetsEmptyLabel = Instance.new("TextLabel")
presetsEmptyLabel.BackgroundTransparency = 1
presetsEmptyLabel.TextColor3 = Color3.fromRGB(120, 122, 135)
presetsEmptyLabel.Font = Enum.Font.Gotham
presetsEmptyLabel.TextSize = 12
presetsEmptyLabel.TextXAlignment = Enum.TextXAlignment.Left
presetsEmptyLabel.TextWrapped = true
presetsEmptyLabel.Text = "(no presets yet — save the current setup below)"
presetsEmptyLabel.Size = UDim2.new(1, 0, 0, 18)
presetsEmptyLabel.LayoutOrder = 2
presetsEmptyLabel.Parent = presetsSection

-- Save row: name input + save button.
local saveRow = Instance.new("Frame")
saveRow.BackgroundTransparency = 1
saveRow.Size = UDim2.new(1, 0, 0, 28)
saveRow.LayoutOrder = 3
saveRow.Parent = presetsSection

local nameBox = Instance.new("TextBox")
nameBox.BackgroundColor3 = Color3.fromRGB(35, 37, 45)
nameBox.BorderSizePixel = 0
nameBox.TextColor3 = Color3.fromRGB(240, 240, 240)
nameBox.PlaceholderText = "Preset name"
nameBox.PlaceholderColor3 = Color3.fromRGB(120, 122, 135)
nameBox.Font = Enum.Font.Gotham
nameBox.TextSize = 13
nameBox.Text = ""
nameBox.ClearTextOnFocus = false
nameBox.TextXAlignment = Enum.TextXAlignment.Left
nameBox.Size = UDim2.new(1, -78, 0, 26)
nameBox.Position = UDim2.new(0, 0, 0, 1)
local nameBoxPad = Instance.new("UIPadding")
nameBoxPad.PaddingLeft = UDim.new(0, 8)
nameBoxPad.PaddingRight = UDim.new(0, 8)
nameBoxPad.Parent = nameBox
corner(nameBox, 4)
nameBox.Parent = saveRow

local savePresetBtn = makeButton("Save", saveRow)
savePresetBtn.Size = UDim2.new(0, 72, 0, 26)
savePresetBtn.Position = UDim2.new(1, -72, 0, 1)
savePresetBtn.BackgroundColor3 = Color3.fromRGB(70, 130, 90)
savePresetBtn.TextSize = 13

-- Forward declaration: applyPreset uses rebuildPresetsList? No, but the row
-- handlers built by rebuildPresetsList call applyPreset. Declare both.
local applyPreset: (Presets.Preset) -> ()
local rebuildPresetsList: () -> ()

rebuildPresetsList = function()
	-- Clear previous rows.
	for _, c in presetsList:GetChildren() do
		if c:IsA("Frame") then c:Destroy() end
	end
	presetsEmptyLabel.Visible = (#presets == 0)

	for i, p in presets do
		local row = Instance.new("Frame")
		row.BackgroundColor3 = Color3.fromRGB(35, 37, 45)
		row.BorderSizePixel = 0
		row.Size = UDim2.new(1, 0, 0, 28)
		row.LayoutOrder = i
		corner(row, 4)
		row.Parent = presetsList

		local nameLbl = Instance.new("TextLabel")
		nameLbl.BackgroundTransparency = 1
		nameLbl.TextColor3 = Color3.fromRGB(230, 230, 240)
		nameLbl.Font = Enum.Font.Gotham
		nameLbl.TextSize = 13
		nameLbl.TextXAlignment = Enum.TextXAlignment.Left
		nameLbl.TextTruncate = Enum.TextTruncate.AtEnd
		nameLbl.Text = p.name
		nameLbl.Size = UDim2.new(1, -110, 1, 0)
		nameLbl.Position = UDim2.new(0, 10, 0, 0)
		nameLbl.Parent = row

		local applyBtn = Instance.new("TextButton")
		applyBtn.AutoButtonColor = true
		applyBtn.BackgroundColor3 = Color3.fromRGB(70, 100, 130)
		applyBtn.BorderSizePixel = 0
		applyBtn.TextColor3 = Color3.fromRGB(240, 240, 240)
		applyBtn.Font = Enum.Font.GothamMedium
		applyBtn.TextSize = 12
		applyBtn.Text = "Apply"
		applyBtn.Size = UDim2.new(0, 62, 0, 22)
		applyBtn.Position = UDim2.new(1, -100, 0, 3)
		corner(applyBtn, 4)
		applyBtn.Parent = row
		applyBtn.MouseButton1Click:Connect(function()
			applyPreset(p)
		end)

		local delBtn = Instance.new("TextButton")
		delBtn.AutoButtonColor = true
		delBtn.BackgroundColor3 = Color3.fromRGB(120, 60, 60)
		delBtn.BorderSizePixel = 0
		delBtn.TextColor3 = Color3.fromRGB(240, 240, 240)
		delBtn.Font = Enum.Font.GothamBold
		delBtn.TextSize = 14
		delBtn.Text = "×"
		delBtn.Size = UDim2.new(0, 26, 0, 22)
		delBtn.Position = UDim2.new(1, -32, 0, 3)
		corner(delBtn, 4)
		delBtn.Parent = row
		delBtn.MouseButton1Click:Connect(function()
			table.remove(presets, i)
			savePresets()
			rebuildPresetsList()
			setStatus("Deleted preset: " .. p.name)
		end)
	end
end

applyPreset = function(p)
	local v = p.values
	-- 1. State (raw values first so any downstream code reads consistent data).
	state.iconWidth = v.iconWidth
	state.iconHeight = v.iconHeight
	state.aspectRatio = v.aspectRatio
	state.fov = v.fov
	state.orbitYaw = v.orbitYaw
	state.orbitPitch = v.orbitPitch
	state.orbitDistance = v.orbitDistance
	state.panX = v.panX
	state.panY = v.panY
	state.centerMode = v.centerMode
	state.backgroundMode = v.backgroundMode
	state.keyA = Presets.color3FromRGB(v.keyA)
	state.keyB = Presets.color3FromRGB(v.keyB)
	state.solidBg = Presets.color3FromRGB(v.solidBg)

	-- 2. UI: sync each control's display without firing onChange (we've already
	-- written state; avoid re-applying side effects per slider).
	widthBox.Text = tostring(state.iconWidth)
	heightBox.Text = tostring(state.iconHeight)
	aspectCycle.setValue(state.aspectRatio, false)
	fovSlider.setValue(state.fov, false)
	yawSlider.setValue(state.orbitYaw, false)
	pitchSlider.setValue(state.orbitPitch, false)
	distanceSlider.setValue(state.orbitDistance, false)
	panXSlider.setValue(state.panX, false)
	panYSlider.setValue(state.panY, false)
	targetCycle.setValue(state.centerMode, false)
	-- targetCycle's onChange normally toggles customRow + applies orbit; mirror
	-- the visibility bit here since we passed silent=false.
	if customRow then customRow.Visible = (state.centerMode == "Custom") end
	updateCustomLabel()
	setKeyA(state.keyA, true)
	setKeyB(state.keyB, true)
	setSolid(state.solidBg, true)
	refreshButtonStates()
	updateOverlay()

	-- 3. Camera: tween to the preset's framing if a model is selected.
	local moved = applyOrbitTweened()
	if moved then
		setStatus("Applied preset: " .. p.name)
	else
		setStatus("Applied preset: " .. p.name .. " (select a Model to see the framing)")
	end
end

savePresetBtn.MouseButton1Click:Connect(function()
	local name = nameBox.Text
	-- Trim whitespace; fall back to "Preset N" if empty.
	name = (name:gsub("^%s+", ""):gsub("%s+$", ""))
	if name == "" then
		name = string.format("Preset %d", #presets + 1)
	end
	local p = Presets.fromState(name, state)
	table.insert(presets, p)
	savePresets()
	nameBox.Text = ""
	rebuildPresetsList()
	setStatus("Saved preset: " .. name)
end)

rebuildPresetsList()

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
-- anything occluding the backdrop (a baseplate, a wall) appears in the icon:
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

	-- Geometry hiding always needs full-model coverage, regardless of which
	-- part the camera is framed on.
	local modelCenter, radius = modelBoundingSphere(model)
	local camPos = cam.CFrame.Position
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

	-- SurfaceGuis / BillboardGuis render independently of part Transparency, so
	-- hiding the part doesn't hide them. They also can be parented anywhere
	-- (Adornee may point at a part while the GUI lives in ServerStorage etc.),
	-- so the spatial part query above doesn't reliably catch them. Walk the
	-- whole Workspace tree once, skipping anything inside the model we're
	-- capturing so its own SurfaceGuis stay visible in the icon.
	for _, descendant in Workspace:GetDescendants() do
		if (descendant:IsA("SurfaceGui") or descendant:IsA("BillboardGui")) and (descendant :: any).Enabled then
			if not descendant:IsDescendantOf(model) then
				record(descendant, "Enabled")
				;(descendant :: any).Enabled = false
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
	-- Backdrop is placed behind the framing target (so it actually sits behind
	-- whatever the camera is pointed at), but sized for the full model so the
	-- alpha math works even when the target is just a small inner part.
	local center = getFramingTarget(model)
	local _, radius = modelBoundingSphere(model)
	local lookFrom = cam.CFrame.Position
	local dir = (center - lookFrom).Unit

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
-- Pure pixel-buffer operations live in src/CaptureMath.luau. computeCrop is
-- wrapped here so existing call sites can keep their 2-arg form.
local resizeAndCrop = CaptureMath.resizeAndCrop
local sampleBackdropColor = CaptureMath.sampleBackdropColor
local extractAlpha = CaptureMath.extractAlpha
local function computeCrop(srcW: number, srcH: number): (number, number, number, number)
	return CaptureMath.computeCrop(srcW, srcH, state.iconWidth, state.iconHeight)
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

	-- Temporarily turn off StarterGui.ShowDevelopmentGui so StarterGui contents
	-- don't bleed into the screenshot. Restored after.
	local starterGui = game:GetService("StarterGui")
	local prevDevGui: boolean? = nil
	pcall(function()
		prevDevGui = starterGui.ShowDevelopmentGui
		starterGui.ShowDevelopmentGui = false
	end)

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
	if prevDevGui ~= nil then
		pcall(function() starterGui.ShowDevelopmentGui = prevDevGui end)
	end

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

-- One-time warning before the first capture: viewport overlays (other
-- plugin widgets, gizmos from non-PixelForge tools, Studio chrome) end up
-- in the screenshot, and PixelForge can't hide those automatically.
local CAPTURE_WARNING_SETTING = SETTING_PREFIX .. "CaptureWarningShown"

local function showCaptureWarning(onProceed: () -> ())
	local W, H = 480, 290
	local info = DockWidgetPluginGuiInfo.new(
		Enum.InitialDockState.Float,
		true, true,
		W, H, W, H
	)
	local w = plugin:CreateDockWidgetPluginGui("PixelForgeCaptureWarning", info)
	w.Title = "Before you capture"
	w.Name = "PixelForgeCaptureWarning"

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
	title.TextSize = 18
	title.TextColor3 = Color3.fromRGB(240, 240, 240)
	title.TextXAlignment = Enum.TextXAlignment.Center
	title.TextWrapped = true
	title.Text = "Heads up: viewport overlays will appear in the icon"
	title.Size = UDim2.new(1, 0, 0, 0)
	title.AutomaticSize = Enum.AutomaticSize.Y
	title.LayoutOrder = 1
	title.Parent = bg

	local card = Instance.new("Frame")
	card.BackgroundColor3 = Color3.fromRGB(38, 40, 48)
	card.BorderSizePixel = 0
	card.Size = UDim2.new(1, 0, 0, 0)
	card.AutomaticSize = Enum.AutomaticSize.Y
	card.LayoutOrder = 2
	corner(card, 6)
	stroke(card, Color3.fromRGB(180, 140, 60), 1)
	card.Parent = bg

	local cardPad = Instance.new("UIPadding")
	cardPad.PaddingTop = UDim.new(0, 12)
	cardPad.PaddingBottom = UDim.new(0, 12)
	cardPad.PaddingLeft = UDim.new(0, 14)
	cardPad.PaddingRight = UDim.new(0, 14)
	cardPad.Parent = card

	local body = Instance.new("TextLabel")
	body.BackgroundTransparency = 1
	body.Font = Enum.Font.Gotham
	body.TextSize = 13
	body.TextColor3 = Color3.fromRGB(220, 220, 230)
	body.TextXAlignment = Enum.TextXAlignment.Left
	body.TextYAlignment = Enum.TextYAlignment.Top
	body.TextWrapped = true
	body.Text = "Anything visible in the viewport when you press Capture ends up in the icon: other plugin widgets, gizmos from non-PixelForge tools, Studio overlays, etc.\n\nPixelForge already hides your model's selection box and its own crop overlay during capture, but it can't touch other plugins or Studio chrome. Move or hide them first if needed.\n\nThis notice won't show again after you continue."
	body.Size = UDim2.new(1, 0, 0, 0)
	body.AutomaticSize = Enum.AutomaticSize.Y
	body.Parent = card

	local row = Instance.new("Frame")
	row.BackgroundTransparency = 1
	row.Size = UDim2.new(1, 0, 0, 36)
	row.LayoutOrder = 3
	row.Parent = bg

	local rowList = Instance.new("UIListLayout")
	rowList.FillDirection = Enum.FillDirection.Horizontal
	rowList.Padding = UDim.new(0, 10)
	rowList.HorizontalAlignment = Enum.HorizontalAlignment.Center
	rowList.SortOrder = Enum.SortOrder.LayoutOrder
	rowList.Parent = row

	local cancelBtn = makeButton("Cancel", row)
	cancelBtn.LayoutOrder = 1
	cancelBtn.Size = UDim2.new(0, 110, 0, 36)
	cancelBtn.MouseButton1Click:Connect(function()
		w:Destroy()
	end)

	local proceedBtn = makeButton("Capture now", row)
	proceedBtn.LayoutOrder = 2
	proceedBtn.Size = UDim2.new(0, 140, 0, 36)
	proceedBtn.BackgroundColor3 = Color3.fromRGB(80, 140, 90)
	proceedBtn.MouseButton1Click:Connect(function()
		pcall(function() plugin:SetSetting(CAPTURE_WARNING_SETTING, true) end)
		w:Destroy()
		onProceed()
	end)
end

captureButton.MouseButton1Click:Connect(function()
	local ok, shown = pcall(function() return plugin:GetSetting(CAPTURE_WARNING_SETTING) end)
	if ok and shown then
		task.spawn(runCapture)
	else
		showCaptureWarning(function()
			task.spawn(runCapture)
		end)
	end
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
	-- Final safety net: undo any live Studio modifications. Covers Studio
	-- close, plugin uninstall/update, and any other reason we get unloaded.
	pcall(restoreStudioSnapshot)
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
	-- Size pinned to content. DockWidgetPluginGui has no API to fully lock
	-- resize, but min == initial prevents the user from shrinking it.
	local W, H = 460, 260
	local info = DockWidgetPluginGuiInfo.new(
		Enum.InitialDockState.Float,
		true, true,
		W, H, W, H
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
	title.Size = UDim2.new(1, 0, 0, 0)
	title.AutomaticSize = Enum.AutomaticSize.Y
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
	subtitle.Size = UDim2.new(1, 0, 0, 0)
	subtitle.AutomaticSize = Enum.AutomaticSize.Y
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
	heading.Text = "Important: enable this Studio Beta"
	heading.Size = UDim2.new(1, 0, 0, 0)
	heading.AutomaticSize = Enum.AutomaticSize.Y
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
