--!nocheck
-- PixelForge - Icon Tool · v2 entry point.
--
-- Orchestration only: state, toolbar/widgets, module wiring, lifecycle guards,
-- upload/save flows, preset persistence, onboarding. The experience lives in
-- the modules:
--   CaptureHUD/HudActionBar — the viewport capture experience (frame + bar)
--   EditorUI/Session        — the Studio dock (filmstrip + editor + presets)
--   CameraRig               — every camera write + the camera-truth watcher
--   Capture/CaptureMath     — the (kept) capture pipeline
--   BatchUI                 — the Batch Export dock
--   LibraryUI/Library       — the uploaded-icon library
--
-- The capture session = HUD active. The toolbar Capture button toggles the
-- HUD + Studio dock together; closing the dock exits the whole session. The
-- Studio camera snapshot is owned by the HUD lifecycle exclusively.
--
-- Register budget: the main chunk must stay under Luau's 200-local limit —
-- keep new locals inside the do-blocks (verify: /tmp/luau-compile this file).

if not plugin then
	return
end

local Selection = game:GetService("Selection")
local Workspace = game:GetService("Workspace")
local RunService = game:GetService("RunService")

local UIModule = require(script:WaitForChild("UI"))
local Colors = require(script:WaitForChild("Colors"))
local CaptureMath = require(script:WaitForChild("CaptureMath"))
local Presets = require(script:WaitForChild("Presets"))
local CaptureModule = require(script:WaitForChild("Capture"))
local CaptureHUD = require(script:WaitForChild("CaptureHUD"))
local CameraRig = require(script:WaitForChild("CameraRig"))
local SessionModule = require(script:WaitForChild("Session"))
local AnimationPoseModule = require(script:WaitForChild("AnimationPose"))
local EditorUI = require(script:WaitForChild("EditorUI"))
local Dialogs = require(script:WaitForChild("Dialogs"))
local StudioSnapshot = require(script:WaitForChild("StudioSnapshot"))
local Changelog = require(script:WaitForChild("Changelog"))
local library = (require(script:WaitForChild("Library"))).create(plugin, "PixelForge_library")
local uploader = require(script:WaitForChild("Uploader"))

-- =====================================================================
-- Config + state
-- =====================================================================

local SETTING_PREFIX = "PixelForge_"
-- Studio persists a DockWidgetPluginGui's size, position, and docking state by
-- its id outside plugin:GetSetting. The v2 UI is not compatible with the old
-- layouts, so these fresh ids deliberately make Studio use each widget's v2
-- DockWidgetPluginGuiInfo defaults on the first 2.0 launch. Keep the suffix
-- stable for all later v2 updates so users can arrange the redesigned docks.
local WIDGET_ID_SUFFIX = "V2"
local function widgetId(name: string): string
	return name .. WIDGET_ID_SUFFIX
end
local DEFAULT_ICON_SIZE = 256
local DEFAULT_SOLID_BG = Color3.fromRGB(40, 44, 52)

-- Accessibility preferences are global UI choices, not capture styling. They
-- persist independently of presets and deliberately survive Start over.
local preferences = { version = 1, uiScale = 1.0 }
do
	local ok, raw = pcall(function()
		return plugin:GetSetting(SETTING_PREFIX .. "preferences_v1")
	end)
	if ok and type(raw) == "table" then
		local requested = tonumber(raw.uiScale)
		if requested == requested then
			local best, bestDistance = 1.0, math.huge
			for _, allowed in { 1.0, 1.25, 1.5 } do
				local distance = math.abs(requested - allowed)
				if distance < bestDistance then best, bestDistance = allowed, distance end
			end
			preferences.uiScale = best
		end
	end
	UIModule.setUserScale(preferences.uiScale)
end

local state = {
	-- Output
	iconWidth = DEFAULT_ICON_SIZE,
	iconHeight = DEFAULT_ICON_SIZE,
	aspectRatio = "1:1", -- kept for preset round-trip; the HUD lock supersedes it
	-- Camera framing (degrees / multipliers — see CameraRig.RANGES)
	fov = 50,
	orbitYaw = 0,
	orbitPitch = -15,
	orbitRoll = 0,
	orbitDistance = 1.0,
	panX = 0,
	panY = 0,
	framingMode = "Manual", -- Auto is opt-in; pan/zoom and legacy presets remain Manual
	fitPadding = 0, -- percent inset per capture-frame edge
	centerMode = "Model", -- "Model" | "PrimaryPart" | "Custom"
	centerCustomPart = nil, -- BasePart?, memory-only
	particleMode = "As authored", -- | "Hidden" | "Upright sprites"
	studioLightEnabled = false,
	studioLightAzimuth = -35,
	studioLightElevation = 35,
	studioLightStrength = 2,
	studioFillStrength = 0.35,
	studioLightShadows = true,
	bloomHalo = 0.55, -- 0..1; missing presets keep 1 so old captures stay unchanged
	frameLocked = false, -- pin crop in screen space; independent of Auto Fit
	uiScale = preferences.uiScale,
	-- Capture source + background
	captureSource = "Selected model", -- | "Whole view"
	backgroundMode = "Transparent", -- | "Solid"
	solidBg = DEFAULT_SOLID_BG,
	keyA = Color3.fromRGB(255, 0, 255), -- legacy chroma keys: preset round-trip only
	keyB = Color3.fromRGB(0, 255, 0),
	-- The HUD capture frame in normalized viewport fractions {cx, cy, w, h};
	-- written every frame by CaptureHUD, consumed by captureTarget + fit math.
	cropRect = nil,
	lastCaptureSourceSize = nil, -- Vector2 of the last screenshot (OS-scale probe)
	-- Edit params (mirror of the ACTIVE shot; Session owns per-shot copies)
	hueShift = 0,
	adjustmentsEnabled = false,
	saturation = 0,
	brightness = 0,
	contrast = 0,
	outlineThickness = 0,
	outlineEnabled = false,
	outlineColor = Color3.fromRGB(0, 0, 0),
	outlineOpacity = 1.0,
	chromaticEnabled = false,
	chromaticAmount = 2,
	glowEnabled = false,
	glowRadius = 8,
	glowColor = Color3.fromRGB(110, 175, 255),
	glowOpacity = 0.75,
	shadowEnabled = false,
	shadowOffsetX = 4,
	shadowOffsetY = 6,
	shadowBlur = 8,
	shadowColor = Color3.fromRGB(0, 0, 0),
	shadowOpacity = 0.55,
	innerShadowEnabled = false,
	innerShadowOffsetX = 3,
	innerShadowOffsetY = 3,
	innerShadowBlur = 6,
	innerShadowColor = Color3.fromRGB(0, 0, 0),
	innerShadowOpacity = 0.35,
	-- Active capture surface (rebuilt by Capture.run / shot select; never
	-- aliased with Session shots)
	capturedName = "",
	capturedHasTransparency = false,
	originalBuffer = nil,
	originalWidth = 0,
	originalHeight = 0,
	previewBuffer = nil,
	previewWidth = 0,
	previewHeight = 0,
	displayBuffer = nil,
	displayWidth = 0,
	displayHeight = 0,
	previewEditableImage = nil,
	fullEditableImage = nil,
	lastFitTarget = nil,
}

-- =====================================================================
-- Preset persistence (model + whole-view lists; separate keys, never mixed)
-- =====================================================================

local presets: { any } = {}
local scenePresets: { any } = {}

