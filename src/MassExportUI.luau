--!nocheck
-- Mass Export widget UI + batch orchestration.
--
-- Batch-captures many models (a selected Folder's models, or models picked
-- directly) using a saved preset, then lets the user review the results,
-- uncheck the ones that didn't turn out, and publish the keepers: a PNG saved
-- locally, an upload to Roblox (recorded in a Library folder), or both. A final
-- report lists what was rejected or failed, with re-capture / retry / "select
-- in Explorer" so the user can fix the stragglers by hand.
--
-- The flow is staged: setup -> capturing -> review -> publishing -> done. Each
-- stage rebuilds the content area. Captured pixels live in memory (one RGBA
-- buffer per model) until the window is reset, so the review + retry passes
-- never re-shoot anything.
--
-- Wired in init.server.luau via MassExportUI.create({ ... deps ... }); the
-- caller owns the widget + toolbar button and injects the capture/framing
-- internals, the Uploader, the Library, and the id-module writer. The Uploader
-- server must be running -- a plugin can't write files or upload on its own.

local Selection = game:GetService("Selection")
local Workspace = game:GetService("Workspace")
local AssetService = game:GetService("AssetService")
local TweenService = game:GetService("TweenService")

local MassExportUI = {}

local THUMB = 96            -- review thumbnail long-side, px
local OUTPUT_OPTIONS = { "Save locally", "Upload to Roblox", "Both" }

local function trim(s: string): string
	return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

