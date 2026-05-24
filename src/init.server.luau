--!nocheck
-- PixelForge - Icon Tool - Roblox Studio plugin for generating model icons.
--
-- BUILD:  rojo build default.project.json -o PixelForge.rbxmx
-- INSTALL: copy PixelForge.rbxmx to %LOCALAPPDATA%\Roblox\Plugins\
--          (restart Studio if it was open)
--
-- USAGE:
--   1. Select a Model (or a single Part) in the explorer.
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
local CaptureModule = require(script:WaitForChild("Capture"))
local OverlayModule = require(script:WaitForChild("Overlay"))
local Dialogs = require(script:WaitForChild("Dialogs"))
local StudioSnapshot = require(script:WaitForChild("StudioSnapshot"))
local Changelog = require(script:WaitForChild("Changelog"))
-- Library lives in its own widget with its own toolbar button. We only need
-- the storage handle at module scope (so the upload success path can record
-- entries); everything else is built inside a do/end block below to keep main-
-- chunk locals under Luau's 200-register limit.
local library = (require(script:WaitForChild("Library"))).create(plugin, "PixelForge_library")

-- Upload module: POSTs the captured pixels to the local PixelForge Uploader
-- server over localhost, which holds the API key, encodes the PNG, and does the
-- Open Cloud upload. The plugin stores no key and references no Roblox API.
local uploader = require(script:WaitForChild("Uploader"))

-- Manual "no Uploader" export: builds a textured MeshPart in ServerStorage so
-- the user can right-click -> Export Selection -> .obj. Pure in-Studio fallback.
local exportObj = require(script:WaitForChild("ExportObj"))

-- Forward declaration: defined right after setStatus is in scope (so the
-- onSave handler can post a confirmation in the status bar). The Upload tab
-- button, the welcome dialog, and the About dialog all dispatch to this.
local openConfigureUpload: () -> ()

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
-- 0.015 ≈ 1.5% of viewport: sub-pixel-precision on the slider drag (which
-- moves the camera much faster), so ± clicks feel like fine tuning rather
-- than coarse hops.
local STEP_SCREEN_FRACTION = 0.015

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
	-- Post-capture editor: HSV-style colour grading + outline. Stored on the
	-- state so presets can capture them. They apply on top of the immutable
	-- `originalBuffer` (full-res capture) for upload, and on top of the
	-- downsampled `previewBuffer` for the live editor preview so dragging
	-- sliders doesn't pay the cost of a 1024×1024 HSV+outline pass per frame.
	hueShift = 0,
	saturation = 0,
	brightness = 0,
	contrast = 0,
	outlineThickness = 0,
	outlineColor = Color3.fromRGB(0, 0, 0),
	outlineOpacity = 1.0,
	originalBuffer = nil :: buffer?,
	originalWidth = 0,
	originalHeight = 0,
	previewBuffer = nil :: buffer?,
	previewWidth = 0,
	previewHeight = 0,
	previewEditableImage = nil :: EditableImage?,
	-- Full-resolution EditableImage rendered after a 250ms settle on the
	-- editor controls. Swapped into the preview ImageLabel so the user sees
	-- the sharp final result whenever they're not actively dragging.
	fullEditableImage = nil :: EditableImage?,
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

-- Persisted UI state is intentionally not loaded: closing the widget wipes
-- it (see editor.resetSession), so every session starts at defaults. Saved
-- presets are still loaded below since they are explicit user-authored data.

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
	"rbxassetid://104092215497580"
)

-- 3rd arg (InitialEnabledShouldOverrideRestore) = true so the dock always starts
-- closed on Studio launch, regardless of whether the user left it open last session.
-- Initial floating size sized to fit either tab without scrolling. Min keeps
-- some flexibility so the widget can dock comfortably.
--
-- Float (not Left): left-docked DockWidgetPluginGuis intermittently fail to
-- render their pane on the first enable in a session (the "click 3 times" bug),
-- while floating ones (like the Library widget) appear reliably. Float just sets
-- the FIRST-open state; the user can drag it to dock left and Studio remembers
-- that for next time.
local widgetInfo = DockWidgetPluginGuiInfo.new(
	Enum.InitialDockState.Float,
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
-- Library: second toolbar button + its own dock widget.
--
-- Wrapped in `do ... end` so the widget / button / UI handle stay out of the
-- main chunk's local count (the storage handle `library` was created at the
-- top of the file because the upload success path needs to call into it).
-- The UI module wires its own widget contents, subscribes to library updates,
-- and rebuilds on change — no further coupling with the main UI.
-- =====================================================================

do
	local libraryButton = toolbar:CreateButton(
		"Library",
		"Open PixelForge - Library",
		"rbxassetid://137290183671991"
	)
	local libraryInfo = DockWidgetPluginGuiInfo.new(
		Enum.InitialDockState.Float,
		false,
		true,
		460,
		640,
		340,
		400
	)
	local libraryWidget = plugin:CreateDockWidgetPluginGui("PixelForgeLibrary", libraryInfo)
	libraryWidget.Title = "PixelForge - Library"
	libraryWidget.Name = "PixelForgeLibrary"

	libraryButton.Click:Connect(function()
		libraryWidget.Enabled = not libraryWidget.Enabled
	end)
	libraryWidget:GetPropertyChangedSignal("Enabled"):Connect(function()
		libraryButton:SetActive(libraryWidget.Enabled)
	end)

	-- Defensive disable on first load — same workaround the main widget uses
	-- (see the comment further down) so the toolbar button stays in sync with
	-- the actual widget visibility after a cold Studio start.
	task.defer(function()
		if libraryWidget.Enabled then
			libraryWidget.Enabled = false
		end
	end)

	-- UI built lazily on the very first widget enable. Deferring keeps cold-
	-- start cost off the boot path and ensures AbsolutePosition reads on
	-- popup menus see a properly parented widget. The library has its own
	-- bound UI primitives (separate from the main widget's bind, so the two
	-- never share GetRelativeMousePosition state).
	local built = false
	libraryWidget:GetPropertyChangedSignal("Enabled"):Connect(function()
		if libraryWidget.Enabled and not built then
			built = true
			local LibraryUI = require(script:WaitForChild("LibraryUI"))
			LibraryUI.create({
				widget = libraryWidget,
				plugin = plugin,
				ui = UIModule.bind(libraryWidget),
				library = library,
			})
		end
	end)
end

-- =====================================================================
-- Studio state snapshot
--
-- The plugin is meant to be temporary: anything it touches in Studio while
-- it's open must be reversible when the user closes the widget, the plugin
-- is unloaded, or Studio is closing. We never modify saved place data;
-- only live runtime state (camera + a handful of dev-only Studio settings).
-- =====================================================================

-- Implementation in src/StudioSnapshot.luau; `studio.take()` captures the
-- current Camera + StarterGui.ShowDevelopmentGui state, `studio.restore()`
-- reverts to what was captured. Idempotent on both sides.
local studio = StudioSnapshot.create()

