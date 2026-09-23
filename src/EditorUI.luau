--!nocheck
-- The "PixelForge Studio" dock: session filmstrip + post-capture editor.
-- Capture setup lives on the viewport HUD; this dock is where shots land,
-- get graded, and leave (Save PNG / Upload).
--
-- The returned `editor` table is the contract Capture.create depends on:
--   editor.section              (Frame; run() sets .Visible = true)
--   editor.applyEdits()         (preview re-render)
--   editor.scheduleFullResRender()
--   editor.refreshPreviewDisplay()
--   editor.swapImage(img)
--   editor.previewImage         (ImageLabel; run() writes .ImageContent)
--   editor.uploadButton         (TextButton; run() re-enables on success)
-- plus the v2 additions used by init.server.luau (selectShot, onCaptured,
-- refreshEffectControls, setResult, uploader readiness, presets panel, ...).
--
-- Ownership: state.* is the active editing surface; shots (Session.luau) own
-- their buffers/edits/thumbs. Every edit-control change writes through to the
-- selected shot's edits so switching shots never loses work.

local AssetService = game:GetService("AssetService")

local Theme = require(script.Parent.Theme)
local Session = require(script.Parent.Session)

local EditorUI = {}

local FOOTER_PAD_Y = 8
local FOOTER_H = FOOTER_PAD_Y + 16 + 6 + 26 + FOOTER_PAD_Y
local HEADER_H = 34
local PREVIEW_H = 360
local TWO_COLUMN_MIN_W = 680
local PREVIEW_COLUMN_W = 430
-- Studio cannot create a blank EditableImage at 4K, and the dock never needs
-- that many pixels to show a roughly 430 px preview. Keep an independent
-- high-quality display surface while originalBuffer retains exact export pixels.
local DISPLAY_PREVIEW_MAX = 1024

-- Builders are split out of create() so no single function approaches Luau's
-- 200-register limit; declared up front, defined below create().
local buildHeader, buildFilmstrip, buildPreview, buildIdentity, buildEffects, buildPresetActions, buildFooter

