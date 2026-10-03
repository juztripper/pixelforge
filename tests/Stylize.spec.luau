-- Synthetic regression coverage for the whole-icon art styles.
-- Run with: luau tests/Stylize.spec.luau

local Stylize = require("../src/Stylize")

local function px(buf: buffer, w: number, x: number, y: number, c: number): number
	return buffer.readu8(buf, (y * w + x) * 4 + c)
end

local function setPx(buf: buffer, w: number, x: number, y: number, r: number, g: number, b: number, a: number)
	local o = (y * w + x) * 4
	buffer.writeu8(buf, o, r)
	buffer.writeu8(buf, o + 1, g)
	buffer.writeu8(buf, o + 2, b)
	buffer.writeu8(buf, o + 3, a)
end

local function equalBuffers(a: buffer, b: buffer): boolean
	return buffer.len(a) == buffer.len(b) and buffer.tostring(a) == buffer.tostring(b)
end

-- A soft-edged disc (anti-aliased rim) with a colour gradient and a hard
-- internal luminance step, over transparent pixels holding garbage RGB.
local function makeSubject(w: number, h: number): buffer
	local buf = buffer.create(w * h * 4)
	local cx, cy, radius = w / 2, h / 2, math.min(w, h) * 0.4
	for y = 0, h - 1 do
		for x = 0, w - 1 do
			local d = math.sqrt((x + 0.5 - cx) ^ 2 + (y + 0.5 - cy) ^ 2)
			local a = math.clamp(math.floor((radius - d + 0.5) * 255 / 2 + 0.5), 0, 255)
			local r = math.floor(x / w * 255)
			local g = if x < cx then 40 else 210
			local b = math.floor(y / h * 255)
			if a == 0 then
				r, g, b = 13, 250, 77
			end
			setPx(buf, w, x, y, r, g, b, a)
		end
	end
	return buf
end

local function alphaOnly(buf: buffer, w: number, h: number): string
	local parts = table.create(w * h)
	for i = 0, w * h - 1 do
		parts[i + 1] = string.char(buffer.readu8(buf, i * 4 + 3))
	end
	return table.concat(parts)
end

-- Original returns an equal but distinct buffer; no mode mutates src.
do
	local w, h = 24, 24
	local src = makeSubject(w, h)
	local snapshot = buffer.tostring(src)
	local out = Stylize.apply(src, w, h, { styleMode = "Original" })
	assert(out ~= src, "Original must return a new buffer")
	assert(equalBuffers(out, src), "Original must copy pixels exactly")
	assert(not Stylize.isActive({ styleMode = "Original" }), "Original is inactive")
	assert(not Stylize.isActive({ styleMode = "Bogus" }), "unknown mode is inactive")
	for _, mode in Stylize.MODES do
		local styled = Stylize.apply(src, w, h, { styleMode = mode })
		assert(styled ~= src, mode .. " must return a new buffer")
		assert(buffer.len(styled) == w * h * 4, mode .. " output size")
		assert(buffer.tostring(src) == snapshot, mode .. " mutated src")
		if mode ~= "Original" then
			assert(Stylize.isActive({ styleMode = mode }), mode .. " should be active")
		end
	end
	local unknown = Stylize.apply(src, w, h, { styleMode = "Watercolor" })
	assert(unknown ~= src and equalBuffers(unknown, src), "unknown mode copies")
end

-- Alpha-preserving modes keep a soft edge byte-for-byte, at any scale.
do
	local w, h = 40, 40
	local src = makeSubject(w, h)
	local srcAlpha = alphaOnly(src, w, h)
	for _, mode in { "Silhouette", "Cel shade", "Duotone", "Halftone" } do
		for _, scale in { 1, 0.5, 0.1 } do
			local out = Stylize.apply(src, w, h, { styleMode = mode, styleAmount = 1, styleSize = 4 }, scale)
			assert(alphaOnly(out, w, h) == srcAlpha, mode .. " must preserve alpha at scale " .. scale)
		end
		assert(not Stylize.changesAlpha({ styleMode = mode }), mode .. " reports no alpha change")
		assert(Stylize.paddingPx({ styleMode = mode }) == 0, mode .. " needs no padding")
	end
	assert(Stylize.changesAlpha({ styleMode = "Pixel art" }), "Pixel art changes alpha")
	assert(Stylize.changesAlpha({ styleMode = "Sketch" }), "Sketch contour changes alpha")
	assert(Stylize.paddingPx({ styleMode = "Sketch", styleSize = 3 }) == 3, "Sketch padding = stroke width")
	assert(Stylize.paddingPx({ styleMode = "Sketch", styleSize = 30 }) == 8, "Sketch padding clamps to 8")
end

