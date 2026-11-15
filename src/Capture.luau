--!nocheck
-- Capture pipeline: true-resolution screenshots, transparent matting, and
-- post-capture preview setup. Extracted from init.server.luau so the main
-- chunk stays under Luau's 200-local register limit.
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
local Presets = require(script.Parent.Presets)
local CaptureAppearance = require(script.Parent.CaptureAppearance)
local StudioLight = require(script.Parent.StudioLight)
local EffectsPipeline = require(script.Parent.EffectsPipeline)

local Capture = {}

-- Effects that smear pixels into their neighbours (so the white/black matte
-- pair no longer differs only by the background) or add their own glow. The
-- graded subject + clean-plate passes KEEP them for a WYSIWYG Studio look; they
-- are disabled only for the Retro white/black pair which decides alpha.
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
	local function visit(parent: Instance?)
		if not parent then return end
		for _, child in parent:GetChildren() do
			if DISABLE_EFFECT_CLASSES[child.ClassName] then
				table.insert(snap.effects, { effect = child, enabled = (child :: any).Enabled })
				;(child :: any).Enabled = false
			end
		end
	end
	visit(Lighting)
	-- Post effects parented to the camera render exactly like Lighting's.
	visit(Workspace.CurrentCamera)
	return snap
end

local function restoreLighting(snap: LightingSnapshot)
	for _, e in snap.effects do
		pcall(function() (e.effect :: any).Enabled = e.enabled end)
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
		elseif descendant:IsA("BasePart") then
			-- Neon glows through the engine's own bloom, so a Neon part BEYOND
			-- the radius above (which only fog would cover, and Atmosphere
			-- switches legacy fog off) still spills white onto the subject's
			-- edges in the colour pass. Hide every non-target one, any distance.
			if (descendant :: any).Material == Enum.Material.Neon
				and (descendant :: any).Transparency < 1
				and descendant ~= backdrop
				and descendant ~= model
				and not descendant:IsDescendantOf(model) then
				record(descendant, "Transparency")
				;(descendant :: any).Transparency = 1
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

-- Neon parts glow on their own (the engine blooms them even with every
-- BloomEffect disabled), so in the black/white matte pair that glow reads as a
-- soft partial-alpha ring around the part: a tinted halo, and outlines that
-- trace the ring instead of the model. Swap the subject's Neon to SmoothPlastic
-- for the matte pair only. The silhouette is identical and the final colour
-- still comes from the graded pass, where the part is still Neon.
local function flattenSubjectNeon(target: Instance): GeometrySnapshot
	local snap: GeometrySnapshot = { restorations = {} }
	local function visit(obj: Instance)
		if not obj:IsA("BasePart") then return end
		local okRead, material = pcall(function() return (obj :: any).Material end)
		if not okRead or material ~= Enum.Material.Neon then return end
		local okSet = pcall(function() (obj :: any).Material = Enum.Material.SmoothPlastic end)
		if okSet then
			table.insert(snap.restorations, { obj = obj, prop = "Material", value = material })
		end
	end
	visit(target)
	for _, descendant in target:GetDescendants() do
		visit(descendant)
	end
	return snap
end