function EditorUI.create(deps)
	local widget = deps.widget
	local state = deps.state
	local session = deps.session
	local CaptureMath = deps.CaptureMath
	local pipeline = require(script.Parent.EditPipeline).create(CaptureMath)
	local Colors = deps.Colors
	local uploader = deps.uploader
	local callbacks = deps.callbacks
	local presetHooks = deps.presetHooks -- filled by init after construction

	local editor: any = {}

	local root = Instance.new("Frame")
	root.Size = UDim2.fromScale(1, 1)
	root.BorderSizePixel = 0
	Theme.mark(root, "mainBg")
	root.Parent = widget
	deps.ui.registerScaleRoot(root)
	Theme.addRoot(root)

	local ui = deps.ui.bind(widget, root)

	local ctx = {
		deps = deps,
		ui = ui,
		state = state,
		session = session,
		editor = editor,
		root = root,
		controls = {},
	}

	-- ------------------------------------------------------------------
	-- Frame skeleton: header / persistent preview workspace / footer. At normal
	-- floating widths the captured image and filmstrip stay fixed on the left
	-- while the editor inspector scrolls independently on the right. Narrow
	-- docks fall back to a stacked layout instead of crushing either surface.

	local header = Instance.new("Frame")
	header.Size = UDim2.new(1, 0, 0, HEADER_H)
	header.BorderSizePixel = 0
	Theme.mark(header, "titlebarBg")
	header.Parent = root
	ctx.header = header

	local workspace = Instance.new("Frame")
	workspace.Position = UDim2.new(0, 0, 0, HEADER_H)
	workspace.Size = UDim2.new(1, 0, 1, -HEADER_H - FOOTER_H)
	workspace.BackgroundTransparency = 1
	workspace.BorderSizePixel = 0
	workspace.Parent = root
	ctx.workspace = workspace

	local previewColumn = Instance.new("ScrollingFrame")
	previewColumn.ScrollBarThickness = 4
	previewColumn.ScrollingDirection = Enum.ScrollingDirection.Y
	previewColumn.AutomaticCanvasSize = Enum.AutomaticSize.Y
	previewColumn.CanvasSize = UDim2.new()
	previewColumn.ClipsDescendants = true
	previewColumn.BackgroundTransparency = 1
	previewColumn.BorderSizePixel = 0
	previewColumn.Parent = workspace
	ui.padding(previewColumn, 10, 8, 10, 8)
	ui.vlist(previewColumn, 8)
	ctx.previewColumn = previewColumn

	local divider = Instance.new("Frame")
	divider.BorderSizePixel = 0
	Theme.mark(divider, "border")
	divider.Parent = workspace
	ctx.workspaceDivider = divider

	local scroll = Instance.new("ScrollingFrame")
	scroll.BackgroundTransparency = 1
	scroll.BorderSizePixel = 0
	scroll.ScrollBarThickness = 6
	scroll.AutomaticCanvasSize = Enum.AutomaticSize.Y
	scroll.CanvasSize = UDim2.new()
	scroll.Parent = workspace
	ui.padding(scroll, 10, 8, 10, 8)
	ui.vlist(scroll, 8)
	ctx.scroll = scroll

	local function layoutWorkspace()
		local workspaceSize = ui.getLogicalAbsoluteSize(workspace)
		local wide = workspaceSize.X >= TWO_COLUMN_MIN_W
		if wide then
			local leftW = math.min(PREVIEW_COLUMN_W, math.floor(workspaceSize.X * 0.56))
			previewColumn.Position = UDim2.fromOffset(0, 0)
			previewColumn.Size = UDim2.new(0, leftW, 1, 0)
			divider.Visible = true
			divider.Position = UDim2.fromOffset(leftW, 0)
			divider.Size = UDim2.new(0, 1, 1, 0)
			scroll.Position = UDim2.fromOffset(leftW + 1, 0)
			scroll.Size = UDim2.new(1, -leftW - 1, 1, 0)
		else
			local previewH = math.min(420, math.max(0, workspaceSize.Y - 80), math.max(132, math.floor(workspaceSize.Y * 0.6)))
			previewColumn.Position = UDim2.fromOffset(0, 0)
			previewColumn.Size = UDim2.new(1, 0, 0, previewH)
			divider.Visible = true
			divider.Position = UDim2.fromOffset(0, previewH)
			divider.Size = UDim2.new(1, 0, 0, 1)
			scroll.Position = UDim2.fromOffset(0, previewH + 1)
			scroll.Size = UDim2.new(1, 0, 1, -previewH - 1)
		end
	end
	workspace:GetPropertyChangedSignal("AbsoluteSize"):Connect(layoutWorkspace)
	local disconnectScaleLayout = ui.onUserScaleChanged(function()
		task.defer(layoutWorkspace)
	end)
	root.Destroying:Connect(disconnectScaleLayout)
	task.defer(layoutWorkspace)

	local footer = Instance.new("Frame")
	footer.AnchorPoint = Vector2.new(0, 1)
	footer.Position = UDim2.new(0, 0, 1, 0)
	footer.Size = UDim2.new(1, 0, 0, FOOTER_H)
	footer.BorderSizePixel = 0
	Theme.mark(footer, "titlebarBg")
	footer.Parent = root
	ctx.footer = footer
	function ctx.setFooterHeight(height)
		footer.Size = UDim2.new(1, 0, 0, height)
		workspace.Size = UDim2.new(1, 0, 1, -HEADER_H - height)
	end

	-- ------------------------------------------------------------------
	-- Edit pipeline (ported from the v1 editor do-block; coalescing + settle
	-- token semantics preserved)

	local fullResToken = nil
	local pendingEditRender = false

	local function renderEdits(src: buffer, w: number, h: number, outlineScale: number): buffer
		local mask = state.subjectMask
		if mask and (w ~= state.originalWidth or h ~= state.originalHeight) then
			mask = CaptureMath.resizeMask(mask, state.originalWidth, state.originalHeight,
				0, 0, state.originalWidth, state.originalHeight, w, h)
		end
		return pipeline.render(src, w, h, state, mask, outlineScale, state.capturedHasTransparency == true)
	end

	local function applyEdits()
		local src = state.previewBuffer
		local img = state.previewEditableImage
		if not src or not img then
			return
		end
		local w, h = state.previewWidth, state.previewHeight
		local scale = if state.originalWidth > 0 then w / state.originalWidth else 1
		local final = renderEdits(src, w, h, scale)
		pcall(function()
			img:WritePixelsBuffer(Vector2.zero, Vector2.new(w, h), final)
		end)
	end
	editor.applyEdits = applyEdits

	local function renderFullResAndSwap()
		local src = state.displayBuffer
		local img = state.fullEditableImage
		if not src or not img then
			return
		end
		local w, h = state.displayWidth, state.displayHeight
		local scale = if state.originalWidth > 0 then w / state.originalWidth else 1
		local final = renderEdits(src, w, h, scale)
		pcall(function()
			img:WritePixelsBuffer(Vector2.zero, Vector2.new(w, h), final)
		end)
		if editor.swapImage then
			editor.swapImage(img)
		end
		-- Keep the filmstrip honest: the settle render is the cheap moment to
		-- refresh the selected shot's thumbnail with its graded look.
		local sel = session.selectedId()
		if sel then
			session.refreshThumb(sel, final, w, h)
		end
	end
	editor.renderFullResAndSwap = renderFullResAndSwap

	local function scheduleFullResRender()
		if not state.originalBuffer or not state.displayBuffer or not state.fullEditableImage then
			return
		end
		local token = {}
		fullResToken = token
		task.delay(0.25, function()
			if fullResToken ~= token then
				return
			end
			renderFullResAndSwap()
		end)
	end
	editor.scheduleFullResRender = scheduleFullResRender

	local function requestEditRender()
		if not state.originalBuffer then
			return
		end
		if not pendingEditRender then
			pendingEditRender = true
			task.defer(function()
				pendingEditRender = false
				applyEdits()
				if editor.swapImage and state.previewEditableImage then
					editor.swapImage(state.previewEditableImage)
				end
			end)
		end
		scheduleFullResRender()
	end
	editor.requestEditRender = requestEditRender

	editor.buildFullResBuffer = function(shot): (buffer?, number, number)
		if shot then return pipeline.render(shot.buffer, shot.width, shot.height, shot.edits, shot.subjectMask, 1, shot.hasTransparency), shot.width, shot.height end
		local src = state.originalBuffer
		if not src then
			return nil, 0, 0
		end
		local w, h = state.originalWidth, state.originalHeight
		return renderEdits(src, w, h, 1), w, h
	end

	-- Edit-control change funnel: write state → write through to the shot →
	-- coalesced re-render.
	function ctx.onEditChanged()
		if editor.refreshEffectVisibility then editor.refreshEffectVisibility() end
		local sel = session.selectedId()
		if sel then
			session.updateEdits(sel, state)
		end
		requestEditRender()
	end

	-- ------------------------------------------------------------------
	-- Shared checker Content for preview + filmstrip backgrounds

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
	ctx.checkerContent = checkerContent

	-- ------------------------------------------------------------------
	-- Builders (split for register discipline)

	buildHeader(ctx)
	buildPreview(ctx)
	buildFilmstrip(ctx)
	buildIdentity(ctx)
	buildEffects(ctx)
	buildPresetActions(ctx)
	buildFooter(ctx)

	-- Presets live entirely on the HUD action bar's menu now (apply / save /
	-- delete); the dock panel was removed. Keep the refreshers as no-ops —
	-- init calls them after every preset mutation and on mode switches.
	editor.refreshPresetLists = function() end
	editor.refreshPresetVisibility = function(_mode) end

	-- ------------------------------------------------------------------
	-- Shot selection: rebuild the active editing surface from a shot.

	function editor.selectShot(id)
		local shot = session.get(id)
		if not shot or not shot.buffer then
			return
		end
		session.select(id)

		-- Orphan any pending settle render before swapping the surface.
		fullResToken = {}

		if state.previewEditableImage then
			pcall(function()
				state.previewEditableImage:Destroy()
			end)
			state.previewEditableImage = nil
		end
		if state.fullEditableImage then
			pcall(function()
				state.fullEditableImage:Destroy()
			end)
			state.fullEditableImage = nil
		end

		state.originalBuffer = shot.buffer
		state.subjectMask = shot.subjectMask
		state.originalWidth, state.originalHeight = shot.width, shot.height
		state.capturedName = shot.name
		state.capturedHasTransparency = shot.hasTransparency
		for _, k in Session.EDIT_KEYS do
			state[k] = shot.edits[k]
		end

		local PREVIEW_MAX = 128
		local pw, ph = shot.width, shot.height
		local maxDim = math.max(pw, ph)
		if maxDim > PREVIEW_MAX then
			local s = PREVIEW_MAX / maxDim
			pw = math.max(1, math.floor(pw * s + 0.5))
			ph = math.max(1, math.floor(ph * s + 0.5))
		end
		state.previewWidth, state.previewHeight = pw, ph
		state.previewBuffer =
			CaptureMath.resizeAndCrop(shot.buffer, shot.width, shot.height, 0, 0, shot.width, shot.height, pw, ph)

		local dw, dh = shot.width, shot.height
		local displayMaxDim = math.max(dw, dh)
		if displayMaxDim > DISPLAY_PREVIEW_MAX then
			local s = DISPLAY_PREVIEW_MAX / displayMaxDim
			dw = math.max(1, math.floor(dw * s + 0.5))
			dh = math.max(1, math.floor(dh * s + 0.5))
		end
		state.displayWidth, state.displayHeight = dw, dh
		state.displayBuffer =
			CaptureMath.resizeAndCrop(shot.buffer, shot.width, shot.height, 0, 0, shot.width, shot.height, dw, dh)

		local imgOk = pcall(function()
			state.previewEditableImage = AssetService:CreateEditableImage({ Size = Vector2.new(pw, ph) })
			state.previewEditableImage:WritePixelsBuffer(Vector2.zero, Vector2.new(pw, ph), state.previewBuffer)
			state.fullEditableImage = AssetService:CreateEditableImage({ Size = Vector2.new(dw, dh) })
			state.fullEditableImage:WritePixelsBuffer(Vector2.zero, Vector2.new(dw, dh), state.displayBuffer)
		end)
		if not imgOk then
			ctx.setDockStatus("Could not rebuild the preview image.", true)
			return
		end

		editor.section.Visible = true
		editor.refreshEffectControls()
		editor.refreshEffectVisibility()
		ctx.syncNameBox()
		applyEdits()
		editor.swapImage(state.previewEditableImage)
		scheduleFullResRender()
		editor.refreshPreviewDisplay()
		editor.refreshActionStates()
		-- Published state belongs to the shot, not to the dock globally. Switching
		-- history thumbnails must therefore swap (or hide) the result controls too.
		editor.setResult(shot.uploadedId, shot.name)
	end

	-- Called by init's onCaptureReady after Session.pushFromState succeeded.
	function editor.onCaptured()
		editor.section.Visible = true
		editor.refreshEffectControls()
		editor.refreshEffectVisibility()
		ctx.syncNameBox()
		editor.refreshPreviewDisplay()
		editor.refreshActionStates()
		local shot = session.selected()
		editor.setResult(if shot then shot.uploadedId else nil, if shot then shot.name else nil)
	end

	-- Start over: clear the visible editor surface (init drains the session
	-- and resets state separately).
	function editor.resetVisuals()
		fullResToken = {}
		editor.section.Visible = false
		ctx.clearPreview()
		ctx.syncNameBox()
		editor.setResult(nil, nil)
		editor.refreshActionStates()
		editor.refreshPreviewDisplay()
	end

	editor.setDockStatus = function(text, isError)
		ctx.setDockStatus(text, isError)
	end

	editor.root = root
	return editor