-- Make a name safe to use everywhere it ends up. Strips:
--   * characters illegal in Windows/macOS filenames (< > : " / \ | ? * + control)
--   * '%' and non-ASCII bytes, which the Uploader's header transport drops in
--     transit anyway (HttpService rejects them in header values)
--   * leading dots and trailing dots/spaces (Windows rejects those)
-- Doing it here means the live preview shows exactly what saves, and the file /
-- asset / Library / id-module names all match.
local function sanitizeName(s: string?): string
	local out = tostring(s or "")
	out = (out:gsub('[%c<>:"/\\|?*%%]', "")) -- filesystem-illegal + control + '%'
	out = (out:gsub("[\128-\255]", ""))      -- non-ASCII (lost in the header anyway)
	out = (out:gsub("^%s+", ""))
	out = (out:gsub("%s+$", ""))
	out = (out:gsub("[%.%s]+$", ""))
	out = (out:gsub("^%.+", ""))
	return if out ~= "" then out else "Icon"
end

-- One shared checker pattern behind every thumbnail so transparent icons stay
-- legible (matches the Capture preview + Library look).
local sharedChecker: Content? = nil
local function checkerContent(): Content
	if sharedChecker then return sharedChecker end
	local img = AssetService:CreateEditableImage({ Size = Vector2.new(16, 16) })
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
	img:WritePixelsBuffer(Vector2.zero, Vector2.new(16, 16), buf)
	sharedChecker = Content.fromObject(img)
	return sharedChecker
end

function MassExportUI.create(deps)
	local widget = deps.widget
	local plugin = deps.plugin
	local ui = deps.ui
	local getPresets = deps.getPresets
	local uploader = deps.uploader
	local library = deps.library
	local Presets = deps.Presets
	local CaptureMath = deps.CaptureMath
	local captureTarget = deps.captureTarget
	local frameTarget = deps.frameTarget
	local staging = deps.staging
	local openHelper = deps.openHelper

	local corner = ui.corner
	local makeButton = ui.makeButton
	local makeTextBox = ui.makeTextBox
	local makeCycle = ui.makeCycle

	-- ---- batch state -------------------------------------------------------
	local sources: { Instance } = {}        -- resolved models/parts to capture
	local items: { any } = {}               -- captured: { model,name,buffer,w,h,thumb,keep,... }
	local presetName: string? = nil
	local outputMode = OUTPUT_OPTIONS[3]     -- default "Both"
	local genModule = false
	local running = false
	local cancelRequested = false
	local currentToken = nil                 -- staging token of the model in flight
	local capturing = false                  -- true only while the capture loop drives the camera
	local camSaved = nil                     -- { cf, fov, type } of the edit camera before the batch
	local exportNameValue = ""               -- the export label (folder + Library name)
	local stage = "setup"                    -- setup | busy | review | done
	local namingMode = "Model name"          -- how each icon is named
	local nameFormat = "{name}"              -- custom-mode template
	-- Controls created inside buildSetup; declared here so the cycle onChange
	-- closures and the source-refresh handler can reach them.
	local exportNameBox, moduleCheck

	-- ---- small helpers -----------------------------------------------------
	local function c3(rgb)
		return Presets.color3FromRGB(rgb)
	end

	local function findPreset(name: string?)
		if not name then return nil end
		for _, p in getPresets() do
			if p.name == name then return p end
		end
		return nil
	end

	-- Gather the capture targets from an Explorer selection: selected Models /
	-- Parts directly, or all top-level Models inside any selected container
	-- (a Folder of pets, say). Top-level = not nested inside another Model.
	local function gatherTargets(roots: { Instance }): { Instance }
		local out, seen = {}, {}
		local function add(inst)
			if not seen[inst] then
				seen[inst] = true
				table.insert(out, inst)
			end
		end
		for _, inst in roots do
			if inst:IsA("Model") then
				add(inst)
			elseif inst:IsA("BasePart") then
				add(inst)
			else
				for _, d in inst:GetDescendants() do
					if d:IsA("Model") then
						local anc, nested = d.Parent, false
						while anc and anc ~= inst do
							if anc:IsA("Model") then nested = true break end
							anc = anc.Parent
						end
						if not nested then add(d) end
					end
				end
			end
		end
		return out
	end

	-- Apply the preset's Adjust grade (HSV + outline) onto a freshly captured
	-- full-res buffer. Mirrors the editor's renderEdits at scale 1.
	local function applyGrade(src, w, h, v)
		local hasGrade = v.hueShift ~= 0 or v.saturation ~= 0 or v.brightness ~= 0 or v.contrast ~= 0
		local working
		if hasGrade then
			working = CaptureMath.applyHSV(src, w, h, v.hueShift, v.saturation, v.brightness, v.contrast)
		else
			working = buffer.create(w * h * 4)
			buffer.copy(working, 0, src, 0, w * h * 4)
		end
		local radius = math.floor((v.outlineThickness or 0) + 0.5)
		if (v.outlineThickness or 0) > 0 and radius < 1 then radius = 1 end
		if radius > 0 and (v.outlineOpacity or 0) > 0 then
			return CaptureMath.applyOutline(working, w, h, radius, c3(v.outlineColor), v.outlineOpacity)
		end
		return working
	end

	local function makeThumb(src, w, h): EditableImage
		local tw, th = w, h
		local m = math.max(w, h)
		if m > THUMB then
			local s = THUMB / m
			tw = math.max(1, math.floor(w * s + 0.5))
			th = math.max(1, math.floor(h * s + 0.5))
		end
		local small = CaptureMath.resizeAndCrop(src, w, h, 0, 0, w, h, tw, th)
		local img = AssetService:CreateEditableImage({ Size = Vector2.new(tw, th) })
		img:WritePixelsBuffer(Vector2.zero, Vector2.new(tw, th), small)
		return img
	end

	local function ensureLibraryFolder(name: string): number?
		for _, f in library.getFolders() do
			if f.name == name then return f.id end
		end
		return library.addFolder(name).id
	end

	-- Wording that follows the chosen output: a save-only run shouldn't say
	-- "Publish". noun is for buttons/headers, gerund for the progress label.
	local function actionNoun(): string
		if outputMode == "Save locally" then return "Save" end
		if outputMode == "Upload to Roblox" then return "Upload" end
		return "Publish"
	end
	local function actionGerund(): string
		if outputMode == "Save locally" then return "Saving" end
		if outputMode == "Upload to Roblox" then return "Uploading" end
		return "Publishing"
	end

	local function fmtDuration(sec: number): string
		sec = math.max(0, math.ceil(sec))
		if sec < 60 then return sec .. "s" end
		return string.format("%dm %02ds", math.floor(sec / 60), sec % 60)
	end

	-- Rough ETA from average time per finished item. Empty until the first item
	-- finishes (no basis) and once everything is done.
	local function etaText(t0: number, done: number, total: number): string
		if done <= 0 or done >= total then return "" end
		local remain = (os.clock() - t0) / done * (total - done)
		return "About " .. fmtDuration(remain) .. " left"
	end

	-- Name for one icon, per the chosen naming mode, sanitized so it always
	-- writes as a file. Custom supports the tokens {name} {parent} {index}
	-- {date}; function replacements keep '%' in names safe.
	local function iconNameFor(model: Instance, index: number): string
		local raw
		if namingMode == "Parent" then
			raw = (model.Parent and model.Parent.Name) or model.Name
		elseif namingMode == "Custom" then
			local s = if nameFormat ~= "" then nameFormat else "{name}"
			local subs = {
				["{name}"] = model.Name,
				["{parent}"] = (model.Parent and model.Parent.Name) or "",
				["{index}"] = tostring(index),
				["{date}"] = os.date("%Y-%m-%d") :: string,
			}
			for token, value in subs do
				s = s:gsub(token, function() return value end)
			end
			raw = trim(s)
		else
			raw = model.Name -- "Model name"
		end
		return sanitizeName(raw)
	end

	-- A real checkbox (Roblox has none): a clickable square with a tick + label.
	-- Returns get/set/setEnabled/frame.
	local function makeCheckbox(parent: Instance, labelText: string, checked: boolean, onToggle: ((boolean) -> ())?)
		local row = Instance.new("TextButton")
		row.AutoButtonColor = false
		row.Text = ""
		row.BackgroundTransparency = 1
		row.Size = UDim2.new(1, 0, 0, 24)
		row.Parent = parent

		local CHECKED_BG = Color3.fromRGB(56, 112, 72)
		local UNCHECKED_BG = Color3.fromRGB(45, 47, 56)
		local CHECKED_STROKE = Color3.fromRGB(110, 205, 135)
		local UNCHECKED_STROKE = Color3.fromRGB(95, 98, 112)
		local HOVER_STROKE = Color3.fromRGB(140, 144, 162)

		local box = Instance.new("Frame")
		box.Size = UDim2.fromOffset(18, 18)
		box.Position = UDim2.new(0, 0, 0.5, -9)
		box.BorderSizePixel = 0
		box.BackgroundColor3 = UNCHECKED_BG
		corner(box, 4)
		local boxStroke = ui.stroke(box, UNCHECKED_STROKE, 1)
		box.Parent = row

		local tick = Instance.new("TextLabel")
		tick.BackgroundTransparency = 1
		tick.Size = UDim2.fromScale(1, 1)
		tick.Font = Enum.Font.GothamBold
		tick.TextSize = 14
		tick.TextColor3 = Color3.fromRGB(238, 255, 242)
		tick.Text = "✓"
		tick.Visible = false
		tick.Parent = box
		-- UIScale drives the little pop when ticking on/off.
		local tickScale = Instance.new("UIScale")
		tickScale.Scale = 1
		tickScale.Parent = tick

		local lbl = Instance.new("TextLabel")
		lbl.BackgroundTransparency = 1
		lbl.Font = Enum.Font.Gotham
		lbl.TextSize = 13
		lbl.TextColor3 = Color3.fromRGB(222, 224, 234)
		lbl.TextXAlignment = Enum.TextXAlignment.Left
		lbl.Text = labelText
		lbl.Size = UDim2.new(1, -28, 1, 0)
		lbl.Position = UDim2.new(0, 28, 0, 0)
		lbl.Parent = row

		local on = checked
		local enabled = true

		local function render(animate: boolean?)
			local active = on and enabled
			lbl.TextTransparency = if enabled then 0 else 0.4
			if not animate then
				box.BackgroundColor3 = if active then CHECKED_BG else UNCHECKED_BG
				boxStroke.Color = if active then CHECKED_STROKE else UNCHECKED_STROKE
				tick.Visible = active
				tick.TextTransparency = 0
				tickScale.Scale = 1
				return
			end
			TweenService:Create(box, TweenInfo.new(0.14, Enum.EasingStyle.Quad), {
				BackgroundColor3 = if active then CHECKED_BG else UNCHECKED_BG,
			}):Play()
			TweenService:Create(boxStroke, TweenInfo.new(0.14), {
				Color = if active then CHECKED_STROKE else UNCHECKED_STROKE,
			}):Play()
			if active then
				tick.Visible = true
				tick.TextTransparency = 1
				tickScale.Scale = 0.4
				TweenService:Create(tick, TweenInfo.new(0.16), { TextTransparency = 0 }):Play()
				-- Back easing gives a satisfying little overshoot "pop".
				TweenService:Create(tickScale, TweenInfo.new(0.26, Enum.EasingStyle.Back, Enum.EasingDirection.Out), { Scale = 1 }):Play()
			else
				TweenService:Create(tick, TweenInfo.new(0.1), { TextTransparency = 1 }):Play()
				local shrink = TweenService:Create(tickScale, TweenInfo.new(0.12), { Scale = 0.4 })
				shrink.Completed:Connect(function()
					if not (on and enabled) then tick.Visible = false end
				end)
				shrink:Play()
			end
		end
		render(false)

		-- Subtle hover so it reads as clickable.
		row.MouseEnter:Connect(function()
			if enabled and not on then boxStroke.Color = HOVER_STROKE end
		end)
		row.MouseLeave:Connect(function()
			if enabled and not on then boxStroke.Color = UNCHECKED_STROKE end
		end)

		row.MouseButton1Click:Connect(function()
			if not enabled then return end
			on = not on
			render(true)
			if onToggle then onToggle(on) end
		end)
		return {
			get = function() return on end,
			set = function(v) on = v; render(false) end,
			setEnabled = function(v) enabled = v; render(false) end,
			frame = row,
		}
	end

	-- ---- widget chrome -----------------------------------------------------
	local root = Instance.new("Frame")
	root.BackgroundColor3 = Color3.fromRGB(28, 30, 36)
	root.BorderSizePixel = 0
	root.Size = UDim2.fromScale(1, 1)
	root.Parent = widget

	local TITLE_H, STATUS_H = 30, 34

	local titleBar = Instance.new("TextLabel")
	titleBar.BackgroundColor3 = Color3.fromRGB(22, 24, 30)
	titleBar.BorderSizePixel = 0
	titleBar.TextColor3 = Color3.fromRGB(210, 214, 226)
	titleBar.Font = Enum.Font.GothamBold
	titleBar.TextSize = 13
	titleBar.Text = "Mass Export"
	titleBar.Size = UDim2.new(1, 0, 0, TITLE_H)
	titleBar.Parent = root

	-- Prominent temporary banner overlaying the title bar (a quiet status line
	-- gets read as a bug). Used to explain why the main dock didn't open.
	local banner = Instance.new("TextLabel")
	banner.BackgroundColor3 = Color3.fromRGB(214, 150, 45)
	banner.BorderSizePixel = 0
	banner.TextColor3 = Color3.fromRGB(25, 22, 12)
	banner.Font = Enum.Font.GothamBold
	banner.TextSize = 12
	banner.TextWrapped = true
	banner.Text = ""
	banner.Size = UDim2.new(1, 0, 0, TITLE_H)
	banner.ZIndex = 50
	banner.Visible = false
	banner.Parent = root
	local bannerToken = 0
	local function flashNotice(text: string)
		banner.Text = text
		banner.Visible = true
		bannerToken += 1
		local mine = bannerToken
		task.delay(4, function()
			if mine == bannerToken then banner.Visible = false end
		end)
	end

	local content = Instance.new("ScrollingFrame")
	content.BackgroundTransparency = 1
	content.BorderSizePixel = 0
	content.Position = UDim2.new(0, 0, 0, TITLE_H)
	content.Size = UDim2.new(1, 0, 1, -TITLE_H - STATUS_H)
	content.CanvasSize = UDim2.new()
	content.AutomaticCanvasSize = Enum.AutomaticSize.Y
	content.ScrollBarThickness = 6
	content.ScrollBarImageColor3 = Color3.fromRGB(80, 80, 90)
	content.Parent = root
	local contentPad = Instance.new("UIPadding")
	contentPad.PaddingTop = UDim.new(0, 12)
	contentPad.PaddingBottom = UDim.new(0, 12)
	contentPad.PaddingLeft = UDim.new(0, 12)
	contentPad.PaddingRight = UDim.new(0, 12)
	contentPad.Parent = content
	local contentList = Instance.new("UIListLayout")
	contentList.Padding = UDim.new(0, 10)
	contentList.SortOrder = Enum.SortOrder.LayoutOrder
	contentList.Parent = content

	local statusBar = Instance.new("Frame")
	statusBar.AnchorPoint = Vector2.new(0, 1)
	statusBar.Position = UDim2.new(0, 0, 1, 0)
	statusBar.Size = UDim2.new(1, 0, 0, STATUS_H)
	statusBar.BackgroundColor3 = Color3.fromRGB(22, 24, 30)
	statusBar.BorderSizePixel = 0
	statusBar.Parent = root
	local statusLabel = Instance.new("TextLabel")
	statusLabel.BackgroundTransparency = 1
	statusLabel.TextColor3 = Color3.fromRGB(180, 180, 200)
	statusLabel.Font = Enum.Font.Gotham
	statusLabel.TextSize = 12
	statusLabel.TextWrapped = true
	statusLabel.TextXAlignment = Enum.TextXAlignment.Left
	statusLabel.Size = UDim2.new(1, -24, 1, 0)
	statusLabel.Position = UDim2.new(0, 12, 0, 0)
	statusLabel.Text = "Ready."
	statusLabel.Parent = statusBar

	local function setStatus(text: string, isError: boolean?)
		statusLabel.Text = text
		statusLabel.TextColor3 = if isError then Color3.fromRGB(255, 130, 130) else Color3.fromRGB(180, 180, 200)
	end

	local function clearContent()
		for _, c in content:GetChildren() do
			if c:IsA("GuiObject") then c:Destroy() end
		end
	end

	-- Free the captured buffers + thumbnail images (called on reset / re-capture
	-- so a big batch doesn't keep its pixels around forever).
	local function clearItems()
		for _, it in items do
			if it.thumb then pcall(function() it.thumb:Destroy() end) end
		end
		items = {}
	end

	-- ---- camera + staging guards ------------------------------------------
	-- Remember the edit camera before the batch. Idempotent: keeps the original
	-- across multiple batches until a full restore clears it.
	local function snapshotCamera()
		if camSaved then return end
		local cam = Workspace.CurrentCamera
		if cam then
			camSaved = { cf = cam.CFrame, fov = cam.FieldOfView, type = cam.CameraType }
		end
	end

	-- Show the original view again but stay Scriptable. Switching back to the
	-- edit (Custom) camera MID-session doesn't reliably reposition it (it jumps
	-- to a stray spot), so during review we just hold the saved view under a
	-- Scriptable camera (correct view, temporarily locked) and defer the
	-- hand-back to window close -- see fullRestoreCamera.
	local function softRestoreView()
		local cam = Workspace.CurrentCamera
		if cam and camSaved then
			pcall(function()
				cam.CameraType = Enum.CameraType.Scriptable
				cam.CFrame = camSaved.cf
				cam.FieldOfView = camSaved.fov
			end)
		end
	end

	-- Hand control back to the edit camera at the saved spot. Done on window
	-- close / unload: the Scriptable->write->Custom switch restores reliably at
	-- close time (the main dock restores the same way and works), unlike the
	-- mid-session switch above.
	local function fullRestoreCamera()
		local cam = Workspace.CurrentCamera
		local s = camSaved
		camSaved = nil
		if not (cam and s) then return end
		pcall(function()
			cam.CameraType = Enum.CameraType.Scriptable
			cam.CFrame = s.cf
			cam.FieldOfView = s.fov
			cam.CameraType = s.type
		end)
	end

	-- Called when the window is closed (and on plugin unload). Stops any batch,
	-- then hands the camera back -- but if the capture loop is actively driving
	-- the camera, let it stop and restore itself (avoids a tug-of-war).
	local function onClose()
		cancelRequested = true
		if currentToken then
			pcall(function() staging.restore(currentToken) end)
			currentToken = nil
		end
		if not capturing then
			fullRestoreCamera()
		end
	end

	-- Forward declarations for the stage builders (they reference each other).
	local buildSetup, buildReview, buildDone

	-- Generic progress stage (capturing + publishing share it). Returns the main
	-- line + the ETA line so the running loop can update both.
	local function buildProgress(titleText: string)
		stage = "busy"
		clearContent()
		local section = ui.makeSection(titleText, content, 1)
		local big = ui.makeLabel("Starting…", section)
		big.TextColor3 = Color3.fromRGB(220, 224, 236)
		local eta = ui.makeLabel("", section)
		eta.TextColor3 = Color3.fromRGB(150, 152, 165)
		eta.TextSize = 12
		local hint = ui.makeLabel("Keep this Studio window focused while it works.", section)
		hint.TextColor3 = Color3.fromRGB(140, 142, 155)
		hint.TextWrapped = true
		hint.Size = UDim2.new(1, 0, 0, 30)
		local cancelBtn = makeButton("Cancel", section, Color3.fromRGB(120, 60, 60))
		cancelBtn.MouseButton1Click:Connect(function()
			cancelRequested = true
			setStatus("Cancelling after the current item…")
		end)
		return big, eta
	end

	-- ===== capture stage ====================================================
	local function runCapture(targetList: { Instance })
		if #targetList == 0 then
			setStatus("No models found. Select a folder or some models in Explorer.", true)
			return
		end
		local preset = findPreset(presetName)
		if not preset then
			setStatus("Choose a preset first.", true)
			return
		end
		running = true
		capturing = true
		cancelRequested = false
		snapshotCamera()
		local progressLabel, etaLabel = buildProgress("Capturing")
		local v = preset.values
		local opts = {
			iconWidth = v.iconWidth,
			iconHeight = v.iconHeight,
			backgroundMode = v.backgroundMode,
			keyA = c3(v.keyA),
			keyB = c3(v.keyB),
			solidBg = c3(v.solidBg),
			frameValues = v, -- backdrop centres on the same target the camera frames
		}

		task.spawn(function()
			-- pcall the whole loop so a mid-batch error can never skip the camera
			-- + staging restore below (a stuck camera was the symptom otherwise).
			local total = #targetList
			local t0 = os.clock()
			local ok, err = pcall(function()
				for i, model in targetList do
					if cancelRequested then break end
					if not model.Parent then continue end -- deleted since selection
					progressLabel.Text = string.format("Capturing %d / %d:  %s", i, total, model.Name)
					etaLabel.Text = etaText(t0, i - 1, total)
					currentToken = staging.stage(model)
					task.wait(0.15) -- let it render at the staging spot
					frameTarget(model, v)
					task.wait(0.05)
					local buf, capErr = captureTarget(model, opts)
					staging.restore(currentToken)
					currentToken = nil
					local name = iconNameFor(model, i)
					if buf then
						local graded = applyGrade(buf, v.iconWidth, v.iconHeight, v)
						local okThumb, thumb = pcall(makeThumb, graded, v.iconWidth, v.iconHeight)
						table.insert(items, {
							model = model, name = name, buffer = graded,
							w = v.iconWidth, h = v.iconHeight,
							thumb = if okThumb then thumb else nil,
							keep = true,
						})
					else
						table.insert(items, {
							model = model, name = name, buffer = nil,
							w = v.iconWidth, h = v.iconHeight, thumb = nil, keep = false,
							captureError = tostring(capErr),
						})
					end
					task.wait()
				end
			end)
			if currentToken then
				pcall(function() staging.restore(currentToken) end)
				currentToken = nil
			end
			capturing = false
			-- If the window is still open, hold the original view (Scriptable)
			-- for the review stage; if it was closed mid-batch, hand the edit
			-- camera fully back now.
			if widget.Enabled then
				softRestoreView()
			else
				fullRestoreCamera()
			end
			running = false
			if not ok then
				setStatus("Capture stopped: " .. tostring(err), true)
			end
			if #items == 0 then
				buildSetup()
				setStatus("Nothing was captured.", true)
				return
			end
			buildReview()
		end)
	end

	-- ===== publish stage ====================================================
	local runPublish, retryFailed, generateModule
	-- Built after publishing (when "Generate id module" is on): a copyable
	-- `return { [name] = id }` text shown in the done report. We deliberately do
	-- NOT create/open a ModuleScript here -- a plugin writing + opening Luau
	-- source at runtime reads as code generation to the Creator Store scanner.
	-- The user pastes this into their own ModuleScript.
	local idModuleText: string? = nil

	generateModule = function()
		idModuleText = nil
		if not genModule then return end
		if outputMode == "Save locally" then return end -- no ids to map
		local names, idByName = {}, {}
		for _, it in items do
			if it.assetId and not idByName[it.name] then
				idByName[it.name] = it.assetId
				table.insert(names, it.name)
			end
		end
		if #names == 0 then return end
		table.sort(names)
		local lines = { "return {" }
		for _, name in names do
			local num = tonumber(idByName[name])
			if num then
				table.insert(lines, string.format("\t[%q] = %d,", name, num))
			else
				table.insert(lines, string.format("\t[%q] = %q,", name, tostring(idByName[name])))
			end
		end
		table.insert(lines, "}")
		idModuleText = table.concat(lines, "\n")
	end

	local function doPublish(list: { any })
		running = true
		cancelRequested = false
		local doUpload = outputMode ~= "Save locally"
		local doSave = outputMode ~= "Upload to Roblox"
		local folderId = if doUpload then ensureLibraryFolder(exportNameValue) else nil
		local gerund = actionGerund()
		local progressLabel, etaLabel = buildProgress(gerund)
		local total = #list
		local t0 = os.clock()

		task.spawn(function()
			for i, it in list do
				if cancelRequested then break end
				progressLabel.Text = string.format("%s %d / %d:  %s", gerund, i, total, it.name)
				etaLabel.Text = etaText(t0, i - 1, total)
				local body = buffer.tostring(it.buffer)
				if doSave and not it.savedOk then
					it.saveError = nil
					local ok, pathOrErr = uploader.save(body, { width = it.w, height = it.h, name = it.name, subdir = exportNameValue })
					if ok then it.savedOk = true; it.savedPath = pathOrErr else it.saveError = "Save: " .. tostring(pathOrErr) end
				end
				if doUpload and not it.uploadedOk then
					it.uploadError = nil
					local ok, idOrErr = uploader.upload(body, { width = it.w, height = it.h, name = it.name })
					if ok then
						it.uploadedOk = true
						it.assetId = idOrErr
						pcall(function() library.addItem(idOrErr, it.name, folderId) end)
					else
						it.uploadError = "Upload: " .. tostring(idOrErr)
					end
				end
				local errs = {}
				if doSave and not it.savedOk and it.saveError then errs[#errs + 1] = it.saveError end
				if doUpload and not it.uploadedOk and it.uploadError then errs[#errs + 1] = it.uploadError end
				it.error = if #errs > 0 then table.concat(errs, "; ") else nil
				it.published = it.error == nil
				task.wait(0.15) -- gentle spacing; the server also backs off on 429
			end
			running = false
			generateModule()
			buildDone()
		end)
	end

	runPublish = function()
		local kept = {}
		for _, it in items do
			if it.keep and it.buffer and not it.published then table.insert(kept, it) end
		end
		if #kept == 0 then
			setStatus("Nothing selected.", true)
			return
		end
		if not uploader.isRunning() then
			setStatus("The PixelForge Uploader isn't running. Start it, then try again.", true)
			return
		end
		doPublish(kept)
	end

	retryFailed = function()
		local failed = {}
		for _, it in items do
			if it.buffer and it.error then table.insert(failed, it) end
		end
		if #failed == 0 then return end
		if not uploader.isRunning() then
			setStatus("The PixelForge Uploader isn't running. Start it, then retry.", true)
			return
		end
		doPublish(failed)
	end

	-- ===== review stage =====================================================
	local function countKept(): number
		local n = 0
		for _, it in items do if it.keep and it.buffer then n += 1 end end
		return n
	end

	buildReview = function()
		stage = "review"
		clearContent()
		local section = ui.makeSection("Review", content, 1)
		local intro = ui.makeLabel("", section)
		intro.TextWrapped = true
		intro.TextColor3 = Color3.fromRGB(180, 182, 195)
		intro.Size = UDim2.new(1, 0, 0, 34)
		local function refreshIntro()
			intro.Text = string.format("Uncheck any that didn't turn out. Keeping %d of %d.", countKept(), #items)
		end
		refreshIntro()

		-- select all / none
		local toggleRow = Instance.new("Frame")
		toggleRow.BackgroundTransparency = 1
		toggleRow.Size = UDim2.new(1, 0, 0, 26)
		toggleRow.Parent = section
		local allBtn = makeButton("Keep all", toggleRow, Color3.fromRGB(60, 90, 70))
		allBtn.Size = UDim2.new(0.5, -3, 1, 0)
		local noneBtn = makeButton("Keep none", toggleRow, Color3.fromRGB(80, 70, 70))
		noneBtn.Size = UDim2.new(0.5, -3, 1, 0)
		noneBtn.Position = UDim2.new(0.5, 3, 0, 0)

		-- grid of cards
		local grid = Instance.new("Frame")
		grid.BackgroundTransparency = 1
		grid.AutomaticSize = Enum.AutomaticSize.Y
		grid.Size = UDim2.new(1, 0, 0, 0)
		grid.Parent = section
		local gl = Instance.new("UIGridLayout")
		gl.CellSize = UDim2.fromOffset(96, 122)
		gl.CellPadding = UDim2.fromOffset(8, 8)
		gl.SortOrder = Enum.SortOrder.LayoutOrder
		gl.Parent = grid

		local cardRefreshers = {}
		for idx, it in items do
			local card = Instance.new("TextButton")
			card.AutoButtonColor = false
			card.Text = ""
			card.BackgroundColor3 = Color3.fromRGB(35, 37, 45)
			card.BorderSizePixel = 0
			card.LayoutOrder = idx
			corner(card, 6)
			local cardStroke = ui.stroke(card, Color3.fromRGB(70, 73, 88), 1)
			card.Parent = grid

			local thumbHolder = Instance.new("Frame")
			thumbHolder.BackgroundColor3 = Color3.fromRGB(20, 22, 28)
			thumbHolder.BorderSizePixel = 0
			thumbHolder.Size = UDim2.new(1, -12, 0, 80)
			thumbHolder.Position = UDim2.new(0, 6, 0, 6)
			thumbHolder.ClipsDescendants = true
			corner(thumbHolder, 4)
			thumbHolder.Parent = card

			if it.thumb then
				local checker = Instance.new("ImageLabel")
				checker.BackgroundTransparency = 1
				checker.BorderSizePixel = 0
				checker.ScaleType = Enum.ScaleType.Tile
				checker.TileSize = UDim2.fromOffset(16, 16)
				checker.ImageContent = checkerContent()
				checker.Size = UDim2.fromScale(1, 1)
				checker.Parent = thumbHolder
				local thumb = Instance.new("ImageLabel")
				thumb.BackgroundTransparency = 1
				thumb.ScaleType = Enum.ScaleType.Fit
				thumb.Size = UDim2.fromScale(1, 1)
				thumb.ImageContent = Content.fromObject(it.thumb)
				thumb.Parent = thumbHolder
				it._thumbImg = thumb
			else
				local fail = Instance.new("TextLabel")
				fail.BackgroundTransparency = 1
				fail.TextColor3 = Color3.fromRGB(235, 140, 140)
				fail.Font = Enum.Font.Gotham
				fail.TextSize = 11
				fail.TextWrapped = true
				fail.Text = "⚠ capture failed"
				fail.Size = UDim2.fromScale(1, 1)
				fail.Parent = thumbHolder
			end

			local nameLbl = Instance.new("TextLabel")
			nameLbl.BackgroundTransparency = 1
			nameLbl.TextColor3 = Color3.fromRGB(220, 222, 232)
			nameLbl.Font = Enum.Font.Gotham
			nameLbl.TextSize = 11
			nameLbl.TextTruncate = Enum.TextTruncate.AtEnd
			nameLbl.Text = it.name
			nameLbl.Size = UDim2.new(1, -12, 0, 16)
			nameLbl.Position = UDim2.new(0, 6, 0, 90)
			nameLbl.Parent = card

			local check = Instance.new("TextLabel")
			check.BackgroundTransparency = 1
			check.Font = Enum.Font.GothamBold
			check.TextSize = 13
			check.TextXAlignment = Enum.TextXAlignment.Right
			check.Size = UDim2.new(1, -12, 0, 16)
			check.Position = UDim2.new(0, 6, 0, 104)
			check.Parent = card

			local function refresh()
				if it.keep and it.buffer then
					cardStroke.Color = Color3.fromRGB(90, 170, 110)
					check.Text = "✓ keep"
					check.TextColor3 = Color3.fromRGB(120, 200, 140)
					if it._thumbImg then it._thumbImg.ImageTransparency = 0 end
				else
					cardStroke.Color = Color3.fromRGB(70, 73, 88)
					check.Text = if it.buffer then "skip" else ""
					check.TextColor3 = Color3.fromRGB(140, 142, 155)
					if it._thumbImg then it._thumbImg.ImageTransparency = 0.55 end
				end
			end
			refresh()
			cardRefreshers[idx] = refresh

			card.MouseButton1Click:Connect(function()
				if not it.buffer then return end -- capture-failed cards aren't selectable
				it.keep = not it.keep
				refresh()
				refreshIntro()
			end)
		end

		allBtn.MouseButton1Click:Connect(function()
			for _, it in items do if it.buffer then it.keep = true end end
			for _, r in cardRefreshers do r() end
			refreshIntro()
		end)
		noneBtn.MouseButton1Click:Connect(function()
			for _, it in items do it.keep = false end
			for _, r in cardRefreshers do r() end
			refreshIntro()
		end)

		-- actions (wording follows the chosen output: Save / Upload / Publish)
		local noun = actionNoun()
		local actions = ui.makeSection(noun, content, 2)
		local publishBtn = makeButton(noun .. " kept", actions, Color3.fromRGB(140, 100, 60))
		publishBtn.Size = UDim2.new(1, 0, 0, 38)
		publishBtn.TextSize = 15
		publishBtn.MouseButton1Click:Connect(runPublish)
		local backBtn = makeButton("Discard and start over", actions, Color3.fromRGB(70, 72, 85))
		backBtn.MouseButton1Click:Connect(function()
			clearItems()
			buildSetup()
		end)
	end

	-- ===== done / report stage =============================================
	buildDone = function()
		stage = "done"
		clearContent()
		local published, rejected, failed = {}, {}, {}
		for _, it in items do
			if not it.buffer then
				table.insert(rejected, it) -- capture failures count as "didn't work"
			elseif it.error then
				table.insert(failed, it)
			elseif it.published then
				table.insert(published, it)
			elseif it.keep then
				-- kept but never finished (e.g. the run was cancelled): treat as a
				-- failure so it shows up and can be retried.
				it.error = "not finished"
				table.insert(failed, it)
			else
				table.insert(rejected, it)
			end
		end

		local summary = ui.makeSection("Done", content, 1)
		local line = ui.makeLabel("", summary)
		line.TextWrapped = true
		line.Size = UDim2.new(1, 0, 0, 36)
		line.TextColor3 = Color3.fromRGB(200, 220, 200)
		line.Text = string.format(
			"%d done. %d set aside. %d failed.",
			#published, #rejected, #failed
		)
		local note = ui.makeLabel("Uploads can take a few minutes to clear moderation; some may be held by name or content.", summary)
		note.TextWrapped = true
		note.TextColor3 = Color3.fromRGB(150, 152, 165)
		note.Size = UDim2.new(1, 0, 0, 34)

		-- Copyable name = image id table (when uploading + the option is ticked).
		-- A read-only box the user copies into their own ModuleScript -- the plugin
		-- never creates or opens a script itself.
		if idModuleText then
			local idSec = ui.makeSection("Id table  (name = image id)", content, 2)
			local idHint = ui.makeLabel("Select all (Ctrl+A) and copy (Ctrl+C) into your own ModuleScript.", idSec)
			idHint.TextWrapped = true
			idHint.TextColor3 = Color3.fromRGB(150, 152, 165)
			idHint.TextSize = 11
			idHint.Size = UDim2.new(1, 0, 0, 28)
			local box = Instance.new("TextBox")
			box.BackgroundColor3 = Color3.fromRGB(30, 32, 39)
			box.BorderSizePixel = 0
			box.TextColor3 = Color3.fromRGB(225, 226, 235)
			box.Font = Enum.Font.Code
			box.TextSize = 12
			box.TextXAlignment = Enum.TextXAlignment.Left
			box.TextYAlignment = Enum.TextYAlignment.Top
			box.ClearTextOnFocus = false
			box.TextEditable = false
			box.MultiLine = true
			box.Text = idModuleText
			box.AutomaticSize = Enum.AutomaticSize.Y
			box.Size = UDim2.new(1, 0, 0, 0)
			corner(box, 4)
			local bp = Instance.new("UIPadding")
			bp.PaddingLeft = UDim.new(0, 8)
			bp.PaddingRight = UDim.new(0, 8)
			bp.PaddingTop = UDim.new(0, 6)
			bp.PaddingBottom = UDim.new(0, 6)
			bp.Parent = box
			box.Parent = idSec
		end

		-- helper to list a bucket with per-row actions
		local function listBucket(title: string, bucket: { any }, order: number, withRetry: boolean)
			if #bucket == 0 then return end
			local sec = ui.makeSection(title, content, order)
			for _, it in bucket do
				local row = Instance.new("Frame")
				row.BackgroundColor3 = Color3.fromRGB(35, 37, 45)
				row.BorderSizePixel = 0
				row.Size = UDim2.new(1, 0, 0, 38)
				corner(row, 4)
				row.Parent = sec
				local lbl = Instance.new("TextLabel")
				lbl.BackgroundTransparency = 1
				lbl.TextColor3 = Color3.fromRGB(225, 226, 235)
				lbl.Font = Enum.Font.Gotham
				lbl.TextSize = 12
				lbl.TextXAlignment = Enum.TextXAlignment.Left
				lbl.TextTruncate = Enum.TextTruncate.AtEnd
				lbl.Text = it.name .. (if it.error then "  (" .. it.error .. ")" elseif it.captureError then "  (capture failed)" else "")
				lbl.Size = UDim2.new(1, -90, 1, 0)
				lbl.Position = UDim2.new(0, 10, 0, 0)
				lbl.Parent = row
				local selBtn = makeButton("Select", row, Color3.fromRGB(60, 100, 130))
				selBtn.Size = UDim2.new(0, 76, 0, 26)
				selBtn.Position = UDim2.new(1, -82, 0.5, -13)
				selBtn.TextSize = 12
				selBtn.MouseButton1Click:Connect(function()
					if it.model and it.model.Parent then
						pcall(function() Selection:Set({ it.model }) end)
						setStatus("Selected '" .. it.name .. "' in Explorer. Capture it from the main window.")
					else
						setStatus("That model is no longer in the place.", true)
					end
				end)
			end
			if withRetry then
				local retry = makeButton("Retry these", sec, Color3.fromRGB(140, 100, 60))
				retry.MouseButton1Click:Connect(retryFailed)
			end
		end

		listBucket("Couldn't " .. string.lower(actionNoun()), failed, 3, true)
		listBucket("Didn't look good", rejected, 4, false)

		local actions = ui.makeSection("Next", content, 5)
		if #rejected > 0 then
			local recap = makeButton(string.format("Re-capture the %d that didn't look good", #rejected), actions, Color3.fromRGB(80, 110, 140))
			recap.TextSize = 12
			recap.MouseButton1Click:Connect(function()
				local models = {}
				for _, it in rejected do
					if it.model and it.model.Parent then table.insert(models, it.model) end
				end
				clearItems()
				if #models == 0 then
					buildSetup()
					setStatus("Those models are no longer in the place.", true)
					return
				end
				runCapture(models)
			end)
		end
		local newBtn = makeButton("New export", actions, Color3.fromRGB(70, 130, 90))
		newBtn.MouseButton1Click:Connect(function()
			clearItems()
			buildSetup()
		end)

		setStatus(string.format("Finished: %d done, %d failed, %d set aside.", #published, #failed, #rejected))
	end

	-- ===== setup stage ======================================================
	buildSetup = function()
		stage = "setup"
		clearContent()
		cancelRequested = false
		-- Reassigned by the Icon-names section below; the source handler calls it
		-- to refresh the live example when the model list changes.
		local refreshExample = function() end

		-- Uploader-required banner.
		if not uploader.isRunning() then
			local warn = ui.makeSection("Uploader required", content, 0)
			local w = ui.makeLabel("Mass Export needs the PixelForge Uploader running (it saves the files and does the upload).", warn)
			w.TextWrapped = true
			w.TextColor3 = Color3.fromRGB(235, 200, 140)
			w.Size = UDim2.new(1, 0, 0, 46)
			local openBtn = makeButton("How to start it", warn, Color3.fromRGB(120, 100, 60))
			openBtn.MouseButton1Click:Connect(function()
				if openHelper then openHelper() end
			end)
			local recheck = makeButton("I started it, re-check", warn, Color3.fromRGB(70, 100, 130))
			recheck.MouseButton1Click:Connect(buildSetup)
		end

		-- Source
		local srcSection = ui.makeSection("Models", content, 1)
		local srcLabel = ui.makeLabel("", srcSection)
		srcLabel.TextWrapped = true
		srcLabel.Size = UDim2.new(1, 0, 0, 32)
		local function refreshSource()
			if #sources == 0 then
				srcLabel.Text = "Select a folder of models (or some models) in Explorer, then click Refresh."
				srcLabel.TextColor3 = Color3.fromRGB(180, 180, 190)
			else
				srcLabel.Text = string.format("%d model%s ready to capture.", #sources, if #sources == 1 then "" else "s")
				srcLabel.TextColor3 = Color3.fromRGB(190, 220, 190)
			end
		end
		local refreshBtn = makeButton("Use Explorer selection", srcSection, Color3.fromRGB(70, 100, 130))
		refreshBtn.MouseButton1Click:Connect(function()
			sources = gatherTargets(Selection:Get())
			refreshSource()
			refreshExample()
			-- default the export name to a single selected folder's name
			local sel = Selection:Get()
			if exportNameBox and exportNameBox.Text == "" and #sel == 1 and not (sel[1]:IsA("Model") or sel[1]:IsA("BasePart")) then
				exportNameBox.Text = sel[1].Name
				exportNameValue = sel[1].Name
			end
		end)
		refreshSource()

		-- Export name
		local nameSection = ui.makeSection("Export name", content, 2)
		exportNameBox = Instance.new("TextBox")
		exportNameBox.BackgroundColor3 = Color3.fromRGB(35, 37, 45)
		exportNameBox.BorderSizePixel = 0
		exportNameBox.TextColor3 = Color3.fromRGB(240, 240, 240)
		exportNameBox.PlaceholderText = "e.g. World 1 Pets"
		exportNameBox.PlaceholderColor3 = Color3.fromRGB(120, 122, 135)
		exportNameBox.Font = Enum.Font.Gotham
		exportNameBox.TextSize = 13
		exportNameBox.Text = exportNameValue
		exportNameBox.ClearTextOnFocus = false
		exportNameBox.TextXAlignment = Enum.TextXAlignment.Left
		exportNameBox.Size = UDim2.new(1, 0, 0, 28)
		local nbPad = Instance.new("UIPadding")
		nbPad.PaddingLeft = UDim.new(0, 8)
		nbPad.PaddingRight = UDim.new(0, 8)
		nbPad.Parent = exportNameBox
		corner(exportNameBox, 4)
		exportNameBox.Parent = nameSection
		exportNameBox.FocusLost:Connect(function()
			exportNameValue = trim(exportNameBox.Text)
			exportNameBox.Text = exportNameValue
		end)
		local nameHint = ui.makeLabel("Names the local subfolder and the Library folder.", nameSection)
		nameHint.TextColor3 = Color3.fromRGB(140, 142, 155)
		nameHint.TextSize = 11

		-- Icon names: how each captured icon is named (asset name + filename +
		-- Library entry + id-module key all use it).
		local nameModeSection = ui.makeSection("Icon names", content, 3)
		local exampleLbl
		-- Custom-format row (revealed only in Custom mode).
		local customRow = Instance.new("Frame")
		customRow.BackgroundTransparency = 1
		customRow.Size = UDim2.new(1, 0, 0, 50)
		local fmtBox = makeTextBox(nameFormat, customRow, 220)
		fmtBox.Size = UDim2.new(1, 0, 0, 26)
		fmtBox.Font = Enum.Font.Code
		fmtBox.PlaceholderText = "{name}"
		local fmtPad = Instance.new("UIPadding")
		fmtPad.PaddingLeft = UDim.new(0, 8)
		fmtPad.PaddingRight = UDim.new(0, 8)
		fmtPad.Parent = fmtBox
		local tokensHint = ui.makeLabel("Tokens: {name} {parent} {index} {date}", customRow)
		tokensHint.Position = UDim2.new(0, 0, 0, 30)
		tokensHint.TextColor3 = Color3.fromRGB(140, 142, 155)
		tokensHint.TextSize = 11
		-- Live preview: update the example on every keystroke, not just on blur.
		fmtBox:GetPropertyChangedSignal("Text"):Connect(function()
			nameFormat = fmtBox.Text
			refreshExample()
		end)
		fmtBox.FocusLost:Connect(function()
			nameFormat = trim(fmtBox.Text)
			fmtBox.Text = nameFormat
			refreshExample()
		end)

		refreshExample = function()
			local sample = sources[1]
			if not exampleLbl then return end
			if sample then
				exampleLbl.Text = "Example: " .. iconNameFor(sample, 1)
			else
				exampleLbl.Text = "Pick models to preview a name."
			end
		end

		makeCycle(nameModeSection, {
			label = "Name each",
			options = { "Model name", "Parent", "Custom" },
			default = namingMode,
			onChange = function(v)
				namingMode = v
				customRow.Visible = (v == "Custom")
				refreshExample()
			end,
		})
		customRow.Visible = (namingMode == "Custom")
		customRow.Parent = nameModeSection
		exampleLbl = ui.makeLabel("", nameModeSection)
		exampleLbl.TextColor3 = Color3.fromRGB(150, 200, 160)
		exampleLbl.TextSize = 11
		refreshExample()

		-- Preset (required)
		local presetSection = ui.makeSection("Preset", content, 4)
		local plist = getPresets()
		if #plist == 0 then
			local none = ui.makeLabel("No presets yet. Open the main window's Presets tab and save one (it carries the framing, size, background and adjustments).", presetSection)
			none.TextWrapped = true
			none.TextColor3 = Color3.fromRGB(235, 200, 140)
			none.Size = UDim2.new(1, 0, 0, 46)
		else
			local names = {}
			for _, p in plist do table.insert(names, p.name) end
			if not presetName or not findPreset(presetName) then presetName = names[1] end
			makeCycle(presetSection, {
				label = "Use preset",
				options = names,
				default = presetName,
				onChange = function(v) presetName = v end,
			})
			local ph = ui.makeLabel("Every model is captured with this preset's look.", presetSection)
			ph.TextColor3 = Color3.fromRGB(140, 142, 155)
			ph.TextSize = 11
		end

		-- Output + module
		local outSection = ui.makeSection("Output", content, 5)
		makeCycle(outSection, {
			label = "Save / upload",
			options = OUTPUT_OPTIONS,
			default = outputMode,
			onChange = function(v)
				outputMode = v
				-- The id module needs uploaded ids, so it's only available when
				-- uploading. Disable (don't hide) it in save-only.
				if moduleCheck then moduleCheck.setEnabled(v ~= "Save locally") end
			end,
		})
		moduleCheck = makeCheckbox(outSection, "Show name = image id table", genModule, function(on)
			genModule = on
		end)
		moduleCheck.setEnabled(outputMode ~= "Save locally")
		local mh = ui.makeLabel("At the end, shows a copyable name = image id table to paste into your own ModuleScript. Needs uploading.", outSection)
		mh.TextWrapped = true
		mh.TextColor3 = Color3.fromRGB(140, 142, 155)
		mh.TextSize = 11
		mh.Size = UDim2.new(1, 0, 0, 30)

		-- Run
		local runSection = ui.makeSection("Capture", content, 6)
		local startBtn = makeButton("Capture all", runSection, Color3.fromRGB(80, 140, 90))
		startBtn.Size = UDim2.new(1, 0, 0, 40)
		startBtn.TextSize = 16
		startBtn.MouseButton1Click:Connect(function()
			if running then return end
			if not uploader.isRunning() then
				setStatus("Start the PixelForge Uploader first, then Capture all.", true)
				buildSetup()
				return
			end
			if #sources == 0 then
				setStatus("Pick models first: select them (or their folder) and click Use Explorer selection.", true)
				return
			end
			exportNameValue = trim(exportNameBox.Text)
			if exportNameValue == "" then
				setStatus("Give the export a name first.", true)
				return
			end
			if not presetName or not findPreset(presetName) then
				setStatus("Choose a preset first (save one in the main window's Presets tab).", true)
				return
			end
			clearItems()
			runCapture(sources)
		end)
		local runHint = ui.makeLabel("Each model is captured one at a time against a clean far-off backdrop, then you review before publishing.", runSection)
		runHint.TextWrapped = true
		runHint.TextColor3 = Color3.fromRGB(140, 142, 155)
		runHint.TextSize = 11
		runHint.Size = UDim2.new(1, 0, 0, 30)

		setStatus("Pick models, name the export, choose a preset, then Capture all.")
	end

	buildSetup()

	-- Called each time the widget is shown. While on the setup stage we rebuild
	-- it so the preset list + Uploader-running banner reflect the latest state
	-- (e.g. the user just saved their first preset, or started the Uploader).
	-- Non-destructive: the typed name, picked sources, and chosen preset persist
	-- in upvalues. We don't touch an in-progress capture/review/done stage.
	local function onShow()
		if stage == "setup" and not running then
			buildSetup()
		end
	end

	return { onClose = onClose, onShow = onShow, setStatus = setStatus, flashNotice = flashNotice }
end

return MassExportUI
