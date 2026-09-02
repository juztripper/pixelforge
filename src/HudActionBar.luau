--!nocheck
-- The HUD's floating action bar + fine-tune flyout. Built by CaptureHUD.create
-- via HudActionBar.build(ctx) — split into its own module so neither factory
-- function approaches Luau's 200-register limit.
--
-- The bar is FIXED at the bottom-center of the viewport (the rect clamps above
-- it), one row: mode · W×H + aspect lock · size menu · background · views ·
-- fine-tune · presets · Capture. All popups parent inside the HUD ScreenGui
-- (ctx.ui is bound to it), so every panel hides with the HUD during shots.
--
-- Controls follow the kit's silent-resync contract: refreshAll()/refreshControls
-- re-read state without firing onChange, so preset applies and camera folds
-- can't feedback-loop.

local Theme = require(script.Parent.Theme)
local Presets = require(script.Parent.Presets)

local HudActionBar = {}

local BAR_H = 38
local BAR_BOTTOM = 10
local BAR_STATUS_GAP = 8
local BAR_SIDE_MARGIN = 16
local BAR_REFERENCE_HEIGHT = 900
local BAR_MIN_SCALE = 0.82
local BAR_MAX_SCALE = 1.45
local BAR_MIN_FIT_SCALE = 0.82
local BAR_RESERVE = 60
local FLYOUT_MIN_H = 120
local FLYOUT_MAX_H = 520
local FLYOUT_BORDER_ALLOWANCE = 2
local SIZE_PRESETS = {
	{ width = 128, height = 128, label = "128 × 128" },
	{ width = 256, height = 256, label = "256 × 256" },
	{ width = 512, height = 512, label = "512 × 512" },
	{ width = 1024, height = 1024, label = "1024 × 1024" },
	{ width = 1920, height = 1080, label = "1920 × 1080 (HD)" },
	{ width = 3840, height = 2160, label = "3840 × 2160 (4K)" },
}