-- Hide only the SUBJECT'S rendered pixels long enough to capture a graded
-- clean plate. Lights deliberately stay enabled: their contribution exists in
-- the subject pass and must also exist in the background plate for the two to
-- subtract exactly. This is separate from hideOtherGeometry (which hides the
-- surrounding scene for the whole capture).
--
-- The clean plate fixes coloured edge contamination under Atmosphere/colour
-- grading. Those effects can turn the nominally black fog into a spatially
-- varying blue/tinted background, so one average sampled from the frame corners
-- is not the background actually mixed into a silhouette pixel. Capturing the
-- same graded scene with only the subject invisible gives reverseBlend the exact
-- local background without ever removing the user's look from the colour pass.
local function hideSubjectVisuals(target: Instance): GeometrySnapshot
	local snap: GeometrySnapshot = { restorations = {} }

	-- Fully guarded because this is cleanup-sensitive scene state. Record a
	-- property only after the replacement was accepted, so every entry is safe
	-- for restore even when a class/property differs across Studio versions.
	local function set(obj: Instance, prop: string, value: any): boolean
		local okRead, current = pcall(function() return (obj :: any)[prop] end)
		if not okRead then return false end
		if current == value then return true end
		local okSet = pcall(function() (obj :: any)[prop] = value end)
		if okSet then
			table.insert(snap.restorations, { obj = obj, prop = prop, value = current })
		end
		return okSet
	end

	local function visit(obj: Instance)
		if obj:IsA("BasePart") or obj:IsA("Decal") or obj:IsA("Texture")
			or obj:IsA("ParticleEmitter") or obj:IsA("Beam") or obj:IsA("Trail")
			or obj:IsA("Fire") or obj:IsA("Smoke") or obj:IsA("Sparkles") then
			-- These renderers all expose a client-only LocalTransparencyModifier.
			-- It hides existing particles too (unlike Enabled=false), does not edit
			-- the user's authored transparency curves, and cannot replicate into
			-- the place while the screenshot is being taken.
			if not set(obj, "LocalTransparencyModifier", 1) then
				-- Compatibility fallback for an older engine missing the local
				-- modifier on a renderer. Every write is still snapshotted.
				if obj:IsA("BasePart") or obj:IsA("Decal") or obj:IsA("Texture") then
					set(obj, "Transparency", 1)
				elseif obj:IsA("ParticleEmitter") or obj:IsA("Beam") or obj:IsA("Trail") then
					set(obj, "Transparency", NumberSequence.new(1))
				else
					set(obj, "Enabled", false)
				end
			end
		elseif obj:IsA("SurfaceGui") or obj:IsA("BillboardGui") then
			set(obj, "Enabled", false)
		elseif obj:IsA("Highlight") or obj:IsA("ProximityPrompt") then
			set(obj, "Enabled", false)
		elseif obj:IsA("ForceField") or obj:IsA("Explosion") or obj:IsA("PVAdornment") then
			set(obj, "Visible", false)
		elseif obj:IsA("Humanoid") then
			-- Hide the engine-created name/health billboard while leaving the rig
			-- and all of its lighting-relevant descendants in place.
			set(obj, "DisplayDistanceType", Enum.HumanoidDisplayDistanceType.None)
		end
	end

	visit(target)
	for _, descendant in target:GetDescendants() do
		visit(descendant)
	end
	-- Some authored subject visuals live elsewhere in Workspace and point back
	-- with Adornee (Highlight, SelectionBox, and other PVAdornments).
	-- They are part of the graded subject look, so hide them from the clean plate
	-- too; otherwise they appear in both frames and are incorrectly subtracted.
	for _, candidate in Workspace:GetDescendants() do
		-- Prefilter before probing Adornee: large places can have hundreds of
		-- thousands of descendants, while only these renderer families matter.
		if (candidate:IsA("Highlight") or candidate:IsA("PVAdornment"))
			and candidate ~= target and not candidate:IsDescendantOf(target) then
			local okAdornee, adornee = pcall(function()
				return (candidate :: any).Adornee
			end)
			if okAdornee and typeof(adornee) == "Instance"
				and (adornee == target or adornee:IsDescendantOf(target)) then
				visit(candidate)
			end
		end
	end
	return snap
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
-- A backstop plane is parked far down the view as a belt-and-suspenders
-- surface to catch the fog colour (fog paints it flat regardless of depth).
-- Depth stays large so GI bounce onto the subject is negligible (the old near
-- coloured backdrop's bug) and still inside the engine's ~100k-stud far plane.
--
-- Engine frustum/distance culling uses Part.Size, not SpecialMesh bounds. A
-- 1-stud part at 20k+ studs is treated as a speck and dropped — especially
-- when the camera look sits on a world axis (typed yaw 90 / pitch 0) and
-- Studio edit quality is not max (the same axis-aligned yaw render-distance
-- bug PhotoBooth documented). Rotation-only skew does not move the part off
-- that axis, so it is not enough: give the part a max-size AABB, offset it
-- off the look axis (BACKSTOP_MARGIN swallows the shift), and keep a non-zero
-- mesh thickness so the visual is not a degenerate slab.
-- `setColor` swaps the background between black and white for the matte passes
-- with zero light change on the model.
local BACKSTOP_MIN_DEPTH = 20000
local BACKSTOP_MAX_DEPTH = 80000
local BACKSTOP_MARGIN = 4
local BACKSTOP_PART_EXTENT = 2048 -- engine Size cap; this AABB is what culling sees
local BACKSTOP_OFF_AXIS = 0.06 -- fraction of depth; well inside the 4x frustum margin
local BACKSTOP_SKEW = CFrame.Angles(math.rad(11), math.rad(7), math.rad(17))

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
	-- Culling uses this AABB. Size=1 + a huge SpecialMesh is the engine
	-- "visual bounds vs frustum bounds" mismatch: the speck is dropped
	-- while the mesh would have covered the view.
	part.Size = Vector3.new(BACKSTOP_PART_EXTENT, BACKSTOP_PART_EXTENT, BACKSTOP_PART_EXTENT)

	-- Parts cap at 2048 studs; a Brick SpecialMesh scales past the cap.
	-- Scale multiplies Size, so divide the frustum extent back out.
	local mesh = Instance.new("SpecialMesh")
	mesh.MeshType = Enum.MeshType.Brick
	mesh.Scale = Vector3.new(
		extent / BACKSTOP_PART_EXTENT,
		extent / BACKSTOP_PART_EXTENT,
		32 / BACKSTOP_PART_EXTENT
	)
	mesh.Parent = part

	-- Off-axis translation is the actual anti-cull: at yaw 90 / pitch 0 the
	-- look vector is a world axis, and a part parked exactly on that ray at
	-- extreme depth is what the quality-scaled render distance drops.
	part.CFrame = camCF
		* CFrame.new(depth * BACKSTOP_OFF_AXIS, depth * BACKSTOP_OFF_AXIS * 0.65, -depth)
		* BACKSTOP_SKEW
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

local MIN_OUTPUT_DIMENSION = Presets.MIN_OUTPUT_SIZE
local MAX_OUTPUT_DIMENSION = Presets.MAX_OUTPUT_SIZE
local MAX_SIMULATED_WIDTH = 7680
local MAX_SIMULATED_HEIGHT = 4320

local function clampOutputDimension(value: any): number
	if typeof(value) ~= "number" or value ~= value then
		return MIN_OUTPUT_DIMENSION
	end
	return math.clamp(math.floor(value + 0.5), MIN_OUTPUT_DIMENSION, MAX_OUTPUT_DIMENSION)
end

local function validateOutputDimension(value: any): number?
	if typeof(value) ~= "number" or value ~= value then return nil end
	local rounded = math.floor(value + 0.5)
	if math.abs(value - rounded) > 1e-6
		or rounded < MIN_OUTPUT_DIMENSION
		or rounded > MAX_OUTPUT_DIMENSION then
		return nil
	end
	return rounded
end

type SimulatorSettings = {
	orientation: any?,
	scalingMode: any?,
	resolution: Vector2?,
	pixelDensity: number?,
}

type CropReadPlan = {
	fullSize: Vector2,
	readOrigin: Vector2,
	readSize: Vector2,
	cropX: number,
	cropY: number,
	cropW: number,
	cropH: number,
}

-- Read each supported field before mutation. Orientation is included only for
-- Phone/Tablet devices; Studio rejects SetOrientationAsync on Desktop presets.
local function readSimulatorSettings(
	simulator: any,
	into: SimulatorSettings,
	includeOrientation: boolean
): SimulatorSettings
	if includeOrientation then
		into.orientation = simulator:GetOrientationAsync()
	end
	into.scalingMode = simulator:GetScalingModeAsync()
	-- Preserve the getter verbatim. Live Studio returns the SetResolution axes
	-- even while a phone is Portrait; swapping here corrupts restoration.
	into.resolution = simulator:GetResolutionAsync()
	into.pixelDensity = simulator:GetPixelDensityAsync()
	return into
end

-- Best-effort restoration is deliberately field-by-field: if Studio rejects
-- one setting, that must not prevent the remaining user state from returning.
local function writeSimulatorSettings(simulator: any, saved: SimulatorSettings?)
	if not saved then return end
	if saved.orientation then
		pcall(function() simulator:SetOrientationAsync(saved.orientation) end)
	end
	if saved.resolution then
		pcall(function()
			simulator:SetResolutionAsync(saved.resolution.X, saved.resolution.Y)
		end)
	end
	if saved.pixelDensity then
		pcall(function() simulator:SetPixelDensityAsync(saved.pixelDensity) end)
	end
	if saved.scalingMode then
		pcall(function() simulator:SetScalingModeAsync(saved.scalingMode) end)
	end
end

local function isBuiltInDesktop(info: any): boolean
	return type(info) == "table"
		and info.IsCustom == false
		and info.DeviceForm == Enum.DeviceForm.Desktop
end

-- Borrow an existing built-in desktop. Never create/update a device: custom
-- profiles persist to disk and would pollute the user's Device Simulator list.
local function findDesktopDevice(simulator: any): string?
	-- The standard 1080p desktop ID is stable and avoids enumerating every phone
	-- on the common path. Still validate it as built-in + Desktop before use.
	local okPreferred, preferredInfo = pcall(function()
		return simulator:GetDeviceInfoAsync("hd_1080")
	end)
	if okPreferred and isBuiltInDesktop(preferredInfo) then
		return "hd_1080"
	end

	local devices = simulator:GetDeviceListAsync()
	local bestId: string? = nil
	local bestPixels = -1
	for _, deviceId in devices do
		if type(deviceId) == "string" then
			local okInfo, info = pcall(function()
				return simulator:GetDeviceInfoAsync(deviceId)
			end)
			if okInfo and isBuiltInDesktop(info) then
				local normalizedId = string.lower(deviceId)
				local infoId = if type(info.DeviceId) == "string" then string.lower(info.DeviceId) else ""
				if normalizedId == "hd_1080" or infoId == "hd_1080" then
					return deviceId
				end
				local pixels = (tonumber(info.Width) or 0) * (tonumber(info.Height) or 0)
				if pixels > bestPixels then
					bestPixels = pixels
					bestId = deviceId
				end
			end
		end
	end
	return bestId
end

-- Temporarily increase the Studio viewport when the requested crop would be
-- enlarged, or switch an already-active FitToWindow simulator to physical
-- ActualResolution. The override keeps the live viewport aspect, so framing/
-- crop fractions stay WYSIWYG, and is capped to the Device Simulator API's
-- 7680x4320 limits. Any setup failure rolls back and returns nil; capture then
-- continues at the native framebuffer resolution.
local function beginHighResolutionSimulation(
	iconWidth: number,
	iconHeight: number,
	computeCrop: (number, number) -> (number, number, number, number)
): (() -> ())?
	local cam = Workspace.CurrentCamera
	if not cam then return nil end
	local viewport = cam.ViewportSize
	if viewport.X < 1 or viewport.Y < 1 then return nil end

	local _, _, cropW, cropH = computeCrop(viewport.X, viewport.Y)

	-- Camera.ViewportSize is LOGICAL while Device Simulator is in FitToWindow.
	-- For example, live Studio reported a 1920x1079 viewport but CaptureScreenshot
	-- returned only 811x456 physical pixels. Never use that logical size to skip
	-- the override: an active non-ActualResolution simulator must be borrowed at
	-- ActualResolution even when its advertised crop looks large enough.
	local okService, simulator = pcall(function()
		return game:GetService("StudioDeviceSimulatorService")
	end)
	local needsActualResolution = false
	if okService and simulator then
		pcall(function()
			local activeDevice = simulator:GetDeviceAsync()
			local scalingMode = simulator:GetScalingModeAsync()
			needsActualResolution = activeDevice ~= "default"
				and scalingMode ~= Enum.DeviceSimulatorScalingMode.ActualResolution
		end)
	end

	if cropW >= iconWidth and cropH >= iconHeight and not needsActualResolution then
		return nil -- the native/ActualResolution crop already has the requested pixels
	end

	local requiredScale = math.max(iconWidth / math.max(cropW, 1), iconHeight / math.max(cropH, 1))
	local maxScale = math.min(MAX_SIMULATED_WIDTH / viewport.X, MAX_SIMULATED_HEIGHT / viewport.Y)
	-- A FitToWindow session may need no geometric enlargement, but it still needs
	-- scale 1 at ActualResolution so CaptureScreenshot is not screen-resolution
	-- limited. Requests larger than the logical crop continue to scale normally.
	local scale = math.min(math.max(requiredScale, if needsActualResolution then 1 else 0), maxScale)
	if scale <= 1 and not needsActualResolution then
		return nil
	end

	-- Ceil both axes so, whenever the API caps permit it, the fractional crop is
	-- never one rounding pixel short of the requested output.
	local targetWidth = math.min(MAX_SIMULATED_WIDTH, math.ceil(viewport.X * scale))
	local targetHeight = math.min(MAX_SIMULATED_HEIGHT, math.ceil(viewport.Y * scale))

	if not okService or not simulator then return nil end

	local priorDevice: string? = nil
	local priorSettings: SimulatorSettings? = nil
	local borrowedSettings: SimulatorSettings? = nil
	local borrowedDevice: string? = nil
	local mutationStarted = false
	local restored = false

	local function restore()
		if restored or not mutationStarted or not priorDevice then return end
		restored = true
		if priorDevice == "default" then
			-- Put every setting supported by the borrowed Desktop back as found
			-- before stopping, rather than letting ActualResolution leak out.
			writeSimulatorSettings(simulator, borrowedSettings)
			pcall(function() simulator:StopSimulationAsync() end)
		else
			local switchedBack = pcall(function() simulator:SetDeviceAsync(priorDevice) end)
			if switchedBack then
				writeSimulatorSettings(simulator, priorSettings)
			else
				-- The prior profile may have been removed while capture yielded. Never
				-- leave PixelForge's borrowed Desktop simulation active in that case.
				pcall(function() simulator:StopSimulationAsync() end)
			end
		end
		-- Let Camera.ViewportSize/render targets settle before the HUD is shown or
		-- a native fallback screenshot is attempted.
		task.wait(0.2)
	end

	local ok, err = pcall(function()
		borrowedDevice = findDesktopDevice(simulator)
		if not borrowedDevice then error("no built-in Desktop preset is available") end

		priorDevice = simulator:GetDeviceAsync()
		if priorDevice ~= "default" then
			local priorInfo = simulator:GetDeviceInfoAsync(priorDevice)
			local canOrient = type(priorInfo) == "table"
				and (priorInfo.DeviceForm == Enum.DeviceForm.Phone
					or priorInfo.DeviceForm == Enum.DeviceForm.Tablet)
			priorSettings = readSimulatorSettings(simulator, {}, canOrient)
		end

		mutationStarted = true
		if priorDevice ~= borrowedDevice then
			simulator:SetDeviceAsync(borrowedDevice)
		end

		if priorDevice == "default" then
			borrowedSettings = {}
			-- Desktop presets reject SetOrientationAsync. Snapshot/restore only
			-- settings that the borrowed Desktop actually accepts.
			readSimulatorSettings(simulator, borrowedSettings, false)
		end

		simulator:SetScalingModeAsync(Enum.DeviceSimulatorScalingMode.ActualResolution)
		simulator:SetResolutionAsync(targetWidth, targetHeight)
		task.wait(0.35)
	end)

	if not ok then
		restore()
		warn("[PixelForge] High-resolution Device Simulator setup failed; using native capture: " .. tostring(err))
		return nil
	end

	return restore
end

-- Set once a high-resolution simulator capture leaks the background (see
-- CaptureMath.matteBackgroundLeaked). Studio's renderer on that PC cannot be
-- trusted at the borrowed resolution, so the rest of this Studio session
-- captures at the native framebuffer (upscaled) instead of retrying each time.
local simulatorUnreliable = false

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
	StudioLight.recover()

	-- Headless capture core. Assumes the camera is ALREADY framed on `target`
	-- (the single flow lets the user aim; the batch flow frames each model
	-- first). Runs the lighting/fog-background/white-black matte pipeline and
	-- returns the cropped RGBA buffer at opts.iconWidth × opts.iconHeight, or
	-- (nil, error). Writes no UI and mutates no shared state, so the
	-- single-capture flow and the batch flow both call it.
	-- opts: { iconWidth, iconHeight, backgroundMode, solidBg, sceneMode?,
	--         particleMode? = "As authored" | "Hidden" | "Upright sprites",
	--         studioLightEnabled?, studioLightAzimuth?, studioLightElevation?,
	--         studioLightStrength?, studioFillStrength?, studioLightShadows?,
	--         keepGlow? (opt-in graded Bloom/Neon glow as alpha),
	--         fitToSilhouette?, fitPadding? (Auto Fit: refine the crop to the
	--         real alpha silhouette; the third return value's `silhouette`
	--         reports the correction so the caller can match the camera),
	--         cropRect? = {cx, cy, w, h} } — cropRect is the HUD capture frame in
	-- NORMALIZED viewport fractions (IgnoreGuiInset=false space). Fractions are
	-- scale-free, so they map straight onto the screenshot even when the OS
	-- display scale makes the EditableImage larger than Camera.ViewportSize.
	-- Without cropRect the crop falls back to the centered aspect fit.
	local function captureOnce(target: Instance, opts: any, allowSimulator: boolean): (buffer?, string?, any?, boolean?)
		-- Final backend guard: UI/preset/workflow ingress also sanitises these,
		-- but headless callers must never allocate or silently relabel a buffer
		-- outside the supported contract.
		local iconWidth = validateOutputDimension(opts.iconWidth)
		local iconHeight = validateOutputDimension(opts.iconHeight)
		if not iconWidth or not iconHeight then
			return nil, "capture dimensions must be whole pixels from 16 to 4096"
		end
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
				local centerX = if typeof(cropRect.cx) == "number" then cropRect.cx else 0.5
				local centerY = if typeof(cropRect.cy) == "number" then cropRect.cy else 0.5
				local cx = math.clamp(centerX * srcW - cw / 2, 0, math.max(0, srcW - cw))
				local cy = math.clamp(centerY * srcH - ch / 2, 0, math.max(0, srcH - ch))
				return cx, cy, cw, ch
			end
			return CaptureMath.computeCrop(srcW, srcH, iconWidth, iconHeight)
		end

		-- Every borrowed scene resource registers its restore immediately. Cleanup
		-- runs in reverse acquisition order, and every closure is protected so one
		-- removed Instance cannot strand the camera, HUD, VFX, or user settings.
		local cleanupStack = {}
		local cleanupRan = false
		local function pushCleanup(fn: () -> ())
			table.insert(cleanupStack, fn)
		end
		local function runCleanup()
			if cleanupRan then return end
			cleanupRan = true
			for i = #cleanupStack, 1, -1 do
				local okCleanup, cleanupErr = pcall(cleanupStack[i])
				if not okCleanup then
					warn("[PixelForge] Capture cleanup step failed: " .. tostring(cleanupErr))
				end
			end
			table.clear(cleanupStack)
		end

		-- Scene (whole-view) capture takes the scene exactly as the user framed:
		-- no subject isolation, VFX policy, additive light, or matte lighting.
		local sceneMode = opts.sceneMode == true
		local snap: LightingSnapshot? = nil
		local fog: FogBackground? = nil
		local retroRestore: (() -> ())? = nil
		local capturedBuf: buffer? = nil
		local silhouetteInfo: any? = nil
		local geomSnap: GeometrySnapshot? = nil
		local subjectVisualSnap: GeometrySnapshot? = nil
		local cropPlan: CropReadPlan? = nil
		local usedSimulator = false
		local matteLeaked = false

		local setupOk, setupErr = pcall(function()
			local hadOverlay = overlayGui.Enabled
			overlayGui.Enabled = false
			pushCleanup(function() overlayGui.Enabled = hadOverlay end)

			local starterGui = game:GetService("StarterGui")
			local devOk, prevDevGui = pcall(function()
				local prev = starterGui.ShowDevelopmentGui
				starterGui.ShowDevelopmentGui = false
				return prev
			end)
			if devOk then
				pushCleanup(function() starterGui.ShowDevelopmentGui = prevDevGui end)
			end

			local prevSelection = Selection:Get()
			Selection:Set({})
			pushCleanup(function() Selection:Set(prevSelection) end)

			-- A stale additive rig is always plugin-owned, including before a
			-- Whole-view shot where it must not pollute the user's live scene.
			StudioLight.recover()
			if not sceneMode then
				-- Repair a prior interruption before applying this capture's policy.
				recoverStashedLighting()

				local appearanceRestore = CaptureAppearance.apply(target, opts)
				pushCleanup(appearanceRestore)

				local studioLightRestore = StudioLight.begin(target, opts)
				if studioLightRestore then pushCleanup(studioLightRestore) end

				local vfxSnap = freezeVFX()
				pushCleanup(function() restoreVFX(vfxSnap) end)
			end

			local simulatorRestore = if allowSimulator
				then beginHighResolutionSimulation(iconWidth, iconHeight, computeCrop)
				else nil
			if simulatorRestore then
				usedSimulator = true
				pushCleanup(simulatorRestore)
			end
		end)
		if not setupOk then
			runCleanup()
			return nil, tostring(setupErr)
		end

		-- Read only the integer bounding box around the requested crop. A one-pixel
		-- gutter preserves both taps of CaptureMath's fractional bilinear samples.
		-- The first frame freezes the plan; all matte/colour passes must use the
		-- identical source pixels or reverseBlend would compare misaligned buffers.
		local function grabCropRegion(): (buffer, CropReadPlan)
			local contentId = captureScreenshotSync()
			if not contentId then error("CaptureScreenshot returned nil") end
			local srcEdit = loadEditableFromContent(contentId)
			if not srcEdit then error("Failed to load capture into EditableImage") end
			-- Keep every operation after creation inside one protected region, then
			-- destroy unconditionally. Malformed headless crop data must not leak an
			-- EditableImage even if crop-plan arithmetic itself throws.
			local readOk, pixelsOrErr, planOrNil = pcall(function(): (buffer, CropReadPlan)
				local sz = srcEdit.Size
				-- Diagnostic for the HUD's "upscaled" badge: screenshots are OS-scale
				-- larger than Camera.ViewportSize on high-DPI displays, and this is
				-- the only place that true pixel size is observable.
				deps.state.lastCaptureSourceSize = sz

				if cropPlan then
					if sz ~= (cropPlan :: CropReadPlan).fullSize then
						error("Captured frames differ in size")
					end
				else
					local cropX, cropY, cropW, cropH = computeCrop(sz.X, sz.Y)
					local readX = math.max(0, math.floor(cropX) - 1)
					local readY = math.max(0, math.floor(cropY) - 1)
					local readRight = math.min(sz.X, math.ceil(cropX + cropW) + 1)
					local readBottom = math.min(sz.Y, math.ceil(cropY + cropH) + 1)
					local readW = math.max(1, readRight - readX)
					local readH = math.max(1, readBottom - readY)
					cropPlan = {
						fullSize = sz,
						readOrigin = Vector2.new(readX, readY),
						readSize = Vector2.new(readW, readH),
						cropX = cropX - readX,
						cropY = cropY - readY,
						cropW = cropW,
						cropH = cropH,
					}
				end

				local plan = cropPlan :: CropReadPlan
				return srcEdit:ReadPixelsBuffer(plan.readOrigin, plan.readSize), plan
			end)
			pcall(function() srcEdit:Destroy() end)
			if not readOk then
				error("Failed to read capture pixels: " .. tostring(pixelsOrErr))
			end
			return pixelsOrErr :: buffer, planOrNil :: CropReadPlan
		end
		local function cropToIcon(pixels: buffer, plan: CropReadPlan): buffer
			return CaptureMath.resizeAndCrop(
				pixels,
				plan.readSize.X,
				plan.readSize.Y,
				plan.cropX,
				plan.cropY,
				plan.cropW,
				plan.cropH,
				iconWidth,
				iconHeight
			)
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
				local pixels, plan = grabCropRegion()
				capturedBuf = cropToIcon(pixels, plan)
				forceOpaque(capturedBuf)
			elseif opts.backgroundMode == "Solid" then
				-- One shot against a fog background of the chosen colour, opaque.
				local cutoff = fogCutoff()
				fog = spawnFogBackground(cutoff)
				pushCleanup(function()
					if fog then (fog :: FogBackground).destroy(); fog = nil end
				end)
				;(fog :: FogBackground).setColor(opts.solidBg)
				geomSnap = hideOtherGeometry(target, (fog :: FogBackground).part, modelBoundingSphere, cutoff)
				pushCleanup(function()
					if geomSnap then restoreGeometry(geomSnap); geomSnap = nil end
				end)
				task.wait(0.1)
				local pixels, plan = grabCropRegion()
				capturedBuf = cropToIcon(pixels, plan)
				forceOpaque(capturedBuf)
			else
				-- Transparent: matte from a linear white/black fog pair, colour
				-- from a normally-lit "graded" on-black pass (see reverseBlend).
				local cutoff = fogCutoff()
				fog = spawnFogBackground(cutoff)
				pushCleanup(function()
					if fog then (fog :: FogBackground).destroy(); fog = nil end
				end)
				local f = fog :: FogBackground
				geomSnap = hideOtherGeometry(target, f.part, modelBoundingSphere, cutoff)
				pushCleanup(function()
					if geomSnap then restoreGeometry(geomSnap); geomSnap = nil end
				end)

				-- 1) Graded colour pass: user's real look, on black.
				f.setColor(Color3.new(0, 0, 0))
				task.wait(0.1)
				local gradedBuf, region = grabCropRegion()

				-- 2) Graded clean plate: same Atmosphere, colour effects,
				-- tonemapper, exposure, and lights, but with only the subject's
				-- rendered pixels hidden. This is the exact local background mixed
				-- into anti-aliased edge pixels in the colour pass.
				subjectVisualSnap = hideSubjectVisuals(target)
				pushCleanup(function()
					if subjectVisualSnap then
						restoreGeometry(subjectVisualSnap)
						subjectVisualSnap = nil
					end
				end)
				task.wait(0.05)
				local gradedBackgroundBuf = grabCropRegion()
				restoreGeometry(subjectVisualSnap :: GeometrySnapshot)
				subjectVisualSnap = nil
				task.wait(0.05)

				-- 3+4) Linear matte pair: only now disable smear/glow effects and
				-- force Retro. The two graded passes above therefore retain the exact
				-- Bloom/DOF/Blur/SunRays look visible in Studio.
				snap = neutralizeLighting()
				pushCleanup(function()
					if snap then restoreLighting(snap); snap = nil end
				end)
				retroRestore = applyRetroLighting()
				pushCleanup(function()
					if retroRestore then retroRestore(); retroRestore = nil end
				end)
				local neonSnap: GeometrySnapshot? = flattenSubjectNeon(target)
				pushCleanup(function()
					if neonSnap then restoreGeometry(neonSnap); neonSnap = nil end
				end)
				task.wait(0.1)
				local blackBuf = grabCropRegion()
				f.setColor(Color3.new(1, 1, 1))
				task.wait(0.05)
				local whiteBuf = grabCropRegion()

				-- The borrowed high-res simulator can fail to render the background
				-- swap on some GPUs; bail out so captureTarget retries natively.
				if usedSimulator and CaptureMath.matteBackgroundLeaked(
					whiteBuf, blackBuf, gradedBuf, gradedBackgroundBuf,
					region.readSize.X, region.readSize.Y
				) then
					matteLeaked = true
					return
				end

				-- Write back into gradedBuf: the extra clean plate replaces the old
				-- output allocation, so peak full-frame buffer count does not grow.
				local combined = CaptureMath.reverseBlend(
					whiteBuf,
					blackBuf,
					gradedBuf,
					region.readSize.X,
					region.readSize.Y,
					gradedBackgroundBuf,
					gradedBuf,
					opts.keepGlow == true
				)
				-- The white/black pair and clean plate are no longer needed after
				-- compositing. Drop their references before allocating the requested
				-- output, giving Luau a yield in which to reclaim large UHD ROIs.
				whiteBuf = nil
				blackBuf = nil
				gradedBackgroundBuf = nil
				task.wait()
				-- Auto Fit only: tighten/centre on the real silhouette (see
				-- CaptureMath.silhouetteCrop). Manual framing stays WYSIWYG.
				local fit = if opts.fitToSilhouette
					then CaptureMath.silhouetteCrop(
						combined, region.readSize.X, region.readSize.Y,
						region.cropX, region.cropY, region.cropW, region.cropH,
						iconWidth, iconHeight, (tonumber(opts.fitPadding) or 0) / 100
					)
					else nil
				if fit then
					silhouetteInfo = { dx = fit.dx, dy = fit.dy, zoom = fit.zoom, limited = fit.limited }
					capturedBuf = CaptureMath.resizeAndCrop(
						combined, region.readSize.X, region.readSize.Y,
						fit.x, fit.y, fit.w, fit.h, iconWidth, iconHeight, true
					)
				else
					capturedBuf = cropToIcon(combined, region)
				end
				-- `combined` aliases gradedBuf. Release both ROI references before the
				-- distance transform allocates its seed/score work buffers.
				combined = nil
				gradedBuf = nil
				task.wait()
				-- Flood edge colour into the transparent region so the engine's
				-- render-time downscale does not ring the icon with a halo.
				CaptureMath.bleedAlpha(capturedBuf, iconWidth, iconHeight)
			end
		end)

		runCleanup()

		if matteLeaked then
			return nil, "the high-resolution capture did not remove the background", nil, true
		end
		if not ok then
			return nil, tostring(err)
		end
		if not capturedBuf then
			return nil, "no pixel buffer produced"
		end
		return capturedBuf, nil, { silhouette = silhouetteInfo }
	end

	-- Public capture entry (single capture, Batch, agents). A leaked matte under
	-- the borrowed simulator retries once at native resolution and disables the
	-- simulator for the session; info.simulatorFallback tells the UI.
	local function captureTarget(target: Instance, opts: any): (buffer?, string?, any?)
		local buf, err, info, leaked = captureOnce(target, opts, not simulatorUnreliable)
		if leaked then
			simulatorUnreliable = true
			warn("[PixelForge] Studio's Device Simulator did not render the capture background at high resolution on this PC. Capturing at screen resolution for the rest of this session (make the capture frame bigger for sharper icons).")
			buf, err, info = captureOnce(target, opts, false)
			if info then info.simulatorFallback = true end
		end
		return buf, err, info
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
		state.iconWidth = clampOutputDimension(state.iconWidth)
		state.iconHeight = clampOutputDimension(state.iconHeight)

		local keepGlow = not sceneMode and state.keepGlow == true
		local captureOpts = {
			sceneMode = sceneMode,
			iconWidth = state.iconWidth,
			iconHeight = state.iconHeight,
			backgroundMode = state.backgroundMode,
			keyA = state.keyA,
			keyB = state.keyB,
			solidBg = state.solidBg,
			cropRect = state.cropRect,
			particleMode = state.particleMode,
			lightingMode = state.lightingMode,
			studioLightEnabled = state.studioLightEnabled,
			studioLightAzimuth = state.studioLightAzimuth,
			studioLightElevation = state.studioLightElevation,
			studioLightStrength = state.studioLightStrength,
			studioFillStrength = state.studioFillStrength,
			studioLightShadows = state.studioLightShadows,
			keepGlow = keepGlow,
			fitToSilhouette = not sceneMode and state.framingMode == "Auto",
			fitPadding = state.fitPadding,
		}
		local capturedBuf, err, info = captureTarget((model :: any), captureOpts)
		local simulatorFallback = info ~= nil and info.simulatorFallback == true

		-- Silhouette Fit: teach the live camera what the capture measured so the
		-- viewport frame matches the icon. When the refinement had to stop short
		-- to avoid upscaling, re-shoot once from the corrected camera so the
		-- tight framing is captured at full sharpness.
		local silhouette = info and info.silhouette
		if capturedBuf and silhouette and deps.onSilhouetteFit then
			local moved = deps.onSilhouetteFit(model, silhouette)
			if moved and silhouette.limited then
				task.wait(0.05)
				local retryBuf, _, retryInfo = captureTarget((model :: any), captureOpts)
				if retryBuf then
					capturedBuf = retryBuf
					local again = retryInfo and retryInfo.silhouette
					if again then deps.onSilhouetteFit(model, again) end
				end
			end
		end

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
		state.capturedKeptGlow = keepGlow

		-- EditableImage display surfaces are capped independently of the exact
		-- export buffer. A 4K capture stays immutable in originalBuffer/session;
		-- Studio only allocates a <=1024px settle surface and <=128px live surface.
		local DISPLAY_MAX = 1024
		local displayW, displayH = state.iconWidth, state.iconHeight
		local displayMaxDim = math.max(displayW, displayH)
		if displayMaxDim > DISPLAY_MAX then
			local s = DISPLAY_MAX / displayMaxDim
			displayW = math.max(1, math.floor(displayW * s + 0.5))
			displayH = math.max(1, math.floor(displayH * s + 0.5))
		end
		state.displayWidth = displayW
		state.displayHeight = displayH
		state.displayBuffer = CaptureMath.resizeAndCrop(
			capturedBuf, state.iconWidth, state.iconHeight,
			0, 0, state.iconWidth, state.iconHeight,
			displayW, displayH
		)

		local PREVIEW_MAX = 128
		local prevW, prevH = displayW, displayH
		local previewMaxDim = math.max(prevW, prevH)
		if previewMaxDim > PREVIEW_MAX then
			local s = PREVIEW_MAX / previewMaxDim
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
			state.fullEditableImage = AssetService:CreateEditableImage({ Size = Vector2.new(displayW, displayH) })
			state.fullEditableImage:WritePixelsBuffer(Vector2.zero, Vector2.new(displayW, displayH), state.displayBuffer)
		end)
		if not imgOk then
			setStatus("Could not build the preview image.", true)
			return
		end

		-- Through swapImage so every consumer of the live surface (dock preview,
		-- bound game UI) moves to the new shot together.
		if editor.swapImage then
			editor.swapImage(state.fullEditableImage)
		else
			previewImage.ImageContent = Content.fromObject(state.fullEditableImage)
		end
		if editor.refreshPreviewDisplay then editor.refreshPreviewDisplay() end

		editor.section.Visible = true
		if EffectsPipeline.hasEffects(state, state.capturedHasTransparency) then
			editor.applyEdits()
			if editor.swapImage then
				editor.swapImage(state.previewEditableImage)
			else
				previewImage.ImageContent = Content.fromObject(state.previewEditableImage)
			end
			editor.scheduleFullResRender()
		end

		uploadButton.AutoButtonColor = true
		uploadButton.TextTransparency = 0
		captureButton.Text = "Retake"
		if onCaptureReady then onCaptureReady() end
		if simulatorFallback then
			setStatus(string.format(
				"Captured %d×%d at screen resolution: Studio's high-res mode failed on this PC. Make the frame bigger for a sharper icon.",
				state.iconWidth, state.iconHeight
			))
		else
			setStatus(string.format("Captured %d×%d. Preview ready.", state.iconWidth, state.iconHeight))
		end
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