-- Mass Export (its own dock, created later) and the main dock both drive the
-- Studio camera + capture pipeline, so they must never be open at once or they
-- fight over the camera. Both are reassigned in the Mass Export do-block;
-- `notifyMassBusy` shows a hint in the Mass Export status bar (the visible one,
-- since the main dock is closed) so a silently-ignored click isn't alarming.
local massExportActive: () -> boolean = function() return false end
local notifyMassBusy: () -> () = function() end

toggleButton.Click:Connect(function()
	-- While Mass Export owns the camera, the main dock stays shut (open it by
	-- closing Mass Export first). Avoids the two clobbering each other.
	if massExportActive() then
		notifyMassBusy()
		return
	end
	widget.Enabled = not widget.Enabled
end)

-- `hasBeenOpened` distinguishes a real user-driven close (where we want a
-- full session reset) from the defensive plugin-load forced-disable below.
-- Studio occasionally ignores `InitialEnabledShouldOverrideRestore` on first
-- session load and leaves the dock widget Enabled = true but parked in a
-- hidden dock pane: the toolbar button shows active while nothing is on
-- screen. Forcing Enabled = false at boot resyncs the button with the
-- widget and lets the user's first click open it cleanly.
--
-- Wrapped in `do ... end` so the flag stays out of the main chunk's local
-- register count (we are right up against Luau's 200-local limit).
do
	local hasBeenOpened = false

	widget:GetPropertyChangedSignal("Enabled"):Connect(function()
		toggleButton:SetActive(widget.Enabled)
		if widget.Enabled then
			hasBeenOpened = true
			studio.take()
		else
			studio.restore()
			if hasBeenOpened then
				hasBeenOpened = false
				if editor and editor.resetSession then
					editor.resetSession()
				end
			end
		end
	end)

	task.defer(function()
		if widget.Enabled then
			widget.Enabled = false
		end
	end)
end

-- =====================================================================
-- UI primitives (provided by the UI module; bound to `widget` so makeSlider
-- can read the mouse position via PluginGui:GetRelativeMousePosition()).
-- =====================================================================

local UI = UIModule.bind(widget)
local corner = UI.corner
local stroke = UI.stroke
local makeLabel = UI.makeLabel
local makeButton = UI.makeButton
local addLeftIcon = UI.addLeftIcon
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
local tabPresets = makeTabPage()
tabPresets.Visible = false

local function makeTabButton(text: string, order: number): TextButton
	local b = Instance.new("TextButton")
	b.AutoButtonColor = false
	b.Text = text
	b.Font = Enum.Font.GothamMedium
	b.TextSize = 13
	b.TextColor3 = Color3.fromRGB(230, 230, 240)
	b.BackgroundColor3 = TAB_INACTIVE
	b.BorderSizePixel = 0
	b.Size = UDim2.new(1 / 3, 0, 1, 0)
	b.LayoutOrder = order
	b.Parent = tabBar
	return b
end

-- Tables (not per-tab locals) so adding a tab costs no extra main-chunk
-- register. setActiveTab toggles page visibility + button highlight by name.
local tabPages = { Setup = tabSetup, Capture = tabCapture, Presets = tabPresets }
local tabBtns = {
	Setup = makeTabButton("Setup", 1),
	Capture = makeTabButton("Capture", 2),
	Presets = makeTabButton("Presets", 3),
}
local function setActiveTab(which: string)
	for name, page in tabPages do
		page.Visible = (name == which)
	end
	for name, btn in tabBtns do
		btn.BackgroundColor3 = if name == which then TAB_ACTIVE else TAB_INACTIVE
	end
end
for name, btn in tabBtns do
	btn.MouseButton1Click:Connect(function() setActiveTab(name) end)
end
setActiveTab("Setup")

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

-- Presets section lives on its own tab (populated later, once all dependencies
-- exist). It carries the full icon recipe -- camera, size, background AND the
-- Adjust grade/outline -- so it gets a dedicated page rather than sharing Setup.
local presetsSection = makeSection("Presets", tabPresets, 1)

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
addLeftIcon(pickBtn, "97526291255414", { size = 14, leftInset = 6 })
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
	step = 0.01,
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
	step = 0.01,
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
	step = 0.01,
	onChange = function(v)
		state.panY = v
		if applyOrbit then applyOrbit() end
	end,
})

local centerButton = makeButton("Center camera on selection", cameraSection)
centerButton.Size = UDim2.new(1, 0, 0, 32)
centerButton.BackgroundColor3 = Color3.fromRGB(70, 100, 130)
addLeftIcon(centerButton, "127849871856182", { size = 16, leftInset = 10 })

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

-- =====================================================================
-- Post-capture editor (Adjust section).
--
-- Wrapped in `do ... end` because the main chunk is up against Luau's 200-
-- local limit: the inner sliders/handlers live in the block's scope and
-- only the small `editor` table escapes outward for the few cross-section
-- callers (runCapture, applyPreset).
--
-- `applyEdits` re-renders the icon from the immutable `state.originalBuffer`
-- whenever an editor parameter changes. Slider onChange handlers funnel
-- through `requestEditRender`, which coalesces multiple events per frame
-- via task.defer so dragging a slider doesn't queue dozens of full
-- pixel-buffer passes.
-- =====================================================================

local editor: any = {}

