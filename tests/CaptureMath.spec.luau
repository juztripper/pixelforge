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

print("CaptureMath synthetic regressions passed")

-- Empty-space quantisation is suppressed without connecting detached effects
-- to the subject. The mask remains geometric even when graded glow survives.
do
	local w,h=32,32
	local white,black,graded,plate=buffer.create(w*h*4),buffer.create(w*h*4),buffer.create(w*h*4),buffer.create(w*h*4)
	for i=0,w*h-1 do
		buffer.writeu32(white,i*4,0xffffffff)
		buffer.writeu32(plate,i*4,0xff202020)
		buffer.writeu32(graded,i*4,0xff202020)
		-- Sparse one-to-six-byte differences in areas known to be empty.
		if i%17==0 then buffer.writeu8(graded,i*4+1,32+1+i%6) end
	end
	for y=10,15 do for x=10,15 do
		local i=y*w+x
		buffer.writeu8(graded,i*4+2,62)
	end end
	local edge=24*w+24
	buffer.writeu32(white,edge*4,0xff808080)
	buffer.writeu32(graded,edge*4,0xff607080)
	local detached=4*w+25
	buffer.writeu8(graded,detached*4,160)
	local result,shape=CaptureMath.reverseBlend(white,black,graded,w,h,plate)
	local inplace,inplaceMask=CaptureMath.reverseBlend(white,black,graded,w,h,plate,graded)
	assert(buffer.tostring(result)==buffer.tostring(inplace),"confidence must support aliased output")
	assert(buffer.tostring(shape)==buffer.tostring(inplaceMask))
	for i=0,w*h-1 do
		local x,y=i%w,math.floor(i/w)
		if not (x>=10 and x<=15 and y>=10 and y<=15) and i~=edge and i~=detached then
			assert(channel(result,i,3)==0,"empty background must have zero alpha: "..i)
		end
	end
	expect(buffer.readu8(shape,edge),127,"geometric antialias",1)
	expect(buffer.readu8(shape,detached),0,"graded-only particle is outside subject mask")
	assert(channel(result,detached,3)>100,"detached VFX retained")
	assert(channel(result,12*w+12,3)>20,"coherent glow retained")
end