-- Silhouette at amount 1 is exactly colorA wherever visible.
do
	local w, h = 32, 32
	local src = makeSubject(w, h)
	local out = Stylize.apply(src, w, h, {
		styleMode = "Silhouette",
		styleAmount = 1,
		styleColorA = { R = 0.2, G = 0.4, B = 1 },
	})
	for i = 0, w * h - 1 do
		if buffer.readu8(out, i * 4 + 3) > 0 then
			assert(buffer.readu8(out, i * 4) == 51, "silhouette red")
			assert(buffer.readu8(out, i * 4 + 1) == 102, "silhouette green")
			assert(buffer.readu8(out, i * 4 + 2) == 255, "silhouette blue")
		end
	end
end

-- Pixel art: binary alpha, uniform blocks, and preview/export block agreement.
do
	local w, h = 64, 64
	local src = buffer.create(w * h * 4)
	for y = 0, h - 1 do
		for x = 0, w - 1 do
			local inside = (x - 31.5) ^ 2 + (y - 31.5) ^ 2 < 26 ^ 2
			setPx(src, w, x, y, (x * 37 + y * 11) % 256, (x * 5 + y * 23) % 256, (x * y) % 256, if inside then 255 else 0)
		end
	end
	local v = { styleMode = "Pixel art", styleSize = 8, styleDetail = 1 }
	local big = Stylize.apply(src, w, h, v)
	for i = 0, w * h - 1 do
		local a = buffer.readu8(big, i * 4 + 3)
		assert(a == 0 or a == 255, "pixel art alpha must be binary")
	end
	-- 64 / 2 = 32 is a multiple of 8, so blocks are exactly the 8x8 tiles.
	for by = 0, 7 do
		for bx = 0, 7 do
			for c = 0, 3 do
				local ref = px(big, w, bx * 8, by * 8, c)
				for y = by * 8, by * 8 + 7 do
					for x = bx * 8, bx * 8 + 7 do
						assert(px(big, w, x, y, c) == ref, "pixel art block must be uniform")
					end
				end
			end
		end
	end

	-- A 4x box-downscaled copy rendered at pxScale 0.25 shows the same blocks.
	local sw, sh = 16, 16
	local small = buffer.create(sw * sh * 4)
	for y = 0, sh - 1 do
		for x = 0, sw - 1 do
			local sums = { 0, 0, 0, 0 }
			for yy = 0, 3 do
				for xx = 0, 3 do
					local a = px(src, w, x * 4 + xx, y * 4 + yy, 3)
					for c = 0, 2 do
						sums[c + 1] += px(src, w, x * 4 + xx, y * 4 + yy, c) * a
					end
					sums[4] += a
				end
			end
			local a = sums[4]
			setPx(
				small,
				sw,
				x,
				y,
				if a > 0 then math.floor(sums[1] / a + 0.5) else 0,
				if a > 0 then math.floor(sums[2] / a + 0.5) else 0,
				if a > 0 then math.floor(sums[3] / a + 0.5) else 0,
				math.floor(a / 16 + 0.5)
			)
		end
	end
	local preview = Stylize.apply(small, sw, sh, v, 0.25)
	for by = 0, 7 do
		for bx = 0, 7 do
			local bigA = px(big, w, bx * 8, by * 8, 3)
			local smallA = px(preview, sw, bx * 2, by * 2, 3)
			assert(bigA == smallA, string.format("block %d,%d alpha agrees", bx, by))
			if bigA == 255 then
				for c = 0, 2 do
					local d = math.abs(px(big, w, bx * 8, by * 8, c) - px(preview, sw, bx * 2, by * 2, c))
					assert(d <= 18, string.format("block %d,%d channel %d agrees (diff %d)", bx, by, c, d))
				end
			end
			for c = 0, 3 do
				local ref = px(preview, sw, bx * 2, by * 2, c)
				assert(px(preview, sw, bx * 2 + 1, by * 2 + 1, c) == ref, "preview block uniform")
			end
		end
	end
end

