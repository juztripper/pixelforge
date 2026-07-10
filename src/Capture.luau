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
local CoreGui = game:GetService("CoreGui")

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

-- Crash safety for hidden geometry, mirroring the lighting stash: every
-- property hideOtherGeometry changes is also recorded in an attribute on the
-- instance itself (attributes persist in the place file), plus a marker on
-- Workspace while a capture is mid-flight. If Studio crashes/force-closes
-- between hide and restore, the next plugin load sees the marker and sweeps
-- the attributes back into the properties -- without this, a crash left the
-- user's scene saved with everything near the subject invisible.
local GEOM_ATTR_PREFIX = "PixelForgeRestore_"
local GEOM_ATTR_PATTERN = "^" .. GEOM_ATTR_PREFIX .. "(%w+)$"
local GEOM_MARKER = "PixelForgeCaptureInProgress"

local function recoverHiddenGeometry()
	local okMarker, marker = pcall(function() return Workspace:GetAttribute(GEOM_MARKER) end)
	if not okMarker or not marker then return end
	pcall(function()
		for _, d in Workspace:GetDescendants() do
			for name, value in d:GetAttributes() do
				local prop = string.match(name, GEOM_ATTR_PATTERN)
				if prop then
					pcall(function() (d :: any)[prop] = value end)
					pcall(function() d:SetAttribute(name, nil) end)
				end
			end
		end
		Workspace:SetAttribute(GEOM_MARKER, nil)
	end)
end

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
		local value = (obj :: any)[prop]
		table.insert(snap.restorations, { obj = obj, prop = prop, value = value })
		-- Crash safety: persist the original value on the instance itself so
		-- recoverHiddenGeometry can heal the scene after a crash (see above).
		local attrName = GEOM_ATTR_PREFIX .. prop
		pcall(function()
			if obj:GetAttribute(attrName) == nil then
				obj:SetAttribute(attrName, value)
			end
		end)
	end

	local cam = Workspace.CurrentCamera
	if not cam then return snap end
	pcall(function() Workspace:SetAttribute(GEOM_MARKER, true) end)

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
		-- One pcall for both: if the property restore throws, the attribute is
		-- deliberately KEPT so recoverHiddenGeometry can still heal it later.
		pcall(function()
			(r.obj :: any)[r.prop] = r.value
			r.obj:SetAttribute(GEOM_ATTR_PREFIX .. r.prop, nil)
		end)
	end
	pcall(function() Workspace:SetAttribute(GEOM_MARKER, nil) end)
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
-- A huge SmoothPlastic plane is still parked ~90k studs down the view axis as a
-- belt-and-suspenders surface to catch the fog colour. It is far enough that its
-- GI light-bounce onto the subject is negligible (the whole reason the old near
-- backdrop failed); fog renders it as flat colour regardless of distance.
-- `setColor` swaps the background between black and white for the matte passes
-- with zero light change on the model.
local FOG_DIST = 90000
local FOG_PLANE_SCALE = 1e9

type FogBackground = {
	part: Part,
	setColor: (Color3) -> (),
	destroy: () -> (),
}

