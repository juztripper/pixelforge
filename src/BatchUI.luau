--!nocheck
-- BatchUI: the Batch Export dock content, extracted from init.server.luau so
-- its locals stay off the entry point's register budget. The caller owns the
-- toolbar button + widget lifecycle (userReady/priming/playtest/mutual-
-- exclusion guards); this module owns everything inside the dock:
-- setup -> capture loop -> review -> publish -> done report.
--
-- Store-scanner constraints honored here: the only HTTP host is localhost
-- (the PixelForge Uploader), and the ID table is a read-only TextBox for the
-- user to copy — we never create or open a script.
--
-- BatchUI.create(deps) -> {
--   build,        -- (re)build the setup stage (safe to call repeatedly;
--                 --  keeps the progress surface alive while a batch runs)
--   isRunning,    -- capture loop or publishing in flight
--   cancel,       -- request cancel of a running batch
--   flashNotice,  -- amber pulse over the title bar (mutual-exclusion feedback)
--   onClose,      -- widget closed / plugin unloading: cancel + cleanup
-- }

local AssetService = game:GetService("AssetService")
local HttpService = game:GetService("HttpService")
local RunService = game:GetService("RunService")
local Selection = game:GetService("Selection")
local Workspace = game:GetService("Workspace")

local Theme = require(script.Parent.Theme)

local BatchUI = {}

-- Staging altitude: far above any plausible scene so nothing photobombs.
local STAGE_Y = Vector3.new(0, 2048, 0)

local OUTPUT_OPTS = { "Save locally", "Upload to Roblox", "Both" }
local NAMING_OPTS = { "Model name", "Parent name", "Custom" }
-- Sentinel entry in the destination-folder dropdown: create a fresh Library
-- folder named after the export (the pre-folder-picker behavior).
local NEW_FOLDER_OPT = "New folder (export name)"

-- Printable ASCII minus path/format chars (the Uploader header rejects them).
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

-- Explorer roots -> flat capture queue. Models/Parts directly; containers
-- contribute top-level Models + loose Parts; then a normalization pass drops
-- anything already represented by a queued ancestor Model.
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
				elseif d:IsA("BasePart") and not seen[d] then
					-- Include loose parts, but not parts already represented by an
					-- ancestor Model in this queue.
					local anc, insideModel = d.Parent, false
					while anc and anc ~= inst do
						if anc:IsA("Model") then insideModel = true; break end
						anc = anc.Parent
					end
					if not insideModel then seen[d] = true; table.insert(out, d) end
				end
			end
		end
	end
	local queuedModels = {}
	for _, target in out do
		if target:IsA("Model") then queuedModels[target] = true end
	end
	local normalized = {}
	for _, target in out do
		local ancestor = target.Parent
		local represented = false
		while ancestor do
			if queuedModels[ancestor] then represented = true; break end
			ancestor = ancestor.Parent
		end
		if not represented then table.insert(normalized, target) end
	end
	return normalized
end

-- Reparent into Workspace + pivot to the stage, preserving rotation.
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

-- Fire-and-forget progress brackets so the Uploader dashboard shows a bar.
-- localhost only — the plugin never talks to any other host.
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

-- 16px checker tile shown under transparent thumbnails. pcall degrade: a
-- failed EditableImage just means no checker, never a broken review grid.
local function makeChecker()
	local img = nil
	pcall(function()
		local dark = Theme.get().isDark
		local ca = if dark then 45 else 214
		local cb = if dark then 35 else 190
		local ci = AssetService:CreateEditableImage({ Size = Vector2.new(16, 16) })
		local px = buffer.create(16 * 16 * 4)
		for y = 0, 15 do
			for x = 0, 15 do
				local c = if (math.floor(x / 8) + math.floor(y / 8)) % 2 == 0 then ca else cb
				local off = (y * 16 + x) * 4
				buffer.writeu8(px, off, c)
				buffer.writeu8(px, off + 1, c)
				buffer.writeu8(px, off + 2, c)
				buffer.writeu8(px, off + 3, 255)
			end
		end
		ci:WritePixelsBuffer(Vector2.zero, Vector2.new(16, 16), px)
		img = ci
	end)
	return img
end

