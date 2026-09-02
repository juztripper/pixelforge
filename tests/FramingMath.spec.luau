-- Pure numeric regressions for the perspective fit solver.
-- Run with: luau tests/FramingMath.spec.luau

local FramingMath = require("../src/FramingMath")

local function expectNear(actual: number, expected: number, tolerance: number, label: string)
	assert(
		math.abs(actual - expected) <= tolerance,
		string.format("%s: expected %.12g, got %.12g", label, expected, actual)
	)
end

local function expectFinite(value: number, label: string)
	assert(value == value and value > -math.huge and value < math.huge, label .. " must be finite")
end

local function boxPoints(halfRight: number, halfUp: number, halfDepth: number)
	local points = {}
	for sr = -1, 1, 2 do
		for su = -1, 1, 2 do
			for sz = -1, 1, 2 do
				table.insert(points, {
					r = sr * halfRight,
					u = su * halfUp,
					z = sz * halfDepth,
				})
			end
		end
	end
	return points
end

local function rotatedRectangle(halfRight: number, halfUp: number, rollDegrees: number)
	local points = {}
	local angle = math.rad(rollDegrees)
	local c, s = math.cos(angle), math.sin(angle)
	for sr = -1, 1, 2 do
		for su = -1, 1, 2 do
			local x, y = sr * halfRight, su * halfUp
			table.insert(points, {
				r = x * c - y * s,
				u = x * s + y * c,
				z = 0,
			})
		end
	end
	return points
end

local function solve(points, options, label)
	local result, err = FramingMath.solve(points, options)
	assert(result ~= nil, label .. ": " .. tostring(err))
	return result
end

local function verifyContainment(result, points, label)
	local slopes = result.slopes
	local minX, maxX = math.huge, -math.huge
	local minY, maxY = math.huge, -math.huge
	for index, point in points do
		local depth = result.distance + point.z
		assert(depth > 0, string.format("%s point %d is behind the camera", label, index))
		local x = (point.r - result.shiftRight) / depth
		local y = (point.u - result.shiftUp) / depth
		minX, maxX = math.min(minX, x), math.max(maxX, x)
		minY, maxY = math.min(minY, y), math.max(maxY, y)
		assert(x >= slopes.left - 1e-7, string.format("%s point %d crossed left", label, index))
		assert(x <= slopes.right + 1e-7, string.format("%s point %d crossed right", label, index))
		assert(y >= slopes.bottom - 1e-7, string.format("%s point %d crossed bottom", label, index))
		assert(y <= slopes.top + 1e-7, string.format("%s point %d crossed top", label, index))
	end

	-- A contain fit can touch either opposing edge pair; touching all four is
	-- possible only when the projected target and crop share an aspect.
	local horizontalContact = math.abs(minX - slopes.left) <= 1e-7 and math.abs(maxX - slopes.right) <= 1e-7
	local verticalContact = math.abs(minY - slopes.bottom) <= 1e-7 and math.abs(maxY - slopes.top) <= 1e-7
	if result.limitingAxis ~= "Near" then
		assert(horizontalContact or verticalContact, label .. " is contained but not tight")
	end
end