local function spawnFogBackground(cutoff: number): FogBackground
	local prevColor = Lighting.FogColor
	local prevStart = Lighting.FogStart
	local prevEnd = Lighting.FogEnd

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

	local mesh = Instance.new("SpecialMesh")
	mesh.MeshType = Enum.MeshType.Brick
	mesh.Scale = Vector3.new(FOG_PLANE_SCALE, FOG_PLANE_SCALE, 0)
	mesh.Parent = part

	-- Park the plane far down the current view axis, facing the camera. The tiny
	-- angular nudge avoids a render-distance glitch when the plane is exactly
	-- axis-aligned (same workaround PhotoBooth uses).
	local cam = Workspace.CurrentCamera
	local camCF = cam.CFrame
	local nudge = CFrame.Angles(math.rad(0.01), math.rad(0.01), 0)
	part.CFrame = CFrame.new((camCF * Vector3.new(0, 0, -FOG_DIST))) * camCF.Rotation * nudge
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
--       previewImage, overlayGui, editor, readSolid
function Capture.create(deps)
	local state = deps.state
	local CaptureMath = deps.CaptureMath
	local modelBoundingSphere = deps.modelBoundingSphere
	local getSelectedModel = deps.getSelectedModel
	local getSelectedGui = deps.getSelectedGui
	local setStatus = deps.setStatus
	local captureButton = deps.captureButton
	local uploadButton = deps.uploadButton
	local previewImage = deps.previewImage
	local overlayGui = deps.overlayGui
	local editor = deps.editor
	local readSolid = deps.readSolid
	-- Optional: called when the user tries to capture during a playtest (not
	-- supported; Roblox blocks reading the screen at runtime) so the entry point
	-- can explain the editor-only workflow.
	local onPlaytestBlocked = deps.onPlaytestBlocked
	-- Optional UI hook: refresh action readiness/recovery controls once a valid
	-- capture and both preview images exist.
	local onCaptureReady = deps.onCaptureReady

	-- On load, repair anything a previously crashed/force-closed capture left in
	-- the scene (parked Atmosphere/ColorCorrection, stray fog plane or grading,
	-- geometry hidden mid-capture).
	recoverStashedLighting()
	recoverHiddenGeometry()

	-- Headless capture core. Assumes the camera is ALREADY framed on `target`
	-- (the single flow lets the user aim; the batch flow frames each model
	-- first). Runs the lighting/fog-background/white-black matte pipeline and
	-- returns the cropped RGBA buffer at opts.iconWidth × opts.iconHeight, or
	-- (nil, error). Writes no UI and mutates no shared state, so the
	-- single-capture flow and the batch flow both call it.
	-- opts: { iconWidth, iconHeight, backgroundMode, solidBg, sceneMode? }
	local function captureTarget(target: Instance, opts: any): (buffer?, string?)
		local iconWidth, iconHeight = opts.iconWidth, opts.iconHeight
		local function computeCrop(srcW: number, srcH: number): (number, number, number, number)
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
		-- no background (the live view IS the icon). UI capture renders a clone
		-- of a GuiObject over a full-screen backdrop, so it also skips all
		-- scene/lighting work.
		local sceneMode = opts.sceneMode == true
		local uiMode = opts.uiMode == true
		-- Defensive: undo anything a prior interrupted capture left behind (a
		-- parked Atmosphere, a stray Retro grading or fog plane) before we touch
		-- the scene, so two capture cycles can never compound.
		if not sceneMode and not uiMode then
			recoverStashedLighting()
			recoverHiddenGeometry()
		end
		local snap = if (sceneMode or uiMode) then nil else neutralizeLighting()
		local vfxSnap = if (sceneMode or uiMode) then nil else freezeVFX()
		local fog: FogBackground? = nil
		local retroRestore: (() -> ())? = nil
		local capturedBuf: buffer? = nil
		local geomSnap: GeometrySnapshot? = nil
		local uiCaptureGui: ScreenGui? = nil

		-- Grab the current frame at full viewport resolution as an RGBA buffer.
		local function grabFullRes(): (buffer, Vector2)
			local contentId = captureScreenshotSync()
			if not contentId then error("CaptureScreenshot returned nil") end
			local srcEdit = loadEditableFromContent(contentId)
			if not srcEdit then error("Failed to load capture into EditableImage") end
			local sz = srcEdit.Size
			-- Measure the OS display scale: CaptureScreenshot returns PHYSICAL
			-- pixels while Camera.ViewportSize is logical units, so on a 125/150%
			-- Windows display these differ. Our crop math is proportional and the
			-- output is resampled to the exact icon size, so nothing corrupts —
			-- this is recorded so the About panel can surface it (informational;
			-- scaled displays actually capture MORE source pixels).
			local cam = Workspace.CurrentCamera
			if cam and cam.ViewportSize.X > 0 then
				state.osScale = sz.X / cam.ViewportSize.X
			end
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
			if uiMode then
				-- UI capture with true per-pixel alpha: clone the GuiObject into
				-- an isolated ScreenGui in CoreGui over a full-screen backdrop,
				-- shoot it on white then black, and reverse-blend. UI rendering
				-- is linear, so the two-shot matte is exact and the on-black shot
				-- doubles as the colour source (background pedestal = true zero).
				local guiTarget = target :: GuiObject
				local gui = Instance.new("ScreenGui")
				gui.Name = "PixelForgeUICapture"
				-- false so coordinates match Camera.ViewportSize (same reason as
				-- the crop overlay); the uncovered topbar strip is cropped away.
				gui.IgnoreGuiInset = false
				gui.DisplayOrder = 2 ^ 30
				gui.ResetOnSpawn = false
				uiCaptureGui = gui

				local bgFrame = Instance.new("Frame")
				bgFrame.BorderSizePixel = 0
				bgFrame.Size = UDim2.fromScale(1, 1)
				bgFrame.BackgroundColor3 = Color3.new(1, 1, 1)
				bgFrame.Parent = gui

				-- Container pinned to the element's on-screen pixel size (scaled
				-- down uniformly if it exceeds the viewport), so scale-based
				-- children of the clone lay out exactly as they do live.
				local cam = Workspace.CurrentCamera
				local vp = if cam then cam.ViewportSize else Vector2.new(1920, 1080)
				local absSize = guiTarget.AbsoluteSize
				local fit = math.min(1, (vp.X - 40) / math.max(1, absSize.X), (vp.Y - 40) / math.max(1, absSize.Y))
				local cw0 = math.max(1, math.floor(absSize.X * fit + 0.5))
				local ch0 = math.max(1, math.floor(absSize.Y * fit + 0.5))
				local container = Instance.new("Frame")
				container.BackgroundTransparency = 1
				container.AnchorPoint = Vector2.new(0.5, 0.5)
				container.Position = UDim2.fromScale(0.5, 0.5)
				container.Size = UDim2.fromOffset(cw0, ch0)
				container.Parent = bgFrame

				local clone = guiTarget:Clone()
				-- Never run code from the cloned tree (a user's UI may carry
				-- LocalScripts; we only want the visuals).
				for _, d in clone:GetDescendants() do
					if d:IsA("LuaSourceContainer") then
						pcall(function() d:Destroy() end)
					end
				end
				clone.Visible = true
				clone.AnchorPoint = Vector2.new(0, 0)
				clone.Position = UDim2.fromScale(0, 0)
				clone.Size = UDim2.fromScale(1, 1)
				clone.Parent = container
				gui.Parent = CoreGui

				-- Give images/text inside the clone a beat to load.
				task.wait(0.2)
				local whiteBuf, szW = grabFullRes()
				bgFrame.BackgroundColor3 = Color3.new(0, 0, 0)
				task.wait(0.05)
				local blackBuf, szB = grabFullRes()
				if szW ~= szB then
					error("Captured frames differ in size")
				end

				-- Crop both shots to the container (viewport units -> physical
				-- pixels; the ratio also absorbs OS display scaling).
				local scaleX = szW.X / math.max(1, vp.X)
				local scaleY = szW.Y / math.max(1, vp.Y)
				local pad = 2
				local pos = container.AbsolutePosition
				local cx = math.max(0, math.floor((pos.X - pad) * scaleX))
				local cy = math.max(0, math.floor((pos.Y - pad) * scaleY))
				local cw = math.min(szW.X - cx, math.ceil((cw0 + pad * 2) * scaleX))
				local ch = math.min(szW.Y - cy, math.ceil((ch0 + pad * 2) * scaleY))
				local whiteCrop = CaptureMath.resizeAndCrop(whiteBuf, szW.X, szW.Y, cx, cy, cw, ch, cw, ch)
				local blackCrop = CaptureMath.resizeAndCrop(blackBuf, szB.X, szB.Y, cx, cy, cw, ch, cw, ch)

				local combined = CaptureMath.reverseBlend(whiteCrop, blackCrop, blackCrop, cw, ch)
				capturedBuf = cropToIcon(combined, Vector2.new(cw, ch))
				CaptureMath.bleedAlpha(capturedBuf, iconWidth, iconHeight)
			elseif sceneMode then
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

		if uiCaptureGui then pcall(function() (uiCaptureGui :: ScreenGui):Destroy() end) end
		if retroRestore then retroRestore() end
		if fog then (fog :: FogBackground).destroy() end
		if geomSnap then restoreGeometry(geomSnap) end
		if vfxSnap then restoreVFX(vfxSnap) end
		if snap then restoreLighting(snap) end
		overlayGui.Enabled = hadOverlay
		-- Guarded: the user can delete a previously-selected instance during the
		-- ~0.5s capture (Explorer stays interactive); a destroyed entry must not
		-- skip the ShowDevelopmentGui restore below.
		pcall(function() Selection:Set(prevSelection) end)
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

	-- Capture history: every successful capture is kept (buffer + dims + name +
	-- a small thumbnail) so Retake never destroys work — the strip on the
	-- Result tab restores any recent shot for A/B comparison. Buffers are
	-- immutable post-capture (edits render into copies), so entries share the
	-- live buffer with zero copying.
	local HISTORY_MAX = 5
	local function pushHistory(buf: buffer, w: number, h: number, name: string?)
		state.history = state.history or {}
		local entry: any = { buf = buf, w = w, h = h, name = name }
		pcall(function()
			local tw, th = w, h
			local m = math.max(tw, th)
			if m > 48 then
				local s = 48 / m
				tw = math.max(1, math.floor(tw * s + 0.5))
				th = math.max(1, math.floor(th * s + 0.5))
			end
			local thumbBuf = CaptureMath.resizeAndCrop(buf, w, h, 0, 0, w, h, tw, th)
			local img = AssetService:CreateEditableImage({ Size = Vector2.new(tw, th) })
			img:WritePixelsBuffer(Vector2.zero, Vector2.new(tw, th), thumbBuf)
			entry.thumbImage = img
			entry.thumbContent = Content.fromObject(img)
		end)
		table.insert(state.history, 1, entry)
		while #state.history > HISTORY_MAX do
			local dead = table.remove(state.history)
			if dead and dead.thumbImage then
				pcall(function() dead.thumbImage:Destroy() end)
			end
		end
		if editor.refreshHistory then editor.refreshHistory() end
	end

	-- Everything that happens to a freshly captured (or history-restored)
	-- buffer: bookkeeping, preview downsample, EditableImages, editor wiring.
	-- Shared by doRun and the history-restore path.
	local function adoptCapture(capturedBuf: buffer, capW: number, capH: number, statusText: string): boolean
		state.originalWidth = capW
		state.originalHeight = capH
		state.originalBuffer = capturedBuf

		local PREVIEW_MAX = 128
		local prevW, prevH = capW, capH
		local maxDim = math.max(prevW, prevH)
		if maxDim > PREVIEW_MAX then
			local s = PREVIEW_MAX / maxDim
			prevW = math.max(1, math.floor(prevW * s + 0.5))
			prevH = math.max(1, math.floor(prevH * s + 0.5))
		end
		state.previewWidth = prevW
		state.previewHeight = prevH
		state.previewBuffer = CaptureMath.resizeAndCrop(
			capturedBuf, capW, capH,
			0, 0, capW, capH,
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
			state.fullEditableImage = AssetService:CreateEditableImage({ Size = Vector2.new(capW, capH) })
			state.fullEditableImage:WritePixelsBuffer(Vector2.zero, Vector2.new(capW, capH), capturedBuf)
		end)
		if not imgOk then
			setStatus("Could not build the preview image.", true)
			return false
		end

		previewImage.ImageContent = Content.fromObject(state.fullEditableImage)
		if editor.refreshPreviewDisplay then editor.refreshPreviewDisplay() end

		editor.section.Visible = true
		local hasEdits = state.hueShift ~= 0 or state.saturation ~= 0
			or state.brightness ~= 0 or state.contrast ~= 0
			or state.outlineThickness > 0
			or (state.glowSize or 0) > 0
			or (state.shadowOffset or 0) > 0
			or (state.bgFill ~= nil and state.bgFill ~= "None")
		if hasEdits then
			editor.applyEdits()
			previewImage.ImageContent = Content.fromObject(state.previewEditableImage)
			editor.scheduleFullResRender()
		end

		uploadButton.AutoButtonColor = true
		uploadButton.TextTransparency = 0
		captureButton.Text = "Retake"
		if onCaptureReady then onCaptureReady() end
		setStatus(statusText)
		return true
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
		local uiMode = state.captureSource == "UI element"
		local model = if (sceneMode or uiMode) then nil else getSelectedModel()
		local guiTarget: GuiObject? = if uiMode and getSelectedGui then getSelectedGui() else nil
		if uiMode and not guiTarget then
			setStatus("Select a GuiObject (a Frame, ImageLabel, button...) in Explorer, then capture.", true)
			return
		end
		if not sceneMode and not uiMode and not model then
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

		state.solidBg = readSolid()

		-- Snapshot the dimensions for this run: the UI stays interactive during
		-- the multi-frame capture, and a size-preset click mid-flight would make
		-- the post-capture bookkeeping disagree with the returned buffer.
		local capW, capH = state.iconWidth, state.iconHeight
		-- Remember what was actually shot, so Upload/Save name the asset after
		-- the captured target even if the Explorer selection changes afterwards.
		state.capturedName = if guiTarget then guiTarget.Name elseif model then model.Name else nil

		local capturedBuf, err = captureTarget((model or guiTarget) :: any, {
			sceneMode = sceneMode,
			uiMode = uiMode,
			iconWidth = capW,
			iconHeight = capH,
			backgroundMode = state.backgroundMode,
			solidBg = state.solidBg,
		})

		captureButton.AutoButtonColor = true
		captureButton.Text = "Capture now"

		if not capturedBuf then
			setStatus("Capture failed: " .. tostring(err), true)
			return
		end

		pushHistory(capturedBuf, capW, capH, state.capturedName)
		adoptCapture(capturedBuf, capW, capH, string.format("Captured %d×%d. Preview ready.", capW, capH))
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

	-- adopt(entry): restore a history entry as the live capture (used by the
	-- Result tab's history strip). Entries come from state.history.
	local function adopt(entry: any)
		if capturing then return end
		state.capturedName = entry.name
		adoptCapture(entry.buf, entry.w, entry.h,
			string.format("Restored %d×%d from history.", entry.w, entry.h))
	end

	return { run = run, captureTarget = captureTarget, adopt = adopt }
end

return Capture
