-- Whole-icon art styles (Silhouette, Sketch, Cel shade, Pixel art, Halftone,
-- Duotone). Pure buffer math like CaptureMath: no services, no Instances, so it
-- runs under the standalone luau CLI and is covered by tests/Stylize.spec.luau.
--
-- Buffers are straight-alpha RGBA8, row-major. Transparent RGB is meaningless
-- (the caller re-floods it with bleedAlpha afterwards), so every average here is
-- alpha-weighted and transparent RGB never reaches visible output.
--
-- The same style renders at 128px preview, <=1024px display and exact export.
-- Every field measured in pixels is in EXPORT pixels and is multiplied by
-- `pxScale` (= renderWidth / exportWidth), so a preview looks like a scaled-down
-- export rather than a differently-styled image.

local Stylize = {}

Stylize.MODES = { "Original", "Silhouette", "Sketch", "Cel shade", "Pixel art", "Halftone", "Duotone" }

Stylize.DEFAULTS = {
	styleMode = "Original",
	styleColorA = { R = 0, G = 0, B = 0 },
	styleColorB = { R = 1, G = 1, B = 1 },
	styleAmount = 0.75,
	styleSize = 2,
	styleDetail = 0.6,
	styleKeepColors = true,
}

local MODE_SET = {}
for _, mode in Stylize.MODES do
	MODE_SET[mode] = true
end

local readu8 = buffer.readu8
local writeu8 = buffer.writeu8
local floor = math.floor
local sqrt = math.sqrt

-- Rec. 601 luma weights; matches what users perceive as "dark" in a dot/band.
local LR, LG, LB = 0.299, 0.587, 0.114

-- Sanitizers: presets are user data, so NaN/strings/huge values must degrade to
-- the default (or the range edge) instead of erroring mid-render.
local function num(x: any, default: number, lo: number, hi: number): number
	if type(x) ~= "number" or x ~= x then
		return default
	end
	if x < lo then
		return lo
	elseif x > hi then
		return hi
	end
	return x
end

local function colorBytes(c: any, default: { R: number, G: number, B: number }): (number, number, number)
	local r, g, b = default.R, default.G, default.B
	local kind = typeof(c)
	if kind == "table" or kind == "Color3" then
		r = num(c.R, r, 0, 1)
		g = num(c.G, g, 0, 1)
		b = num(c.B, b, 0, 1)
	end
	return floor(r * 255 + 0.5), floor(g * 255 + 0.5), floor(b * 255 + 0.5)
end

type Settings = {
	mode: string,
	aR: number,
	aG: number,
	aB: number,
	bR: number,
	bG: number,
	bB: number,
	amount: number,
	size: number,
	detail: number,
	keep: boolean,
}

local function resolve(v: any): Settings
	if type(v) ~= "table" then
		v = {}
	end
	local d = Stylize.DEFAULTS
	local mode = v.styleMode
	if type(mode) ~= "string" or not MODE_SET[mode] then
		mode = "Original"
	end
	local aR, aG, aB = colorBytes(v.styleColorA, d.styleColorA)
	local bR, bG, bB = colorBytes(v.styleColorB, d.styleColorB)
	local keep = v.styleKeepColors
	if type(keep) ~= "boolean" then
		keep = d.styleKeepColors
	end
	return {
		mode = mode,
		aR = aR,
		aG = aG,
		aB = aB,
		bR = bR,
		bG = bG,
		bB = bB,
		amount = num(v.styleAmount, d.styleAmount, 0, 1),
		size = floor(num(v.styleSize, d.styleSize, 1, 32) + 0.5),
		detail = num(v.styleDetail, d.styleDetail, 0, 1),
		keep = keep,
	}
end

local function resolveScale(pxScale: any): number
	return num(pxScale, 1, 0.001, 1)
end

local function copyOf(src: buffer, w: number, h: number): buffer
	local out = buffer.create(w * h * 4)
	buffer.copy(out, 0, src, 0, w * h * 4)
	return out
end

local function byte(v: number): number
	if v <= 0 then
		return 0
	elseif v >= 255 then
		return 255
	end
	return floor(v + 0.5)
end

-- ---------------------------------------------------------------------------
-- Edge detection (shared by Sketch and Cel shade)
-- ---------------------------------------------------------------------------

