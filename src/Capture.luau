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
local RunService = game:GetService("RunService")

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

type VFXSnapshot = { restorations: { { obj: any, prop: string, value: any } } }

-- Freeze every animated effect in the scene by zeroing its time/speed for the
-- duration of the capture. The two-pass chroma math compares pass A and pass B
-- pixel-for-pixel; if a ParticleEmitter, Fire, Beam, etc. animates between the
-- two screenshots, that motion reads as a difference and the alpha solve treats
-- it as partial transparency, leaving noise/halos on and around the effect.
-- Freezing keeps VFX VISIBLE (we want effects in the icon) but STATIC so both
-- passes line up. This matters most during a playtest, where effects are
-- actively running. Restored immediately after capture.
local function freezeVFX(): VFXSnapshot
	local snap: VFXSnapshot = { restorations = {} }
	-- Fully guarded: reading/writing a property a given class does not expose
	-- (e.g. legacy effects without TimeScale) must never break capture, since
	-- freezeVFX runs outside the main capture pcall. Skip anything that errors.
	local function set(obj: Instance, prop: string, value: any)
		local okRead, cur = pcall(function() return (obj :: any)[prop] end)
		if not okRead then return end
		table.insert(snap.restorations, { obj = obj, prop = prop, value = cur })
		pcall(function() (obj :: any)[prop] = value end)
	end
	for _, d in Workspace:GetDescendants() do
		if d:IsA("ParticleEmitter") or d:IsA("Fire") or d:IsA("Smoke") or d:IsA("Sparkles") then
			set(d, "TimeScale", 0)
		elseif d:IsA("Beam") then
			-- Beams have no TimeScale; their scroll is driven by TextureSpeed.
			set(d, "TextureSpeed", 0)
		end
		-- Trails have no time/speed property to freeze; they follow part motion,
		-- which is already still in edit mode and held steady across the ~0.05s
		-- between passes during a playtest.
	end
	pcall(function()
		local terrain = Workspace:FindFirstChildOfClass("Terrain")
		if terrain then
			set(terrain, "WaterWaveSpeed", 0)
		end
	end)
	return snap
end

