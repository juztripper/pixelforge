-- Synthetic regression coverage for the capture compositor's edge cases.
-- Run with: luau tests/CaptureMath.spec.luau

local CaptureMath = require("../src/CaptureMath")

local function makePixel(r: number, g: number, b: number, a: number): buffer
	local out = buffer.create(4)
	buffer.writeu8(out, 0, r)
	buffer.writeu8(out, 1, g)
	buffer.writeu8(out, 2, b)
	buffer.writeu8(out, 3, a)
	return out
end

local function channel(buf: buffer, pixel: number, component: number): number
	return buffer.readu8(buf, pixel * 4 + component)
end

local function expect(actual: number, expected: number, label: string, tolerance: number?)
	local limit = tolerance or 0
	assert(
		math.abs(actual - expected) <= limit,
		string.format("%s: expected %d, got %d", label, expected, actual)
	)
end

-- Synthetic scene builder: a square opaque subject (same colour against the
-- black and white fog, so the Retro matte calls it alpha 1) over a black clean
-- plate; outside the subject `graded` gets extra blue from `extraBlue(x, y)`.
local function scene(size: number, subjectMin: number, subjectMax: number, extraBlue: (number, number) -> number)
	local white = buffer.create(size * size * 4)
	local black = buffer.create(size * size * 4)
	local graded = buffer.create(size * size * 4)
	local cleanPlate = buffer.create(size * size * 4)
	for y = 0, size - 1 do
		for x = 0, size - 1 do
			local o = (y * size + x) * 4
			local inside = x >= subjectMin and x <= subjectMax and y >= subjectMin and y <= subjectMax
			local wv = if inside then 200 else 255
			local bv = if inside then 200 else 0
			for c = 0, 2 do
				buffer.writeu8(white, o + c, wv)
				buffer.writeu8(black, o + c, bv)
				buffer.writeu8(graded, o + c, bv)
			end
			if not inside then
				buffer.writeu8(graded, o + 2, math.min(255, extraBlue(x, y)))
			end
			buffer.writeu8(white, o + 3, 255)
			buffer.writeu8(black, o + 3, 255)
			buffer.writeu8(graded, o + 3, 255)
			buffer.writeu8(cleanPlate, o + 3, 255)
		end
	end
	return white, black, graded, cleanPlate
end

local function isInside(i: number, size: number, lo: number, hi: number): boolean
	local x, y = i % size, i // size
	return x >= lo and x <= hi and y >= lo and y <= hi
end

-- Default capture alpha is the exact geometric matte: a graded-only glow pixel
-- (Bloom/Neon halo) must NOT become alpha. This is the 2.5.0 fix for the white
-- halo around bright subjects and for outlines tracing Neon glow.
do
	local white = makePixel(255, 255, 255, 255)
	local black = makePixel(0, 0, 0, 255)
	local graded = makePixel(0, 0, 102, 255)
	local cleanPlate = makePixel(0, 0, 0, 255)
	local result = CaptureMath.reverseBlend(white, black, graded, 1, 1, cleanPlate, graded)
	assert(result == graded, "reverseBlend should support in-place graded output")
	expect(channel(result, 0, 3), 0, "default mode ignores graded-only glow")
end

-- Default mode with render noise everywhere: the background stays exactly
-- transparent (the "grain in the background" report).
do
	local size = 32
	local white, black, graded, cleanPlate = scene(size, 12, 19, function(x, y)
		return if (x * 7 + y * 3) % 5 == 0 then 30 else 4
	end)
	local result = CaptureMath.reverseBlend(white, black, graded, size, size, cleanPlate)
	for i = 0, size * size - 1 do
		if not isInside(i, size, 12, 19) then
			expect(channel(result, i, 3), 0, "default mode background")
		end
	end
	expect(channel(result, 15 * size + 15, 3), 255, "default mode subject")
end

-- Opt-in "Keep glow & bloom": smooth glow hugging the subject survives with
-- alpha matching its graded difference.
do
	local size = 32
	local white, black, graded, cleanPlate = scene(size, 12, 19, function(x, y)
		return if x >= 9 and x <= 22 and y >= 9 and y <= 22 then 60 else 0
	end)
	local result = CaptureMath.reverseBlend(white, black, graded, size, size, cleanPlate, nil, true)
	local ring = 10 * size + 15
	expect(channel(result, ring, 3), 60, "kept glow alpha", 1)
	expect(channel(result, ring, 2), 255, "kept glow colour", 1)
	expect(channel(result, 0, 3), 0, "far background stays clear")
	expect(channel(result, 15 * size + 15, 3), 255, "subject stays opaque")