-- Per-pixel luma (0..255). With `blur`, a light [1 2 1] separable pre-blur in
-- premultiplied form (blur(L*a) / blur(a)) so render noise does not become
-- lines and transparent RGB never leaks into the subject's luma.
local function computeLuma(src: buffer, w: number, h: number, blur: boolean): buffer
	local total = w * h
	local luma = buffer.create(total)
	if not blur then
		for i = 0, total - 1 do
			local o = i * 4
			writeu8(luma, i, floor(readu8(src, o) * LR + readu8(src, o + 1) * LG + readu8(src, o + 2) * LB + 0.5))
		end
		return luma
	end

	-- Premultiplied luma first (stored in `luma`, overwritten by the final pass).
	for i = 0, total - 1 do
		local o = i * 4
		local l = readu8(src, o) * LR + readu8(src, o + 1) * LG + readu8(src, o + 2) * LB
		writeu8(luma, i, floor(l * readu8(src, o + 3) / 255 + 0.5))
	end

	local hp = buffer.create(total)
	local ha = buffer.create(total)
	local lastX = w - 1
	for y = 0, h - 1 do
		local row = y * w
		for x = 0, lastX do
			local i = row + x
			local il = if x > 0 then i - 1 else i
			local ir = if x < lastX then i + 1 else i
			writeu8(hp, i, floor((readu8(luma, il) + 2 * readu8(luma, i) + readu8(luma, ir)) * 0.25 + 0.5))
			writeu8(
				ha,
				i,
				floor((readu8(src, il * 4 + 3) + 2 * readu8(src, i * 4 + 3) + readu8(src, ir * 4 + 3)) * 0.25 + 0.5)
			)
		end
	end

	local lastY = h - 1
	for y = 0, lastY do
		local row = y * w
		local up = if y > 0 then row - w else row
		local down = if y < lastY then row + w else row
		for x = 0, w - 1 do
			local a = readu8(ha, up + x) + 2 * readu8(ha, row + x) + readu8(ha, down + x)
			if a > 0 then
				local p = readu8(hp, up + x) + 2 * readu8(hp, row + x) + readu8(hp, down + x)
				local l = p * 255 / a
				writeu8(luma, row + x, if l >= 255 then 255 else floor(l + 0.5))
			else
				writeu8(luma, row + x, 0)
			end
		end
	end
	return luma
end

-- 3x3 minimum of alpha. Interior luma edges are only trusted where the whole
-- Sobel neighbourhood is visible; the silhouette itself is the contour's job.
local function minAlpha3(src: buffer, w: number, h: number): buffer
	local total = w * h
	local horiz = buffer.create(total)
	local lastX = w - 1
	for y = 0, h - 1 do
		local row = y * w
		for x = 0, lastX do
			local i = row + x
			local m = readu8(src, i * 4 + 3)
			local l = readu8(src, (if x > 0 then i - 1 else i) * 4 + 3)
			local r = readu8(src, (if x < lastX then i + 1 else i) * 4 + 3)
			if l < m then
				m = l
			end
			if r < m then
				m = r
			end
			writeu8(horiz, i, m)
		end
	end
	local out = buffer.create(total)
	local lastY = h - 1
	for y = 0, lastY do
		local row = y * w
		local up = if y > 0 then row - w else row
		local down = if y < lastY then row + w else row
		for x = 0, w - 1 do
			local m = readu8(horiz, row + x)
			local u = readu8(horiz, up + x)
			local d = readu8(horiz, down + x)
			if u < m then
				m = u
			end
			if d < m then
				m = d
			end
			writeu8(out, row + x, m)
		end
	end
	return out
end