do
	-- Adjust section card. Built here (right after `colorRow` is in scope,
	-- since the outline control reuses it) but hidden until the first
	-- capture. Sits below the Preview card in the dock via LayoutOrder = 4.
	local adjustSection = makeSection("Adjust", tabCapture, 4)
	adjustSection.Visible = false
	editor.section = adjustSection

	local applyEdits: () -> ()
	local renderFullResAndSwap: () -> ()
	local pendingEditRender = false
	-- Token used to cancel a stale settle-render when the user keeps editing:
	-- each call replaces the token, and only the most-recent scheduled render
	-- proceeds when it fires.
	local fullResToken: any = nil

	local function scheduleFullResRender()
		if not state.originalBuffer or not state.fullEditableImage then return end
		local token = {}
		fullResToken = token
		task.delay(0.25, function()
			if fullResToken ~= token then return end
			renderFullResAndSwap()
		end)
	end

	local function requestEditRender()
		if not state.originalBuffer then return end
		if not pendingEditRender then
			pendingEditRender = true
			task.defer(function()
				pendingEditRender = false
				applyEdits()
				-- Swap the dock preview back to the small image immediately
				-- so the user gets responsive feedback while we wait for the
				-- full-res settle render.
				if editor.swapImage and state.previewEditableImage then
					editor.swapImage(state.previewEditableImage)
				end
			end)
		end
		scheduleFullResRender()
	end
	editor.requestEditRender = requestEditRender
	editor.scheduleFullResRender = scheduleFullResRender

	-- Render the edits onto a given source buffer at a given size. Outline
	-- radius is scaled by `outlineScale` so a stroke specified in target
	-- pixels still looks the right thickness on the downsampled preview.
	local function renderEdits(src: buffer, w: number, h: number, outlineScale: number): buffer
		local hasGrade = state.hueShift ~= 0
			or state.saturation ~= 0
			or state.brightness ~= 0
			or state.contrast ~= 0
		local working: buffer
		if hasGrade then
			working = CaptureMath.applyHSV(src, w, h, state.hueShift, state.saturation, state.brightness, state.contrast)
		else
			working = buffer.create(w * h * 4)
			buffer.copy(working, 0, src, 0, w * h * 4)
		end

		local scaledRadius = math.floor(state.outlineThickness * outlineScale + 0.5)
		if state.outlineThickness > 0 and scaledRadius < 1 then scaledRadius = 1 end
		if scaledRadius > 0 and state.outlineOpacity > 0 then
			return CaptureMath.applyOutline(working, w, h, scaledRadius, state.outlineColor, state.outlineOpacity)
		end
		return working
	end

	-- Live preview render: cheap, runs on every slider change.
	applyEdits = function()
		local src = state.previewBuffer
		local img = state.previewEditableImage
		if not src or not img then return end
		local w, h = state.previewWidth, state.previewHeight
		local scale = if state.originalWidth > 0 then w / state.originalWidth else 1
		local final = renderEdits(src, w, h, scale)
		pcall(function()
			img:WritePixelsBuffer(Vector2.zero, Vector2.new(w, h), final)
		end)
	end
	editor.applyEdits = applyEdits

	-- Full-resolution render: writes into `state.fullEditableImage` and swaps
	-- the dock preview to show it. Runs after the 250ms settle (or once at
	-- capture time if the user already had edits dialled in).
	renderFullResAndSwap = function()
		local src = state.originalBuffer
		local img = state.fullEditableImage
		if not src or not img then return end
		local w, h = state.originalWidth, state.originalHeight
		local final = renderEdits(src, w, h, 1)
		pcall(function()
			img:WritePixelsBuffer(Vector2.zero, Vector2.new(w, h), final)
		end)
		if editor.swapImage then editor.swapImage(img) end
	end
	editor.renderFullResAndSwap = renderFullResAndSwap

	-- One-shot full-res bake used by Upload. Independent from the preview
	-- swap so we don't have to worry about whether the settle render had
	-- time to complete before the user clicked Upload.
	editor.buildFullResBuffer = function(): (buffer?, number, number)
		local src = state.originalBuffer
		if not src then return nil, 0, 0 end
		local w, h = state.originalWidth, state.originalHeight
		return renderEdits(src, w, h, 1), w, h
	end

	local hueSlider = makeSlider(adjustSection, {
		label = "Hue",
		min = -180, max = 180, default = state.hueShift,
		step = 1,
		format = function(v) return string.format("%+d°", math.floor(v + 0.5)) end,
		onChange = function(v) state.hueShift = v; requestEditRender() end,
	})
	local satSlider = makeSlider(adjustSection, {
		label = "Saturation",
		min = -1, max = 1, default = state.saturation,
		step = 0.01,
		format = function(v) return string.format("%+.2f", v) end,
		onChange = function(v) state.saturation = v; requestEditRender() end,
	})
	local brSlider = makeSlider(adjustSection, {
		label = "Brightness",
		min = -1, max = 1, default = state.brightness,
		step = 0.01,
		format = function(v) return string.format("%+.2f", v) end,
		onChange = function(v) state.brightness = v; requestEditRender() end,
	})
	local ctSlider = makeSlider(adjustSection, {
		label = "Contrast",
		min = -1, max = 1, default = state.contrast,
		step = 0.01,
		format = function(v) return string.format("%+.2f", v) end,
		onChange = function(v) state.contrast = v; requestEditRender() end,
	})

	local adjustDivider = Instance.new("Frame")
	adjustDivider.BackgroundColor3 = Color3.fromRGB(55, 57, 68)
	adjustDivider.BorderSizePixel = 0
	adjustDivider.Size = UDim2.new(1, 0, 0, 1)
	adjustDivider.Parent = adjustSection

	local outlineWidthSlider = makeSlider(adjustSection, {
		label = "Outline width",
		min = 0, max = 16, default = state.outlineThickness,
		step = 1,
		suffix = "px",
		onChange = function(v) state.outlineThickness = math.floor(v + 0.5); requestEditRender() end,
	})
	local outlineOpSlider = makeSlider(adjustSection, {
		label = "Outline opacity",
		min = 0, max = 1, default = state.outlineOpacity,
		step = 0.01,
		format = function(v) return string.format("%.2f", v) end,
		onChange = function(v) state.outlineOpacity = v; requestEditRender() end,
	})
	local _readOutlineColor, setOutlineColor = colorRow(adjustSection, "Outline", state.outlineColor, function(c)
		state.outlineColor = c
		requestEditRender()
	end)

	editor.hueSlider = hueSlider
	editor.satSlider = satSlider
	editor.brSlider = brSlider
	editor.ctSlider = ctSlider
	editor.outlineWidthSlider = outlineWidthSlider
	editor.outlineOpSlider = outlineOpSlider
	editor.setOutlineColor = setOutlineColor

	local resetEditsBtn = makeButton("Reset adjustments", adjustSection)
	resetEditsBtn.Size = UDim2.new(1, 0, 0, 28)
	resetEditsBtn.TextSize = 13
	resetEditsBtn.BackgroundColor3 = Color3.fromRGB(80, 60, 100)
	resetEditsBtn.MouseButton1Click:Connect(function()
		state.hueShift = 0
		state.saturation = 0
		state.brightness = 0
		state.contrast = 0
		state.outlineThickness = 0
		state.outlineOpacity = 1.0
		state.outlineColor = Color3.fromRGB(0, 0, 0)
		hueSlider.setValue(0, false)
		satSlider.setValue(0, false)
		brSlider.setValue(0, false)
		ctSlider.setValue(0, false)
		outlineWidthSlider.setValue(0, false)
		outlineOpSlider.setValue(1, false)
		setOutlineColor(state.outlineColor, true)
		requestEditRender()
	end)

	-- Collapsible: clicking the section header toggles visibility of every
	-- non-header child (UIListLayout already skips invisible children, so the
	-- frame auto-shrinks to just the header). Default collapsed so Upload
	-- sits close to Preview; user opts in to editing by expanding.
	local header = adjustSection:FindFirstChildOfClass("TextLabel")
	local expanded = false
	local titleText = "ADJUST"
	local function setExpanded(v: boolean)
		expanded = v
		if header then
			header.Text = (if v then "▾ " else "▸ ") .. titleText
		end
		for _, c in adjustSection:GetChildren() do
			if c ~= header and c:IsA("GuiObject") then
				c.Visible = v
			end
		end
	end
	if header then
		header.Active = true
		header.InputBegan:Connect(function(input)
			if input.UserInputType == Enum.UserInputType.MouseButton1 then
				setExpanded(not expanded)
			end
		end)
	end
	setExpanded(false)
end

local keyBLabel = bgSection:FindFirstChildOfClass("Frame") -- placeholder; we'll find labels by walking
-- We don't need to hide Key B in solid mode (it's harmless), just visually subtle.