local function loadPresets()
	local ok, raw = pcall(function() return plugin:GetSetting(SETTING_PREFIX .. "presets") end)
	if ok and type(raw) == "table" then
		for _, p in raw do
			local clean = Presets.sanitize(p)
			if clean then table.insert(presets, clean) end
		end
	end
	local okS, rawS = pcall(function() return plugin:GetSetting(SETTING_PREFIX .. "scenePresets") end)
	if okS and type(rawS) == "table" then
		for _, p in rawS do
			local clean = Presets.sanitizeScene(p)
			if clean then table.insert(scenePresets, clean) end
		end
	end
end

local function savePresets()
	pcall(function() plugin:SetSetting(SETTING_PREFIX .. "presets", presets) end)
end

local function saveScenePresets()
	pcall(function() plugin:SetSetting(SETTING_PREFIX .. "scenePresets", scenePresets) end)
end

loadPresets()

-- =====================================================================
-- Toolbar + widgets
-- =====================================================================

local toolbar = plugin:CreateToolbar("PixelForge")
local toggleButton = toolbar:CreateButton(
	"Capture",
	"PixelForge: frame and capture icons in the viewport",
	"rbxassetid://109100465125508"
)

-- 3rd arg (InitialEnabledShouldOverrideRestore) = true: the dock always starts
-- closed regardless of the restored layout; the userReady veto below keeps the
-- async layout restore from desyncing the toolbar button.
local widget = plugin:CreateDockWidgetPluginGui(widgetId("PixelForgeMain"), DockWidgetPluginGuiInfo.new(
	Enum.InitialDockState.Float, false, true, 820, 700, 680, 650
))
widget.Title = "PixelForge Studio"
widget.Name = "PixelForge"

-- Library: independent dock + button, lazily built on first enable.
do
	local libraryButton = toolbar:CreateButton(
		"Library",
		"Browse and organize your uploaded icons",
		"rbxassetid://75468448689858"
	)
	local libraryWidget = plugin:CreateDockWidgetPluginGui(widgetId("PixelForgeLibrary"), DockWidgetPluginGuiInfo.new(
		Enum.InitialDockState.Float, false, true, 460, 640, 340, 400
	))
	libraryWidget.Title = "PixelForge - Library"
	libraryWidget.Name = "PixelForgeLibrary"

	libraryButton.Click:Connect(function()
		libraryWidget.Enabled = not libraryWidget.Enabled
	end)
	libraryWidget:GetPropertyChangedSignal("Enabled"):Connect(function()
		libraryButton:SetActive(libraryWidget.Enabled)
	end)
	task.defer(function()
		if libraryWidget.Enabled then libraryWidget.Enabled = false end
	end)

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
-- Core objects. Order matters: rig → session → editor dock → HUD → capture.
-- Late-bound callback tables let widgets reference flows defined further down.
-- =====================================================================