local function verifyAppliedOrbit(result, points, radius, fov, framingMargin, viewportWidth, viewportHeight, label)
	local orbit, orbitError = FramingMath.toOrbitState(result, radius, fov, framingMargin)
	assert(orbit ~= nil, label .. ": " .. tostring(orbitError))

	-- This is orbitTargetCFrame's exact normalization in reverse. The applied
	-- camera must reproduce the pure solver's world distance and lateral shift;
	-- otherwise a correct solve can still render loose or clipped at low FOV.
	local referenceDistance = radius * framingMargin / math.tan(math.rad(fov) / 2)
	local applied = {
		distance = referenceDistance * orbit.orbitDistance,
		shiftRight = orbit.panX * radius,
		shiftUp = orbit.panY * radius,
		slopes = result.slopes,
		limitingAxis = result.limitingAxis,
	}
	expectNear(applied.distance, result.distance, 1e-10, label .. " applied distance")
	expectNear(applied.shiftRight, result.shiftRight, 1e-10, label .. " applied right shift")
	expectNear(applied.shiftUp, result.shiftUp, 1e-10, label .. " applied up shift")
	verifyContainment(applied, points, label .. " after camera application")

	local tanVertical = math.tan(math.rad(fov) / 2)
	local tanHorizontal = tanVertical * viewportWidth / viewportHeight
	local minPixelX, maxPixelX = math.huge, -math.huge
	local minPixelY, maxPixelY = math.huge, -math.huge
	for _, point in points do
		local depth = applied.distance + point.z
		local xSlope = (point.r - applied.shiftRight) / depth
		local ySlope = (point.u - applied.shiftUp) / depth
		local pixelX = (0.5 + xSlope / (2 * tanHorizontal)) * viewportWidth
		local pixelY = (0.5 - ySlope / (2 * tanVertical)) * viewportHeight
		minPixelX, maxPixelX = math.min(minPixelX, pixelX), math.max(maxPixelX, pixelX)
		minPixelY, maxPixelY = math.min(minPixelY, pixelY), math.max(maxPixelY, pixelY)
	end

	local inner = result.innerCrop
	local left = (inner.cx - inner.w / 2) * viewportWidth
	local right = (inner.cx + inner.w / 2) * viewportWidth
	local top = (inner.cy - inner.h / 2) * viewportHeight
	local bottom = (inner.cy + inner.h / 2) * viewportHeight
	local pixelTolerance = 1e-5
	assert(
		minPixelX >= left - pixelTolerance and maxPixelX <= right + pixelTolerance,
		label .. " crossed horizontal handles"
	)
	assert(
		minPixelY >= top - pixelTolerance and maxPixelY <= bottom + pixelTolerance,
		label .. " crossed vertical handles"
	)

	local distanceTolerance = math.max(1, math.abs(result.distance)) * 1e-8
	local horizontalTight = math.abs(result.distance - result.horizontalDistance) <= distanceTolerance
	local verticalTight = math.abs(result.distance - result.verticalDistance) <= distanceTolerance
	if result.limitingAxis ~= "Near" then
		if horizontalTight then
			expectNear(minPixelX, left, pixelTolerance, label .. " left-handle contact")
			expectNear(maxPixelX, right, pixelTolerance, label .. " right-handle contact")
		end
		if verticalTight then
			expectNear(minPixelY, top, pixelTolerance, label .. " top-handle contact")
			expectNear(maxPixelY, bottom, pixelTolerance, label .. " bottom-handle contact")
		end
		assert(horizontalTight or verticalTight, label .. " camera application lost limiting-edge contact")
	end
	return {
		left = left,
		right = right,
		top = top,
		bottom = bottom,
		minX = minPixelX,
		maxX = maxPixelX,
		minY = minPixelY,
		maxY = maxPixelY,
	}
end
-- Centred square: FOV 90 and half-size 1 solve to distance 1 exactly.
do
	local points = boxPoints(1, 1, 0)
	local result = solve(points, {
		fov = 90,
		viewportAspect = 1,
		outputAspect = 1,
		paddingPercent = 0,
	}, "centred")
	expectNear(result.distance, 1, 1e-9, "centred distance")
	expectNear(result.shiftRight, 0, 1e-9, "centred horizontal shift")
	expectNear(result.shiftUp, 0, 1e-9, "centred vertical shift")
	verifyContainment(result, points, "centred")
end

-- The capture frame can sit above the camera's optical centre to clear the
-- action bar. Fit must shift the camera down so the subject projects upward.
do
	local points = boxPoints(1, 1, 0)
	local result = solve(points, {
		crop = { cx = 0.5, cy = 0.4, w = 0.6, h = 0.6 },
		fov = 90,
		viewportAspect = 1,
		outputAspect = 1,
		paddingPercent = 0,
	}, "off-centre")
	assert(result.shiftUp < 0, "off-centre crop should move the camera down")
	verifyContainment(result, points, "off-centre")