-- Capture button lives on the Capture tab, just above the preview.
local captureButton = makeButton("Capture", tabCapture)
captureButton.LayoutOrder = 2
captureButton.Size = UDim2.new(1, 0, 0, 44)
captureButton.TextSize = 16
captureButton.BackgroundColor3 = Color3.fromRGB(80, 140, 90)
addLeftIcon(captureButton, "128491199435496", { size = 20, leftInset = 12 })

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

-- Wire the editor's preview-swap callback now that the ImageLabel exists.
-- The editor do block was set up earlier, so it stashes a placeholder and
-- we fill it in here.
editor.swapImage = function(img)
	if img then
		previewImage.ImageContent = Content.fromObject(img)
	end
end

-- Upload (primary, wide) + a small icon-only Save button share one row.
local actionsRow = Instance.new("Frame")
actionsRow.BackgroundTransparency = 1
actionsRow.Size = UDim2.new(1, 0, 0, 32)
actionsRow.LayoutOrder = 5
actionsRow.Parent = tabCapture

local uploadButton = makeButton("Upload to Roblox", actionsRow)
uploadButton.Size = UDim2.new(1, -40, 0, 32)
uploadButton.Position = UDim2.new(0, 0, 0, 0)
uploadButton.BackgroundColor3 = Color3.fromRGB(140, 100, 60)
uploadButton.AutoButtonColor = false
uploadButton.TextTransparency = 0.5

-- Small icon-only "Save PNG" button beside Upload. If the Uploader is running it
-- saves a PNG via the server; if not, it auto-falls back to the in-Studio export
-- (no separate button -- the fallback is chosen by whether the server answers).
local savePngButton = makeButton("", actionsRow)
savePngButton.Size = UDim2.new(0, 36, 0, 32)
savePngButton.Position = UDim2.new(1, -36, 0, 0)
savePngButton.BackgroundColor3 = Color3.fromRGB(70, 90, 110)
local savePngIcon = Instance.new("ImageLabel")
savePngIcon.BackgroundTransparency = 1
savePngIcon.Image = "rbxassetid://100602513164763"
savePngIcon.ImageColor3 = Color3.fromRGB(240, 240, 240)
savePngIcon.Size = UDim2.fromOffset(18, 18)
savePngIcon.AnchorPoint = Vector2.new(0.5, 0.5)
savePngIcon.Position = UDim2.fromScale(0.5, 0.5)
savePngIcon.ZIndex = savePngButton.ZIndex + 1
savePngIcon.Parent = savePngButton

-- "Upload settings" link sits right beneath the Upload button, secondary
-- styling. Opens the Open Cloud settings dialog (api key + creator config).
local uploadSettingsBtn = Instance.new("TextButton")
uploadSettingsBtn.BackgroundTransparency = 1
uploadSettingsBtn.AutoButtonColor = false
uploadSettingsBtn.TextColor3 = Color3.fromRGB(150, 152, 165)
uploadSettingsBtn.Font = Enum.Font.Gotham
uploadSettingsBtn.TextSize = 12
uploadSettingsBtn.Text = "Upload settings"
uploadSettingsBtn.Size = UDim2.new(1, 0, 0, 18)
uploadSettingsBtn.LayoutOrder = 7
uploadSettingsBtn.Parent = tabCapture
uploadSettingsBtn.MouseEnter:Connect(function()
	uploadSettingsBtn.TextColor3 = Color3.fromRGB(200, 200, 220)
end)
uploadSettingsBtn.MouseLeave:Connect(function()
	uploadSettingsBtn.TextColor3 = Color3.fromRGB(150, 152, 165)
end)
uploadSettingsBtn.MouseButton1Click:Connect(function()
	if openConfigureUpload then openConfigureUpload() end
end)

-- Result section (shown after a successful upload)
local resultSection = makeSection("Last upload", tabCapture, 9)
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
-- Read-only: text can be selected (Ctrl+C) but not modified by the user.
idBox.TextEditable = false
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
copyIdButton.TextSize = 12
copyIdButton.BackgroundColor3 = Color3.fromRGB(60, 100, 130)
addLeftIcon(copyIdButton, "79603898316142", { size = 14, leftInset = 6, gap = 4 })
local copyUriButton = makeButton("Select rbxassetid://", copyRow)
copyUriButton.Size = UDim2.new(0.5, -3, 1, 0)
copyUriButton.Position = UDim2.new(0.5, 3, 0, 0)
copyUriButton.TextSize = 12
copyUriButton.BackgroundColor3 = Color3.fromRGB(60, 100, 130)
addLeftIcon(copyUriButton, "79603898316142", { size = 14, leftInset = 6, gap = 4 })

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
-- We reserve a slice on the right for a discreet version label so the user can
-- always tell which build of PixelForge they're running, and a small ⓘ button
-- next to it that opens the About dialog.
local VERSION_LABEL_W = 62
local INFO_BTN_W = 22
local RIGHT_RESERVED = VERSION_LABEL_W + INFO_BTN_W + 6

local status = Instance.new("TextLabel")
status.BackgroundTransparency = 1
status.TextColor3 = Color3.fromRGB(180, 180, 200)
status.Font = Enum.Font.Gotham
status.TextSize = 12
status.TextWrapped = true
status.TextXAlignment = Enum.TextXAlignment.Left
status.TextYAlignment = Enum.TextYAlignment.Center
status.Size = UDim2.new(1, -RIGHT_RESERVED, 1, 0)
status.Text = "Ready."
status.Parent = statusBar

local infoButton = Instance.new("TextButton")
infoButton.AutoButtonColor = false
infoButton.BackgroundColor3 = Color3.fromRGB(45, 47, 56)
infoButton.BorderSizePixel = 0
infoButton.TextColor3 = Color3.fromRGB(180, 180, 200)
infoButton.Font = Enum.Font.GothamBold
infoButton.TextSize = 13
infoButton.Text = "ⓘ"
infoButton.AnchorPoint = Vector2.new(1, 0.5)
infoButton.Position = UDim2.new(1, -VERSION_LABEL_W - 4, 0.5, 0)
infoButton.Size = UDim2.fromOffset(INFO_BTN_W, INFO_BTN_W)
corner(infoButton, 4)
infoButton.Parent = statusBar
infoButton.MouseEnter:Connect(function()
	infoButton.BackgroundColor3 = Color3.fromRGB(70, 75, 90)
	infoButton.TextColor3 = Color3.fromRGB(230, 230, 240)
end)
infoButton.MouseLeave:Connect(function()
	infoButton.BackgroundColor3 = Color3.fromRGB(45, 47, 56)
	infoButton.TextColor3 = Color3.fromRGB(180, 180, 200)
end)
infoButton.MouseButton1Click:Connect(function()
	pcall(function()
		Dialogs.showAbout(plugin, UI, {
			version = Changelog.VERSION,
			onViewChangelog = function()
				pcall(function()
					Dialogs.showChangelog(plugin, UI, Changelog.ENTRIES, Changelog.VERSION)
				end)
			end,
			onConfigureUpload = openConfigureUpload,
		})
	end)
end)