-- Ink mask (one byte per pixel, 0..255) from (a) Sobel luma edges inside the
-- subject, thresholded by `detail` (0 = none survive, 1 = faint ones too), and
-- optionally (b) the alpha contour. Sobel magnitude uses max(|gx|,|gy|)/4 so a
-- full black/white step reads ~255. Borders clamp so a model clipped by the
-- canvas edge does not get a line drawn along the frame.
local function edgeMask(src: buffer, luma: buffer, w: number, h: number, detail: number, contour: boolean): buffer
	local total = w * h
	local mask = buffer.create(total)
	local interior = detail > 0.001
	local gate = if interior then minAlpha3(src, w, h) else mask
	local inv = 1 - detail
	local threshold = 6 + 200 * inv * inv
	local invSoft = 255 / (threshold * 0.5 + 8)
	local lastX, lastY = w - 1, h - 1

	for y = 0, lastY do
		local row = y * w
		local up = if y > 0 then row - w else row
		local down = if y < lastY then row + w else row
		for x = 0, lastX do
			local xl = if x > 0 then x - 1 else x
			local xr = if x < lastX then x + 1 else x
			local m = 0

			if contour then
				local aul = readu8(src, (up + xl) * 4 + 3)
				local aur = readu8(src, (up + xr) * 4 + 3)
				local adl = readu8(src, (down + xl) * 4 + 3)
				local adr = readu8(src, (down + xr) * 4 + 3)
				local gx = (aur + 2 * readu8(src, (row + xr) * 4 + 3) + adr) - (aul + 2 * readu8(src, (row + xl) * 4 + 3) + adl)
				local gy = (adl + 2 * readu8(src, (down + x) * 4 + 3) + adr) - (aul + 2 * readu8(src, (up + x) * 4 + 3) + aur)
				if gx < 0 then
					gx = -gx
				end
				if gy < 0 then
					gy = -gy
				end
				-- x0.5 = /4 normalisation then x2 gain so soft AA edges still ink fully.
				local g = (if gx > gy then gx else gy) * 0.5
				m = if g > 255 then 255 else g
			end

			if interior then
				local gv = readu8(gate, row + x)
				if gv > 0 then
					local lul = readu8(luma, up + xl)
					local lur = readu8(luma, up + xr)
					local ldl = readu8(luma, down + xl)
					local ldr = readu8(luma, down + xr)
					local gx = (lur + 2 * readu8(luma, row + xr) + ldr) - (lul + 2 * readu8(luma, row + xl) + ldl)
					local gy = (ldl + 2 * readu8(luma, down + x) + ldr) - (lul + 2 * readu8(luma, up + x) + lur)
					if gx < 0 then
						gx = -gx
					end
					if gy < 0 then
						gy = -gy
					end
					local g = (if gx > gy then gx else gy) * 0.25
					if g > threshold then
						local e = (g - threshold) * invSoft
						if e > 255 then
							e = 255
						end
						e = e * gv / 255
						if e > m then
							m = e
						end
					end
				end
			end

			writeu8(mask, row + x, floor(m + 0.5))
		end
	end
	return mask
end

-- Separable max filter with Chebyshev radius `r` (small: <= 4 in practice).
local function dilate(mask: buffer, w: number, h: number, r: number): buffer
	local total = w * h
	local horiz = buffer.create(total)
	local lastX, lastY = w - 1, h - 1
	for y = 0, lastY do
		local row = y * w
		for x = 0, lastX do
			local x0 = if x - r > 0 then x - r else 0
			local x1 = if x + r < lastX then x + r else lastX
			local m = 0
			for k = row + x0, row + x1 do
				local v = readu8(mask, k)
				if v > m then
					m = v
				end
			end
			writeu8(horiz, row + x, m)
		end
	end
	local out = buffer.create(total)
	for y = 0, lastY do
		local y0 = if y - r > 0 then y - r else 0
		local y1 = if y + r < lastY then y + r else lastY
		local row = y * w
		for x = 0, lastX do
			local m = 0
			for k = y0 * w + x, y1 * w + x, w do
				local v = readu8(horiz, k)
				if v > m then
					m = v
				end
			end
			writeu8(out, row + x, m)
		end
	end
	return out
end

-- Widen a ~2px Sobel line to stroke width `s` render pixels. Fractional widths
-- blend between two integer dilations (and widths < 1 just thin the ink), so a
-- slider drag or a downscaled preview never jumps by a whole pixel.
local function strokeMask(mask: buffer, w: number, h: number, s: number): (buffer, number)
	if s <= 1 then
		return mask, s
	end
	local radius = (s - 1) * 0.5
	local ri = floor(radius)
	local frac = radius - ri
	local base = if ri > 0 then dilate(mask, w, h, ri) else mask
	if frac < 0.02 then
		return base, 1
	end
	local wider = dilate(base, w, h, 1)
	for i = 0, w * h - 1 do
		local a = readu8(base, i)
		local b = readu8(wider, i)
		if b > a then
			writeu8(base, i, floor(a + (b - a) * frac + 0.5))
		end
	end
	return base, 1
end