end

-- ---------------------------------------------------------------------------
-- Header: title · readiness pill · ⓘ menu

function buildHeader(ctx)
	local ui = ctx.ui
	local editor = ctx.editor
	local deps = ctx.deps

	local header = ctx.header
	ui.padding(header, 10, 0, 6, 0)

	local title = ui.makeLabel("PixelForge Studio", header, { size = 14, weight = Enum.FontWeight.Bold })
	title.Size = UDim2.new(0, 140, 1, 0)

	local menuBtn = ui.makeGlyphButton("⋯", header, { size = 24, glyphSize = 16 })
	menuBtn.AnchorPoint = Vector2.new(1, 0.5)
	menuBtn.Position = UDim2.new(1, 0, 0.5, 0)
	menuBtn.MouseButton1Click:Connect(function()
		ui.openMenu(menuBtn, {
			{
				label = "About PixelForge",
				onClick = function()
					deps.callbacks.openAbout()
				end,
			},
			{
				label = "What's new",
				onClick = function()
					deps.callbacks.openChangelog()
				end,
			},
			{
				label = "Upload settings",
				onClick = function()
					deps.callbacks.openUploadSettings()
				end,
			},
			{
				label = "Start over (clear session)",
				danger = true,
				onClick = function()
					deps.callbacks.startOver()
				end,
			},
			{ label = "v" .. tostring(deps.version), disabled = true },
		}, 190)
	end)

	local pillWrap = Instance.new("Frame")
	pillWrap.BackgroundTransparency = 1
	pillWrap.AnchorPoint = Vector2.new(1, 0.5)
	pillWrap.Position = UDim2.new(1, -30, 0.5, 0)
	pillWrap.Size = UDim2.fromOffset(120, 20)
	pillWrap.Parent = header
	local pill = ui.makePill(pillWrap)
	pill.label.AnchorPoint = Vector2.new(1, 0)
	pill.label.Position = UDim2.new(1, 0, 0, 1)
	pill.label.TextXAlignment = Enum.TextXAlignment.Right
	ctx.readinessPill = pill

	-- Uploader readiness state machine (token-guarded async probe; the three
	-- states the UI must distinguish: offline / save-only / ready).
	local uploaderStatusToken = 0
	editor.uploaderState = nil

	editor.applyUploaderState = function(helper)
		editor.uploaderState = helper
		if helper and helper.running and helper.configured then
			pill.setState("success", "Uploader ready")
		elseif helper and helper.running then
			pill.setState("info", "Save-only mode")
		elseif helper and helper.compatible == false then
			pill.setState("warning", "Update uploader")
		else
			pill.setState("warning", "Uploader offline")
		end
		editor.refreshActionStates()
	end

	editor.refreshUploaderReadiness = function()
		uploaderStatusToken += 1
		local token = uploaderStatusToken
		task.spawn(function()
			local ok, status = pcall(ctx.deps.uploader.getStatus)
			if token ~= uploaderStatusToken then
				return
			end
			editor.applyUploaderState(if ok then status else nil)
		end)
	end
	pill.setState("dim", "Checking uploader…")
