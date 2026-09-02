--!strict
-- Pure perspective-framing math shared by CameraRig and its CLI regressions.
--
-- The solver works in camera-basis coordinates. Each input point is:
--   r = distance along the camera's right axis
--   u = distance along the camera's up axis
--   z = distance beyond the orbit-pivot plane along the look axis
--
-- For a camera `distance` in front of that plane and a lateral camera shift
-- `(shiftRight, shiftUp)`, the point projects to:
--   x = (r - shiftRight) / (distance + z)
--   y = (u - shiftUp)    / (distance + z)
--
-- A possibly off-centre crop defines four asymmetric frustum slopes
-- left < right and bottom < top. Intersecting every point's feasible shift
-- interval gives a closed-form O(points) minimum distance. No iteration,
-- bounding sphere, or target-specific heuristic is involved.

local FramingMath = {}

export type ProjectedPoint = {
	r: number,
	u: number,
	z: number,
}

export type Crop = {
	cx: number,
	cy: number,
	w: number,
	h: number,
}

export type Slopes = {
	left: number,
	right: number,
	bottom: number,
	top: number,
	tanHorizontal: number,
	tanVertical: number,
}

export type SolveOptions = {
	crop: any?,
	fov: number,
	viewportAspect: number,
	outputAspect: number?,
	paddingPercent: number?,
	nearPlane: number?,
}

export type SolveResult = {
	distance: number,
	shiftRight: number,
	shiftUp: number,
	horizontalDistance: number,
	verticalDistance: number,
	nearDistance: number,
	limitingAxis: string,
	crop: Crop,
	innerCrop: Crop,
	slopes: Slopes,
}

export type OrbitState = {
	orbitDistance: number,
	panX: number,
	panY: number,
	worldDistance: number,
}

local MIN_CROP_FRACTION = 0.005
local MAX_PADDING_PERCENT = 20
local EPSILON = 1e-9

local function finite(value: any): boolean
	return type(value) == "number" and value == value and value > -math.huge and value < math.huge
end

local function cropValues(raw: any): (number?, number?, number?, number?)
	if type(raw) ~= "table" then
		return nil, nil, nil, nil
	end
	local cx = if finite(raw.cx) then raw.cx elseif finite(raw[1]) then raw[1] else 0.5
	local cy = if finite(raw.cy) then raw.cy elseif finite(raw[2]) then raw[2] else 0.5
	local w = if finite(raw.w) then raw.w else raw[3]
	local h = if finite(raw.h) then raw.h else raw[4]
	if not finite(w) or not finite(h) then
		return cx, cy, nil, nil
	end
	return cx, cy, w, h
end
-- Resolve the exact normalized crop Capture.captureTarget will use:
--  * array and keyed crop forms are equivalent
--  * missing crops fall back to a centred output-aspect crop
--  * the crop is corrected to output aspect in viewport pixel space
--  * its origin is clamped without resizing, matching Capture.luau
function FramingMath.resolveCrop(raw: any?, viewportAspect: number, outputAspect: number?): Crop
	local vpAspect = if finite(viewportAspect) and viewportAspect > EPSILON then viewportAspect else 1
	local outAspect = if finite(outputAspect) and (outputAspect :: number) > EPSILON
		then outputAspect :: number
		else nil

	local cx, cy, w, h = cropValues(raw)
	if not w or not h or w <= MIN_CROP_FRACTION or h <= MIN_CROP_FRACTION then
		cx, cy = 0.5, 0.5
		if outAspect then
			if outAspect > vpAspect then
				w, h = 1, vpAspect / outAspect
			else
				w, h = outAspect / vpAspect, 1
			end
		else
			w, h = 1, 1
		end
	else
		w = math.min(w, 1)
		h = math.min(h, 1)
		cx = math.clamp(cx or 0.5, 0, 1)
		cy = math.clamp(cy or 0.5, 0, 1)

		-- Normalized widths are not pixel widths: viewport aspect is part of
		-- the crop's pixel aspect. This mirrors Capture.captureTarget exactly.
		if outAspect then
			local pixelAspect = vpAspect * w / h
			if pixelAspect > outAspect then
				w = h * outAspect / vpAspect
			else
				h = w * vpAspect / outAspect
			end
		end
	end

	-- Aspect correction may legitimately make one dimension smaller than the
	-- source rect's ingress minimum. Capture keeps that corrected size, so Fit
	-- must too or its projection and exported pixels would disagree.
	w = math.clamp(w, EPSILON, 1)
	h = math.clamp(h, EPSILON, 1)
	local left = math.clamp((cx or 0.5) - w / 2, 0, math.max(0, 1 - w))
	local top = math.clamp((cy or 0.5) - h / 2, 0, math.max(0, 1 - h))
	return {
		cx = left + w / 2,
		cy = top + h / 2,
		w = w,
		h = h,
	}