-- ---------------------------------------------------------------------------
-- Block grids (shared by Pixel art and Halftone)
-- ---------------------------------------------------------------------------

-- Cells of `cell` px aligned so a cell boundary passes through the image
-- centre: the subject stays put as the size slider moves, and preview/export
-- grids line up after scaling. Returns per-column cell index (0-based), the
-- column count, and each column's offset from its cell centre.
local function gridAxis(n: number, cell: number): ({ number }, number, { number })
	local origin = n * 0.5
	local first = floor((0.5 - origin) / cell)
	local index = table.create(n, 0)
	local offset = table.create(n, 0)
	local count = 0
	for p = 0, n - 1 do
		local k = floor((p + 0.5 - origin) / cell)
		index[p + 1] = k - first
		offset[p + 1] = p + 0.5 - (origin + (k + 0.5) * cell)
		if k - first + 1 > count then
			count = k - first + 1
		end
	end
	return index, count, offset
end

-- Alpha-weighted sums of rows [y0, y1) into per-cell-column accumulators.
local function accumulateRows(
	src: buffer,
	w: number,
	y0: number,
	y1: number,
	colCell: { number },
	nCols: number,
	sR: { number },
	sG: { number },
	sB: { number },
	sA: { number },
	cnt: { number }
)
	for k = 1, nCols do
		sR[k] = 0
		sG[k] = 0
		sB[k] = 0
		sA[k] = 0
		cnt[k] = 0
	end
	for y = y0, y1 - 1 do
		local row = y * w
		for x = 0, w - 1 do
			local o = (row + x) * 4
			local k = colCell[x + 1] + 1
			local a = readu8(src, o + 3)
			cnt[k] += 1
			if a > 0 then
				sR[k] += readu8(src, o) * a
				sG[k] += readu8(src, o + 1) * a
				sB[k] += readu8(src, o + 2) * a
				sA[k] += a
			end
		end
	end
end

-- ---------------------------------------------------------------------------
-- Modes
-- ---------------------------------------------------------------------------

-- Flat fill: colorA over the original colours at `amount` opacity.
local function silhouette(src: buffer, w: number, h: number, s: Settings): buffer
	local total = w * h
	local out = buffer.create(total * 4)
	local t = s.amount
	local keep = 1 - t
	local cR, cG, cB = s.aR * t, s.aG * t, s.aB * t
	for i = 0, total - 1 do
		local o = i * 4
		writeu8(out, o, floor(readu8(src, o) * keep + cR + 0.5))
		writeu8(out, o + 1, floor(readu8(src, o + 1) * keep + cG + 0.5))
		writeu8(out, o + 2, floor(readu8(src, o + 2) * keep + cB + 0.5))
		writeu8(out, o + 3, readu8(src, o + 3))
	end
	return out
end

-- Luma mapped onto a colorA (shadows) -> colorB (highlights) ramp.
local function duotone(src: buffer, w: number, h: number, s: Settings): buffer
	local total = w * h
	local out = buffer.create(total * 4)
	local t = s.amount
	local keep = 1 - t
	local aR, aG, aB = s.aR, s.aG, s.aB
	local dR, dG, dB = (s.bR - aR) / 255, (s.bG - aG) / 255, (s.bB - aB) / 255
	for i = 0, total - 1 do
		local o = i * 4
		local r = readu8(src, o)
		local g = readu8(src, o + 1)
		local b = readu8(src, o + 2)
		local l = r * LR + g * LG + b * LB
		writeu8(out, o, byte(r * keep + (aR + dR * l) * t))
		writeu8(out, o + 1, byte(g * keep + (aG + dG * l) * t))
		writeu8(out, o + 2, byte(b * keep + (aB + dB * l) * t))
		writeu8(out, o + 3, readu8(src, o + 3))
	end
	return out
end