end

-- Grain with glow retention on: isolated render-noise spikes near the subject
-- average away under the 3x3 gate instead of becoming speckled alpha.
do
	local size = 32
	local white, black, graded, cleanPlate = scene(size, 12, 19, function(x, y)
		return if (x + y * 3) % 7 == 0 then 14 else 0
	end)
	local result = CaptureMath.reverseBlend(white, black, graded, size, size, cleanPlate, nil, true)
	for i = 0, size * size - 1 do
		if not isInside(i, size, 12, 19) then
			expect(channel(result, i, 3), 0, "isolated noise rejected")
		end
	end
end

-- A smooth difference far from the subject (a distant prop flickering, sky
-- shimmer) is outside the glow band and stays transparent.
do
	local size = 64
	local white, black, graded, cleanPlate = scene(size, 28, 35, function(x, y)
		return if x <= 6 and y <= 6 then 80 else 0
	end)
	local result = CaptureMath.reverseBlend(white, black, graded, size, size, cleanPlate, nil, true)
	expect(channel(result, 3 * size + 3, 3), 0, "out-of-band glow rejected")
end

-- Hiding a large bright subject can shift adaptive exposure between the graded
-- subject frame and its clean plate. A coherent whole-frame shift is background,
-- not glow: exposure matching must clear it while preserving a localized effect.
do
	local width, height = 32, 32
	local white = buffer.create(width * height * 4)
	local black = buffer.create(width * height * 4)
	local graded = buffer.create(width * height * 4)
	local cleanPlate = buffer.create(width * height * 4)
	for i = 0, width * height - 1 do
		local o = i * 4
		local x, y = i % width, i // width
		local shade = 20 + (i % 16)
		local inside = x >= 12 and x <= 15 and y >= 12 and y <= 15
		local glow = x >= 16 and x <= 18 and y >= 16 and y <= 18
		for c = 0, 2 do
			buffer.writeu8(white, o + c, if inside then 90 else 255)
			buffer.writeu8(black, o + c, if inside then 90 else 0)
		end
		buffer.writeu8(white, o + 3, 255)
		buffer.writeu8(black, o + 3, 255)
		buffer.writeu8(cleanPlate, o + 0, shade)
		buffer.writeu8(cleanPlate, o + 1, shade + 4)
		buffer.writeu8(cleanPlate, o + 2, shade + 8)
		buffer.writeu8(cleanPlate, o + 3, 255)
		buffer.writeu8(graded, o + 0, shade + 25)
		buffer.writeu8(graded, o + 1, shade + 22)
		buffer.writeu8(graded, o + 2, shade + 20 + (if glow then 60 else 0))
		buffer.writeu8(graded, o + 3, 255)
	end

	local result = CaptureMath.reverseBlend(white, black, graded, width, height, cleanPlate, graded, true)
	local glowPixel = 17 * width + 17
	expect(channel(result, 0, 3), 0, "exposure-shift background alpha")
	expect(channel(result, width * height - 1, 3), 0, "exposure-shift far background alpha")
	expect(channel(result, glowPixel, 2), 255, "exposure-matched glow blue")
	expect(channel(result, glowPixel, 3), 59, "exposure-matched glow alpha", 2)
end

-- Reliability-weighted bleed must not let a one-alpha blue quantisation fringe
-- seed the transparent mip padding when a stable red surface is nearby.
do
	local pixels = buffer.create(3 * 4)
	buffer.writeu8(pixels, 0, 255)
	buffer.writeu8(pixels, 3, 255)
	buffer.writeu8(pixels, 4 + 2, 255)
	buffer.writeu8(pixels, 4 + 3, 1)
	CaptureMath.bleedAlpha(pixels, 3, 1)
	expect(channel(pixels, 1, 2), 255, "visible fringe remains blue")
	expect(channel(pixels, 1, 3), 1, "visible fringe alpha remains intact")
	expect(channel(pixels, 2, 0), 255, "transparent padding uses reliable red seed")
	expect(channel(pixels, 2, 2), 0, "transparent padding rejects blue seed")
	expect(channel(pixels, 2, 3), 0, "bleed preserves transparent alpha")
end

-- resizeAndCrop with transparentOutside: a crop hanging past the source edge
-- reads transparent there instead of smearing the edge pixel outward.
do
	local src = buffer.create(2 * 2 * 4)
	for i = 0, 3 do
		buffer.writeu8(src, i * 4 + 0, 255)
		buffer.writeu8(src, i * 4 + 3, 255)
	end
	local clamped = CaptureMath.resizeAndCrop(src, 2, 2, -2, 0, 4, 2, 4, 2)
	local open = CaptureMath.resizeAndCrop(src, 2, 2, -2, 0, 4, 2, 4, 2, true)
	expect(channel(clamped, 0, 3), 255, "edge clamp default")
	expect(channel(open, 0, 3), 0, "outside reads transparent")
	expect(channel(open, 3, 3), 255, "inside unchanged")