end
function FramingMath.cropSlopes(
	rawCrop: any?,
	fov: number,
	viewportAspect: number,
	outputAspect: number?,
	paddingPercent: number?
): (Slopes?, Crop?, Crop?, string?)
	if not finite(fov) or fov <= 0 or fov >= 179 then
		return nil, nil, nil, "FOV must be between 0 and 179 degrees"
	end
	if not finite(viewportAspect) or viewportAspect <= EPSILON then
		return nil, nil, nil, "viewport aspect must be positive"
	end

	local crop = FramingMath.resolveCrop(rawCrop, viewportAspect, outputAspect)
	local padding = if finite(paddingPercent)
		then math.clamp(paddingPercent :: number, 0, MAX_PADDING_PERCENT) / 100
		else 0
	local insetX = crop.w * padding
	local insetY = crop.h * padding
	local inner = {
		cx = crop.cx,
		cy = crop.cy,
		w = crop.w - 2 * insetX,
		h = crop.h - 2 * insetY,
	}
	if inner.w <= EPSILON or inner.h <= EPSILON then
		return nil, crop, nil, "fit padding leaves no usable crop area"
	end

	local tanVertical = math.tan(math.rad(fov) / 2)
	local tanHorizontal = tanVertical * viewportAspect
	local leftNorm = inner.cx - inner.w / 2
	local rightNorm = inner.cx + inner.w / 2
	local topNorm = inner.cy - inner.h / 2
	local bottomNorm = inner.cy + inner.h / 2
	local slopes = {
		left = (2 * leftNorm - 1) * tanHorizontal,
		right = (2 * rightNorm - 1) * tanHorizontal,
		top = (1 - 2 * topNorm) * tanVertical,
		bottom = (1 - 2 * bottomNorm) * tanVertical,
		tanHorizontal = tanHorizontal,
		tanVertical = tanVertical,
	}
	if slopes.right - slopes.left <= EPSILON or slopes.top - slopes.bottom <= EPSILON then
		return nil, crop, inner, "crop frustum is degenerate"
	end
	return slopes, crop, inner, nil
end