-- Ink drawing: Sobel luma lines + alpha contour, thickened to the stroke width
-- and laid OVER either the (paper-lightened) model colours or flat paper.
local function sketch(src: buffer, w: number, h: number, s: Settings, pxScale: number): buffer
	local total = w * h
	local out = buffer.create(total * 4)
	-- Downscaled previews are already denoised by resampling; blurring them
	-- again would erase features the export still draws.
	local luma = computeLuma(src, w, h, pxScale > 0.5)
	local mask = edgeMask(src, luma, w, h, s.detail, true)
	local width = math.clamp(s.size, 1, 8) * pxScale
	local strength
	mask, strength = strokeMask(mask, w, h, width)
	local inkScale = s.amount * strength / 255

	local iR, iG, iB = s.aR, s.aG, s.aB
	local pR, pG, pB = s.bR, s.bG, s.bB
	local keep = s.keep
	-- Ink must read over dark models too, so kept colours drift toward paper.
	local LIFT = 0.25
	for i = 0, total - 1 do
		local o = i * 4
		local a = readu8(src, o + 3) / 255
		local ink = readu8(mask, i) * inkScale
		local baseR, baseG, baseB
		if keep then
			local r = readu8(src, o)
			local g = readu8(src, o + 1)
			local b = readu8(src, o + 2)
			baseR = r + (pR - r) * LIFT
			baseG = g + (pG - g) * LIFT
			baseB = b + (pB - b) * LIFT
		else
			baseR, baseG, baseB = pR, pG, pB
		end
		-- Ink composited OVER the base; outside the silhouette it adds alpha.
		local under = a * (1 - ink)
		local outA = ink + under
		if outA > 1e-6 then
			writeu8(out, o, byte((iR * ink + baseR * under) / outA))
			writeu8(out, o + 1, byte((iG * ink + baseG * under) / outA))
			writeu8(out, o + 2, byte((iB * ink + baseB * under) / outA))
		else
			writeu8(out, o, readu8(src, o))
			writeu8(out, o + 1, readu8(src, o + 1))
			writeu8(out, o + 2, readu8(src, o + 2))
		end
		writeu8(out, o + 3, byte(outA * 255))
	end
	return out
end

-- Toon shading: quantise (pre-blurred) luma into N bands, rescaling RGB so hue
-- and saturation survive, then optional inner ink edges. Alpha preserved.
local function celShade(src: buffer, w: number, h: number, s: Settings, pxScale: number): buffer
	local total = w * h
	local out = buffer.create(total * 4)
	local bands = math.clamp(s.size, 2, 8)
	local luma = computeLuma(src, w, h, pxScale > 0.5)
	-- A narrow smooth step at each band boundary anti-aliases the staircase.
	local soft = math.min(0.5, 0.02 * bands)
	local lastBand = bands - 1
	for i = 0, total - 1 do
		local o = i * 4
		local r = readu8(src, o)
		local g = readu8(src, o + 1)
		local b = readu8(src, o + 2)
		local q = readu8(luma, i) / 255 * bands
		local k = floor(q)
		if k > lastBand then
			k = lastBand
		end
		local level = k + 0.5
		if k < lastBand then
			local f = (q - k - (1 - soft)) / soft
			if f > 0 then
				level += if f > 1 then 1 else f
			end
		end
		local target = level / bands * 255
		local own = r * LR + g * LG + b * LB
		if own < 0.5 then
			local v = byte(target)
			writeu8(out, o, v)
			writeu8(out, o + 1, v)
			writeu8(out, o + 2, v)
		else
			local scale = target / own
			writeu8(out, o, byte(r * scale))
			writeu8(out, o + 1, byte(g * scale))
			writeu8(out, o + 2, byte(b * scale))
		end
		writeu8(out, o + 3, readu8(src, o + 3))
	end

	if s.amount > 0 then
		-- Fixed medium detail; a 1 export-px line keeps the toon look crisp.
		local mask = edgeMask(src, luma, w, h, 0.5, true)
		local strength
		mask, strength = strokeMask(mask, w, h, pxScale)
		local inkScale = s.amount * strength / 255
		local iR, iG, iB = s.aR, s.aG, s.aB
		for i = 0, total - 1 do
			local m = readu8(mask, i)
			if m > 0 then
				local o = i * 4
				local t = m * inkScale
				local r = readu8(out, o)
				local g = readu8(out, o + 1)
				local b = readu8(out, o + 2)
				writeu8(out, o, byte(r + (iR - r) * t))
				writeu8(out, o + 1, byte(g + (iG - g) * t))
				writeu8(out, o + 2, byte(b + (iB - b) * t))
			end
		end
	end
	return out
end

-- Posterize one channel to `levels` evenly spaced values.
local function posterize(v: number, steps: number): number
	return floor(floor(v / 255 * steps + 0.5) * 255 / steps + 0.5)
end

