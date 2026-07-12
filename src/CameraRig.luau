--!nocheck
-- CameraRig: the single owner of camera writes for the capture session.
-- All framing math (bounding spheres, orbit CFrame, geometry-projection fit,
-- camera->state inversion) extracted VERBATIM from init.server.luau; the
-- signs, clamps, margins and skip-conditions are hard-won, do not "improve".
--
-- The activeCameraTween interlock is PRIVATE to this module: every camera
-- tween (preset apply, frame-on-selection) registers here, the RenderStepped
-- camera-truth watcher pauses while one is flying, and a HUD gesture begin
-- cancels it via cancelTween(). No UI code lives here; rig-driven state
-- writes announce themselves through a subscriber list (pull-based: each
-- subscriber re-reads state).
--
-- Extracted from init.server.luau for the v2 remake (and to keep the entry
-- point's main chunk under Luau's 200-local register limit).

local Selection = game:GetService("Selection")
local Workspace = game:GetService("Workspace")
local TweenService = game:GetService("TweenService")
local RunService = game:GetService("RunService")

-- =====================================================================
-- Config (verbatim from init.server.luau)
-- =====================================================================

local FOV_MIN = 5 -- near-orthographic at very low FOV
local FOV_MAX = 90
-- < 1.0 = camera tighter than the bounding sphere fit (model fills the frame
-- more aggressively; corners of the bounding sphere may clip but most models
-- don't actually fill their bounding sphere so this looks fine for icons).
local FRAMING_MARGIN = 0.9
local CENTER_TWEEN_TIME = 0.45

local ORBIT_YAW_MIN, ORBIT_YAW_MAX = -180, 180
local ORBIT_PITCH_MIN, ORBIT_PITCH_MAX = -89, 89
-- The roll control has always reused the yaw range (full turn either way).
local ORBIT_ROLL_MIN, ORBIT_ROLL_MAX = ORBIT_YAW_MIN, ORBIT_YAW_MAX
local ORBIT_DISTANCE_MIN, ORBIT_DISTANCE_MAX = 0.3, 4.0
-- Pan range is a multiplier of the model's bounding-sphere radius, so it
-- scales sensibly across small/large models. ±2 lets the model travel ~two
-- radii off-center on screen.
local PAN_MIN, PAN_MAX = -2.0, 2.0

-- How much of the frame the fitted target should fill (1 = the visible geometry
-- exactly touches the edges). Kept just under 1 so anti-aliased edges don't clip.
local FIT_FILL = 0.98

local CameraRig = {}

-- Slider/flyout builders read their ranges from here instead of re-declaring.
CameraRig.RANGES = {
	fovMin = FOV_MIN,
	fovMax = FOV_MAX,
	yawMin = ORBIT_YAW_MIN,
	yawMax = ORBIT_YAW_MAX,
	pitchMin = ORBIT_PITCH_MIN,
	pitchMax = ORBIT_PITCH_MAX,
	rollMin = ORBIT_ROLL_MIN,
	rollMax = ORBIT_ROLL_MAX,
	distMin = ORBIT_DISTANCE_MIN,
	distMax = ORBIT_DISTANCE_MAX,
	panMin = PAN_MIN,
	panMax = PAN_MAX,
	framingMargin = FRAMING_MARGIN,
	centerTweenTime = CENTER_TWEEN_TIME,
	fitFill = FIT_FILL,
}

-- Starter framing recipes: { label, yaw, pitch, roll }. Ordinary camera values
-- that can be refined, saved, or batched.
CameraRig.RECIPES = {
	-- Roblox's conventional model/Part front faces -Z, so a front-facing
	-- camera sits on the -Z side (yaw 180), not at this orbit system's
	-- yaw-zero +Z position. Positive pitch places the camera above.
	{ "Front", 180, 0, 0 },
	{ "3/4", 145, 15, 0 },
	{ "Top", 180, 65, 0 },
	{ "Tilt", 150, 12, -8 },
}

-- deps: {
--   state,                       -- live plugin state table (fov/orbit*/pan*/centerMode/...)
--   isSessionActive: () -> boolean,  -- gates the camera-truth watcher (was widget.Enabled)
--   setStatus: (text: string, isError: boolean?) -> (),
-- }
function CameraRig.create(deps)
	local state = deps.state
	local isSessionActive = deps.isSessionActive
	local setStatus = deps.setStatus

	local rig = {}
	rig.RANGES = CameraRig.RANGES
	rig.RECIPES = CameraRig.RECIPES

	-- -----------------------------------------------------------------
	-- Subscribers: notified after ANY rig-driven state write. Pull-based
	-- (no payload); each callback re-reads state and resyncs its surface.
	-- -----------------------------------------------------------------
	local subscribers = {}

	local function notify()
		for _, cb in subscribers do
			pcall(cb)
		end
	end

	function rig.subscribe(cb: () -> ()): () -> ()
		table.insert(subscribers, cb)
		return function()
			local i = table.find(subscribers, cb)
			if i then table.remove(subscribers, i) end
		end
	end

	-- -----------------------------------------------------------------
	-- Target resolution + bounding math
	-- -----------------------------------------------------------------

	-- The capture target: a selected Model, or failing that a single BasePart
	-- (Part/MeshPart/etc.). A Model wins when both are selected. Despite the
	-- name, callers treat the result as an opaque target -- bounds/framing
	-- handle both.
	local function getSelectedModel(): Instance?
		local sel = Selection:Get()
		for _, inst in sel do
			if inst:IsA("Model") then
				return inst
			end
		end
		for _, inst in sel do
			if inst:IsA("BasePart") then
				return inst
			end
		end
		return nil
	end

	-- Full-model bounding sphere; used by backdrop sizing and geometry hiding
	-- which always need to cover the entire visible model.
	local function modelBoundingSphere(target: Instance): (Vector3, number)
		local center, size
		if target:IsA("Model") then
			local cf
			cf, size = target:GetBoundingBox()
			center = cf.Position
		else
			-- Single BasePart: its own CFrame + Size are the bounds.
			center, size = (target :: BasePart).Position, (target :: BasePart).Size
		end
		local r = math.sqrt(size.X * size.X + size.Y * size.Y + size.Z * size.Z) / 2
		return center, r
	end

	-- The framing target depends on state.centerMode. PrimaryPart / Custom both
	-- collapse to "Model" when their referenced part is unavailable, so the
	-- camera always has something sensible to look at.
	local function partBoundingSphere(p: BasePart): (Vector3, number)
		local s = p.Size
		return p.Position, math.sqrt(s.X * s.X + s.Y * s.Y + s.Z * s.Z) / 2
	end

	local function getFramingTarget(target: Instance, v: any?): (Vector3, number)
		-- `v` defaults to the live state; the batch flow passes a preset's values
		-- so each model is framed by the chosen preset instead of the live UI.
		v = v or state
		-- Custom re-targets a user-picked part, for Models and single parts alike.
		-- A preset's values carry no Instance ref (centerCustomPart is nil there),
		-- so Custom from a preset falls through to whole-model framing.
		if v.centerMode == "Custom" then
			local p = v.centerCustomPart
			if p and p.Parent then
				return partBoundingSphere(p)
			end
		end
		-- PrimaryPart only means something for a Model; for a single part it's moot.
		if target:IsA("Model") then
			if v.centerMode == "PrimaryPart" and target.PrimaryPart then
				return partBoundingSphere(target.PrimaryPart)
			end
			return modelBoundingSphere(target)
		end
		return partBoundingSphere(target :: BasePart)
	end

	-- -----------------------------------------------------------------
	-- Orbit camera math
	-- -----------------------------------------------------------------

	-- The one active camera tween. PRIVATE: gestures cancel it, the watcher
	-- pauses on it, and each new tween supersedes the previous one.
	local activeCameraTween: Tween? = nil

	local function cancelActiveTween()
		local tween = activeCameraTween
		if tween then
			activeCameraTween = nil
			tween:Cancel()
		end
	end

	local function orbitTargetCFrame(model: Model, v: any?): (CFrame, number, Vector3, number)
		v = v or state
		local center, radius = getFramingTarget(model, v)
		local fovRad = math.rad(v.fov)
		local autoDist = (radius * FRAMING_MARGIN) / math.tan(fovRad / 2)
		local dist = autoDist * v.orbitDistance
		local yaw = math.rad(v.orbitYaw)
		local pitch = math.rad(v.orbitPitch)
		local roll = math.rad(v.orbitRoll or 0)
		local cy, sy = math.cos(yaw), math.sin(yaw)
		local cp, sp = math.cos(pitch), math.sin(pitch)
		-- Offset from target: yaw rotates around +Y, pitch tilts up/down.
		-- At yaw=0/pitch=0 the camera sits on +Z, looking toward -Z (toward model).
		local offset = Vector3.new(cp * sy, sp, cp * cy) * dist
		local basePos = center + offset
		local baseCF = CFrame.lookAt(basePos, center, Vector3.yAxis) * CFrame.Angles(0, 0, roll)
		-- Pan slides both camera + target along the view's right/up axes by the
		-- same vector, so rotation is preserved.
		local shift = baseCF.RightVector * (v.panX * radius) + baseCF.UpVector * (v.panY * radius)
		return baseCF + shift, dist, center, radius
	end

	-- Frame tilt (deg) of the live camera measured against an upright frame with
	-- the same look direction. Returns nil at a (near-)vertical look, where the
	-- upright reference is undefined; callers keep their previous roll then.
	-- Shared by the deriveAngle fit and syncStateFromCamera so both camera->state
	-- inversions agree on roll.
	local function cameraRollDegrees(cam: Camera): number?
		local look = cam.CFrame.LookVector
		if math.abs(look:Dot(Vector3.yAxis)) >= 0.999 then return nil end
		local uprightCF = CFrame.lookAt(cam.CFrame.Position, cam.CFrame.Position + look, Vector3.yAxis)
		return math.clamp(math.deg(math.atan2(
			cam.CFrame.RightVector:Dot(uprightCF.UpVector),
			cam.CFrame.RightVector:Dot(uprightCF.RightVector)
		)), ORBIT_YAW_MIN, ORBIT_YAW_MAX)
	end

	-- World-space corners of the geometry that actually RENDERS for `target`,
	-- mirroring getFramingTarget's instance choice. We fit to these (the 8 corners
	-- of every visible BasePart) instead of Model:GetBoundingBox(), because that
	-- box is the oriented bounds and its corners jut into empty space around
	-- rounded or irregular models, pushing the camera back and leaving the
	-- visible model small.
	local function fitPoints(target: Instance, v: any): { Vector3 }
		local pts = {}
		local function addPart(p: BasePart)
			local s = p.Size / 2
			local cf = p.CFrame
			for sx = -1, 1, 2 do
				for sy = -1, 1, 2 do
					for sz = -1, 1, 2 do
						table.insert(pts, cf * Vector3.new(sx * s.X, sy * s.Y, sz * s.Z))
					end
				end
			end
		end
		if v.centerMode == "Custom" then
			local p = v.centerCustomPart
			if p and p.Parent then addPart(p); return pts end
		end
		if target:IsA("Model") then
			if v.centerMode == "PrimaryPart" and target.PrimaryPart then
				addPart(target.PrimaryPart); return pts
			end
			for _, d in target:GetDescendants() do
				if d:IsA("BasePart") and d.Transparency < 1 then addPart(d) end
			end
			if #pts == 0 then
				-- Nothing visible: fall back to the bounding box so we still frame it.
				local cf, size = target:GetBoundingBox()
				local hx, hy, hz = size.X / 2, size.Y / 2, size.Z / 2
				for sx = -1, 1, 2 do
					for sy = -1, 1, 2 do
						for sz = -1, 1, 2 do
							table.insert(pts, cf * Vector3.new(sx * hx, sy * hy, sz * hz))
						end
					end
				end
			end
			return pts
		end
		addPart(target :: BasePart)
		return pts
	end

	-- Solve for the orbit distance + pan that make `target` fill the capture area
	-- as tightly as possible at the CURRENT yaw/pitch/roll/fov (in `v`). Unlike the
	-- sphere framing in orbitTargetCFrame, this projects the target's visible
	-- geometry onto the view's right/up axes and fits that real 2D silhouette to
	-- the cropped icon rectangle, so long/flat/rounded models and non-square icons
	-- stop wasting space. Returns values in the same units the orbit sliders use
	-- (distance multiplier, panX, panY) so the result flows through preview,
	-- capture and presets unchanged. `vpAR` is the live viewport aspect
	-- (width/height); nil falls back to the icon aspect, which is exact whenever
	-- the icon is no wider than the viewport.
	local function computeFitOrbit(target: Instance, v: any?, vpAR: number?): (number, number, number)
		v = v or state
		local center, radius = getFramingTarget(target, v)
		local pts = fitPoints(target, v)

		-- View basis at this yaw/pitch/roll, same convention as orbitTargetCFrame.
		local yaw, pitch = math.rad(v.orbitYaw), math.rad(v.orbitPitch)
		local roll = math.rad(v.orbitRoll or 0)
		local cy, sy = math.cos(yaw), math.sin(yaw)
		local cp, sp = math.cos(pitch), math.sin(pitch)
		local offsetUnit = Vector3.new(cp * sy, sp, cp * cy)
		local lookCF = CFrame.lookAt(center + offsetUnit, center, Vector3.yAxis) * CFrame.Angles(0, 0, roll)
		local right, up, fwd = lookCF.RightVector, lookCF.UpVector, lookCF.LookVector

		-- Pass 1: lateral extent of the visible corners, to find the silhouette centre.
		local minR, maxR, minU, maxU = math.huge, -math.huge, math.huge, -math.huge
		for _, c in pts do
			local rel = c - center
			local pr, pu = rel:Dot(right), rel:Dot(up)
			if pr < minR then minR = pr end
			if pr > maxR then maxR = pr end
			if pu < minU then minU = pu end
			if pu > maxU then maxU = pu end
		end
		local cR, cU = (minR + maxR) / 2, (minU + maxU) / 2

		-- Angular half-extents of the FINAL (cropped) icon. When the HUD supplies
		-- v.cropRect (normalized capture-frame fractions), those ARE the crop
		-- fractions — the fit targets the actual on-screen rect. Otherwise fall
		-- back to the legacy centered aspect-fit derivation (Batch preset values
		-- carry no cropRect).
		local tanV = math.tan(math.rad(v.fov) / 2)
		local iconAR = v.iconWidth / v.iconHeight
		if not vpAR or vpAR <= 0 then vpAR = iconAR end
		local cropWfrac, cropHfrac
		local cr = v.cropRect
		if cr and typeof(cr.w) == "number" and typeof(cr.h) == "number" and cr.w > 0.005 and cr.h > 0.005 then
			cropWfrac, cropHfrac = math.min(cr.w, 1), math.min(cr.h, 1)
		elseif iconAR > vpAR then
			cropWfrac, cropHfrac = 1, vpAR / iconAR
		else
			cropWfrac, cropHfrac = iconAR / vpAR, 1
		end
		local tanHcrop = tanV * vpAR * cropWfrac
		local tanVcrop = tanV * cropHfrac

		-- Pass 2: smallest camera->centre distance that keeps every corner inside
		-- the frame, accounting for each corner's own depth (nearer corners loom
		-- larger).
		local need = radius * 0.05
		for _, c in pts do
			local rel = c - center
			local pr = rel:Dot(right) - cR
			local pu = rel:Dot(up) - cU
			local pz = rel:Dot(fwd) -- depth beyond the centre plane
			local dR = math.abs(pr) / (tanHcrop * FIT_FILL) - pz
			local dU = math.abs(pu) / (tanVcrop * FIT_FILL) - pz
			if dR > need then need = dR end
			if dU > need then need = dU end
		end

		local autoDist = (radius * FRAMING_MARGIN) / tanV
		local orbitDistance = math.clamp(need / autoDist, ORBIT_DISTANCE_MIN, ORBIT_DISTANCE_MAX)
		local panX = math.clamp(cR / radius, PAN_MIN, PAN_MAX)
		local panY = math.clamp(cU / radius, PAN_MIN, PAN_MAX)
		return orbitDistance, panX, panY
	end

	-- -----------------------------------------------------------------
	-- Camera writes
	-- -----------------------------------------------------------------

	-- Snap-apply orbit driven by state. Used while dragging the framing
	-- gestures. Puts the camera into Scriptable so Studio doesn't fight us.
	local function applyOrbit()
		local m = getSelectedModel()
		if not m then return end
		local cam = Workspace.CurrentCamera
		if not cam then return end
		local target = orbitTargetCFrame(m)
		if cam.CameraType ~= Enum.CameraType.Scriptable then
			cam.CameraType = Enum.CameraType.Scriptable
		end
		cam.CFrame = target
		cam.FieldOfView = state.fov
	end

	-- Start a camera tween toward `target`, superseding (cancelling) any tween
	-- already flying so two tweens never fight over the camera. The completion
	-- guard only clears the interlock if it still points at THIS tween.
	local function playCameraTween(cam: Camera, target: CFrame)
		cancelActiveTween()
		local tweenInfo = TweenInfo.new(CENTER_TWEEN_TIME, Enum.EasingStyle.Quart, Enum.EasingDirection.Out)
		local tween = TweenService:Create(cam, tweenInfo, { FieldOfView = state.fov, CFrame = target })
		activeCameraTween = tween
		tween.Completed:Connect(function()
			if activeCameraTween == tween then activeCameraTween = nil end
		end)
		tween:Play()
	end

	-- Tween the camera to an ABSOLUTE placement (whole-view scene presets).
	-- Routed through the same interlock so the watcher pauses and a later
	-- orbit tween supersedes it cleanly. state.fov must already hold the
	-- target FOV (playCameraTween tweens FieldOfView from state).
	local function tweenCameraTo(targetCFrame: CFrame)
		local cam = Workspace.CurrentCamera
		if not cam then return end
		cam.CameraType = Enum.CameraType.Scriptable
		playCameraTween(cam, targetCFrame)
	end

	-- Tweened variant for state changes the user expects to feel deliberate (e.g.
	-- applying a preset). Snapping there is jarring when the framing flips far.
	local function applyOrbitTweened(): boolean
		local m = getSelectedModel()
		if not m then return false end
		local cam = Workspace.CurrentCamera
		if not cam then return false end
		local target = orbitTargetCFrame(m)
		cam.CameraType = Enum.CameraType.Scriptable
		playCameraTween(cam, target)
		return true
	end

	-- deriveAngle = true adopts the CURRENT Studio camera's viewpoint (the side it
	-- looks from + its roll/FOV) into the orbit yaw/pitch/roll/fov before fitting,
	-- so an auto-fit on selection keeps where the user was already looking and just
	-- dollies/zooms to centre the model (the shortest, smoothest move). The Fit
	-- action passes nothing, so it keeps the user's chosen orbit angle untouched.
	local function frameCameraOnSelection(deriveAngle: boolean?)
		local m = getSelectedModel()
		if not m then
			setStatus("Select a Model or Part first.", true)
			return
		end
		local cam = Workspace.CurrentCamera
		if not cam then return end

		if deriveAngle then
			-- Orbit yaw/pitch that reproduce the direction the camera currently sits
			-- relative to the model, plus its roll/FOV. orbitTargetCFrame then
			-- re-centres on the model from that same direction and frame tilt.
			local center = getFramingTarget(m)
			local dir = cam.CFrame.Position - center
			if dir.Magnitude < 1e-3 then dir = Vector3.zAxis end
			dir = dir.Unit
			state.orbitYaw = math.clamp(math.deg(math.atan2(dir.X, dir.Z)), ORBIT_YAW_MIN, ORBIT_YAW_MAX)
			state.orbitPitch = math.clamp(math.deg(math.asin(math.clamp(dir.Y, -1, 1))), ORBIT_PITCH_MIN, ORBIT_PITCH_MAX)
			state.orbitRoll = cameraRollDegrees(cam) or state.orbitRoll
			state.fov = math.clamp(cam.FieldOfView, FOV_MIN, FOV_MAX)
		end

		-- Move the camera (distance + pan) so the whole model sits centred and
		-- nearly fills the frame. With deriveAngle the angle/FOV were just set from
		-- the live camera; without it, the user's chosen yaw/pitch/roll/FOV are left
		-- untouched.
		local vp = cam.ViewportSize
		local vpAR = (vp.X > 0 and vp.Y > 0) and (vp.X / vp.Y) or nil
		state.orbitDistance, state.panX, state.panY = computeFitOrbit(m, state, vpAR)

		local targetCFrame, distance, center, radius = orbitTargetCFrame(m)
		-- Fit is an explicit recovery/navigation command. Snap deterministically
		-- instead of leaving the newly computed target state behind a stale tween;
		-- the old behavior only became visible after the next mouse gesture
		-- cancelled that tween and applied this state.
		cancelActiveTween()
		local function commitFit()
			cam.CameraType = Enum.CameraType.Scriptable
			cam.CFrame = targetCFrame
			cam.Focus = CFrame.new(center)
			cam.FieldOfView = state.fov
		end
		commitFit()
		-- Studio can defer a CameraType/selection transition until the end of the
		-- current input frame. Reassert once on the scheduler boundary, but only
		-- if this is still the selected target, so a rapid third selection wins.
		task.defer(function()
			if Workspace.CurrentCamera == cam and getSelectedModel() == m then
				commitFit()
			end
		end)
		notify()
		setStatus(string.format("Framed '%s'  (radius=%.1f  dist=%.1f  fov=%d°)", m.Name, radius, distance, state.fov))
	end

	-- -----------------------------------------------------------------
	-- Camera truth: state mirrors the LIVE camera, never the other way round.
	-- The user can frame with Studio's own navigation (scroll/right-drag);
	-- these helpers invert orbitTargetCFrame so manual camera moves flow INTO
	-- state (flyout, presets, capture) instead of being overwritten by it.
	-- -----------------------------------------------------------------

	-- Derive orbit yaw/pitch/roll/fov/distance/pan from the live camera so every
	-- state-driven consumer matches exactly what is on screen. Never moves the
	-- camera. Values outside the control ranges clamp (the controls show their
	-- nearest representable value) but the camera is left alone, so capture stays
	-- what-you-see-is-what-you-get regardless.
	local function syncStateFromCamera(): boolean
		local m = getSelectedModel()
		local cam = Workspace.CurrentCamera
		if not m or not cam then return false end
		local center, radius = getFramingTarget(m, state)
		if radius <= 0 then return false end
		local look = cam.CFrame.LookVector
		-- Distance along the view axis to the model's centre plane. Pan shifts
		-- are perpendicular to the look vector, so they don't pollute this.
		local dist = (center - cam.CFrame.Position):Dot(look)
		if dist <= 1e-3 then return false end -- looking away from / inside the model

		-- orbitTargetCFrame places the camera at center + offsetUnit * dist.
		local offsetUnit = -look
		local fov = math.clamp(cam.FieldOfView, FOV_MIN, FOV_MAX)
		state.fov = fov
		state.orbitYaw = math.clamp(math.deg(math.atan2(offsetUnit.X, offsetUnit.Z)), ORBIT_YAW_MIN, ORBIT_YAW_MAX)
		state.orbitPitch = math.clamp(math.deg(math.asin(math.clamp(offsetUnit.Y, -1, 1))), ORBIT_PITCH_MIN, ORBIT_PITCH_MAX)
		state.orbitRoll = cameraRollDegrees(cam) or state.orbitRoll
		local autoDist = (radius * FRAMING_MARGIN) / math.tan(math.rad(fov) / 2)
		state.orbitDistance = math.clamp(dist / autoDist, ORBIT_DISTANCE_MIN, ORBIT_DISTANCE_MAX)
		-- Pan: the camera's displacement from the pure orbit position, measured
		-- on the view's right/up axes (the inverse of orbitTargetCFrame's shift).
		local shift = cam.CFrame.Position - center + look * dist
		state.panX = math.clamp(shift:Dot(cam.CFrame.RightVector) / radius, PAN_MIN, PAN_MAX)
		state.panY = math.clamp(shift:Dot(cam.CFrame.UpVector) / radius, PAN_MIN, PAN_MAX)

		notify()
		return true
	end

	-- Fit-or-adopt: the non-destructive replacement for blind auto-fit on
	-- selection. If the user is already looking at the model (its centre
	-- projects on screen), their framing wins and is adopted into state; only
	-- a genuinely off-screen selection moves the camera. The Fit action and
	-- the framing recipes still auto-fit explicitly.
	local function fitOrAdopt(m: Instance)
		local cam = Workspace.CurrentCamera
		if cam then
			local center, radius = getFramingTarget(m, state)
			local _, onScreen = cam:WorldToViewportPoint(center)
			-- "Already framed" needs more than the centre being on screen: a
			-- model that projects tiny (user hasn't framed it, it just happens
			-- to be visible in the distance) should still auto-fit. Compare its
			-- projected radius against the viewport height.
			local dist = (center - cam.CFrame.Position):Dot(cam.CFrame.LookVector)
			local frameFrac = 0
			if onScreen and dist > 1e-3 then
				frameFrac = radius / (dist * math.tan(math.rad(cam.FieldOfView) / 2))
			end
			if frameFrac >= 0.15 and syncStateFromCamera() then
				setStatus(string.format("Kept your framing of '%s' (Fit re-fits it).", m.Name))
				return
			end
		end
		frameCameraOnSelection(true)
	end

	-- -----------------------------------------------------------------
	-- Session camera memory (was editor.sessionCameraCFrame/Fov)
	-- -----------------------------------------------------------------

	local sessionCameraCFrame: CFrame? = nil
	local sessionCameraFov: number? = nil

	-- Preserve the live whole-view camera across a harmless session close.
	-- Selected-model framing already lives in state, so resuming reapplies it.
	local function rememberCamera()
		if state.captureSource ~= "Whole view" then return end
		local cam = Workspace.CurrentCamera
		if not cam then return end
		sessionCameraCFrame = cam.CFrame
		sessionCameraFov = cam.FieldOfView
	end

	-- Start over: drop the remembered whole-view camera so a fresh session
	-- can't resume into a stale placement.
	local function forgetCamera()
		sessionCameraCFrame = nil
		sessionCameraFov = nil
	end

	local function resumeCamera()
		local cam = Workspace.CurrentCamera
		if not cam then return end
		if state.captureSource == "Whole view" and sessionCameraCFrame then
			-- Reposition, then hand the camera straight back to Studio: Whole view
			-- is the free-camera workflow, and leaving it Scriptable here locks out
			-- right-drag/WASD until the user flips modes.
			cam.CFrame = sessionCameraCFrame
			cam.FieldOfView = sessionCameraFov or state.fov
			cam.CameraType = Enum.CameraType.Custom
		elseif state.captureSource == "Selected model" and getSelectedModel() then
			-- Reapply the framing the user left off with. The camera-sync watcher
			-- keeps state mirroring the live camera while the session is open, so
			-- this restores their last-seen framing (session close reverts the
			-- camera via the Studio snapshot; adopting THAT camera here would wipe
			-- the session).
			applyOrbit()
		end
		notify()
	end

	-- -----------------------------------------------------------------
	-- HUD gestures (the old overlay bindFraming hooks). Each: clamp to the
	-- same ranges the old hooks used, write state, applyOrbit, notify.
	-- -----------------------------------------------------------------

	-- nil when no model is framed (or not in Selected-model mode) -- the HUD
	-- uses this both as gesture scaling input and as the "is a target framed"
	-- test, same rule as the old overlay.
	function rig.getFrameInfo(): (number?, number?)
		if state.captureSource ~= "Selected model" then return nil end
		local m = getSelectedModel()
		if not m then return nil end
		local _, dist, _, radius = orbitTargetCFrame(m)
		return dist, radius
	end

	function rig.gestureOrbit(yaw: number, pitch: number)
		-- Yaw WRAPS instead of clamping so drag-orbit spins endlessly like
		-- Studio's own camera. Yaw only ever feeds sin/cos, so folding into
		-- [-180, 180) is exact — and keeps the flyout slider value in range.
		state.orbitYaw = (yaw + 180) % 360 - 180
		state.orbitPitch = math.clamp(pitch, ORBIT_PITCH_MIN, ORBIT_PITCH_MAX)
		applyOrbit()
		notify()
	end

	function rig.gesturePan(panX: number, panY: number)
		state.panX = math.clamp(panX, PAN_MIN, PAN_MAX)
		state.panY = math.clamp(panY, PAN_MIN, PAN_MAX)
		applyOrbit()
		notify()
	end

	function rig.gestureDistance(d: number)
		state.orbitDistance = math.clamp(d, ORBIT_DISTANCE_MIN, ORBIT_DISTANCE_MAX)
		applyOrbit()
		notify()
	end

	function rig.gestureFov(fov: number)
		state.fov = math.clamp(fov, FOV_MIN, FOV_MAX)
		applyOrbit()
		notify()
	end

	-- -----------------------------------------------------------------
	-- Camera-truth watcher: keep state live while the user navigates with
	-- Studio's own camera controls. Throttled; paused while one of our own
	-- tweens is flying so a preset/fit tween doesn't churn state mid-flight.
	-- Re-deriving after our own applyOrbit is a harmless no-op (state
	-- round-trips).
	-- -----------------------------------------------------------------

	local watcherConn: RBXScriptConnection? = nil

	function rig.startWatcher()
		if watcherConn then return end
		local sinceSync = 0
		local lastCF: CFrame? = nil
		local lastFov = -1
		watcherConn = RunService.RenderStepped:Connect(function(dt: number)
			sinceSync += dt
			if sinceSync < 0.2 then return end
			sinceSync = 0
			if not isSessionActive() then return end
			if state.captureSource ~= "Selected model" then return end
			if activeCameraTween then return end
			if RunService:IsRunning() then return end
			local cam = Workspace.CurrentCamera
			if not cam then return end
			if cam.CFrame == lastCF and cam.FieldOfView == lastFov then return end
			lastCF = cam.CFrame
			lastFov = cam.FieldOfView
			syncStateFromCamera()
		end)
	end

	function rig.destroy()
		if watcherConn then
			watcherConn:Disconnect()
			watcherConn = nil
		end
		cancelActiveTween()
		table.clear(subscribers)
	end

	-- -----------------------------------------------------------------
	-- Public surface
	-- -----------------------------------------------------------------

	rig.getSelectedModel = getSelectedModel
	rig.modelBoundingSphere = modelBoundingSphere
	rig.getFramingTarget = getFramingTarget
	rig.orbitTargetCFrame = orbitTargetCFrame
	rig.computeFitOrbit = computeFitOrbit
	rig.applyOrbit = applyOrbit
	rig.applyOrbitTweened = applyOrbitTweened
	rig.tweenCameraTo = tweenCameraTo
	rig.frameCameraOnSelection = frameCameraOnSelection
	rig.syncStateFromCamera = syncStateFromCamera
	rig.fitOrAdopt = fitOrAdopt
	rig.rememberCamera = rememberCamera
	rig.forgetCamera = forgetCamera
	rig.resumeCamera = resumeCamera
	rig.cancelTween = cancelActiveTween
	function rig.isTweening(): boolean
		return activeCameraTween ~= nil
	end

	return rig
end

return CameraRig
