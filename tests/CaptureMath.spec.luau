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

print("CaptureMath synthetic regressions passed")