local versionLabel = Instance.new("TextLabel")
versionLabel.BackgroundTransparency = 1
versionLabel.AnchorPoint = Vector2.new(1, 0.5)
versionLabel.Position = UDim2.new(1, 0, 0.5, 0)
versionLabel.Size = UDim2.new(0, VERSION_LABEL_W, 1, 0)
versionLabel.TextXAlignment = Enum.TextXAlignment.Right
versionLabel.TextYAlignment = Enum.TextYAlignment.Center
versionLabel.TextColor3 = Color3.fromRGB(110, 112, 125)
versionLabel.Font = Enum.Font.Code
versionLabel.TextSize = 11
versionLabel.Text = "v" .. Changelog.VERSION
versionLabel.Parent = statusBar

local function setStatus(text: string, isError: boolean?)
	status.Text = text
	status.TextColor3 = if isError then Color3.fromRGB(255, 130, 130) else Color3.fromRGB(180, 180, 200)
end

-- Assignment for the forward-declared `openConfigureUpload`. Opens the
-- Uploader dialog (the `npx` command + live "is it running?" check). All
-- upload config - API key, creator - lives in the Uploader itself now, so the
-- plugin has nothing to collect here.
openConfigureUpload = function()
	pcall(function()
		Dialogs.showHelperApp(plugin, UI, { isRunning = uploader.isRunning })
	end)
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
-- On-screen overlay (icon crop area) — implementation in src/Overlay.luau
-- =====================================================================

local overlay = OverlayModule.create({ state = state, stroke = stroke })

-- Closing the widget triggers a full session reset (see editor.resetSession),
-- so we deliberately don't persist UI state anymore. saveSettings is kept on
-- the module only for the legacy load path on first install.
widget:GetPropertyChangedSignal("Enabled"):Connect(function()
	overlay.setActive(widget.Enabled)
end)
overlay.setActive(widget.Enabled)

-- Recompute overlay when size changes
widthBox.FocusLost:Connect(overlay.refresh)
heightBox.FocusLost:Connect(overlay.refresh)

-- =====================================================================
-- Selection tracking
-- =====================================================================

-- The capture target: a selected Model, or failing that a single BasePart
-- (Part/MeshPart/etc.). A Model wins when both are selected. Despite the name,
-- callers treat the result as an opaque target -- bounds/framing handle both.
local function getSelectedModel(): Instance?
	local sel = Selection:Get()
	for _, inst in sel do
		if inst:IsA("Model") then
			return inst
		end
	end
	for _, inst in sel do
		if inst:IsA("BasePart") then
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
		selectionLabel.Text = "(select a Model or Part in the explorer)"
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
local function modelBoundingSphere(target: Instance): (Vector3, number)
	local center, size
	if target:IsA("Model") then
		local cf
		cf, size = target:GetBoundingBox()
		center = cf.Position
	else
		-- Single BasePart: its own CFrame + Size are the bounds.
		center, size = (target :: BasePart).Position, (target :: BasePart).Size
	end
	local r = math.sqrt(size.X * size.X + size.Y * size.Y + size.Z * size.Z) / 2
	return center, r
end

-- The framing target depends on state.centerMode. PrimaryPart / Custom both
-- collapse to "Model" when their referenced part is unavailable, so the
-- camera always has something sensible to look at.
local function partBoundingSphere(p: BasePart): (Vector3, number)
	local s = p.Size
	return p.Position, math.sqrt(s.X * s.X + s.Y * s.Y + s.Z * s.Z) / 2
end

local function getFramingTarget(target: Instance, v: any?): (Vector3, number)
	-- `v` defaults to the live state; the batch flow passes a preset's values so
	-- each model is framed by the chosen preset instead of the live UI.
	v = v or state
	-- Custom re-targets a user-picked part, for Models and single parts alike.
	-- A preset's values carry no Instance ref (centerCustomPart is nil there), so
	-- Custom from a preset falls through to whole-model framing.
	if v.centerMode == "Custom" then
		local p = v.centerCustomPart
		if p and p.Parent then
			return partBoundingSphere(p)
		end
	end
	-- PrimaryPart only means something for a Model; for a single part it's moot.
	if target:IsA("Model") then
		if v.centerMode == "PrimaryPart" and target.PrimaryPart then
			return partBoundingSphere(target.PrimaryPart)
		end
		return modelBoundingSphere(target)
	end
	return partBoundingSphere(target :: BasePart)
end

local activeCameraTween: Tween? = nil

local function orbitTargetCFrame(model: Model, v: any?): (CFrame, number, Vector3, number)
	v = v or state
	local center, radius = getFramingTarget(model, v)
	local fovRad = math.rad(v.fov)
	local autoDist = (radius * FRAMING_MARGIN) / math.tan(fovRad / 2)
	local dist = autoDist * v.orbitDistance
	local yaw = math.rad(v.orbitYaw)
	local pitch = math.rad(v.orbitPitch)
	local cy, sy = math.cos(yaw), math.sin(yaw)
	local cp, sp = math.cos(pitch), math.sin(pitch)
	-- Offset from target: yaw rotates around +Y, pitch tilts up/down.
	-- At yaw=0/pitch=0 the camera sits on +Z, looking toward -Z (toward model).
	local offset = Vector3.new(cp * sy, sp, cp * cy) * dist
	local basePos = center + offset
	local baseCF = CFrame.lookAt(basePos, center, Vector3.yAxis)
	-- Pan slides both camera + target along the view's right/up axes by the
	-- same vector, so rotation is preserved.
	local shift = baseCF.RightVector * (v.panX * radius) + baseCF.UpVector * (v.panY * radius)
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
		setStatus("Select a Model or Part first.", true)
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
--
-- Wrapped in `do ... end` so the whole presets-UI subsystem (list rows, save
-- box, applyPreset, rebuildPresetsList, ...) lives in block scope and frees
-- those slots from the main chunk's local-register budget (we are right at
-- Luau's 200-local limit). Nothing after this block references these locals.
-- (Body kept at column 0 to avoid a 240-line reindent; Lua ignores it.)
-- =====================================================================

do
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

