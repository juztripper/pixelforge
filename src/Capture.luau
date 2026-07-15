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

-- Effects that smear pixels into their neighbours (so the white/black matte
-- pair no longer differs only by the background) or add their own glow. Disabled
-- for the duration of every model capture and restored after.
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

-- Names of the temporary instances we create, so a later session can find and
-- clean up anything an interrupted capture left behind.
local RETRO_NAME = "PixelForgeRetroGrading"
local FOG_NAME = "PixelForgeFogBackground"
local STASH_NAME = "PixelForgeLightingStash"

-- A hidden holder where we PARK (never orphan) the user's lighting instances
-- while a matte capture runs. The old code reparented them to `nil` and held
-- only a Lua reference -- if the capture errored or Studio closed before
-- restore, that reference was lost and the instance GC'd, so the user's
-- Atmosphere/ColorCorrection vanished PERMANENTLY. Parking them in a real
-- container (inert because it is not under Lighting) keeps them alive and
-- findable, so `recoverStashedLighting` puts them back on the next plugin load
-- even after a crash. Kept Archivable so a save mid-capture still persists them
-- (recovery then moves them home); we destroy the empty holder after each run.
local function getStash(): Instance
	local ss = game:GetService("ServerStorage")
	local stash = ss:FindFirstChild(STASH_NAME)
	if not stash then
		stash = Instance.new("Folder")
		stash.Name = STASH_NAME
		stash.Parent = ss
	end
	return stash
end

-- Run once at plugin load: undo anything a previously interrupted capture left
-- behind, so a crash/forced-close can never leave the user's scene altered.
local function recoverStashedLighting()
	pcall(function()
		local ss = game:GetService("ServerStorage")
		local stash = ss:FindFirstChild(STASH_NAME)
		if stash then
			for _, inst in stash:GetChildren() do
				pcall(function() (inst :: any).Parent = Lighting end)
			end
			pcall(function() stash:Destroy() end)
		end
	end)
	-- Our own temporary instances (Archivable=false, so normally never saved, but
	-- a live session that was interrupted can still hold them).
	for _, c in Lighting:GetChildren() do
		if c.Name == RETRO_NAME then pcall(function() c:Destroy() end) end
	end
	for _, c in Workspace:GetChildren() do
		if c.Name == FOG_NAME then pcall(function() c:Destroy() end) end
	end
end

