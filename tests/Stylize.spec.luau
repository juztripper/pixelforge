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
	-- styleSize is a percent of the export's long side.
	local sketch = { styleMode = "Sketch", styleSize = 0.5 }
	assert(math.abs(Stylize.paddingPx(sketch, 600) - 3) < 1e-9, "Sketch padding = stroke width")
	assert(math.abs(Stylize.paddingPx(sketch, 4096) - 20.48) < 1e-9, "Sketch padding scales with the export")
	assert(Stylize.paddingPx({ styleMode = "Sketch", styleSize = 0.01 }, 64) == 1, "stroke never thinner than 1px")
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
	local v = { styleMode = "Pixel art", styleSize = 12.5, styleDetail = 1 } -- 8px on 64px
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
		styleSize = 3.125, -- 1px on 32px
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
		styleSize = 6.25, -- 2px on 32px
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
		styleSize = 50 / 3, -- 8px cells on 48px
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

-- Relative sizes: the same percent draws the same grid at any export size, and
-- a downscaled preview of a big export shows the export's grid.
do
	local function blockSize(buf: buffer, w: number): number
		-- Width of the run of identical pixels starting at the image centre.
		local y = w // 2
		local x0 = w // 2
		local n = 1
		while x0 + n < w do
			local same = true
			for c = 0, 3 do
				if px(buf, w, x0 + n, y, c) ~= px(buf, w, x0, y, c) then
					same = false
				end
			end
			if not same then
				break
			end
			n += 1
		end
		return n
	end
	local function noisy(w: number): buffer
		local buf = buffer.create(w * w * 4)
		for y = 0, w - 1 do
			for x = 0, w - 1 do
				setPx(buf, w, x, y, (x * 37 + y * 11) % 256, (x * 5 + y * 23) % 256, (x * y) % 256, 255)
			end
		end
		return buf
	end
	local v = { styleMode = "Pixel art", styleSize = 12.5, styleDetail = 1 }
	assert(blockSize(Stylize.apply(noisy(64), 64, 64, v), 64) == 8, "12.5% of 64px = 8px blocks")
	assert(blockSize(Stylize.apply(noisy(128), 128, 128, v), 128) == 16, "12.5% of 128px = 16px blocks")
	-- A 128px render previewing a 512px export (pxScale 0.25): 64px export
	-- blocks show as 16px.
	assert(blockSize(Stylize.apply(noisy(128), 128, 128, v, 0.25), 128) == 16, "preview follows the export grid")
	-- Tiny icons keep a readable minimum.
	assert(blockSize(Stylize.apply(noisy(32), 32, 32, { styleMode = "Pixel art", styleSize = 0.5 }), 32) == 2, "pixel art >= 2px")
	assert(math.abs(Stylize.exportLongSide(128, 72, 0.25) - 512) < 1e-9, "export long side from a preview")
end