local studio = StudioSnapshot.create()
local hud = nil -- forward (rig's watcher gates on it)
local editorUI = nil -- forward (status fan-out)

local function setStatus(text: string, isError: boolean?)
	if editorUI then editorUI.setDockStatus(text, isError) end
	if hud and hud.isActive() then
		if isError then hud.flashError(text) else hud.setStatus(text, isError) end
	end
end

local rig = CameraRig.create({
	state = state,
	isSessionActive = function() return hud ~= nil and hud.isActive() end,
	setStatus = setStatus,
})

local session = SessionModule.create({ CaptureMath = CaptureMath })
local animationPose = AnimationPoseModule.create({ getSelectedModel = rig.getSelectedModel })

-- Late-bound hook tables (filled in the flow/preset blocks below; the UIs read
-- them at click time, never at build time).
local editorCallbacks = {}
local presetHooks = {}
local hudDeps = {
	ui = UIModule,
	state = state,
	rig = rig,
	pose = animationPose,
}

editorUI = EditorUI.create({
	widget = widget,
	plugin = plugin,
	ui = UIModule,
	state = state,
	session = session,
	CaptureMath = CaptureMath,
	Colors = Colors,
	uploader = uploader,
	version = Changelog.VERSION,
	callbacks = editorCallbacks,
	presetHooks = presetHooks,
})

hud = CaptureHUD.create(hudDeps)
hud.setActive(false)

-- Live preview for the optional capture light. The rig is ordinary temporary
-- Studio geometry, never authored Lighting; it closes before every screenshot
-- and is recreated afterward if the session still needs it.
local lightPreview = { refresh = function() end, close = function() end }
do
	local StudioLight = require(script:WaitForChild("StudioLight"))
	local closeCurrent = nil
	local refreshToken = 0

	lightPreview.close = function()
		refreshToken += 1
		if closeCurrent then
			pcall(closeCurrent)
			closeCurrent = nil
		end
	end

	lightPreview.refresh = function()
		refreshToken += 1
		local token = refreshToken
		task.delay(0.05, function()
			if token ~= refreshToken then return end
			if closeCurrent then
				pcall(closeCurrent)
				closeCurrent = nil
			end
			if not hud.isActive() or hud.isBusy() or RunService:IsRunning() then return end
			if state.captureSource ~= "Selected model" or not state.studioLightEnabled then return end
			local target = rig.getSelectedModel()
			if not target then return end
			closeCurrent = StudioLight.begin(target, state)
		end)
	end
end

-- Adapter: Capture.run drives its captureButton dep's Text through the
-- capture ("Capturing..." → "Retake"/"Capture now"); the HUD derives its busy
-- state from that so the backend stays byte-identical.
local decoyCaptureButton = Instance.new("TextButton")
decoyCaptureButton.Name = "PixelForgeCaptureState"
decoyCaptureButton.Text = "Capture now"
decoyCaptureButton:GetPropertyChangedSignal("Text"):Connect(function()
	local capturing = decoyCaptureButton.Text == "Capturing..."
	hud.setBusy(capturing)
	if capturing then lightPreview.close() else lightPreview.refresh() end
end)

local captureCtl = CaptureModule.create({
	state = state,
	CaptureMath = CaptureMath,
	modelBoundingSphere = rig.modelBoundingSphere,
	getSelectedModel = rig.getSelectedModel,
	setStatus = setStatus,
	captureButton = decoyCaptureButton,
	uploadButton = editorUI.uploadButton,
	previewImage = editorUI.previewImage,
	overlayGui = hud.gui,
	editor = editorUI,
	readKeyA = function() return state.keyA end,
	readKeyB = function() return state.keyB end,
	readSolid = function() return state.solidBg end,
	onPlaytestBlocked = function()
		Dialogs.showPlaytestCapture(plugin, UIModule)
	end,
	onCaptureReady = function()
		local shot, err = session.pushFromState(state)
		if not shot then
			setStatus(err or "Could not store the capture.", true)
			return
		end
		editorUI.onCaptured()
		-- Framing is viewport-only. Reveal the editor after a successful capture
		-- so the result is immediately reviewable; its X may hide it again while
		-- the HUD session continues.
		if not widget.Enabled then
			editorCallbacks.openDock()
		end
		-- Badge hint counter (hints hide after a few successful captures).
		pcall(function()
			local n = plugin:GetSetting(SETTING_PREFIX .. "HintCaptures")
			plugin:SetSetting(SETTING_PREFIX .. "HintCaptures", (tonumber(n) or 0) + 1)
		end)
	end,
})

-- =====================================================================
-- Session lifecycle: ONE predicate (HUD active) owns the camera snapshot,
-- the watcher gate, and the toolbar button state.
-- =====================================================================

local massExportActive: () -> boolean = function() return false end
local notifyMassBusy: () -> () = function() end
local setSessionActive -- forward

do
	local userReady = false
	local priming = true
	local programmaticWidgetChange = false
	local function setWidgetEnabled(enabled: boolean)
		if widget.Enabled == enabled then return end
		programmaticWidgetChange = true
		widget.Enabled = enabled
		programmaticWidgetChange = false
	end

	setSessionActive = function(active: boolean)
		if active == hud.isActive() then
			-- The dock is optional while a session is active. Only repair the
			-- inactive case so stale Studio layout state cannot leave it open.
			if not active and widget.Enabled then
				setWidgetEnabled(false)
			end
			return
		end
		if active then
			studio.take()
			hud.setActive(true)
			task.defer(function()
				rig.resumeCamera()
				-- Auto framing resolves once more after the HUD has produced its
				-- real, vertically offset capture rectangle.
				if state.captureSource == "Selected model" and state.framingMode == "Auto" then
					task.defer(function() rig.refitCurrent(false) end)
				end
				lightPreview.refresh()
			end)
			-- Capture-first workflow: keep the editor hidden until pixels exist.
			if widget.Enabled then setWidgetEnabled(false) end
			editorUI.refreshUploaderReadiness()
		else
			lightPreview.close()
			animationPose.clear()
			hud.setActive(false)
			rig.rememberCamera()
			studio.restore()
			if widget.Enabled then
				setWidgetEnabled(false)
			end
		end
		toggleButton:SetActive(active)
	end

	editorCallbacks.openDock = function()
		userReady = true
		setWidgetEnabled(true)
	end
	editorCallbacks.toggleDock = function()
		userReady = true
		setWidgetEnabled(not widget.Enabled)
	end

	-- Dock enable handler: camera-side-effect-free (the HUD owns the snapshot).
	-- Keeps the userReady veto against Studio's async layout restore.
	widget:GetPropertyChangedSignal("Enabled"):Connect(function()
		if priming then return end
		if widget.Enabled and not userReady and not programmaticWidgetChange then
			setWidgetEnabled(false)
			return
		end
		if widget.Enabled and massExportActive() then
			setWidgetEnabled(false)
			notifyMassBusy()
			return
		end
		-- Closing the dock hides only the post-capture editor. The toolbar button
		-- is the sole owner of starting/stopping the capture session.
	end)

	-- Pane prime: left-docked widgets that start closed often render nothing on
	-- their first real enable ("click 3 times" bug); a hidden enable/disable at
	-- launch forces Studio to build the pane.
	widget.Enabled = true
	task.defer(function()
		widget.Enabled = false
		priming = false
	end)

	toggleButton.Click:Connect(function()
		userReady = true
		if RunService:IsRunning() then
			Dialogs.showPlaytestCapture(plugin, UIModule)
			return
		end
		if massExportActive() then
			notifyMassBusy()
			return
		end
		if not hud.isActive() then
			setSessionActive(true)
		else
			setSessionActive(false)
		end
	end)
end

-- Playtest force-close: capture is editor-only; the HUD must never draw over a
-- running game (its Scriptable camera would fight play mode).
RunService.Heartbeat:Connect(function()
	if RunService:IsRunning() and (hud.isActive() or widget.Enabled) then
		setSessionActive(false)
	end
end)

rig.startWatcher()

-- Fold rig-driven state changes into every surface (pull-based resync).
rig.subscribe(function()
	hud.refreshFromState()
	lightPreview.refresh()
end)

-- =====================================================================
-- Capture / Save / Upload flows
-- =====================================================================

local openConfigureUpload -- forward

editorCallbacks.requestCapture = function()
	if massExportActive() then
		notifyMassBusy()
		return
	end
	if RunService:IsRunning() then
		Dialogs.showPlaytestCapture(plugin, UIModule)
		setStatus("Capture runs in the editor, not during a playtest.", true)
		return
	end
	if state.captureSource ~= "Whole view" and not rig.getSelectedModel() then
		setStatus("Click a model in the viewport (or Explorer) to frame it first.", true)
		return
	end
	local requestedBytes = state.iconWidth * state.iconHeight * 4
	if session.isFull(requestedBytes) then
		setStatus("Session is full — remove shots from the filmstrip (or Start over) before capturing more.", true)
		return
	end
	local captureWarningKey = SETTING_PREFIX .. "CaptureWarningShown"
	local ok, shown = pcall(function() return plugin:GetSetting(captureWarningKey) end)
	if ok and shown then
		task.spawn(captureCtl.run)
	else
		Dialogs.showCaptureWarning(plugin, UIModule, captureWarningKey, function()
			task.spawn(captureCtl.run)
		end)
	end
end

do
	-- Upload: POST raw pixels to the local Uploader (localhost only); it holds
	-- the API key, encodes the PNG, and performs the Open Cloud upload.
	local uploadBusy = false
	editorCallbacks.requestUpload = function()
		if uploadBusy then return end
		if not state.originalBuffer then
			setStatus("Capture an icon first, then Upload to Roblox.", true)
			return
		end
		uploadBusy = true
		setStatus("Checking the Uploader…")
		task.spawn(function()
			local function finish()
				uploadBusy = false
				editorUI.refreshActionStates()
			end
			local readiness = uploader.getStatus()
			editorUI.applyUploaderState(readiness)
			if not readiness.running or not readiness.configured then
				finish()
				setStatus(if not readiness.running
					then readiness.error or "Uploader offline. Open Upload settings, run the command, then try again."
					else "Uploader is in Save-only mode. Open its settings to add Roblox uploading.", true)
				if openConfigureUpload then openConfigureUpload() end
				return
			end
			setStatus("Rendering final…")
			local finalBuf, fullW, fullH = editorUI.buildFullResBuffer()
			if not finalBuf then
				finish()
				setStatus("Nothing to upload (no captured pixels).", true)
				return
			end
			local assetName = state.capturedName
			if assetName == "" then assetName = "Icon" end
			local shotId = session.selectedId()

			setStatus("Uploading via the PixelForge Uploader…")
			local ok, imageIdOrErr, decalId = uploader.upload(buffer.tostring(finalBuf), {
				width = fullW,
				height = fullH,
				name = assetName,
			})
			finish()
			if not ok then
				setStatus("Upload failed: " .. tostring(imageIdOrErr), true)
				editorUI.refreshUploaderReadiness()
				return
			end
			if shotId then session.markUploaded(shotId, imageIdOrErr) end
			-- Uploads are asynchronous; do not show this result on a different
			-- history item if the user switched shots while the request ran.
			if shotId and session.selectedId() == shotId then
				editorUI.setResult(imageIdOrErr, assetName)
			end
			setStatus("Uploaded (moderation may take a few minutes). ID copied when possible.")
			if setclipboard then pcall(setclipboard, tostring(imageIdOrErr)) end
			pcall(function() library.addItem(imageIdOrErr, assetName, nil, decalId) end)
		end)
	end

	editorCallbacks.requestSave = function()
		if not state.originalBuffer then
			setStatus("Capture an icon first, then Save PNG.", true)
			return
		end
		setStatus("Checking the Uploader…")
		task.spawn(function()
			local readiness = uploader.getStatus()
			editorUI.applyUploaderState(readiness)
			if not readiness.running then
				setStatus(readiness.error or "Uploader offline. Start it to save PNG files, then try again.", true)
				if openConfigureUpload then openConfigureUpload() end
				return
			end
			setStatus("Rendering final…")
			local finalBuf, fullW, fullH = editorUI.buildFullResBuffer()
			if not finalBuf then
				setStatus("Nothing to save (no captured pixels).", true)
				return
			end
			local assetName = state.capturedName
			if assetName == "" then assetName = "Icon" end
			local shotId = session.selectedId()
			local ok, pathOrErr = uploader.save(buffer.tostring(finalBuf), {
				width = fullW,
				height = fullH,
				name = assetName,
			})
			editorUI.refreshActionStates()
			if not ok then
				setStatus("Save failed: " .. tostring(pathOrErr), true)
				editorUI.refreshUploaderReadiness()
				return
			end
			if shotId then session.markSaved(shotId, tostring(pathOrErr)) end
			setStatus("Saved PNG to " .. tostring(pathOrErr))
		end)
	end
end

-- =====================================================================
-- Dialogs wiring
-- =====================================================================

openConfigureUpload = function()
	Dialogs.showHelperApp(plugin, UIModule, {
		getStatus = uploader.getStatus,
		onStatus = function(status)
			editorUI.applyUploaderState(status)
		end,
	})
end

editorCallbacks.openUploadSettings = function() openConfigureUpload() end
editorCallbacks.openAbout = function()
	Dialogs.showAbout(plugin, UIModule, {
		version = Changelog.VERSION,
		onViewChangelog = function()
			Dialogs.showChangelog(plugin, UIModule, Changelog.ENTRIES, Changelog.VERSION)
		end,
		onConfigureUpload = openConfigureUpload,
	})
end
editorCallbacks.openChangelog = function()
	Dialogs.showChangelog(plugin, UIModule, Changelog.ENTRIES, Changelog.VERSION)
end

-- =====================================================================
-- Mode switching + selection auto-fit
-- =====================================================================

local applyMode -- forward: (mode, doFit) shared by the HUD bar and preset apply

do
	-- ContextActionService/UserInputService do not receive F while Studio's
	-- Explorer owns keyboard focus. Briefly hand a newly selected target to the
	-- native camera so Studio's global Frame Selection command can complete,
	-- then immediately adopt that result and return camera ownership to the HUD.
	-- This does not move the camera merely because selection changed.
	local nativeFrameBridgeToken = 0
	local function bridgeNativeFrameShortcut(target: Instance)
		local cam = Workspace.CurrentCamera
		if not cam or cam.CameraType ~= Enum.CameraType.Scriptable then return end
		nativeFrameBridgeToken += 1
		local token = nativeFrameBridgeToken
		local startingCFrame = cam.CFrame
		cam.CameraType = Enum.CameraType.Custom

		task.spawn(function()
			local deadline = os.clock() + 2
			repeat
				RunService.RenderStepped:Wait()
				if token ~= nativeFrameBridgeToken then return end
				if not hud.isActive() or state.captureSource ~= "Selected model" then return end
				if Workspace.CurrentCamera ~= cam or rig.getSelectedModel() ~= target then return end
				if cam.CFrame ~= startingCFrame then
					rig.syncStateFromCamera()
					cam.CameraType = Enum.CameraType.Scriptable
					return
				end
			until os.clock() >= deadline

			-- No F/native movement occurred. Restore the HUD's exclusive camera
			-- ownership without changing the view.
			if token == nativeFrameBridgeToken
				and hud.isActive()
				and state.captureSource == "Selected model"
				and Workspace.CurrentCamera == cam
				and rig.getSelectedModel() == target
			then
				cam.CameraType = Enum.CameraType.Scriptable
			end
		end)
	end

	applyMode = function(v: string, doFit: boolean)
		state.captureSource = v
		if v == "Whole view" then
			-- Whole view is the free-camera workflow: hand the camera straight
			-- back to Studio so right-drag/WASD navigation works.
			local cam = Workspace.CurrentCamera
			if cam then
				pcall(function() cam.CameraType = Enum.CameraType.Custom end)
			end
		end
		hud.refreshFromState()
		editorUI.refreshPresetLists()
		if v == "Whole view" then lightPreview.close() else lightPreview.refresh() end
		if doFit and v == "Selected model" and not RunService:IsRunning() then
			local m = rig.getSelectedModel()
			if m then
				state.lastFitTarget = m
				rig.fitOrAdopt(m)
			end
		end
	end

	-- Auto framing makes target changes immediately useful; Manual preserves the
	-- camera-neutral workflow for deliberate compositions.
	Selection.SelectionChanged:Connect(function()
		if not hud.isActive() then return end
		if state.captureSource ~= "Selected model" then return end
		if RunService:IsRunning() then return end
		-- Capture temporarily clears Selection between screenshot passes. Never
		-- hand camera ownership back to Studio during that internal operation.
		if hud.isBusy() then return end
		if not animationPose.targetStillValid() then animationPose.clear() end
		hud.refreshFromState()
		lightPreview.refresh()
		local selectedTarget = rig.getSelectedModel()
		if selectedTarget then
			if state.framingMode == "Auto" then
				state.lastFitTarget = selectedTarget
				task.defer(function()
					if rig.getSelectedModel() == selectedTarget and not hud.isBusy() then
						rig.fitOrAdopt(selectedTarget)
					end
				end)
			else
				bridgeNativeFrameShortcut(selectedTarget)
			end
		else
			nativeFrameBridgeToken += 1
			local cam = Workspace.CurrentCamera
			if cam then
				pcall(function()
					local originalFov = studio.cameraFov()
					if originalFov then cam.FieldOfView = originalFov end
					cam.CameraType = Enum.CameraType.Custom
				end)
			end
			setStatus("No target selected — Studio camera controls restored.")
		end
	end)
end

-- =====================================================================
-- HUD deps: fill the late-bound hooks the action bar reads at click time
-- =====================================================================

do
	hudDeps.requestCapture = function() editorCallbacks.requestCapture() end
	hudDeps.toggleStudio = function() editorCallbacks.toggleDock() end
	hudDeps.applyMode = function(v) applyMode(v, true) end
	hudDeps.setBackgroundMode = function(mode)
		state.backgroundMode = mode
	end
	hudDeps.fitToFrame = function()
		-- Fit/F is a one-shot command. The persistent mode changes only through
		-- the visible Auto Fit toggle or a newly saved explicit preset.
		rig.frameCameraOnSelection(false)
		hud.refreshFromState()
	end
	hudDeps.setFramingMode = function(mode)
		state.framingMode = if mode == "Manual" then "Manual" else "Auto"
		if state.framingMode == "Auto" then
			rig.refitCurrent(false)
			setStatus("Auto Fit: ON — model will stay inside the frame.")
		else
			setStatus("Auto Fit: OFF — pan and zoom stay exactly as set.")
		end
		hud.refreshFromState()
	end
	hudDeps.setFitPadding = function(value)
		state.fitPadding = math.clamp(tonumber(value) or 0, 0, 20)
		if state.framingMode == "Auto" then rig.refitCurrent(false) end
		hud.refreshFromState()
	end
	hudDeps.refitForFrameChange = function()
		if state.framingMode == "Auto" then rig.refitCurrent(false) end
	end
	hudDeps.applyRecipe = function(name, yaw, pitch, roll)
		state.orbitYaw, state.orbitPitch, state.orbitRoll = yaw, pitch, roll
		if not rig.getSelectedModel() then
			setStatus("Select a Model or Part to see the " .. name .. " view.", true)
		else
			-- Recipes frame once at the requested angle but never change the
			-- persistent Auto/Manual choice.
			rig.frameCameraOnSelection(false)
			setStatus("View: " .. name)
		end
		hud.refreshFromState()
	end
	hudDeps.setPivot = function(mode)
		state.centerMode = mode
		if mode == "Custom" then
			local part = nil
			for _, inst in Selection:Get() do
				if inst:IsA("BasePart") then part = inst break end
			end
			state.centerCustomPart = part
			if part then
				setStatus("Framing pivot: " .. part.Name)
			else
				setStatus("Pivot: select a Part in Explorer first — using Model bounds until then.", true)
			end
		end
		if rig.getFrameInfo() then
			if state.framingMode == "Auto" then rig.refitCurrent(false) else rig.applyOrbit() end
		end
	end
	hudDeps.setParticleMode = function(mode)
		if mode ~= "Hidden" and mode ~= "Upright sprites" then mode = "As authored" end
		state.particleMode = mode
		setStatus("Particles: " .. mode)
		hud.refreshFromState()
	end
	hudDeps.setStudioLightEnabled = function(enabled)
		state.studioLightEnabled = enabled == true
		setStatus(if state.studioLightEnabled
			then "Capture light enabled — previewing in the viewport."
			else "Using the scene's authored lighting only.")
		hud.refreshFromState()
		lightPreview.refresh()
	end
	hudDeps.setStudioLightValue = function(key, value)
		local ranges = {
			studioLightAzimuth = { -180, 180 },
			studioLightElevation = { -80, 80 },
			studioLightStrength = { 0, 8 },
			studioFillStrength = { 0, 4 },
		}
		if key == "studioLightShadows" then
			state.studioLightShadows = value == true
		elseif ranges[key] then
			local range = ranges[key]
			state[key] = math.clamp(tonumber(value) or state[key], range[1], range[2])
		end
		hud.refreshFromState()
		lightPreview.refresh()
	end
	hudDeps.setUiScale = function(value)
		local requested = tonumber(value) or 1
		local best, bestDistance = 1, math.huge
		for _, allowed in { 1, 1.25, 1.5 } do
			local distance = math.abs(requested - allowed)
			if distance < bestDistance then best, bestDistance = allowed, distance end
		end
		state.uiScale = best
		preferences.uiScale = best
		UIModule.setUserScale(best)
		pcall(function()
			plugin:SetSetting(SETTING_PREFIX .. "preferences_v1", preferences)
		end)
		hud.refreshFromState()
		setStatus(string.format("Interface size: %d%%", math.floor(best * 100 + 0.5)))
	end
	editorCallbacks.setUiScale = hudDeps.setUiScale
	editorCallbacks.getUiScale = function() return state.uiScale end
	hudDeps.getPresetNames = function()
		local list = if state.captureSource == "Whole view" then scenePresets else presets
		local names = {}
		for _, p in list do table.insert(names, p.name) end
		return names
	end
	hudDeps.getStylePacks = function()
		if state.captureSource == "Whole view" then return {} end
		local StylePacks = require(script:WaitForChild("StylePacks"))
		return StylePacks.list()
	end
	hudDeps.setFrameLocked = function(locked)
		state.frameLocked = locked == true
		hud.refreshFromState()
		setStatus(if state.frameLocked
			then "Frame locked — the crop stays put while you orbit or move the model."
			else "Frame unlocked — Model mode keeps the crop centered.")
	end
	hudDeps.setBloomHalo = function(value)
		state.bloomHalo = math.clamp(tonumber(value) or 0.55, 0, 1)
		setStatus(string.format("Bloom fringe: %d%%", math.floor(state.bloomHalo * 100 + 0.5)))
	end
	hudDeps.applyPresetByName = function(name)
		presetHooks.apply(name)
	end
	hudDeps.saveCurrentPreset = function(name)
		presetHooks.saveCurrent(name)
	end
	hudDeps.updatePresetByName = function(name)
		presetHooks.update(name)
	end
	hudDeps.renamePresetByName = function(name, newName)
		presetHooks.rename(name, newName)
	end
	hudDeps.deletePresetByName = function(name)
		presetHooks.remove(name)
	end
	hudDeps.openBatch = function()
		editorCallbacks.openBatchDock()
	end
	hudDeps.getScaleOS = function()
		local src = state.lastCaptureSourceSize
		local cam = Workspace.CurrentCamera
		if src and cam and cam.ViewportSize.X > 0 then
			return math.max(src.X / cam.ViewportSize.X, 1)
		end
		return 1
	end
	hudDeps.getHintCount = function()
		local ok, n = pcall(function() return plugin:GetSetting(SETTING_PREFIX .. "HintCaptures") end)
		return if ok then (tonumber(n) or 0) else 0
	end
end

-- =====================================================================
-- Presets: the ONE apply/save/update/remove implementation (the HUD menu and
-- the dock panel are thin callers). Model presets carry framing + background +
-- effects; scene presets carry an absolute camera + size + effects.
-- =====================================================================

do
	local StylePacks = require(script:WaitForChild("StylePacks"))

	local function findIndex(list, name)
		for i, p in list do
			if p.name == name then return i end
		end
		return nil
	end

	local function resolveNamedLook(name)
		return Presets.resolve(name, presets, state, StylePacks.list())
	end

	-- Push freshly-applied state at every surface, and restyle the selected
	-- shot when one is on screen (apply scope: grade → this shot, framing →
	-- the next capture).
	local function broadcastApplied()
		hud.refreshFromState()
		editorUI.refreshEffectControls()
		local sel = session.selectedId()
		if sel then
			session.updateEdits(sel, state)
		end
		if state.originalBuffer then
			editorUI.requestEditRender()
		end
		lightPreview.refresh()
	end

	local function applyModelPreset(p)
		local v = Presets.sanitizeValues(p.values) or p.values
		applyMode("Selected model", false)
		state.iconWidth = Presets.clampOutputDimension(v.iconWidth, DEFAULT_ICON_SIZE)
		state.iconHeight = Presets.clampOutputDimension(v.iconHeight, DEFAULT_ICON_SIZE)
		state.aspectRatio = v.aspectRatio
		state.fov = v.fov
		state.orbitYaw = v.orbitYaw
		state.orbitPitch = v.orbitPitch
		state.orbitRoll = v.orbitRoll
		state.orbitDistance = v.orbitDistance
		state.panX = v.panX
		state.panY = v.panY
		state.centerMode = v.centerMode
		state.framingMode = v.framingMode
		state.fitPadding = v.fitPadding
		state.backgroundMode = v.backgroundMode
		state.particleMode = v.particleMode
		state.studioLightEnabled = v.studioLightEnabled
		state.studioLightAzimuth = v.studioLightAzimuth
		state.studioLightElevation = v.studioLightElevation
		state.studioLightStrength = v.studioLightStrength
		state.studioFillStrength = v.studioFillStrength
		state.studioLightShadows = v.studioLightShadows
		state.bloomHalo = if type(v.bloomHalo) == "number" then math.clamp(v.bloomHalo, 0, 1) else 0.55
		state.frameLocked = v.frameLocked == true
		state.keyA = Presets.color3FromRGB(v.keyA)
		state.keyB = Presets.color3FromRGB(v.keyB)
		state.solidBg = Presets.color3FromRGB(v.solidBg)
		state.hueShift = v.hueShift
		state.adjustmentsEnabled = v.adjustmentsEnabled
		state.saturation = v.saturation
		state.brightness = v.brightness
		state.contrast = v.contrast
		state.outlineThickness = v.outlineThickness
		state.outlineEnabled = v.outlineEnabled
		state.outlineColor = Presets.color3FromRGB(v.outlineColor)
		state.outlineOpacity = v.outlineOpacity
		state.chromaticEnabled = v.chromaticEnabled
		state.chromaticAmount = v.chromaticAmount
		state.glowEnabled = v.glowEnabled
		state.glowRadius = v.glowRadius
		state.glowColor = Presets.color3FromRGB(v.glowColor)
		state.glowOpacity = v.glowOpacity
		state.shadowEnabled = v.shadowEnabled
		state.shadowOffsetX = v.shadowOffsetX
		state.shadowOffsetY = v.shadowOffsetY
		state.shadowBlur = v.shadowBlur
		state.shadowColor = Presets.color3FromRGB(v.shadowColor)
		state.shadowOpacity = v.shadowOpacity
		state.innerShadowEnabled = v.innerShadowEnabled
		state.innerShadowOffsetX = v.innerShadowOffsetX
		state.innerShadowOffsetY = v.innerShadowOffsetY
		state.innerShadowBlur = v.innerShadowBlur
		state.innerShadowColor = Presets.color3FromRGB(v.innerShadowColor)
		state.innerShadowOpacity = v.innerShadowOpacity
		hud.applyCropRect(v.cropRect)
		broadcastApplied()
		local moved = rig.applyOrbitTweened()
		if moved then
			setStatus("Applied preset: " .. p.name)
		else
			setStatus("Applied preset: " .. p.name .. " (select a Model or Part to see the framing)")
		end
	end

	local function applyScenePreset(p)
		local v = p.values
		applyMode("Whole view", false)
		state.iconWidth = Presets.clampOutputDimension(v.iconWidth, DEFAULT_ICON_SIZE)
		state.iconHeight = Presets.clampOutputDimension(v.iconHeight, DEFAULT_ICON_SIZE)
		state.aspectRatio = v.aspectRatio
		state.fov = v.fov
		state.hueShift = v.hueShift
		state.adjustmentsEnabled = v.adjustmentsEnabled
		state.saturation = v.saturation
		state.brightness = v.brightness
		state.contrast = v.contrast
		state.outlineThickness = v.outlineThickness
		state.outlineEnabled = v.outlineEnabled
		state.outlineColor = Presets.color3FromRGB(v.outlineColor)
		state.outlineOpacity = v.outlineOpacity
		state.chromaticEnabled = v.chromaticEnabled
		state.chromaticAmount = v.chromaticAmount
		state.glowEnabled = v.glowEnabled
		state.glowRadius = v.glowRadius
		state.glowColor = Presets.color3FromRGB(v.glowColor)
		state.glowOpacity = v.glowOpacity
		state.shadowEnabled = v.shadowEnabled
		state.shadowOffsetX = v.shadowOffsetX
		state.shadowOffsetY = v.shadowOffsetY
		state.shadowBlur = v.shadowBlur
		state.shadowColor = Presets.color3FromRGB(v.shadowColor)
		state.shadowOpacity = v.shadowOpacity
		state.innerShadowEnabled = v.innerShadowEnabled
		state.innerShadowOffsetX = v.innerShadowOffsetX
		state.innerShadowOffsetY = v.innerShadowOffsetY
		state.innerShadowBlur = v.innerShadowBlur
		state.innerShadowColor = Presets.color3FromRGB(v.innerShadowColor)
		state.innerShadowOpacity = v.innerShadowOpacity
		hud.applyCropRect(v.cropRect)
		broadcastApplied()
		rig.tweenCameraTo(Presets.cframeFromComponents(v.cam))
		-- Hand the camera back to Studio once the tween lands: Whole view is the
		-- free-camera workflow.
		task.delay(CameraRig.RANGES.centerTweenTime + 0.1, function()
			if state.captureSource == "Whole view" and not rig.isTweening() then
				local cam = Workspace.CurrentCamera
				if cam then pcall(function() cam.CameraType = Enum.CameraType.Custom end) end
			end
		end)
		setStatus("Applied view: " .. p.name)
	end

	presetHooks.list = function()
		local list = if state.captureSource == "Whole view" then scenePresets else presets
		local names = {}
		for _, p in list do table.insert(names, p.name) end
		return names
	end

	presetHooks.apply = function(name)
		if state.captureSource == "Whole view" then
			local i = findIndex(scenePresets, name)
			if i then applyScenePreset(scenePresets[i]) end
		else
			local resolved = resolveNamedLook(name)
			if resolved then applyModelPreset(resolved) end
		end
	end

	presetHooks.saveCurrent = function(rawName)
		local scene = state.captureSource == "Whole view"
		local name = (tostring(rawName or ""):gsub("^%s+", ""):gsub("%s+$", ""))
		if scene then
			local cam = Workspace.CurrentCamera
			if not cam then setStatus("No camera to save.", true) return end
			if name == "" then name = string.format("View %d", #scenePresets + 1) end
			if findIndex(scenePresets, name) then
				setStatus("A preset named " .. name .. " already exists.", true)
				return
			end
			table.insert(scenePresets, Presets.sceneFromState(name, state, cam.CFrame, cam.FieldOfView))
			saveScenePresets()
			setStatus("Saved view preset: " .. name .. " (manage it in the Studio dock)")
		else
			if name == "" then name = string.format("Preset %d", #presets + 1) end
			if findIndex(presets, name) then
				setStatus("A preset named " .. name .. " already exists.", true)
				return
			end
			table.insert(presets, Presets.fromState(name, state))
			savePresets()
			setStatus("Saved preset: " .. name .. " (manage it in the Studio dock)")
		end
		editorUI.refreshPresetLists()
	end

	presetHooks.update = function(name)
		if state.captureSource == "Whole view" then
			local i = findIndex(scenePresets, name)
			local cam = Workspace.CurrentCamera
			if i and cam then
				scenePresets[i] = Presets.sceneFromState(name, state, cam.CFrame, cam.FieldOfView)
				saveScenePresets()
				setStatus("Updated view preset: " .. name)
			end
		else
			local i = findIndex(presets, name)
			if i then
				presets[i] = Presets.fromState(name, state)
				savePresets()
				setStatus("Updated preset: " .. name)
			end
		end
		editorUI.refreshPresetLists()
	end

	presetHooks.rename = function(oldName, rawName)
		local list = if state.captureSource == "Whole view" then scenePresets else presets
		local name = (tostring(rawName or ""):gsub("^%s+", ""):gsub("%s+$", ""))
		if name == "" then
			setStatus("Preset name cannot be empty.", true)
			return
		end
		local existing = findIndex(list, name)
		if existing and name ~= oldName then
			setStatus("A preset named " .. name .. " already exists.", true)
			return
		end
		local i = findIndex(list, oldName)
		if not i then return end
		list[i].name = name
		if state.captureSource == "Whole view" then saveScenePresets() else savePresets() end
		editorUI.refreshPresetLists()
		setStatus("Renamed preset: " .. oldName .. " → " .. name)
	end

	presetHooks.remove = function(name)
		if state.captureSource == "Whole view" then
			local i = findIndex(scenePresets, name)
			if i then
				table.remove(scenePresets, i)
				saveScenePresets()
			end
		else
			local i = findIndex(presets, name)
			if i then
				table.remove(presets, i)
				savePresets()
			end
		end
		editorUI.refreshPresetLists()
		setStatus("Removed preset: " .. name)
	end
end

-- =====================================================================
-- Batch Export: separate dock; three-way exclusion with the capture session
-- (both drive the camera).
-- =====================================================================

do
	local BatchUI = require(script:WaitForChild("BatchUI"))
	local WorkflowSchema = require(script:WaitForChild("WorkflowSchema"))
	local WorkflowStore = require(script:WaitForChild("WorkflowStore"))
	local WorkflowCompiler = require(script:WaitForChild("WorkflowCompiler"))
	local SubjectSandbox = require(script:WaitForChild("SubjectSandbox"))
	local WorkflowEditor = require(script:WaitForChild("WorkflowEditor"))
	local workflowStore = WorkflowStore.create(plugin, WorkflowSchema)
	local batchStudioSnapshot = StudioSnapshot.create()
	local workflowWidget = plugin:CreateDockWidgetPluginGui(widgetId("PixelForgeWorkflowEditor"), DockWidgetPluginGuiInfo.new(
		Enum.InitialDockState.Float, false, true, 980, 720, 760, 540
	))
	workflowWidget.Title = "PixelForge - Capture Workflows"
	workflowWidget.Name = "PixelForgeWorkflowEditor"
	local handle = nil
	local batchUserReady = false
	local batchWidget = nil
	local function compileWorkflow(workflow, sources)
		return WorkflowCompiler.compile(WorkflowSchema, workflow, sources, {
			currentPreset = Presets.fromState("Current setup", state),
			getPreset = function(name)
				local StylePacks = require(script:WaitForChild("StylePacks"))
				return Presets.resolve(name, presets, state, StylePacks.list())
			end,
		})
	end
	local workflowEditor = WorkflowEditor.create({
		widget = workflowWidget,
		UIModule = UIModule,
		Schema = WorkflowSchema,
		store = workflowStore,
		getPresetNames = function()
			local StylePacks = require(script:WaitForChild("StylePacks"))
			local names = { "Current setup" }
			for _, name in StylePacks.names() do table.insert(names, name) end
			for _, preset in presets do
				if not StylePacks.isPack(preset.name) then table.insert(names, preset.name) end
			end
			return names
		end,
		getPresetSnapshot = function(name)
			local StylePacks = require(script:WaitForChild("StylePacks"))
			local resolved = Presets.resolve(name, presets, state, StylePacks.list())
			return if resolved then resolved.values else nil
		end,
		compile = compileWorkflow,
		gatherTargets = BatchUI.gatherTargets,
		onSaved = function(workflow)
			if handle and not handle.isRunning() then handle.selectWorkflow(workflow.id) end
		end,
		-- Returns false when the handoff is refused so the editor can tell the
		-- user why nothing happened (a silent no-op reads as a dead button).
		onCaptureRequested = function(workflowId, sources)
			if RunService:IsRunning() then
				Dialogs.showPlaytestCapture(plugin, UIModule)
				return true
			end
			if not handle or not batchWidget or handle.isRunning() then return false end
			workflowWidget.Enabled = false
			batchUserReady = true
			batchWidget.Enabled = true
			handle.openWorkflow(workflowId, sources)
			return true
		end,
	})

	local batchButton = toolbar:CreateButton(
		"Batch Export",
		"Capture many models with one setup, then save and/or upload them all",
		"rbxassetid://123598944879585"
	)
	batchWidget = plugin:CreateDockWidgetPluginGui(widgetId("PixelForgeBatchExport"), DockWidgetPluginGuiInfo.new(
		Enum.InitialDockState.Float, false, true, 520, 760, 440, 560
	))
	batchWidget.Title = "PixelForge - Batch Export"
	batchWidget.Name = "PixelForgeBatchExport"

	local batchViewportSnapshot = nil
	local batchFrameKeys = {
		"captureSource", "iconWidth", "iconHeight", "cropRect", "fov",
		"orbitYaw", "orbitPitch", "orbitRoll", "orbitDistance", "panX", "panY",
		"centerMode", "centerCustomPart", "framingMode", "fitPadding",
	}
	local function readBatchFrame()
		local out = {}
		for _, key in batchFrameKeys do out[key] = state[key] end
		local crop = state.cropRect
		if crop then
			out.cropRect = if crop.cx then { crop.cx, crop.cy, crop.w, crop.h }
				else { crop[1], crop[2], crop[3], crop[4] }
		end
		return out
	end
	local batchViewport = {}
	function batchViewport.begin(target, values)
		if batchViewportSnapshot then batchViewport.finish() end
		local rawFrame = {}
		for _, key in batchFrameKeys do rawFrame[key] = state[key] end
		batchViewportSnapshot = { frame = rawFrame, selection = Selection:Get() }
		for _, key in batchFrameKeys do
			if values[key] ~= nil then state[key] = values[key] end
		end
		state.captureSource = "Selected model"
		Selection:Set({ target })
		hud.setBatchMode(true)
		hud.setActive(true)
		if values.cropRect then hud.applyCropRect(values.cropRect) end
		hud.refreshFromState()
	end
	function batchViewport.snapshot()
		return readBatchFrame()
	end
	function batchViewport.applyCropRect(cropRect)
		if cropRect then hud.applyCropRect(cropRect) end
	end
	function batchViewport.setBusy(busy)
		hud.setBusy(busy)
	end
	function batchViewport.finish()
		local result = readBatchFrame()
		hud.setBusy(false)
		hud.setActive(false)
		hud.setBatchMode(false)
		if batchViewportSnapshot then
			for _, key in batchFrameKeys do state[key] = batchViewportSnapshot.frame[key] end
			pcall(function() Selection:Set(batchViewportSnapshot.selection) end)
			batchViewportSnapshot = nil
		end
		return result
	end

	handle = BatchUI.create({
		plugin = plugin,
		widget = batchWidget,
		UIModule = UIModule,
		state = state,
		rig = {
			orbitTargetCFrame = rig.orbitTargetCFrame,
			computeFitOrbit = rig.computeFitOrbit,
			RANGES = rig.RANGES,
		},
		viewport = batchViewport,
		captureTarget = captureCtl.captureTarget,
		CaptureMath = CaptureMath,
		Presets = Presets,
		getPresets = function() return presets end,
		WorkflowSchema = WorkflowSchema,
		WorkflowCompiler = WorkflowCompiler,
		SubjectSandbox = SubjectSandbox,
		workflowStore = workflowStore,
		workflowEditor = workflowEditor,
		studioSnapshot = batchStudioSnapshot,
		uploader = uploader,
		library = library,
		dialogs = {
			showHelperApp = function() openConfigureUpload() end,
		},
	})

	massExportActive = function()
		return batchWidget.Enabled or handle.isRunning()
	end
	notifyMassBusy = function()
		if not batchWidget.Enabled then
			batchUserReady = true
			batchWidget.Enabled = true
		end
		handle.flashNotice("Close Batch Export to use the capture view")
	end

	editorCallbacks.openBatchDock = function()
		if RunService:IsRunning() then
			Dialogs.showPlaytestCapture(plugin, UIModule)
			return
		end
		batchWidget.Enabled = true
	end

	local batchPriming = true

	batchButton.Click:Connect(function()
		batchUserReady = true
		if RunService:IsRunning() then
			Dialogs.showPlaytestCapture(plugin, UIModule)
			return
		end
		batchWidget.Enabled = not batchWidget.Enabled
	end)

	-- First-enable veto BEFORE any other Enabled handler (Studio's async layout
	-- restore must not open the dock uninvited).
	batchWidget:GetPropertyChangedSignal("Enabled"):Connect(function()
		if batchPriming then return end
		if batchWidget.Enabled and not batchUserReady then
			batchWidget.Enabled = false
			return
		end
	end)

	batchWidget.Enabled = true
	task.defer(function()
		batchWidget.Enabled = false
		batchPriming = false
	end)

	-- Programmatic opens (the HUD's "Batch export…" entry) count as user intent.
	local prevOpen = editorCallbacks.openBatchDock
	editorCallbacks.openBatchDock = function()
		batchUserReady = true
		prevOpen()
	end

	local built = false
	batchWidget:GetPropertyChangedSignal("Enabled"):Connect(function()
		if batchPriming then return end
		batchButton:SetActive(batchWidget.Enabled)
		if batchWidget.Enabled then
			-- Mutual exclusion: Batch owns the camera while open.
			setSessionActive(false)
			if not built then
				built = true
				handle.build()
			elseif not handle.isRunning() then
				handle.build()
			end
		end
	end)

	RunService.Heartbeat:Connect(function()
		if RunService:IsRunning() and batchWidget.Enabled then
			batchWidget.Enabled = false
		end
	end)

	plugin.Unloading:Connect(function()
		pcall(handle.onClose)
		pcall(workflowEditor.onClose)
	end)
	workflowWidget:GetPropertyChangedSignal("Enabled"):Connect(function()
		if not workflowWidget.Enabled then pcall(workflowEditor.onClose) end
	end)
end

-- =====================================================================
-- Plugin actions (users bind their own shortcuts in Studio settings)
-- =====================================================================

do
	local captureAction = plugin:CreatePluginAction(
		"PixelForgeCaptureCurrent",
		"PixelForge: Capture current view",
		"Capture the selected model or whole view using the current PixelForge setup",
		"rbxassetid://109100465125508",
		true
	)
	captureAction.Triggered:Connect(function() editorCallbacks.requestCapture() end)
	local frameAction = plugin:CreatePluginAction(
		"PixelForgeFrameSelection",
		"PixelForge: Frame selection",
		"Center and fit the selected Model or Part using the current camera angle",
		"rbxassetid://109100465125508",
		true
	)
	frameAction.Triggered:Connect(function() rig.frameCameraOnSelection(false) end)
	local saveAction = plugin:CreatePluginAction(
		"PixelForgeSaveLastPng",
		"PixelForge: Save last PNG",
		"Save the most recent PixelForge capture through the local Uploader",
		"rbxassetid://109100465125508",
		true
	)
	saveAction.Triggered:Connect(function() editorCallbacks.requestSave() end)
end

-- =====================================================================
-- Start over: explicit, destructive-by-consent session reset. Presets,
-- Library, and onboarding flags always survive.
-- =====================================================================

editorCallbacks.startOver = function()
	lightPreview.close()
	local RESET_SETTING_KEYS = {
		"iconWidth", "iconHeight", "fov", "orbitYaw", "orbitPitch", "orbitRoll",
		"orbitDistance", "panX", "panY", "centerMode", "aspectRatio",
		"backgroundMode", "keyA", "keyB", "solidBg",
	}

	-- 1. Drop the active surface + every stored shot.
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
	state.displayBuffer = nil
	state.originalWidth, state.originalHeight = 0, 0
	state.previewWidth, state.previewHeight = 0, 0
	state.displayWidth, state.displayHeight = 0, 0
	session.clear()

	-- 2. Defaults.
	state.iconWidth = DEFAULT_ICON_SIZE
	state.iconHeight = DEFAULT_ICON_SIZE
	state.aspectRatio = "1:1"
	state.fov = 50
	state.orbitYaw = 0
	state.orbitPitch = -15
	state.orbitRoll = 0
	state.orbitDistance = 1.0
	state.panX = 0
	state.panY = 0
	state.centerMode = "Model"
	state.centerCustomPart = nil
	state.framingMode = "Manual"
	state.fitPadding = 0
	state.backgroundMode = "Transparent"
	state.particleMode = "As authored"
	state.studioLightEnabled = false
	state.studioLightAzimuth = -35
	state.studioLightElevation = 35
	state.studioLightStrength = 2
	state.studioFillStrength = 0.35
	state.studioLightShadows = true
	state.bloomHalo = 0.55
	state.frameLocked = false
	state.keyA = Color3.fromRGB(255, 0, 255)
	state.keyB = Color3.fromRGB(0, 255, 0)
	state.solidBg = DEFAULT_SOLID_BG
	state.hueShift = 0
	state.adjustmentsEnabled = false
	state.saturation = 0
	state.brightness = 0
	state.contrast = 0
	state.outlineThickness = 0
	state.outlineEnabled = false
	state.outlineColor = Color3.fromRGB(0, 0, 0)
	state.outlineOpacity = 1.0
	state.chromaticEnabled = false
	state.chromaticAmount = 2
	state.glowEnabled = false
	state.glowRadius = 8
	state.glowColor = Color3.fromRGB(110, 175, 255)
	state.glowOpacity = 0.75
	state.shadowEnabled = false
	state.shadowOffsetX = 4
	state.shadowOffsetY = 6
	state.shadowBlur = 8
	state.shadowColor = Color3.fromRGB(0, 0, 0)
	state.shadowOpacity = 0.55
	state.innerShadowEnabled = false
	state.innerShadowOffsetX = 3
	state.innerShadowOffsetY = 3
	state.innerShadowBlur = 6
	state.innerShadowColor = Color3.fromRGB(0, 0, 0)
	state.innerShadowOpacity = 0.35
	state.capturedName = ""
	state.capturedHasTransparency = false
	state.captureSource = "Selected model"
	state.cropRect = nil
	state.lastFitTarget = nil
	rig.forgetCamera()

	-- 3. Resync every surface silently.
	pcall(function()
		hud.resetRects()
		hud.refreshFromState()
		editorUI.resetVisuals()
		editorUI.refreshEffectControls()
		editorUI.refreshPresetLists()
	end)

	-- 4. Wipe the legacy per-value settings keys.
	for _, key in RESET_SETTING_KEYS do
		pcall(function() plugin:SetSetting(SETTING_PREFIX .. key, nil) end)
	end

	setStatus("Started over. Select a model and capture when ready.")
end

-- =====================================================================
-- Cleanup
-- =====================================================================

plugin.Unloading:Connect(function()
	pcall(lightPreview.close)
	pcall(studio.restore)
	pcall(function() hud.destroy() end)
	pcall(function() rig.destroy() end)
	pcall(function() session.clear() end)
	if state.previewEditableImage then
		pcall(function() state.previewEditableImage:Destroy() end)
	end
	if state.fullEditableImage then
		pcall(function() state.fullEditableImage:Destroy() end)
	end
end)

-- =====================================================================
-- Onboarding: first-run welcome vs post-update changelog (mutually exclusive)
-- =====================================================================

do
	local welcomeKey = SETTING_PREFIX .. "WelcomeShown"
	local versionKey = SETTING_PREFIX .. "LastSeenVersion"
	local okWelcome, welcomeShown = pcall(function() return plugin:GetSetting(welcomeKey) end)
	local okVer, lastSeen = pcall(function() return plugin:GetSetting(versionKey) end)

	local showedWelcome = false
	local showedChangelog = false
	if not okWelcome or not welcomeShown then
		showedWelcome = true
		pcall(function() plugin:SetSetting(welcomeKey, true) end)
		pcall(function() plugin:SetSetting(versionKey, Changelog.VERSION) end)
		task.delay(0.5, function()
			pcall(function()
				Dialogs.showWelcome(plugin, UIModule, { onConfigureUpload = openConfigureUpload })
			end)
		end)
	elseif (not okVer) or type(lastSeen) ~= "string" or lastSeen ~= Changelog.VERSION then
		showedChangelog = true
		local previous: string? = if type(lastSeen) == "string" then lastSeen else nil
		local entries = Changelog.entriesSince(previous)
		pcall(function() plugin:SetSetting(versionKey, Changelog.VERSION) end)
		if #entries > 0 then
			task.delay(0.5, function()
				pcall(function() Dialogs.showChangelog(plugin, UIModule, entries, Changelog.VERSION) end)
			end)
		end
	end

	-- Creator Store only. itch/local rbxmx installs have AssetId 0.
	-- Skip when welcome or changelog already owns this session.
	local StoreInstall = require(script:WaitForChild("StoreInstall"))
	local reviewKey = SETTING_PREFIX .. "ReviewPromptShown"
	local okReview, reviewShown = pcall(function() return plugin:GetSetting(reviewKey) end)
	if
		not showedWelcome
		and not showedChangelog
		and StoreInstall.isCreatorStore(plugin)
		and (not okReview or not reviewShown)
	then
		pcall(function() plugin:SetSetting(reviewKey, true) end)
		task.delay(0.8, function()
			pcall(function() Dialogs.showStoreReview(plugin, UIModule) end)
		end)
	end
end

setStatus("Ready. Click Capture on the toolbar, select a model, and frame it in the viewport.")
editorUI.refreshPresetLists()
editorUI.refreshUploaderReadiness()
editorUI.refreshActionStates()