end

-- Opaque square sprite helper: `size` canvas, visible block [x0..x1]x[y0..y1].
local function sprite(size: number, x0: number, y0: number, x1: number, y1: number, alpha: number?): buffer
	local buf = buffer.create(size * size * 4)
	for y = y0, y1 do
		for x = x0, x1 do
			local o = (y * size + x) * 4
			buffer.writeu8(buf, o + 0, 200)
			buffer.writeu8(buf, o + 3, alpha or 255)
		end
	end
	return buf
end

-- alphaBounds finds the inclusive silhouette box and ignores quantisation dust.
do
	local buf = sprite(16, 3, 5, 9, 12)
	buffer.writeu8(buf, (0 * 16 + 15) * 4 + 3, 1) -- dust in a corner
	local x0, y0, x1, y1 = CaptureMath.alphaBounds(buf, 16, 16)
	assert(x0 == 3 and y0 == 5 and x1 == 9 and y1 == 12, "alphaBounds box")
	assert(CaptureMath.alphaBounds(buffer.create(16 * 16 * 4), 16, 16) == nil, "empty image has no bounds")
end

-- Silhouette Fit: an off-centre, loose subject is re-centred and tightened;
-- a subject cut by the frame is left alone (its true bounds are unknown).
do
	-- 64x64 crop region, subject occupies 20x10 in the lower-right quadrant.
	local buf = sprite(64, 36, 40, 55, 49)
	local fit = CaptureMath.silhouetteCrop(buf, 64, 64, 0, 0, 64, 64, 16, 16, 0)
	assert(fit ~= nil, "loose subject should be refined")
	assert(math.abs((fit.x + fit.w / 2) - 46) < 1e-6 and math.abs((fit.y + fit.h / 2) - 45) < 1e-6, "centred on silhouette")
	assert(math.abs(fit.w - 20) < 1e-6 and math.abs(fit.h - 20) < 1e-6, "limiting axis fills the frame")
	assert(fit.dx > 0 and fit.dy > 0 and fit.zoom > 3, "correction direction")
	assert(fit.limited == false, "16px output has source pixels to spare")

	local refined = CaptureMath.resizeAndCrop(buf, 64, 64, fit.x, fit.y, fit.w, fit.h, 16, 16, true)
	local bx0, by0, bx1, by1 = CaptureMath.alphaBounds(refined, 16, 16, 128)
	assert(bx0 == 0 and bx1 == 15, "fills width after refine")
	assert(by0 == 4 and by1 == 11, "vertically centred after refine")

	-- Padding 10% per edge leaves the margin.
	local padded = CaptureMath.silhouetteCrop(buf, 64, 64, 0, 0, 64, 64, 16, 16, 0.1)
	assert(padded and math.abs(padded.w - 25) < 1e-6, "padding widens the crop")

	-- Never zoom past one source pixel per output pixel.
	local big = CaptureMath.silhouetteCrop(buf, 64, 64, 0, 0, 64, 64, 48, 48, 0)
	assert(big and math.abs(big.w - 48) < 1e-6 and big.limited == true, "upscale guard")
	assert(math.abs(big.appliedZoom - 64 / 48) < 1e-6, "crop applies only what pixels allow")
	assert(math.abs(big.zoom - 64 / 20) < 1e-6, "camera still learns the full zoom it needs")

	-- Frame exactly output-sized (Device Simulator supersampling): the crop can
	-- only re-centre, but the camera correction must still ask for the zoom.
	local same = CaptureMath.silhouetteCrop(buf, 64, 64, 0, 0, 64, 64, 64, 64, 0)
	assert(same and math.abs(same.appliedZoom - 1) < 1e-6 and same.zoom > 3 and same.limited, "camera zooms, crop recentres")

	-- Centred but loose and frame-sized: still reported (camera must zoom in).
	local centred = sprite(64, 22, 22, 41, 41)
	local loose = CaptureMath.silhouetteCrop(centred, 64, 64, 0, 0, 64, 64, 64, 64, 0)
	assert(loose and math.abs(loose.zoom - 64 / 20) < 1e-6, "centred loose subject still corrected")

	-- Subject running off the left edge of the crop: keep WYSIWYG.
	local cut = sprite(64, 0, 20, 30, 40)
	assert(CaptureMath.silhouetteCrop(cut, 64, 64, 10, 0, 54, 64, 16, 16, 0) == nil, "clipped subject untouched")

	-- Already tight and centred: no-op.
	local tight = sprite(16, 0, 0, 15, 15)
	assert(CaptureMath.silhouetteCrop(tight, 16, 16, 0, 0, 16, 16, 16, 16, 0) == nil, "nothing to improve")