-- Linearise the scene so the white/black matte math is exact, and remove every
-- source of colour that does not belong to the subject. The two-background solve
-- assumes a LINEAR composite (P = a*F + (1-a)*B); the modern filmic tonemapper
-- bends that curve, so we force the Retro (legacy, linear) tonemapper via a
-- temporary ColorGradingEffect, zero ExposureCompensation, and PARK any existing
-- ColorCorrection / ColorGrading / Atmosphere in the stash (each restored
-- after). Returns a single restore closure. **Used only for the two RETRO matte
-- passes, which decide ALPHA (coverage) -- the separate "graded" colour pass
-- runs with the user's real lighting + Atmosphere + their tonemapper untouched,
-- so the icon's colours match the viewport.** Atmosphere in particular is what
-- makes many scenes vivid; stripping it from the colour pass desaturated icons,
-- so it is parked here (matte only) instead. (Clouds are not touched: the close
-- fog cutoff already paints over them.)
local function applyRetroLighting(): () -> ()
	local restorers: { () -> () } = {}

	-- Park colour-affecting effects + Atmosphere (safe: never orphaned).
	local parked: { Instance } = {}
	for _, child in Lighting:GetChildren() do
		if child:IsA("ColorCorrectionEffect") or child:IsA("ColorGradingEffect") or child:IsA("Atmosphere") then
			parked[#parked + 1] = child
		end
	end
	if #parked > 0 then
		local stash = getStash()
		for _, inst in parked do
			(inst :: any).Parent = stash
		end
		table.insert(restorers, function()
			for _, inst in parked do
				pcall(function() (inst :: any).Parent = Lighting end)
			end
			pcall(function() stash:Destroy() end)
		end)
	end

	local prevExposure = Lighting.ExposureCompensation
	Lighting.ExposureCompensation = 0
	table.insert(restorers, function()
		pcall(function() Lighting.ExposureCompensation = prevExposure end)
	end)

	-- Force the legacy linear tonemapper. Guarded: on the rare client where
	-- ColorGradingEffect or the Retro preset is unavailable we just skip it
	-- (matte is slightly less exact, but capture still works) rather than abort.
	-- Archivable=false so a save mid-capture never persists our temp effect.
	local okRetro, retro = pcall(function()
		local effect = Instance.new("ColorGradingEffect")
		effect.Name = RETRO_NAME
		effect.Archivable = false
		effect.TonemapperPreset = Enum.TonemapperPreset.Retro
		effect.Parent = Lighting
		return effect
	end)
	if okRetro and retro then
		table.insert(restorers, function()
			pcall(function() retro:Destroy() end)
		end)
	end

	return function()
		-- Restore in reverse so the scene is rebuilt exactly as found.
		for i = #restorers, 1, -1 do
			restorers[i]()
		end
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

-- Hide visible geometry near the model (a baseplate, a wall, other props).
-- Fog erases the far background on its own, but anything inside the fog cutoff
-- that occludes OR sits beside the subject would otherwise render into the icon
-- and read as opaque (it looks the same against black and white fog), including
-- any shadow the model casts onto it. We hide EVERY non-model part nearer than
-- the cutoff -- a camera-centred sphere of radius `cutoff` -- not just a tube
-- between camera and model: the old midpoint sphere missed props sitting beside
-- the subject (a sibling lollipop next to the selected cart, etc.), which is the
-- "extra models sneak into the capture" bug. Everything past the cutoff is fog,
-- so this leaves only the model standing. `backdrop` is the fog plane, excluded.
local function hideOtherGeometry(model: Model, backdrop: Part, modelBoundingSphere, cutoff: number): GeometrySnapshot
	local snap: GeometrySnapshot = { restorations = {} }
	local function record(obj: Instance, prop: string)
		table.insert(snap.restorations, { obj = obj, prop = prop, value = (obj :: any)[prop] })
	end

	local cam = Workspace.CurrentCamera
	if not cam then return snap end

	local modelCenter, radius = modelBoundingSphere(model)
	local camPos = cam.CFrame.Position
	local searchCenter = camPos
	-- Cover the whole near scene up to the fog cutoff (fall back to the old
	-- distance-based estimate if no cutoff was supplied).
	local searchRadius = if cutoff and cutoff > 0
		then cutoff
		else (camPos - modelCenter).Magnitude * 0.5 + radius * 8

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

-- Fog-driven background. Instead of a near coloured Part (which GI-bounces its
-- colour onto matte faces and corrupts the matte), we paint the background with
-- FOG -- a screen-space effect that colours distance without lighting the
-- subject at all. Legacy fog also tints the skybox at infinity, so EVERYTHING
-- beyond the cutoff (far scenery, terrain, the sky) becomes the solid fog
-- colour; the subject sits inside the cutoff and renders crisp. `cutoff` is set
-- just behind the subject (see captureTarget) so in-scene props behind it are
-- erased too -- the job the old near backdrop did by physically occluding.
--
-- A backstop plane is parked deep down the view axis as a belt-and-suspenders
-- surface to catch the fog colour (fog paints it flat regardless of depth).
-- Nothing about it is magic: its depth scales with the fog cutoff, clamped far
-- enough away that inverse-square makes its GI light-bounce onto the subject
-- negligible (the whole reason the old near backdrop failed) yet safely inside
-- the engine's ~100k-stud far plane; its size is the view-frustum cross-section
-- at that depth with a wide margin; and it is skewed slightly off the world
-- axes, because an exactly axis-aligned mega-part at extreme depth can drop out
-- to distance-culling/precision quirks (the margin swallows the skew).
-- `setColor` swaps the background between black and white for the matte passes
-- with zero light change on the model.
local BACKSTOP_MIN_DEPTH = 20000
local BACKSTOP_MAX_DEPTH = 80000
local BACKSTOP_MARGIN = 4
-- Pitch tips the face normal off the world axes; roll de-aligns the edges. Both
-- are invisible behind the fog and tiny next to BACKSTOP_MARGIN.
local BACKSTOP_SKEW = CFrame.Angles(math.rad(0.5), 0, math.rad(7))

type FogBackground = {
	part: Part,
	setColor: (Color3) -> (),
	destroy: () -> (),
}

local function spawnFogBackground(cutoff: number): FogBackground
	local prevColor = Lighting.FogColor
	local prevStart = Lighting.FogStart
	local prevEnd = Lighting.FogEnd

	local cam = Workspace.CurrentCamera :: Camera
	local camCF = cam.CFrame

	-- Depth scales with the scene, clamped; keep at least 2x the cutoff so the
	-- backstop itself stays fogged (past MAX the fog-tinted sky covers anyway).
	local depth = math.max(math.clamp(cutoff * 4, BACKSTOP_MIN_DEPTH, BACKSTOP_MAX_DEPTH), cutoff * 2)

	-- Frustum cross-section at that depth. FieldOfView is vertical; aspect gives
	-- the horizontal, and the diagonal covers any camera roll.
	local viewport = cam.ViewportSize
	local aspect = if viewport.Y > 0 then viewport.X / viewport.Y else 16 / 9
	local halfV = math.tan(math.rad(cam.FieldOfView) * 0.5)
	local extent = 2 * BACKSTOP_MARGIN * depth * halfV * math.sqrt(1 + aspect * aspect)

	local part = Instance.new("Part")
	part.Name = FOG_NAME
	part.Archivable = false -- never persist our temp plane to the saved place
	part.Anchored = true
	part.CanCollide = false
	part.CanQuery = false
	part.CanTouch = false
	part.Locked = true
	part.CastShadow = false
	part.Material = Enum.Material.SmoothPlastic
	part.Color = Color3.new(0, 0, 0)
	part.Size = Vector3.one

	-- Parts cap at 2048 studs; a Brick SpecialMesh scales past the cap.
	local mesh = Instance.new("SpecialMesh")
	mesh.MeshType = Enum.MeshType.Brick
	mesh.Scale = Vector3.new(extent, extent, 0)
	mesh.Parent = part

	part.CFrame = camCF * CFrame.new(0, 0, -depth) * BACKSTOP_SKEW
	part.Parent = Workspace

	-- Hard cutoff (Start == End) just behind the subject: everything past it is
	-- pure fog colour, everything in front (the subject) is untouched.
	Lighting.FogStart = cutoff
	Lighting.FogEnd = cutoff
	Lighting.FogColor = part.Color

	local function setColor(color: Color3)
		part.Color = color
		Lighting.FogColor = color
	end

	local function destroy()
		pcall(function() part:Destroy() end)
		pcall(function()
			Lighting.FogColor = prevColor
			Lighting.FogStart = prevStart
			Lighting.FogEnd = prevEnd
		end)
	end

	return { part = part, setColor = setColor, destroy = destroy }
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

-- deps: state, CaptureMath, modelBoundingSphere,
--       getSelectedModel, setStatus, captureButton, uploadButton,
--       previewImage, overlayGui, editor,
--       readKeyA, readKeyB, readSolid
function Capture.create(deps)
	local state = deps.state
	local CaptureMath = deps.CaptureMath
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
	-- Optional UI hook: refresh action readiness/recovery controls once a valid
	-- capture and both preview images exist.
	local onCaptureReady = deps.onCaptureReady

	-- On load, repair anything a previously crashed/force-closed capture left in
	-- the scene (parked Atmosphere/ColorCorrection, stray fog plane or grading).
	recoverStashedLighting()

	-- Headless capture core. Assumes the camera is ALREADY framed on `target`
	-- (the single flow lets the user aim; the batch flow frames each model
	-- first). Runs the lighting/fog-background/white-black matte pipeline and
	-- returns the cropped RGBA buffer at opts.iconWidth × opts.iconHeight, or
	-- (nil, error). Writes no UI and mutates no shared state, so the
	-- single-capture flow and the batch flow both call it.
	-- opts: { iconWidth, iconHeight, backgroundMode, solidBg, sceneMode?,
	--         cropRect? = {cx, cy, w, h} } — cropRect is the HUD capture frame in
	-- NORMALIZED viewport fractions (IgnoreGuiInset=false space). Fractions are
	-- scale-free, so they map straight onto the screenshot even when the OS
	-- display scale makes the EditableImage larger than Camera.ViewportSize.
	-- Without cropRect the crop falls back to the centered aspect fit.
	local function captureTarget(target: Instance, opts: any): (buffer?, string?)
		local iconWidth, iconHeight = opts.iconWidth, opts.iconHeight
		local cropRect = opts.cropRect
		local function computeCrop(srcW: number, srcH: number): (number, number, number, number)
			if cropRect and typeof(cropRect.w) == "number" and typeof(cropRect.h) == "number"
				and cropRect.w > 0.005 and cropRect.h > 0.005 then
				local cw = math.min(cropRect.w, 1) * srcW
				local ch = math.min(cropRect.h, 1) * srcH
				-- Snap to the exact output aspect (centered on the rect) so the
				-- resample never stretches; the HUD keeps rect and W/H in sync,
				-- so this correction is sub-pixel in practice.
				local iconAR = iconWidth / iconHeight
				if cw / ch > iconAR then
					cw = ch * iconAR
				else
					ch = cw / iconAR
				end
				local cx = math.clamp((cropRect.cx or 0.5) * srcW - cw / 2, 0, math.max(0, srcW - cw))
				local cy = math.clamp((cropRect.cy or 0.5) * srcH - ch / 2, 0, math.max(0, srcH - ch))
				return cx, cy, cw, ch
			end
			return CaptureMath.computeCrop(srcW, srcH, iconWidth, iconHeight)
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
		-- it, so we do NOT neutralise lighting (bloom/DOF are part of the look),
		-- do NOT freeze VFX (a single screenshot, so nothing to line up), and use
		-- no background (the live view IS the icon).
		local sceneMode = opts.sceneMode == true
		-- Defensive: undo anything a prior interrupted capture left behind (a
		-- parked Atmosphere, a stray Retro grading or fog plane) before we touch
		-- the scene, so two capture cycles can never compound.
		if not sceneMode then
			recoverStashedLighting()
		end
		local snap = if sceneMode then nil else neutralizeLighting()
		local vfxSnap = if sceneMode then nil else freezeVFX()
		local fog: FogBackground? = nil
		local retroRestore: (() -> ())? = nil
		local capturedBuf: buffer? = nil
		local geomSnap: GeometrySnapshot? = nil

		-- Grab the current frame at full viewport resolution as an RGBA buffer.
		local function grabFullRes(): (buffer, Vector2)
			local contentId = captureScreenshotSync()
			if not contentId then error("CaptureScreenshot returned nil") end
			local srcEdit = loadEditableFromContent(contentId)
			if not srcEdit then error("Failed to load capture into EditableImage") end
			local sz = srcEdit.Size
			-- Diagnostic for the HUD's "upscaled" badge: screenshots are OS-scale
			-- larger than Camera.ViewportSize on high-DPI displays, and this is
			-- the only place that true pixel size is observable.
			deps.state.lastCaptureSourceSize = sz
			local pixels = srcEdit:ReadPixelsBuffer(Vector2.zero, sz)
			srcEdit:Destroy()
			return pixels, sz
		end
		local function cropToIcon(pixels: buffer, sz: Vector2): buffer
			local cropX, cropY, cropW, cropH = computeCrop(sz.X, sz.Y)
			return CaptureMath.resizeAndCrop(pixels, sz.X, sz.Y, cropX, cropY, cropW, cropH, iconWidth, iconHeight)
		end
		local function forceOpaque(buf: buffer)
			for i = 0, iconWidth * iconHeight - 1 do
				buffer.writeu8(buf, i * 4 + 3, 255)
			end
		end
		-- Fog cutoff distance: just past the subject's far side so the whole model
		-- is unfogged but anything behind it (props, terrain, sky) is erased.
		local function fogCutoff(): number
			local center, radius = modelBoundingSphere(target)
			local cam = Workspace.CurrentCamera
			local camDist = if cam then (cam.CFrame.Position - center).Magnitude else 0
			return camDist + radius + math.max(radius * 0.25, 2)
		end

		local ok, err = pcall(function()
			if sceneMode then
				-- Just grab the current view, crop to the icon aspect, opaque.
				task.wait(0.05)
				local pixels, sz = grabFullRes()
				capturedBuf = cropToIcon(pixels, sz)
				forceOpaque(capturedBuf)
			elseif opts.backgroundMode == "Solid" then
				-- One shot against a fog background of the chosen colour, opaque.
				local cutoff = fogCutoff()
				fog = spawnFogBackground(cutoff)
				;(fog :: FogBackground).setColor(opts.solidBg)
				geomSnap = hideOtherGeometry(target, (fog :: FogBackground).part, modelBoundingSphere, cutoff)
				task.wait(0.1)
				local pixels, sz = grabFullRes()
				capturedBuf = cropToIcon(pixels, sz)
				forceOpaque(capturedBuf)
			else
				-- Transparent: matte from a linear white/black fog pair, colour
				-- from a normally-lit "graded" on-black pass (see reverseBlend).
				local cutoff = fogCutoff()
				fog = spawnFogBackground(cutoff)
				local f = fog :: FogBackground
				geomSnap = hideOtherGeometry(target, f.part, modelBoundingSphere, cutoff)

				-- 1) Graded colour pass: user's real look, on black.
				f.setColor(Color3.new(0, 0, 0))
				task.wait(0.1)
				local gradedBuf, szG = grabFullRes()

				-- 2+3) Linear matte pair: force Retro tonemapper, shoot black & white.
				retroRestore = applyRetroLighting()
				task.wait(0.1)
				local blackBuf, szB = grabFullRes()
				f.setColor(Color3.new(1, 1, 1))
				task.wait(0.05)
				local whiteBuf, szW = grabFullRes()

				if szG ~= szB or szB ~= szW then
					error("Captured frames differ in size")
				end

				local combined = CaptureMath.reverseBlend(whiteBuf, blackBuf, gradedBuf, szB.X, szB.Y)
				capturedBuf = cropToIcon(combined, szB)
				-- Flood edge colour into the transparent region so the engine's
				-- render-time downscale does not ring the icon with a halo.
				CaptureMath.bleedAlpha(capturedBuf, iconWidth, iconHeight)
			end
		end)

		if retroRestore then retroRestore() end
		if fog then (fog :: FogBackground).destroy() end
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

	-- Re-entrancy guard. captureTarget mutates global scene state (spawns a fog
	-- background, retunes lighting, hides geometry, freezes VFX, clears
	-- Selection) and yields across several frames before restoring it. A second
	-- Capture click mid-run would interleave two snapshot/restore cycles,
	-- corrupting the shot and possibly leaving the scene altered. So ignore
	-- clicks while a capture is in flight.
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
		if model and not model:IsDescendantOf(Workspace) then
			setStatus("Move the selected Model or Part into Workspace so the camera can see it, then capture again.", true)
			return
		end
		if model and model:IsA("Model") and not model:FindFirstChildWhichIsA("BasePart", true) then
			setStatus("The selected Model has no Parts to frame. Add a BasePart or select a visible Part directly.", true)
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
			cropRect = state.cropRect,
		})

		captureButton.AutoButtonColor = true
		captureButton.Text = "Capture now"

		if not capturedBuf then
			setStatus("Capture failed: " .. tostring(err), true)
			return
		end

		state.originalWidth = state.iconWidth
		state.originalHeight = state.iconHeight
		state.originalBuffer = capturedBuf
		state.capturedName = if sceneMode then "Viewport Capture" else (model :: any).Name
		state.capturedHasTransparency = CaptureMath.hasTransparency(
			capturedBuf, state.iconWidth, state.iconHeight
		)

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
		if editor.refreshPreviewDisplay then editor.refreshPreviewDisplay() end

		editor.section.Visible = true
		local hasEdits = state.hueShift ~= 0 or state.saturation ~= 0
			or state.brightness ~= 0 or state.contrast ~= 0
			or state.outlineThickness > 0
			or state.chromaticEnabled
			or state.glowEnabled
			or state.shadowEnabled
		if hasEdits then
			editor.applyEdits()
			previewImage.ImageContent = Content.fromObject(state.previewEditableImage)
			editor.scheduleFullResRender()
		end

		uploadButton.AutoButtonColor = true
		uploadButton.TextTransparency = 0
		captureButton.Text = "Retake"
		if onCaptureReady then onCaptureReady() end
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
			captureButton.Text = "Capture now"
			setStatus("Capture error: " .. tostring(err), true)
		end
	end

	return { run = run, captureTarget = captureTarget }
end

return Capture