-- Make it clear a preset captures everything, including the Adjust grade (which
-- lives on the Capture tab), and that Update re-saves the current look onto an
-- existing preset.
local presetsHint = makeLabel("Saves the camera, size, background and Adjust settings. Use Update to overwrite a preset with the current look.", presetsSection)
presetsHint.TextColor3 = Color3.fromRGB(120, 122, 135)
presetsHint.TextSize = 11
presetsHint.TextWrapped = true
presetsHint.Size = UDim2.new(1, 0, 0, 34)
presetsHint.LayoutOrder = 4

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
		nameLbl.Size = UDim2.new(1, -146, 1, 0)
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
		applyBtn.Size = UDim2.new(0, 44, 0, 22)
		applyBtn.Position = UDim2.new(1, -138, 0, 3)
		corner(applyBtn, 4)
		applyBtn.Parent = row
		applyBtn.MouseButton1Click:Connect(function()
			applyPreset(p)
		end)

		-- Update: overwrite this preset's values with the current setup (the
		-- "edit" users were missing -- tweak camera/Adjust, then re-save here).
		local updateBtn = Instance.new("TextButton")
		updateBtn.AutoButtonColor = true
		updateBtn.BackgroundColor3 = Color3.fromRGB(70, 120, 90)
		updateBtn.BorderSizePixel = 0
		updateBtn.TextColor3 = Color3.fromRGB(240, 240, 240)
		updateBtn.Font = Enum.Font.GothamMedium
		updateBtn.TextSize = 12
		updateBtn.Text = "Update"
		updateBtn.Size = UDim2.new(0, 56, 0, 22)
		updateBtn.Position = UDim2.new(1, -90, 0, 3)
		corner(updateBtn, 4)
		updateBtn.Parent = row
		updateBtn.MouseButton1Click:Connect(function()
			presets[i] = Presets.fromState(p.name, state)
			savePresets()
			rebuildPresetsList()
			setStatus("Updated preset: " .. p.name)
		end)

		local delBtn = Instance.new("TextButton")
		delBtn.AutoButtonColor = true
		delBtn.BackgroundColor3 = Color3.fromRGB(120, 60, 60)
		delBtn.BorderSizePixel = 0
		delBtn.TextColor3 = Color3.fromRGB(240, 240, 240)
		delBtn.Font = Enum.Font.GothamBold
		delBtn.TextSize = 14
		delBtn.Text = "×"
		delBtn.Size = UDim2.new(0, 24, 0, 22)
		delBtn.Position = UDim2.new(1, -30, 0, 3)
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
	state.hueShift = v.hueShift
	state.saturation = v.saturation
	state.brightness = v.brightness
	state.contrast = v.contrast
	state.outlineThickness = v.outlineThickness
	state.outlineColor = Presets.color3FromRGB(v.outlineColor)
	state.outlineOpacity = v.outlineOpacity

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
	editor.hueSlider.setValue(state.hueShift, false)
	editor.satSlider.setValue(state.saturation, false)
	editor.brSlider.setValue(state.brightness, false)
	editor.ctSlider.setValue(state.contrast, false)
	editor.outlineWidthSlider.setValue(state.outlineThickness, false)
	editor.outlineOpSlider.setValue(state.outlineOpacity, false)
	editor.setOutlineColor(state.outlineColor, true)
	-- If a capture is already on screen, re-render with the new edit params
	-- so the user immediately sees the preset's grading/outline applied.
	if state.originalBuffer then
		editor.requestEditRender()
	end
	refreshButtonStates()
	overlay.refresh()

	-- 3. Camera: tween to the preset's framing if a model is selected.
	local moved = applyOrbitTweened()
	if moved then
		setStatus("Applied preset: " .. p.name)
	else
		setStatus("Applied preset: " .. p.name .. " (select a Model or Part to see the framing)")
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
end -- presets-UI subsystem (see the `do` above)

-- =====================================================================
-- Capture pipeline (lives in src/Capture.luau)
--
-- All the lighting/geometry-hiding/backdrop-spawning/two-pass chroma math
-- moved out to its own module so the main chunk stays under Luau's 200
-- local-register limit. Wire in everything it needs via deps; behaviour
-- is identical to the previous inline version.
-- =====================================================================

local captureCtl = CaptureModule.create({
	state = state,
	CaptureMath = CaptureMath,
	getFramingTarget = getFramingTarget,
	modelBoundingSphere = modelBoundingSphere,
	getSelectedModel = getSelectedModel,
	setStatus = setStatus,
	captureButton = captureButton,
	uploadButton = uploadButton,
	previewImage = previewImage,
	overlayGui = overlay.gui,
	editor = editor,
	readKeyA = readKeyA,
	readKeyB = readKeyB,
	readSolid = readSolid,
})

-- =====================================================================
-- Mass Export: batch-capture many models from a folder/selection with a saved
-- preset, then review the results and save and/or upload the keepers. Its own
-- toolbar button + dock, built lazily like the Library widget. All
-- orchestration lives in MassExportUI; we inject the shared capture core, the
-- preset-driven framing, the Uploader, the Library, and the id-module writer.
-- Wrapped in do/end so its locals stay out of the main chunk's register budget.
-- =====================================================================
do
	local massButton = toolbar:CreateButton(
		"Mass Export",
		"Open PixelForge - Mass Export",
		"rbxassetid://135005198461733"
	)
	local massInfo = DockWidgetPluginGuiInfo.new(
		Enum.InitialDockState.Float, -- Float for reliable first-open (see main widget note)
		false,
		true,
		480,
		760,
		380,
		480
	)
	local massWidget = plugin:CreateDockWidgetPluginGui("PixelForgeMassExport", massInfo)
	massWidget.Title = "PixelForge - Mass Export"
	massWidget.Name = "PixelForgeMassExport"

	-- Built lazily on first enable; referenced by notifyMassBusy below, so it
	-- must be declared before that closure (Lua scopes locals from declaration).
	local massHandle: any = nil

	massButton.Click:Connect(function()
		massWidget.Enabled = not massWidget.Enabled
	end)
	massWidget:GetPropertyChangedSignal("Enabled"):Connect(function()
		massButton:SetActive(massWidget.Enabled)
		-- Closing the window hands the edit camera back (and stops any batch).
		if not massWidget.Enabled and massHandle and massHandle.onClose then
			pcall(massHandle.onClose)
		end
	end)

	-- Mutual exclusion with the main dock: opening Mass Export closes the main
	-- window (the main toolbar button is then inert via massExportActive above),
	-- so the two never drive the camera at the same time.
	massExportActive = function() return massWidget.Enabled end
	notifyMassBusy = function()
		-- Prominent banner (not the quiet status line) so it reads as a
		-- deliberate guard, not a dead button.
		if massHandle and massHandle.flashNotice then
			pcall(massHandle.flashNotice, "Mass Export is open — close it to use the main window.")
		end
	end
	massWidget:GetPropertyChangedSignal("Enabled"):Connect(function()
		if massWidget.Enabled and widget.Enabled then
			widget.Enabled = false
		end
	end)
	task.defer(function()
		if massWidget.Enabled then
			massWidget.Enabled = false
		end
	end)

	-- Frame the camera on a model using an explicit preset's values (not the
	-- live UI state). Defined here (not at file scope) so it doesn't consume a
	-- main-chunk register; reuses the shared orbit math.
	local function frameTarget(model, v)
		local cam = Workspace.CurrentCamera
		if not cam then return end
		local cf = orbitTargetCFrame(model, v)
		cam.CameraType = Enum.CameraType.Scriptable
		cam.CFrame = cf
		cam.FieldOfView = v.fov
	end

	massWidget:GetPropertyChangedSignal("Enabled"):Connect(function()
		if not massWidget.Enabled then return end
		if not massHandle then
			local MassExportUI = require(script:WaitForChild("MassExportUI"))
			massHandle = MassExportUI.create({
				widget = massWidget,
				plugin = plugin,
				ui = UIModule.bind(massWidget),
				getPresets = function() return presets end,
				uploader = uploader,
				library = library,
				Presets = Presets,
				CaptureMath = CaptureMath,
				captureTarget = captureCtl.captureTarget,
				frameTarget = frameTarget,
				staging = require(script:WaitForChild("Staging")),
				openHelper = openConfigureUpload,
			})
		elseif massHandle.onShow then
			pcall(massHandle.onShow)
		end
	end)

	-- Final safety net: if Studio closes mid-batch, put back any model we had
	-- relocated for capture and restore the camera.
	plugin.Unloading:Connect(function()
		if massHandle and massHandle.onClose then pcall(massHandle.onClose) end
	end)
