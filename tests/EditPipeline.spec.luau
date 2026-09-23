local Math = require("../src/CaptureMath")
local Pipeline = require("../src/EditPipeline").create(Math)
local Presets = require("../src/Presets")
local black = { R = 0, G = 0, B = 0 }
local function solid(w, h)
	local b = buffer.create(w * h * 4)
	for i = 0, w * h - 1 do buffer.writeu32(b, i * 4, 0xff604020) end
	return b
end
local function same(a, b, why) assert(buffer.tostring(a) == buffer.tostring(b), why) end
local function transparentEdges(b, w, h)
	for x = 0, w - 1 do
		assert(buffer.readu8(b, x * 4 + 3) == 0, "top clipped")
		assert(buffer.readu8(b, ((h - 1) * w + x) * 4 + 3) == 0, "bottom clipped")
	end
	for y = 0, h - 1 do
		assert(buffer.readu8(b, y * w * 4 + 3) == 0, "left clipped")
		assert(buffer.readu8(b, (y * w + w - 1) * 4 + 3) == 0, "right clipped")
	end
end
for _, size in {64, 128, 256, 512, 1024} do
	for _, offset in {-7, 7} do
		local v = { effectSpace = "Auto", outlineFollows = "Subject", outlineEnabled = true, outlineThickness = 2,
			outlineOpacity = 1, outlineColor = black, glowEnabled = true, glowRadius = 3, glowColor = black, glowOpacity = 0.8,
			shadowEnabled = true, shadowOffsetX = offset, shadowOffsetY = -offset, shadowBlur = 3, shadowColor = black, shadowOpacity = 0.6 }
		local source = solid(size, size)
		local original = buffer.tostring(source)
		local mask = buffer.create(size * size); buffer.fill(mask, 0, 255)
		local result, margins = Pipeline.render(source, size, size, v, mask, 1, true)
		assert(not margins.limited)
		transparentEdges(result, size, size)
		assert(buffer.tostring(source) == original, "source must remain immutable")
		-- Primitive presets (Batch/Workflow) and Color3-shaped Edit state agree.
		local preset = Presets.sanitizeValues(v)
		preset.outlineColor, preset.glowColor, preset.shadowColor = {0,0,0}, {0,0,0}, {0,0,0}
		same(result, Pipeline.render(source, size, size, preset, mask, 1, true), "preset/manual pixel parity")
	end
end
-- Keep framing preserves the old outline's exact inset/composite pixels.
do
	local source = solid(64, 64)
	local old = Math.bleedAlpha(Math.applyOutline(source, 64, 64, 4, black, 1), 64, 64)
	local v = Presets.sanitizeValues({ outlineEnabled = true, outlineThickness = 4, outlineOpacity = 1 })
	assert(v.outlineFollows == "Subject + glow" and v.effectSpace == "Keep framing")
	same(old, Pipeline.render(source, 64, 64, v, nil, 1, true), "legacy framing pixels")
	same(source, Pipeline.render(source, 64, 64, {effectSpace="Auto"}, nil, 1, true), "disabled effects never inset")
end
-- A glow outside the shape does not gain the subject stroke; holes survive.
do
	local w = 64
	local source, mask = buffer.create(w*w*4), buffer.create(w*w)
	for y = 18,45 do for x = 18,45 do
		local hole = x >= 26 and x <= 37 and y >= 26 and y <= 37
		if not hole then local i=y*w+x; buffer.writeu32(source,i*4,0xffffffff); buffer.writeu8(mask,i,255) end
	end end
	for x=5,12 do buffer.writeu32(source,(32*w+x)*4,0x60ff0000) end
	local v={outlineEnabled=true,outlineThickness=2,outlineOpacity=1,outlineColor=black,outlineFollows="Subject",effectSpace="Keep framing"}
	local subject=Pipeline.render(source,w,w,v,mask,1,true)
	v.outlineFollows="Subject + glow"
	local glow=Pipeline.render(source,w,w,v,mask,1,true)
	assert(buffer.readu8(subject,(32*w+32)*4+3)==0,"hole should stay open")
	assert(buffer.tostring(subject)~=buffer.tostring(glow),"shape and full-alpha outlines must differ")
end
-- Small extreme outputs explain the cap; 4K margin calculation is bounded.
do
	local m = Pipeline.margins({outlineEnabled=true,outlineThickness=16,outlineOpacity=1,glowEnabled=true,glowRadius=32,glowOpacity=1},64,64,1)
	assert(m.limited and m.left + m.right < 64)
	local large=Pipeline.margins({shadowEnabled=true,shadowBlur=32,shadowOffsetX=-24,shadowOffsetY=24,shadowOpacity=1},4096,4096,1)
	assert(not large.limited and large.left==57 and large.bottom==57)
end
print("EditPipeline parity, margins, legacy and mask regressions passed")