function HudActionBar.build(ctx)
	local ui = ctx.ui
	local state = ctx.state
	local rig = ctx.rig
	local deps = ctx.deps
	local pose = deps.pose

	local bar = Instance.new("Frame")
	bar.AnchorPoint = Vector2.new(0.5, 1)
	bar.Size = UDim2.fromOffset(0, BAR_H)
	bar.AutomaticSize = Enum.AutomaticSize.X
	bar.BorderSizePixel = 0
	bar.ZIndex = 20
	Theme.mark(bar, "titlebarBg")
	ui.corner(bar, 4)
	ui.themedStroke(bar, "border")
	bar.Parent = ctx.root
	ui.padding(bar, 8, 6, 8, 6)
	ui.hlist(bar, 6)

	local barScale = Instance.new("UIScale")
	barScale.Parent = bar

	-- Status line floating above the bar (the HUD home for setStatus text).
	local statusLabel = Instance.new("TextLabel")
	statusLabel.AnchorPoint = Vector2.new(0.5, 1)
	statusLabel.AutomaticSize = Enum.AutomaticSize.XY
	statusLabel.BackgroundColor3 = Color3.fromRGB(20, 20, 20)
	statusLabel.BackgroundTransparency = 0.2
	statusLabel.BorderSizePixel = 0
	statusLabel.TextSize = 12
	statusLabel.TextWrapped = true
	statusLabel.ZIndex = 21
	statusLabel.Visible = false
	ui.applyFont(statusLabel, Enum.FontWeight.SemiBold)
	ui.corner(statusLabel, 3)
	statusLabel.Parent = ctx.root
	local statusScale = Instance.new("UIScale")
	statusScale.Parent = statusLabel
	do
		local pad = Instance.new("UIPadding")
		pad.PaddingLeft = UDim.new(0, 8)
		pad.PaddingRight = UDim.new(0, 8)
		pad.PaddingTop = UDim.new(0, 4)
		pad.PaddingBottom = UDim.new(0, 4)
		pad.Parent = statusLabel
	end

	local api = {}
	local controls = {} -- named handles for silent resync
	local uiVisible = true

	-- ------------------------------------------------------------------
	-- Status + error shake

	local statusToken = 0
	function api.setStatus(text: string, isError: boolean?)
		statusToken += 1
		local token = statusToken
		statusLabel.Text = text
		statusLabel.TextColor3 = if isError then Theme.get().error else Color3.fromRGB(225, 225, 225)
		statusLabel.Visible = uiVisible and text ~= ""
		task.delay(if isError then 6 else 3.5, function()
			if token == statusToken then
				statusLabel.Visible = false
			end
		end)
	end

	local shaking = false
	function api.flashError(text: string)
		api.setStatus(text, true)
		if shaking then return end
		shaking = true
		task.spawn(function()
			local base = bar.Position
			local offsets = { -8, 7, -5, 4, -2, 0 }
			for _, off in offsets do
				bar.Position = base + UDim2.fromOffset(off, 0)
				task.wait(0.035)
			end
			bar.Position = base
			shaking = false
		end)
	end

	-- ------------------------------------------------------------------
	-- Cluster: mode

	local order = 0
	local function nextOrder(): number
		order += 1
		return order
	end

	local modeWrap = Instance.new("Frame")
	modeWrap.BackgroundTransparency = 1
	modeWrap.Size = UDim2.fromOffset(148, 24)
	modeWrap.LayoutOrder = nextOrder()
	modeWrap.Parent = bar
	controls.mode = ui.makeSegmented(modeWrap, {
		options = { "Model", "Whole view" },
		default = if state.captureSource == "Whole view" then "Whole view" else "Model",
		onChange = function(v)
			deps.applyMode(if v == "Whole view" then "Whole view" else "Selected model")
		end,
	})
	controls.mode.frame.Size = UDim2.fromScale(1, 1)

	-- Auto Fit is the primary framing mode, so keep it next to the Model mode
	-- selector instead of behind output-size or camera controls. Explicit ON / OFF
	-- text makes the state readable without relying on colour alone.
	local autoFitBtn = ui.makeButton("Auto Fit: ON", bar, { width = 92, height = 24, size = 11 })
	autoFitBtn.LayoutOrder = nextOrder()
	local function paintAutoFitButton()
		local enabled = state.framingMode == "Auto"
		local t = Theme.get()
		autoFitBtn.Text = if enabled then "Auto Fit: ON" else "Auto Fit: OFF"
		autoFitBtn.TextColor3 = if enabled then t.accentText else t.buttonText
		Theme.mark(autoFitBtn, if enabled then "accentBg" else "buttonBg")
		autoFitBtn:SetAttribute("Selected", enabled)
		local stroke = autoFitBtn:FindFirstChildOfClass("UIStroke")
		if stroke then
			Theme.mark(stroke, if enabled then "accentStroke" else "buttonBorder")
		end
	end
	ui.onTheme(autoFitBtn, paintAutoFitButton)
	autoFitBtn.MouseButton1Click:Connect(function()
		if ctx.busy then return end
		deps.setFramingMode(if state.framingMode == "Auto" then "Manual" else "Auto")
	end)
	ui.addTooltip(
		autoFitBtn,
		"Keeps every model corner inside the capture frame after model, frame, FOV, view, pivot, pose, preset, or viewport changes. Pan or zoom switches Auto Fit off.",
		"above"
	)

	-- Frame-lock pins the crop in screen space. It is not Auto Fit: orbit
	-- still turns the model, and Auto Fit still fits into this rectangle.
	local frameLockBtn = ui.makeButton("Lock frame: OFF", bar, { width = 108, height = 24, size = 11 })
	frameLockBtn.LayoutOrder = nextOrder()
	local function paintFrameLockButton()
		local locked = state.frameLocked == true
		local t = Theme.get()
		frameLockBtn.Text = if locked then "Lock frame: ON" else "Lock frame: OFF"
		frameLockBtn.TextColor3 = if locked then t.accentText else t.buttonText
		Theme.mark(frameLockBtn, if locked then "accentBg" else "buttonBg")
		frameLockBtn:SetAttribute("Selected", locked)
		local stroke = frameLockBtn:FindFirstChildOfClass("UIStroke")
		if stroke then
			Theme.mark(stroke, if locked then "accentStroke" else "buttonBorder")
		end
	end
	ui.onTheme(frameLockBtn, paintFrameLockButton)
	frameLockBtn.MouseButton1Click:Connect(function()
		if ctx.busy then return end
		if deps.setFrameLocked then
			deps.setFrameLocked(state.frameLocked ~= true)
		end
	end)
	ui.addTooltip(
		frameLockBtn,
		"Pins the capture rectangle on screen. Orbit and moving the model stay inside this crop. Auto Fit still fits into the locked rectangle and is a separate control.",
		"above"
	)

	local function divider()
		local d = Instance.new("Frame")
		d.BorderSizePixel = 0
		d.Size = UDim2.fromOffset(1, 22)
		d.LayoutOrder = nextOrder()
		Theme.mark(d, "border")
		d.Parent = bar
		return d
	end
	divider()

	-- ------------------------------------------------------------------
	-- Cluster: output size (W × H, aspect lock, size menu)

	local aspectLocked = true

	local function clampSize(n: number): number
		return Presets.clampOutputDimension(n, 256)
	end

	local wBox, hBox
	local function commitSize(changed: string, n: number)
		n = clampSize(n)
		if aspectLocked then
			local ar = state.iconWidth / state.iconHeight
			if changed == "w" then
				state.iconWidth = n
				state.iconHeight = clampSize(n / ar)
			else
				state.iconHeight = n
				state.iconWidth = clampSize(n * ar)
			end
		else
			if changed == "w" then state.iconWidth = n else state.iconHeight = n end
		end
		ctx.reaspectRect()
		api.syncSizeBoxes()
	end

	wBox = ui.makeNumberBox(state.iconWidth, bar, {
		width = 46, min = Presets.MIN_OUTPUT_SIZE, max = Presets.MAX_OUTPUT_SIZE,
		onCommit = function(n) commitSize("w", n) end,
	})
	wBox.box.LayoutOrder = nextOrder()
	local xLabel = ui.makeLabel("×", bar, { size = 12, role = "dimText" })
	xLabel.Size = UDim2.fromOffset(10, 24)
	xLabel.TextXAlignment = Enum.TextXAlignment.Center
	xLabel.LayoutOrder = nextOrder()
	hBox = ui.makeNumberBox(state.iconHeight, bar, {
		width = 46, min = Presets.MIN_OUTPUT_SIZE, max = Presets.MAX_OUTPUT_SIZE,
		onCommit = function(n) commitSize("h", n) end,
	})
	hBox.box.LayoutOrder = nextOrder()

	function api.syncSizeBoxes()
		wBox.setValue(state.iconWidth)
		hBox.setValue(state.iconHeight)
	end
	function api.aspectLocked(): boolean
		return aspectLocked
	end

	local lockBtn = ui.makeButton("", bar, { width = 30, height = 24 })
	lockBtn.LayoutOrder = nextOrder()
	local lockIcon = ui.makeIcon("lockClosed", lockBtn, { size = 13, role = false })
	lockIcon.AnchorPoint = Vector2.new(0.5, 0.5)
	lockIcon.Position = UDim2.fromScale(0.5, 0.5)
	local function paintLock()
		local t = Theme.get()
		if aspectLocked then
			lockBtn.BackgroundColor3 = t.accent
			lockIcon.ImageColor3 = t.accentText
			ui.setIcon(lockIcon, "lockClosed")
		else
			lockBtn.BackgroundColor3 = t.button
			lockIcon.ImageColor3 = t.buttonText
			ui.setIcon(lockIcon, "lockOpen")
		end
	end
	ui.onTheme(lockBtn, paintLock)
	lockBtn.MouseButton1Click:Connect(function()
		aspectLocked = not aspectLocked
		paintLock()
	end)
	ui.addTooltip(lockBtn, "Aspect lock: when on, resizing the frame or typing a size keeps the current ratio.", "above")

	local sizeBtn = ui.makeMenuButton("Size", bar, { width = 58, height = 24, size = 12 })
	sizeBtn.LayoutOrder = nextOrder()
	sizeBtn.MouseButton1Click:Connect(function()
		local entries = {}
		for _, preset in SIZE_PRESETS do
			table.insert(entries, {
				label = preset.label,
				checked = state.iconWidth == preset.width and state.iconHeight == preset.height,
				onClick = function()
					state.iconWidth = preset.width
					state.iconHeight = preset.height
					ctx.reaspectRect()
					api.syncSizeBoxes()
				end,
			})
		end
		ui.openMenu(sizeBtn, entries, 170)
	end)
	ui.addTooltip(sizeBtn, "Choose an output resolution preset, or type a custom size up to 4096 px per side.", "above")

	divider()

	-- (The background cluster is gone: transparent capture is the only model
	-- mode now — Whole view was already opaque — so there is nothing to pick.)

	-- ------------------------------------------------------------------
	-- Cluster: view recipes — Model mode only. Auto Fit has its persistent
	-- toggle and F performs a one-shot fit, so Fit is not duplicated here.

	local viewBtn = ui.makeMenuButton("View", bar, { width = 60, height = 24, size = 12 })
	viewBtn.LayoutOrder = nextOrder()
	viewBtn.MouseButton1Click:Connect(function()
		local entries = {}
		for _, r in rig.RECIPES do
			local name, yaw, pitch, roll = r[1], r[2], r[3], r[4]
			table.insert(entries, {
				label = name,
				onClick = function() deps.applyRecipe(name, yaw, pitch, roll) end,
			})
		end
		ui.openMenu(viewBtn, entries, 120)
	end)

	-- Animation posing uses the real selected model in Workspace, so the HUD
	-- preview and final capture include everything a ViewportFrame would omit.
	local poseBtn = ui.makeMenuButton("Pose", bar, { width = 62, height = 24, size = 12 })
	poseBtn.LayoutOrder = nextOrder()
	poseBtn.MouseButton1Click:Connect(function()
		local entries = {}
		if pose and pose.isActive() then
			table.insert(entries, {
				label = "Clear pose",
				onClick = function()
					pose.clear()
					deps.refitForFrameChange()
					api.refreshControls()
				end,
			})
			table.insert(entries, { label = "————", disabled = true })
		end
		local options = if pose then pose.options() else {}
		if #options == 0 then
			table.insert(entries, { label = "No Animation objects found", disabled = true })
		else
			for _, option in options do
				local item = option
				table.insert(entries, {
					label = item.label,
					checked = pose.activeName() == item.label,
					onClick = function()
						local ok, err = pose.apply(item.animation)
						if not ok then api.flashError(err or "Could not apply the pose.") end
						if ok then deps.refitForFrameChange() end
						api.refreshControls()
					end,
				})
			end
		end
		ui.openMenu(poseBtn, entries, 210)
	end)
	ui.addTooltip(poseBtn, "Pose the real selected model from Animation objects stored inside it.", "above")

	-- ------------------------------------------------------------------
	-- Cluster: fine-tune flyout

	local tuneBtn = ui.makeGlyphButton("⚙", bar, { size = 24, glyphSize = 15, variant = "solid" })
	tuneBtn.LayoutOrder = nextOrder()
	ui.addTooltip(tuneBtn, "Fine-tune camera values, framing pivot, and the active animation pose frame.", "above")

	local flyout = Instance.new("ScrollingFrame")
	flyout.BorderSizePixel = 0
	flyout.Size = UDim2.fromOffset(284, FLYOUT_MIN_H)
	flyout.AutomaticCanvasSize = Enum.AutomaticSize.None
	flyout.CanvasSize = UDim2.fromOffset(0, 0)
	flyout.ScrollBarThickness = 0
	flyout.ScrollingEnabled = false
	flyout.ScrollingDirection = Enum.ScrollingDirection.Y
	flyout.VerticalScrollBarInset = Enum.ScrollBarInset.ScrollBar
	flyout.ZIndex = 25
	flyout.Visible = false
	Theme.mark(flyout, "titlebarBg")
	ui.corner(flyout, 4)
	ui.themedStroke(flyout, "border")
	flyout.Parent = ctx.root
	local flyoutScale = Instance.new("UIScale")
	flyoutScale.Parent = flyout
	local flyoutPadding = ui.padding(flyout, 10, 8, 10, 8)
	local flyoutList = ui.vlist(flyout, 2)
	local lastFlyoutContentHeight: number? = nil

	-- UIListLayout.AbsoluteContentSize can lag while the flyout is hidden and
	-- has changed across Studio versions around Visible=false children. Measure
	-- the actual visible top-level rows instead. Every current row owns a fixed
	-- logical Y offset; the AbsoluteSize fallback keeps future auto-sized rows
	-- correct under the flyout's UIScale.
	local function measureFlyoutContentHeight(): number
		local total = flyoutPadding.PaddingTop.Offset + flyoutPadding.PaddingBottom.Offset
		local visibleCount = 0
		local scale = math.max(flyoutScale.Scale, 0.01)
		for _, child in flyout:GetChildren() do
			if child:IsA("GuiObject") and child.Visible then
				local size = child.Size
				local height = if size.Y.Scale == 0 and size.Y.Offset > 0
					then size.Y.Offset
					else child.AbsoluteSize.Y / scale
				total += math.max(0, height)
				visibleCount += 1
			end
		end
		if visibleCount > 1 then
			total += (visibleCount - 1) * flyoutList.Padding.Offset
		end
		return math.ceil(total + FLYOUT_BORDER_ALLOWANCE)
	end

	-- Match dropdown dismissal: a transparent layer behind the flyout consumes
	-- the next click anywhere else and closes the settings.
	local flyoutCatcher = Instance.new("TextButton")
	flyoutCatcher.Text = ""
	flyoutCatcher.BackgroundTransparency = 1
	flyoutCatcher.Size = UDim2.fromScale(1, 1)
	flyoutCatcher.ZIndex = 24
	flyoutCatcher.Visible = false
	flyoutCatcher.Parent = ctx.root
	local function setFlyoutVisible(visible: boolean)
		flyout.Visible = visible
		flyoutCatcher.Visible = visible
	end
	flyoutCatcher.MouseButton1Click:Connect(function()
		setFlyoutVisible(false)
	end)

	do
		local R = rig.RANGES
		local title = ui.makeLabel("Capture settings", flyout, { size = 12, weight = Enum.FontWeight.SemiBold, role = "subText" })
		title.LayoutOrder = 0
		controls.fitPadding = ui.makeSlider(flyout, {
			label = "Auto Fit padding %",
			min = 0,
			max = 20,
			default = state.fitPadding,
			step = 1,
			onChange = function(v)
				if not ctx.busy then deps.setFitPadding(v) end
			end,
		})
		controls.fitPadding.frame.LayoutOrder = 1
		ui.addTooltip(
			controls.fitPadding.frame,
			"Adds breathing room when Auto Fit is on. Use 0% when the limiting model edges should touch the capture frame.",
			"right"
		)

		local cameraTitle = ui.makeLabel("Camera", flyout, {
			size = 11, weight = Enum.FontWeight.SemiBold, role = "dimText",
		})
		cameraTitle.LayoutOrder = 10
		local defs = {
			{ key = "fov", label = "FOV", min = R.fovMin, max = R.fovMax, order = 11,
				apply = function(v) rig.gestureFov(v) end },
			{ key = "orbitYaw", label = "Yaw", min = R.yawMin, max = R.yawMax, order = 12,
				apply = function(v) rig.gestureOrbit(v, state.orbitPitch) end },
			{ key = "orbitPitch", label = "Pitch", min = R.pitchMin, max = R.pitchMax, order = 13,
				apply = function(v) rig.gestureOrbit(state.orbitYaw, v) end },
			{ key = "orbitRoll", label = "Roll", min = R.rollMin, max = R.rollMax, order = 14,
				apply = function(v) rig.gestureRoll(v) end },
			{ key = "orbitDistance", label = "Distance", min = R.distMin, max = R.distMax, order = 15,
				apply = function(v) rig.gestureDistance(v) end },
			{ key = "panX", label = "Pan X", min = R.panMin, max = R.panMax, order = 16,
				apply = function(v) rig.gesturePan(v, state.panY) end },
			{ key = "panY", label = "Pan Y", min = R.panMin, max = R.panMax, order = 17,
				apply = function(v) rig.gesturePan(state.panX, v) end },
		}
		controls.tune = {}
		for _, def in defs do
			local slider = ui.makeSlider(flyout, {
				label = def.label,
				min = def.min,
				max = def.max,
				default = state[def.key],
				onChange = function(v)
					if ctx.busy then return end
					def.apply(v)
				end,
			})
			slider.frame.LayoutOrder = def.order
			controls.tune[def.key] = slider
		end

		-- Framing pivot (centerMode). "Picked part" adopts the currently
		-- selected BasePart; with none picked, framing falls back to Model.
		local pivotRow = ui.makeDropdown(flyout, {
			label = "Pivot",
			options = { "Model bounds", "PrimaryPart", "Picked part" },
			default = if state.centerMode == "PrimaryPart" then "PrimaryPart"
				elseif state.centerMode == "Custom" then "Picked part"
				else "Model bounds",
			onChange = function(v)
				deps.setPivot(
					if v == "PrimaryPart" then "PrimaryPart"
					elseif v == "Picked part" then "Custom"
					else "Model"
				)
			end,
		})
		pivotRow.frame.LayoutOrder = 18
		controls.pivot = pivotRow

		local poseTime = ui.makeSlider(flyout, {
			label = "Pose frame",
			min = 0,
			max = 100,
			default = 0,
			step = 1,
			onChange = function(v)
				if pose and pose.isActive() then
					pose.setTime(v / 100)
					deps.refitForFrameChange()
				end
			end,
		})
		poseTime.frame.LayoutOrder = 19
		controls.poseTime = poseTime

		local appearanceTitle = ui.makeLabel("Capture appearance", flyout, {
			size = 11, weight = Enum.FontWeight.SemiBold, role = "dimText",
		})
		appearanceTitle.LayoutOrder = 30
		controls.particleMode = ui.makeDropdown(flyout, {
			label = "Particles",
			options = { "As authored", "Hidden", "Upright sprites" },
			default = state.particleMode,
			onChange = function(v) deps.setParticleMode(v) end,
		})
		controls.particleMode.frame.LayoutOrder = 31
		ui.addTooltip(
			controls.particleMode.frame,
			"Hidden removes particle emitters (including legacy fire, smoke, and sparkles) while preserving authored beams and trails. Upright sprites keeps ParticleEmitter sprites camera-facing with stable world-up; it does not change travel.",
			"right"
		)
		controls.studioLightEnabled = ui.makeCheckbox(flyout, {
			label = "Add capture light",
			default = state.studioLightEnabled,
			onChange = function(v) deps.setStudioLightEnabled(v) end,
		})
		controls.studioLightEnabled.frame.LayoutOrder = 32
		ui.addTooltip(
			controls.studioLightEnabled.frame,
			"Previews a temporary key and fill light live, then applies the same rig during capture. Authored Lighting is never changed.",
			"right"
		)

		controls.studioLight = {}
		local lightDefs = {
			{ key = "studioLightAzimuth", label = "Light angle", min = -180, max = 180, step = 1, order = 33 },
			{ key = "studioLightElevation", label = "Light height", min = -80, max = 80, step = 1, order = 34 },
			{ key = "studioLightStrength", label = "Key strength", min = 0, max = 8, step = 0.1, order = 35 },
			{ key = "studioFillStrength", label = "Fill strength", min = 0, max = 4, step = 0.05, order = 36 },
		}
		for _, def in lightDefs do
			local slider = ui.makeSlider(flyout, {
				label = def.label,
				min = def.min,
				max = def.max,
				step = def.step,
				default = state[def.key],
				onChange = function(v)
					if not ctx.busy then deps.setStudioLightValue(def.key, v) end
				end,
			})
			slider.frame.LayoutOrder = def.order
			controls.studioLight[def.key] = slider
		end
		controls.studioLightShadows = ui.makeCheckbox(flyout, {
			label = "Light casts shadows",
			default = state.studioLightShadows,
			onChange = function(v) deps.setStudioLightValue("studioLightShadows", v) end,
		})
		controls.studioLightShadows.frame.LayoutOrder = 37

		controls.bloomHalo = ui.makeSlider(flyout, {
			label = "Bloom fringe",
			min = 0,
			max = 1,
			step = 0.05,
			default = if type(state.bloomHalo) == "number" then state.bloomHalo else 0.55,
			onChange = function(v)
				if not ctx.busy and deps.setBloomHalo then deps.setBloomHalo(v) end
			end,
		})
		controls.bloomHalo.frame.LayoutOrder = 38
		ui.addTooltip(
			controls.bloomHalo.frame,
			"How much Studio Bloom, blur, and SunRays outside the silhouette stay in the transparent capture. Lower removes purple flash fringes. 1 keeps the full viewport glow.",
			"right"
		)

		local interfaceTitle = ui.makeLabel("Interface", flyout, {
			size = 11, weight = Enum.FontWeight.SemiBold, role = "dimText",
		})
		interfaceTitle.LayoutOrder = 50
		controls.uiScale = ui.makeDropdown(flyout, {
			label = "Interface size",
			options = { "100%", "125%", "150%" },
			default = string.format("%d%%", math.floor((state.uiScale or 1) * 100 + 0.5)),
			onChange = function(v)
				deps.setUiScale((tonumber(string.match(v, "%d+")) or 100) / 100)
			end,
		})
		controls.uiScale.frame.LayoutOrder = 51
	end

	tuneBtn.MouseButton1Click:Connect(function()
		setFlyoutVisible(not flyout.Visible)
		if flyout.Visible then
			api.refreshControls()
		end
	end)

	-- ------------------------------------------------------------------
	-- Cluster: presets menu

	local presetsBtn = ui.makeMenuButton("Presets", bar, { width = 78, height = 24, size = 12 })
	presetsBtn.LayoutOrder = nextOrder()
	presetsBtn.MouseButton1Click:Connect(function()
		local entries = {}
		local packs = if deps.getStylePacks then deps.getStylePacks() else {}
		if #packs > 0 then
			table.insert(entries, { label = "Style packs", disabled = true })
			for _, pack in packs do
				local item = pack
				table.insert(entries, {
					label = item.name,
					onClick = function() deps.applyPresetByName(item.name) end,
				})
			end
			table.insert(entries, { label = "———", disabled = true })
		end
		local names = deps.getPresetNames()
		if #names == 0 then
			table.insert(entries, { label = "No saved presets yet", disabled = true })
		end
		for _, name in names do
			table.insert(entries, {
				label = name,
				onClick = function() deps.applyPresetByName(name) end,
				actions = {
					{ label = "Update from current setup", icon = "reset", width = 28, onClick = function()
						deps.updatePresetByName(name)
					end },
					{ label = "Rename", icon = "editName", width = 28, onClick = function()
						ui.openTextPrompt(presetsBtn, "Rename preset", name, function(newName)
							deps.renamePresetByName(name, newName)
						end, 250, "center")
					end },
					{ label = "Delete", icon = "deletePreset", width = 28, danger = true, onClick = function()
						deps.deletePresetByName(name)
					end },
				},
			})
		end
		table.insert(entries, { label = "———", disabled = true })
		table.insert(entries, { label = "Save current setup", onClick = function()
			local defaultName = if state.captureSource == "Whole view"
				then string.format("View %d", #names + 1)
				else string.format("Preset %d", #names + 1)
			ui.openTextPrompt(presetsBtn, "Name preset", defaultName, function(name)
				deps.saveCurrentPreset(name)
			end, 250, "center")
		end })
		table.insert(entries, { label = "Batch export…", onClick = function()
			deps.openBatch()
		end })
		ui.openMenu(presetsBtn, entries, if #names > 0 then 250 else 170, "center")
	end)

	divider()

	-- The editor is intentionally hidden while framing and appears after a
	-- capture, but users can reopen history/effects at any time without taking
	-- a new shot or changing the capture-session lifecycle.
	local studioBtn = ui.makeButton("Studio", bar, { width = 64, height = 24, size = 12 })
	studioBtn.LayoutOrder = nextOrder()
	studioBtn.MouseButton1Click:Connect(function()
		if ctx.busy then return end
		deps.toggleStudio()
	end)
	ui.addTooltip(studioBtn, "Show or hide shot history, preview, effects, save, and upload.", "above")

	-- ------------------------------------------------------------------
	-- Capture

	local captureBtn = ui.makeButton("Capture", bar, {
		width = 104, height = 26, size = 13, variant = "primary", weight = Enum.FontWeight.Bold,
	})
	captureBtn.LayoutOrder = nextOrder()
	local captureIcon = ui.addButtonIcon(captureBtn, "camera", { size = 14, role = "imageAccentText" })
	captureBtn.MouseButton1Click:Connect(function()
		if ctx.busy then return end
		deps.requestCapture()
	end)

	-- ------------------------------------------------------------------
	-- Bar-level behaviors

	function api.setBusy(busy: boolean)
		autoFitBtn.AutoButtonColor = not busy
		captureBtn.Text = if busy then "Capturing…" else "Capture"
		captureBtn.AutoButtonColor = not busy
		local t = Theme.get()
		captureBtn.BackgroundColor3 = if busy then t.button else t.accent
		captureBtn.TextColor3 = if busy then t.dimText else t.accentText
		captureIcon.ImageColor3 = if busy then t.dimText else t.accentText
		if busy then
			setFlyoutVisible(false)
			ui.closeMenus()
		end
	end

	-- Silent resync of every control that mirrors state.
	function api.refreshControls()
		controls.mode.setValue(if state.captureSource == "Whole view" then "Whole view" else "Model")
		api.syncSizeBoxes()
		for key, slider in controls.tune do
			slider.setValue(state[key])
		end
		paintAutoFitButton()
		paintFrameLockButton()
		controls.fitPadding.setValue(state.fitPadding or 0)
		local manualFraming = state.framingMode == "Manual"
		controls.tune.orbitDistance.frame.Visible = manualFraming
		controls.tune.panX.frame.Visible = manualFraming
		controls.tune.panY.frame.Visible = manualFraming
		controls.pivot.setValue(
			if state.centerMode == "PrimaryPart" then "PrimaryPart"
			elseif state.centerMode == "Custom" then "Picked part"
			else "Model bounds"
		)
		controls.poseTime.frame.Visible = pose ~= nil and pose.isActive()
		if pose and pose.isActive() then controls.poseTime.setValue(pose.time() * 100) end
		controls.particleMode.setValue(state.particleMode or "As authored")
		controls.studioLightEnabled.setValue(state.studioLightEnabled == true)
		for key, slider in controls.studioLight do
			slider.setValue(state[key])
			slider.frame.Visible = state.studioLightEnabled == true
		end
		controls.studioLightShadows.setValue(state.studioLightShadows ~= false)
		controls.studioLightShadows.frame.Visible = state.studioLightEnabled == true
		if controls.bloomHalo then
			controls.bloomHalo.setValue(if type(state.bloomHalo) == "number" then state.bloomHalo else 0.55)
		end
		controls.uiScale.setValue(string.format("%d%%", math.floor((state.uiScale or 1) * 100 + 0.5)))
	end

	-- Mode-dependent visibility + full resync.
	function api.refreshAll()
		local scene = ctx.isScene()
		autoFitBtn.Visible = not scene
		frameLockBtn.Visible = not scene
		viewBtn.Visible = not scene
		poseBtn.Visible = not scene and pose ~= nil and pose.available()
		tuneBtn.Visible = not scene
		if scene then
			setFlyoutVisible(false)
		end
		api.refreshControls()
	end

	-- Called every frame from the HUD layout pass.
	function api.layout(vp: Vector2)
		-- Viewport height is the best proxy for perceived control size: width
		-- alone makes ultrawide displays enormous, while a fixed pixel size is
		-- illegible on dense 1440p/4K viewports. The square-root response keeps
		-- both ends gentle; width caps it on narrow views down to a readability
		-- floor, preserving the existing emergency behavior for tiny docks.
		local currentScale = math.max(barScale.Scale, 0.01)
		local unscaledW = bar.AbsoluteSize.X / currentScale
		local responsiveScale = math.clamp(
			math.sqrt(math.max(vp.Y, 1) / BAR_REFERENCE_HEIGHT),
			BAR_MIN_SCALE,
			BAR_MAX_SCALE
		)
		local desiredScale = responsiveScale * math.clamp(state.uiScale or 1, 1, 1.5)
		local fitScale = if unscaledW > 0
			then math.max(BAR_MIN_FIT_SCALE, (vp.X - BAR_SIDE_MARGIN) / unscaledW)
			else desiredScale
		local scale = math.min(desiredScale, fitScale)
		if math.abs(barScale.Scale - scale) > 0.01 then
			barScale.Scale = scale
		end
		statusScale.Scale = scale
		flyoutScale.Scale = scale

		local bottom = BAR_BOTTOM * scale
		bar.Position = UDim2.new(0, math.floor(vp.X / 2 + 0.5), 0, math.floor(vp.Y - bottom + 0.5))
		statusLabel.Position = UDim2.new(
			0,
			math.floor(vp.X / 2 + 0.5),
			0,
			math.floor(vp.Y - bottom - (BAR_H + BAR_STATUS_GAP) * scale + 0.5)
		)
		if flyout.Visible then
			local barPos = bar.AbsolutePosition - ctx.root.AbsolutePosition
			local tunePos = tuneBtn.AbsolutePosition - ctx.root.AbsolutePosition
			local edge = 4 * scale
			local availablePhysicalH = math.max(1, barPos.Y - edge * 2 - BAR_STATUS_GAP * scale)
			local viewportCapH = math.min(FLYOUT_MAX_H, availablePhysicalH / math.max(scale, 0.01))
			local contentH = measureFlyoutContentHeight()
			local flyoutH = math.min(math.max(contentH, FLYOUT_MIN_H), viewportCapH)
			local needsScroll = contentH > flyoutH + 0.5
			flyout.Size = UDim2.fromOffset(284, math.floor(flyoutH + 0.5))
			flyout.CanvasSize = UDim2.fromOffset(0, contentH)
			flyout.ScrollingEnabled = needsScroll
			flyout.ScrollBarThickness = if needsScroll then 4 else 0
			if lastFlyoutContentHeight ~= contentH then
				-- A control group was shown/hidden. Its former scroll offset may now
				-- point below the new content, so reopen the changed settings at top.
				lastFlyoutContentHeight = contentH
				flyout.CanvasPosition = Vector2.zero
			elseif not needsScroll and flyout.CanvasPosition.Y ~= 0 then
				flyout.CanvasPosition = Vector2.zero
			elseif needsScroll then
				-- CanvasPosition is expressed in rendered (post-UIScale) pixels.
				-- Clamp against Roblox's rendered sizes so a viewport resize cannot
				-- leave the user scrolled into blank space.
				local maxScroll = math.max(0, flyout.AbsoluteCanvasSize.Y - flyout.AbsoluteWindowSize.Y)
				if flyout.CanvasPosition.Y > maxScroll then
					flyout.CanvasPosition = Vector2.new(0, maxScroll)
				end
			end
			local flyoutW = flyout.AbsoluteSize.X
			flyout.Position = UDim2.fromOffset(
				math.clamp(
					tunePos.X + (tuneBtn.AbsoluteSize.X - flyoutW) / 2,
					edge,
					math.max(edge, vp.X - flyoutW - edge)
				),
				math.max(edge, barPos.Y - flyout.AbsoluteSize.Y - BAR_STATUS_GAP * scale)
			)
		end
	end

	-- CaptureHUD uses this to keep the frame's working area above the scaled
	-- controls. At scale 1 this preserves the historical 60 px reserve.
	function api.reserveHeight(): number
		return math.ceil(BAR_RESERVE * barScale.Scale)
	end

	-- Batch Export borrows the viewport frame/gestures but owns its actions in
	-- the dock. Hide this bar so two Capture buttons can never compete.
	function api.setVisible(visible: boolean)
		uiVisible = visible
		bar.Visible = visible
		if not visible then
			statusLabel.Visible = false
			setFlyoutVisible(false)
			ui.closeMenus()
		end
	end

	return api
end

return HudActionBar
