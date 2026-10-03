--!nocheck
-- CameraRig: the single owner of camera writes for the capture session.
-- Owns bounding/orbit math, the exact geometry-projection Auto Fit, and
-- camera->state inversion. Automatic fit values are intentionally not limited
-- by manual slider ranges; change the pure FramingMath contract with tests.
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
local FramingMath = require(script.Parent.FramingMath)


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

-- Automatic Fit is mathematically tight. User-controlled breathing room comes
-- from state.fitPadding (0..20 percent), never a hidden hard-coded margin.
local FIT_FILL = 1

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

	local function appendBoundsCorners(points: { Vector3 }, cf: CFrame, size: Vector3)
		local half = size / 2
		for sx = -1, 1, 2 do
			for sy = -1, 1, 2 do
				for sz = -1, 1, 2 do
					table.insert(points, cf * Vector3.new(sx * half.X, sy * half.Y, sz * half.Z))
				end
			end
		end
	end

	local function targetBoundsCorners(target: Instance): { Vector3 }
		local points = {}
		if target:IsA("Model") then
			if target:FindFirstChildWhichIsA("BasePart", true) then
				local cf, size = target:GetBoundingBox()
				appendBoundsCorners(points, cf, size)
			end
		elseif target:IsA("BasePart") then
			appendBoundsCorners(points, target.CFrame, target.Size)
		end
		return points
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

	-- Pivot mode changes only the orbit origin. Its radius always encloses the
	-- complete target bounds around that origin, so PrimaryPart/Picked part can
	-- never redefine Fit to mean "crop everything except this one part".
	local function getFramingTarget(target: Instance, v: any?): (Vector3, number)
		-- `v` defaults to the live state; the batch flow passes a preset's values
		-- so each model is framed by the chosen preset instead of the live UI.
		v = v or state
		local center: Vector3? = nil
		-- Custom re-targets a user-picked part, for Models and single parts alike.
		-- A preset's values carry no Instance ref (centerCustomPart is nil there),
		-- so Custom from a preset falls through to whole-model framing.
		if v.centerMode == "Custom" then
			local p = v.centerCustomPart
			if p and p.Parent and p:IsA("BasePart") then
				center = p.Position
			end
		end
		-- PrimaryPart only means something for a Model; for a single part it's moot.
		if not center and target:IsA("Model") then
			if v.centerMode == "PrimaryPart" and target.PrimaryPart then
				center = target.PrimaryPart.Position
			else
				local cf = target:GetBoundingBox()
				center = cf.Position
			end
		end
		if not center then
			center = (target :: BasePart).Position
		end

		local radius = 0
		for _, corner in targetBoundsCorners(target) do
			radius = math.max(radius, (corner - center).Magnitude)
		end
		-- Empty Models are rejected by Fit; keep state inspection finite here.
		return center, math.max(radius, 1e-6)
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

	-- World-space corners of every BasePart in the complete target. Pivot mode
	-- never narrows this set: every mode fits the same geometry and differs only
	-- in the point the camera orbits around. These are conservative render-safe
	-- OBBs. Roblox exposes no render-triangle silhouette without reading/building
	-- mesh data, and collision proxies are not guaranteed to match rendered art.
	local function fitPoints(target: Instance): { Vector3 }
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
		if target:IsA("Model") then
			for _, d in target:GetDescendants() do
				if d:IsA("BasePart") then addPart(d) end
			end
		else
			addPart(target :: BasePart)
		end
		return pts
	end

	-- Solve a perspective-tight contain fit at the current yaw/pitch/roll/FOV.
	-- FramingMath consumes camera-basis coordinates and the actual asymmetric
	-- capture frustum, including the HUD's off-centre crop and user padding.
	local function resolvedViewportAspect(vpAR: number?, v: any): number
		if typeof(vpAR) == "number" and vpAR > 0 then return vpAR end
		local cam = Workspace.CurrentCamera
		if cam then
			local vp = cam.ViewportSize
			if vp.X > 0 and vp.Y > 0 then return vp.X / vp.Y end
		end
		local width = tonumber(v.iconWidth) or 1
		local height = tonumber(v.iconHeight) or 1
		return if width > 0 and height > 0 then width / height else 1
	end

	local function currentNearPlane(): number
		local nearPlane = 0.01
		local cam = Workspace.CurrentCamera
		if cam then
			local ok, value = pcall(function() return (cam :: any).NearPlaneZ end)
			if ok and typeof(value) == "number" then
				nearPlane = math.max(math.abs(value), 0.001)
			end
		end
		return nearPlane
	end

	local function computeFitSolution(target: Instance, v: any?, vpAR: number?): (any?, string?)
		v = v or state
		local center, radius = getFramingTarget(target, v)
		local points = fitPoints(target)
		if #points == 0 then return nil, "The selected target has no BasePart geometry to fit." end

		-- Same basis convention as orbitTargetCFrame. Roll rotates right/up before
		-- projection, so a tilted model is fitted by its tilted screen silhouette.
		local yaw = math.rad(tonumber(v.orbitYaw) or 0)
		local pitch = math.rad(tonumber(v.orbitPitch) or 0)
		local roll = math.rad(tonumber(v.orbitRoll) or 0)
		local cy, sy = math.cos(yaw), math.sin(yaw)
		local cp, sp = math.cos(pitch), math.sin(pitch)
		local offsetUnit = Vector3.new(cp * sy, sp, cp * cy)
		local lookCF = CFrame.lookAt(center + offsetUnit, center, Vector3.yAxis)
			* CFrame.Angles(0, 0, roll)
		local right, up, forward = lookCF.RightVector, lookCF.UpVector, lookCF.LookVector
		local projected = {}
		for _, corner in points do
			local relative = corner - center
			table.insert(projected, {
				r = relative:Dot(right),
				u = relative:Dot(up),
				z = relative:Dot(forward),
			})
		end

		local width = math.max(tonumber(v.iconWidth) or 1, 1)
		local height = math.max(tonumber(v.iconHeight) or 1, 1)
		local fov = tonumber(v.fov) or 50
		local solution, solveError = FramingMath.solve(projected, {
			crop = v.cropRect,
			fov = fov,
			viewportAspect = resolvedViewportAspect(vpAR, v),
			outputAspect = width / height,
			paddingPercent = tonumber(v.fitPadding) or 0,
			nearPlane = currentNearPlane(),
		})
		if not solution then return nil, solveError end

		-- Use the same pure conversion as the FOV regressions. Re-applying these
		-- normalized values through orbitTargetCFrame reconstructs the solved world
		-- distance and lateral shifts exactly, including at narrow fields of view.
		local orbitState, orbitError = FramingMath.toOrbitState(solution, radius, fov, FRAMING_MARGIN)
		if not orbitState then return nil, orbitError end
		return {
			orbitDistance = orbitState.orbitDistance,
			panX = orbitState.panX,
			panY = orbitState.panY,
			worldDistance = orbitState.worldDistance,
			center = center,
			radius = radius,
			fit = solution,
		}, nil
	end

	-- Backward-compatible numeric surface used by Batch/Workflow. On malformed
	-- geometry retain the caller's existing values; explicit Fit uses the richer
	-- helper below and reports the error instead of writing NaN into state.
	local function computeFitOrbit(target: Instance, v: any?, vpAR: number?): (number, number, number)
		v = v or state
		local solution = computeFitSolution(target, v, vpAR)
		if not solution then
			return tonumber(v.orbitDistance) or 1, tonumber(v.panX) or 0, tonumber(v.panY) or 0
		end
		return solution.orbitDistance, solution.panX, solution.panY
	end

	-- Silhouette Fit bias. Bounding-box Auto Fit is conservative; each Auto
	-- capture measures the real alpha silhouette (CaptureMath.silhouetteCrop)
	-- and reports how far off the box fit was. That correction is remembered
	-- for exactly this framing (target pose, angles, FOV, size, crop, padding,
	-- pivot) and layered over the live Auto solution, so the viewport frame
	-- shows what the icon captured. Any change to those inputs simply stops
	-- matching; the next capture re-measures. Batch/preset callers (v ~= state)
	-- never see it.
	local silhouetteBias: any? = nil

	local function biasSignature(target: Instance, v: any): string
		local pivot = target:GetPivot()
		local crop = v.cropRect
		return string.format(
			"%s|%.3f,%.3f,%.3f|%.2f,%.2f,%.2f,%.2f|%dx%d|%s|%.2f|%s",
			tostring(v.centerMode),
			pivot.X, pivot.Y, pivot.Z,
			tonumber(v.orbitYaw) or 0, tonumber(v.orbitPitch) or 0, tonumber(v.orbitRoll) or 0, tonumber(v.fov) or 0,
			tonumber(v.iconWidth) or 0, tonumber(v.iconHeight) or 0,
			if type(crop) == "table"
				then string.format("%.4f,%.4f,%.4f,%.4f", crop.cx or 0, crop.cy or 0, crop.w or 0, crop.h or 0)
				else "-",
			tonumber(v.fitPadding) or 0,
			table.concat({ pivot:ToOrientation() }, ",")
		)
	end

	local function activeBias(target: Instance, v: any): any?
		local bias = silhouetteBias
		if not bias or v ~= state or bias.target ~= target then return nil end
		if bias.signature ~= biasSignature(target, v) then return nil end
		return bias
	end

	local function fitStateToTarget(target: Instance, v: any?, vpAR: number?): (boolean, string?, any?)
		v = v or state
		local solution, fitError = computeFitSolution(target, v, vpAR)
		if not solution then return false, fitError, nil end
		local bias = activeBias(target, v)
		v.orbitDistance = solution.orbitDistance * (if bias then bias.distanceScale else 1)
		v.panX = solution.panX + (if bias then bias.panX else 0)
		v.panY = solution.panY + (if bias then bias.panY else 0)
		return true, nil, solution
	end
	-- -----------------------------------------------------------------
	-- Camera writes
	-- -----------------------------------------------------------------

	-- Snap-apply orbit driven by state. Used while dragging the framing
	-- gestures. Puts the camera into Scriptable so Studio doesn't fight us.
	local function refitIfAuto(target: Instance, cam: Camera): boolean
		if state.framingMode ~= "Auto" then return true end
		local vp = cam.ViewportSize
		local vpAR = (vp.X > 0 and vp.Y > 0) and (vp.X / vp.Y) or nil
		local fitted, fitError = fitStateToTarget(target, state, vpAR)
		if not fitted then
			setStatus("Auto Fit could not frame this target: " .. (fitError or "unknown geometry error"), true)
			return false
		end
		return true
	end

	local function applyOrbit()
		local m = getSelectedModel()
		if not m then return end
		local cam = Workspace.CurrentCamera
		if not cam then return end
		if not refitIfAuto(m, cam) then return end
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
		if not refitIfAuto(m, cam) then return false end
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

		-- Solve against every BasePart corner and the actual asymmetric HUD crop.
		-- Padding is the only intentional inset; zero means geometric edge contact.
		local vp = cam.ViewportSize
		local vpAR = (vp.X > 0 and vp.Y > 0) and (vp.X / vp.Y) or nil
		local fitted, fitError, fitSolution = fitStateToTarget(m, state, vpAR)
		if not fitted then
			setStatus("Fit could not frame this target: " .. (fitError or "unknown geometry error"), true)
			return
		end

		local targetCFrame, _, center = orbitTargetCFrame(m)
		-- Fit is an explicit recovery/navigation command. Snap deterministically
		-- instead of leaving the newly computed target state behind a stale tween.
		cancelActiveTween()
		local function commitFit()
			cam.CameraType = Enum.CameraType.Scriptable
			cam.CFrame = targetCFrame
			cam.Focus = CFrame.new(center)
			cam.FieldOfView = state.fov
		end
		commitFit()
		-- Studio can defer a CameraType/selection transition until the end of the
		-- current input frame. Reassert once, only if this target is still selected.
		task.defer(function()
			if Workspace.CurrentCamera == cam and getSelectedModel() == m then
				commitFit()
			end
		end)
		notify()
		local label = if state.framingMode == "Auto" then "Auto Fit" else "Framed"
		local fit = fitSolution and fitSolution.fit
		local padding = tonumber(state.fitPadding) or 0
		if fit and fit.limitingAxis ~= "Near" then
			local tolerance = math.max(1, math.abs(fit.distance)) * 1e-7
			local horizontalTight = math.abs(fit.distance - fit.horizontalDistance) <= tolerance
			local verticalTight = math.abs(fit.distance - fit.verticalDistance) <= tolerance
			local edges = if horizontalTight and verticalTight then "all four edges"
				elseif horizontalTight then "left/right"
				else "top/bottom"
			local contact = if padding > 1e-6
				then (if horizontalTight and verticalTight then "meet padding on all four edges" else "meet the " .. edges .. " padding")
				else "touch " .. edges
			local aspectNote = if horizontalTight ~= verticalTight
				then "; opposite-axis space preserves the full model"
				else ""
			setStatus(string.format("%s: '%s' bounds %s%s.", label, m.Name, contact, aspectNote))
		else
			setStatus(string.format("%s: '%s' is safely inside the frame (%g%% padding).", label, m.Name, padding))
		end
	end
	-- -----------------------------------------------------------------
	-- Camera truth: state mirrors the LIVE camera, never the other way round.
	-- The user can frame with Studio's own navigation (scroll/right-drag);
	-- these helpers invert orbitTargetCFrame so manual camera moves flow INTO
	-- state (flyout, presets, capture) instead of being overwritten by it.
	-- -----------------------------------------------------------------

	-- Derive orbit yaw/pitch/roll/fov/distance/pan from the live camera so every
	-- state-driven consumer matches exactly what is on screen. Never moves the
	-- camera. Distance/pan deliberately retain out-of-slider automatic values:
	-- the controls may display their nearest endpoint, but state and capture stay
	-- exact instead of silently clipping unusual model proportions.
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
		state.orbitDistance = dist / autoDist
		-- Pan: the camera's displacement from the pure orbit position, measured
		-- on the view's right/up axes (the inverse of orbitTargetCFrame's shift).
		local shift = cam.CFrame.Position - center + look * dist
		state.panX = shift:Dot(cam.CFrame.RightVector) / radius
		state.panY = shift:Dot(cam.CFrame.UpVector) / radius

		notify()
		return true
	end

	-- Fit-or-adopt: the non-destructive replacement for blind auto-fit on
	-- selection. If the user is already looking at the model (its centre
	-- projects on screen), their framing wins and is adopted into state; only
	-- a genuinely off-screen selection moves the camera. The Fit action and
	-- the framing recipes still auto-fit explicitly.
	local function fitOrAdopt(m: Instance)
		if state.framingMode == "Auto" then
			frameCameraOnSelection(true)
			return
		end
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
		-- Manual's legacy off-screen recovery is a one-shot fit. CameraRig never
		-- changes the persistent mode; the visible Auto control owns that decision.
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

	function rig.gestureRoll(roll: number)
		state.orbitRoll = math.clamp(roll, ORBIT_ROLL_MIN, ORBIT_ROLL_MAX)
		applyOrbit()
		notify()
	end

	function rig.gesturePan(panX: number, panY: number)
		state.framingMode = "Manual"
		state.panX = math.clamp(panX, PAN_MIN, PAN_MAX)
		state.panY = math.clamp(panY, PAN_MIN, PAN_MAX)
		applyOrbit()
		notify()
	end

	function rig.gestureDistance(d: number)
		state.framingMode = "Manual"
		state.orbitDistance = math.clamp(d, ORBIT_DISTANCE_MIN, ORBIT_DISTANCE_MAX)
		applyOrbit()
		notify()
	end

	function rig.gestureFov(fov: number)
		state.fov = math.clamp(fov, FOV_MIN, FOV_MAX)
		applyOrbit()
		notify()
	end

	-- Fold a capture's silhouette measurement ({dx, dy, zoom} in crop
	-- fractions, see CaptureMath.silhouetteCrop) into the Auto Fit bias and snap
	-- the live camera to it. Returns true when the camera moved.
	function rig.applySilhouetteFit(target: Instance?, info: any): boolean
		if not target or state.framingMode ~= "Auto" or state.captureSource ~= "Selected model" then
			return false
		end
		local cam = Workspace.CurrentCamera
		if not cam or type(info) ~= "table" then return false end
		local vp = cam.ViewportSize
		if vp.X <= 0 or vp.Y <= 0 then return false end
		local vpAR = vp.X / vp.Y
		local solution = computeFitSolution(target, state, vpAR)
		if not solution then return false end

		local prior = activeBias(target, state)
		local distanceScale = if prior then prior.distanceScale else 1
		local distance = solution.worldDistance * distanceScale
		-- Crop size in world units on the plane through the orbit centre.
		local crop = state.cropRect
		local cropW = if type(crop) == "table" and type(crop.w) == "number" then crop.w else 1
		local cropH = if type(crop) == "table" and type(crop.h) == "number" then crop.h else 1
		local halfHeight = distance * math.tan(math.rad(state.fov) / 2)
		local worldW = cropW * 2 * halfHeight * vpAR
		local worldH = cropH * 2 * halfHeight
		local radius = math.max(solution.radius, 1e-6)
		local zoom = math.clamp(tonumber(info.zoom) or 1, 0.25, 4)

		silhouetteBias = {
			target = target,
			signature = biasSignature(target, state),
			-- Image y grows downward; camera up is +panY.
			panX = (if prior then prior.panX else 0) + (tonumber(info.dx) or 0) * worldW / radius,
			panY = (if prior then prior.panY else 0) - (tonumber(info.dy) or 0) * worldH / radius,
			distanceScale = distanceScale / zoom,
		}
		cancelActiveTween()
		applyOrbit()
		notify()
		return true
	end

	-- Start over / target change: forget the measured correction.
	function rig.clearSilhouetteFit()
		silhouetteBias = nil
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
	rig.refitCurrent = frameCameraOnSelection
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