end

-- ---------------------------------------------------------------------------
-- Filmstrip: "This session" shots

function buildFilmstrip(ctx)
	local ui = ctx.ui
	local session = ctx.session
	local editor = ctx.editor

	local panel = ui.makePanel(ctx.previewColumn, { title = "This session", order = 2, gap = 4 })
	ctx.filmstripPanel = panel

	local hint = ui.makeLabel("not saved until you export", panel.titleRow, { size = 10, role = "dimText" })
	hint.AnchorPoint = Vector2.new(1, 0)
	hint.Position = UDim2.new(1, 0, 0, 3)
	hint.Size = UDim2.fromOffset(150, 14)
	hint.TextXAlignment = Enum.TextXAlignment.Right

	local strip = Instance.new("ScrollingFrame")
	strip.Size = UDim2.new(1, 0, 0, 84)
	strip.BackgroundTransparency = 1
	strip.BorderSizePixel = 0
	strip.ScrollBarThickness = 4
	strip.ScrollingDirection = Enum.ScrollingDirection.X
	strip.AutomaticCanvasSize = Enum.AutomaticSize.X
	strip.CanvasSize = UDim2.new()
	strip.Parent = panel.content
	ui.hlist(strip, 6)

	local empty = ui.makeLabel(
		"No captures yet.\nFrame your model in the viewport, then press Capture.\nDrag inside the frame to orbit · Shift drags pan · wheel zooms · Ctrl+wheel FOV.",
		panel.content,
		{ size = 12, role = "subText", wrap = true, autoHeight = true }
	)

	-- Removing a capture is immediate; its thumbnail and buffer are finalized.
	function ctx.removeShot(id)
		local shot = session.remove(id)
		if not shot then
			return
		end
		session.destroyShot(shot)
		-- Select whatever the store picked as fallback.
		local sel = session.selectedId()
		if sel then
			editor.selectShot(sel)
		else
			editor.resetVisuals()
		end
	end

	local function rebuild()
		for _, child in strip:GetChildren() do
			if child:IsA("GuiObject") then
				child:Destroy()
			end
		end
		local shots = session.shots()
		empty.Visible = #shots == 0
		strip.Visible = #shots > 0
		local selId = session.selectedId()
		for i, shot in shots do
			local card = Instance.new("Frame")
			card.Size = UDim2.fromOffset(72, 80)
			card.BackgroundTransparency = 1
			card.LayoutOrder = i
			card.Parent = strip

			local thumbBtn = Instance.new("ImageButton")
			thumbBtn.Size = UDim2.fromOffset(64, 64)
			thumbBtn.Position = UDim2.fromOffset(4, 0)
			thumbBtn.BorderSizePixel = 0
			thumbBtn.AutoButtonColor = true
			thumbBtn.ScaleType = Enum.ScaleType.Fit
			Theme.mark(thumbBtn, "sunkenBg")
			ui.corner(thumbBtn, 3)
			local ring = ui.stroke(thumbBtn, Theme.get().accent, 2)
			ring.Enabled = shot.id == selId
			thumbBtn.Parent = card

			if ctx.checkerContent then
				local checker = Instance.new("ImageLabel")
				checker.BackgroundTransparency = 1
				checker.Size = UDim2.fromScale(1, 1)
				checker.ScaleType = Enum.ScaleType.Tile
				checker.TileSize = UDim2.fromOffset(16, 16)
				checker.ImageContent = ctx.checkerContent
				checker.ZIndex = 0
				checker.Parent = thumbBtn
			end
			if shot.thumb then
				pcall(function()
					thumbBtn.ImageContent = Content.fromObject(shot.thumb)
				end)
			end

			local nameLabel = ui.makeLabel(shot.name, card, { size = 10, role = "subText" })
			nameLabel.Position = UDim2.fromOffset(2, 66)
			nameLabel.Size = UDim2.new(1, -4, 0, 12)
			nameLabel.TextXAlignment = Enum.TextXAlignment.Center

			if shot.uploadedId then
				local check = ui.makeIcon("check", thumbBtn, { size = 11, role = "imageSuccess", zindex = 3 })
				check.Position = UDim2.new(1, -13, 0, 2)
			end

			local closeBtn = ui.makeGlyphButton("✕", card, { size = 16, glyphSize = 9 })
			closeBtn.Position = UDim2.fromOffset(52, 2)
			closeBtn.ZIndex = 4
			closeBtn.BackgroundTransparency = 0.25
			closeBtn.BackgroundColor3 = Color3.fromRGB(20, 20, 20)
			-- The chip is hardcoded dark in both themes, so the icon must NOT
			-- follow the theme's subText (near-invisible on dark in light theme).
			do
				local icon = closeBtn:FindFirstChildWhichIsA("ImageLabel")
				if icon then
					icon:SetAttribute("PFRole", nil)
					icon.ImageColor3 = Color3.fromRGB(230, 230, 230)
				end
			end
			closeBtn.MouseButton1Click:Connect(function()
				ctx.removeShot(shot.id)
			end)

			thumbBtn.MouseButton1Click:Connect(function()
				if shot.id ~= session.selectedId() then
					editor.selectShot(shot.id)
				end
			end)
		end
	end

	session.subscribe(rebuild)
	rebuild()
end

-- ---------------------------------------------------------------------------
-- Preview card