-- Picking a mode on fresh values applies exactly its starting values, and those
-- read clearly on a 512px capture (the 2.5.0 defaults were 2px pixels, 3px
-- dots, a 75% fill and a grey duotone).
do
	local fresh = { styleMode = "Original", styleLastMode = "Original" }
	for _, mode in Stylize.MODES do
		local changes = Stylize.modeChanges(fresh, mode)
		assert(changes.styleMode == mode, mode .. " sets styleMode")
		local fields = Stylize.MODE_FIELDS[mode]
		if mode == "Original" then
			assert(fields == nil and changes.styleLastMode == nil, "Original has no starting values")
		else
			assert(changes.styleLastMode == mode, mode .. " records the mode the fields belong to")
			for key, spec in fields do
				local value = changes[key]
				if type(spec.default) == "table" then
					assert(value.R == spec.default.R and value.G == spec.default.G and value.B == spec.default.B, mode .. " " .. key)
					assert(value ~= spec.default, "starting colours are copies")
				else
					assert(value == spec.default, mode .. " " .. key)
				end
			end
			for key in changes do
				assert(key == "styleMode" or key == "styleLastMode" or fields[key], mode .. " touches only its fields: " .. key)
			end
		end
	end

	local function startOf(mode: string)
		local v = Stylize.modeChanges(fresh, mode)
		return v
	end
	-- Missing fields render as the mode's starting values.
	local src = makeSubject(64, 64)
	for _, mode in Stylize.MODES do
		local explicit = Stylize.apply(src, 64, 64, startOf(mode))
		local implicit = Stylize.apply(src, 64, 64, { styleMode = mode })
		assert(equalBuffers(explicit, implicit), mode .. " falls back to its starting values")
	end

	-- 512px export: a 3px sketch line, 13px pixels and 10px dot cells.
	assert(Stylize.paddingPx(startOf("Sketch"), 512) >= 3, "sketch line reads at 512px")
	local grey = buffer.create(512 * 512 * 4)
	for i = 0, 512 * 512 - 1 do
		buffer.writeu32(grey, i * 4, 0xFFDCDCDC)
	end
	local dots = Stylize.apply(grey, 512, 512, startOf("Halftone"))
	local starts = {}
	for x = 257, 511 do
		-- Row 261 runs through the centres of the cells right of the middle.
		if px(dots, 512, x, 261, 0) < 240 and px(dots, 512, x - 1, 261, 0) >= 240 then
			table.insert(starts, x)
		end
	end
	assert(#starts >= 20, "separate dots along the row")
	for i = 2, #starts do
		assert(starts[i] - starts[i - 1] == 10, "2% of 512px = 10px dot cells")
	end
	local opaque = buffer.create(512 * 4)
	for x = 0, 511 do
		setPx(opaque, 512, x, 0, (x * 37) % 256, (x * 11) % 256, (x * 5) % 256, 255)
	end
	local function runLength(buf: buffer, w: number, x0: number): number
		local n = 1
		while x0 + n < w and px(buf, w, x0 + n, 0, 0) == px(buf, w, x0, 0, 0) and px(buf, w, x0 + n, 0, 1) == px(buf, w, x0, 0, 1) do
			n += 1
		end
		return n
	end
	assert(runLength(Stylize.apply(opaque, 512, 1, startOf("Pixel art")), 512, 256) == 13, "2.5% of 512px = 13px pixels")

	-- Silhouette is a solid shape, not a 75% tint.
	local solid = Stylize.apply(src, 64, 64, startOf("Silhouette"))
	local fill = Stylize.MODE_FIELDS.Silhouette.styleColorA.default
	for i = 0, 64 * 64 - 1 do
		if buffer.readu8(solid, i * 4 + 3) > 0 then
			assert(buffer.readu8(solid, i * 4) == math.floor(fill.R * 255 + 0.5), "solid silhouette red")
			assert(buffer.readu8(solid, i * 4 + 2) == math.floor(fill.B * 255 + 0.5), "solid silhouette blue")
		end
	end

	-- Duotone spans a real colour pair, not black to white.
	local ends = buffer.create(2 * 4)
	setPx(ends, 2, 0, 0, 0, 0, 0, 255)
	setPx(ends, 2, 1, 0, 255, 255, 255, 255)
	local duo = Stylize.apply(ends, 2, 1, startOf("Duotone"))
	assert(px(duo, 2, 0, 0, 2) > px(duo, 2, 0, 0, 0) + 40, "shadows are blue")
	assert(px(duo, 2, 1, 0, 1) > 200 and px(duo, 2, 1, 0, 0) < px(duo, 2, 1, 0, 2), "highlights are light cyan")

	-- Sketch starts on paper so it never looks like the original.
	local flat = buffer.create(16 * 16 * 4)
	for i = 0, 16 * 16 - 1 do
		buffer.writeu32(flat, i * 4, 0xFF2050C0)
	end
	local paper = Stylize.apply(flat, 16, 16, startOf("Sketch"))
	assert(px(paper, 16, 8, 8, 0) == 255 and px(paper, 16, 8, 8, 2) == 255, "flat area is paper")
end

-- Switching modes: starting values replace untouched fields; hand-tuned values
-- survive only into a mode that uses the field the same way, and a round trip
-- through Original keeps everything.
do
	local function apply(values: any, mode: string): any
		for key, value in Stylize.modeChanges(values, mode) do
			values[key] = value
		end
		return values
	end
	local fresh = { styleMode = "Original", styleLastMode = "Original" }
	local pixel = Stylize.MODE_FIELDS["Pixel art"]
	local halftone = Stylize.MODE_FIELDS.Halftone

	-- Untouched: each switch shows the new mode's starting values.
	local v = apply(table.clone(fresh), "Pixel art")
	assert(v.styleSize == pixel.styleSize.default and v.styleDetail == pixel.styleDetail.default)
	apply(v, "Halftone")
	assert(v.styleSize == halftone.styleSize.default, "untouched cell size takes the halftone start")
	assert(v.styleAmount == halftone.styleAmount.default and v.styleKeepColors == true)
	apply(v, "Sketch")
	assert(v.styleKeepColors == false and v.styleSize == Stylize.MODE_FIELDS.Sketch.styleSize.default)

	-- Tuned cell size follows Pixel art -> Halftone (same role) but never
	-- becomes a Sketch line width.
	v = apply(table.clone(fresh), "Pixel art")
	v.styleSize = 4
	local toHalftone = Stylize.modeChanges(v, "Halftone")
	assert(toHalftone.styleSize == nil, "tuned cell size carries to halftone dots")
	local toSketch = Stylize.modeChanges(v, "Sketch")
	assert(toSketch.styleSize == Stylize.MODE_FIELDS.Sketch.styleSize.default, "cell size is not a line width")

	-- Ink colour carries Sketch -> Cel shade; a silhouette fill does not become ink.
	v = apply(table.clone(fresh), "Sketch")
	v.styleColorA = { R = 0.5, G = 0.1, B = 0.1 }
	assert(Stylize.modeChanges(v, "Cel shade").styleColorA == nil, "tuned ink colour carries")
	v = apply(table.clone(fresh), "Silhouette")
	v.styleColorA = { R = 1, G = 1, B = 1 }
	assert(Stylize.modeChanges(v, "Sketch").styleColorA ~= nil, "white fill never becomes ink")

	-- Before/after through Original keeps every tuned value, booleans included.
	v = apply(table.clone(fresh), "Halftone")
	v.styleKeepColors = false
	v.styleSize = 3.3
	apply(v, "Original")
	assert(v.styleMode == "Original" and v.styleLastMode == "Halftone")
	local back = Stylize.modeChanges(v, "Halftone")
	for key in back do
		assert(key == "styleMode" or key == "styleLastMode", "returning keeps " .. key)
	end
	-- ... and leaving for another mode from Original still knows what was tuned.
	local viaOriginal = Stylize.modeChanges(v, "Pixel art")
	assert(viaOriginal.styleSize == nil, "tuned cell size carries via Original")
	assert(viaOriginal.styleDetail == pixel.styleDetail.default)

	-- Re-picking the active mode changes nothing.
	v = apply(table.clone(fresh), "Duotone")
	v.styleAmount = 0.3
	local same = Stylize.modeChanges(v, "Duotone")
	assert(same.styleAmount == nil and same.styleColorA == nil, "re-pick keeps tuning")

	-- Colours compare as bytes (Color3 stores float32), and garbage is never
	-- mistaken for tuning.
	v = apply(table.clone(fresh), "Sketch")
	v.styleColorA = { R = 1e-9, G = 0, B = 2e-9 }
	assert(Stylize.modeChanges(v, "Cel shade").styleColorA ~= nil, "float noise is still the starting colour")
	v.styleAmount = 0 / 0
	v.styleSize = "wide"
	v.styleKeepColors = "yes"
	local repaired = Stylize.modeChanges(v, "Halftone")
	assert(repaired.styleKeepColors == true and repaired.styleSize == halftone.styleSize.default)

	-- Fields that are not this mode's are untouched; hostile inputs degrade.
	assert(Stylize.modeChanges(nil, "Pixel art").styleSize == pixel.styleSize.default)
	assert(Stylize.modeChanges({ styleMode = 42, styleLastMode = {} }, "Bogus").styleMode == "Original")
end

-- Cel shade reads its bands from styleBands (styleSize is a pixel size) and
-- its ink widens with the export like every other size.
do
	local w, h = 48, 8
	local ramp = buffer.create(w * h * 4)
	for y = 0, h - 1 do
		for x = 0, w - 1 do
			local g = math.floor(x / (w - 1) * 255 + 0.5)
			setPx(ramp, w, x, y, g, g, g, 255)
		end
	end
	local function levels(buf: buffer): number
		local seen, n = {}, 0
		for x = 0, w - 1 do
			local g = px(buf, w, x, 4, 1)
			if not seen[g] then
				seen[g] = true
				n += 1
			end
		end
		return n
	end
	local two = Stylize.apply(ramp, w, h, { styleMode = "Cel shade", styleBands = 2, styleAmount = 0 })
	local six = Stylize.apply(ramp, w, h, { styleMode = "Cel shade", styleBands = 6, styleAmount = 0 })
	assert(levels(two) < levels(six), "more bands, more levels")
	local sized = Stylize.apply(ramp, w, h, { styleMode = "Cel shade", styleBands = 2, styleAmount = 0, styleSize = 30 })
	assert(equalBuffers(two, sized), "styleSize does not change cel bands")

	local function inkMass(long: number): number
		local sw, sh = long, 16
		local step = buffer.create(sw * sh * 4)
		for y = 0, sh - 1 do
			for x = 0, sw - 1 do
				local g = if x < sw // 2 then 40 else 220
				setPx(step, sw, x, y, g, g, g, 255)
			end
		end
		local inked = Stylize.apply(step, sw, sh, { styleMode = "Cel shade", styleBands = 3, styleAmount = 1 })
		local plain = Stylize.apply(step, sw, sh, { styleMode = "Cel shade", styleBands = 3, styleAmount = 0 })
		local mass = 0
		for x = 0, sw - 1 do
			mass += math.max(0, px(plain, sw, x, 8, 1) - px(inked, sw, x, 8, 1))
		end
		return mass
	end
	local small, big = inkMass(512), inkMass(1024)
	assert(small > 0, "cel ink is drawn")
	assert(big > small * 1.3, string.format("cel ink widens on bigger exports (%d vs %d)", big, small))
end

-- Rough performance smoke test (512x512) at every mode's starting values.
do
	local w, h = 512, 512
	local src = makeSubject(w, h)
	for _, mode in Stylize.MODES do
		local v = Stylize.modeChanges({}, mode)
		local t0 = os.clock()
		Stylize.apply(src, w, h, v)
		local elapsed = os.clock() - t0
		print(string.format("  %-10s 512x512: %.3fs", mode, elapsed))
		assert(elapsed < 3, mode .. " is far too slow")
	end
end

print("Stylize synthetic regressions passed")