end

-- Persisted array crops and live keyed crops are the same contract.
do
	local points = boxPoints(2, 1, 0.25)
	local keyed = solve(points, {
		crop = { cx = 0.43, cy = 0.37, w = 0.52, h = 0.48 },
		fov = 52,
		viewportAspect = 16 / 9,
		outputAspect = 4 / 3,
		paddingPercent = 0,
		nearPlane = 0.01,
	}, "keyed crop")
	local array = solve(points, {
		crop = { 0.43, 0.37, 0.52, 0.48 },
		fov = 52,
		viewportAspect = 16 / 9,
		outputAspect = 4 / 3,
		paddingPercent = 0,
		nearPlane = 0.01,
	}, "array crop")
	expectNear(array.distance, keyed.distance, 1e-10, "array/keyed distance")
	expectNear(array.shiftRight, keyed.shiftRight, 1e-10, "array/keyed right shift")
	expectNear(array.shiftUp, keyed.shiftUp, 1e-10, "array/keyed up shift")
	verifyContainment(keyed, points, "keyed crop")
	verifyContainment(array, points, "array crop")
end

-- Corners at different depths loom by different amounts. A flat 2D midpoint
-- fit would clip this box; the closed form includes each corner's own depth.
do
	local points = boxPoints(2.5, 0.8, 1.2)
	local result = solve(points, {
		crop = { 0.5, 0.46, 0.7, 0.5 },
		fov = 38,
		viewportAspect = 1.6,
		outputAspect = 16 / 9,
		paddingPercent = 0,
		nearPlane = 0.05,
	}, "depth")
	verifyContainment(result, points, "depth")
end

-- Regression from the live Studio report: vertical FOV 28, 1494x793 viewport,
-- and a 554px square capture frame shifted upward to clear the action bar. The
-- target has real depth, so this verifies the full perspective solve -> stored
-- orbit values -> applied camera -> handle pixels path, not only solver algebra.
do
	local viewportWidth, viewportHeight = 1494, 793
	local frameX, frameY, frameSize = 470, 91, 554
	local halfRight, halfUp, halfDepth = 1.85, 1.45, 2.25
	local points = boxPoints(halfRight, halfUp, halfDepth)
	local result = solve(points, {
		crop = {
			cx = (frameX + frameSize / 2) / viewportWidth,
			cy = (frameY + frameSize / 2) / viewportHeight,
			w = frameSize / viewportWidth,
			h = frameSize / viewportHeight,
		},
		fov = 28,
		viewportAspect = viewportWidth / viewportHeight,
		outputAspect = 1,
		paddingPercent = 0,
		nearPlane = 0.5,
	}, "FOV 28 live frame")
	assert(result.limitingAxis == "Horizontal", "wide target should be limited by the left/right handles")
	local radius = math.sqrt(halfRight * halfRight + halfUp * halfUp + halfDepth * halfDepth)
	local pixels =
		verifyAppliedOrbit(result, points, radius, 28, 0.9, viewportWidth, viewportHeight, "FOV 28 live frame")
	expectNear(pixels.left, frameX, 1e-9, "FOV 28 resolved frame left")
	expectNear(pixels.right, frameX + frameSize, 1e-9, "FOV 28 resolved frame right")
	expectNear(pixels.top, frameY, 1e-9, "FOV 28 resolved frame top")
	expectNear(pixels.bottom, frameY + frameSize, 1e-9, "FOV 28 resolved frame bottom")
	assert(
		pixels.minY > pixels.top and pixels.maxY < pixels.bottom,
		"opposite-axis slack is required to contain a wide target without stretching or cropping"
	)
end
-- Five percent means five percent of crop width/height on every side.
do
	local points = boxPoints(1, 1, 0)
	local noPadding = solve(points, {
		fov = 90,
		viewportAspect = 1,
		outputAspect = 1,
		paddingPercent = 0,
	}, "zero padding")
	local padded = solve(points, {
		fov = 90,
		viewportAspect = 1,
		outputAspect = 1,
		paddingPercent = 5,
	}, "five-percent padding")
	expectNear(noPadding.distance, 1, 1e-9, "zero-padding distance")
	expectNear(padded.distance, 1 / 0.9, 1e-9, "padded distance")
	verifyContainment(padded, points, "five-percent padding")