function BatchUI.create(deps)
	local widget = deps.widget
	local state = deps.state
	local rig = deps.rig
	local captureTarget = deps.captureTarget
	local CaptureMath = deps.CaptureMath
	local Presets = deps.Presets
	local getPresets = deps.getPresets
	local uploader = deps.uploader
	local library = deps.library
	local dialogs = deps.dialogs

	-- Session: shared ctx across the stage builders. Survives rebuilds while
	-- the widget stays open so reopening keeps the queue + choices.
	local s = {
		sources = {},
		presetName = "Current setup",
		exportName = "",
		outputMode = "Both",
		namingMode = "Model name",
		customFormat = "{name}",
		-- nil = create a new Library folder named after the export; a string
		-- names an EXISTING Library folder to publish into (also used as the
		-- /save subfolder on disk).
		destFolderName = nil,
		autoFit = true,
		running = false,
		cancel = false,
		-- Uploader detection must never block construction of this dock.
		-- Offline localhost requests can take seconds to fail, so setup renders
		-- first and an async check updates this cached state + banner afterward.
		helperState = nil,
		helperUiToken = 0,
	}

	-- Chrome refs, filled by ensureChrome on the first build().
	local chromeBuilt = false
	local ui = nil
	local cnt = nil
	local setStatus = nil
	local clearCnt = nil
	local flashBanner = nil

	-- Snap the camera to the preset's orbit around a model (no tween: nothing
	-- watches this camera mid-batch).
	local function frameTarget(model, v)
		local cam = Workspace.CurrentCamera
		if not cam then return end
		local cf = rig.orbitTargetCFrame(model, v)
		cam.CameraType = Enum.CameraType.Scriptable
		cam.CFrame = cf
		cam.FieldOfView = v.fov
	end

	local function findPreset(n)
		if not n then return nil end
		if n == "Current setup" then return Presets.fromState("Current setup", state) end
		for _, p in getPresets() do if p.name == n then return p end end
		return nil
	end

	local function resolveName(model, index)
		if s.namingMode == "Parent name" then
			return sanitizeName(if model.Parent then model.Parent.Name else model.Name)
		elseif s.namingMode == "Custom" then
			local t = s.customFormat
			t = string.gsub(t, "{name}", model.Name)
			t = string.gsub(t, "{parent}", if model.Parent then model.Parent.Name else "")
			t = string.gsub(t, "{index}", tostring(index))
			t = string.gsub(t, "{date}", os.date("%Y-%m-%d"))
			return sanitizeName(t)
		end
		return sanitizeName(model.Name)
	end

	-- Preset-values twin of the editor's renderEdits: HSV -> chromatic ->
	-- silhouette effects (gated on real transparency) -> alpha bleed, in the
	-- exact same order so batch output matches a manual capture.
	local function applyGrade(src, w, h, v)
		local c3f = Presets.color3FromRGB
		local has = v.adjustmentsEnabled ~= false
			and (v.hueShift ~= 0 or v.saturation ~= 0 or v.brightness ~= 0 or v.contrast ~= 0)
		local wrk = if has then CaptureMath.applyHSV(src, w, h, v.hueShift, v.saturation, v.brightness, v.contrast) else nil
		if not wrk then wrk = buffer.create(w * h * 4); buffer.copy(wrk, 0, src, 0, w * h * 4) end
		local needsBleed = false
		if v.chromaticEnabled and math.abs(v.chromaticAmount or 0) > 0 then
			wrk = CaptureMath.applyChromaticAberration(wrk, w, h, v.chromaticAmount)
			needsBleed = true
		end
		local canUseSilhouette = CaptureMath.hasTransparency(src, w, h)
		local r = math.floor((v.outlineThickness or 0) + 0.5)
		if (v.outlineThickness or 0) > 0 and r < 1 then r = 1 end
		if canUseSilhouette and v.innerShadowEnabled and (v.innerShadowOpacity or 0) > 0 then
			wrk = CaptureMath.applyInnerShadow(
				wrk, w, h,
				v.innerShadowOffsetX or 3, v.innerShadowOffsetY or 3,
				v.innerShadowBlur or 6, c3f(v.innerShadowColor), v.innerShadowOpacity
			)
		end
		if canUseSilhouette and v.outlineEnabled and r > 0 and (v.outlineOpacity or 0) > 0 then
			wrk = CaptureMath.applyOutline(wrk, w, h, r, c3f(v.outlineColor), v.outlineOpacity)
			needsBleed = true
		end
		if canUseSilhouette and v.glowEnabled and (v.glowRadius or 0) > 0 and (v.glowOpacity or 0) > 0 then
			wrk = CaptureMath.applyOuterGlow(
				wrk, w, h, v.glowRadius, c3f(v.glowColor), v.glowOpacity
			)
			needsBleed = true
		end
		if canUseSilhouette and v.shadowEnabled and (v.shadowOpacity or 0) > 0 then
			wrk = CaptureMath.applyDropShadow(
				wrk, w, h,
				v.shadowOffsetX, v.shadowOffsetY, v.shadowBlur,
				c3f(v.shadowColor), v.shadowOpacity
			)
			needsBleed = true
		end
		return if needsBleed then CaptureMath.bleedAlpha(wrk, w, h) else wrk
	end

	-- Stage builders share the session table; declared up front so each can
	-- dispatch to the others. Split into separate functions (not one giant
	-- body) to stay clear of Luau's per-function register limit.
	local buildSetup, runBatch, buildReview, buildDone

	-- ------------------------------------------------------------------
	-- Dock chrome: title bar + flash banner + scroll + status bar. Built once;
	-- the stages only ever rebuild the scroll content.
	local function ensureChrome()
		if chromeBuilt then return end
		chromeBuilt = true

		local TITLE_H, STATUS_H = 30, 34

		local root = Instance.new("Frame")
		root.Name = "BatchRoot"
		root.BorderSizePixel = 0
		root.Size = UDim2.fromScale(1, 1)
		Theme.mark(root, "mainBg")
		root.Parent = widget
		Theme.addRoot(root)

		ui = deps.UIModule.bind(widget, root)

		local titleBar = Instance.new("Frame")
		titleBar.BorderSizePixel = 0
		titleBar.Size = UDim2.new(1, 0, 0, TITLE_H)
		Theme.mark(titleBar, "titlebarBg")
		titleBar.Parent = root
		local titleLbl = ui.makeLabel("Batch Export", titleBar, { size = 13, weight = Enum.FontWeight.SemiBold })
		titleLbl.Position = UDim2.new(0, 12, 0, 0)
		titleLbl.Size = UDim2.new(1, -24, 1, 0)

		-- Amber pulse over the title: mutual-exclusion feedback from init when
		-- the main dock is blocked by this one. Deliberately loud in both themes.
		local banner = Instance.new("TextLabel")
		banner.BackgroundColor3 = Color3.fromRGB(214, 150, 45)
		banner.BorderSizePixel = 0
		banner.TextColor3 = Color3.fromRGB(25, 22, 12)
		ui.applyFont(banner, Enum.FontWeight.Bold)
		banner.TextSize = 12
		banner.TextWrapped = true
		banner.Text = ""
		banner.Size = UDim2.new(1, 0, 0, TITLE_H)
		banner.ZIndex = 50
		banner.Visible = false
		banner.Parent = root
		local bnToken = 0
		flashBanner = function(text)
			banner.Text = text
			banner.Visible = true
			bnToken += 1
			local m = bnToken
			task.delay(4, function()
				if m == bnToken then banner.Visible = false end
			end)
		end

		cnt = Instance.new("ScrollingFrame")
		cnt.BackgroundTransparency = 1
		cnt.BorderSizePixel = 0
		cnt.Position = UDim2.new(0, 0, 0, TITLE_H)
		cnt.Size = UDim2.new(1, 0, 1, -TITLE_H - STATUS_H)
		cnt.CanvasSize = UDim2.new()
		cnt.AutomaticCanvasSize = Enum.AutomaticSize.Y
		cnt.ScrollBarThickness = 6
		ui.onTheme(cnt, function() cnt.ScrollBarImageColor3 = Theme.get().border end)
		cnt.Parent = root
		ui.padding(cnt, 8)
		ui.vlist(cnt, 8)

		local sb = Instance.new("Frame")
		sb.AnchorPoint = Vector2.new(0, 1)
		sb.Position = UDim2.new(0, 0, 1, 0)
		sb.Size = UDim2.new(1, 0, 0, STATUS_H)
		sb.BorderSizePixel = 0
		Theme.mark(sb, "titlebarBg")
		sb.Parent = root
		local sl = ui.makeLabel("Ready.", sb, { size = 12, role = "subText" })
		sl.Position = UDim2.new(0, 12, 0, 0)
		sl.Size = UDim2.new(1, -24, 1, 0)
		local statusErr = false
		local function paintStatus()
			local tk = Theme.get()
			sl.TextColor3 = if statusErr then tk.error else tk.subText
		end
		ui.onTheme(sl, paintStatus)
		setStatus = function(t, e)
			statusErr = e == true
			sl.Text = t
			paintStatus()
		end

		clearCnt = function()
			pcall(ui.closeMenus)
			for _, c in cnt:GetChildren() do
				if c:IsA("GuiObject") then c:Destroy() end
			end
		end
	end

	-- ------------------------------------------------------------------
	-- Stage: setup. Uploader banner -> target queue -> export options -> go.
	buildSetup = function()
		clearCnt()
		s.cancel = false

		-- Uploader readiness: renders immediately, resolves asynchronously.
		-- Token pattern kills stale responses after a re-check or rebuild.
		local helperPanel = ui.makePanel(cnt, { title = "Uploader", order = 0 })
		local pill = ui.makePill(helperPanel.titleRow)
		pill.label.AnchorPoint = Vector2.new(1, 0.5)
		pill.label.Position = UDim2.new(1, 0, 0.5, 0)
		local helperLabel = ui.makeLabel("Checking the Uploader in the background…", helperPanel.content, {
			wrap = true, autoHeight = true, role = "subText",
		})
		local helperSetup = ui.makeButton("How to start it", helperPanel.content, {})
		helperSetup.Visible = false
		helperSetup.MouseButton1Click:Connect(function() dialogs.showHelperApp() end)
		local helperRetry = ui.makeButton("I started it, re-check", helperPanel.content, {})
		helperRetry.Visible = false
		local function showHelper(helper)
			s.helperState = helper
			if helper.running and helper.configured then
				pill.setState("success", "Ready")
				helperPanel.frame.Visible = false
			elseif helper.running then
				helperPanel.frame.Visible = true
				pill.setState("info", "Save-only")
				helperLabel.Text = "The Uploader is running in Save-only mode. Local PNG batches are ready; set up uploading before choosing Upload or Both."
				helperSetup.Visible = true
				helperRetry.Visible = true
			else
				helperPanel.frame.Visible = true
				pill.setState("warning", "Offline")
				helperLabel.Text = "Batch Export needs the PixelForge Uploader running. The rest of setup is ready while you start it."
				helperSetup.Visible = true
				helperRetry.Visible = true
			end
		end
		local function checkHelper()
			s.helperUiToken += 1
			local token = s.helperUiToken
			helperPanel.frame.Visible = true
			pill.setState("dim", "Checking…")
			helperLabel.Text = "Checking the Uploader in the background…"
			helperSetup.Visible = false
			helperRetry.Visible = false
			task.spawn(function()
				local helper = uploader.getStatus()
				task.defer(function()
					if token ~= s.helperUiToken or not helperPanel.frame.Parent then return end
					showHelper(helper)
				end)
			end)
		end
		helperRetry.MouseButton1Click:Connect(checkHelper)
		if s.helperState then showHelper(s.helperState) else checkHelper() end

		local refreshNaming = nil
		local refreshPlan = nil
		local goButton = nil

		-- Seed the queue from the live Explorer selection on a fresh setup.
		if #s.sources == 0 then s.sources = gatherTargets(Selection:Get()) end
		if s.exportName == "" and #s.sources > 0 then
			local first = s.sources[1]
			local base = if first.Parent and first.Parent ~= Workspace then first.Parent.Name else "PixelForge"
			s.exportName = base .. " Icons"
		end

		-- Targets: removable queue rows (first 10 + remainder count).
		local srcPanel = ui.makePanel(cnt, { title = "Targets", order = 1 })
		local srcLbl = ui.makeLabel("Select a folder or models in Explorer, then click below.", srcPanel.content, {
			wrap = true, autoHeight = true, role = "subText",
		})
		srcLbl.LayoutOrder = 1
		local btnRow = Instance.new("Frame")
		btnRow.BackgroundTransparency = 1
		btnRow.Size = UDim2.new(1, 0, 0, 26)
		btnRow.LayoutOrder = 2
		btnRow.Parent = srcPanel.content
		local useSel = ui.makeButton("Use Explorer selection", btnRow, { height = 26 })
		useSel.Size = UDim2.new(1, -88, 1, 0)
		local clearBtn = ui.makeButton("Clear all", btnRow, { width = 80, height = 26, size = 12 })
		clearBtn.AnchorPoint = Vector2.new(1, 0)
		clearBtn.Position = UDim2.new(1, 0, 0, 0)
		local sourceList = Instance.new("Frame")
		sourceList.BackgroundTransparency = 1
		sourceList.AutomaticSize = Enum.AutomaticSize.Y
		sourceList.Size = UDim2.new(1, 0, 0, 0)
		sourceList.LayoutOrder = 3
		sourceList.Parent = srcPanel.content
		ui.vlist(sourceList, 2)
		local refreshSrc
		local function rebuildSourceList()
			for _, child in sourceList:GetChildren() do
				if child:IsA("GuiObject") then child:Destroy() end
			end
			local visibleCount = math.min(#s.sources, 10)
			for i = 1, visibleCount do
				local index = i
				local target = s.sources[i]
				local row = Instance.new("Frame")
				row.BorderSizePixel = 0
				row.Size = UDim2.new(1, 0, 0, 24)
				row.LayoutOrder = i
				Theme.mark(row, "inputBg")
				ui.corner(row, 2)
				ui.themedStroke(row, "inputBorder")
				row.Parent = sourceList
				local name = ui.makeLabel(target.Name, row, { size = 12 })
				name.Position = UDim2.new(0, 7, 0, 1)
				name.Size = UDim2.new(1, -110, 0, 22)
				local kind = ui.makeLabel(if target:IsA("Model") then "Model" else target.ClassName, row, {
					size = 11, role = "dimText",
				})
				kind.TextXAlignment = Enum.TextXAlignment.Right
				kind.Position = UDim2.new(1, -98, 0, 1)
				kind.Size = UDim2.new(0, 70, 0, 22)
				local remove = ui.makeGlyphButton("✕", row, { size = 22, glyphSize = 12 })
				remove.Position = UDim2.new(1, -23, 0, 1)
				remove.MouseButton1Click:Connect(function()
					table.remove(s.sources, index)
					refreshSrc()
				end)
			end
			if #s.sources > visibleCount then
				local more = ui.makeLabel(string.format("+ %d more", #s.sources - visibleCount), sourceList, {
					size = 11, role = "dimText",
				})
				more.LayoutOrder = visibleCount + 1
			end
		end
		refreshSrc = function()
			if #s.sources == 0 then
				srcLbl.Text = "Select a folder or models in Explorer, then click below."
				Theme.mark(srcLbl, "subText")
			else
				srcLbl.Text = string.format("%d target%s ready", #s.sources, if #s.sources == 1 then "" else "s")
				Theme.mark(srcLbl, "text")
			end
			rebuildSourceList()
			if goButton then
				goButton.Text = string.format("Capture %d icon%s", #s.sources, if #s.sources == 1 then "" else "s")
			end
			if refreshNaming then refreshNaming() end
			if refreshPlan then refreshPlan() end
		end
		useSel.MouseButton1Click:Connect(function()
			s.sources = gatherTargets(Selection:Get())
			refreshSrc()
		end)
		clearBtn.MouseButton1Click:Connect(function()
			s.sources = {}
			refreshSrc()
		end)
		refreshSrc()

		-- Plain-language plan. This deliberately avoids a misleading
		-- ViewportFrame preview: PixelForge captures the real Studio viewport,
		-- then pauses at Review before saving or uploading anything.
		local planPanel = ui.makePanel(cnt, { title = "What will happen", order = 2 })
		local planLabel = ui.makeLabel("", planPanel.content, {
			size = 12, role = "subText", wrap = true, autoHeight = true,
		})
		refreshPlan = function()
			local presetText = s.presetName or "Current setup"
			planLabel.Text = string.format(
				"1. Capture %d target%s using %s.\n2. Show every finished icon in Review.\n3. You choose Keep or Skip. Nothing is saved or uploaded before approval.",
				#s.sources, if #s.sources == 1 then "" else "s", presetText
			)
		end
		refreshPlan()

		-- Export: name, naming mode + live preview, preset, auto-fit.
		local expPanel = ui.makePanel(cnt, { title = "Capture setup", order = 3 })
		local nmLbl = ui.makeLabel("Export name", expPanel.content, { size = 12, role = "subText", height = 14 })
		nmLbl.LayoutOrder = 1
		local nmBox = ui.makeTextBox(s.exportName, expPanel.content, {
			fullWidth = true, height = 26, mono = false, placeholder = "e.g. World 1 Pets",
		})
		nmBox.LayoutOrder = 2
		nmBox.FocusLost:Connect(function()
			s.exportName = nmBox.Text:gsub("^%s+", ""):gsub("%s+$", "")
		end)

		local namingDrop = ui.makeDropdown(expPanel.content, {
			label = "Icon naming",
			options = NAMING_OPTS,
			default = s.namingMode,
			onChange = function(v)
				s.namingMode = v
				if refreshNaming then refreshNaming() end
			end,
		})
		namingDrop.frame.LayoutOrder = 3

		-- Custom-format rows live in one tight sub-group (own 2px list) so
		-- opening Custom doesn't blow the section apart with panel-gap spacing.
		local customGroup = Instance.new("Frame")
		customGroup.BackgroundTransparency = 1
		customGroup.AutomaticSize = Enum.AutomaticSize.Y
		customGroup.Size = UDim2.new(1, 0, 0, 0)
		customGroup.LayoutOrder = 4
		customGroup.Parent = expPanel.content
		ui.vlist(customGroup, 2)
		local cfLabel = ui.makeLabel("Format: {name} {parent} {index} {date}", customGroup, {
			size = 11, role = "dimText", height = 14,
		})
		cfLabel.LayoutOrder = 1
		local cfBox = ui.makeTextBox(s.customFormat, customGroup, {
			fullWidth = true, height = 24, placeholder = "{name}",
		})
		cfBox.LayoutOrder = 2
		cfBox:GetPropertyChangedSignal("Text"):Connect(function()
			s.customFormat = cfBox.Text
			if refreshNaming then refreshNaming() end
		end)
		cfBox.FocusLost:Connect(function()
			local t = cfBox.Text:gsub("^%s+", ""):gsub("%s+$", "")
			if t == "" then t = "{name}" end
			s.customFormat = t
			cfBox.Text = t
		end)

		local previewLbl = ui.makeLabel("", expPanel.content, { size = 11, role = "successText", height = 16 })
		previewLbl.LayoutOrder = 6

		refreshNaming = function()
			local isCustom = s.namingMode == "Custom"
			customGroup.Visible = isCustom
			local sample = if #s.sources > 0 then s.sources[1] else nil
			if sample then
				previewLbl.Text = "Preview: " .. resolveName(sample, 1)
				previewLbl.Visible = true
			else
				previewLbl.Text = ""
				previewLbl.Visible = false
			end
		end
		refreshNaming()

		-- Preset: the "Current setup" pseudo-preset + the LIVE saved list.
		if not s.presetName or not findPreset(s.presetName) then s.presetName = "Current setup" end
		local recipeDrop = ui.makeDropdown(expPanel.content, {
			label = "Preset",
			options = function()
				local names = { "Current setup" }
				for _, p in getPresets() do table.insert(names, p.name) end
				return names
			end,
			default = s.presetName,
			onChange = function(v) s.presetName = v; refreshPlan() end,
		})
		recipeDrop.frame.LayoutOrder = 8
		ui.addTooltip(recipeDrop.button,
			"Current setup uses the framing, background, size, and effects from the main window.")

		local fitChk = ui.makeCheckbox(expPanel.content, {
			label = "Auto-fit every model",
			default = s.autoFit,
			onChange = function(v) s.autoFit = v end,
		})
		fitChk.frame.LayoutOrder = 9
		ui.addTooltip(fitChk.frame,
			"Keeps the preset's angle, FOV, and size, but refits distance and pan per model so every icon fills the frame.")

		-- Output: destination mode + Library/save folder. (The id table is no
		-- longer optional — it always shows after an upload.)
		local outPanel = ui.makePanel(cnt, { title = "After review", order = 4 })
		local outDrop = ui.makeDropdown(outPanel.content, {
			label = "Save / upload",
			options = OUTPUT_OPTS,
			default = s.outputMode,
			onChange = function(v) s.outputMode = v end,
		})
		outDrop.frame.LayoutOrder = 1
		local destDrop = ui.makeDropdown(outPanel.content, {
			label = "Folder",
			options = function()
				local names = { NEW_FOLDER_OPT }
				for _, f in library.getFolders() do
					table.insert(names, f.name)
				end
				return names
			end,
			default = s.destFolderName or NEW_FOLDER_OPT,
			onChange = function(v)
				s.destFolderName = if v == NEW_FOLDER_OPT then nil else v
			end,
		})
		destDrop.frame.LayoutOrder = 2
		ui.addTooltip(destDrop.button,
			"Where the icons land: a new Library folder named after the export, or an existing Library folder. The same folder name is used for the on-disk save subfolder.")

		goButton = ui.makeButton("", cnt, { variant = "primary", height = 40, size = 16 })
		goButton.LayoutOrder = 5
		goButton.Text = string.format("Capture %d icon%s", #s.sources, if #s.sources == 1 then "" else "s")
		goButton.MouseButton1Click:Connect(function()
			if s.running then return end
			-- Commit in-flight textbox edits (FocusLost may not have fired).
			s.exportName = nmBox.Text:gsub("^%s+", ""):gsub("%s+$", "")
			local t = cfBox.Text:gsub("^%s+", ""):gsub("%s+$", "")
			if t == "" then t = "{name}" end
			s.customFormat = t
			refreshNaming()
			runBatch()
		end)

		setStatus("Review the target queue, choose a preset and output, then capture.")
	end

	-- ------------------------------------------------------------------
	-- Stage: capture loop. Per model: stage -> optional auto-fit -> frame ->
	-- captureTarget -> restore -> grade; then camera restore and review.
	runBatch = function()
		-- Batch capture is editor-only (CaptureScreenshot temp textures cannot
		-- be read at runtime); init owns the dock lifecycle, we just refuse.
		if RunService:IsRunning() then
			setStatus("Batch capture runs in the editor, not during a playtest.", true)
			return
		end
		local preset = findPreset(s.presetName)
		if not preset then setStatus("Choose a preset.", true); return end
		if #s.sources == 0 then setStatus("Pick models first.", true); return end
		if s.exportName == "" then setStatus("Name the export.", true); return end
		local doSave = s.outputMode == "Save locally" or s.outputMode == "Both"
		local doUpload = s.outputMode == "Upload to Roblox" or s.outputMode == "Both"
		-- Re-probe the Uploader NOW rather than trusting the setup-time
		-- snapshot: it can be minutes old, and starting a long batch against a
		-- helper that has since died would fail every item instead of being
		-- blocked up front. getStatus yields this thread; the status line
		-- renders while it runs. Mark the batch busy before that yield so
		-- closing the dock cannot let Main open while preparation resumes.
		s.running = true
		s.cancel = false
		setStatus("Checking the PixelForge Uploader…")
		local helper = uploader.getStatus()
		s.helperState = helper
		if s.cancel then
			s.running = false
			return
		end
		if not helper.running then
			s.running = false
			setStatus("Start the PixelForge Uploader first.", true)
			return
		end
		if doUpload and not helper.configured then
			s.running = false
			setStatus("The Uploader is in Save-only mode. Set up Roblox uploading or choose Save locally.", true)
			return
		end

		clearCnt()
		local panel = ui.makePanel(cnt, { title = "Capturing", order = 1 })
		local big = ui.makeLabel("Starting…", panel.content, {})
		local eta = ui.makeLabel("", panel.content, { size = 12, role = "dimText" })
		local cancelBtn = ui.makeButton("Cancel", panel.content, { variant = "danger" })
		cancelBtn.MouseButton1Click:Connect(function() s.cancel = true end)

		local v = preset.values
		local c3f = Presets.color3FromRGB
		local opts = {
			iconWidth = v.iconWidth, iconHeight = v.iconHeight,
			backgroundMode = v.backgroundMode,
			keyA = c3f(v.keyA), keyB = c3f(v.keyB), solidBg = c3f(v.solidBg),
			frameValues = v,
			cropRect = if v.cropRect then { cx = v.cropRect[1], cy = v.cropRect[2], w = v.cropRect[3], h = v.cropRect[4] } else nil,
		}
		local cam = Workspace.CurrentCamera
		local camSaved = cam and {
			cf = cam.CFrame, fov = cam.FieldOfView, type = cam.CameraType,
			focus = cam.Focus, subject = cam.CameraSubject,
		} or nil

		task.spawn(function()
			local items = {}
			local total = #s.sources
			local t0 = os.clock()
			local curTk = nil
			-- pcall so a mid-loop error still reaches the restore path below.
			pcall(function()
				for i, model in s.sources do
					if s.cancel then break end
					if not model.Parent then continue end
					big.Text = string.format("Capturing %d / %d:  %s", i, total, model.Name)
					if i > 1 then
						local rem = (os.clock() - t0) / (i - 1) * (total - i + 1)
						eta.Text = string.format("About %ds left", math.ceil(rem))
					end
					curTk = stageModel(model)
					task.wait(0.15)
					local vModel = v
					if s.autoFit then
						-- Keep the preset's angle/fov/size, but refit distance + pan
						-- to this model's own bounds so every icon fills the frame.
						local fcam = Workspace.CurrentCamera
						local fvp = fcam and fcam.ViewportSize
						local fvpAR = (fvp and fvp.X > 0 and fvp.Y > 0) and (fvp.X / fvp.Y) or nil
						vModel = table.clone(v)
						vModel.orbitDistance, vModel.panX, vModel.panY = rig.computeFitOrbit(model, v, fvpAR)
					end
					frameTarget(model, vModel)
					task.wait(0.05)
					local buf, capErr = captureTarget(model, opts)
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

			s.running = false
			local hasAny = false
			for _, it in items do if it.ok then hasAny = true; break end end
			if not hasAny then
				buildSetup()
				setStatus("Nothing captured.", true)
				return
			end
			buildReview(items, v, doSave, doUpload)
		end)
	end

	-- ------------------------------------------------------------------
	-- Stage: review. Keep/skip grid of thumbnails; export or back.
	buildReview = function(items, v, doSave, doUpload)
		clearCnt()
		local THUMB = 96

		local function countKept()
			local n = 0
			for _, it in items do if it.keep and it.ok then n += 1 end end
			return n
		end

		local reviewPanel = ui.makePanel(cnt, { title = "Review", order = 2 })
		local intro = ui.makeLabel("", reviewPanel.content, { wrap = true, autoHeight = true, role = "subText" })
		local function refreshIntro()
			local ok = 0
			for _, it in items do if it.ok then ok += 1 end end
			intro.Text = string.format("Uncheck any that didn't turn out. Keeping %d of %d.", countKept(), ok)
		end
		refreshIntro()

		local toggleRow = Instance.new("Frame")
		toggleRow.BackgroundTransparency = 1
		toggleRow.Size = UDim2.new(1, 0, 0, 26)
		toggleRow.Parent = reviewPanel.content
		local allBtn = ui.makeButton("Keep all", toggleRow, {})
		allBtn.Size = UDim2.new(0.5, -3, 1, 0)
		local noneBtn = ui.makeButton("Keep none", toggleRow, {})
		noneBtn.Size = UDim2.new(0.5, -3, 1, 0)
		noneBtn.Position = UDim2.new(0.5, 3, 0, 0)

		local grid = Instance.new("Frame")
		grid.BackgroundTransparency = 1
		grid.AutomaticSize = Enum.AutomaticSize.Y
		grid.Size = UDim2.new(1, 0, 0, 0)
		grid.Parent = reviewPanel.content
		local gl = Instance.new("UIGridLayout")
		gl.CellSize = UDim2.fromOffset(THUMB, THUMB + 26)
		gl.CellPadding = UDim2.fromOffset(8, 8)
		gl.SortOrder = Enum.SortOrder.LayoutOrder
		gl.Parent = grid

		local checkerImg = makeChecker()
		local thumbImages = {}
		local cardRefreshers = {}

		for idx, it in items do
			local card = Instance.new("TextButton")
			card.AutoButtonColor = false
			card.Text = ""
			card.BorderSizePixel = 0
			card.LayoutOrder = idx
			Theme.mark(card, "surfaceBg")
			ui.corner(card, 3)
			local cardStroke = ui.stroke(card, Theme.get().border, 1)
			card.Parent = grid

			local thumbHolder = Instance.new("Frame")
			thumbHolder.BorderSizePixel = 0
			thumbHolder.Size = UDim2.new(1, -12, 0, 80)
			thumbHolder.Position = UDim2.new(0, 6, 0, 6)
			thumbHolder.ClipsDescendants = true
			Theme.mark(thumbHolder, "sunkenBg")
			ui.corner(thumbHolder, 2)
			thumbHolder.Parent = card

			local thumbImg = nil
			if it.ok and it.buf then
				-- pcall degrade: a failed EditableImage leaves an empty holder,
				-- never a broken grid.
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
						ck.BackgroundTransparency = 1
						ck.BorderSizePixel = 0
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
				local fail = ui.makeLabel("capture failed", thumbHolder, { size = 11, wrap = true, role = "errorText" })
				fail.TextXAlignment = Enum.TextXAlignment.Center
				fail.Size = UDim2.fromScale(1, 1)
			end

			local nameLbl = ui.makeLabel(it.name, card, { size = 11, role = if it.ok then "text" else "dimText" })
			nameLbl.Position = UDim2.new(0, 6, 0, THUMB - 10)
			nameLbl.Size = UDim2.new(1, -12, 0, 16)

			local check = ui.makeLabel("", card, { size = 12, weight = Enum.FontWeight.Bold })
			check.TextXAlignment = Enum.TextXAlignment.Right
			check.Position = UDim2.new(0, 6, 1, -18)
			check.Size = UDim2.new(1, -12, 0, 16)

			local function refresh()
				local tk = Theme.get()
				if not it.ok then
					cardStroke.Color = tk.error
					check.Text = ""
					if thumbImg then thumbImg.ImageTransparency = 0.7 end
				elseif it.keep then
					cardStroke.Color = tk.success
					check.Text = "✓ keep"
					check.TextColor3 = tk.success
					if thumbImg then thumbImg.ImageTransparency = 0 end
				else
					cardStroke.Color = tk.border
					check.Text = "skip"
					check.TextColor3 = tk.dimText
					if thumbImg then thumbImg.ImageTransparency = 0.55 end
				end
			end
			-- onTheme runs refresh now AND re-asserts the stateful stroke color
			-- after theme sweeps repaint the marked roles.
			ui.onTheme(card, refresh)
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

		-- Keep the commit action above the potentially very long thumbnail grid.
		-- Users can review by scrolling, but never have to scroll past hundreds
		-- of cards just to find Export again.
		local actPanel = ui.makePanel(cnt, { title = "Export", order = 1 })
		local go = ui.makeButton("Export kept", actPanel.content, { variant = "primary", height = 38, size = 15 })
		go.MouseButton1Click:Connect(function()
			if s.running then return end
			local kept = {}
			for _, it in items do
				if it.keep and it.ok then table.insert(kept, it) end
			end
			if #kept == 0 then setStatus("Nothing kept.", true); return end
			for _, ei in thumbImages do pcall(function() ei:Destroy() end) end
			if checkerImg then pcall(function() checkerImg:Destroy() end) end
			buildDone(kept, items, v, doSave, doUpload)
		end)

		local backBtn = ui.makeButton("Back to setup", actPanel.content, {})
		backBtn.MouseButton1Click:Connect(function()
			for _, ei in thumbImages do pcall(function() ei:Destroy() end) end
			if checkerImg then pcall(function() checkerImg:Destroy() end) end
			buildSetup()
		end)

		setStatus(string.format("%d / %d kept. Click icons to skip, then Export.", countKept(), #items))
	end

	-- ------------------------------------------------------------------
	-- Stage: publish + done report. /save with subdir grouping and/or /upload
	-- + Library folder recording, bracketed by batch-start/end signals.
	buildDone = function(kept, allItems, v, doSave, doUpload)
		s.running = true
		s.cancel = false
		clearCnt()
		local panel = ui.makePanel(cnt, { title = "Publishing", order = 1 })
		local big = ui.makeLabel("Starting…", panel.content, {})
		local eta = ui.makeLabel("", panel.content, { size = 12, role = "dimText" })
		local cancelBtn = ui.makeButton("Cancel", panel.content, { variant = "danger" })
		cancelBtn.MouseButton1Click:Connect(function() s.cancel = true end)

		task.spawn(function()
			local stepsPerItem = (if doSave then 1 else 0) + (if doUpload then 1 else 0)
			local batchTotal = #kept * stepsPerItem
			batchSignal("/batch-start?total=" .. tostring(batchTotal), {
				["x-pf-total"] = tostring(batchTotal),
				["x-pf-name"] = s.exportName,
			})

			local results = {}
			-- Destination: an existing Library folder when the user picked one,
			-- otherwise a fresh folder named after the export. The same name is
			-- the on-disk /save subfolder so PC and Library stay in step.
			local destName = s.destFolderName or s.exportName
			local folderId = nil
			if doUpload then
				-- A Library failure never blocks publishing.
				pcall(function()
					if s.destFolderName then
						for _, f in library.getFolders() do
							if f.name == s.destFolderName then
								folderId = f.id
								break
							end
						end
					end
					if not folderId then
						local f = library.addFolder(destName)
						folderId = f.id
					end
				end)
			end
			local pubT0 = os.clock()
			for i, it in kept do
				if s.cancel then break end
				big.Text = string.format("Publishing %d / %d:  %s", i, #kept, it.name)
				if i > 1 then
					local rem = (os.clock() - pubT0) / (i - 1) * (#kept - i + 1)
					eta.Text = string.format("About %ds left", math.ceil(rem))
				end
				local r = { name = it.name, model = it.model, saved = false, uploaded = false, imageId = nil, error = nil }
				if doSave then
					local sok, sp = uploader.save(it.buf, {
						width = v.iconWidth, height = v.iconHeight,
						name = it.name, subdir = destName,
					})
					if sok then r.saved = true; r.path = sp
					else r.error = sp end
				end
				if doUpload and not r.error then
					local uok, uid = uploader.upload(it.buf, {
						width = v.iconWidth, height = v.iconHeight,
						name = it.name,
					})
					if uok then
						r.uploaded = true; r.imageId = uid
						pcall(function() library.addItem(uid, it.name, folderId) end)
					else
						r.error = uid
					end
				end
				table.insert(results, r)
				-- Gentle spacing so a big batch never hammers the Uploader.
				task.wait(0.15)
			end
			eta.Text = ""
			batchSignal("/batch-end")

			s.running = false
			clearCnt()

			-- Bucket the outcome: published / didn't look good / failed.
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

			local donePanel = ui.makePanel(cnt, { title = "Done", order = 1 })
			local parts = {}
			if savedN > 0 then table.insert(parts, string.format("%d saved", savedN)) end
			if uploadedN > 0 then table.insert(parts, string.format("%d uploaded", uploadedN)) end
			if failedN > 0 then table.insert(parts, string.format("%d failed", failedN)) end
			if #skipped > 0 then table.insert(parts, string.format("%d skipped", #skipped)) end
			if #capFailed > 0 then table.insert(parts, string.format("%d capture failed", #capFailed)) end
			local clean = failedN == 0 and #capFailed == 0
			local sumLbl = ui.makeLabel(table.concat(parts, ", ") .. ".", donePanel.content, {
				wrap = true, autoHeight = true, role = if clean then "successText" else "warningText",
			})
			sumLbl.LayoutOrder = 1

			if doSave and savedN > 0 then
				local saveLbl = ui.makeLabel("PNGs saved to the Uploader's save folder.", donePanel.content, {
					wrap = true, autoHeight = true, size = 12, role = "dimText",
				})
				saveLbl.LayoutOrder = 2
			end

			if doUpload and uploadedN > 0 then
				local libLbl = ui.makeLabel(
					string.format("Added to Library folder \"%s\".", destName), donePanel.content, {
						wrap = true, autoHeight = true, size = 12, role = "successText",
					})
				libLbl.LayoutOrder = 3
			end

			-- ID table: read-only, user copies it. Deliberately NOT written
			-- into a ModuleScript — script generation reads as code generation
			-- to the store scanner. Always shown after an upload. A Roblox
			-- TextBox silently truncates very long Text (~16k chars), so a big
			-- export splits the table across several boxes the user pastes
			-- back together — every id survives.
			if uploadedN > 0 then
				local idPanel = ui.makePanel(cnt, { title = "ID table", order = 2 })
				local lines = { "return {" }
				for _, r in results do
					if r.imageId then
						table.insert(lines, string.format('\t["%s"] = "rbxassetid://%s",', r.name, r.imageId))
					end
				end
				table.insert(lines, "}")

				local CHUNK_LIMIT = 15000 -- chars per box, under the ~16k cap
				local chunks = {}
				local cur, curLen = {}, 0
				for _, line in lines do
					if curLen + #line + 1 > CHUNK_LIMIT and #cur > 0 then
						table.insert(chunks, cur)
						cur, curLen = {}, 0
					end
					table.insert(cur, line)
					curLen += #line + 1
				end
				if #cur > 0 then table.insert(chunks, cur) end

				for ci, chunk in chunks do
					if #chunks > 1 then
						local partLbl = ui.makeLabel(string.format("Part %d of %d", ci, #chunks), idPanel.content, {
							size = 11, role = "subText",
						})
						partLbl.LayoutOrder = ci * 2 - 1
					end
					local idBox = Instance.new("TextBox")
					idBox.BorderSizePixel = 0
					idBox.Font = Enum.Font.Code
					idBox.TextSize = 12
					idBox.ClearTextOnFocus = false
					idBox.TextEditable = false
					idBox.TextXAlignment = Enum.TextXAlignment.Left
					idBox.TextYAlignment = Enum.TextYAlignment.Top
					idBox.TextWrapped = true
					idBox.Text = table.concat(chunk, "\n")
					idBox.Size = UDim2.new(1, 0, 0, math.max(60, #chunk * 15 + 16))
					idBox.LayoutOrder = ci * 2
					Theme.mark(idBox, "inputBg")
					ui.onTheme(idBox, function() idBox.TextColor3 = Theme.get().text end)
					ui.padding(idBox, 8, 6)
					ui.corner(idBox, 2)
					ui.themedStroke(idBox, "inputBorder")
					idBox.Parent = idPanel.content
					idBox.Focused:Connect(function()
						task.defer(function()
							idBox.CursorPosition = #idBox.Text + 1
							idBox.SelectionStart = 1
						end)
					end)
				end
				local hint = ui.makeLabel(
					if #chunks > 1
						then "The table is split into parts (a text box holds ~16k characters). Copy each part and paste them together."
						else "Click the box, Ctrl+A, Ctrl+C to copy.",
					idPanel.content,
					{ size = 11, role = "dimText", wrap = true, autoHeight = true }
				)
				hint.LayoutOrder = #chunks * 2 + 1
			end

			-- Failed items with Select in Explorer.
			if failedN > 0 then
				local fPanel = ui.makePanel(cnt, { title = "Failed", order = 3 })
				for _, r in failedItems do
					local row = Instance.new("Frame")
					row.BackgroundTransparency = 1
					row.Size = UDim2.new(1, 0, 0, 22)
					row.Parent = fPanel.content
					local fl = ui.makeLabel(r.name, row, { size = 12, role = "errorText" })
					fl.Size = UDim2.new(1, -60, 1, 0)
					if r.model and r.model.Parent then
						local sbtn = ui.makeButton("Select", row, { width = 54, height = 20, size = 11 })
						sbtn.AnchorPoint = Vector2.new(1, 0)
						sbtn.Position = UDim2.new(1, 0, 0, 1)
						sbtn.MouseButton1Click:Connect(function()
							pcall(function() Selection:Set({ r.model }) end)
						end)
					end
				end
				ui.makeLabel("Check the Uploader terminal for details.", fPanel.content, {
					size = 11, role = "dimText", wrap = true, autoHeight = true,
				})
			end

			-- Capture-failed items with Select in Explorer.
			if #capFailed > 0 then
				local cPanel = ui.makePanel(cnt, { title = "Capture failed", order = 4 })
				for _, it in capFailed do
					local row = Instance.new("Frame")
					row.BackgroundTransparency = 1
					row.Size = UDim2.new(1, 0, 0, 22)
					row.Parent = cPanel.content
					local cl = ui.makeLabel(it.name, row, { size = 12, role = "warningText" })
					cl.Size = UDim2.new(1, -60, 1, 0)
					if it.model and it.model.Parent then
						local sbtn = ui.makeButton("Select", row, { width = 54, height = 20, size = 11 })
						sbtn.AnchorPoint = Vector2.new(1, 0)
						sbtn.Position = UDim2.new(1, 0, 0, 1)
						sbtn.MouseButton1Click:Connect(function()
							pcall(function() Selection:Set({ it.model }) end)
						end)
					end
				end
			end

			-- Actions.
			local actPanel = ui.makePanel(cnt, { order = 5 })
			if failedN > 0 then
				local retryBtn = ui.makeButton("Retry failed", actPanel.content, {})
				retryBtn.MouseButton1Click:Connect(function()
					if s.running then return end
					local retryItems = {}
					for _, r in failedItems do
						for _, it in allItems do
							if it.model == r.model and it.buf then
								table.insert(retryItems, { name = r.name, model = it.model, buf = it.buf, ok = true, keep = true })
								break
							end
						end
					end
					if #retryItems == 0 then setStatus("Nothing to retry.", true); return end
					buildDone(retryItems, allItems, v, doSave, doUpload)
				end)
			end
			if #skipped > 0 then
				local recapBtn = ui.makeButton("Re-capture skipped", actPanel.content, {})
				recapBtn.MouseButton1Click:Connect(function()
					if s.running then return end
					s.sources = {}
					for _, it in skipped do
						if it.model and it.model.Parent then table.insert(s.sources, it.model) end
					end
					if #s.sources == 0 then setStatus("Skipped models no longer exist.", true); return end
					runBatch()
				end)
			end
			if #capFailed > 0 then
				local retryCaptureBtn = ui.makeButton("Retry capture failures", actPanel.content, {})
				retryCaptureBtn.MouseButton1Click:Connect(function()
					if s.running then return end
					s.sources = {}
					for _, it in capFailed do
						if it.model and it.model.Parent then table.insert(s.sources, it.model) end
					end
					if #s.sources == 0 then setStatus("Failed models no longer exist.", true); return end
					runBatch()
				end)
			end
			local newBtn = ui.makeButton("New export", actPanel.content, { variant = "primary" })
			newBtn.MouseButton1Click:Connect(function()
				s.sources = {}
				s.exportName = ""
				s.presetName = "Current setup"
				s.namingMode = "Model name"
				s.customFormat = "{name}"
				s.destFolderName = nil
				s.autoFit = true
				buildSetup()
			end)
			setStatus(if failedN == 0
				then "Finished."
				else string.format("Finished with %d error%s.", failedN, if failedN == 1 then "" else "s"), failedN > 0)
		end)
	end

	-- ------------------------------------------------------------------
	-- Handle.
	local handle = {}

	-- (Re)build the setup stage. Safe to call repeatedly: the chrome is built
	-- once, and while a batch runs the progress surface is left alone so a
	-- dock reopen cannot wipe a live capture/publish loop.
	function handle.build()
		ensureChrome()
		if s.running then return end
		buildSetup()
	end

	function handle.isRunning()
		return s.running
	end

	function handle.cancel()
		s.cancel = true
	end

	function handle.flashNotice(text)
		if flashBanner then
			flashBanner(text or "Batch Export is busy.")
		end
	end

	function handle.onClose()
		-- Closing requests a cancel; a yielded capture still finishes its
		-- restore cycle (isRunning stays true until then).
		s.cancel = true
		if ui then pcall(ui.closeMenus) end
	end

	return handle
end

return BatchUI