-- Sketch: ink on a sharp internal step, none on flat areas, transparent stays
-- transparent, and detail 0 keeps only the contour.
do
	local w, h = 32, 32
	local src = buffer.create(w * h * 4)
	for y = 0, h - 1 do
		for x = 0, w - 1 do
			local v = if x < 16 then 30 else 230
			setPx(src, w, x, y, v, v, v, 255)
		end
	end
	local v = {
		styleMode = "Sketch",
		styleKeepColors = false,
		styleAmount = 1,
		styleSize = 1,
		styleDetail = 0.6,
	}
	local out = Stylize.apply(src, w, h, v)
	assert(px(out, w, 15, 16, 0) < 128 or px(out, w, 16, 16, 0) < 128, "ink along the luminance step")
	for _, x in { 3, 8, 24, 28 } do
		assert(px(out, w, x, 16, 0) == 255, "flat paper region carries no ink at x=" .. x)
		assert(px(out, w, x, 16, 3) == 255, "interior alpha preserved")
	end

	local empty = buffer.create(w * h * 4)
	for i = 0, w * h - 1 do
		buffer.writeu8(empty, i * 4, 200)
	end
	local emptyOut = Stylize.apply(empty, w, h, v)
	for i = 0, w * h - 1 do
		assert(buffer.readu8(emptyOut, i * 4 + 3) == 0, "transparent image stays transparent")
	end

	-- Opaque square (with the same internal step) in a transparent field.
	local square = buffer.create(w * h * 4)
	for y = 8, 23 do
		for x = 8, 23 do
			local g = if x < 16 then 30 else 230
			setPx(square, w, x, y, g, g, g, 255)
		end
	end
	local contourOnly = Stylize.apply(square, w, h, {
		styleMode = "Sketch",
		styleKeepColors = false,
		styleAmount = 1,
		styleSize = 2,
		styleDetail = 0,
	})
	assert(px(contourOnly, w, 16, 16, 0) == 255 and px(contourOnly, w, 15, 16, 0) == 255, "detail 0 drops interior edges")
	assert(px(contourOnly, w, 8, 16, 0) < 64, "contour inks the silhouette edge")
	assert(px(contourOnly, w, 7, 16, 3) > 128, "contour stroke grows alpha outside")
	assert(px(contourOnly, w, 2, 16, 3) == 0, "far background stays transparent")
	assert(px(contourOnly, w, 12, 12, 3) == 255, "interior alpha preserved")
end

-- Duotone endpoints.
do
	local src = buffer.create(2 * 4)
	setPx(src, 2, 0, 0, 0, 0, 0, 255)
	setPx(src, 2, 1, 0, 255, 255, 255, 255)
	local out = Stylize.apply(src, 2, 1, {
		styleMode = "Duotone",
		styleAmount = 1,
		styleColorA = { R = 0.2, G = 0, B = 0.4 },
		styleColorB = { R = 1, G = 0.8, B = 0 },
	})
	assert(px(out, 2, 0, 0, 0) == 51 and px(out, 2, 0, 0, 1) == 0 and px(out, 2, 0, 0, 2) == 102, "black -> colorA")
	assert(px(out, 2, 1, 0, 0) == 255 and px(out, 2, 1, 0, 1) == 204 and px(out, 2, 1, 0, 2) == 0, "white -> colorB")
end

-- Halftone: darker cells draw bigger dots; paper between dots.
do
	local w, h = 48, 16
	local src = buffer.create(w * h * 4)
	for y = 0, h - 1 do
		for x = 0, w - 1 do
			local v = if x < 24 then 20 else 235
			setPx(src, w, x, y, v, v, v, 255)
		end
	end
	local out = Stylize.apply(src, w, h, {
		styleMode = "Halftone",
		styleSize = 8,
		styleAmount = 0.5,
		styleKeepColors = false,
	})
	local function inkCount(x0: number, x1: number): number
		local n = 0
		for y = 0, h - 1 do
			for x = x0, x1 do
				if px(out, w, x, y, 0) < 128 then
					n += 1
				end
			end
		end
		return n
	end
	assert(inkCount(0, 23) > inkCount(24, 47) * 3, "dark side carries far more dot ink")
	assert(px(out, w, 24, 0, 0) == 255, "paper shows at a light cell corner")
end

-- Garbage field values never error.
do
	local w, h = 12, 12
	local src = makeSubject(w, h)
	local garbage = {
		styleSize = 0 / 0,
		styleAmount = "lots",
		styleDetail = math.huge,
		styleColorA = "red",
		styleColorB = { R = 0 / 0, G = "g", B = -math.huge },
		styleKeepColors = "yes",
	}
	for _, mode in Stylize.MODES do
		garbage.styleMode = mode
		for _, scale in { 0 / 0, -1, 0, math.huge, 1e-9, 0.37 } do
			Stylize.apply(src, w, h, garbage, scale)
		end
		Stylize.apply(src, w, h, { styleMode = mode, styleSize = 1e12, styleAmount = -5, styleDetail = -1 })
		Stylize.isActive(garbage)
		Stylize.changesAlpha(garbage)
		Stylize.paddingPx(garbage)
	end
	Stylize.apply(src, w, h, nil)
	Stylize.apply(src, w, h, 5 :: any)
	Stylize.apply(src, w, h, { styleMode = 42 })
	assert(Stylize.paddingPx(nil) == 0 and not Stylize.isActive(nil), "nil fields are inert")
end

-- Rough performance smoke test (512x512).
do
	local w, h = 512, 512
	local src = makeSubject(w, h)
	for _, mode in Stylize.MODES do
		local v = { styleMode = mode, styleSize = if mode == "Sketch" then 3 else 8 }
		local t0 = os.clock()
		Stylize.apply(src, w, h, v)
		local elapsed = os.clock() - t0
		print(string.format("  %-10s 512x512: %.3fs", mode, elapsed))
		assert(elapsed < 3, mode .. " is far too slow")
	end
end

print("Stylize synthetic regressions passed")