-- Chunky pixels: alpha-weighted block averages, nearest-neighbour upsample,
-- per-channel posterize, alpha snapped at 50% for crisp sprite edges.
local function pixelArt(src: buffer, w: number, h: number, s: Settings, pxScale: number): buffer
	local total = w * h
	local out = buffer.create(total * 4)
	local block = math.clamp(s.size, 2, 32) * pxScale
	local steps = floor(3 + s.detail * 13 + 0.5) - 1

	if block <= 1 then
		-- Blocks smaller than a render pixel: only the palette + alpha steps show.
		for i = 0, total - 1 do
			local o = i * 4
			writeu8(out, o, posterize(readu8(src, o), steps))
			writeu8(out, o + 1, posterize(readu8(src, o + 1), steps))
			writeu8(out, o + 2, posterize(readu8(src, o + 2), steps))
			writeu8(out, o + 3, if readu8(src, o + 3) >= 128 then 255 else 0)
		end
		return out
	end

	local colCell, nCols = gridAxis(w, block)
	local rowCell = gridAxis(h, block)
	local sR, sG, sB = table.create(nCols, 0), table.create(nCols, 0), table.create(nCols, 0)
	local sA, cnt = table.create(nCols, 0), table.create(nCols, 0)
	local oR, oG, oB, oA = table.create(nCols, 0), table.create(nCols, 0), table.create(nCols, 0), table.create(nCols, 0)

	local y0 = 0
	while y0 < h do
		local y1 = y0 + 1
		local cellY = rowCell[y0 + 1]
		while y1 < h and rowCell[y1 + 1] == cellY do
			y1 += 1
		end
		accumulateRows(src, w, y0, y1, colCell, nCols, sR, sG, sB, sA, cnt)
		for k = 1, nCols do
			local a = sA[k]
			if a > 0 then
				oR[k] = posterize(sR[k] / a, steps)
				oG[k] = posterize(sG[k] / a, steps)
				oB[k] = posterize(sB[k] / a, steps)
			else
				oR[k], oG[k], oB[k] = 0, 0, 0
			end
			oA[k] = if cnt[k] > 0 and a / cnt[k] >= 127.5 then 255 else 0
		end
		for y = y0, y1 - 1 do
			local row = y * w
			for x = 0, w - 1 do
				local o = (row + x) * 4
				local k = colCell[x + 1] + 1
				writeu8(out, o, oR[k])
				writeu8(out, o + 1, oG[k])
				writeu8(out, o + 2, oB[k])
				writeu8(out, o + 3, oA[k])
			end
		end
		y0 = y1
	end
	return out
end

-- Dot radius filling the whole cell (to its corners) at full darkness.
local CORNER_RADIUS = math.sqrt(0.5)