function buildPreview(ctx)
	local ui = ctx.ui
	local state = ctx.state
	local editor = ctx.editor

	local panel = ui.makePanel(ctx.previewColumn, { title = "Live result", order = 1, gap = 4 })

	local meta = ui.makeLabel("", panel.titleRow, { size = 11, role = "dimText" })
	meta.AnchorPoint = Vector2.new(1, 0)
	meta.Position = UDim2.new(1, 0, 0, 2)
	meta.Size = UDim2.fromOffset(140, 16)
	meta.TextXAlignment = Enum.TextXAlignment.Right

	local stage = Instance.new("Frame")
	stage.Size = UDim2.new(1, 0, 0, PREVIEW_H)
	stage.BorderSizePixel = 0
	stage.BackgroundColor3 = Color3.fromRGB(20, 22, 28)
	stage.ClipsDescendants = true
	stage.Parent = panel.content
	ui.corner(stage, 3)
	-- Keep the result above the fold at short/high-scale dock sizes. The
	-- independent preview column can scroll to its filmstrip without moving
	-- the effects inspector or allowing either surface to overlap the other.
	local function fitPreviewHeight()
		local available = ui.getLogicalAbsoluteSize(ctx.previewColumn).Y
		stage.Size = UDim2.new(1, 0, 0, math.min(PREVIEW_H, math.max(48, available - 84)))
	end
	ctx.previewColumn:GetPropertyChangedSignal("AbsoluteSize"):Connect(fitPreviewHeight)
	task.defer(fitPreviewHeight)

	local checkerBg = Instance.new("ImageLabel")
	checkerBg.BackgroundTransparency = 1
	checkerBg.BorderSizePixel = 0
	checkerBg.ScaleType = Enum.ScaleType.Tile
	checkerBg.TileSize = UDim2.fromOffset(16, 16)
	if ctx.checkerContent then
		checkerBg.ImageContent = ctx.checkerContent
	end
	checkerBg.Size = UDim2.fromScale(1, 1)
	checkerBg.Parent = stage

	local previewImage = Instance.new("ImageLabel")
	previewImage.BackgroundTransparency = 1
	previewImage.ScaleType = Enum.ScaleType.Fit
	previewImage.AnchorPoint = Vector2.new(0.5, 0.5)
	previewImage.Position = UDim2.fromScale(0.5, 0.5)
	previewImage.Size = UDim2.new(1, -8, 1, -8)
	previewImage.Image = ""
	previewImage.Parent = stage
	editor.previewImage = previewImage

	editor.swapImage = function(img)
		if img then
			previewImage.ImageContent = Content.fromObject(img)
			meta.Text = string.format("%d × %d", state.originalWidth, state.originalHeight)
		end
	end

	function ctx.clearPreview()
		previewImage.Image = ""
		pcall(function()
			previewImage.ImageContent = nil
		end)
		meta.Text = ""
	end

	-- Confidence controls: backdrop + display size, exported pixels untouched.
	local row = Instance.new("Frame")
	row.BackgroundTransparency = 1
	row.Size = UDim2.new(1, 0, 0, 24)
	row.Parent = panel.content

	local bgSeg, sizeSeg
	local bgWrap = Instance.new("Frame")
	bgWrap.BackgroundTransparency = 1
	bgWrap.Size = UDim2.new(0.55, -4, 1, 0)
	bgWrap.Parent = row
	bgSeg = ui.makeSegmented(bgWrap, {
		options = { "Checker", "Dark", "Light" },
		default = "Checker",
		onChange = function()
			editor.refreshPreviewDisplay()
		end,
	})
	bgSeg.frame.Size = UDim2.fromScale(1, 1)

	local sizeWrap = Instance.new("Frame")
	sizeWrap.BackgroundTransparency = 1
	sizeWrap.Position = UDim2.new(0.55, 4, 0, 0)
	sizeWrap.Size = UDim2.new(0.45, -4, 1, 0)
	sizeWrap.Parent = row
	sizeSeg = ui.makeSegmented(sizeWrap, {
		options = { "Fit", "128", "64" },
		default = "Fit",
		onChange = function()
			editor.refreshPreviewDisplay()
		end,
	})
	sizeSeg.frame.Size = UDim2.fromScale(1, 1)

	editor.refreshPreviewDisplay = function()
		local bg = bgSeg.getValue()
		checkerBg.Visible = bg == "Checker"
		stage.BackgroundColor3 = if bg == "Light" then Color3.fromRGB(235, 235, 238) else Color3.fromRGB(20, 22, 28)
		local sizeMode = sizeSeg.getValue()
		if sizeMode == "Fit" or state.originalWidth <= 0 or state.originalHeight <= 0 then
			previewImage.Size = UDim2.new(1, -8, 1, -8)
		else
			local maxPx = if sizeMode == "128" then 128 else 64
			local scale = maxPx / math.max(state.originalWidth, state.originalHeight)
			previewImage.Size = UDim2.fromOffset(
				math.max(1, math.floor(state.originalWidth * scale + 0.5)),
				math.max(1, math.floor(state.originalHeight * scale + 0.5))
			)
		end
	end
	editor.refreshPreviewDisplay()
end

-- ---------------------------------------------------------------------------
-- Identity: output name

function buildIdentity(ctx)
	local ui = ctx.ui
	local state = ctx.state
	local session = ctx.session

	local panel = ui.makePanel(ctx.scroll, { title = "Name", order = 3, gap = 4 })
	local nameBox = ui.makeTextBox(
		"",
		panel.content,
		{ fullWidth = true, mono = false, placeholder = "Icon name (used for the PNG file and the Roblox asset)" }
	)
	nameBox.FocusLost:Connect(function()
		local text = nameBox.Text:gsub("^%s+", ""):gsub("%s+$", "")
		if text == "" then
			nameBox.Text = state.capturedName or ""
			return
		end
		state.capturedName = text
		local sel = session.selectedId()
		if sel then
			session.setName(sel, text)
		end
	end)

	function ctx.syncNameBox()
		nameBox.Text = state.capturedName or ""
	end
end

-- ---------------------------------------------------------------------------
-- Effects (editor.section)

