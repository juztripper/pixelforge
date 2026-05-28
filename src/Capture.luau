--!nocheck
-- Capture pipeline: screenshot + chroma-key compositing + post-capture preview
-- setup. Extracted from init.server.luau so the main chunk stays under Luau's
-- 200-local register limit. Behaviour is intentionally identical to the
-- previous inline version; this is purely a structural refactor.
--
-- The module exposes a single factory `Capture.create(deps)` which returns
-- `{ run = function }`. All cross-cutting dependencies (state, services,
-- helpers, UI handles) are passed in via `deps` so the module has no hidden
-- coupling to the entry point.

local CaptureService = game:GetService("CaptureService")
local AssetService = game:GetService("AssetService")
local Selection = game:GetService("Selection")
local Lighting = game:GetService("Lighting")
local Workspace = game:GetService("Workspace")

local Capture = {}

-- Surgical: keep Sky (indirect ambient from skybox makes colors vivid), keep
-- Atmosphere (haze is mostly linear and applies equally to both captures),
-- keep ColorCorrection (linear-ish; brightness/contrast/tint are linear,
-- saturation is mildly non-linear but the matte tightening absorbs that
-- error). Disable only effects that break the two-pass math by smearing
-- pixels into their neighbors unevenly between the two captures.
local DISABLE_EFFECT_CLASSES = {
	BloomEffect = true,
	DepthOfFieldEffect = true,
	SunRaysEffect = true,
	BlurEffect = true,
}

type LightingSnapshot = {
	effects: { { effect: Instance, enabled: boolean } },
}
type GeometrySnapshot = { restorations: { { obj: any, prop: string, value: any } } }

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
local function hideOtherGeometry(model: Model, backdrop: Part, modelBoundingSphere): GeometrySnapshot
	local snap: GeometrySnapshot = { restorations = {} }
	local function record(obj: Instance, prop: string)
		table.insert(snap.restorations, { obj = obj, prop = prop, value = (obj :: any)[prop] })
	end

	local cam = Workspace.CurrentCamera
	if not cam then return snap end

	local modelCenter, radius = modelBoundingSphere(model)
	local camPos = cam.CFrame.Position
	local searchCenter = (camPos + modelCenter) / 2
	local searchRadius = (camPos - modelCenter).Magnitude * 0.5 + radius * 8

	local params = OverlapParams.new()
	params.MaxParts = 0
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

	-- SurfaceGuis / BillboardGuis render independently of part Transparency and
	-- may be parented anywhere via Adornee, so walk the whole Workspace tree
	-- once skipping descendants of the captured model.
	for _, descendant in Workspace:GetDescendants() do
		if (descendant:IsA("SurfaceGui") or descendant:IsA("BillboardGui")) and (descendant :: any).Enabled then
			if not descendant:IsDescendantOf(model) then
				record(descendant, "Enabled")
				;(descendant :: any).Enabled = false
			end
		end
	end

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

local function spawnBackdrop(model: Model, color: Color3, getFramingTarget, modelBoundingSphere): Part
	local cam = Workspace.CurrentCamera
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
	part.Material = Enum.Material.SmoothPlastic
	part.Color = color
	local size = math.max(radius * 20, backdropDist * 2)
	part.Size = Vector3.new(size, size, 0.2)
	part.CFrame = CFrame.lookAt(backdropCenter, lookFrom, Vector3.yAxis)
	part.Parent = Workspace
	return part
end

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