-- Comic dots: per cell, an anti-aliased disc whose area tracks the cell's
-- darkness, on colorB paper. Alpha is the original alpha, so dots never leave
-- the silhouette.
local function halftone(src: buffer, w: number, h: number, s: Settings, pxScale: number): buffer
	local total = w * h
	local out = buffer.create(total * 4)
	local cell = math.clamp(s.size, 3, 32) * pxScale
	-- amount 0.5 = area follows darkness linearly; 1 = twice as inky.
	local gain = 2 * s.amount
	local keep = s.keep
	local pR, pG, pB = s.bR, s.bG, s.bB
	local iR, iG, iB = s.aR, s.aG, s.aB

	if cell < 2 then
		-- Cells under 2 render px cannot hold a readable disc (small previews).
		-- Render each pixel as the AREA AVERAGE its cell would show instead:
		-- paper mixed with dot colour by dot coverage, which is exactly what the
		-- export looks like when downscaled.
		local areaScale = math.pi * CORNER_RADIUS * CORNER_RADIUS
		for i = 0, total - 1 do
			local o = i * 4
			local r = readu8(src, o)
			local g = readu8(src, o + 1)
			local b = readu8(src, o + 2)
			local dark = (1 - (r * LR + g * LG + b * LB) / 255) * gain
			if dark > 1 then
				dark = 1
			end
			local cov = dark * areaScale
			if cov > 1 then
				cov = 1
			end
			local dR, dG, dB = iR, iG, iB
			if keep then
				dR, dG, dB = r, g, b
			end
			writeu8(out, o, byte(pR + (dR - pR) * cov))
			writeu8(out, o + 1, byte(pG + (dG - pG) * cov))
			writeu8(out, o + 2, byte(pB + (dB - pB) * cov))
			writeu8(out, o + 3, readu8(src, o + 3))
		end
		return out
	end

	local colCell, nCols, colOff = gridAxis(w, cell)
	local rowCell, _, rowOff = gridAxis(h, cell)
	local sR, sG, sB = table.create(nCols, 0), table.create(nCols, 0), table.create(nCols, 0)
	local sA, cnt = table.create(nCols, 0), table.create(nCols, 0)
	local dR, dG, dB, rad = table.create(nCols, 0), table.create(nCols, 0), table.create(nCols, 0), table.create(nCols, 0)
	local maxRadius = CORNER_RADIUS * cell

	local y0 = 0
	while y0 < h do
		local y1 = y0 + 1
		local cellY = rowCell[y0 + 1]
		while y1 < h and rowCell[y1 + 1] == cellY do
			y1 += 1
		end
		accumulateRows(src, w, y0, y1, colCell, nCols, sR, sG, sB, sA, cnt)
		for k = 1, nCols do
			local a = sA[k]
			if a > 0 then
				local r, g, b = sR[k] / a, sG[k] / a, sB[k] / a
				local dark = (1 - (r * LR + g * LG + b * LB) / 255) * gain
				if dark > 1 then
					dark = 1
				end
				rad[k] = maxRadius * sqrt(dark)
				if keep then
					dR[k], dG[k], dB[k] = r, g, b
				else
					dR[k], dG[k], dB[k] = iR, iG, iB
				end
			else
				rad[k] = 0
				dR[k], dG[k], dB[k] = pR, pG, pB
			end
		end
		for y = y0, y1 - 1 do
			local row = y * w
			local dy = rowOff[y + 1]
			local dy2 = dy * dy
			for x = 0, w - 1 do
				local o = (row + x) * 4
				local k = colCell[x + 1] + 1
				local dx = colOff[x + 1]
				-- One-pixel linear ramp across the disc edge = cheap anti-aliasing.
				local cov = rad[k] - sqrt(dx * dx + dy2) + 0.5
				if cov <= 0 then
					writeu8(out, o, pR)
					writeu8(out, o + 1, pG)
					writeu8(out, o + 2, pB)
				else
					if cov > 1 then
						cov = 1
					end
					writeu8(out, o, byte(pR + (dR[k] - pR) * cov))
					writeu8(out, o + 1, byte(pG + (dG[k] - pG) * cov))
					writeu8(out, o + 2, byte(pB + (dB[k] - pB) * cov))
				end
				writeu8(out, o + 3, readu8(src, o + 3))
			end
		end
		y0 = y1
	end
	return out
end

-- ---------------------------------------------------------------------------
-- Public API
-- ---------------------------------------------------------------------------

function Stylize.isActive(v: any): boolean
	return resolve(v).mode ~= "Original"
end

-- Pixel art snaps alpha to 0/255; Sketch's outer contour adds alpha outside the
-- silhouette. Every other mode returns the source alpha byte-for-byte.
function Stylize.changesAlpha(v: any): boolean
	local mode = resolve(v).mode
	return mode == "Pixel art" or mode == "Sketch"
end

-- Export px of transparent margin a style draws into beyond the silhouette.
function Stylize.paddingPx(v: any): number
	local s = resolve(v)
	if s.mode == "Sketch" then
		return math.clamp(s.size, 1, 8)
	end
	return 0
end

-- Returns a NEW buffer; `src` is never mutated. `pxScale` = render width /
-- export width (defaults to 1).
function Stylize.apply(src: buffer, w: number, h: number, v: any, pxScale: number?): buffer
	local s = resolve(v)
	local scale = resolveScale(pxScale)
	if w <= 0 or h <= 0 then
		return copyOf(src, 0, 0)
	end
	local mode = s.mode
	if mode == "Silhouette" then
		return silhouette(src, w, h, s)
	elseif mode == "Sketch" then
		return sketch(src, w, h, s, scale)
	elseif mode == "Cel shade" then
		return celShade(src, w, h, s, scale)
	elseif mode == "Pixel art" then
		return pixelArt(src, w, h, s, scale)
	elseif mode == "Halftone" then
		return halftone(src, w, h, s, scale)
	elseif mode == "Duotone" then
		return duotone(src, w, h, s)
	end
	return copyOf(src, w, h)
end

return Stylize