function buildEffects(ctx)
	local ui = ctx.ui
	local state = ctx.state
	local editor = ctx.editor
	local Colors = ctx.deps.Colors

	local panel = ui.makePanel(ctx.scroll, { title = "Effects", order = 4, gap = 4 })
	editor.section = panel.frame
	panel.frame.Visible = false

	local content = panel.content
	local controls = {}
	ctx.controls.effects = controls

	local function resetEffects()
		state.adjustmentsEnabled = false
		state.hueShift = 0
		state.saturation = 0
		state.brightness = 0
		state.contrast = 0
		state.outlineEnabled = false
		state.outlineFollows = "Subject"
		state.effectSpace = "Auto"
		state.outlineThickness = 4
		state.outlineColor = Color3.fromRGB(0, 0, 0)
		state.outlineOpacity = 1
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
		editor.refreshEffectControls()
		ctx.onEditChanged()
	end
	local help = ui.makeLabel("Enable only the effects you want. The captured result stays visible beside these controls.", content, {
		size = 11, role = "subText", wrap = true, autoHeight = true,
	})
	help.LayoutOrder = 0

	-- Compact color row: label + swatch (palette popover) + hex box.
	local function colorRow(parent, label, getColor, setColor)
		local rowF = Instance.new("Frame")
		rowF.BackgroundTransparency = 1
		rowF.Size = UDim2.new(1, 0, 0, 24)
		rowF.Parent = parent
		local l = ui.makeLabel(label, rowF, { size = 12, role = "subText" })
		l.Size = UDim2.new(0.42, -4, 1, 0)
		local swatch = Instance.new("TextButton")
		swatch.Text = ""
		swatch.AutoButtonColor = true
		swatch.Position = UDim2.new(0.42, 0, 0.5, -10)
		swatch.Size = UDim2.fromOffset(20, 20)
		swatch.BorderSizePixel = 0
		ui.corner(swatch, 2)
		ui.themedStroke(swatch, "inputBorder")
		swatch.Parent = rowF
		local hex = ui.makeTextBox("", rowF, { width = 74, height = 20 })
		hex.AnchorPoint = Vector2.new(1, 0.5)
		hex.Position = UDim2.new(1, 0, 0.5, 0)
		local function paint()
			swatch.BackgroundColor3 = getColor()
			hex.Text = Colors.toHex(getColor())
		end
		paint()
		swatch.MouseButton1Click:Connect(function()
			ui.openColorPicker(swatch, getColor(), function(c)
				setColor(c)
				paint()
				ctx.onEditChanged()
			end)
		end)
		hex.FocusLost:Connect(function()
			local c = Colors.parseHex(hex.Text)
			if c then
				setColor(c)
				ctx.onEditChanged()
			end
			paint()
		end)
		return { frame = rowF, refresh = paint }
	end

	local function slider(parent, label, key, min, max, step)
		local s = ui.makeSlider(parent, {
			label = label,
			min = min,
			max = max,
			default = state[key],
			step = step,
			onChange = function(v)
				state[key] = v
				ctx.onEditChanged()
			end,
		})
		controls[key] = s
		return s
	end
	local function toggle(parent, label, key)
		local c = ui.makeCheckbox(parent, {
			label = label,
			default = state[key],
			onChange = function(v)
				state[key] = v
				editor.refreshEffectVisibility()
				ctx.onEditChanged()
			end,
		})
		controls[key] = c
		return c
	end

	-- Each effect owns an explicit switch. Its detailed controls exist only
	-- while enabled, so the inspector reads as a short list instead of a wall.
	toggle(content, "Color adjustments", "adjustmentsEnabled")
	local adjustmentsGroup = Instance.new("Frame")
	adjustmentsGroup.BackgroundTransparency = 1
	adjustmentsGroup.AutomaticSize = Enum.AutomaticSize.Y
	adjustmentsGroup.Size = UDim2.new(1, 0, 0, 0)
	adjustmentsGroup.Parent = content
	ui.vlist(adjustmentsGroup, 4)
	ctx.adjustmentsGroup = adjustmentsGroup
	slider(adjustmentsGroup, "Hue", "hueShift", -180, 180, 1)
	slider(adjustmentsGroup, "Saturation", "saturation", -1, 1, 0.01)
	slider(adjustmentsGroup, "Brightness", "brightness", -1, 1, 0.01)
	slider(adjustmentsGroup, "Contrast", "contrast", -1, 1, 0.01)

	-- Silhouette groups (hidden for opaque captures)
	local silhouette = Instance.new("Frame")
	silhouette.BackgroundTransparency = 1
	silhouette.AutomaticSize = Enum.AutomaticSize.Y
	silhouette.Size = UDim2.new(1, 0, 0, 0)
	silhouette.Parent = content
	ui.vlist(silhouette, 4)
	ctx.silhouetteGroup = silhouette

	ui.makeDivider(silhouette)
	toggle(silhouette, "Outline", "outlineEnabled")
	local outlineGroup = Instance.new("Frame")
	outlineGroup.BackgroundTransparency = 1
	outlineGroup.AutomaticSize = Enum.AutomaticSize.Y
	outlineGroup.Size = UDim2.new(1, 0, 0, 0)
	outlineGroup.Parent = silhouette
	ui.vlist(outlineGroup, 4)
	ctx.outlineGroup = outlineGroup
	controls.outlineFollows = ui.makeDropdown(outlineGroup, {
		label = "Outline follows", options = { "Subject", "Subject + glow" }, default = state.outlineFollows,
		onChange = function(v) state.outlineFollows = v; ctx.onEditChanged() end,
	})

	slider(outlineGroup, "Thickness", "outlineThickness", 1, 16, 1)
	controls.outlineColor = colorRow(outlineGroup, "Outline color", function()
		return state.outlineColor
	end, function(c)
		state.outlineColor = c
	end)
	slider(outlineGroup, "Outline opacity", "outlineOpacity", 0, 1, 0.01)

	ui.makeDivider(silhouette)
	toggle(silhouette, "Inner shadow", "innerShadowEnabled")
	local innerGroup = Instance.new("Frame")
	innerGroup.BackgroundTransparency = 1
	innerGroup.AutomaticSize = Enum.AutomaticSize.Y
	innerGroup.Size = UDim2.new(1, 0, 0, 0)
	innerGroup.Parent = silhouette
	ui.vlist(innerGroup, 4)
	ctx.innerShadowGroup = innerGroup
	slider(innerGroup, "Offset X", "innerShadowOffsetX", -24, 24, 1)
	slider(innerGroup, "Offset Y", "innerShadowOffsetY", -24, 24, 1)
	slider(innerGroup, "Softness", "innerShadowBlur", 0, 32, 1)
	controls.innerShadowColor = colorRow(innerGroup, "Color", function() return state.innerShadowColor end, function(c)
		state.innerShadowColor = c
	end)
	slider(innerGroup, "Opacity", "innerShadowOpacity", 0, 1, 0.01)

	ui.makeDivider(silhouette)
	toggle(silhouette, "Outer glow", "glowEnabled")
	local glowGroup = Instance.new("Frame")
	glowGroup.BackgroundTransparency = 1
	glowGroup.AutomaticSize = Enum.AutomaticSize.Y
	glowGroup.Size = UDim2.new(1, 0, 0, 0)
	glowGroup.Parent = silhouette
	ui.vlist(glowGroup, 4)
	ctx.glowGroup = glowGroup
	slider(glowGroup, "Glow radius", "glowRadius", 1, 32, 1)
	controls.glowColor = colorRow(glowGroup, "Glow color", function()
		return state.glowColor
	end, function(c)
		state.glowColor = c
	end)
	slider(glowGroup, "Glow opacity", "glowOpacity", 0, 1, 0.01)

	ui.makeDivider(silhouette)
	toggle(silhouette, "Drop shadow", "shadowEnabled")
	local shadowGroup = Instance.new("Frame")
	shadowGroup.BackgroundTransparency = 1
	shadowGroup.AutomaticSize = Enum.AutomaticSize.Y
	shadowGroup.Size = UDim2.new(1, 0, 0, 0)
	shadowGroup.Parent = silhouette
	ui.vlist(shadowGroup, 4)
	ctx.shadowGroup = shadowGroup
	slider(shadowGroup, "Offset X", "shadowOffsetX", -24, 24, 1)
	slider(shadowGroup, "Offset Y", "shadowOffsetY", -24, 24, 1)
	slider(shadowGroup, "Shadow blur", "shadowBlur", 0, 32, 1)
	controls.shadowColor = colorRow(shadowGroup, "Shadow color", function()
		return state.shadowColor
	end, function(c)
		state.shadowColor = c
	end)
	slider(shadowGroup, "Shadow opacity", "shadowOpacity", 0, 1, 0.01)

	local spaceGroup = Instance.new("Frame")
	spaceGroup.BackgroundTransparency = 1
	spaceGroup.AutomaticSize = Enum.AutomaticSize.Y
	spaceGroup.Size = UDim2.new(1, 0, 0, 0)
	spaceGroup.Parent = silhouette
	ui.vlist(spaceGroup, 4)
	controls.effectSpace = ui.makeDropdown(spaceGroup, {
		label = "Effect space", options = { "Auto", "Keep framing" }, default = state.effectSpace,
		onChange = function(v) state.effectSpace = v; ctx.onEditChanged() end,
	})
	ui.addTooltip(controls.effectSpace.frame, "Auto may make the subject slightly smaller to leave room for effects.")
	local spaceWarning = ui.makeLabel("Use a smaller effect radius or a larger output to fit the complete effect.", spaceGroup,
		{ size = 11, role = "subText", wrap = true, autoHeight = true })
	local effectPipeline = require(script.Parent.EditPipeline).create(ctx.deps.CaptureMath)

	ui.makeDivider(content)
	toggle(content, "Chromatic aberration", "chromaticEnabled")
	local chromaGroup = Instance.new("Frame")
	chromaGroup.BackgroundTransparency = 1
	chromaGroup.AutomaticSize = Enum.AutomaticSize.Y
	chromaGroup.Size = UDim2.new(1, 0, 0, 0)
	chromaGroup.Parent = content
	ui.vlist(chromaGroup, 4)
	ctx.chromaGroup = chromaGroup
	slider(chromaGroup, "Split (px)", "chromaticAmount", -12, 12, 0.5)

	local resetBtn = ui.makeButton("Reset effects", content, { height = 24, size = 12 })
	ui.addButtonIcon(resetBtn, "reset", { size = 12 })
	resetBtn.MouseButton1Click:Connect(function()
		resetEffects()
	end)

	editor.refreshEffectVisibility = function()
		local silhouetteOk = ctx.state.capturedHasTransparency == true
		ctx.silhouetteGroup.Visible = silhouetteOk
		ctx.adjustmentsGroup.Visible = state.adjustmentsEnabled ~= false
		ctx.outlineGroup.Visible = state.outlineEnabled == true
		ctx.innerShadowGroup.Visible = silhouetteOk and state.innerShadowEnabled == true
		ctx.glowGroup.Visible = state.glowEnabled == true
		ctx.shadowGroup.Visible = state.shadowEnabled == true
		ctx.chromaGroup.Visible = state.chromaticEnabled == true
		controls.outlineFollows.frame.Visible = state.subjectMask ~= nil and state.outlineOpacity > 0
		local margins = effectPipeline.margins(state, math.max(1, state.originalWidth), math.max(1, state.originalHeight), 1)
		spaceGroup.Visible = silhouetteOk and margins.active
		spaceWarning.Visible = state.effectSpace == "Auto" and margins.limited
	end

	editor.refreshEffectControls = function()
		for key, c in controls do
			if typeof(c) == "table" and c.setValue then
				c.setValue(state[key])
			elseif typeof(c) == "table" and c.refresh then
				c.refresh()
			end
		end
		editor.refreshEffectVisibility()
	end