-- deps: state, CaptureMath, getFramingTarget, modelBoundingSphere,
--       getSelectedModel, setStatus, captureButton, uploadButton,
--       previewImage, overlayGui, editor,
--       readKeyA, readKeyB, readSolid
function Capture.create(deps)
	local state = deps.state
	local CaptureMath = deps.CaptureMath
	local getFramingTarget = deps.getFramingTarget
	local modelBoundingSphere = deps.modelBoundingSphere
	local getSelectedModel = deps.getSelectedModel
	local setStatus = deps.setStatus
	local captureButton = deps.captureButton
	local uploadButton = deps.uploadButton
	local previewImage = deps.previewImage
	local overlayGui = deps.overlayGui
	local editor = deps.editor
	local readKeyA = deps.readKeyA
	local readKeyB = deps.readKeyB
	local readSolid = deps.readSolid

	-- Headless capture core. Assumes the camera is ALREADY framed on `target`
	-- (the single flow lets the user aim; the batch flow frames each model
	-- first). Runs the lighting/backdrop/two-pass-chroma pipeline and returns the
	-- cropped RGBA buffer at opts.iconWidth × opts.iconHeight, or (nil, error).
	-- Writes no UI and mutates no shared state, so the single-capture flow and
	-- the batch flow both call it.
	-- opts: { iconWidth, iconHeight, backgroundMode, keyA, keyB, solidBg, frameValues? }
	-- `frameValues` (the batch flow's preset values) decides where the backdrop
	-- sits, matching how the camera was framed. nil falls back to the live state
	-- (the single-capture flow), preserving its behaviour exactly.
	local function captureTarget(target: Instance, opts: any): (buffer?, string?)
		local iconWidth, iconHeight = opts.iconWidth, opts.iconHeight
		local function computeCrop(srcW: number, srcH: number): (number, number, number, number)
			return CaptureMath.computeCrop(srcW, srcH, iconWidth, iconHeight)
		end
		-- Backdrop is centred on the same target the camera was framed on.
		local function framing(m: Instance)
			return getFramingTarget(m, opts.frameValues)
		end

		local hadOverlay = overlayGui.Enabled
		overlayGui.Enabled = false

		local starterGui = game:GetService("StarterGui")
		local prevDevGui: boolean? = nil
		pcall(function()
			prevDevGui = starterGui.ShowDevelopmentGui
			starterGui.ShowDevelopmentGui = false
		end)

		local prevSelection = Selection:Get()
		Selection:Set({})

		local snap = neutralizeLighting()
		local backdrop: Part? = nil
		local capturedBuf: buffer? = nil
		local geomSnap: GeometrySnapshot? = nil

		local ok, err = pcall(function()
			if opts.backgroundMode == "Solid" then
				backdrop = spawnBackdrop(target, opts.solidBg, framing, modelBoundingSphere)
				geomSnap = hideOtherGeometry(target, backdrop, modelBoundingSphere)
				task.wait(0.1)
				local contentId = captureScreenshotSync()
				if not contentId then error("CaptureScreenshot returned nil") end
				local srcEdit = loadEditableFromContent(contentId)
				if not srcEdit then error("Failed to load capture into EditableImage") end
				local sz = srcEdit.Size
				local pixels = srcEdit:ReadPixelsBuffer(Vector2.zero, sz)
				srcEdit:Destroy()
				local cropX, cropY, cropW, cropH = computeCrop(sz.X, sz.Y)
				local outBuf = CaptureMath.resizeAndCrop(pixels, sz.X, sz.Y, cropX, cropY, cropW, cropH, iconWidth, iconHeight)
				for i = 0, iconWidth * iconHeight - 1 do
					buffer.writeu8(outBuf, i * 4 + 3, 255)
				end
				capturedBuf = outBuf
			else
				backdrop = spawnBackdrop(target, opts.keyA, framing, modelBoundingSphere)
				geomSnap = hideOtherGeometry(target, backdrop, modelBoundingSphere)
				task.wait(0.1)
				local idA = captureScreenshotSync()
				if not idA then error("CaptureScreenshot A returned nil") end
				backdrop.Color = opts.keyB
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

				local sampledA = CaptureMath.sampleBackdropColor(bufA, sz.X, sz.Y)
				local sampledB = CaptureMath.sampleBackdropColor(bufB, sz.X, sz.Y)
				local combined = CaptureMath.extractAlpha(bufA, bufB, sz.X, sz.Y, sampledA, sampledB)
				local cropX, cropY, cropW, cropH = computeCrop(sz.X, sz.Y)
				capturedBuf = CaptureMath.resizeAndCrop(combined, sz.X, sz.Y, cropX, cropY, cropW, cropH, iconWidth, iconHeight)
			end
		end)

		if backdrop then backdrop:Destroy() end
		if geomSnap then restoreGeometry(geomSnap) end
		restoreLighting(snap)
		overlayGui.Enabled = hadOverlay
		Selection:Set(prevSelection)
		if prevDevGui ~= nil then
			pcall(function() starterGui.ShowDevelopmentGui = prevDevGui end)
		end

		if not ok then
			return nil, tostring(err)
		end
		if not capturedBuf then
			return nil, "no pixel buffer produced"
		end
		return capturedBuf, nil
	end

	local function run()
		local model = getSelectedModel()
		if not model then
			setStatus("Select a Model or Part first.", true)
			return
		end
		captureButton.AutoButtonColor = false
		captureButton.Text = "Capturing..."

		state.keyA = readKeyA()
		state.keyB = readKeyB()
		state.solidBg = readSolid()

		local capturedBuf, err = captureTarget(model, {
			iconWidth = state.iconWidth,
			iconHeight = state.iconHeight,
			backgroundMode = state.backgroundMode,
			keyA = state.keyA,
			keyB = state.keyB,
			solidBg = state.solidBg,
		})

		captureButton.AutoButtonColor = true
		captureButton.Text = "Capture"

		if not capturedBuf then
			setStatus("Capture failed: " .. tostring(err), true)
			return
		end

		state.originalWidth = state.iconWidth
		state.originalHeight = state.iconHeight
		state.originalBuffer = capturedBuf

		local PREVIEW_MAX = 128
		local prevW, prevH = state.iconWidth, state.iconHeight
		local maxDim = math.max(prevW, prevH)
		if maxDim > PREVIEW_MAX then
			local s = PREVIEW_MAX / maxDim
			prevW = math.max(1, math.floor(prevW * s + 0.5))
			prevH = math.max(1, math.floor(prevH * s + 0.5))
		end
		state.previewWidth = prevW
		state.previewHeight = prevH
		state.previewBuffer = CaptureMath.resizeAndCrop(
			capturedBuf, state.iconWidth, state.iconHeight,
			0, 0, state.iconWidth, state.iconHeight,
			prevW, prevH
		)

		if state.previewEditableImage then
			pcall(function() state.previewEditableImage:Destroy() end)
		end
		state.previewEditableImage = AssetService:CreateEditableImage({ Size = Vector2.new(prevW, prevH) })
		state.previewEditableImage:WritePixelsBuffer(Vector2.zero, Vector2.new(prevW, prevH), state.previewBuffer)

		if state.fullEditableImage then
			pcall(function() state.fullEditableImage:Destroy() end)
		end
		state.fullEditableImage = AssetService:CreateEditableImage({ Size = Vector2.new(state.iconWidth, state.iconHeight) })
		state.fullEditableImage:WritePixelsBuffer(Vector2.zero, Vector2.new(state.iconWidth, state.iconHeight), capturedBuf)

		previewImage.ImageContent = Content.fromObject(state.fullEditableImage)

		editor.section.Visible = true
		local hasEdits = state.hueShift ~= 0 or state.saturation ~= 0
			or state.brightness ~= 0 or state.contrast ~= 0
			or state.outlineThickness > 0
		if hasEdits then
			editor.applyEdits()
			previewImage.ImageContent = Content.fromObject(state.previewEditableImage)
			editor.scheduleFullResRender()
		end

		uploadButton.AutoButtonColor = true
		uploadButton.TextTransparency = 0
		setStatus(string.format("Captured %d×%d. Preview ready.", state.iconWidth, state.iconHeight))
	end

	return { run = run, captureTarget = captureTarget }
end

return Capture
