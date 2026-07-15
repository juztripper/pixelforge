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
local BAR_MIN_FIT_SCALE = 0.6
local BAR_RESERVE = 60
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
	-- Cluster: views (recipes + fit) — Model mode only

	local viewBtn = ui.makeMenuButton("View", bar, { width = 60, height = 24, size = 12 })
	viewBtn.LayoutOrder = nextOrder()
	viewBtn.MouseButton1Click:Connect(function()
		local entries = {
			{ label = "Fit to frame", onClick = function() deps.fitToFrame() end },
		}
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

	local flyout = Instance.new("Frame")
	flyout.BorderSizePixel = 0
	flyout.Size = UDim2.fromOffset(250, 0)
	flyout.AutomaticSize = Enum.AutomaticSize.Y
	flyout.ZIndex = 25
	flyout.Visible = false
	Theme.mark(flyout, "titlebarBg")
	ui.corner(flyout, 4)
	ui.themedStroke(flyout, "border")
	flyout.Parent = ctx.root
	local flyoutScale = Instance.new("UIScale")
	flyoutScale.Parent = flyout
	ui.padding(flyout, 10, 8, 10, 8)
	ui.vlist(flyout, 2)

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
		local title = ui.makeLabel("Fine-tune", flyout, { size = 12, weight = Enum.FontWeight.SemiBold, role = "subText" })
		title.LayoutOrder = 0
		local defs = {
			{ key = "fov", label = "FOV", min = R.fovMin, max = R.fovMax, order = 1,
				apply = function(v) rig.gestureFov(v) end },
			{ key = "orbitYaw", label = "Yaw", min = R.yawMin, max = R.yawMax, order = 2,
				apply = function(v) rig.gestureOrbit(v, state.orbitPitch) end },
			{ key = "orbitPitch", label = "Pitch", min = R.pitchMin, max = R.pitchMax, order = 3,
				apply = function(v) rig.gestureOrbit(state.orbitYaw, v) end },
			{ key = "orbitRoll", label = "Roll", min = R.rollMin, max = R.rollMax, order = 4,
				apply = function(v)
					state.orbitRoll = v
					rig.applyOrbit()
				end },
			{ key = "orbitDistance", label = "Distance", min = R.distMin, max = R.distMax, order = 5,
				apply = function(v) rig.gestureDistance(v) end },
			{ key = "panX", label = "Pan X", min = R.panMin, max = R.panMax, order = 6,
				apply = function(v) rig.gesturePan(v, state.panY) end },
			{ key = "panY", label = "Pan Y", min = R.panMin, max = R.panMax, order = 7,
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
		pivotRow.frame.LayoutOrder = 8
		controls.pivot = pivotRow

		local poseTime = ui.makeSlider(flyout, {
			label = "Pose frame",
			min = 0,
			max = 100,
			default = 0,
			step = 1,
			onChange = function(v)
				if pose and pose.isActive() then pose.setTime(v / 100) end
			end,
		})
		poseTime.frame.LayoutOrder = 9
		controls.poseTime = poseTime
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
		controls.pivot.setValue(
			if state.centerMode == "PrimaryPart" then "PrimaryPart"
			elseif state.centerMode == "Custom" then "Picked part"
			else "Model bounds"
		)
		controls.poseTime.frame.Visible = pose ~= nil and pose.isActive()
		if pose and pose.isActive() then controls.poseTime.setValue(pose.time() * 100) end
	end

	-- Mode-dependent visibility + full resync.
	function api.refreshAll()
		local scene = ctx.isScene()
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
		local desiredScale = math.clamp(
			math.sqrt(math.max(vp.Y, 1) / BAR_REFERENCE_HEIGHT),
			BAR_MIN_SCALE,
			BAR_MAX_SCALE
		)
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
			local flyoutW = flyout.AbsoluteSize.X
			local edge = 4 * scale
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