end

-- ---------------------------------------------------------------------------
-- Preset save/update actions beside the post-capture editor

function buildPresetActions(ctx)
	local ui = ctx.ui
	local hooks = ctx.deps.presetHooks
	local panel = ui.makePanel(ctx.scroll, { title = "Preset", order = 5, gap = 4 })
	local hint = ui.makeLabel(
		"Save this shot's effects, capture area, and camera setup for reuse.",
		panel.content,
		{ size = 11, role = "subText", wrap = true, autoHeight = true }
	)
	hint.LayoutOrder = 1

	local saveBtn = ui.makeMenuButton("Save current setup…", panel.content, {
		fullWidth = true, height = 26, size = 12,
	})
	saveBtn.LayoutOrder = 2
	saveBtn.MouseButton1Click:Connect(function()
		local names = hooks.list()
		local entries = {
			{
				label = "Create new preset…",
				onClick = function()
					local defaultName = if ctx.state.captureSource == "Whole view"
						then string.format("View %d", #names + 1)
						else string.format("Preset %d", #names + 1)
					ui.openTextPrompt(saveBtn, "Name preset", defaultName, function(name)
						hooks.saveCurrent(name)
					end, 250, "center")
				end,
			},
		}
		if #names > 0 then
			table.insert(entries, { label = "————", disabled = true })
			for _, presetName in names do
				local name = presetName
				table.insert(entries, {
					label = "Update “" .. name .. "”",
					onClick = function() hooks.update(name) end,
				})
			end
		end
		ui.openMenu(saveBtn, entries, 260, "center")
	end)
end

-- ---------------------------------------------------------------------------
-- Footer: status · actions · result

function buildFooter(ctx)
	local ui = ctx.ui
	local editor = ctx.editor
	local deps = ctx.deps
	local footer = ctx.footer

	ui.padding(footer, 10, FOOTER_PAD_Y, 10, FOOTER_PAD_Y)

	local status = ui.makeLabel("", footer, { size = 12, role = "subText" })
	status.Position = UDim2.fromOffset(0, 0)
	status.Size = UDim2.new(1, 0, 0, 16)
	status.TextTruncate = Enum.TextTruncate.AtEnd
	ui.addTooltip(status, function() return status.Text end, "above")

	local statusToken = 0
	function ctx.setDockStatus(text, isError)
		statusToken += 1
		status.Text = text
		status.TextColor3 = if isError then Theme.get().error else Theme.get().subText
	end

	local saveBtn = ui.makeButton("Save PNG", footer, { width = 96, height = 26, size = 12 })
	saveBtn.Position = UDim2.fromOffset(0, 22)
	ui.addButtonIcon(saveBtn, "save", { size = 13, pad = 6 })
	saveBtn.MouseButton1Click:Connect(function()
		deps.callbacks.requestSave()
	end)

	local destination = ui.makeGlyphButton("▾", footer, { width = 26, height = 26 })
	destination.Position = UDim2.fromOffset(98, 22)
	ui.addTooltip(destination, "Save to")
	destination.Activated:Connect(function()
		local folders = deps.callbacks.getSaveFolders()
		local entries = { { label = "Save to", disabled = true }, { label = "Main folder" .. (if folders.selected == "" then " ✓" else ""), onClick = function() deps.callbacks.setSaveFolder("") end } }
		for _, folder in folders.recent do
			local name = folder
			table.insert(entries, { label = name .. (if folders.selected == name then " ✓" else ""), onClick = function() deps.callbacks.setSaveFolder(name) end })
		end
		table.insert(entries, { label = "New folder…", onClick = function()
			ui.openTextPrompt(destination, "New folder name", "", function(name) deps.callbacks.setSaveFolder(name, true) end, 260, "left")
		end })
		table.insert(entries, { label = "Change base location…", onClick = function() deps.callbacks.openUploadSettings() end })
		ui.openMenu(destination, entries, 280, "left")
	end)

	local uploadBtn = ui.makeButton("Upload to Roblox", footer, {
		width = 130,
		height = 26,
		size = 12,
		variant = "primary",
		weight = Enum.FontWeight.SemiBold,
	})
	uploadBtn.Position = UDim2.fromOffset(132, 22)
	ui.addButtonIcon(uploadBtn, "upload", { size = 13, pad = 6, role = "imageAccentText" })
	uploadBtn.MouseButton1Click:Connect(function()
		deps.callbacks.requestUpload()
	end)
	editor.uploadButton = uploadBtn
	editor.savePngButton = saveBtn

	local settingsLink =
		ui.makeButton("Upload settings", footer, { width = 110, height = 26, size = 11, variant = "ghost" })
	settingsLink.AnchorPoint = Vector2.new(1, 0)
	settingsLink.Position = UDim2.new(1, 0, 0, 22)
	settingsLink.MouseButton1Click:Connect(function()
		deps.callbacks.openUploadSettings()
	end)

	-- Last uploaded id sits beside Upload so a successful upload does not grow
	-- the footer or leave a detached second action row.
	local idBox = ui.makeTextBox("", footer, { width = 170, height = 26 })
	idBox.Position = UDim2.fromOffset(270, 22)
	idBox.TextEditable = false
	idBox.Visible = false
	idBox.Focused:Connect(function()
		task.defer(function()
			idBox.CursorPosition = #idBox.Text + 1
			idBox.SelectionStart = 1
		end)
	end)
	local copyBtn = ui.makeButton("Copy ID", footer, { width = 78, height = 26, size = 11 })
	copyBtn.Position = UDim2.fromOffset(448, 22)
	copyBtn.Visible = false
	ui.addButtonIcon(copyBtn, "copy", { size = 11, pad = 6 })
	copyBtn.MouseButton1Click:Connect(function()
		local ok = false
		if idBox.Text ~= "" then
			if setclipboard then
				ok = pcall(setclipboard, idBox.Text)
			end
			if not ok then
				idBox:CaptureFocus()
			end
		end
		copyBtn.Text = if ok then "Copied ✓" else "Ctrl+C"
		task.delay(1.2, function()
			copyBtn.Text = "Copy ID"
		end)
	end)

	local function layoutFooter()
		local width = ui.getLogicalAbsoluteSize(footer).X - 20
		local hasId = idBox.Visible
		local settingsY = if width >= 382 then 22 else 54
		settingsLink.Position = UDim2.new(1, 0, 0, settingsY)
		local resultY = if width >= 648 then 22 else settingsY + 32
		idBox.Position = UDim2.fromOffset(if resultY == 22 then 270 else 0, resultY)
		idBox.Size = UDim2.fromOffset(math.min(170, math.max(70, width - 86)), 26)
		copyBtn.Position = UDim2.fromOffset(if resultY == 22 then 448 else math.min(178, math.max(78, width - 78)), resultY)
		ctx.setFooterHeight(math.max(settingsY, if hasId then resultY else 22) + 26 + FOOTER_PAD_Y * 2)
	end
	footer:GetPropertyChangedSignal("AbsoluteSize"):Connect(layoutFooter)
	task.defer(layoutFooter)

	editor.setResult = function(assetId, _name)
		if assetId then
			idBox.Text = tostring(assetId)
			idBox.Visible = true
			copyBtn.Visible = true
		else
			idBox.Text = ""
			idBox.Visible = false
			copyBtn.Visible = false
		end
		layoutFooter()
	end

	-- Enablement rules: Save needs a capture + a running uploader; Upload also
	-- needs it configured.
	editor.refreshActionStates = function()
		local hasCapture = ctx.state.originalBuffer ~= nil
		local helper = editor.uploaderState
		local canSave = hasCapture and helper and helper.running
		local canUpload = canSave and helper.configured
		saveBtn.AutoButtonColor = canSave and true or false
		saveBtn.TextTransparency = if canSave then 0 else 0.5
		uploadBtn.AutoButtonColor = canUpload and true or false
		uploadBtn.TextTransparency = if canUpload then 0 else 0.5
	end
end

return EditorUI
