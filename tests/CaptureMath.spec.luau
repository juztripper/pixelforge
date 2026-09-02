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

-- A glow exists only in the graded subject pass: the linear matte pair sees no
-- coverage there. The clean-plate difference must union it into alpha instead
-- of clipping the WYSIWYG Bloom/Blur/SunRays fringe.
do
	local white = makePixel(255, 255, 255, 255)
	local black = makePixel(0, 0, 0, 255)
	local graded = makePixel(0, 0, 102, 255)
	local cleanPlate = makePixel(0, 0, 0, 255)
	local result = CaptureMath.reverseBlend(white, black, graded, 1, 1, cleanPlate, graded)
	assert(result == graded, "reverseBlend should support in-place graded output")
	expect(channel(result, 0, 0), 0, "outer-glow red")
	expect(channel(result, 0, 1), 0, "outer-glow green")
	expect(channel(result, 0, 2), 255, "outer-glow blue")
	expect(channel(result, 0, 3), 102, "outer-glow alpha")
end

-- Screenshot quantisation at or below the two-byte noise floor must not invent
-- a visible coloured stroke where both matte passes say background.
do
	local white = makePixel(255, 255, 255, 255)
	local black = makePixel(0, 0, 0, 255)
	local graded = makePixel(0, 2, 0, 255)
	local cleanPlate = makePixel(0, 0, 0, 255)
	local result = CaptureMath.reverseBlend(white, black, graded, 1, 1, cleanPlate)
	expect(channel(result, 0, 0), 0, "noise red")
	expect(channel(result, 0, 1), 0, "noise green")
	expect(channel(result, 0, 2), 0, "noise blue")
	expect(channel(result, 0, 3), 0, "noise alpha")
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
	local glowPixel = 17 * width + 17
	for i = 0, width * height - 1 do
		local o = i * 4
		local shade = 20 + (i % 16)
		buffer.writeu8(white, o + 0, 255)
		buffer.writeu8(white, o + 1, 255)
		buffer.writeu8(white, o + 2, 255)
		buffer.writeu8(white, o + 3, 255)
		buffer.writeu8(black, o + 3, 255)
		buffer.writeu8(cleanPlate, o + 0, shade)
		buffer.writeu8(cleanPlate, o + 1, shade + 4)
		buffer.writeu8(cleanPlate, o + 2, shade + 8)
		buffer.writeu8(cleanPlate, o + 3, 255)
		buffer.writeu8(graded, o + 0, shade + 25)
		buffer.writeu8(graded, o + 1, shade + 22)
		buffer.writeu8(graded, o + 2, shade + 20 + (if i == glowPixel then 60 else 0))
		buffer.writeu8(graded, o + 3, 255)
	end

	local result = CaptureMath.reverseBlend(white, black, graded, width, height, cleanPlate, graded)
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

-- Outline must not bilinear-blur an icon that already has transparent padding.
do
	local width, height = 16, 16
	local src = buffer.create(width * height * 4)
	-- 6x6 opaque red square inset by 5px so a 2px stroke has room.
	for y = 5, 10 do
		for x = 5, 10 do
			local o = (y * width + x) * 4
			buffer.writeu8(src, o + 0, 200)
			buffer.writeu8(src, o + 1, 40)
			buffer.writeu8(src, o + 2, 40)
			buffer.writeu8(src, o + 3, 255)
		end
	end
	local before = channel(src, 7 * width + 7, 0)
	local outlined = CaptureMath.applyOutline(src, width, height, 2, { R = 0, G = 0, B = 0 }, 1)
	expect(channel(outlined, 7 * width + 7, 0), before, "padded interior RGB stays sharp")
	expect(channel(outlined, 7 * width + 7, 3), 255, "padded interior stays opaque")
	-- A pixel just outside the square should pick up the black stroke.
	local outside = 4 * width + 7
	expect(channel(outlined, outside, 3), 255, "stroke appears outside the silhouette")
	expect(channel(outlined, outside, 0), 0, "stroke is black", 2)
end

-- Edge-touching silhouettes still get a full-width stroke via inset.
do
	local width, height = 8, 8
	local src = buffer.create(width * height * 4)
	for y = 0, height - 1 do
		for x = 0, width - 1 do
			local o = (y * width + x) * 4
			buffer.writeu8(src, o + 0, 0)
			buffer.writeu8(src, o + 1, 180)
			buffer.writeu8(src, o + 2, 0)
			buffer.writeu8(src, o + 3, 255)
		end
	end
	local outlined = CaptureMath.applyOutline(src, width, height, 1, { R = 1, G = 1, B = 1 }, 1)
	-- After inset, the outer ring should be stroke (white) rather than empty.
	assert(channel(outlined, 0, 3) > 0, "edge-touching silhouette still has a visible stroke")
end

-- bloomHalo scales recovered glow alpha; omitted arg keeps the legacy full fringe.
do
	local white = makePixel(255, 255, 255, 255)
	local black = makePixel(0, 0, 0, 255)
	local graded = makePixel(0, 0, 102, 255)
	local cleanPlate = makePixel(0, 0, 0, 255)
	local half = CaptureMath.reverseBlend(white, black, graded, 1, 1, cleanPlate, nil, 0.5)
	expect(channel(half, 0, 3), 51, "half bloomHalo halves effect alpha")
	local none = CaptureMath.reverseBlend(white, black, graded, 1, 1, cleanPlate, nil, 0)
	expect(channel(none, 0, 3), 0, "zero bloomHalo drops flash fringe")
end

print("CaptureMath synthetic regressions passed")
