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

-- Guard against being run as a normal Script instead of as an installed plugin.
-- If someone drops the built .rbxmx into the game tree (e.g. Workspace or a
-- Backpack) it runs with no `plugin` handle, so every plugin: call below would
-- error confusingly. Bail with one clear message instead. This is the right
-- install path: the .rbxmx goes in the Plugins folder, not inside the game.
if not plugin then
	warn("PixelForge is a Studio plugin. Put the .rbxmx in your Plugins folder, do not place it inside your game.")
	return
end

local AssetService = game:GetService("AssetService")
local HttpService = game:GetService("HttpService")
local Selection = game:GetService("Selection")
local Lighting = game:GetService("Lighting")
local Workspace = game:GetService("Workspace")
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
local DEFAULT_ORBIT_ROLL = 0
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
	orbitRoll = DEFAULT_ORBIT_ROLL,
	orbitDistance = DEFAULT_ORBIT_DISTANCE,
	panX = DEFAULT_PAN_X,
	panY = DEFAULT_PAN_Y,
	-- "Model" / "PrimaryPart" / "Custom". Custom uses centerCustomPart (in
	-- memory only; Instance refs can't survive across sessions).
	centerMode = "Model",
	centerCustomPart = nil :: BasePart?,
	-- "Selected model" (frame + capture the selected Model/Part) or "Whole view"
	-- (capture whatever the Studio camera shows, no subject, no chroma).
	captureSource = "Selected model",
	backgroundMode = "Transparent", -- or "Solid"
	solidBg = DEFAULT_SOLID_BG,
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
	-- Layered under-effects (2.0): outer glow, drop shadow, background fill.
	-- All render-time, non-destructive, preset-persisted like the params above.
	glowSize = 0,
	glowOpacity = 0.6,
	glowColor = Color3.fromRGB(255, 220, 120),
	shadowOffset = 0,
	shadowOpacity = 0.5,
	bgFill = "None", -- "None" / "Color" / "Gradient"
	bgColor1 = Color3.fromRGB(60, 60, 70),
	bgColor2 = Color3.fromRGB(20, 20, 28),
	originalBuffer = nil :: buffer?,
	originalWidth = 0,
	originalHeight = 0,
	-- Name of the target at CAPTURE time; Upload/Save name the asset from this
	-- (never from the live selection, which may have changed since).
	capturedName = nil :: string?,
	-- Async re-entrancy guards for the Upload / Save PNG buttons.
	uploadBusy = false,
	saveBusy = false,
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

-- Legacy persisted UI state is intentionally not loaded or saved anymore (the
-- old loadSettings/saveSettings pair is gone). The live session survives a dock
-- close in memory; explicit Start over returns to defaults and also wipes the
-- legacy backing keys. Saved presets are still loaded: user-authored data.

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
-- Opens docked on the LEFT by default (only sets the FIRST-open state; Studio
-- remembers wherever the user drags it afterwards). The floating size/min still
-- apply if the user floats it.
--
-- Left-docked DockWidgetPluginGuis used to intermittently fail to render their
-- pane on the first enable in a session (the "click 3 times" bug). The defensive
-- boot reset below (task.defer Enabled = false) plus OverrideEnabledRestore
-- (3rd arg = true) resync the toolbar button with the widget so the first click
-- opens cleanly, which is what keeps Left reliable here.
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

-- Shared UI/session hooks are declared before the widget lifecycle handlers so
-- close/reopen can preserve work. Subsystems fill this table as they are built.
local editor: any = {}

-- Batch Export (its own dock, created later) and the main dock both drive the
-- Studio camera + capture pipeline, so they must never be open at once or they
-- fight over the camera. Both are reassigned in the Batch Export do-block;
-- `notifyMassBusy` shows a hint in the Batch Export status bar (the visible
-- one, since the main dock is closed) so a silently-ignored click isn't alarming.
local massExportActive: () -> boolean = function() return false end
local notifyMassBusy: () -> () = function() end

-- The toggle click + Enabled handler live together in this `do ... end` block so
-- the `userReady` guard (and `hasBeenOpened`) stay out of the main chunk's local
-- register count (we are right up against Luau's 200-local limit).
--
-- The "click 2-3 times before it shows" bug: Studio restores the previous
-- session's dock layout ASYNCHRONOUSLY and flips `Enabled = true` a frame or two
-- after we run, parking the widget hidden while the toolbar button reads active.
-- The user's first click then just toggles that phantom-true to false, so it
-- takes another click to actually show. A deferred `Enabled = false` loses the
-- race. Fix: until the user's FIRST real toolbar click, veto every enable so the
-- widget is guaranteed closed; the first click then opens it in one go.
--
-- `hasBeenOpened` separately distinguishes a real user close (which resets the
-- session) from these forced closes.
do
	local hasBeenOpened = false
	local userReady = false
	-- True only during the launch-time pane prime (see below): the handler must
	-- ignore that synthetic enable/disable so it does not snapshot or reset.
	local priming = true

	widget:GetPropertyChangedSignal("Enabled"):Connect(function()
		if priming then return end
		if not userReady and widget.Enabled then
			widget.Enabled = false
			return
		end
		toggleButton:SetActive(widget.Enabled)
		if widget.Enabled then
			hasBeenOpened = true
			studio.take()
			if editor.resumeCamera then task.defer(editor.resumeCamera) end
		else
			-- Closing is a pause, not a destructive action. Restore Studio's
			-- camera immediately but keep the capture, edits, and framing in memory
			-- so reopening the dock resumes exactly where the user left off.
			if editor.rememberCamera then editor.rememberCamera() end
			if editor.cancelCameraTween then editor.cancelCameraTween() end
			studio.restore()
			if hasBeenOpened then hasBeenOpened = false end
		end
	end)

	-- Prime the left-docked pane at launch. Left-docked widgets that start a
	-- session closed (the user closed them before quitting) often render nothing
	-- on the first enable, needing 2-3 clicks. Briefly enabling the widget forces
	-- Studio to build the pane now; the deferred disable runs before the first
	-- frame is drawn, so there is no visible flash, and `priming` keeps the main
	-- handler from reacting. The userReady veto then guards the async restore.
	widget.Enabled = true
	task.defer(function()
		widget.Enabled = false
		priming = false
	end)

	toggleButton.Click:Connect(function()
		userReady = true
		-- Capture is editor-only, so the main dock is useless during a playtest.
		-- Keep it shut (the Heartbeat guard below also closes it if Studio reopens
		-- it on play). The Library dock is left alone; browsing works while playing.
		if RunService:IsRunning() then
			return
		end
		-- While Batch Export owns the camera, the main dock stays shut (open it by
		-- closing Batch Export first). Avoids the two clobbering each other.
		if massExportActive() then
			notifyMassBusy()
			return
		end
		widget.Enabled = not widget.Enabled
	end)
end

-- Capture is editor-only (Roblox blocks reading the screen at runtime), so keep
-- the main dock shut during a playtest. This catches the case the toolbar click
-- guard cannot: Studio restoring the dock when entering Play. The check
-- short-circuits in edit mode, and once closed it stays closed (the next frame
-- sees Enabled = false and does nothing). The Library dock is intentionally left
-- usable while playing.
RunService.Heartbeat:Connect(function()
	if RunService:IsRunning() and widget.Enabled then
		widget.Enabled = false
	end
end)

-- =====================================================================
-- UI primitives (provided by the UI module; bound to `widget` so makeSlider
-- can read the mouse position via PluginGui:GetRelativeMousePosition()).
-- =====================================================================

local UI = UIModule.bind(widget)
local Theme = UIModule.Theme
local corner = UI.corner
local stroke = UI.stroke
local makeLabel = UI.makeLabel
local makeButton = UI.makeButton
local addLeftIcon = UI.addLeftIcon
local makeTextBox = UI.makeTextBox
local makeSection = UI.makeSection
local makeSlider = UI.makeSlider
local makeDropdown = UI.makeDropdown

-- =====================================================================
-- Build widget UI
-- =====================================================================

local root = Instance.new("Frame")
root.BorderSizePixel = 0
root.Size = UDim2.fromScale(1, 1)
Theme.apply(root, { BackgroundColor3 = "MainBackground" })
root.Parent = widget

-- Single-page dock (the PhotoBooth model, adopted in the 2.0 redesign): the
-- VIEWPORT is where you frame and shoot (crop grips + action bar); the dock is
-- ONE scroll surface ordered by workflow — pinned preview on top, then
-- actions, then setup, then editing, then presets. The old three-tab layout
-- forced setup/result ping-pong on every iteration and hid capture-time
-- inputs on the results page.
--
-- `TAB_BAR_H = 0` and the three page aliases below are the minimal-diff
-- mechanism: hundreds of `Parent = tabSetup/tabCapture/tabPresets` sites and
-- the pinned-preview offset math keep working unchanged, all landing on the
-- single page; explicit LayoutOrders sequence the sections.
local TAB_BAR_H = 0
local STATUS_BAR_H = 44

local function makeTabPage(): ScrollingFrame
	local s = Instance.new("ScrollingFrame")
	s.BackgroundTransparency = 1
	s.Position = UDim2.new(0, 0, 0, TAB_BAR_H)
	s.Size = UDim2.new(1, 0, 1, -TAB_BAR_H - STATUS_BAR_H)
	s.CanvasSize = UDim2.new()
	s.AutomaticCanvasSize = Enum.AutomaticSize.Y
	s.ScrollBarThickness = 6
	Theme.apply(s, { ScrollBarImageColor3 = "ScrollBar" })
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
local tabCapture = tabSetup
local tabPresets = tabSetup

-- Single page: tab navigation is gone. Kept as a no-op so the capture/upload
-- flows that used to jump tabs need no changes.
local function setActiveTab(_which: string) end
setActiveTab("Setup")

-- Persistent status bar pinned to the bottom of the dock.
local statusBar = Instance.new("Frame")
statusBar.AnchorPoint = Vector2.new(0, 1)
statusBar.Position = UDim2.new(0, 0, 1, 0)
statusBar.Size = UDim2.new(1, 0, 0, STATUS_BAR_H)
statusBar.BorderSizePixel = 0
Theme.apply(statusBar, { BackgroundColor3 = "Titlebar" })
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
local presetsSection = makeSection("Presets", tabPresets, 30)

-- Selection section
-- Forward-declared so the capture-source cycle's onChange (built here) can call
-- it, even though its body is defined later next to getSelectedModel. Declared
-- here rather than added as a new local so the main-chunk register count is
-- unchanged (the later definition drops its own `local`).
local refreshSelectionLabel: () -> ()

local selSection = makeSection("Selection", tabSetup, 10)
-- The capture-mode segmented control (Selected model / Whole view) is built
-- LATE, in a do-block after the camera section + framing function exist, so its
-- handler can show/hide them and trigger a fit without forward declarations or
-- extra main-chunk locals. It parents into selSection with LayoutOrder 0 so it
-- sits above this label.
local selectionLabel = makeLabel("(nothing selected)", selSection)
selectionLabel.LayoutOrder = 1
selectionLabel.TextColor3 = Color3.fromRGB(180, 180, 190)
-- Long model names get an ellipsis instead of clipping mid-word.
selectionLabel.TextTruncate = Enum.TextTruncate.AtEnd

-- Size section
local sizeSection = makeSection("Icon size", tabSetup, 11)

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
xSep.TextColor3 = Theme.color("MainText")
xSep.Font = Theme.FONT
xSep.TextSize = 14
xSep.Text = "×"
xSep.Size = UDim2.new(0, 18, 0, 26)
xSep.Position = UDim2.new(0, 80, 0, 0)
xSep.Parent = sizeRow
heightBox = makeTextBox(tostring(state.iconHeight), sizeRow, 76)
heightBox.Position = UDim2.new(0, 100, 0, 0)

local pxHint = Instance.new("TextLabel")
pxHint.BackgroundTransparency = 1
pxHint.TextColor3 = Theme.color("DimText")
pxHint.Font = Theme.FONT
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
	btn.BackgroundColor3 = Theme.color("Border")
	btn.BorderSizePixel = 0
	btn.TextColor3 = Theme.color("MainText")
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

aspectCycle = makeDropdown(sizeSection, {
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

-- Camera section: FOV plus orbit (yaw/pitch/roll/distance) around the model.
-- Forward declarations so frameCameraOnSelection (later) can sync visuals.
-- Keep the controls in one table so adding Roll does not spend another main-
-- chunk local register (this script sits at Luau's 200-local ceiling).
local cameraSliders = {}
local applyOrbit: () -> ()

-- Angular step (deg) that produces ~STEP_SCREEN_FRACTION of viewport movement
-- at the current FOV. Narrow FOV → smaller step (so a ±click doesn't sweep
-- the model across the screen); wide FOV → larger step.
local function fovStepDegrees(): number
	return math.deg(STEP_SCREEN_FRACTION * 2 * math.tan(math.rad(state.fov) / 2))
end
local cameraSection = makeSection("Camera", tabSetup, 13)

-- Keep the common path calm: FOV, the viewport handles, and one-click framing
-- are enough for most icons. Numeric orbit/target controls remain available in
-- a collapsed Advanced camera group for precise or repeatable work.
do
	-- Same chevron affordance as the Adjust section header, so every collapse
	-- in the plugin reads identically.
	local toggle = makeButton("▶ Advanced camera", cameraSection)
	toggle.LayoutOrder = 5
	toggle.Size = UDim2.new(1, 0, 0, 28)
	toggle.TextSize = 12
	toggle.TextXAlignment = Enum.TextXAlignment.Left
	toggle.BackgroundColor3 = Theme.color("Button")
	local advanced = Instance.new("Frame")
	advanced.Name = "AdvancedCamera"
	advanced.BackgroundTransparency = 1
	advanced.Size = UDim2.new(1, 0, 0, 0)
	advanced.AutomaticSize = Enum.AutomaticSize.Y
	advanced.LayoutOrder = 6
	advanced.Visible = false
	advanced.Parent = cameraSection
	local list = Instance.new("UIListLayout")
	list.Padding = UDim.new(0, 8)
	list.SortOrder = Enum.SortOrder.LayoutOrder
	list.Parent = advanced
	cameraSliders.advanced = advanced
	cameraSliders.advancedToggle = toggle
	toggle.MouseButton1Click:Connect(function()
		advanced.Visible = not advanced.Visible
		toggle.Text = if advanced.Visible then "▼ Advanced camera" else "▶ Advanced camera"
	end)
end

-- Framing target: what point in the world the camera centers on.
local customRow
local customLabel
local function updateCustomLabel()
	local p = state.centerCustomPart
	if customLabel then
		customLabel.Text = if p and p.Parent then "Custom part: " .. p.Name else "Custom part: (none, pick one)"
	end
end

local targetCycle = makeDropdown(cameraSliders.advanced, {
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
customRow.Parent = cameraSliders.advanced

customLabel = Instance.new("TextLabel")
customLabel.BackgroundTransparency = 1
customLabel.Font = Theme.FONT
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

cameraSliders.fov = makeSlider(cameraSection, {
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
-- The 90% flow leads the section: pick a view, hit Center, done. The lens
-- (FOV) comes after; numbers live under the Advanced disclosure.
cameraSliders.fov.frame.LayoutOrder = 3
cameraSliders.yaw = makeSlider(cameraSliders.advanced, {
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
cameraSliders.pitch = makeSlider(cameraSliders.advanced, {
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
cameraSliders.roll = makeSlider(cameraSliders.advanced, {
	label = "Roll",
	min = ORBIT_YAW_MIN,
	max = ORBIT_YAW_MAX,
	default = state.orbitRoll,
	format = function(v) return string.format("%.1f°", v) end,
	step = 1,
	onChange = function(v)
		state.orbitRoll = v
		if applyOrbit then applyOrbit() end
	end,
})
cameraSliders.distance = makeSlider(cameraSliders.advanced, {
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
cameraSliders.panX = makeSlider(cameraSliders.advanced, {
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
cameraSliders.panY = makeSlider(cameraSliders.advanced, {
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
centerButton.LayoutOrder = 2
addLeftIcon(centerButton, "127849871856182", { size = 16, leftInset = 10 })

local fovHint = Instance.new("TextLabel")
fovHint.BackgroundTransparency = 1
fovHint.TextColor3 = Theme.color("DimText")
fovHint.Font = Theme.FONT
fovHint.TextSize = 11
fovHint.TextXAlignment = Enum.TextXAlignment.Left
fovHint.TextWrapped = true
fovHint.Text = "Drag the crop handles in the viewport to orbit, pan, and zoom. Open Advanced camera for exact numeric control."
fovHint.Size = UDim2.new(1, 0, 0, 32)
fovHint.LayoutOrder = 4
fovHint.Parent = cameraSection

-- Background mode section
-- Background is a CAPTURE-TIME input (it decides how the shot is matted), so
-- it lives with the framing controls. It used to sit on the results tab,
-- where toggling it did nothing until a retake — the clearest IA inversion
-- flagged by the 2.0 review.
local bgSection = makeSection("Background", tabSetup, 12)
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
	lbl.TextColor3 = Theme.color("MainText")
	lbl.Font = Theme.FONT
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
	stroke(swatch, Theme.color("ScrollBar"), 1)
	swatch.Parent = row

	local hint = Instance.new("TextLabel")
	hint.BackgroundTransparency = 1
	hint.TextColor3 = Theme.color("DimText")
	hint.Font = Theme.FONT
	hint.TextSize = 11
	hint.TextXAlignment = Enum.TextXAlignment.Left
	hint.Text = "(click swatch to pick)"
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

	-- Click swatch → HSV picker popup (live updates while dragging). The old
	-- behaviour cycled 8 preset colours blind; those presets survive as the
	-- picker's quick-swatch row.
	swatch.MouseButton1Click:Connect(function()
		UI.makeColorPicker({
			initial = current,
			palette = COLOR_PRESETS,
			onChange = function(c) setCurrent(c) end,
		})
	end)

	local function read(): Color3
		return current
	end
	return read, setCurrent, row
end

-- Only the Solid background colour needs a picker, and only in Solid mode (the
-- row is shown/hidden by refreshButtonStates).
local readSolid, setSolid, solidColorRow = colorRow(bgSection, "Color", state.solidBg, function(c) state.solidBg = c end)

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

do
	-- Adjust section card. Built here (right after `colorRow` is in scope,
	-- since the outline control reuses it) but hidden until the first
	-- capture. Sits below the Preview card in the dock via LayoutOrder = 4.
	-- LayoutOrder 2: Adjust sits above the Capture button (just under Background),
	-- so the post-capture sliders are right under the pinned preview.
	local adjustSection = makeSection("Adjust color", tabCapture, 20)
	-- Outline/glow/shadow/background live in their own collapsed section so the
	-- editing area reads as two small groups instead of one 14-row wall.
	local fxSection = makeSection("Effects", tabCapture, 21)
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

		local needsBleed = false
		local scaledRadius = math.floor(state.outlineThickness * outlineScale + 0.5)
		if state.outlineThickness > 0 and scaledRadius < 1 then scaledRadius = 1 end
		if scaledRadius > 0 and state.outlineOpacity > 0 then
			working = CaptureMath.applyOutline(working, w, h, scaledRadius, state.outlineColor, state.outlineOpacity)
			needsBleed = true
		end

		-- Layered under-effects: glow / shadow / background fill. Radii scale
		-- with the preview like the outline so both renders frame identically.
		local wantGlow = state.glowSize > 0 and state.glowOpacity > 0
		local wantShadow = state.shadowOffset > 0 and state.shadowOpacity > 0
		local wantBg = state.bgFill ~= "None"
		if wantGlow or wantShadow or wantBg then
			local c1, c2, gc = state.bgColor1, state.bgColor2, state.glowColor
			working = CaptureMath.applyEffects(working, w, h, {
				glowRadius = math.max(if wantGlow then 1 else 0, math.floor(state.glowSize * outlineScale + 0.5)),
				glowOpacity = if wantGlow then state.glowOpacity else 0,
				glowR = gc.R * 255, glowG = gc.G * 255, glowB = gc.B * 255,
				shadowOffset = math.max(if wantShadow then 1 else 0, math.floor(state.shadowOffset * outlineScale + 0.5)),
				shadowOpacity = if wantShadow then state.shadowOpacity else 0,
				bgMode = state.bgFill,
				bgR = c1.R * 255, bgG = c1.G * 255, bgB = c1.B * 255,
				bg2R = c2.R * 255, bg2G = c2.G * 255, bg2B = c2.B * 255,
			})
			needsBleed = true
		end

		if needsBleed then
			-- applyOutline/applyEffects zero fully-transparent RGB, undoing the
			-- capture-time alpha bleed; re-flood so the exported icon keeps clean
			-- edges. Cheap at preview res (≤128²); a one-shot at full res.
			return CaptureMath.bleedAlpha(working, w, h)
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

	local outlineWidthSlider = makeSlider(fxSection, {
		label = "Outline width",
		min = 0, max = 16, default = state.outlineThickness,
		step = 1,
		suffix = "px",
		onChange = function(v) state.outlineThickness = math.floor(v + 0.5); requestEditRender() end,
	})
	local outlineOpSlider = makeSlider(fxSection, {
		label = "Outline opacity",
		min = 0, max = 1, default = state.outlineOpacity,
		step = 0.01,
		format = function(v) return string.format("%.2f", v) end,
		onChange = function(v) state.outlineOpacity = v; requestEditRender() end,
	})
	local _readOutlineColor, setOutlineColor = colorRow(fxSection, "Outline", state.outlineColor, function(c)
		state.outlineColor = c
		requestEditRender()
	end)

	-- Layered under-effects: outer glow, drop shadow, background fill. All
	-- render-time and preset-persisted, like the sliders above.
	local fxDivider = Instance.new("Frame")
	fxDivider.BackgroundColor3 = Theme.color("Border")
	fxDivider.BorderSizePixel = 0
	fxDivider.Size = UDim2.new(1, 0, 0, 1)
	fxDivider.Parent = fxSection

	local glowSizeSlider = makeSlider(fxSection, {
		label = "Glow size",
		min = 0, max = 32, default = state.glowSize,
		step = 1,
		suffix = "px",
		onChange = function(v) state.glowSize = math.floor(v + 0.5); requestEditRender() end,
	})
	local glowOpSlider = makeSlider(fxSection, {
		label = "Glow opacity",
		min = 0, max = 1, default = state.glowOpacity,
		step = 0.05,
		format = function(v) return string.format("%.2f", v) end,
		onChange = function(v) state.glowOpacity = v; requestEditRender() end,
	})
	local _readGlowColor, setGlowColor = colorRow(fxSection, "Glow", state.glowColor, function(c)
		state.glowColor = c
		requestEditRender()
	end)
	local shadowOffSlider = makeSlider(fxSection, {
		label = "Shadow offset",
		min = 0, max = 32, default = state.shadowOffset,
		step = 1,
		suffix = "px",
		onChange = function(v) state.shadowOffset = math.floor(v + 0.5); requestEditRender() end,
	})
	local shadowOpSlider = makeSlider(fxSection, {
		label = "Shadow opacity",
		min = 0, max = 1, default = state.shadowOpacity,
		step = 0.05,
		format = function(v) return string.format("%.2f", v) end,
		onChange = function(v) state.shadowOpacity = v; requestEditRender() end,
	})
	local bgFillDropdown = UI.makeDropdown(fxSection, {
		label = "Background",
		options = { "None", "Color", "Gradient" },
		default = state.bgFill,
		onChange = function(v)
			state.bgFill = v
			if editor.refreshBgFillRows then editor.refreshBgFillRows() end
			requestEditRender()
		end,
	})
	local _readBg1, setBgColor1, bg1Row = colorRow(fxSection, "Top", state.bgColor1, function(c)
		state.bgColor1 = c
		requestEditRender()
	end)
	local _readBg2, setBgColor2, bg2Row = colorRow(fxSection, "Bottom", state.bgColor2, function(c)
		state.bgColor2 = c
		requestEditRender()
	end)
	-- Gated on the Effects section being expanded: the collapse hides every
	-- child, and a later refresh must not resurrect the bg rows inside a
	-- collapsed section.
	local fxOpen = false
	editor.refreshBgFillRows = function()
		bg1Row.Visible = fxOpen and state.bgFill ~= "None"
		bg2Row.Visible = fxOpen and state.bgFill == "Gradient"
	end
	editor.refreshBgFillRows()

	editor.hueSlider = hueSlider
	editor.satSlider = satSlider
	editor.brSlider = brSlider
	editor.ctSlider = ctSlider
	editor.outlineWidthSlider = outlineWidthSlider
	editor.outlineOpSlider = outlineOpSlider
	editor.setOutlineColor = setOutlineColor
	editor.glowSizeSlider = glowSizeSlider
	editor.glowOpSlider = glowOpSlider
	editor.setGlowColor = setGlowColor
	editor.shadowOffSlider = shadowOffSlider
	editor.shadowOpSlider = shadowOpSlider
	editor.bgFillDropdown = bgFillDropdown
	editor.setBgColor1 = setBgColor1
	editor.setBgColor2 = setBgColor2

	-- One resync for every effects control from state, shared by preset apply
	-- and session reset (silent: state is already written).
	editor.syncEffectsFromState = function()
		glowSizeSlider.setValue(state.glowSize, false)
		glowOpSlider.setValue(state.glowOpacity, false)
		setGlowColor(state.glowColor, true)
		shadowOffSlider.setValue(state.shadowOffset, false)
		shadowOpSlider.setValue(state.shadowOpacity, false)
		bgFillDropdown.setValue(state.bgFill, false)
		setBgColor1(state.bgColor1, true)
		setBgColor2(state.bgColor2, true)
		editor.refreshBgFillRows()
	end

	local resetEditsBtn = makeButton("Reset adjustments", adjustSection)
	resetEditsBtn.Size = UDim2.new(1, 0, 0, 28)
	resetEditsBtn.TextSize = 13
	resetEditsBtn.MouseButton1Click:Connect(function()
		state.hueShift = 0
		state.saturation = 0
		state.brightness = 0
		state.contrast = 0
		state.outlineThickness = 0
		state.outlineOpacity = 1.0
		state.outlineColor = Color3.fromRGB(0, 0, 0)
		state.glowSize = 0
		state.glowOpacity = 0.6
		state.glowColor = Color3.fromRGB(255, 220, 120)
		state.shadowOffset = 0
		state.shadowOpacity = 0.5
		state.bgFill = "None"
		hueSlider.setValue(0, false)
		satSlider.setValue(0, false)
		brSlider.setValue(0, false)
		ctSlider.setValue(0, false)
		outlineWidthSlider.setValue(0, false)
		outlineOpSlider.setValue(1, false)
		setOutlineColor(state.outlineColor, true)
		glowSizeSlider.setValue(0, false)
		glowOpSlider.setValue(0.6, false)
		setGlowColor(state.glowColor, true)
		shadowOffSlider.setValue(0, false)
		shadowOpSlider.setValue(0.5, false)
		bgFillDropdown.setValue("None", false)
		editor.refreshBgFillRows()
		requestEditRender()
	end)

	-- Collapsible sections: clicking a header toggles visibility of every
	-- non-header child (UIListLayout already skips invisible children, so the
	-- frame auto-shrinks to just the header). Both groups default collapsed so
	-- Upload sits close to Preview; the user opts into editing by expanding.
	local function makeCollapsible(section: Frame, titleText: string, onToggle: ((boolean) -> ())?): (boolean) -> ()
		local header = section:FindFirstChildOfClass("TextLabel")
		local expanded = false
		local function setExpanded(v: boolean)
			expanded = v
			if header then
				-- Full-size triangles (▼ ▶): the small variants (▾ ▸) render as
				-- a tofu square in some font sets.
				header.Text = (if v then "▼ " else "▶ ") .. titleText
			end
			for _, c in section:GetChildren() do
				if c ~= header and c:IsA("GuiObject") then
					c.Visible = v
				end
			end
			if onToggle then onToggle(v) end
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
		return setExpanded
	end
	local setColorExpanded = makeCollapsible(adjustSection, "Adjust color")
	local setFxExpanded = makeCollapsible(fxSection, "Effects", function(v)
		-- The blanket child-visibility toggle above would show the bg colour
		-- rows even in "None" mode; re-apply the real rule after every toggle.
		fxOpen = v
		editor.refreshBgFillRows()
	end)
	editor.setAdjustExpanded = function(v: boolean)
		setColorExpanded(v)
		setFxExpanded(v)
	end
end

-- THE capture button: the single primary action of the dock, first thing
-- under the pinned preview (the viewport action bar triggers the same flow).
-- It doubles as Retake after a shot; the old separate "Ready" quick-capture
-- section and duplicate Retake button are gone.
local captureButton = makeButton("Capture", tabCapture)
captureButton.LayoutOrder = 1
captureButton.Size = UDim2.new(1, 0, 0, 44)
captureButton.TextSize = 16
captureButton.BackgroundColor3 = Theme.color("Accent")
captureButton.TextColor3 = Theme.color("AccentText")
Theme.apply(captureButton, { BackgroundColor3 = "Accent", TextColor3 = "AccentText" })
addLeftIcon(captureButton, "128491199435496", { size = 20, leftInset = 12 })

-- Preview: PINNED to the top of the Capture tab so it stays on screen while you
-- scroll down to the Adjust sliders and tweak them (no more scroll-up to check
-- the result, scroll-down to adjust). It lives in `root` (not the scrolling tab
-- page) and is shown only on the Capture tab; the tab page is offset down by its
-- height so nothing hides behind it.
local PINNED_PREVIEW_H = 206
local capturePinned = Instance.new("Frame")
capturePinned.BackgroundColor3 = Theme.color("MainBackground")
capturePinned.BorderSizePixel = 0
capturePinned.Position = UDim2.new(0, 0, 0, TAB_BAR_H)
capturePinned.Size = UDim2.new(1, 0, 0, PINNED_PREVIEW_H)
capturePinned.Visible = true
capturePinned.Parent = root
do
	local pad = Instance.new("UIPadding")
	pad.PaddingTop = UDim.new(0, 10)
	pad.PaddingBottom = UDim.new(0, 6)
	pad.PaddingLeft = UDim.new(0, 12)
	pad.PaddingRight = UDim.new(0, 12)
	pad.Parent = capturePinned
end
-- Single-page dock: the preview is ALWAYS pinned on top (PhotoBooth's
-- result-first layout). Refresh Uploader readiness whenever the dock opens so
-- the label never sticks on "Checking Uploader...".
widget:GetPropertyChangedSignal("Enabled"):Connect(function()
	if widget.Enabled and editor.refreshUploaderReadiness then
		editor.refreshUploaderReadiness()
	end
end)
-- Push the scroll area down below the pinned preview.
tabCapture.Position = UDim2.new(0, 0, 0, TAB_BAR_H + PINNED_PREVIEW_H)
tabCapture.Size = UDim2.new(1, 0, 1, -(TAB_BAR_H + PINNED_PREVIEW_H + STATUS_BAR_H))

local previewFrame = Instance.new("Frame")
previewFrame.BackgroundColor3 = Color3.fromRGB(20, 22, 28)
previewFrame.BorderSizePixel = 0
previewFrame.Size = UDim2.new(1, 0, 1, 0)
previewFrame.ClipsDescendants = true
corner(previewFrame, 4)
stroke(previewFrame, Theme.color("Border"), 1)
previewFrame.Parent = capturePinned

-- Build a small checker-pattern EditableImage to show behind the preview
-- (transparent pixels reveal it so the user can verify alpha worked). Wrapped
-- in pcall: if the widget is opened during a playtest before the Mesh / Image
-- API is enabled, CreateEditableImage errors; degrade to a plain background
-- instead of failing the whole UI build (capture itself guides the user).
local checkerContent: Content? = nil
pcall(function()
	local checkerImg = AssetService:CreateEditableImage({ Size = Vector2.new(16, 16) })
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
	checkerContent = Content.fromObject(checkerImg)
end)

local checkerBg = Instance.new("ImageLabel")
checkerBg.BackgroundTransparency = 1
checkerBg.BorderSizePixel = 0
checkerBg.ScaleType = Enum.ScaleType.Tile
checkerBg.TileSize = UDim2.fromOffset(16, 16)
if checkerContent then checkerBg.ImageContent = checkerContent end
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

-- Confidence preview: inspect transparency against checker/dark/light and at
-- common thumbnail sizes without changing a single exported pixel.
do
	local bgModes = { "Checker", "Dark", "Light" }
	local sizeModes = { "Fit", "128 px", "64 px" }
	local bgIndex, sizeIndex = 1, 1
	local controls = Instance.new("Frame")
	controls.BackgroundColor3 = Color3.fromRGB(30, 32, 39)
	controls.BorderSizePixel = 0
	controls.Size = UDim2.new(1, -16, 0, 26)
	controls.Position = UDim2.new(0, 8, 1, -34)
	controls.ZIndex = 5
	controls.Parent = previewFrame
	corner(controls, 4)
	local bgButton = makeButton("Background: Checker", controls)
	bgButton.Size = UDim2.new(0.56, -2, 1, 0)
	bgButton.TextSize = 10
	bgButton.ZIndex = 6
	local sizeButton = makeButton("View: Fit", controls)
	sizeButton.Size = UDim2.new(0.44, -2, 1, 0)
	sizeButton.Position = UDim2.new(0.56, 4, 0, 0)
	sizeButton.TextSize = 10
	sizeButton.ZIndex = 6
	local function refresh()
		local bg = bgModes[bgIndex]
		checkerBg.Visible = (bg == "Checker")
		previewFrame.BackgroundColor3 = if bg == "Light" then Color3.fromRGB(235, 235, 238) else Color3.fromRGB(20, 22, 28)
		bgButton.Text = "Background: " .. bg
		local sizeMode = sizeModes[sizeIndex]
		sizeButton.Text = "View: " .. sizeMode
		previewImage.AnchorPoint = Vector2.new(0.5, 0.5)
		previewImage.Position = UDim2.new(0.5, 0, 0.5, -14)
		if sizeMode == "Fit" or state.originalWidth <= 0 or state.originalHeight <= 0 then
			previewImage.Size = UDim2.new(1, -16, 1, -50)
		else
			local maxPx = if sizeMode == "128 px" then 128 else 64
			local scale = maxPx / math.max(state.originalWidth, state.originalHeight)
			previewImage.Size = UDim2.fromOffset(
				math.max(1, math.floor(state.originalWidth * scale + 0.5)),
				math.max(1, math.floor(state.originalHeight * scale + 0.5))
			)
		end
	end
	bgButton.MouseButton1Click:Connect(function()
		bgIndex = (bgIndex % #bgModes) + 1
		refresh()
	end)
	sizeButton.MouseButton1Click:Connect(function()
		sizeIndex = (sizeIndex % #sizeModes) + 1
		refresh()
	end)
	editor.refreshPreviewDisplay = refresh
	refresh()
end

-- Save and Upload are equally discoverable labeled actions. Their enabled
-- styling is refreshed from both capture availability and Uploader readiness.
local actionsRow = Instance.new("Frame")
actionsRow.BackgroundTransparency = 1
actionsRow.Size = UDim2.new(1, 0, 0, 32)
actionsRow.LayoutOrder = 2
actionsRow.Parent = tabCapture

local uploadButton = makeButton("Upload to Roblox", actionsRow)
uploadButton.Size = UDim2.new(0.56, -3, 0, 32)
uploadButton.Position = UDim2.new(0, 0, 0, 0)
-- Upload is the page's publish-primary; Save PNG beside it stays neutral.
Theme.apply(uploadButton, { BackgroundColor3 = "Accent", TextColor3 = "AccentText" })
uploadButton.AutoButtonColor = false
uploadButton.TextTransparency = 0.5

-- Saving still goes only through localhost; the label makes that important
-- secondary path visible without relying on an unfamiliar glyph.
local savePngButton = makeButton("Save PNG", actionsRow)
savePngButton.Size = UDim2.new(0.44, -3, 0, 32)
savePngButton.Position = UDim2.new(0.56, 3, 0, 0)
savePngButton.AutoButtonColor = false
savePngButton.TextTransparency = 0.5

-- Gateway to the Capture settings overlay: the ONLY setup control that lives
-- on the result surface. Everything else (mode/size/background/camera/
-- presets) is inside the overlay, PhotoBooth-style.
do
	local b = makeButton("Capture settings…", tabCapture)
	b.LayoutOrder = 6
	b.Size = UDim2.new(1, 0, 0, 28)
	b.TextSize = 13
	b.MouseButton1Click:Connect(function()
		if editor.openCaptureSettings then editor.openCaptureSettings() end
	end)
end

-- "Upload settings" link sits right beneath the Upload button, secondary
-- styling. Opens the Open Cloud settings dialog (api key + creator config).
local uploadSettingsBtn = Instance.new("TextButton")
uploadSettingsBtn.BackgroundTransparency = 1
uploadSettingsBtn.AutoButtonColor = false
uploadSettingsBtn.TextColor3 = Theme.color("SubText")
uploadSettingsBtn.Font = Theme.FONT
uploadSettingsBtn.TextSize = 12
uploadSettingsBtn.Text = "Checking Uploader...  |  Settings"
uploadSettingsBtn.Size = UDim2.new(1, 0, 0, 18)
uploadSettingsBtn.LayoutOrder = 4
uploadSettingsBtn.Parent = tabCapture
uploadSettingsBtn.MouseEnter:Connect(function()
	uploadSettingsBtn.TextColor3 = Theme.color("MainText")
end)
uploadSettingsBtn.MouseLeave:Connect(function()
	local helper = editor.uploaderState
	-- nil = status not yet determined: neutral grey, not the amber "offline".
	uploadSettingsBtn.TextColor3 = if helper == nil then Theme.color("SubText")
		elseif helper.running and helper.configured then Theme.color("SuccessText")
		elseif helper.running then Theme.color("SaveOnlyText")
		else Theme.color("WarningText")
end)
uploadSettingsBtn.MouseButton1Click:Connect(function()
	if openConfigureUpload then openConfigureUpload() end
end)

-- Start over: the single explicit destructive action, parked at the very
-- bottom of the page. (Retake is the Capture button itself; the old duplicate
-- Retake here confused every surface it touched.)
do
	local row = Instance.new("Frame")
	row.BackgroundTransparency = 1
	row.Size = UDim2.new(1, 0, 0, 26)
	row.LayoutOrder = 40
	row.Visible = false
	row.Parent = tabCapture
	local reset = makeButton("Start over (clear capture and settings)", row)
	reset.Size = UDim2.new(1, 0, 1, 0)
	reset.TextSize = 12
	editor.recoveryRow = row
	editor.startOverButton = reset
end

-- Result card: shown after a successful upload, with a green success accent so
-- the freshly published Image ID is impossible to miss and one click to copy.
-- Sits right under the Upload button (LayoutOrder 6) and scrolls itself into
-- view + flashes when it appears.
--
-- Only setResult + tryClipboard are needed elsewhere (upload handler + session
-- reset); the rest of the UI lives in this do-block so its ~15 locals stay off
-- the main chunk's 200-register budget.
local setResult: (string?, string?) -> ()
local tryClipboard: (string) -> boolean
do
local resultSection = makeSection("Last upload", tabCapture, 5)
resultSection.Visible = false
local RESULT_BG = Color3.fromRGB(33, 44, 38) -- subtle green-tinted card
resultSection.BackgroundColor3 = RESULT_BG
do
	local s = resultSection:FindFirstChildOfClass("UIStroke")
	if s then
		s.Color = Color3.fromRGB(80, 170, 110)
		s.Thickness = 1.5
	end
end

-- Success heading: a green dot + bold green text (no checkmark glyph -- dingbats
-- tofu in Gotham). setResult fills in the asset name when it has one.
local successRow = Instance.new("Frame")
successRow.BackgroundTransparency = 1
successRow.Size = UDim2.new(1, 0, 0, 20)
successRow.Parent = resultSection
local successDot = Instance.new("Frame")
successDot.BackgroundColor3 = Color3.fromRGB(95, 205, 130)
successDot.BorderSizePixel = 0
successDot.Size = UDim2.fromOffset(8, 8)
successDot.Position = UDim2.new(0, 1, 0.5, -4)
corner(successDot, 4)
successDot.Parent = successRow
local successLbl = Instance.new("TextLabel")
successLbl.BackgroundTransparency = 1
successLbl.TextColor3 = Color3.fromRGB(135, 220, 165)
successLbl.Font = Theme.FONT_BOLD
successLbl.TextSize = 14
successLbl.TextXAlignment = Enum.TextXAlignment.Left
successLbl.TextTruncate = Enum.TextTruncate.AtEnd
successLbl.Text = "Uploaded to Roblox"
successLbl.Position = UDim2.new(0, 16, 0, 0)
successLbl.Size = UDim2.new(1, -16, 1, 0)
successLbl.Parent = successRow

-- The big, prominent ID. A read-only TextBox so it can be selected (Ctrl+C)
-- even when setclipboard is unavailable.
local idBox = Instance.new("TextBox")
idBox.BackgroundColor3 = Color3.fromRGB(24, 30, 27)
idBox.BorderSizePixel = 0
idBox.TextColor3 = Color3.fromRGB(245, 248, 245)
idBox.Font = Enum.Font.Code
idBox.TextSize = 20
idBox.Text = ""
idBox.ClearTextOnFocus = false
idBox.TextEditable = false
idBox.MultiLine = false
idBox.TextXAlignment = Enum.TextXAlignment.Left
idBox.Size = UDim2.new(1, 0, 0, 38)
local idBoxPad = Instance.new("UIPadding")
idBoxPad.PaddingLeft = UDim.new(0, 10)
idBoxPad.PaddingRight = UDim.new(0, 10)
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
	task.defer(function()
		idBox.CursorPosition = #idBox.Text + 1
		idBox.SelectionStart = 1
	end)
end)

local currentAssetId = ""

-- Primary action: Copy ID (full width, green). Secondary: a small link to copy
-- the rbxassetid:// form.
local copyIdButton = makeButton("Copy ID", resultSection)
copyIdButton.Size = UDim2.new(1, 0, 0, 32)
copyIdButton.TextSize = 14
copyIdButton.BackgroundColor3 = Color3.fromRGB(70, 150, 95)
addLeftIcon(copyIdButton, "79603898316142", { size = 16, leftInset = 10, gap = 6 })

local copyUriButton = Instance.new("TextButton")
copyUriButton.BackgroundTransparency = 1
copyUriButton.AutoButtonColor = false
copyUriButton.TextColor3 = Color3.fromRGB(150, 175, 160)
copyUriButton.Font = Theme.FONT
copyUriButton.TextSize = 12
copyUriButton.Text = "Copy as rbxassetid://"
copyUriButton.Size = UDim2.new(1, 0, 0, 18)
copyUriButton.Parent = resultSection
copyUriButton.MouseEnter:Connect(function()
	copyUriButton.TextColor3 = Color3.fromRGB(200, 220, 205)
end)
copyUriButton.MouseLeave:Connect(function()
	copyUriButton.TextColor3 = Color3.fromRGB(150, 175, 160)
end)

local idHint = Instance.new("TextLabel")
idHint.BackgroundTransparency = 1
idHint.TextColor3 = Color3.fromRGB(120, 140, 128)
idHint.Font = Theme.FONT
idHint.TextSize = 11
idHint.TextWrapped = true
idHint.TextXAlignment = Enum.TextXAlignment.Left
idHint.Text = "Paste it into an ImageLabel's Image property. If copy is blocked, the ID gets selected so you can just press Ctrl+C."
idHint.Size = UDim2.new(1, 0, 0, 28)
idHint.Parent = resultSection

-- Best-effort clipboard. setclipboard isn't reliable in plugin context, so
-- the box-select-and-Ctrl+C path is the actual guarantee.
tryClipboard = function(text: string): boolean
	if not setclipboard then return false end
	local ok = pcall(setclipboard, text)
	return ok
end

local function flashButton(btn: TextButton, original: Color3, label: string)
	local prevText = btn.Text
	btn.Text = label
	btn.BackgroundColor3 = Color3.fromRGB(80, 170, 100)
	task.delay(1.2, function()
		btn.Text = prevText
		btn.BackgroundColor3 = original
	end)
end

setResult = function(assetId: string?, name: string?)
	if not assetId or assetId == "" then
		resultSection.Visible = false
		currentAssetId = ""
		idBox.Text = ""
		return
	end
	currentAssetId = assetId
	idBox.Text = assetId
	successLbl.Text = if name and name ~= "" then "Uploaded: " .. name else "Uploaded to Roblox"
	resultSection.Visible = true
	-- Make it noticeable: a brief highlight flash, and scroll it into view.
	resultSection.BackgroundColor3 = Color3.fromRGB(48, 78, 58)
	task.delay(0.45, function()
		resultSection.BackgroundColor3 = RESULT_BG
	end)
	task.defer(function()
		if not resultSection.Visible then return end
		local y = resultSection.AbsolutePosition.Y - tabCapture.AbsolutePosition.Y + tabCapture.CanvasPosition.Y
		tabCapture.CanvasPosition = Vector2.new(0, math.max(0, y - 10))
	end)
end

local copyIdOriginal = copyIdButton.BackgroundColor3

copyIdButton.MouseButton1Click:Connect(function()
	if currentAssetId == "" then return end
	idBox.Text = currentAssetId
	selectAll()
	local copied = tryClipboard(currentAssetId)
	flashButton(copyIdButton, copyIdOriginal, if copied then "Copied!" else "Selected, press Ctrl+C")
end)
copyUriButton.MouseButton1Click:Connect(function()
	if currentAssetId == "" then return end
	local uri = "rbxassetid://" .. currentAssetId
	idBox.Text = uri
	selectAll()
	local copied = tryClipboard(uri)
	local prev = copyUriButton.Text
	copyUriButton.Text = if copied then "Copied!" else "Selected, press Ctrl+C"
	task.delay(1.2, function() copyUriButton.Text = prev end)
end)
end -- result-card subsystem

-- Status text lives in the persistent status bar at the bottom of the dock.
-- We reserve a slice on the right for a discreet version label so the user can
-- always tell which build of PixelForge they're running, and a small ⓘ button
-- next to it that opens the About dialog.
local VERSION_LABEL_W = 62
local INFO_BTN_W = 22
local RIGHT_RESERVED = VERSION_LABEL_W + INFO_BTN_W + 6

local status = Instance.new("TextLabel")
status.BackgroundTransparency = 1
status.TextColor3 = Theme.color("SubText")
status.Font = Theme.FONT
status.TextSize = 12
status.TextWrapped = true
status.TextXAlignment = Enum.TextXAlignment.Left
status.TextYAlignment = Enum.TextYAlignment.Center
status.Size = UDim2.new(1, -RIGHT_RESERVED, 1, 0)
status.Text = "Ready."
status.Parent = statusBar

local infoButton = Instance.new("TextButton")
infoButton.AutoButtonColor = false
infoButton.BackgroundColor3 = Theme.color("Button")
infoButton.BorderSizePixel = 0
infoButton.TextColor3 = Theme.color("SubText")
infoButton.Font = Theme.FONT_BOLD
infoButton.TextSize = 13
infoButton.Text = "ⓘ"
infoButton.AnchorPoint = Vector2.new(1, 0.5)
infoButton.Position = UDim2.new(1, -VERSION_LABEL_W - 4, 0.5, 0)
infoButton.Size = UDim2.fromOffset(INFO_BTN_W, INFO_BTN_W)
corner(infoButton, 4)
infoButton.Parent = statusBar
UI.addTooltip(infoButton, "About PixelForge, version history, support, and Uploader settings.")
infoButton.MouseEnter:Connect(function()
	infoButton.BackgroundColor3 = Color3.fromRGB(70, 75, 90)
	infoButton.TextColor3 = Theme.color("MainText")
end)
infoButton.MouseLeave:Connect(function()
	infoButton.BackgroundColor3 = Theme.color("Button")
	infoButton.TextColor3 = Theme.color("SubText")
end)
infoButton.MouseButton1Click:Connect(function()
	pcall(function()
		Dialogs.showAbout(plugin, UI, {
			version = Changelog.VERSION,
			osScale = state.osScale,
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
versionLabel.TextColor3 = Theme.color("DimText")
versionLabel.Font = Enum.Font.Code
versionLabel.TextSize = 11
versionLabel.Text = "v" .. Changelog.VERSION
versionLabel.Parent = statusBar

-- Update beacon: Creator Store installs are named "cloud_<assetId>", and the
-- store listing's Description carries the latest version string (kept current
-- as a release step, see CLAUDE.md). MarketplaceService is an engine API, so
-- this stays within the only-localhost HTTP constraint. Zero infrastructure —
-- the same technique PhotoBooth uses. Local installs (no cloud_ prefix) skip.
task.spawn(function()
	local assetId = tonumber(string.match(plugin.Name, "^cloud_(%d+)"))
	if not assetId then return end
	local ok, info = pcall(function()
		return game:GetService("MarketplaceService"):GetProductInfoAsync(assetId)
	end)
	if not ok or type(info) ~= "table" then return end
	local latest = string.match(tostring(info.Description or ""), "%d+%.%d+%.%d+")
	if not latest then return end
	if Changelog.compareVersions(Changelog.VERSION, latest) < 0 then
		versionLabel.Text = string.format("v%s → v%s", Changelog.VERSION, latest)
		versionLabel.TextColor3 = Theme.color("WarningText")
		pcall(function()
			UI.addTooltip(versionLabel :: any, ("PixelForge %s is available. Update from Studio's Manage Plugins window."):format(latest))
		end)
	end
end)

local function setStatus(text: string, isError: boolean?)
	status.Text = text
	status.TextColor3 = if isError then Theme.color("ErrorText") else Theme.color("SubText")
end

-- Assignment for the forward-declared `openConfigureUpload`. Opens the
-- Uploader dialog (the `npx` command + live "is it running?" check). All
-- upload config - API key, creator - lives in the Uploader itself now, so the
-- plugin has nothing to collect here.
openConfigureUpload = function()
	pcall(function()
		Dialogs.showHelperApp(plugin, UI, {
			getStatus = uploader.getStatus,
			onStatus = function(helper)
				if editor.applyUploaderState then editor.applyUploaderState(helper) end
			end,
		})
	end)
	-- The helper may have been started while its dialog was open. Re-check soon
	-- so the main actions heal without requiring another failed click.
	if editor and editor.refreshUploaderReadiness then
		task.delay(1, editor.refreshUploaderReadiness)
	end
end

-- Export readiness is a visible state, not a surprise discovered after the
-- expensive full-resolution render. Save-only is first-class: Save stays
-- available while Upload explains that Open Cloud setup is still needed.
editor.refreshActionStates = function()
	local captured = state.originalBuffer ~= nil
	local helper = editor.uploaderState or { running = false, configured = false }
	local canSave = captured and helper.running == true
	local canUpload = canSave and helper.configured == true
	savePngButton.AutoButtonColor = canSave
	savePngButton.TextTransparency = if canSave then 0 else 0.5
	uploadButton.AutoButtonColor = canUpload
	uploadButton.TextTransparency = if canUpload then 0 else 0.5
	if editor.recoveryRow then editor.recoveryRow.Visible = captured end
end

editor.applyUploaderState = function(helper)
	editor.uploaderState = helper
	-- The chip only exists when something needs the user's attention: a ready
	-- Uploader is the normal state and deserves zero chrome (settings remain
	-- reachable from the About panel). Save-only and offline get one line with
	-- the next step in it.
	if helper.running and helper.configured then
		uploadSettingsBtn.Visible = false
	elseif helper.running then
		uploadSettingsBtn.Visible = true
		uploadSettingsBtn.Text = "Uploader is save-only — click to set up Roblox uploading"
		uploadSettingsBtn.TextColor3 = Theme.color("SaveOnlyText")
	else
		uploadSettingsBtn.Visible = true
		uploadSettingsBtn.Text = "Uploader offline — click to see how to start it"
		uploadSettingsBtn.TextColor3 = Theme.color("WarningText")
	end
	editor.refreshActionStates()
end

editor.refreshUploaderReadiness = function()
	uploadSettingsBtn.Text = "Checking Uploader...  |  Settings"
	uploadSettingsBtn.TextColor3 = Theme.color("SubText")
	local token = {}
	editor.uploaderStatusToken = token
	task.spawn(function()
		local helper = uploader.getStatus()
		if editor.uploaderStatusToken ~= token then return end
		editor.applyUploaderState(helper)
	end)
end

-- =====================================================================
-- Mode highlighting
-- =====================================================================

local function highlightButtons(active: TextButton, inactive: TextButton, activeColor: Color3)
	active.BackgroundColor3 = activeColor
	inactive.BackgroundColor3 = Theme.color("Button")
end

local function refreshButtonStates()
	if state.backgroundMode == "Transparent" then
		highlightButtons(transparentButton, solidButton, Color3.fromRGB(110, 90, 160))
	else
		highlightButtons(solidButton, transparentButton, Color3.fromRGB(110, 90, 160))
	end
	-- The colour picker is only meaningful for Solid backgrounds.
	if solidColorRow then
		solidColorRow.Visible = (state.backgroundMode == "Solid")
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

-- Closing the widget only restores Studio state; the PixelForge session remains
-- in memory until Start over or plugin unload.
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

function refreshSelectionLabel()
	if state.captureSource == "Whole view" then
		selectionLabel.Text = "Whole view: camera is ready to capture"
		selectionLabel.TextColor3 = Color3.fromRGB(200, 210, 230)
		if editor.quickCaptureButton then
			editor.quickCaptureButton.Text = "Capture whole view"
			editor.quickCaptureButton.AutoButtonColor = true
			editor.quickCaptureButton.TextTransparency = 0
		end
		if editor.quickCaptureHint then editor.quickCaptureHint.Text = "Aim the Studio camera exactly as you want it, then capture." end
		return
	end
	local m = getSelectedModel()
	if m then
		selectionLabel.Text = "Selected: " .. m.Name .. "  -  ready to capture"
		selectionLabel.TextColor3 = Theme.color("SuccessText")
		if editor.quickCaptureButton then
			editor.quickCaptureButton.Text = "Capture selected"
			editor.quickCaptureButton.AutoButtonColor = true
			editor.quickCaptureButton.TextTransparency = 0
		end
		if editor.quickCaptureHint then editor.quickCaptureHint.Text = "Use the viewport handles or a view recipe, then capture." end
	else
		selectionLabel.Text = "Select a Model or Part in Explorer"
		selectionLabel.TextColor3 = Color3.fromRGB(180, 180, 190)
		if editor.quickCaptureButton then
			editor.quickCaptureButton.Text = "Select something to capture"
			editor.quickCaptureButton.AutoButtonColor = false
			editor.quickCaptureButton.TextTransparency = 0.45
		end
		if editor.quickCaptureHint then editor.quickCaptureHint.Text = "PixelForge will frame a new selection automatically." end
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

-- Cancel any in-flight camera tween. MUST run before the Studio-snapshot
-- camera restore on dock close/unload: a still-playing 0.45s tween keeps
-- writing cam.CFrame after the restore, silently overriding the user's camera
-- with the preset/fit position. Exposed on `editor` because the widget's
-- Enabled handler is wired before this local exists.
editor.cancelCameraTween = function()
	if activeCameraTween then
		pcall(function() (activeCameraTween :: Tween):Cancel() end)
		activeCameraTween = nil
	end
end

local function orbitTargetCFrame(model: Model, v: any?): (CFrame, number, Vector3, number)
	v = v or state
	local center, radius = getFramingTarget(model, v)
	local fovRad = math.rad(v.fov)
	local autoDist = (radius * FRAMING_MARGIN) / math.tan(fovRad / 2)
	local dist = autoDist * v.orbitDistance
	local yaw = math.rad(v.orbitYaw)
	local pitch = math.rad(v.orbitPitch)
	local roll = math.rad(v.orbitRoll or 0)
	local cy, sy = math.cos(yaw), math.sin(yaw)
	local cp, sp = math.cos(pitch), math.sin(pitch)
	-- Offset from target: yaw rotates around +Y, pitch tilts up/down.
	-- At yaw=0/pitch=0 the camera sits on +Z, looking toward -Z (toward model).
	local offset = Vector3.new(cp * sy, sp, cp * cy) * dist
	local basePos = center + offset
	local baseCF = CFrame.lookAt(basePos, center, Vector3.yAxis) * CFrame.Angles(0, 0, roll)
	-- Pan slides both camera + target along the view's right/up axes by the
	-- same vector, so rotation is preserved.
	local shift = baseCF.RightVector * (v.panX * radius) + baseCF.UpVector * (v.panY * radius)
	return baseCF + shift, dist, center, radius
end

-- Frame tilt (deg) of the live camera measured against an upright frame with
-- the same look direction. Returns nil at a (near-)vertical look, where the
-- upright reference is undefined; callers keep their previous roll then.
-- Shared by the deriveAngle fit and syncStateFromCamera so both camera→state
-- inversions agree on roll.
local function cameraRollDegrees(cam: Camera): number?
	local look = cam.CFrame.LookVector
	if math.abs(look:Dot(Vector3.yAxis)) >= 0.999 then return nil end
	local uprightCF = CFrame.lookAt(cam.CFrame.Position, cam.CFrame.Position + look, Vector3.yAxis)
	return math.clamp(math.deg(math.atan2(
		cam.CFrame.RightVector:Dot(uprightCF.UpVector),
		cam.CFrame.RightVector:Dot(uprightCF.RightVector)
	)), ORBIT_YAW_MIN, ORBIT_YAW_MAX)
end

-- World-space corners of the geometry that actually RENDERS for `target`,
-- mirroring getFramingTarget's instance choice. We fit to these (the 8 corners
-- of every visible BasePart) instead of Model:GetBoundingBox(), because that box
-- is the oriented bounds and its corners jut into empty space around rounded or
-- irregular models, pushing the camera back and leaving the visible model small.
local function fitPoints(target: Instance, v: any): { Vector3 }
	local pts = {}
	local function addPart(p: BasePart)
		local s = p.Size / 2
		local cf = p.CFrame
		for sx = -1, 1, 2 do
			for sy = -1, 1, 2 do
				for sz = -1, 1, 2 do
					table.insert(pts, cf * Vector3.new(sx * s.X, sy * s.Y, sz * s.Z))
				end
			end
		end
	end
	if v.centerMode == "Custom" then
		local p = v.centerCustomPart
		if p and p.Parent then addPart(p); return pts end
	end
	if target:IsA("Model") then
		if v.centerMode == "PrimaryPart" and target.PrimaryPart then
			addPart(target.PrimaryPart); return pts
		end
		for _, d in target:GetDescendants() do
			if d:IsA("BasePart") and d.Transparency < 1 then addPart(d) end
		end
		if #pts == 0 then
			-- Nothing visible: fall back to the bounding box so we still frame it.
			local cf, size = target:GetBoundingBox()
			local hx, hy, hz = size.X / 2, size.Y / 2, size.Z / 2
			for sx = -1, 1, 2 do
				for sy = -1, 1, 2 do
					for sz = -1, 1, 2 do
						table.insert(pts, cf * Vector3.new(sx * hx, sy * hy, sz * hz))
					end
				end
			end
		end
		return pts
	end
	addPart(target :: BasePart)
	return pts
end

-- How much of the frame the fitted target should fill (1 = the visible geometry
-- exactly touches the edges). Kept just under 1 so anti-aliased edges don't clip.
local FIT_FILL = 0.98

-- Solve for the orbit distance + pan that make `target` fill the capture area as
-- tightly as possible at the CURRENT yaw/pitch/roll/fov (in `v`). Unlike the sphere
-- framing in orbitTargetCFrame, this projects the target's visible geometry onto
-- the view's right/up axes and fits that real 2D silhouette to the cropped icon
-- rectangle, so long/flat/rounded models and non-square icons stop wasting space.
-- Returns values in the same units the orbit sliders use (distance multiplier,
-- panX, panY) so the result flows through preview, capture and presets unchanged.
-- `vpAR` is the live viewport aspect (width/height); nil falls back to the icon
-- aspect, which is exact whenever the icon is no wider than the viewport.
local function computeFitOrbit(target: Instance, v: any?, vpAR: number?): (number, number, number)
	v = v or state
	local center, radius = getFramingTarget(target, v)
	local pts = fitPoints(target, v)

	-- View basis at this yaw/pitch/roll, same convention as orbitTargetCFrame.
	local yaw, pitch = math.rad(v.orbitYaw), math.rad(v.orbitPitch)
	local roll = math.rad(v.orbitRoll or 0)
	local cy, sy = math.cos(yaw), math.sin(yaw)
	local cp, sp = math.cos(pitch), math.sin(pitch)
	local offsetUnit = Vector3.new(cp * sy, sp, cp * cy)
	local lookCF = CFrame.lookAt(center + offsetUnit, center, Vector3.yAxis) * CFrame.Angles(0, 0, roll)
	local right, up, fwd = lookCF.RightVector, lookCF.UpVector, lookCF.LookVector

	-- Pass 1: lateral extent of the visible corners, to find the silhouette centre.
	local minR, maxR, minU, maxU = math.huge, -math.huge, math.huge, -math.huge
	for _, c in pts do
		local rel = c - center
		local pr, pu = rel:Dot(right), rel:Dot(up)
		if pr < minR then minR = pr end
		if pr > maxR then maxR = pr end
		if pu < minU then minU = pu end
		if pu > maxU then maxU = pu end
	end
	local cR, cU = (minR + maxR) / 2, (minU + maxU) / 2

	-- Angular half-extents of the FINAL (centre-cropped) icon. The icon keeps the
	-- viewport's full height when it's no wider than the viewport, otherwise it is
	-- letterboxed; tanHcrop/tanVcrop always carry the icon's aspect ratio.
	local tanV = math.tan(math.rad(v.fov) / 2)
	local iconAR = v.iconWidth / v.iconHeight
	if not vpAR or vpAR <= 0 then vpAR = iconAR end
	local cropWfrac, cropHfrac
	if iconAR > vpAR then
		cropWfrac, cropHfrac = 1, vpAR / iconAR
	else
		cropWfrac, cropHfrac = iconAR / vpAR, 1
	end
	local tanHcrop = tanV * vpAR * cropWfrac
	local tanVcrop = tanV * cropHfrac

	-- Pass 2: smallest camera->centre distance that keeps every corner inside the
	-- frame, accounting for each corner's own depth (nearer corners loom larger).
	local need = radius * 0.05
	for _, c in pts do
		local rel = c - center
		local pr = rel:Dot(right) - cR
		local pu = rel:Dot(up) - cU
		local pz = rel:Dot(fwd) -- depth beyond the centre plane
		local dR = math.abs(pr) / (tanHcrop * FIT_FILL) - pz
		local dU = math.abs(pu) / (tanVcrop * FIT_FILL) - pz
		if dR > need then need = dR end
		if dU > need then need = dU end
	end

	local autoDist = (radius * FRAMING_MARGIN) / tanV
	local orbitDistance = math.clamp(need / autoDist, ORBIT_DISTANCE_MIN, ORBIT_DISTANCE_MAX)
	local panX = math.clamp(cR / radius, PAN_MIN, PAN_MAX)
	local panY = math.clamp(cU / radius, PAN_MIN, PAN_MAX)
	return orbitDistance, panX, panY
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

-- deriveAngle = true adopts the CURRENT Studio camera's viewpoint (the side it
-- looks from + its roll/FOV) into the orbit yaw/pitch/roll/fov before fitting, so an
-- auto-fit on selection keeps where the user was already looking and just
-- dollies/zooms to centre the model (the shortest, smoothest move). The Center
-- button passes nothing, so it keeps the user's chosen orbit angle untouched.
local function frameCameraOnSelection(deriveAngle: boolean?)
	local m = getSelectedModel()
	if not m then
		setStatus("Select a Model or Part first.", true)
		return
	end
	local cam = Workspace.CurrentCamera
	if not cam then return end

	if deriveAngle then
		-- Orbit yaw/pitch that reproduce the direction the camera currently sits
		-- relative to the model, plus its roll/FOV. orbitTargetCFrame then re-centres
		-- on the model from that same direction and frame tilt.
		local center = getFramingTarget(m)
		local dir = cam.CFrame.Position - center
		if dir.Magnitude < 1e-3 then dir = Vector3.zAxis end
		dir = dir.Unit
		state.orbitYaw = math.clamp(math.deg(math.atan2(dir.X, dir.Z)), ORBIT_YAW_MIN, ORBIT_YAW_MAX)
		state.orbitPitch = math.clamp(math.deg(math.asin(math.clamp(dir.Y, -1, 1))), ORBIT_PITCH_MIN, ORBIT_PITCH_MAX)
		state.orbitRoll = cameraRollDegrees(cam) or state.orbitRoll
		state.fov = math.clamp(cam.FieldOfView, FOV_MIN, FOV_MAX)
		cameraSliders.yaw.setValue(state.orbitYaw, false)
		cameraSliders.pitch.setValue(state.orbitPitch, false)
		cameraSliders.roll.setValue(state.orbitRoll, false)
		cameraSliders.fov.setValue(state.fov, false)
	end

	-- Move the camera (distance + pan) so the whole model sits centred and nearly
	-- fills the frame. With deriveAngle the angle/FOV were just set from the live
	-- camera; without it, the user's chosen yaw/pitch/roll/FOV are left untouched.
	local vp = cam.ViewportSize
	local vpAR = (vp.X > 0 and vp.Y > 0) and (vp.X / vp.Y) or nil
	state.orbitDistance, state.panX, state.panY = computeFitOrbit(m, state, vpAR)
	cameraSliders.distance.setValue(state.orbitDistance, false)
	cameraSliders.panX.setValue(state.panX, false)
	cameraSliders.panY.setValue(state.panY, false)

	local targetCFrame, distance, _, radius = orbitTargetCFrame(m)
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

-- Explicit closure (not a direct connect) so the button-click never passes
-- arguments into deriveAngle. The Center button keeps the user's chosen angle.
editor.centerCamera = function() frameCameraOnSelection(false) end
centerButton.MouseButton1Click:Connect(editor.centerCamera)

-- =====================================================================
-- Camera truth: state mirrors the LIVE camera, never the other way round.
--
-- The user can frame with Studio's own navigation (scroll/right-drag), which
-- the orbit state used to know nothing about; anything that later re-applied
-- the stale state (a slider nudge, dock reopen, selecting the model) silently
-- snapped the camera away from the framing the user had set up, so the capture
-- no longer matched the viewport. These helpers invert orbitTargetCFrame so
-- manual camera moves flow INTO state (sliders, presets, capture) instead of
-- being overwritten by it. Do-block keeps locals off the register budget.
-- =====================================================================
do
	-- Derive orbit yaw/pitch/roll/fov/distance/pan from the live camera so the
	-- sliders and every state-driven consumer match exactly what is on screen.
	-- Never moves the camera. Values outside the slider ranges clamp (the
	-- sliders show their nearest representable value) but the camera is left
	-- alone, so capture stays what-you-see-is-what-you-get regardless.
	editor.syncStateFromCamera = function(): boolean
		local m = getSelectedModel()
		local cam = Workspace.CurrentCamera
		if not m or not cam then return false end
		local center, radius = getFramingTarget(m, state)
		if radius <= 0 then return false end
		local look = cam.CFrame.LookVector
		-- Distance along the view axis to the model's centre plane. Pan shifts
		-- are perpendicular to the look vector, so they don't pollute this.
		local dist = (center - cam.CFrame.Position):Dot(look)
		if dist <= 1e-3 then return false end -- looking away from / inside the model

		-- orbitTargetCFrame places the camera at center + offsetUnit * dist.
		local offsetUnit = -look
		local fov = math.clamp(cam.FieldOfView, FOV_MIN, FOV_MAX)
		state.fov = fov
		state.orbitYaw = math.clamp(math.deg(math.atan2(offsetUnit.X, offsetUnit.Z)), ORBIT_YAW_MIN, ORBIT_YAW_MAX)
		state.orbitPitch = math.clamp(math.deg(math.asin(math.clamp(offsetUnit.Y, -1, 1))), ORBIT_PITCH_MIN, ORBIT_PITCH_MAX)
		state.orbitRoll = cameraRollDegrees(cam) or state.orbitRoll
		local autoDist = (radius * FRAMING_MARGIN) / math.tan(math.rad(fov) / 2)
		state.orbitDistance = math.clamp(dist / autoDist, ORBIT_DISTANCE_MIN, ORBIT_DISTANCE_MAX)
		-- Pan: the camera's displacement from the pure orbit position, measured
		-- on the view's right/up axes (the inverse of orbitTargetCFrame's shift).
		local shift = cam.CFrame.Position - center + look * dist
		state.panX = math.clamp(shift:Dot(cam.CFrame.RightVector) / radius, PAN_MIN, PAN_MAX)
		state.panY = math.clamp(shift:Dot(cam.CFrame.UpVector) / radius, PAN_MIN, PAN_MAX)

		cameraSliders.fov.setValue(state.fov, false)
		cameraSliders.yaw.setValue(state.orbitYaw, false)
		cameraSliders.pitch.setValue(state.orbitPitch, false)
		cameraSliders.roll.setValue(state.orbitRoll, false)
		cameraSliders.distance.setValue(state.orbitDistance, false)
		cameraSliders.panX.setValue(state.panX, false)
		cameraSliders.panY.setValue(state.panY, false)
		return true
	end

	-- Fit-or-adopt: the non-destructive replacement for blind auto-fit on
	-- selection. If the user is already looking at the model (its centre
	-- projects on screen), their framing wins and is adopted into state; only
	-- a genuinely off-screen selection moves the camera. The Center button and
	-- the framing recipes still auto-fit explicitly.
	editor.fitOrAdopt = function(m: Instance)
		local cam = Workspace.CurrentCamera
		if cam then
			local center, radius = getFramingTarget(m, state)
			local _, onScreen = cam:WorldToViewportPoint(center)
			-- "Already framed" needs more than the centre being on screen: a
			-- model that projects tiny (user hasn't framed it, it just happens
			-- to be visible in the distance) should still auto-fit. Compare its
			-- projected radius against the viewport height.
			local dist = (center - cam.CFrame.Position):Dot(cam.CFrame.LookVector)
			local frameFrac = 0
			if onScreen and dist > 1e-3 then
				frameFrac = radius / (dist * math.tan(math.rad(cam.FieldOfView) / 2))
			end
			if frameFrac >= 0.15 and editor.syncStateFromCamera() then
				setStatus(string.format("Kept your framing of '%s' (Center camera re-fits it).", m.Name))
				return
			end
		end
		frameCameraOnSelection(true)
	end

	-- Keep the sliders live while the user navigates with Studio's own camera
	-- controls. Throttled; paused while one of our own tweens is flying so a
	-- preset/centre tween doesn't churn the sliders mid-flight. Re-deriving
	-- after our own applyOrbit is a harmless no-op (state round-trips).
	local sinceSync = 0
	local lastCF: CFrame? = nil
	local lastFov = -1
	RunService.RenderStepped:Connect(function(dt: number)
		sinceSync += dt
		if sinceSync < 0.2 then return end
		sinceSync = 0
		if not widget.Enabled then return end
		if state.captureSource ~= "Selected model" then return end
		if activeCameraTween then return end
		if RunService:IsRunning() then return end
		local cam = Workspace.CurrentCamera
		if not cam then return end
		if cam.CFrame == lastCF and cam.FieldOfView == lastFov then return end
		lastCF = cam.CFrame
		lastFov = cam.FieldOfView
		editor.syncStateFromCamera()
	end)
end

-- Starter framing recipes remove the blank-canvas problem for new users while
-- remaining ordinary camera values that can be refined, saved, or batched.
do
	local row = Instance.new("Frame")
	row.Name = "ViewRecipes"
	row.BackgroundTransparency = 1
	row.Size = UDim2.new(1, 0, 0, 28)
	row.LayoutOrder = 1
	row.Parent = cameraSection
	local list = Instance.new("UIListLayout")
	list.FillDirection = Enum.FillDirection.Horizontal
	list.Padding = UDim.new(0, 4)
	list.SortOrder = Enum.SortOrder.LayoutOrder
	list.Parent = row
	local recipes = {
		-- Roblox's conventional model/Part front faces -Z, so a front-facing
		-- camera sits on the -Z side (yaw 180), not at this orbit system's
		-- yaw-zero +Z position. Positive pitch places the camera above.
		{ "Front", 180, 0, 0 },
		{ "3/4", 145, 15, 0 },
		{ "Top", 180, 65, 0 },
		{ "Tilt", 150, 12, -8 },
	}
	-- Shared by the settings-overlay buttons here AND the viewport action bar
	-- (recipes belong at the point of use — the camera is aimed while looking
	-- at the viewport, not at a dock).
	editor.applyViewRecipe = function(name: string)
		for _, recipe in recipes do
			if recipe[1] == name then
				state.orbitYaw = recipe[2]
				state.orbitPitch = recipe[3]
				state.orbitRoll = recipe[4]
				cameraSliders.yaw.setValue(state.orbitYaw, false)
				cameraSliders.pitch.setValue(state.orbitPitch, false)
				cameraSliders.roll.setValue(state.orbitRoll, false)
				frameCameraOnSelection(false)
				return
			end
		end
	end
	for i, recipe in recipes do
		local button = makeButton(recipe[1], row)
		button.LayoutOrder = i
		button.Size = UDim2.new(0.25, -3, 1, 0)
		button.TextSize = 11
		button.MouseButton1Click:Connect(function()
			editor.applyViewRecipe(recipe[1])
		end)
	end
end

-- Capture-mode segmented control + auto-fit-on-selection. Kept in a do-block so
-- its UI locals stay out of the main chunk's register budget, and placed here so
-- the handler can reach cameraSection (to hide it in Whole view) and
-- frameCameraOnSelection (to fit on selection).
do
	-- Two side-by-side buttons showing BOTH modes at once; the active one is
	-- highlighted. Sits at the top of the Selection section (LayoutOrder 0).
	local modeRow = Instance.new("Frame")
	modeRow.BackgroundTransparency = 1
	modeRow.Size = UDim2.new(1, 0, 0, 30)
	modeRow.LayoutOrder = 0
	modeRow.Parent = selSection
	local modeLayout = Instance.new("UIListLayout")
	modeLayout.FillDirection = Enum.FillDirection.Horizontal
	modeLayout.Padding = UDim.new(0, 6)
	modeLayout.SortOrder = Enum.SortOrder.LayoutOrder
	modeLayout.Parent = modeRow

	local MODES = { "Selected model", "Whole view" }
	local btns: { [string]: TextButton } = {}
	for i, name in MODES do
		local b = makeButton(name, modeRow)
		b.AutoButtonColor = false
		b.LayoutOrder = i
		b.Size = UDim2.new(0.5, -3, 1, 0)
		b.TextSize = 12
		btns[name] = b
	end

	local ACTIVE_BG = Theme.color("Accent")
	local ACTIVE_FG = Color3.fromRGB(245, 248, 255)
	local IDLE_BG = Theme.color("Button")
	local IDLE_FG = Theme.color("SubText")
	local function refreshModeButtons()
		for name, b in btns do
			local on = (name == state.captureSource)
			b.BackgroundColor3 = if on then ACTIVE_BG else IDLE_BG
			b.TextColor3 = if on then ACTIVE_FG else IDLE_FG
		end
	end

	local function applyMode(v: string, doFit: boolean)
		state.captureSource = v
		refreshModeButtons()
		-- Whole view = free Studio camera, no subject: hide the framing controls
		-- (model selection disabled) so the user just aims the camera, and hide the
		-- background controls since a whole-view shot is captured exactly as-is.
		local selected = (v == "Selected model")
		cameraSection.Visible = selected
		bgSection.Visible = selected
		refreshSelectionLabel()
		-- Show only the matching presets list (model vs whole-view). The scene
		-- section is built later, so this hook is set by the scene-presets block.
		if editor.refreshPresetVisibility then editor.refreshPresetVisibility(v) end
		if doFit and v == "Selected model" and not RunService:IsRunning() then
			local m = getSelectedModel()
			if m then
				state.lastFitTarget = m
				editor.fitOrAdopt(m)
			end
		end
	end

	for name, b in btns do
		b.MouseButton1Click:Connect(function() applyMode(name, true) end)
	end
	-- Initialise button visuals + section visibility from the default mode.
	applyMode(state.captureSource, false)
	-- Let presets flip the capture mode (model preset -> Selected model, scene
	-- preset -> Whole view) so applying one also switches the UI to its kind.
	editor.applyCaptureMode = function(v: string) applyMode(v, false) end

	-- Auto-fit on selection: when a NEW model is selected in Selected-model mode
	-- with the dock open (and not playtesting), tween the camera to frame it while
	-- keeping the current viewpoint. Deduped via state.lastFitTarget so reselecting
	-- the same instance or unrelated selection churn does not re-tween.
	Selection.SelectionChanged:Connect(function()
		if not widget.Enabled then return end
		if state.captureSource ~= "Selected model" then return end
		if RunService:IsRunning() then return end
		local m = getSelectedModel()
		-- Deliberately do NOT clear lastFitTarget when the selection goes empty:
		-- capture briefly clears + restores the selection, and clearing here would
		-- let the restore re-trigger a fit and wipe the user's manual framing.
		if not m or m == state.lastFitTarget then return end
		state.lastFitTarget = m
		-- Non-destructive: adopt the user's current framing when the model is
		-- already in shot; only auto-fit a selection that is off screen.
		editor.fitOrAdopt(m)
	end)
end

-- Wire the viewport overlay's direct-manipulation grips now that the camera
-- functions exist. The grips write through state + sliders + applyOrbit, so
-- capture and presets see the same values a slider drag would produce. These
-- are anonymous closures (no new main-chunk locals) so they don't count against
-- the 200-local register budget.
overlay.bindFraming({
	-- Returning nil hides the grips and disables wheel-zoom (the overlay gates
	-- everything on it). Whole view is the free-camera workflow: the orbit state
	-- these grips write belongs to Selected-model mode, and applying it there
	-- yanked the camera to stale framing and locked it Scriptable.
	getFrameInfo = function()
		if state.captureSource ~= "Selected model" then return nil end
		local m = getSelectedModel()
		if not m then return nil end
		local _, dist, _, radius = orbitTargetCFrame(m)
		return dist, radius
	end,
	setPan = function(x, y)
		if state.captureSource ~= "Selected model" then return end
		state.panX = math.clamp(x, PAN_MIN, PAN_MAX)
		state.panY = math.clamp(y, PAN_MIN, PAN_MAX)
		cameraSliders.panX.setValue(state.panX, false)
		cameraSliders.panY.setValue(state.panY, false)
		applyOrbit()
	end,
	setDistance = function(d)
		if state.captureSource ~= "Selected model" then return end
		state.orbitDistance = math.clamp(d, ORBIT_DISTANCE_MIN, ORBIT_DISTANCE_MAX)
		cameraSliders.distance.setValue(state.orbitDistance, false)
		applyOrbit()
	end,
	-- Drag-to-orbit from the viewport edge grips: spin the camera around the
	-- selected model by setting yaw/pitch (clamped to the slider range), then
	-- re-frame via the same applyOrbit the sliders use.
	setOrbit = function(yaw, pitch)
		if state.captureSource ~= "Selected model" then return end
		state.orbitYaw = math.clamp(yaw, ORBIT_YAW_MIN, ORBIT_YAW_MAX)
		state.orbitPitch = math.clamp(pitch, ORBIT_PITCH_MIN, ORBIT_PITCH_MAX)
		cameraSliders.yaw.setValue(state.orbitYaw, false)
		cameraSliders.pitch.setValue(state.orbitPitch, false)
		applyOrbit()
	end,
	-- In-viewport action bar: typed exact pixel size routed through the same
	-- commit path as the dock's size boxes (aspect lock included), and the
	-- capture trigger, so a shot can be framed and taken without the dock.
	setIconSize = function(w, h)
		widthBox.Text = tostring(w)
		heightBox.Text = tostring(h)
		readSizes(if h ~= state.iconHeight and w == state.iconWidth then heightBox else widthBox)
		overlay.refresh()
	end,
	requestCapture = function()
		if editor.requestCapture then editor.requestCapture() end
	end,
	-- View recipes + Fit at the point of use (the viewport bar's second row).
	applyView = function(name)
		if state.captureSource ~= "Selected model" then return end
		if editor.applyViewRecipe then editor.applyViewRecipe(name) end
	end,
	requestFit = function()
		if state.captureSource ~= "Selected model" then return end
		if editor.centerCamera then editor.centerCamera() end
	end,
})

-- Preserve the live whole-view camera across a harmless dock close. Selected-
-- model framing already lives in state, so reopening simply reapplies it.
editor.rememberCamera = function()
	if state.captureSource ~= "Whole view" then return end
	local cam = Workspace.CurrentCamera
	if not cam then return end
	editor.sessionCameraCFrame = cam.CFrame
	editor.sessionCameraFov = cam.FieldOfView
end
editor.resumeCamera = function()
	local cam = Workspace.CurrentCamera
	if not cam then return end
	if state.captureSource == "Whole view" and editor.sessionCameraCFrame then
		-- Reposition, then hand the camera straight back to Studio: Whole view
		-- is the free-camera workflow, and leaving it Scriptable here locks out
		-- right-drag/WASD until the user flips modes.
		cam.CFrame = editor.sessionCameraCFrame
		cam.FieldOfView = editor.sessionCameraFov or state.fov
		cam.CameraType = Enum.CameraType.Custom
	elseif state.captureSource == "Selected model" and getSelectedModel() then
		-- Reapply the framing the user left off with. The camera-sync watcher
		-- keeps state mirroring the live camera while the dock is open, so this
		-- restores their last-seen framing (dock close reverts the camera via
		-- the Studio snapshot; adopting THAT camera here would wipe the session).
		applyOrbit()
	end
end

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
presetsEmptyLabel.TextColor3 = Theme.color("DimText")
presetsEmptyLabel.Font = Theme.FONT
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
nameBox.BackgroundColor3 = Theme.color("InputBackground")
nameBox.BorderSizePixel = 0
nameBox.TextColor3 = Theme.color("MainText")
nameBox.PlaceholderText = "Preset name"
nameBox.PlaceholderColor3 = Theme.color("DimText")
nameBox.Font = Theme.FONT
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
savePresetBtn.TextSize = 13

-- Make it clear a preset captures everything, including the Adjust grade (which
-- lives on the Capture tab), and that Update re-saves the current look onto an
-- existing preset.
local presetsHint = makeLabel("Saves the camera, size, background and Adjust settings. Use Update to overwrite a preset with the current look.", presetsSection)
presetsHint.TextColor3 = Theme.color("DimText")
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
		row.BackgroundColor3 = Theme.color("InputBackground")
		row.BorderSizePixel = 0
		row.Size = UDim2.new(1, 0, 0, 28)
		row.LayoutOrder = i
		corner(row, 4)
		row.Parent = presetsList

		local nameLbl = Instance.new("TextLabel")
		nameLbl.BackgroundTransparency = 1
		nameLbl.TextColor3 = Theme.color("MainText")
		nameLbl.Font = Theme.FONT
		nameLbl.TextSize = 13
		nameLbl.TextXAlignment = Enum.TextXAlignment.Left
		nameLbl.TextTruncate = Enum.TextTruncate.AtEnd
		nameLbl.Text = p.name
		nameLbl.Size = UDim2.new(1, -146, 1, 0)
		nameLbl.Position = UDim2.new(0, 10, 0, 0)
		nameLbl.Parent = row

		local applyBtn = Instance.new("TextButton")
		applyBtn.AutoButtonColor = true
		applyBtn.BorderSizePixel = 0
		applyBtn.TextColor3 = Theme.color("MainText")
		applyBtn.Font = Theme.FONT_MED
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
		updateBtn.BorderSizePixel = 0
		updateBtn.TextColor3 = Theme.color("MainText")
		updateBtn.Font = Theme.FONT_MED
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
		delBtn.TextColor3 = Theme.color("MainText")
		delBtn.Font = Theme.FONT_BOLD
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
	-- Model presets are a Selected-model recipe; switch the capture mode back so
	-- the framing controls reappear and capture uses the selected model.
	if editor.applyCaptureMode then editor.applyCaptureMode("Selected model") end
	-- 1. State (raw values first so any downstream code reads consistent data).
	state.iconWidth = v.iconWidth
	state.iconHeight = v.iconHeight
	state.aspectRatio = v.aspectRatio
	state.fov = v.fov
	state.orbitYaw = v.orbitYaw
	state.orbitPitch = v.orbitPitch
	state.orbitRoll = v.orbitRoll
	state.orbitDistance = v.orbitDistance
	state.panX = v.panX
	state.panY = v.panY
	state.centerMode = v.centerMode
	state.backgroundMode = v.backgroundMode
	state.solidBg = Presets.color3FromRGB(v.solidBg)
	state.hueShift = v.hueShift
	state.saturation = v.saturation
	state.brightness = v.brightness
	state.contrast = v.contrast
	state.outlineThickness = v.outlineThickness
	state.outlineColor = Presets.color3FromRGB(v.outlineColor)
	state.outlineOpacity = v.outlineOpacity
	state.glowSize = v.glowSize
	state.glowOpacity = v.glowOpacity
	state.glowColor = Presets.color3FromRGB(v.glowColor)
	state.shadowOffset = v.shadowOffset
	state.shadowOpacity = v.shadowOpacity
	state.bgFill = v.bgFill
	state.bgColor1 = Presets.color3FromRGB(v.bgColor1)
	state.bgColor2 = Presets.color3FromRGB(v.bgColor2)

	-- 2. UI: sync each control's display without firing onChange (we've already
	-- written state; avoid re-applying side effects per slider).
	widthBox.Text = tostring(state.iconWidth)
	heightBox.Text = tostring(state.iconHeight)
	aspectCycle.setValue(state.aspectRatio, false)
	cameraSliders.fov.setValue(state.fov, false)
	cameraSliders.yaw.setValue(state.orbitYaw, false)
	cameraSliders.pitch.setValue(state.orbitPitch, false)
	cameraSliders.roll.setValue(state.orbitRoll, false)
	cameraSliders.distance.setValue(state.orbitDistance, false)
	cameraSliders.panX.setValue(state.panX, false)
	cameraSliders.panY.setValue(state.panY, false)
	targetCycle.setValue(state.centerMode, false)
	-- targetCycle's onChange normally toggles customRow + applies orbit; we
	-- called setValue with fireChange=false, so mirror the visibility bit here.
	if customRow then customRow.Visible = (state.centerMode == "Custom") end
	updateCustomLabel()
	setSolid(state.solidBg, true)
	editor.hueSlider.setValue(state.hueShift, false)
	editor.satSlider.setValue(state.saturation, false)
	editor.brSlider.setValue(state.brightness, false)
	editor.ctSlider.setValue(state.contrast, false)
	editor.outlineWidthSlider.setValue(state.outlineThickness, false)
	editor.outlineOpSlider.setValue(state.outlineOpacity, false)
	editor.setOutlineColor(state.outlineColor, true)
	editor.syncEffectsFromState()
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
-- Whole-view (scene) presets: a SEPARATE list + settings key from model
-- presets, so the two never mix. Each stores the absolute Studio camera
-- placement (position) + size + Adjust grade. Applying one switches to Whole
-- view and tweens the camera to the saved shot. Wrapped in its own `do ... end`
-- to keep its locals off the main chunk's register budget.
-- =====================================================================

do
local SETTING_SCENE = "scenePresets"
local scenePresets: { any } = {}
do
	local ok, raw = pcall(function() return plugin:GetSetting(SETTING_PREFIX .. SETTING_SCENE) end)
	if ok and type(raw) == "table" then
		for _, p in raw do
			local clean = Presets.sanitizeScene(p)
			if clean then table.insert(scenePresets, clean) end
		end
	end
end
local function saveScenePresets()
	pcall(function() plugin:SetSetting(SETTING_PREFIX .. SETTING_SCENE, scenePresets) end)
end

local sceneSection = makeSection("Whole view presets", tabPresets, 31)

local sceneList = Instance.new("Frame")
sceneList.BackgroundTransparency = 1
sceneList.AutomaticSize = Enum.AutomaticSize.Y
sceneList.Size = UDim2.new(1, 0, 0, 0)
sceneList.LayoutOrder = 1
sceneList.Parent = sceneSection
local sceneListLayout = Instance.new("UIListLayout")
sceneListLayout.Padding = UDim.new(0, 4)
sceneListLayout.SortOrder = Enum.SortOrder.LayoutOrder
sceneListLayout.Parent = sceneList

local sceneEmpty = Instance.new("TextLabel")
sceneEmpty.BackgroundTransparency = 1
sceneEmpty.TextColor3 = Theme.color("DimText")
sceneEmpty.Font = Theme.FONT
sceneEmpty.TextSize = 12
sceneEmpty.TextXAlignment = Enum.TextXAlignment.Left
sceneEmpty.TextWrapped = true
sceneEmpty.Text = "(no whole-view presets yet — aim the camera, then save below)"
sceneEmpty.Size = UDim2.new(1, 0, 0, 18)
sceneEmpty.LayoutOrder = 2
sceneEmpty.Parent = sceneSection

local sceneSaveRow = Instance.new("Frame")
sceneSaveRow.BackgroundTransparency = 1
sceneSaveRow.Size = UDim2.new(1, 0, 0, 28)
sceneSaveRow.LayoutOrder = 3
sceneSaveRow.Parent = sceneSection

local sceneNameBox = Instance.new("TextBox")
sceneNameBox.BackgroundColor3 = Theme.color("InputBackground")
sceneNameBox.BorderSizePixel = 0
sceneNameBox.TextColor3 = Theme.color("MainText")
sceneNameBox.PlaceholderText = "View name"
sceneNameBox.PlaceholderColor3 = Theme.color("DimText")
sceneNameBox.Font = Theme.FONT
sceneNameBox.TextSize = 13
sceneNameBox.Text = ""
sceneNameBox.ClearTextOnFocus = false
sceneNameBox.TextXAlignment = Enum.TextXAlignment.Left
sceneNameBox.Size = UDim2.new(1, -110, 0, 26)
sceneNameBox.Position = UDim2.new(0, 0, 0, 1)
local sceneNamePad = Instance.new("UIPadding")
sceneNamePad.PaddingLeft = UDim.new(0, 8)
sceneNamePad.PaddingRight = UDim.new(0, 8)
sceneNamePad.Parent = sceneNameBox
corner(sceneNameBox, 4)
sceneNameBox.Parent = sceneSaveRow

local sceneSaveBtn = makeButton("Save view", sceneSaveRow)
sceneSaveBtn.Size = UDim2.new(0, 104, 0, 26)
sceneSaveBtn.Position = UDim2.new(1, -104, 0, 1)
sceneSaveBtn.TextSize = 13

local sceneHint = makeLabel("Saves the current camera position, size and Adjust as a whole-view shot. Switch to Whole view to use these.", sceneSection)
sceneHint.TextColor3 = Theme.color("DimText")
sceneHint.TextSize = 11
sceneHint.TextWrapped = true
sceneHint.Size = UDim2.new(1, 0, 0, 34)
sceneHint.LayoutOrder = 4

local applyScene: (any) -> ()
local rebuildSceneList: () -> ()

rebuildSceneList = function()
	for _, c in sceneList:GetChildren() do
		if c:IsA("Frame") then c:Destroy() end
	end
	sceneEmpty.Visible = (#scenePresets == 0)

	for i, p in scenePresets do
		local row = Instance.new("Frame")
		row.BackgroundColor3 = Theme.color("InputBackground")
		row.BorderSizePixel = 0
		row.Size = UDim2.new(1, 0, 0, 28)
		row.LayoutOrder = i
		corner(row, 4)
		row.Parent = sceneList

		local nameLbl = Instance.new("TextLabel")
		nameLbl.BackgroundTransparency = 1
		nameLbl.TextColor3 = Theme.color("MainText")
		nameLbl.Font = Theme.FONT
		nameLbl.TextSize = 13
		nameLbl.TextXAlignment = Enum.TextXAlignment.Left
		nameLbl.TextTruncate = Enum.TextTruncate.AtEnd
		nameLbl.Text = p.name
		nameLbl.Size = UDim2.new(1, -146, 1, 0)
		nameLbl.Position = UDim2.new(0, 10, 0, 0)
		nameLbl.Parent = row

		local applyBtn = Instance.new("TextButton")
		applyBtn.AutoButtonColor = true
		applyBtn.BorderSizePixel = 0
		applyBtn.TextColor3 = Theme.color("MainText")
		applyBtn.Font = Theme.FONT_MED
		applyBtn.TextSize = 12
		applyBtn.Text = "Apply"
		applyBtn.Size = UDim2.new(0, 44, 0, 22)
		applyBtn.Position = UDim2.new(1, -138, 0, 3)
		corner(applyBtn, 4)
		applyBtn.Parent = row
		applyBtn.MouseButton1Click:Connect(function() applyScene(p) end)

		-- Update: overwrite this view with the current camera + size + Adjust.
		local updateBtn = Instance.new("TextButton")
		updateBtn.AutoButtonColor = true
		updateBtn.BorderSizePixel = 0
		updateBtn.TextColor3 = Theme.color("MainText")
		updateBtn.Font = Theme.FONT_MED
		updateBtn.TextSize = 12
		updateBtn.Text = "Update"
		updateBtn.Size = UDim2.new(0, 56, 0, 22)
		updateBtn.Position = UDim2.new(1, -90, 0, 3)
		corner(updateBtn, 4)
		updateBtn.Parent = row
		updateBtn.MouseButton1Click:Connect(function()
			local cam = Workspace.CurrentCamera
			if not cam then setStatus("No camera to save.", true); return end
			scenePresets[i] = Presets.sceneFromState(p.name, state, cam.CFrame, cam.FieldOfView)
			saveScenePresets()
			rebuildSceneList()
			setStatus("Updated view: " .. p.name)
		end)

		local delBtn = Instance.new("TextButton")
		delBtn.AutoButtonColor = true
		delBtn.BackgroundColor3 = Color3.fromRGB(120, 60, 60)
		delBtn.BorderSizePixel = 0
		delBtn.TextColor3 = Theme.color("MainText")
		delBtn.Font = Theme.FONT_BOLD
		delBtn.TextSize = 14
		delBtn.Text = "×"
		delBtn.Size = UDim2.new(0, 24, 0, 22)
		delBtn.Position = UDim2.new(1, -30, 0, 3)
		corner(delBtn, 4)
		delBtn.Parent = row
		delBtn.MouseButton1Click:Connect(function()
			table.remove(scenePresets, i)
			saveScenePresets()
			rebuildSceneList()
			setStatus("Deleted view: " .. p.name)
		end)
	end
end

applyScene = function(p)
	local v = p.values
	-- Switch to Whole view so the framing controls hide and capture uses the
	-- screen (not a model).
	if editor.applyCaptureMode then editor.applyCaptureMode("Whole view") end

	state.iconWidth = v.iconWidth
	state.iconHeight = v.iconHeight
	state.aspectRatio = v.aspectRatio
	state.fov = v.fov
	state.hueShift = v.hueShift
	state.saturation = v.saturation
	state.brightness = v.brightness
	state.contrast = v.contrast
	state.outlineThickness = v.outlineThickness
	state.outlineColor = Presets.color3FromRGB(v.outlineColor)
	state.outlineOpacity = v.outlineOpacity
	state.glowSize = v.glowSize
	state.glowOpacity = v.glowOpacity
	state.glowColor = Presets.color3FromRGB(v.glowColor)
	state.shadowOffset = v.shadowOffset
	state.shadowOpacity = v.shadowOpacity
	state.bgFill = v.bgFill
	state.bgColor1 = Presets.color3FromRGB(v.bgColor1)
	state.bgColor2 = Presets.color3FromRGB(v.bgColor2)

	widthBox.Text = tostring(state.iconWidth)
	heightBox.Text = tostring(state.iconHeight)
	aspectCycle.setValue(state.aspectRatio, false)
	cameraSliders.fov.setValue(state.fov, false)
	editor.hueSlider.setValue(state.hueShift, false)
	editor.satSlider.setValue(state.saturation, false)
	editor.brSlider.setValue(state.brightness, false)
	editor.ctSlider.setValue(state.contrast, false)
	editor.outlineWidthSlider.setValue(state.outlineThickness, false)
	editor.outlineOpSlider.setValue(state.outlineOpacity, false)
	editor.setOutlineColor(state.outlineColor, true)
	editor.syncEffectsFromState()
	if state.originalBuffer then
		editor.requestEditRender()
	end
	overlay.refresh()

	-- Tween the Studio camera to the saved placement.
	local cam = Workspace.CurrentCamera
	if cam then
		local target = Presets.cframeFromComponents(v.cam)
		cam.CameraType = Enum.CameraType.Scriptable
		local tweenInfo = TweenInfo.new(CENTER_TWEEN_TIME, Enum.EasingStyle.Quart, Enum.EasingDirection.Out)
		local tween = TweenService:Create(cam, tweenInfo, { FieldOfView = v.fov, CFrame = target })
		activeCameraTween = tween
		tween.Completed:Connect(function()
			if activeCameraTween == tween then activeCameraTween = nil end
		end)
		tween:Play()
	end
	setStatus("Applied view: " .. p.name)
end

sceneSaveBtn.MouseButton1Click:Connect(function()
	local cam = Workspace.CurrentCamera
	if not cam then setStatus("No camera to save.", true); return end
	local name = (sceneNameBox.Text:gsub("^%s+", ""):gsub("%s+$", ""))
	if name == "" then
		name = string.format("View %d", #scenePresets + 1)
	end
	table.insert(scenePresets, Presets.sceneFromState(name, state, cam.CFrame, cam.FieldOfView))
	saveScenePresets()
	sceneNameBox.Text = ""
	rebuildSceneList()
	setStatus("Saved view: " .. name)
end)

rebuildSceneList()

-- Show only the presets list matching the current capture mode (model presets in
-- Selected-model mode, whole-view presets in Whole view). applyMode calls this on
-- every mode change; we set the initial state here now that both sections exist.
editor.refreshPresetVisibility = function(mode: string)
	presetsSection.Visible = (mode == "Selected model")
	sceneSection.Visible = (mode == "Whole view")
end
editor.refreshPresetVisibility(state.captureSource)
end -- scene-presets subsystem

-- =====================================================================
-- Capture settings overlay (the PhotoBooth ConfigurationWindow pattern).
--
-- The dock proper is a RESULT surface: preview, actions, history, editing.
-- Every capture-time input — mode, size, background, camera, presets — lives
-- in this full-dock overlay, opened on demand and dismissed with Done. The
-- sections are the SAME instances built above; they are simply reparented
-- into the overlay's scroll, so all existing state wiring keeps working.
-- =====================================================================
do
	local settingsOverlay = Instance.new("Frame")
	settingsOverlay.BorderSizePixel = 0
	settingsOverlay.Size = UDim2.fromScale(1, 1)
	settingsOverlay.ZIndex = 60
	settingsOverlay.Visible = false
	Theme.apply(settingsOverlay, { BackgroundColor3 = "MainBackground" })
	settingsOverlay.Parent = root

	local titleBar = Instance.new("Frame")
	titleBar.BorderSizePixel = 0
	titleBar.Size = UDim2.new(1, 0, 0, 34)
	titleBar.ZIndex = 61
	Theme.apply(titleBar, { BackgroundColor3 = "Titlebar" })
	titleBar.Parent = settingsOverlay

	local titleLbl = Instance.new("TextLabel")
	titleLbl.BackgroundTransparency = 1
	titleLbl.Font = Theme.FONT_BOLD
	titleLbl.TextSize = 14
	titleLbl.TextXAlignment = Enum.TextXAlignment.Left
	titleLbl.Text = "Capture settings"
	titleLbl.Size = UDim2.new(1, -100, 1, 0)
	titleLbl.Position = UDim2.new(0, 12, 0, 0)
	titleLbl.ZIndex = 62
	Theme.apply(titleLbl, { TextColor3 = "MainText" })
	titleLbl.Parent = titleBar

	local doneBtn = makeButton("Done", titleBar)
	doneBtn.Size = UDim2.new(0, 76, 0, 24)
	doneBtn.AnchorPoint = Vector2.new(1, 0.5)
	doneBtn.Position = UDim2.new(1, -8, 0.5, 0)
	doneBtn.TextSize = 13
	doneBtn.ZIndex = 62
	Theme.apply(doneBtn, { BackgroundColor3 = "Accent", TextColor3 = "AccentText" })

	local settingsScroll = Instance.new("ScrollingFrame")
	settingsScroll.BackgroundTransparency = 1
	settingsScroll.BorderSizePixel = 0
	settingsScroll.Position = UDim2.new(0, 0, 0, 34)
	settingsScroll.Size = UDim2.new(1, 0, 1, -34)
	settingsScroll.CanvasSize = UDim2.new()
	settingsScroll.AutomaticCanvasSize = Enum.AutomaticSize.Y
	settingsScroll.ScrollBarThickness = 6
	settingsScroll.ZIndex = 61
	Theme.apply(settingsScroll, { ScrollBarImageColor3 = "ScrollBar" })
	settingsScroll.Parent = settingsOverlay
	do
		local p = Instance.new("UIPadding")
		p.PaddingTop = UDim.new(0, 12)
		p.PaddingBottom = UDim.new(0, 12)
		p.PaddingLeft = UDim.new(0, 12)
		p.PaddingRight = UDim.new(0, 12)
		p.Parent = settingsScroll
		local l = Instance.new("UIListLayout")
		l.Padding = UDim.new(0, 10)
		l.SortOrder = Enum.SortOrder.LayoutOrder
		l.Parent = settingsScroll
	end

	-- Adopt the setup sections built earlier (LayoutOrders 10..31 already
	-- sequence them: Selection, Icon size, Background, Camera, Presets, Scene
	-- presets).
	for _, s in { selSection, sizeSection, bgSection, cameraSection, presetsSection, sceneSection } do
		s.Parent = settingsScroll
	end

	editor.openCaptureSettings = function()
		settingsOverlay.Visible = true
	end
	doneBtn.MouseButton1Click:Connect(function()
		settingsOverlay.Visible = false
	end)
end

-- =====================================================================
-- Capture history strip (Result tab): every capture survives Retake; click a
-- thumbnail to restore it as the live capture. Rendered from state.history
-- (owned by Capture.luau's pushHistory); wrapped in do/end for the register
-- budget. editor.adoptHistory is wired to captureCtl.adopt right below.
-- =====================================================================
do
	local section = makeSection("History", tabCapture, 3)
	section.Visible = false
	local strip = Instance.new("Frame")
	strip.BackgroundTransparency = 1
	strip.Size = UDim2.new(1, 0, 0, 52)
	strip.Parent = section
	local layout = Instance.new("UIListLayout")
	layout.FillDirection = Enum.FillDirection.Horizontal
	layout.Padding = UDim.new(0, 6)
	layout.SortOrder = Enum.SortOrder.LayoutOrder
	layout.Parent = strip
	local hint = makeLabel("Click a shot to bring it back. Retake never discards work.", section)
	hint.TextSize = 11
	hint.TextColor3 = Theme.color("DimText")
	hint.Size = UDim2.new(1, 0, 0, 16)

	editor.refreshHistory = function()
		for _, c in strip:GetChildren() do
			if c:IsA("GuiObject") then c:Destroy() end
		end
		local history = state.history or {}
		section.Visible = #history > 0
		for i, entry in history do
			local b = Instance.new("ImageButton")
			b.BackgroundColor3 = Theme.color("InputBackground")
			b.BorderSizePixel = 0
			b.Size = UDim2.fromOffset(48, 48)
			b.LayoutOrder = i
			b.ScaleType = Enum.ScaleType.Fit
			if entry.thumbContent then
				b.ImageContent = entry.thumbContent
			end
			corner(b, 4)
			-- The live capture is history[1] right after a shot, but any entry
			-- can be adopted; a stroke marks the one currently on the canvas.
			if entry.buf == state.originalBuffer then
				stroke(b, Theme.color("SelectedBorder"), 2)
			end
			UI.addTooltip(b, (entry.name or "Scene") .. string.format("  (%d×%d)", entry.w, entry.h))
			b.MouseButton1Click:Connect(function()
				if editor.adoptHistory then
					editor.adoptHistory(entry)
					editor.refreshHistory()
				end
			end)
			b.Parent = strip
		end
	end
end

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
	readSolid = readSolid,
	-- Capture calls this when the user tries to capture during a playtest, which
	-- Roblox does not allow; we explain the editor-only workflow instead.
	onPlaytestBlocked = function()
		Dialogs.showPlaytestCapture(plugin, UI)
	end,
	onCaptureReady = function()
		if editor.refreshActionStates then editor.refreshActionStates() end
		if editor.refreshUploaderReadiness then editor.refreshUploaderReadiness() end
	end,
})
editor.adoptHistory = captureCtl.adopt

-- =====================================================================
-- Batch Export: batch-capture many models from a folder/selection with a saved
-- preset, then save and/or upload. Its own toolbar button + dock, built lazily
-- like the Library widget. All logic inline to avoid a separate ModuleScript.
-- Wrapped in do/end so its locals stay out of the main chunk's register budget.
-- =====================================================================
do
	local batchButton = toolbar:CreateButton(
		"Batch Export",
		"Open PixelForge - Batch Export",
		"rbxassetid://135005198461733"
	)
	-- Left-docked by default, same as the main dock. The boot reset below plus
	-- OverrideEnabledRestore keep the first open reliable.
	local batchInfo = DockWidgetPluginGuiInfo.new(
		Enum.InitialDockState.Left,
		false,
		true,
		480,
		760,
		380,
		480
	)
	local batchWidget = plugin:CreateDockWidgetPluginGui("PixelForgeBatchExport", batchInfo)
	batchWidget.Title = "PixelForge - Batch Export"
	batchWidget.Name = "PixelForgeBatchExport"

	local batchHandle: any = nil
	-- Same "click 2-3 times" fix as the main dock: veto Studio's async restore
	-- re-enabling this widget until the user's first real toolbar click.
	local batchUserReady = false
	-- True during the launch-time pane prime; both Enabled handlers ignore it.
	local batchPriming = true

	batchButton.Click:Connect(function()
		batchUserReady = true
		-- Batch capture is editor-only too; keep this dock shut during a playtest.
		if RunService:IsRunning() then
			return
		end
		batchWidget.Enabled = not batchWidget.Enabled
	end)
	-- Catch Studio restoring the dock on play-entry (mirrors the main dock guard).
	RunService.Heartbeat:Connect(function()
		if RunService:IsRunning() and batchWidget.Enabled then
			batchWidget.Enabled = false
		end
	end)
	batchWidget:GetPropertyChangedSignal("Enabled"):Connect(function()
		if batchPriming then return end
		if not batchUserReady and batchWidget.Enabled then
			batchWidget.Enabled = false
			return
		end
		batchButton:SetActive(batchWidget.Enabled)
		if not batchWidget.Enabled and batchHandle and batchHandle.onClose then
			pcall(batchHandle.onClose)
		end
	end)

	massExportActive = function() return batchWidget.Enabled end
	notifyMassBusy = function()
		if batchHandle and batchHandle.flashNotice then
			pcall(batchHandle.flashNotice, "Batch Export is open. Close it to use the main window.")
		end
	end
	batchWidget:GetPropertyChangedSignal("Enabled"):Connect(function()
		if batchPriming then return end
		if batchWidget.Enabled and widget.Enabled then
			widget.Enabled = false
		end
	end)
	-- Prime the left-docked pane at launch (same workaround as the main dock):
	-- briefly enable so Studio builds the pane, then disable before the first
	-- frame renders. batchPriming keeps both handlers from reacting to the cycle.
	batchWidget.Enabled = true
	task.defer(function()
		batchWidget.Enabled = false
		batchPriming = false
	end)

	local function frameTarget(model, v)
		local cam = Workspace.CurrentCamera
		if not cam then return end
		local cf = orbitTargetCFrame(model, v)
		cam.CameraType = Enum.CameraType.Scriptable
		cam.CFrame = cf
		cam.FieldOfView = v.fov
	end

	local STAGE_Y = Vector3.new(0, 2048, 0)
	local bui = UIModule.bind(batchWidget)
	local batchRunning = false
	local batchCancel = false

	local function batchBuild()
		batchHandle = { flashNotice = nil, onClose = nil }
		local root = Instance.new("Frame")
		root.BackgroundColor3 = Theme.color("MainBackground")
		root.BorderSizePixel = 0
		root.Size = UDim2.fromScale(1, 1)
		root.Parent = batchWidget
		local TH, SH = 30, 34
		local title = Instance.new("TextLabel")
		title.BackgroundColor3 = Theme.color("Titlebar")
		title.BorderSizePixel = 0
		title.TextColor3 = Theme.color("MainText")
		title.Font = Theme.FONT_BOLD
		title.TextSize = 13
		title.Text = "Batch Export"
		title.Size = UDim2.new(1, 0, 0, TH)
		title.Parent = root
		local banner = Instance.new("TextLabel")
		banner.BackgroundColor3 = Color3.fromRGB(214, 150, 45)
		banner.BorderSizePixel = 0
		banner.TextColor3 = Color3.fromRGB(25, 22, 12)
		banner.Font = Theme.FONT_BOLD
		banner.TextSize = 12
		banner.TextWrapped = true
		banner.Text = ""
		banner.Size = UDim2.new(1, 0, 0, TH)
		banner.ZIndex = 50
		banner.Visible = false
		banner.Parent = root
		local bnToken = 0
		batchHandle.flashNotice = function(text)
			banner.Text = text; banner.Visible = true; bnToken += 1
			local m = bnToken
			task.delay(4, function() if m == bnToken then banner.Visible = false end end)
		end
		local cnt = Instance.new("ScrollingFrame")
		cnt.BackgroundTransparency = 1; cnt.BorderSizePixel = 0
		cnt.Position = UDim2.new(0, 0, 0, TH)
		cnt.Size = UDim2.new(1, 0, 1, -TH - SH)
		cnt.CanvasSize = UDim2.new()
		cnt.AutomaticCanvasSize = Enum.AutomaticSize.Y
		cnt.ScrollBarThickness = 6
		cnt.ScrollBarImageColor3 = Theme.color("ScrollBar")
		cnt.Parent = root
		local cp = Instance.new("UIPadding"); cp.PaddingTop = UDim.new(0, 12); cp.PaddingBottom = UDim.new(0, 12)
		cp.PaddingLeft = UDim.new(0, 12); cp.PaddingRight = UDim.new(0, 12); cp.Parent = cnt
		local cl = Instance.new("UIListLayout"); cl.Padding = UDim.new(0, 10); cl.SortOrder = Enum.SortOrder.LayoutOrder; cl.Parent = cnt
		local sb = Instance.new("Frame"); sb.AnchorPoint = Vector2.new(0, 1); sb.Position = UDim2.new(0, 0, 1, 0)
		sb.Size = UDim2.new(1, 0, 0, SH); sb.BackgroundColor3 = Theme.color("Titlebar"); sb.BorderSizePixel = 0; sb.Parent = root
		local sl = Instance.new("TextLabel"); sl.BackgroundTransparency = 1; sl.TextColor3 = Theme.color("SubText")
		sl.Font = Theme.FONT; sl.TextSize = 12; sl.TextWrapped = true; sl.TextXAlignment = Enum.TextXAlignment.Left
		sl.Size = UDim2.new(1, -24, 1, 0); sl.Position = UDim2.new(0, 12, 0, 0); sl.Text = "Ready."; sl.Parent = sb
		local function setStatus(t, e)
			sl.Text = t; sl.TextColor3 = if e then Theme.color("ErrorText") else Theme.color("SubText")
		end
		local function clearCnt()
			for _, c in cnt:GetChildren() do if c:IsA("GuiObject") then c:Destroy() end end
		end

		local sources, presetName, exportName, outputMode = {}, nil, "", "Both"
		local namingMode = "Model name"
		local showIdTable = true
		local autoFit = false
		local OUTPUT_OPTS = { "Save locally", "Upload to Roblox", "Both" }
		local NAMING_OPTS = { "Model name", "Parent name", "Custom" }
		local customFormat = "{name}"
		-- Uploader detection must never block construction of this dock. Offline
		-- localhost requests can take seconds to fail, so setup renders first and
		-- an async check updates this cached state + its banner afterward.
		local helperState: any = nil
		local helperUiToken = 0

		local function gatherTargets(roots)
			local out, seen = {}, {}
			for _, inst in roots do
				if inst:IsA("Model") or inst:IsA("BasePart") then
					if not seen[inst] then seen[inst] = true; table.insert(out, inst) end
				else
					for _, d in inst:GetDescendants() do
						if d:IsA("Model") and not seen[d] then
							local anc, nested = d.Parent, false
							while anc and anc ~= inst do
								if anc:IsA("Model") then nested = true; break end
								anc = anc.Parent
							end
							if not nested then seen[d] = true; table.insert(out, d) end
						end
					end
				end
			end
			return out
		end

		local function findPreset(n)
			if not n then return nil end
			for _, p in presets do if p.name == n then return p end end
			return nil
		end

		local function sanitizeName(s)
			local o = {}
			for i = 1, #s do
				local b = string.byte(s, i)
				if b >= 32 and b <= 126 and b ~= 37
					and b ~= 47 and b ~= 92 and b ~= 58 and b ~= 42
					and b ~= 63 and b ~= 34 and b ~= 60 and b ~= 62 and b ~= 124 then
					o[#o + 1] = string.char(b)
				end
			end
			local r = table.concat(o)
			if r == "" then r = "Icon" end
			return r
		end

		local function resolveName(model, index)
			if namingMode == "Parent name" then
				return sanitizeName(if model.Parent then model.Parent.Name else model.Name)
			elseif namingMode == "Custom" then
				local s = customFormat
				s = string.gsub(s, "{name}", model.Name)
				s = string.gsub(s, "{parent}", if model.Parent then model.Parent.Name else "")
				s = string.gsub(s, "{index}", tostring(index))
				s = string.gsub(s, "{date}", os.date("%Y-%m-%d"))
				return sanitizeName(s)
			end
			return sanitizeName(model.Name)
		end

		local buildSetup
		-- Which pane the dock currently shows ("setup" / "capturing" / "review" /
		-- "done"). Reopening the dock only re-renders the setup pane; rebuilding
		-- mid-flow would destroy the Review grid or the Done report (IDs, errors,
		-- retry actions) with no way back.
		local batchStage = "setup"
		-- Library folder for the current export, created once at first publish and
		-- reused by retries/re-captures so one export never creates duplicate
		-- Library folders. Reset when a new export is set up.
		local batchFolderId = nil

		local function stageModel(t)
			local par, piv = t.Parent, t:GetPivot()
			t.Parent = Workspace
			local _, _, _, r00, r01, r02, r10, r11, r12, r20, r21, r22 = piv:GetComponents()
			t:PivotTo(CFrame.new(STAGE_Y.X, STAGE_Y.Y, STAGE_Y.Z, r00, r01, r02, r10, r11, r12, r20, r21, r22))
			return { target = t, parent = par, pivot = piv }
		end
		local function restoreModel(tk)
			pcall(function() tk.target:PivotTo(tk.pivot); tk.target.Parent = tk.parent end)
		end

		local function applyGrade(src, w, h, v)
			local c3f = Presets.color3FromRGB
			local has = v.hueShift ~= 0 or v.saturation ~= 0 or v.brightness ~= 0 or v.contrast ~= 0
			local wrk = if has then CaptureMath.applyHSV(src, w, h, v.hueShift, v.saturation, v.brightness, v.contrast) else nil
			if not wrk then wrk = buffer.create(w * h * 4); buffer.copy(wrk, 0, src, 0, w * h * 4) end
			local needsBleed = false
			local r = math.floor((v.outlineThickness or 0) + 0.5)
			if (v.outlineThickness or 0) > 0 and r < 1 then r = 1 end
			if r > 0 and (v.outlineOpacity or 0) > 0 then
				wrk = CaptureMath.applyOutline(wrk, w, h, r, c3f(v.outlineColor), v.outlineOpacity)
				needsBleed = true
			end
			-- Layered under-effects from the preset (same chain as renderEdits).
			local wantGlow = (v.glowSize or 0) > 0 and (v.glowOpacity or 0) > 0
			local wantShadow = (v.shadowOffset or 0) > 0 and (v.shadowOpacity or 0) > 0
			local wantBg = (v.bgFill or "None") ~= "None"
			if wantGlow or wantShadow or wantBg then
				local gc = c3f(v.glowColor)
				local c1 = c3f(v.bgColor1)
				local c2 = c3f(v.bgColor2)
				wrk = CaptureMath.applyEffects(wrk, w, h, {
					glowRadius = v.glowSize or 0,
					glowOpacity = if wantGlow then v.glowOpacity else 0,
					glowR = gc.R * 255, glowG = gc.G * 255, glowB = gc.B * 255,
					shadowOffset = v.shadowOffset or 0,
					shadowOpacity = if wantShadow then v.shadowOpacity else 0,
					bgMode = v.bgFill or "None",
					bgR = c1.R * 255, bgG = c1.G * 255, bgB = c1.B * 255,
					bg2R = c2.R * 255, bg2G = c2.G * 255, bg2B = c2.B * 255,
				})
				needsBleed = true
			end
			if needsBleed then
				-- applyOutline/applyEffects re-zero transparent RGB; re-flood so
				-- the exported icon keeps clean edges (see renderEdits).
				return CaptureMath.bleedAlpha(wrk, w, h)
			end
			return wrk
		end

		local function batchSignal(endpoint, headers)
			pcall(function()
				HttpService:RequestAsync({
					Url = "http://localhost:34890" .. endpoint,
					Method = "POST",
					Headers = headers or {},
					Body = "{}",
				})
			end)
		end

		local buildReview, buildDone

		local function runBatch()
			local preset = findPreset(presetName)
			if not preset then setStatus("Choose a preset.", true); return end
			if #sources == 0 then setStatus("Pick models first.", true); return end
			if exportName == "" then setStatus("Name the export.", true); return end
			local doSave = outputMode == "Save locally" or outputMode == "Both"
			local doUpload = outputMode == "Upload to Roblox" or outputMode == "Both"
			-- Re-probe the Uploader NOW rather than trusting the setup-time
			-- snapshot: it can be minutes old, and starting a long batch against
			-- a helper that has since died would fail every item instead of
			-- being blocked up front. getStatus yields this thread; the status
			-- line renders while it runs.
			setStatus("Checking the PixelForge Uploader…")
			local helper = uploader.getStatus()
			helperState = helper
			if not helper.running then setStatus("Start the PixelForge Uploader first.", true); return end
			if doUpload and not helper.configured then
				setStatus("The Uploader is in Save-only mode. Set up Roblox uploading or choose Save locally.", true)
				return
			end

			batchRunning = true; batchCancel = false
			batchStage = "capturing"
			clearCnt()
			local sec = bui.makeSection("Capturing", cnt, 1)
			local big = bui.makeLabel("Starting...", sec); big.TextColor3 = Theme.color("MainText")
			big.TextTruncate = Enum.TextTruncate.AtEnd
			local eta = bui.makeLabel("", sec); eta.TextColor3 = Theme.color("SubText"); eta.TextSize = 12
			local cancelBtn = bui.makeButton("Cancel", sec, Color3.fromRGB(120, 60, 60))
			cancelBtn.MouseButton1Click:Connect(function() batchCancel = true end)

			local v = preset.values
			local c3f = Presets.color3FromRGB
			local opts = {
				iconWidth = v.iconWidth, iconHeight = v.iconHeight,
				backgroundMode = v.backgroundMode,
				solidBg = c3f(v.solidBg),
				frameValues = v,
			}
			local cam = Workspace.CurrentCamera
			local camSaved = cam and {
				cf = cam.CFrame, fov = cam.FieldOfView, type = cam.CameraType,
				focus = cam.Focus, subject = cam.CameraSubject,
			} or nil

			task.spawn(function()
				local items = {}
				local total = #sources
				local t0 = os.clock()
				local curTk = nil
				local allOk, allErr = pcall(function()
					for i, model in sources do
						if batchCancel then break end
						if not model.Parent then continue end
						big.Text = string.format("Capturing %d / %d:  %s", i, total, model.Name)
						if i > 1 then
							local rem = (os.clock() - t0) / (i - 1) * (total - i + 1)
							eta.Text = string.format("About %ds left", math.ceil(rem))
						end
						curTk = stageModel(model)
						task.wait(0.15)
						local vModel = v
						if autoFit then
							-- Keep the preset's angle/fov/size, but refit distance + pan
							-- to this model's own bounds so every icon fills the frame.
							local fcam = Workspace.CurrentCamera
							local fvp = fcam and fcam.ViewportSize
							local fvpAR = (fvp and fvp.X > 0 and fvp.Y > 0) and (fvp.X / fvp.Y) or nil
							vModel = table.clone(v)
							vModel.orbitDistance, vModel.panX, vModel.panY = computeFitOrbit(model, v, fvpAR)
						end
						frameTarget(model, vModel)
						task.wait(0.05)
						local buf, capErr = captureCtl.captureTarget(model, opts)
						restoreModel(curTk); curTk = nil
						local n = resolveName(model, i)
						if buf then
							local graded = applyGrade(buf, v.iconWidth, v.iconHeight, v)
							table.insert(items, {
								name = n, model = model, buf = buffer.tostring(graded),
								ok = true, keep = true,
							})
						else
							table.insert(items, {
								name = n, model = model, buf = nil,
								ok = false, keep = false, capError = capErr,
							})
						end
						task.wait()
					end
				end)
				if curTk then pcall(function() restoreModel(curTk) end) end
				if cam and camSaved then
					pcall(function()
						cam.CameraType = Enum.CameraType.Scriptable
						cam.CFrame = camSaved.cf
						cam.FieldOfView = camSaved.fov
						cam.Focus = camSaved.focus
						if camSaved.subject then cam.CameraSubject = camSaved.subject end
					end)
					task.wait()
					pcall(function() cam.CameraType = camSaved.type end)
				end

				batchRunning = false
				local hasAny = false
				for _, it in items do if it.ok then hasAny = true; break end end
				if not hasAny then
					buildSetup()
					setStatus("Nothing captured.", true); return
				end
				buildReview(items, v, doSave, doUpload)
			end)
		end

		buildReview = function(items, v, doSave, doUpload)
			batchStage = "review"
			clearCnt()
			local THUMB = 96

			local function countKept()
				local n = 0
				for _, it in items do if it.keep and it.ok then n += 1 end end
				return n
			end

			local section = bui.makeSection("Review", cnt, 1)
			local intro = bui.makeLabel("", section)
			intro.TextWrapped = true
			intro.TextColor3 = Color3.fromRGB(180, 182, 195)
			intro.Size = UDim2.new(1, 0, 0, 34)
			local function refreshIntro()
				local ok = 0
				for _, it in items do if it.ok then ok += 1 end end
				intro.Text = string.format("Uncheck any that didn't turn out. Keeping %d of %d.", countKept(), ok)
			end
			refreshIntro()

			local toggleRow = Instance.new("Frame")
			toggleRow.BackgroundTransparency = 1
			toggleRow.Size = UDim2.new(1, 0, 0, 26)
			toggleRow.Parent = section
			local allBtn = bui.makeButton("Keep all", toggleRow)
			allBtn.Size = UDim2.new(0.5, -3, 1, 0)
			local noneBtn = bui.makeButton("Keep none", toggleRow)
			noneBtn.Size = UDim2.new(0.5, -3, 1, 0)
			noneBtn.Position = UDim2.new(0.5, 3, 0, 0)

			local grid = Instance.new("Frame")
			grid.BackgroundTransparency = 1
			grid.AutomaticSize = Enum.AutomaticSize.Y
			grid.Size = UDim2.new(1, 0, 0, 0)
			grid.Parent = section
			local gl = Instance.new("UIGridLayout")
			gl.CellSize = UDim2.fromOffset(THUMB, THUMB + 26)
			gl.CellPadding = UDim2.fromOffset(8, 8)
			gl.SortOrder = Enum.SortOrder.LayoutOrder
			gl.Parent = grid

			local checkerImg = nil
			pcall(function()
				local ci = AssetService:CreateEditableImage({ Size = Vector2.new(16, 16) })
				local px = buffer.create(16 * 16 * 4)
				for y = 0, 15 do
					for x = 0, 15 do
						local c = if (math.floor(x / 8) + math.floor(y / 8)) % 2 == 0 then 45 else 35
						local off = (y * 16 + x) * 4
						buffer.writeu8(px, off, c); buffer.writeu8(px, off + 1, c)
						buffer.writeu8(px, off + 2, c); buffer.writeu8(px, off + 3, 255)
					end
				end
				ci:WritePixelsBuffer(Vector2.zero, Vector2.new(16, 16), px)
				checkerImg = ci
			end)

			local thumbImages = {}
			local cardRefreshers = {}

			for idx, it in items do
				local card = Instance.new("TextButton")
				card.AutoButtonColor = false
				card.Text = ""
				card.BackgroundColor3 = Theme.color("InputBackground")
				card.BorderSizePixel = 0
				card.LayoutOrder = idx
				bui.corner(card, 6)
				local cardStroke = bui.stroke(card, Color3.fromRGB(70, 73, 88), 1)
				card.Parent = grid

				local thumbHolder = Instance.new("Frame")
				thumbHolder.BackgroundColor3 = Color3.fromRGB(20, 22, 28)
				thumbHolder.BorderSizePixel = 0
				thumbHolder.Size = UDim2.new(1, -12, 0, 80)
				thumbHolder.Position = UDim2.new(0, 6, 0, 6)
				thumbHolder.ClipsDescendants = true
				bui.corner(thumbHolder, 4)
				thumbHolder.Parent = card

				local thumbImg = nil
				if it.ok and it.buf then
					local ok2, ei = pcall(function()
						return AssetService:CreateEditableImage({ Size = Vector2.new(THUMB, THUMB) })
					end)
					if ok2 and ei then
						local small = CaptureMath.resizeAndCrop(
							buffer.fromstring(it.buf), v.iconWidth, v.iconHeight,
							0, 0, v.iconWidth, v.iconHeight, THUMB, THUMB
						)
						pcall(function() ei:WritePixelsBuffer(Vector2.zero, Vector2.new(THUMB, THUMB), small) end)
						thumbImages[idx] = ei
						if checkerImg then
							local ck = Instance.new("ImageLabel")
							ck.BackgroundTransparency = 1; ck.BorderSizePixel = 0
							ck.ScaleType = Enum.ScaleType.Tile
							ck.TileSize = UDim2.fromOffset(16, 16)
							ck.ImageContent = Content.fromObject(checkerImg)
							ck.Size = UDim2.fromScale(1, 1)
							ck.Parent = thumbHolder
						end
						thumbImg = Instance.new("ImageLabel")
						thumbImg.BackgroundTransparency = 1
						thumbImg.ScaleType = Enum.ScaleType.Fit
						thumbImg.Size = UDim2.fromScale(1, 1)
						thumbImg.ImageContent = Content.fromObject(ei)
						thumbImg.Parent = thumbHolder
					end
				else
					local fail = Instance.new("TextLabel")
					fail.BackgroundTransparency = 1
					fail.TextColor3 = Color3.fromRGB(235, 140, 140)
					fail.Font = Theme.FONT; fail.TextSize = 11
					fail.TextWrapped = true; fail.Text = "capture failed"
					fail.Size = UDim2.fromScale(1, 1)
					fail.Parent = thumbHolder
				end

				local nameLbl = Instance.new("TextLabel")
				nameLbl.BackgroundTransparency = 1
				nameLbl.TextColor3 = if it.ok then Color3.fromRGB(220, 222, 232) else Color3.fromRGB(120, 120, 130)
				nameLbl.Font = Theme.FONT; nameLbl.TextSize = 11
				nameLbl.TextTruncate = Enum.TextTruncate.AtEnd
				nameLbl.Text = it.name
				nameLbl.Size = UDim2.new(1, -12, 0, 16)
				nameLbl.Position = UDim2.new(0, 6, 0, THUMB - 10)
				nameLbl.Parent = card

				local check = Instance.new("TextLabel")
				check.BackgroundTransparency = 1
				check.Font = Theme.FONT_BOLD; check.TextSize = 13
				check.TextXAlignment = Enum.TextXAlignment.Right
				check.Size = UDim2.new(1, -12, 0, 16)
				check.Position = UDim2.new(0, 6, 1, -18)
				check.Parent = card

				local function refresh()
					if not it.ok then
						cardStroke.Color = Color3.fromRGB(80, 55, 55)
						check.Text = ""; check.TextColor3 = Color3.fromRGB(100, 100, 110)
						if thumbImg then thumbImg.ImageTransparency = 0.7 end
					elseif it.keep then
						cardStroke.Color = Color3.fromRGB(90, 170, 110)
						check.Text = "✓ keep"
						check.TextColor3 = Theme.color("SuccessText")
						if thumbImg then thumbImg.ImageTransparency = 0 end
					else
						cardStroke.Color = Color3.fromRGB(70, 73, 88)
						check.Text = "skip"
						check.TextColor3 = Color3.fromRGB(140, 142, 155)
						if thumbImg then thumbImg.ImageTransparency = 0.55 end
					end
				end
				refresh()
				cardRefreshers[idx] = refresh

				card.MouseButton1Click:Connect(function()
					if not it.ok then return end
					it.keep = not it.keep
					refresh(); refreshIntro()
				end)
			end

			allBtn.MouseButton1Click:Connect(function()
				for _, it in items do if it.ok then it.keep = true end end
				for _, r in cardRefreshers do r() end
				refreshIntro()
			end)
			noneBtn.MouseButton1Click:Connect(function()
				for _, it in items do it.keep = false end
				for _, r in cardRefreshers do r() end
				refreshIntro()
			end)

			local actSec = bui.makeSection("Export", cnt, 2)
			local go = bui.makeButton("Export kept", actSec, Theme.color("Accent"))
			go.Size = UDim2.new(1, 0, 0, 38); go.TextSize = 15
			go.MouseButton1Click:Connect(function()
				if batchRunning then return end
				local kept = {}
				for _, it in items do
					if it.keep and it.ok then table.insert(kept, it) end
				end
				if #kept == 0 then setStatus("Nothing kept.", true); return end
				for _, ei in thumbImages do pcall(function() ei:Destroy() end) end
				if checkerImg then pcall(function() checkerImg:Destroy() end) end
				buildDone(kept, items, v, doSave, doUpload)
			end)

			local backBtn = bui.makeButton("Back to setup", actSec)
			backBtn.MouseButton1Click:Connect(function()
				for _, ei in thumbImages do pcall(function() ei:Destroy() end) end
				if checkerImg then pcall(function() checkerImg:Destroy() end) end
				buildSetup()
			end)

			setStatus(string.format("%d / %d kept. Click icons to skip, then Export.", countKept(), #items))
		end

		buildDone = function(kept, allItems, v, doSave, doUpload)
			batchRunning = true; batchCancel = false
			batchStage = "done"
			clearCnt()
			local sec = bui.makeSection("Publishing", cnt, 1)
			local big = bui.makeLabel("Starting...", sec); big.TextColor3 = Theme.color("MainText")
			big.TextTruncate = Enum.TextTruncate.AtEnd
			local eta = bui.makeLabel("", sec); eta.TextColor3 = Theme.color("SubText"); eta.TextSize = 12
			local cancelBtn = bui.makeButton("Cancel", sec, Color3.fromRGB(120, 60, 60))
			cancelBtn.MouseButton1Click:Connect(function() batchCancel = true end)

			task.spawn(function()
				local stepsPerItem = (if doSave then 1 else 0) + (if doUpload then 1 else 0)
				local batchTotal = #kept * stepsPerItem
				batchSignal("/batch-start?total=" .. tostring(batchTotal), {
					["x-pf-total"] = tostring(batchTotal),
					["x-pf-name"] = exportName,
				})

				local results = {}
				-- One Library folder per export, created lazily and REUSED by
				-- retries (batchFolderId) so retrying failures cannot create a
				-- duplicate folder next to the one already holding successes.
				-- An EXISTING folder with the export's name is adopted instead of
				-- duplicated, so re-running an export (new models, same name)
				-- merges into the same Library folder.
				if doUpload and not batchFolderId then
					pcall(function()
						for _, f in library.getFolders() do
							if f.name == exportName then
								batchFolderId = f.id
								break
							end
						end
						if not batchFolderId then
							local f = library.addFolder(exportName)
							batchFolderId = f.id
						end
					end)
				end
				local folderId = batchFolderId
				local pubT0 = os.clock()
				for i, it in kept do
					if batchCancel then break end
					big.Text = string.format("Publishing %d / %d:  %s", i, #kept, it.name)
					if i > 1 then
						local rem = (os.clock() - pubT0) / (i - 1) * (#kept - i + 1)
						eta.Text = string.format("About %ds left", math.ceil(rem))
					end
					-- Per-step progress lives on the item record itself (savedOk /
					-- uploadedOk survive into "Retry failed", which passes the same
					-- records back). Without this, retrying a failed upload in
					-- "Both" mode re-saved the already-written PNG as "name (2).png".
					local r = {
						name = it.name, model = it.model,
						saved = it.savedOk == true, uploaded = it.uploadedOk == true,
						imageId = it.imageId, error = nil,
					}
					if doSave and not it.savedOk then
						local sok, sp = uploader.save(it.buf, {
							width = v.iconWidth, height = v.iconHeight,
							name = it.name, subdir = exportName,
						})
						if sok then it.savedOk = true; r.saved = true; r.path = sp
						else r.error = sp end
					end
					if doUpload and not r.error and not it.uploadedOk then
						local uok, uid = uploader.upload(it.buf, {
							width = v.iconWidth, height = v.iconHeight,
							name = it.name,
						})
						if uok then
							it.uploadedOk = true; it.imageId = uid
							r.uploaded = true; r.imageId = uid
							pcall(function() library.addItem(uid, it.name, folderId) end)
						else
							r.error = uid
						end
					end
					table.insert(results, r)
					task.wait(0.15)
				end
				eta.Text = ""
				batchSignal("/batch-end")

				batchRunning = false
				clearCnt()

				local savedN, uploadedN, failedN = 0, 0, 0
				local failedItems = {}
				local skipped = {}
				local capFailed = {}
				for _, r in results do
					if r.saved then savedN += 1 end
					if r.uploaded then uploadedN += 1 end
					if r.error then failedN += 1; table.insert(failedItems, r) end
				end
				for _, it in allItems do
					if it.ok and not it.keep then table.insert(skipped, it) end
					if not it.ok then table.insert(capFailed, it) end
				end

				local doneSec = bui.makeSection("Done", cnt, 1)
				local parts = {}
				if savedN > 0 then table.insert(parts, string.format("%d saved", savedN)) end
				if uploadedN > 0 then table.insert(parts, string.format("%d uploaded", uploadedN)) end
				if failedN > 0 then table.insert(parts, string.format("%d failed", failedN)) end
				if #skipped > 0 then table.insert(parts, string.format("%d skipped", #skipped)) end
				if #capFailed > 0 then table.insert(parts, string.format("%d capture failed", #capFailed)) end
				local sumText = table.concat(parts, ", ") .. "."
				local sumLbl = bui.makeLabel(sumText, doneSec)
				sumLbl.TextWrapped = true; sumLbl.Size = UDim2.new(1, 0, 0, 32)
				sumLbl.TextColor3 = if failedN == 0 and #capFailed == 0
					then Theme.color("SuccessText")
					else Theme.color("WarningText")

				if doSave and savedN > 0 then
					local saveLbl = bui.makeLabel("PNGs saved to the Uploader's save folder.", doneSec)
					saveLbl.TextWrapped = true; saveLbl.TextSize = 12
					saveLbl.TextColor3 = Theme.color("SubText"); saveLbl.Size = UDim2.new(1, 0, 0, 22)
				end

				if doUpload and uploadedN > 0 then
					local libLbl = bui.makeLabel(
						string.format("Added to Library folder \"%s\".", exportName), doneSec
					)
					libLbl.TextWrapped = true; libLbl.TextSize = 12
					libLbl.TextColor3 = Theme.color("SuccessText"); libLbl.Size = UDim2.new(1, 0, 0, 22)
				end

				-- ID table. Roblox silently truncates TextBox.Text at 16,384 chars,
				-- so the table is shown inline only when the ACTUAL text fits (with
				-- headroom) — an entry count is the wrong proxy: 50 long-named icons
				-- can bust the cap while 300 short ones fit. Oversized tables are
				-- written to a .txt on disk via the Uploader instead (bug: a 334-icon
				-- export lost its last ~50 entries to the cap).
				local ID_TABLE_INLINE_MAX_CHARS = 15000
				if showIdTable and uploadedN > 0 then
					local idSec = bui.makeSection("ID table", cnt, 2)
					local lines = { "return {" }
					for _, r in results do
						if r.imageId then
							table.insert(lines, string.format('\t["%s"] = "rbxassetid://%s",', r.name, r.imageId))
						end
					end
					table.insert(lines, "}")
					local idText = table.concat(lines, "\n")
					if #idText > ID_TABLE_INLINE_MAX_CHARS then
						local tok, pathOrErr = uploader.saveText(idText, {
							name = exportName .. " icon ids",
							subdir = exportName,
						})
						local msgLbl = bui.makeLabel("", idSec)
						msgLbl.TextWrapped = true; msgLbl.TextSize = 12
						-- Auto-height: a long save path (or error) must never clip.
						msgLbl.AutomaticSize = Enum.AutomaticSize.Y
						msgLbl.Size = UDim2.new(1, 0, 0, 0)
						if tok then
							msgLbl.Text = string.format("Too many icons to show here — the %d icon IDs were saved to a local file:\n%s", uploadedN, pathOrErr)
							msgLbl.TextColor3 = Theme.color("SuccessText")
						else
							msgLbl.Text = "Too many icons to show the ID table here, and saving it to a file failed: " .. pathOrErr
							msgLbl.TextColor3 = Theme.color("WarningText")
						end
					else
						local idBox = Instance.new("TextBox")
						idBox.BackgroundColor3 = Theme.color("InputBackground"); idBox.BorderSizePixel = 0
						idBox.TextColor3 = Color3.fromRGB(200, 210, 230); idBox.Font = Enum.Font.Code
						idBox.TextSize = 12; idBox.ClearTextOnFocus = false; idBox.TextEditable = false
						idBox.TextXAlignment = Enum.TextXAlignment.Left; idBox.TextYAlignment = Enum.TextYAlignment.Top
						idBox.TextWrapped = true; idBox.Text = idText
						local lineH = 15
						idBox.Size = UDim2.new(1, 0, 0, math.max(60, (#lines) * lineH + 16))
						local idp = Instance.new("UIPadding"); idp.PaddingTop = UDim.new(0, 6); idp.PaddingBottom = UDim.new(0, 6)
						idp.PaddingLeft = UDim.new(0, 8); idp.PaddingRight = UDim.new(0, 8); idp.Parent = idBox
						bui.corner(idBox, 4); idBox.Parent = idSec
						local hint = bui.makeLabel("Click the box, Ctrl+A, Ctrl+C to copy.", idSec)
						hint.TextSize = 11; hint.TextColor3 = Theme.color("DimText"); hint.Size = UDim2.new(1, 0, 0, 18)
					end
				end

				-- Failed items with Select in Explorer
				if failedN > 0 then
					local fSec = bui.makeSection("Failed", cnt, 3)
					for _, r in failedItems do
						local row = Instance.new("Frame")
						row.BackgroundTransparency = 1; row.Size = UDim2.new(1, 0, 0, 22); row.Parent = fSec
						local fl = Instance.new("TextLabel")
						fl.BackgroundTransparency = 1; fl.TextColor3 = Theme.color("ErrorText")
						fl.Font = Theme.FONT; fl.TextSize = 12; fl.TextXAlignment = Enum.TextXAlignment.Left
						fl.Text = r.name; fl.Size = UDim2.new(1, -60, 1, 0); fl.Parent = row
						if r.model and r.model.Parent then
							local sb = Instance.new("TextButton")
							sb.BackgroundColor3 = Theme.color("Button"); sb.BorderSizePixel = 0
							sb.TextColor3 = Theme.color("SubText"); sb.Font = Theme.FONT
							sb.TextSize = 11; sb.Text = "Select"; sb.Size = UDim2.new(0, 50, 0, 18)
							sb.Position = UDim2.new(1, -50, 0, 2)
							bui.corner(sb, 3); sb.Parent = row
							sb.MouseButton1Click:Connect(function()
								pcall(function() Selection:Set({ r.model }) end)
							end)
						end
					end
					local fHint = bui.makeLabel("Check the Uploader terminal for details.", fSec)
					fHint.TextWrapped = true; fHint.TextSize = 11
					fHint.TextColor3 = Color3.fromRGB(150, 130, 120); fHint.Size = UDim2.new(1, 0, 0, 22)
				end

				-- Capture failed with Select in Explorer
				if #capFailed > 0 then
					local cSec = bui.makeSection("Capture failed", cnt, 4)
					for _, it in capFailed do
						local row = Instance.new("Frame")
						row.BackgroundTransparency = 1; row.Size = UDim2.new(1, 0, 0, 22); row.Parent = cSec
						local cl = Instance.new("TextLabel")
						cl.BackgroundTransparency = 1; cl.TextColor3 = Theme.color("WarningText")
						cl.Font = Theme.FONT; cl.TextSize = 12; cl.TextXAlignment = Enum.TextXAlignment.Left
						cl.Text = it.name; cl.Size = UDim2.new(1, -60, 1, 0); cl.Parent = row
						if it.model and it.model.Parent then
							local sb = Instance.new("TextButton")
							sb.BackgroundColor3 = Theme.color("Button"); sb.BorderSizePixel = 0
							sb.TextColor3 = Theme.color("SubText"); sb.Font = Theme.FONT
							sb.TextSize = 11; sb.Text = "Select"; sb.Size = UDim2.new(0, 50, 0, 18)
							sb.Position = UDim2.new(1, -50, 0, 2)
							bui.corner(sb, 3); sb.Parent = row
							sb.MouseButton1Click:Connect(function()
								pcall(function() Selection:Set({ it.model }) end)
							end)
						end
					end
				end

				-- Actions
				local actSec = bui.makeSection("", cnt, 5)
				if failedN > 0 then
					local retryBtn = bui.makeButton("Retry failed", actSec, Theme.color("Accent"))
					retryBtn.MouseButton1Click:Connect(function()
						if batchRunning then return end
						local retryItems = {}
						for _, r in failedItems do
							for _, it in allItems do
								if it.model == r.model and it.buf then
									-- Pass the ORIGINAL record (not a copy) so its
									-- savedOk/uploadedOk progress carries into the
									-- retry and completed steps are not redone.
									it.keep = true
									table.insert(retryItems, it)
									break
								end
							end
						end
						if #retryItems == 0 then setStatus("Nothing to retry.", true); return end
						buildDone(retryItems, allItems, v, doSave, doUpload)
					end)
				end
				if #skipped > 0 then
					local recapBtn = bui.makeButton("Re-capture skipped", actSec)
					recapBtn.MouseButton1Click:Connect(function()
						if batchRunning then return end
						sources = {}
						for _, it in skipped do
							if it.model and it.model.Parent then table.insert(sources, it.model) end
						end
						if #sources == 0 then setStatus("Skipped models no longer exist.", true); return end
						runBatch()
					end)
				end
				local newBtn = bui.makeButton("New export", actSec)
				newBtn.MouseButton1Click:Connect(function()
					sources = {}; exportName = ""; presetName = nil
					namingMode = "Model name"; customFormat = "{name}"; showIdTable = true; autoFit = false
					buildSetup()
				end)
				setStatus(if failedN == 0 then "Finished." else string.format("Finished with %d error%s.", failedN, if failedN == 1 then "" else "s"), failedN > 0)
			end)
		end

		buildSetup = function()
			batchStage = "setup"
			batchFolderId = nil
			clearCnt(); batchCancel = false
			local helperSec = bui.makeSection("Uploader", cnt, 0)
			local helperLabel = bui.makeLabel("Checking Uploader in the background...", helperSec)
			helperLabel.TextWrapped = true; helperLabel.Size = UDim2.new(1, 0, 0, 44)
			local helperSetup = bui.makeButton("Uploader setup help", helperSec)
			helperSetup.Visible = false
			helperSetup.MouseButton1Click:Connect(openConfigureUpload)
			local helperRetry = bui.makeButton("I started it, re-check", helperSec)
			helperRetry.Visible = false
			local function showHelper(helper)
				helperState = helper
				if helper.running and helper.configured then
					helperSec.Visible = false
				elseif helper.running then
					helperSec.Visible = true
					helperLabel.Text = "Uploader is running in Save-only mode. Local PNG batches are ready; set up uploading before choosing Upload or Both."
					helperLabel.TextColor3 = Theme.color("SaveOnlyText")
					helperSetup.Visible = true
					helperRetry.Visible = true
				else
					helperSec.Visible = true
					helperLabel.Text = "Batch Export needs the PixelForge Uploader running. The rest of setup is ready while you start it."
					helperLabel.TextColor3 = Theme.color("WarningText")
					helperSetup.Visible = true
					helperRetry.Visible = true
				end
			end
			local function checkHelper()
				helperUiToken += 1
				local token = helperUiToken
				helperSec.Visible = true
				helperLabel.Text = "Checking Uploader in the background..."
				helperLabel.TextColor3 = Theme.color("SubText")
				helperSetup.Visible = false
				helperRetry.Visible = false
				task.spawn(function()
					local helper = uploader.getStatus()
					task.defer(function()
						if token ~= helperUiToken or not helperSec.Parent then return end
						showHelper(helper)
					end)
				end)
			end
			helperRetry.MouseButton1Click:Connect(checkHelper)
			if helperState then showHelper(helperState) else checkHelper() end
			local refreshNaming = nil
			local srcSec = bui.makeSection("Models", cnt, 1)
			local srcLbl = bui.makeLabel("Select a folder or models in Explorer.", srcSec)
			srcLbl.TextWrapped = true; srcLbl.Size = UDim2.new(1, 0, 0, 32)
			-- LIVE selection binding: the pane mirrors the Explorer selection the
			-- whole time setup is visible (the old flow required a manual "Use
			-- Explorer selection" click after every change — pure friction).
			local function refreshSrc()
				sources = gatherTargets(Selection:Get())
				if #sources == 0 then
					srcLbl.Text = "Select a folder or models in Explorer."
					srcLbl.TextColor3 = Color3.fromRGB(180, 180, 190)
				else
					srcLbl.Text = string.format("%d model%s ready from your selection.", #sources, if #sources == 1 then "" else "s")
					srcLbl.TextColor3 = Theme.color("SuccessText")
				end
				if refreshNaming then refreshNaming() end
			end
			local srcConn
			srcConn = Selection.SelectionChanged:Connect(function()
				-- Self-disposing: the connection dies with the setup pane (the
				-- other panes must keep their captured list stable regardless of
				-- what the user clicks in Explorer mid-run).
				if batchStage ~= "setup" or not srcLbl.Parent then
					if srcConn then srcConn:Disconnect(); srcConn = nil end
					return
				end
				refreshSrc()
			end)
			refreshSrc()

			local nmSec = bui.makeSection("Export name", cnt, 2)
			local nmBox = Instance.new("TextBox")
			nmBox.BackgroundColor3 = Theme.color("InputBackground"); nmBox.BorderSizePixel = 0
			nmBox.TextColor3 = Theme.color("MainText"); nmBox.PlaceholderText = "e.g. World 1 Pets"
			nmBox.PlaceholderColor3 = Theme.color("DimText"); nmBox.Font = Theme.FONT
			nmBox.TextSize = 13; nmBox.Text = exportName; nmBox.ClearTextOnFocus = false
			nmBox.TextXAlignment = Enum.TextXAlignment.Left; nmBox.Size = UDim2.new(1, 0, 0, 28)
			local np = Instance.new("UIPadding"); np.PaddingLeft = UDim.new(0, 8); np.PaddingRight = UDim.new(0, 8); np.Parent = nmBox
			bui.corner(nmBox, 4); nmBox.Parent = nmSec
			nmBox.FocusLost:Connect(function() exportName = nmBox.Text:gsub("^%s+", ""):gsub("%s+$", "") end)

			local nameSec = bui.makeSection("Icon naming", cnt, 3)
			local previewLbl = bui.makeLabel("", nameSec)
			previewLbl.TextSize = 11; previewLbl.TextColor3 = Theme.color("SuccessText")
			previewLbl.TextWrapped = true; previewLbl.Size = UDim2.new(1, 0, 0, 16)
			previewLbl.LayoutOrder = 5
			local cfLabel = bui.makeLabel("Format: {name} {parent} {index} {date}", nameSec)
			cfLabel.TextSize = 11; cfLabel.TextColor3 = Theme.color("DimText"); cfLabel.Size = UDim2.new(1, 0, 0, 16)
			cfLabel.LayoutOrder = 10
			local cfBox = Instance.new("TextBox")
			cfBox.BackgroundColor3 = Theme.color("InputBackground"); cfBox.BorderSizePixel = 0
			cfBox.TextColor3 = Theme.color("MainText"); cfBox.PlaceholderText = "{name}"
			cfBox.PlaceholderColor3 = Theme.color("DimText"); cfBox.Font = Enum.Font.Code
			cfBox.TextSize = 12; cfBox.Text = customFormat; cfBox.ClearTextOnFocus = false
			cfBox.TextXAlignment = Enum.TextXAlignment.Left; cfBox.Size = UDim2.new(1, 0, 0, 26)
			cfBox.LayoutOrder = 11
			local cfp = Instance.new("UIPadding"); cfp.PaddingLeft = UDim.new(0, 8); cfp.PaddingRight = UDim.new(0, 8); cfp.Parent = cfBox
			bui.corner(cfBox, 4); cfBox.Parent = nameSec
			cfBox:GetPropertyChangedSignal("Text"):Connect(function()
				customFormat = cfBox.Text
				if refreshNaming then refreshNaming() end
			end)
			cfBox.FocusLost:Connect(function()
				local t = cfBox.Text:gsub("^%s+", ""):gsub("%s+$", "")
				if t == "" then t = "{name}" end
				customFormat = t; cfBox.Text = t
			end)
			refreshNaming = function()
				local isCustom = namingMode == "Custom"
				cfLabel.Visible = isCustom
				cfBox.Visible = isCustom
				local sample = if #sources > 0 then sources[1] else nil
				if sample then
					previewLbl.Text = "Preview: " .. resolveName(sample, 1)
					previewLbl.Visible = true
				else
					previewLbl.Text = ""
					previewLbl.Visible = false
				end
			end
			bui.makeDropdown(nameSec, { label = "Naming", options = NAMING_OPTS, default = namingMode, onChange = function(val)
				namingMode = val
				refreshNaming()
			end })
			refreshNaming()

			local pSec = bui.makeSection("Preset", cnt, 4)
			local pl = presets
			if #pl == 0 then
				local n = bui.makeLabel("No presets yet. Save one in the main window.", pSec)
				n.TextWrapped = true; n.TextColor3 = Theme.color("WarningText"); n.Size = UDim2.new(1, 0, 0, 36)
			else
				local pn = {}; for _, p in pl do table.insert(pn, p.name) end
				if not presetName or not findPreset(presetName) then presetName = pn[1] end
				bui.makeDropdown(pSec, { label = "Use preset", options = pn, default = presetName, onChange = function(val) presetName = val end })

				-- Auto-fit: keep the preset's angle, but resize the framing per model
				-- so every model fills the icon regardless of how big or small it is.
				local fitRow = Instance.new("Frame")
				fitRow.BackgroundTransparency = 1; fitRow.Size = UDim2.new(1, 0, 0, 24); fitRow.Parent = pSec
				local fitCheck = Instance.new("TextButton")
				fitCheck.BackgroundColor3 = Theme.color("Button"); fitCheck.BorderSizePixel = 0
				fitCheck.Size = UDim2.new(0, 20, 0, 20); fitCheck.Position = UDim2.new(0, 0, 0, 2)
				fitCheck.Font = Theme.FONT_BOLD; fitCheck.TextSize = 14
				fitCheck.TextColor3 = Theme.color("SuccessText")
				fitCheck.Text = if autoFit then "✓" else ""
				bui.corner(fitCheck, 3); fitCheck.Parent = fitRow
				local fitLbl = Instance.new("TextLabel")
				fitLbl.BackgroundTransparency = 1; fitLbl.TextColor3 = Theme.color("MainText")
				fitLbl.Font = Theme.FONT; fitLbl.TextSize = 12
				fitLbl.TextXAlignment = Enum.TextXAlignment.Left
				fitLbl.Text = "Auto-fit each model to the frame"; fitLbl.Size = UDim2.new(1, -28, 1, 0)
				fitLbl.Position = UDim2.new(0, 28, 0, 0); fitLbl.Parent = fitRow
				fitCheck.MouseButton1Click:Connect(function()
					autoFit = not autoFit
					fitCheck.Text = if autoFit then "✓" else ""
				end)
			end

			local oSec = bui.makeSection("Output", cnt, 5)
			bui.makeDropdown(oSec, { label = "Save / upload", options = OUTPUT_OPTS, default = outputMode, onChange = function(val) outputMode = val end })
			local idRow = Instance.new("Frame")
			idRow.BackgroundTransparency = 1; idRow.Size = UDim2.new(1, 0, 0, 24); idRow.Parent = oSec
			local idCheck = Instance.new("TextButton")
			idCheck.BackgroundColor3 = Theme.color("Button"); idCheck.BorderSizePixel = 0
			idCheck.Size = UDim2.new(0, 20, 0, 20); idCheck.Position = UDim2.new(0, 0, 0, 2)
			idCheck.Font = Theme.FONT_BOLD; idCheck.TextSize = 14
			idCheck.TextColor3 = Theme.color("SuccessText")
			idCheck.Text = if showIdTable then "✓" else ""
			bui.corner(idCheck, 3); idCheck.Parent = idRow
			local idLbl = Instance.new("TextLabel")
			idLbl.BackgroundTransparency = 1; idLbl.TextColor3 = Theme.color("MainText")
			idLbl.Font = Theme.FONT; idLbl.TextSize = 12
			idLbl.TextXAlignment = Enum.TextXAlignment.Left
			idLbl.Text = "Show name = image id table"; idLbl.Size = UDim2.new(1, -28, 1, 0)
			idLbl.Position = UDim2.new(0, 28, 0, 0); idLbl.Parent = idRow
			idCheck.MouseButton1Click:Connect(function()
				showIdTable = not showIdTable
				idCheck.Text = if showIdTable then "✓" else ""
			end)

			local rSec = Instance.new("Frame")
			rSec.BackgroundTransparency = 1
			rSec.AutomaticSize = Enum.AutomaticSize.Y
			rSec.Size = UDim2.new(1, 0, 0, 0)
			rSec.LayoutOrder = 6
			rSec.Parent = cnt
			local go = bui.makeButton("Capture all", rSec, Theme.color("Accent"))
			go.Size = UDim2.new(1, 0, 0, 40); go.TextSize = 16
			go.MouseButton1Click:Connect(function()
				if batchRunning then return end
				exportName = nmBox.Text:gsub("^%s+", ""):gsub("%s+$", "")
				local t = cfBox.Text:gsub("^%s+", ""):gsub("%s+$", "")
				if t == "" then t = "{name}" end
				customFormat = t
				refreshNaming()
				runBatch()
			end)
			setStatus("Pick models, name the export, choose a preset, then Capture all.")
		end

		batchHandle.onClose = function() batchCancel = true end
		-- Reopening the dock refreshes ONLY the setup pane (Uploader banner,
		-- selection state). Mid-flow panes are left alone: rebuilding used to
		-- wipe the Review grid and the Done report (IDs, errors, retry actions).
		batchHandle.rebuild = function()
			if batchStage == "setup" then buildSetup() end
		end
		buildSetup()
	end

	batchWidget:GetPropertyChangedSignal("Enabled"):Connect(function()
		if not batchWidget.Enabled then return end
		if not batchHandle then batchBuild(); return end
		if not batchRunning and batchHandle.rebuild then batchHandle.rebuild() end
	end)

	plugin.Unloading:Connect(function()
		if batchHandle and batchHandle.onClose then pcall(batchHandle.onClose) end
	end)
end

-- One-time warning before the first capture: viewport overlays (other plugin
-- widgets, gizmos from non-PixelForge tools, Studio chrome) end up in the
-- screenshot, and PixelForge can't hide those automatically. Dialog UI lives
-- in src/Dialogs.luau; we just gate on the persisted "already shown" flag.
editor.requestCapture = function()
	-- Move to the result surface immediately so progress and any recovery copy
	-- are visible whether capture started from Frame, Retake, or a shortcut.
	setActiveTab("Capture")
	local captureWarningKey = SETTING_PREFIX .. "CaptureWarningShown"
	local ok, shown = pcall(function() return plugin:GetSetting(captureWarningKey) end)
	if ok and shown then
		task.spawn(captureCtl.run)
	else
		Dialogs.showCaptureWarning(plugin, UI, captureWarningKey, function()
			task.spawn(captureCtl.run)
		end)
	end
end
captureButton.MouseButton1Click:Connect(editor.requestCapture)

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
		setStatus("Capture an icon first, then Upload to Roblox.", true)
		return
	end
	-- Re-entrancy guard: the async flow below spans seconds, and the button
	-- still receives clicks while it runs -- each one used to start ANOTHER
	-- upload, creating duplicate Roblox assets + Library entries.
	if state.uploadBusy then return end
	state.uploadBusy = true
	uploadButton.AutoButtonColor = false
	uploadButton.Text = "Uploading..."
	-- Readiness check runs async: the localhost probe can take seconds to fail
	-- when the Uploader is offline, and blocking the click handler on it makes
	-- the button look dead.
	setStatus("Checking the Uploader…")

	task.spawn(function()
		-- pcall'd so an unexpected error can never strand the busy flag and a
		-- permanently dead "Uploading..." button.
		local okRun, runErr = pcall(function()
		local readiness = uploader.getStatus()
		editor.applyUploaderState(readiness)
		if not readiness.running or not readiness.configured then
			uploadButton.AutoButtonColor = true
			uploadButton.Text = "Upload to Roblox"
			setStatus(if not readiness.running
				then "Uploader offline. Click 'How to start' below, run the command, then try again."
				else "Uploader is in Save-only mode. Open its settings to add Roblox uploading.", true)
			if openConfigureUpload then openConfigureUpload() end
			return
		end
		setStatus("Rendering final…")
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

		-- Name the asset after what was actually CAPTURED, not whatever happens
		-- to be selected now -- clicking another model between capture and
		-- upload used to mislabel the asset (and its Library entry).
		local assetName = state.capturedName or "Icon"

		local function finishUI()
			uploadButton.Text = "Upload to Roblox"
			editor.refreshActionStates()
		end

		-- assetId is what the user copies into ImageLabel.Image (the Image
		-- asset id). The upload yields the Image id directly (assetType="Image"),
		-- so decalId is always nil here -- the param is kept only so older
		-- Library entries that stored a separate Decal id still round-trip.
		local function onSuccess(assetId: string, viaLabel: string, decalId: string?)
			finishUI()
			setResult(assetId, assetName)
			setStatus(("Uploaded via %s (moderation may take a few minutes)."):format(viaLabel))
			tryClipboard(assetId) -- best-effort; fallback is the Select buttons
			-- Record the upload in the Library so the user can browse / rename
			-- / organize it without going back through the upload flow. Fire-
			-- and-forget: a failure here must not break the upload UX.
			pcall(function() library.addItem(assetId, assetName, nil, decalId) end)
		end

		setStatus("Uploading via the PixelForge Uploader…")
		local ok, imageIdOrErr, decalId = uploader.upload(buffer.tostring(finalBuf), {
			width = fullW,
			height = fullH,
			name = assetName,
		})
		if not ok then
			finishUI()
			setStatus("Upload failed: " .. tostring(imageIdOrErr), true)
			editor.refreshUploaderReadiness()
			return
		end
		onSuccess(imageIdOrErr, "the PixelForge Uploader", decalId)
		end)
		state.uploadBusy = false
		if not okRun then
			uploadButton.AutoButtonColor = true
			uploadButton.Text = "Upload to Roblox"
			setStatus("Upload error: " .. tostring(runErr), true)
		end
	end)
end)

-- =====================================================================
-- Save PNG (the small icon button beside Upload)
--
-- Saving writes a file, which a plugin cannot do on its own, so this always
-- goes through the Uploader: POST the pixels to /save and the server writes a
-- clean PNG. If the Uploader isn't running we point the user at Upload settings
-- (same as the Upload button); there is no in-Studio fallback.
-- =====================================================================

editor.requestSave = function()
	if not state.originalBuffer then
		setStatus("Capture an icon first, then Save PNG.", true)
		return
	end
	-- Re-entrancy guard, same as Upload: clicks during the async save used to
	-- start parallel saves and write duplicate "name (2).png" files.
	if state.saveBusy then return end
	state.saveBusy = true
	savePngButton.AutoButtonColor = false
	-- Async readiness check, same reasoning as Upload: an offline localhost
	-- probe can take seconds to fail and must not freeze the click handler.
	setStatus("Checking the Uploader…")

	task.spawn(function()
		local okRun, runErr = pcall(function()
		local function finishUI()
			editor.refreshActionStates()
		end

		local readiness = uploader.getStatus()
		editor.applyUploaderState(readiness)
		if not readiness.running then
			finishUI()
			setStatus("Uploader offline. Start it to save PNG files, then try again.", true)
			if openConfigureUpload then openConfigureUpload() end
			return
		end
		setStatus("Rendering final…")

		local finalBuf, fullW, fullH = editor.buildFullResBuffer()
		if not finalBuf then
			finishUI()
			setStatus("Nothing to save (no captured pixels).", true)
			return
		end

		-- Same capture-time name as Upload (see the note there).
		local assetName = state.capturedName or "Icon"

		local ok, pathOrErr = uploader.save(buffer.tostring(finalBuf), {
			width = fullW,
			height = fullH,
			name = assetName,
		})
		finishUI()
		if not ok then
			setStatus("Save failed: " .. tostring(pathOrErr), true)
			editor.refreshUploaderReadiness()
			return
		end
		setStatus("Saved PNG to " .. tostring(pathOrErr))
		end)
		state.saveBusy = false
		if not okRun then
			editor.refreshActionStates()
			setStatus("Save error: " .. tostring(runErr), true)
		end
	end)
end
savePngButton.MouseButton1Click:Connect(editor.requestSave)

-- Bindable Studio actions for repeat workflows. Users can assign their own
-- keys in Studio's shortcut settings; no global default is imposed.
do
	local captureAction = plugin:CreatePluginAction(
		"PixelForgeCaptureCurrent",
		"PixelForge: Capture current view",
		"Capture the selected model or whole view using the current PixelForge setup",
		"rbxassetid://104092215497580",
		true
	)
	captureAction.Triggered:Connect(editor.requestCapture)
	local frameAction = plugin:CreatePluginAction(
		"PixelForgeFrameSelection",
		"PixelForge: Frame selection",
		"Center and fit the selected Model or Part using the current camera angle",
		"rbxassetid://104092215497580",
		true
	)
	frameAction.Triggered:Connect(function() frameCameraOnSelection(false) end)
	local saveAction = plugin:CreatePluginAction(
		"PixelForgeSaveLastPng",
		"PixelForge: Save last PNG",
		"Save the most recent PixelForge capture through the local Uploader",
		"rbxassetid://104092215497580",
		true
	)
	saveAction.Triggered:Connect(editor.requestSave)
end

-- =====================================================================
-- Explicit "Start over" reset. Closing the widget intentionally does NOT call
-- this anymore; it merely restores Studio's camera and preserves the work.
-- User-authored presets and onboarding flags always survive this reset.
-- =====================================================================

editor.resetSession = function()
	-- Legacy persisted-setting keys wiped here: older plugin versions saved
	-- these per-control values (including the retired chroma keyA/keyB), and
	-- Start over is where we clear them out. We are intentionally not wiping
	-- `presets`, `WelcomeShown`, or `CaptureWarningShown`. Defined inside the
	-- function rather than at file scope to spare a main-chunk local slot.
	local RESET_SETTING_KEYS = {
		"iconWidth", "iconHeight", "fov", "orbitYaw", "orbitPitch", "orbitRoll",
		"orbitDistance", "panX", "panY", "centerMode", "aspectRatio",
		"backgroundMode", "keyA", "keyB", "solidBg",
	}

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
	state.capturedName = nil
	-- Drop the capture history too (Start over means START OVER); the thumb
	-- EditableImages are real GPU-backed objects, so destroy them explicitly.
	if state.history then
		for _, entry in state.history do
			if entry.thumbImage then pcall(function() entry.thumbImage:Destroy() end) end
		end
		state.history = nil
	end
	if editor.refreshHistory then editor.refreshHistory() end

	-- 2. Reset every user-tweakable value back to its compile-time default.
	state.iconWidth = DEFAULT_ICON_SIZE
	state.iconHeight = DEFAULT_ICON_SIZE
	state.aspectRatio = "1:1"
	state.fov = DEFAULT_FOV
	state.orbitYaw = DEFAULT_ORBIT_YAW
	state.orbitPitch = DEFAULT_ORBIT_PITCH
	state.orbitRoll = DEFAULT_ORBIT_ROLL
	state.orbitDistance = DEFAULT_ORBIT_DISTANCE
	state.panX = DEFAULT_PAN_X
	state.panY = DEFAULT_PAN_Y
	state.centerMode = "Model"
	state.centerCustomPart = nil
	state.backgroundMode = "Transparent"
	state.solidBg = DEFAULT_SOLID_BG
	state.hueShift = 0
	state.saturation = 0
	state.brightness = 0
	state.contrast = 0
	state.outlineThickness = 0
	state.outlineColor = Color3.fromRGB(0, 0, 0)
	state.outlineOpacity = 1.0
	state.glowSize = 0
	state.glowOpacity = 0.6
	state.glowColor = Color3.fromRGB(255, 220, 120)
	state.shadowOffset = 0
	state.shadowOpacity = 0.5
	state.bgFill = "None"
	state.bgColor1 = Color3.fromRGB(60, 60, 70)
	state.bgColor2 = Color3.fromRGB(20, 20, 28)
	state.captureSource = "Selected model"
	state.lastFitTarget = nil
	editor.sessionCameraCFrame = nil
	editor.sessionCameraFov = nil

	-- 3. Resync UI controls without firing onChange (state is already where
	-- we want it). pcall around the slider table accesses so a half-built
	-- UI (extremely rare, plugin script error mid-build) can't block reset.
	pcall(function()
		widthBox.Text = tostring(state.iconWidth)
		heightBox.Text = tostring(state.iconHeight)
		aspectCycle.setValue(state.aspectRatio, false)
		cameraSliders.fov.setValue(state.fov, false)
		cameraSliders.yaw.setValue(state.orbitYaw, false)
		cameraSliders.pitch.setValue(state.orbitPitch, false)
		cameraSliders.roll.setValue(state.orbitRoll, false)
		cameraSliders.distance.setValue(state.orbitDistance, false)
		cameraSliders.panX.setValue(state.panX, false)
		cameraSliders.panY.setValue(state.panY, false)
		targetCycle.setValue(state.centerMode, false)
		cameraSliders.advanced.Visible = false
		cameraSliders.advancedToggle.Text = "▶ Advanced camera"
		if customRow then customRow.Visible = (state.centerMode == "Custom") end
		updateCustomLabel()
		setSolid(state.solidBg, true)
		editor.hueSlider.setValue(0, false)
		editor.satSlider.setValue(0, false)
		editor.brSlider.setValue(0, false)
		editor.ctSlider.setValue(0, false)
		editor.outlineWidthSlider.setValue(0, false)
		editor.outlineOpSlider.setValue(1, false)
		editor.setOutlineColor(state.outlineColor, true)
		editor.syncEffectsFromState()
		refreshButtonStates()
		overlay.refresh()
	end)

	-- 4. Clear the post-capture surface area: editor section collapses away,
	-- the preview image goes blank, the upload button greys out, and any
	-- previously-uploaded asset id is forgotten.
	editor.section.Visible = false
	if editor.setAdjustExpanded then editor.setAdjustExpanded(false) end
	previewImage.ImageContent = Content.none
	captureButton.Text = "Capture now"
	if editor.recoveryRow then editor.recoveryRow.Visible = false end
	setResult(nil) -- hides the result card + clears the id box
	if editor.refreshPreviewDisplay then editor.refreshPreviewDisplay() end
	if editor.refreshActionStates then editor.refreshActionStates() end

	-- 5. Wipe persisted plugin settings (presets and onboarding flags survive).
	for _, k in RESET_SETTING_KEYS do
		pcall(function() plugin:SetSetting(SETTING_PREFIX .. k, nil) end)
	end

	setActiveTab("Setup")
	if editor.applyCaptureMode then editor.applyCaptureMode("Selected model") end
	refreshSelectionLabel()
	if getSelectedModel() then frameCameraOnSelection(true) end
	setStatus("Ready. Select a Model or Part; PixelForge will frame it automatically.")
end

editor.startOverButton.MouseButton1Click:Connect(editor.resetSession)

-- =====================================================================
-- Cleanup
-- =====================================================================

plugin.Unloading:Connect(function()
	-- Final safety net: undo any live Studio modifications. Covers Studio
	-- close, plugin uninstall/update, and any other reason we get unloaded.
	if editor.cancelCameraTween then pcall(editor.cancelCameraTween) end
	pcall(studio.restore)
	if overlay then overlay.destroy() end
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

setStatus("Ready. Select a Model or Part; PixelForge will frame it automatically.")
editor.refreshActionStates()