end

-- Effect-safe fit: content with room is returned untouched; edge-touching
-- content shrinks just enough to keep the margin free.
do
	local roomy = sprite(32, 8, 8, 23, 23)
	local same, changed = CaptureMath.fitWithMargin(roomy, 32, 32, 4)
	assert(same == roomy and changed == false, "roomy content untouched")

	local full = sprite(32, 0, 0, 31, 31)
	local fitted, did = CaptureMath.fitWithMargin(full, 32, 32, 4)
	assert(did == true, "edge-touching content is fitted")
	local x0, y0, x1, y1 = CaptureMath.alphaBounds(fitted, 32, 32, 128)
	assert(x0 >= 4 and y0 >= 4 and x1 <= 27 and y1 <= 27, "margin kept on every side")
	assert(x1 - x0 >= 22, "shrinks only as much as needed")
end

-- Kept-glow captures: the core alpha source drops the soft halo so outlines
-- hug the solid model, while the composited icon still shows the glow.
do
	local size = 24
	local buf = sprite(size, 8, 8, 15, 15)
	for y = 4, 19 do
		for x = 4, 19 do
			local o = (y * size + x) * 4
			if buffer.readu8(buf, o + 3) == 0 then
				buffer.writeu8(buf, o + 2, 255)
				buffer.writeu8(buf, o + 3, 60) -- glow halo
			end
		end
	end
	local core = CaptureMath.coreAlphaSource(buf, size, size)
	expect(channel(core, 5 * size + 5, 3), 0, "halo removed from core")
	expect(channel(core, 10 * size + 10, 3), 255, "solid stays solid")

	local black = Color3 and Color3.new(0, 0, 0) or { R = 0, G = 0, B = 0 }
	local outlined = CaptureMath.applyOutline(buf, size, size, 2, black, 1, core, true)
	-- Directly outside the solid block (inside the halo) the stroke is opaque.
	expect(channel(outlined, 10 * size + 7, 3), 255, "outline hugs the core")
	-- Far halo pixels keep their glow alpha.
	expect(channel(outlined, 4 * size + 4, 3), 60, "halo preserved beyond the stroke")
end

-- Matte sanity check: a working pair is not flagged; identical white/black
-- frames over a sky that the clean plate also shows (the Device Simulator
-- render failure) are flagged; a subject that fills the frame is never flagged.
do
	local size = 64
	local function frames(leak: boolean, fill: boolean)
		local n = size * size * 4
		local white, black = buffer.create(n), buffer.create(n)
		local graded, plate = buffer.create(n), buffer.create(n)
		for y = 0, size - 1 do
			for x = 0, size - 1 do
				local o = (y * size + x) * 4
				local inside = fill or (x >= 24 and x < 40 and y >= 24 and y < 40)
				for c = 0, 2 do
					local sky = if c == 2 then 220 else 160
					if inside then
						buffer.writeu8(white, o + c, 90)
						buffer.writeu8(black, o + c, 90)
						buffer.writeu8(graded, o + c, 90)
						buffer.writeu8(plate, o + c, sky)
					else
						buffer.writeu8(white, o + c, if leak then sky else 255)
						buffer.writeu8(black, o + c, if leak then sky else 0)
						buffer.writeu8(graded, o + c, sky)
						buffer.writeu8(plate, o + c, sky)
					end
				end
			end
		end
		return white, black, graded, plate
	end
	local w, b, g, p = frames(false, false)
	assert(not CaptureMath.matteBackgroundLeaked(w, b, g, p, size, size), "working matte must not be flagged")
	w, b, g, p = frames(true, false)
	assert(CaptureMath.matteBackgroundLeaked(w, b, g, p, size, size), "leaked sky must be flagged")
	w, b, g, p = frames(true, true)
	assert(not CaptureMath.matteBackgroundLeaked(w, b, g, p, size, size), "frame-filling subject must not be flagged")
	-- Stale frames: all four passes identical (subject never hidden).
	w, b, g, p = frames(true, false)
	assert(CaptureMath.matteBackgroundLeaked(g, g, g, g, size, size), "stale identical frames must be flagged")
end

print("CaptureMath synthetic regressions passed")