end

-- One-time warning before the first capture: viewport overlays (other plugin
-- widgets, gizmos from non-PixelForge tools, Studio chrome) end up in the
-- screenshot, and PixelForge can't hide those automatically. Dialog UI lives
-- in src/Dialogs.luau; we just gate on the persisted "already shown" flag.
captureButton.MouseButton1Click:Connect(function()
	local captureWarningKey = SETTING_PREFIX .. "CaptureWarningShown"
	local ok, shown = pcall(function() return plugin:GetSetting(captureWarningKey) end)
	if ok and shown then
		task.spawn(captureCtl.run)
	else
		Dialogs.showCaptureWarning(plugin, UI, captureWarningKey, function()
			task.spawn(captureCtl.run)
		end)
	end
end)

-- =====================================================================
-- Upload to Roblox
--
-- The plugin never uploads assets itself; it only POSTs the captured pixels to
-- the local PixelForge Uploader on localhost, which encodes the PNG and performs
-- the Open Cloud upload from the user's own machine. If the Uploader isn't
-- running, point the user at Upload settings. (There is deliberately no
-- in-plugin asset-creation call.)
-- =====================================================================

uploadButton.MouseButton1Click:Connect(function()
	if not state.originalBuffer then
		setStatus("Nothing to upload. Capture first.", true)
		return
	end
	uploadButton.AutoButtonColor = false
	uploadButton.Text = "Uploading..."
	setStatus("Rendering final…")

	task.spawn(function()
		-- Bake edits into a fresh full-resolution buffer. This is the only
		-- place we pay the full-res HSV+outline cost; the live preview worked
		-- on a downsampled buffer for speed.
		local finalBuf, fullW, fullH = editor.buildFullResBuffer()
		if not finalBuf then
			uploadButton.AutoButtonColor = true
			uploadButton.Text = "Upload to Roblox"
			setStatus("Nothing to upload (no captured pixels).", true)
			return
		end

		local model = getSelectedModel()
		local assetName = if model then model.Name else "Icon"

		local function finishUI()
			uploadButton.AutoButtonColor = true
			uploadButton.Text = "Upload to Roblox"
		end

		-- assetId is what the user copies into ImageLabel.Image (the Image
		-- asset id). The upload yields the Image id directly (assetType="Image"),
		-- so decalId is always nil here -- the param is kept only so older
		-- Library entries that stored a separate Decal id still round-trip.
		local function onSuccess(assetId: string, viaLabel: string, decalId: string?)
			finishUI()
			setResult(assetId)
			setStatus(("Uploaded via %s (moderation may take a few minutes)."):format(viaLabel))
			tryClipboard(assetId) -- best-effort; fallback is the Select buttons
			-- Record the upload in the Library so the user can browse / rename
			-- / organize it without going back through the upload flow. Fire-
			-- and-forget: a failure here must not break the upload UX.
			pcall(function() library.addItem(assetId, assetName, nil, decalId) end)
		end

		-- Path 1: the local Uploader. Send the raw pixels; it encodes the PNG
		-- and uploads. Used whenever the Uploader is running.
		if uploader.isRunning() then
			setStatus("Uploading via the PixelForge Uploader…")
			local ok, imageIdOrErr, decalId = uploader.upload(buffer.tostring(finalBuf), {
				width = fullW,
				height = fullH,
				name = assetName,
			})
			if not ok then
				finishUI()
				setStatus("Upload failed: " .. tostring(imageIdOrErr), true)
				return
			end
			onSuccess(imageIdOrErr, "the PixelForge Uploader", decalId)
			return
		end

		-- Not running: the plugin can't upload on its own, so it only ever goes
		-- through the local Uploader. Direct the user to start it (Upload
		-- settings has the one-line command + a live "is it running?" check).
		finishUI()
		setStatus("Start the PixelForge Uploader to upload (see Upload settings below), then try again.", true)
	end)
end)

-- =====================================================================
-- Save PNG (the small icon button beside Upload)
--
-- One button, two paths picked by whether the Uploader is running:
--   * running     -> POST the pixels to /save; the server writes a clean PNG.
--   * not running -> auto-fall back to the in-Studio Export Selection route
--                    (ExportObj builds a textured MeshPart the user exports).
-- The first time the fallback runs, the dialog explains the Uploader's
-- advantages plus the manual steps; after that it just shows the steps.
-- =====================================================================

savePngButton.MouseButton1Click:Connect(function()
	if not state.originalBuffer then
		setStatus("Nothing to save. Capture first.", true)
		return
	end

	savePngButton.AutoButtonColor = false
	setStatus("Rendering final…")

	task.spawn(function()
		local function finishUI()
			savePngButton.AutoButtonColor = true
		end

		local finalBuf, fullW, fullH = editor.buildFullResBuffer()
		if not finalBuf then
			finishUI()
			setStatus("Nothing to save (no captured pixels).", true)
			return
		end

		local model = getSelectedModel()
		local assetName = if model then model.Name else "Icon"

		-- Path 1: Uploader running -> save a clean PNG via the server.
		if uploader.isRunning() then
			local ok, pathOrErr = uploader.save(buffer.tostring(finalBuf), {
				width = fullW,
				height = fullH,
				name = assetName,
			})
			finishUI()
			if not ok then
				setStatus("Save failed: " .. tostring(pathOrErr), true)
				return
			end
			setStatus("Saved PNG to " .. tostring(pathOrErr))
			return
		end

		-- Path 2: no server -> build the export object for the manual route.
		local ok, err = pcall(function()
			return exportObj.export(finalBuf, fullW, fullH, assetName)
		end)
		finishUI()
		if not ok then
			setStatus("Couldn't prepare the export: " .. tostring(err), true)
			return
		end

		-- Show the Uploader-advantages banner only the first time.
		local noticeKey = SETTING_PREFIX .. "NoServerNoticeShown"
		local _, seen = pcall(function() return plugin:GetSetting(noticeKey) end)
		local firstRun = not seen
		pcall(function() plugin:SetSetting(noticeKey, true) end)

		setStatus("No Uploader running. See the window to save as a file.")
		Dialogs.showManualExport(plugin, UI, {
			firstRun = firstRun,
			onRemove = function() exportObj.clear() end,
			onUseUploader = function()
				if openConfigureUpload then openConfigureUpload() end
			end,
		})
	end)
end)

-- =====================================================================
-- Session reset
--
-- Closing the widget is treated as "end of session": every piece of in-memory
-- state, every cached EditableImage, and every persisted UI setting is
-- thrown away so the next time the user opens the plugin it behaves like a
-- fresh install. The single exception is user-authored data: saved presets
-- and the first-run dialog flags are preserved.
-- =====================================================================