local function restoreVFX(snap: VFXSnapshot)
	for _, r in snap.restorations do
		pcall(function() (r.obj :: any)[r.prop] = r.value end)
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

	-- One walk over the whole Workspace tree for things the part-radius query
	-- above does not catch (GUIs adorned anywhere, and editor adornments that are
	-- not parts at all):
	--   * SurfaceGui/BillboardGui render independently of part Transparency and
	--     may be parented anywhere via Adornee. Hide those NOT part of the
	--     captured model (a label that belongs to the model itself stays).
	--   * Attachments/Bones with Visible=true draw an RGB axis gizmo that the
	--     editor screenshot picks up (the same way Selection does, which is why we
	--     clear it). Hide the gizmo -- Visible is only the editor handle, so this
	--     does not affect VFX, constraints, or skinning.
	-- We deliberately do NOT disable Light instances here: per the lighting
	-- policy we touch the user's lighting as little as possible, and a point/spot
	-- light only corrupts the two-pass matte via Atmosphere scattering (an edge
	-- case), so killing all lights would flatten more icons than it would fix.
	-- (The Studio View Selector gizmo, the round widget in the viewport's top
	-- corner, can also land in the shot but has no scriptable toggle: the user
	-- turns it off via View > View Selector. Noted in CLAUDE.md known issues.)
	for _, descendant in Workspace:GetDescendants() do
		if descendant:IsA("SurfaceGui") or descendant:IsA("BillboardGui") then
			if (descendant :: any).Enabled and not descendant:IsDescendantOf(model) then
				record(descendant, "Enabled")
				;(descendant :: any).Enabled = false
			end
		elseif descendant:IsA("Attachment") then
			if (descendant :: any).Visible then
				record(descendant, "Visible")
				;(descendant :: any).Visible = false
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
	-- Optional: called when the user tries to capture during a playtest (not
	-- supported; Roblox blocks reading the screen at runtime) so the entry point
	-- can explain the editor-only workflow.
	local onPlaytestBlocked = deps.onPlaytestBlocked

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

		-- Scene (whole-view) capture takes the scene exactly as the user framed
		-- it, so we do NOT neutralise lighting (bloom/DOF are part of the look)
		-- and do NOT freeze VFX (a single screenshot, so nothing to line up).
		local sceneMode = opts.sceneMode == true
		local snap = if sceneMode then nil else neutralizeLighting()
		local vfxSnap = if sceneMode then nil else freezeVFX()
		local backdrop: Part? = nil
		local capturedBuf: buffer? = nil
		local geomSnap: GeometrySnapshot? = nil

		local ok, err = pcall(function()
			if sceneMode then
				-- No subject, no backdrop, no chroma: just grab the current view,
				-- crop to the icon aspect, and force it fully opaque.
				task.wait(0.05)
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
			elseif opts.backgroundMode == "Solid" then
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
				-- Flood edge color into the transparent border so the engine's
				-- render-time downscale of the icon does not ring it with a dark
				-- halo (Solid mode is fully opaque, so it skips this).
				CaptureMath.bleedAlpha(capturedBuf, iconWidth, iconHeight)
			end
		end)

		if backdrop then backdrop:Destroy() end
		if geomSnap then restoreGeometry(geomSnap) end
		if vfxSnap then restoreVFX(vfxSnap) end
		if snap then restoreLighting(snap) end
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

	-- Re-entrancy guard. captureTarget mutates global scene state (spawns a
	-- backdrop, neutralises lighting, hides geometry, freezes VFX, clears
	-- Selection) and yields across several frames before restoring it. A second
	-- Capture click mid-run would interleave two snapshot/restore cycles and two
	-- backdrops, corrupting the shot and possibly leaving the scene altered. So
	-- ignore clicks while a capture is in flight.
	local capturing = false

	local function doRun()
		-- Capturing reads the rendered screen, which Roblox blocks at runtime
		-- (CreateEditableImageAsync rejects the screenshot's temporary texture).
		-- So capture is editor-only; explain the workflow instead of failing.
		if RunService:IsRunning() then
			if onPlaytestBlocked then onPlaytestBlocked() end
			setStatus("Capture runs in the editor, not during a playtest.", true)
			return
		end

		local sceneMode = state.captureSource == "Whole view"
		local model = if sceneMode then nil else getSelectedModel()
		if not sceneMode and not model then
			setStatus("Select a Model or Part first.", true)
			return
		end
		captureButton.AutoButtonColor = false
		captureButton.Text = "Capturing..."

		state.keyA = readKeyA()
		state.keyB = readKeyB()
		state.solidBg = readSolid()

		local capturedBuf, err = captureTarget((model :: any), {
			sceneMode = sceneMode,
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
		if state.fullEditableImage then
			pcall(function() state.fullEditableImage:Destroy() end)
		end

		-- Build the preview/full EditableImages defensively so an unexpected
		-- failure surfaces cleanly instead of erroring the whole handler.
		local imgOk = pcall(function()
			state.previewEditableImage = AssetService:CreateEditableImage({ Size = Vector2.new(prevW, prevH) })
			state.previewEditableImage:WritePixelsBuffer(Vector2.zero, Vector2.new(prevW, prevH), state.previewBuffer)
			state.fullEditableImage = AssetService:CreateEditableImage({ Size = Vector2.new(state.iconWidth, state.iconHeight) })
			state.fullEditableImage:WritePixelsBuffer(Vector2.zero, Vector2.new(state.iconWidth, state.iconHeight), capturedBuf)
		end)
		if not imgOk then
			setStatus("Could not build the preview image.", true)
			return
		end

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

	-- Wrapper enforcing the guard: a click while capturing is a no-op, and the
	-- flag is always cleared (even on an unexpected error) so capture never gets
	-- permanently stuck. The button is also reset so it never sticks on
	-- "Capturing..." after a failure.
	local function run()
		if capturing then return end
		capturing = true
		local ok, err = pcall(doRun)
		capturing = false
		if not ok then
			captureButton.AutoButtonColor = true
			captureButton.Text = "Capture"
			setStatus("Capture error: " .. tostring(err), true)
		end
	end

	return { run = run, captureTarget = captureTarget }
end

return Capture