end

-- A square output on a 16:9 viewport resolves to the centred square crop that
-- Capture uses, rather than fitting to the whole wide viewport.
do
	local crop = FramingMath.resolveCrop(nil, 16 / 9, 1)
	expectNear(crop.w, 9 / 16, 1e-10, "fallback square crop width")
	expectNear(crop.h, 1, 1e-10, "fallback square crop height")
	local points = boxPoints(1, 1, 0)
	local result = solve(points, {
		fov = 90,
		viewportAspect = 16 / 9,
		outputAspect = 1,
		paddingPercent = 0,
	}, "aspect")
	expectNear(result.distance, 1, 1e-9, "aspect-correct distance")
	verifyContainment(result, points, "aspect")
end

-- Camera roll changes projected right/up extents. The solver consumes those
-- rolled coordinates without reverting to an axis-aligned sphere.
do
	local points = rotatedRectangle(2.5, 0.5, 37)
	local result = solve(points, {
		crop = { cx = 0.5, cy = 0.45, w = 0.72, h = 0.62 },
		fov = 47,
		viewportAspect = 1.4,
		outputAspect = 1.2,
		paddingPercent = 0,
	}, "roll")
	verifyContainment(result, points, "roll")
end

-- Extreme-but-supported input stays finite and is not silently clamped to a
-- manual slider range. This crop intentionally needs a very large distance.
do
	local points = boxPoints(4, 0.1, 0.5)
	local result = solve(points, {
		crop = { cx = 0.7, cy = 0.3, w = 0.006, h = 0.02 },
		fov = 5,
		viewportAspect = 0.25,
		outputAspect = 1,
		paddingPercent = 20,
		nearPlane = 0.5,
	}, "extreme")
	expectFinite(result.distance, "extreme distance")
	expectFinite(result.shiftRight, "extreme right shift")
	expectFinite(result.shiftUp, "extreme up shift")
	assert(result.distance > 4, "automatic fit must not clamp to the old distance slider maximum")
	verifyContainment(result, points, "extreme")
end

-- Near-plane safety may be the limiting constraint for an almost-point target.
do
	local points = {
		{ r = 0, u = 0, z = -0.25 },
		{ r = 0, u = 0, z = 0.25 },
	}
	local result = solve(points, {
		fov = 90,
		viewportAspect = 1,
		outputAspect = 1,
		paddingPercent = 0,
		nearPlane = 0.5,
	}, "near")
	expectNear(result.distance, 0.75, 1e-9, "near-plane distance")
	assert(result.limitingAxis == "Near", "near plane should be reported as the limiting constraint")
	verifyContainment(result, points, "near")
end

-- Invalid/empty geometry fails explicitly instead of producing NaN state.
do
	local result, err = FramingMath.solve({}, {
		fov = 50,
		viewportAspect = 1,
		outputAspect = 1,
	})
	assert(result == nil and type(err) == "string", "empty geometry must return an explanatory error")

	local bad, badErr = FramingMath.solve({
		{ r = 0 / 0, u = 0, z = 0 },
	}, {
		fov = 50,
		viewportAspect = 1,
		outputAspect = 1,
	})
	assert(bad == nil and type(badErr) == "string", "non-finite geometry must be rejected")
end

-- Frame-lock is independent of Auto Fit: only the crop-centering policy changes.
do
	assert(FramingMath.shouldForceCenterCrop(false, false) == true, "Model + unlocked centers")
	assert(FramingMath.shouldForceCenterCrop(false, true) == false, "Model + locked keeps placed crop")
	assert(FramingMath.shouldForceCenterCrop(true, false) == false, "Whole view never force-centers")
	assert(FramingMath.shouldForceCenterCrop(true, true) == false, "Whole view + lock still free")
end

print("FramingMath synthetic regressions passed")