function FramingMath.solve(points: { ProjectedPoint }, options: SolveOptions): (SolveResult?, string?)
	if type(points) ~= "table" or #points == 0 then
		return nil, "target has no geometry points"
	end
	if type(options) ~= "table" then
		return nil, "fit options are required"
	end

	local slopes, crop, innerCrop, slopeError = FramingMath.cropSlopes(
		options.crop,
		options.fov,
		options.viewportAspect,
		options.outputAspect,
		options.paddingPercent
	)
	if not slopes or not crop or not innerCrop then
		return nil, slopeError or "could not resolve crop frustum"
	end

	local maxRightIntercept = -math.huge
	local minLeftIntercept = math.huge
	local maxTopIntercept = -math.huge
	local minBottomIntercept = math.huge
	local minZ = math.huge

	for _, point in points do
		if type(point) ~= "table" or not finite(point.r) or not finite(point.u) or not finite(point.z) then
			return nil, "geometry point contains a non-finite coordinate"
		end
		local rightIntercept = point.r - slopes.right * point.z
		local leftIntercept = point.r - slopes.left * point.z
		local topIntercept = point.u - slopes.top * point.z
		local bottomIntercept = point.u - slopes.bottom * point.z
		maxRightIntercept = math.max(maxRightIntercept, rightIntercept)
		minLeftIntercept = math.min(minLeftIntercept, leftIntercept)
		maxTopIntercept = math.max(maxTopIntercept, topIntercept)
		minBottomIntercept = math.min(minBottomIntercept, bottomIntercept)
		minZ = math.min(minZ, point.z)
	end

	local horizontalDistance = (maxRightIntercept - minLeftIntercept) / (slopes.right - slopes.left)
	local verticalDistance = (maxTopIntercept - minBottomIntercept) / (slopes.top - slopes.bottom)
	local nearPlane = if finite(options.nearPlane) then math.max(options.nearPlane :: number, EPSILON) else EPSILON
	local nearDistance = nearPlane - minZ
	local distance = math.max(horizontalDistance, verticalDistance, nearDistance, EPSILON)

	-- Re-evaluate the feasible shift intervals at the solved distance. The
	-- limiting axis has a zero-width interval; the other axis's midpoint gives
	-- balanced slack without changing tightness.
	local lowerRight, upperRight = -math.huge, math.huge
	local lowerUp, upperUp = -math.huge, math.huge
	for _, point in points do
		local depth = distance + point.z
		lowerRight = math.max(lowerRight, point.r - slopes.right * depth)
		upperRight = math.min(upperRight, point.r - slopes.left * depth)
		lowerUp = math.max(lowerUp, point.u - slopes.top * depth)
		upperUp = math.min(upperUp, point.u - slopes.bottom * depth)
	end

	-- Floating-point noise can invert a theoretically zero-width interval by a
	-- few ulps. Collapse only that numerical residue; a material inversion is
	-- an implementation error and should remain visible to tests/callers.
	local tolerance = math.max(1, math.abs(distance)) * 1e-8
	if lowerRight > upperRight then
		if lowerRight - upperRight > tolerance then
			return nil, "horizontal fit interval is infeasible"
		end
		local middle = (lowerRight + upperRight) / 2
		lowerRight, upperRight = middle, middle
	end
	if lowerUp > upperUp then
		if lowerUp - upperUp > tolerance then
			return nil, "vertical fit interval is infeasible"
		end
		local middle = (lowerUp + upperUp) / 2
		lowerUp, upperUp = middle, middle
	end

	local limitingAxis
	if nearDistance >= horizontalDistance - tolerance and nearDistance >= verticalDistance - tolerance then
		limitingAxis = "Near"
	elseif horizontalDistance >= verticalDistance - tolerance then
		limitingAxis = "Horizontal"
	else
		limitingAxis = "Vertical"
	end

	return {
		distance = distance,
		shiftRight = (lowerRight + upperRight) / 2,
		shiftUp = (lowerUp + upperUp) / 2,
		horizontalDistance = horizontalDistance,
		verticalDistance = verticalDistance,
		nearDistance = nearDistance,
		limitingAxis = limitingAxis,
		crop = crop,
		innerCrop = innerCrop,
		slopes = slopes,
	},
		nil
end

-- CameraRig stores distance and pan as target-radius-relative control values,
-- while the solver works in world units. Keep that conversion pure and shared
-- with regressions so FOV changes cannot drift between "solved" and "applied".
-- Applying the returned values through CameraRig's orbit formula reconstructs
-- result.distance/shiftRight/shiftUp exactly; no manual slider clamp belongs
-- in this automatic path.
function FramingMath.toOrbitState(
	result: SolveResult,
	radius: number,
	fov: number,
	framingMargin: number?
): (OrbitState?, string?)
	if
		type(result) ~= "table"
		or not finite(result.distance)
		or not finite(result.shiftRight)
		or not finite(result.shiftUp)
	then
		return nil, "fit result contains a non-finite value"
	end
	if not finite(radius) or radius <= EPSILON then
		return nil, "target radius must be positive"
	end
	if not finite(fov) or fov <= 0 or fov >= 179 then
		return nil, "FOV must be between 0 and 179 degrees"
	end
	local margin = if finite(framingMargin) then framingMargin :: number else 1
	if margin <= EPSILON then
		return nil, "framing margin must be positive"
	end

	local tanVertical = math.tan(math.rad(fov) / 2)
	local referenceDistance = radius * margin / tanVertical
	if not finite(referenceDistance) or referenceDistance <= EPSILON then
		return nil, "could not derive a finite orbit reference distance"
	end
	return {
		orbitDistance = result.distance / referenceDistance,
		panX = result.shiftRight / radius,
		panY = result.shiftUp / radius,
		worldDistance = result.distance,
	},
		nil
end

-- Model mode force-centers the crop so camera pan moves the subject.
-- Frame-lock (and Whole view) keep the stored screen position instead.
function FramingMath.shouldForceCenterCrop(isScene: boolean, frameLocked: boolean): boolean
	return not isScene and not frameLocked
end

return FramingMath