editor.resetSession = function()
	-- Persisted-setting keys wiped here. Keep this list in sync with
	-- saveSettings (we are intentionally not wiping `presets`,
	-- `WelcomeShown`, or `CaptureWarningShown`). Defined inside the
	-- function rather than at file scope to spare a main-chunk local slot.
	local RESET_SETTING_KEYS = {
		"iconWidth", "iconHeight", "fov", "orbitYaw", "orbitPitch",
		"orbitDistance", "panX", "panY", "centerMode", "aspectRatio",
		"backgroundMode", "keyA", "keyB", "solidBg",
	}

	-- 0. Remove any leftover manual-export object so it never gets saved into
	-- the user's place (it lives in ServerStorage).
	pcall(function() exportObj.clear() end)

	-- 1. Drop the captured pixel buffers and the EditableImages backing the
	-- preview so a stale image can't come back if the user reopens.
	if state.previewEditableImage then
		pcall(function() state.previewEditableImage:Destroy() end)
		state.previewEditableImage = nil
	end
	if state.fullEditableImage then
		pcall(function() state.fullEditableImage:Destroy() end)
		state.fullEditableImage = nil
	end
	state.originalBuffer = nil
	state.previewBuffer = nil
	state.originalWidth = 0
	state.originalHeight = 0
	state.previewWidth = 0
	state.previewHeight = 0

	-- 2. Reset every user-tweakable value back to its compile-time default.
	state.iconWidth = DEFAULT_ICON_SIZE
	state.iconHeight = DEFAULT_ICON_SIZE
	state.aspectRatio = "1:1"
	state.fov = DEFAULT_FOV
	state.orbitYaw = DEFAULT_ORBIT_YAW
	state.orbitPitch = DEFAULT_ORBIT_PITCH
	state.orbitDistance = DEFAULT_ORBIT_DISTANCE
	state.panX = DEFAULT_PAN_X
	state.panY = DEFAULT_PAN_Y
	state.centerMode = "Model"
	state.centerCustomPart = nil
	state.backgroundMode = "Transparent"
	state.keyA = DEFAULT_KEY_A
	state.keyB = DEFAULT_KEY_B
	state.solidBg = DEFAULT_SOLID_BG
	state.hueShift = 0
	state.saturation = 0
	state.brightness = 0
	state.contrast = 0
	state.outlineThickness = 0
	state.outlineColor = Color3.fromRGB(0, 0, 0)
	state.outlineOpacity = 1.0

	-- 3. Resync UI controls without firing onChange (state is already where
	-- we want it). pcall around the slider table accesses so a half-built
	-- UI (extremely rare, plugin script error mid-build) can't block reset.
	pcall(function()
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
		if customRow then customRow.Visible = (state.centerMode == "Custom") end
		updateCustomLabel()
		setKeyA(state.keyA, true)
		setKeyB(state.keyB, true)
		setSolid(state.solidBg, true)
		editor.hueSlider.setValue(0, false)
		editor.satSlider.setValue(0, false)
		editor.brSlider.setValue(0, false)
		editor.ctSlider.setValue(0, false)
		editor.outlineWidthSlider.setValue(0, false)
		editor.outlineOpSlider.setValue(1, false)
		editor.setOutlineColor(state.outlineColor, true)
		refreshButtonStates()
		overlay.refresh()
	end)

	-- 4. Clear the post-capture surface area: editor section collapses away,
	-- the preview image goes blank, the upload button greys out, and any
	-- previously-uploaded asset id is forgotten.
	editor.section.Visible = false
	previewImage.ImageContent = Content.none
	uploadButton.AutoButtonColor = false
	uploadButton.TextTransparency = 0.5
	currentAssetId = ""
	idBox.Text = ""
	resultSection.Visible = false

	-- 5. Wipe persisted plugin settings (presets and onboarding flags survive).
	for _, k in RESET_SETTING_KEYS do
		pcall(function() plugin:SetSetting(SETTING_PREFIX .. k, nil) end)
	end

	setStatus("Ready. Select a model and click 'Center camera on selection'.")
end

-- =====================================================================
-- Cleanup
-- =====================================================================

plugin.Unloading:Connect(function()
	-- Final safety net: undo any live Studio modifications. Covers Studio
	-- close, plugin uninstall/update, and any other reason we get unloaded.
	pcall(studio.restore)
	if overlay then overlay.destroy() end
	-- Remove any leftover manual-export object so it isn't saved into the place.
	pcall(function() exportObj.clear() end)
	-- Destroy the EditableImages but don't run a full resetSession here: it
	-- would wipe settings on every Studio close, which would also throw away
	-- any state from sessions where the user never explicitly closed the
	-- widget. The user-driven close path already handles that case.
	if state.previewEditableImage then
		pcall(function() state.previewEditableImage:Destroy() end)
	end
	if state.fullEditableImage then
		pcall(function() state.fullEditableImage:Destroy() end)
	end
end)

-- =====================================================================
-- First-run welcome dialog + post-update changelog (UI in src/Dialogs.luau).
--
-- Two gates, mutually exclusive: a brand-new install gets the welcome and no
-- changelog (we don't want to dump release notes on someone seeing the plugin
-- for the first time); an existing install whose stored version differs from
-- Changelog.VERSION gets the changelog popup describing what shipped since.
--
-- "Existing install" includes pre-versioning installs where LastSeenVersion is
-- absent but WelcomeShown is set — for those we treat the missing key as
-- "anything older than current" and `entriesSince(nil)` returns the full list
-- (which today is just the current entry, so the user sees this release's
-- notes only, not a confusing empty dialog).
-- =====================================================================

do
	local welcomeKey = SETTING_PREFIX .. "WelcomeShown"
	local versionKey = SETTING_PREFIX .. "LastSeenVersion"
	local okWelcome, welcomeShown = pcall(function() return plugin:GetSetting(welcomeKey) end)
	local okVer, lastSeen = pcall(function() return plugin:GetSetting(versionKey) end)

	if not okWelcome or not welcomeShown then
		-- First install. Record the welcome flag and the current version so
		-- the very next minor release triggers the changelog dialog cleanly.
		pcall(function() plugin:SetSetting(welcomeKey, true) end)
		pcall(function() plugin:SetSetting(versionKey, Changelog.VERSION) end)
		task.delay(0.5, function()
			pcall(function()
				Dialogs.showWelcome(plugin, UI, {
					onConfigureUpload = openConfigureUpload,
				})
			end)
		end)
	elseif (not okVer) or type(lastSeen) ~= "string" or lastSeen ~= Changelog.VERSION then
		local previous: string? = if type(lastSeen) == "string" then lastSeen else nil
		local entries = Changelog.entriesSince(previous)
		pcall(function() plugin:SetSetting(versionKey, Changelog.VERSION) end)
		if #entries > 0 then
			task.delay(0.5, function()
				pcall(function() Dialogs.showChangelog(plugin, UI, entries, Changelog.VERSION) end)
			end)
		end
	end
end

setStatus("Ready. Select a model and click 'Center camera on selection'.")
