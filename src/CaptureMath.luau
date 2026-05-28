-- Pure pixel-buffer operations used by the capture pipeline. No plugin state;
-- all inputs/outputs are explicit. Kept in one place so the math is easy to
-- audit independently of the UI / orchestration code in init.server.luau.

local CaptureMath = {}

-- Bilinear resample of a cropped rect from `srcBuf` (RGBA8, srcW × srcH) into
-- a freshly allocated targetW × targetH RGBA8 buffer.
--
-- RGB is interpolated ALPHA-WEIGHTED (premultiplied): each of the four samples
-- contributes its color in proportion to (spatial weight × its own alpha), and
-- we divide by the summed alpha-weight. Transparent pixels therefore add no
-- color. This matters because extractAlpha leaves transparent pixels as black,
-- so a plain bilinear downscale would drag that black into anti-aliased edges
-- and ring the silhouette with a dark halo. Alpha itself is plain bilinear, so
-- for fully-opaque images (Solid mode, all alpha = 255) the result is identical
-- to the old straight interpolation.
function CaptureMath.resizeAndCrop(
	srcBuf: buffer,
	srcW: number,
	srcH: number,
	cropX: number,
	cropY: number,
	cropW: number,
	cropH: number,
	targetW: number,
	targetH: number
): buffer
	local out = buffer.create(targetW * targetH * 4)
	for y = 0, targetH - 1 do
		local fy = cropY + ((y + 0.5) / targetH) * cropH - 0.5
		local y0 = math.floor(fy)
		local y1 = math.min(y0 + 1, srcH - 1)
		local ty = fy - y0
		y0 = math.max(0, math.min(y0, srcH - 1))
		for x = 0, targetW - 1 do
			local fx = cropX + ((x + 0.5) / targetW) * cropW - 0.5
			local x0 = math.floor(fx)
			local x1 = math.min(x0 + 1, srcW - 1)
			local tx = fx - x0
			x0 = math.max(0, math.min(x0, srcW - 1))

			local i00 = (y0 * srcW + x0) * 4
			local i01 = (y0 * srcW + x1) * 4
			local i10 = (y1 * srcW + x0) * 4
			local i11 = (y1 * srcW + x1) * 4

			-- Spatial bilinear weights for the four taps.
			local w00 = (1 - tx) * (1 - ty)
			local w01 = tx * (1 - ty)
			local w10 = (1 - tx) * ty
			local w11 = tx * ty

			local a00 = buffer.readu8(srcBuf, i00 + 3)
			local a01 = buffer.readu8(srcBuf, i01 + 3)
			local a10 = buffer.readu8(srcBuf, i10 + 3)
			local a11 = buffer.readu8(srcBuf, i11 + 3)

			-- Alpha-weighted contribution of each tap to the RGB result.
			local cw00 = w00 * a00
			local cw01 = w01 * a01
			local cw10 = w10 * a10
			local cw11 = w11 * a11
			local cwSum = cw00 + cw01 + cw10 + cw11

			local outOff = (y * targetW + x) * 4
			if cwSum > 1e-6 then
				for c = 0, 2 do
					local v = (
						buffer.readu8(srcBuf, i00 + c) * cw00
						+ buffer.readu8(srcBuf, i01 + c) * cw01
						+ buffer.readu8(srcBuf, i10 + c) * cw10
						+ buffer.readu8(srcBuf, i11 + c) * cw11
					) / cwSum
					buffer.writeu8(out, outOff + c, math.clamp(math.floor(v + 0.5), 0, 255))
				end
			end
			-- Alpha: plain bilinear (spatial weights only).
			local av = a00 * w00 + a01 * w01 + a10 * w10 + a11 * w11
			buffer.writeu8(out, outOff + 3, math.clamp(math.floor(av + 0.5), 0, 255))
		end
	end
	return out
end

-- Sample the actual rendered backdrop color from corners of the capture. The
-- crop is always centered so the corners are guaranteed to be pure backdrop,
-- never model. Average four small patches (one per corner) to catch any
-- lighting gradient across the face and to reduce per-pixel noise.
function CaptureMath.sampleBackdropColor(buf: buffer, width: number, height: number): Color3
	local r, g, b, n = 0, 0, 0, 0
	local PATCH = 10
	local MARGIN = 4
	local function sampleRect(x0: number, y0: number)
		local xs, xe = math.max(0, x0), math.min(width - 1, x0 + PATCH - 1)
		local ys, ye = math.max(0, y0), math.min(height - 1, y0 + PATCH - 1)
		for y = ys, ye do
			for x = xs, xe do
				local i = (y * width + x) * 4
				r += buffer.readu8(buf, i + 0)
				g += buffer.readu8(buf, i + 1)
				b += buffer.readu8(buf, i + 2)
				n += 1
			end
		end
	end
	sampleRect(MARGIN, MARGIN)
	sampleRect(width - MARGIN - PATCH, MARGIN)
	sampleRect(MARGIN, height - MARGIN - PATCH)
	sampleRect(width - MARGIN - PATCH, height - MARGIN - PATCH)
	if n == 0 then return Color3.new(1, 0, 1) end
	return Color3.new(r / n / 255, g / n / 255, b / n / 255)
end

-- Two-pass alpha extraction.
-- For each pixel: D = colorA - colorB (constant vector in RGB).
-- (1 - alpha) = ((P_A - P_B) · D) / (D · D)
-- foreground = (P_A - (1 - alpha) * colorA) / alpha
function CaptureMath.extractAlpha(
	bufA: buffer,
	bufB: buffer,
	width: number,
	height: number,
	colorA: Color3,
	colorB: Color3
): buffer
	local out = buffer.create(width * height * 4)
	local dR = colorA.R * 255 - colorB.R * 255
	local dG = colorA.G * 255 - colorB.G * 255
	local dB = colorA.B * 255 - colorB.B * 255
	local dDotD = dR * dR + dG * dG + dB * dB
	if dDotD < 1e-3 then
		warn("[PixelForge] Key colors A and B are too similar; falling back to opaque.")
		buffer.copy(out, 0, bufA, 0, width * height * 4)
		for i = 0, width * height - 1 do
			buffer.writeu8(out, i * 4 + 3, 255)
		end
		return out
	end

	for i = 0, width * height - 1 do
		local pA_r = buffer.readu8(bufA, i * 4 + 0)
		local pA_g = buffer.readu8(bufA, i * 4 + 1)
		local pA_b = buffer.readu8(bufA, i * 4 + 2)
		local pB_r = buffer.readu8(bufB, i * 4 + 0)
		local pB_g = buffer.readu8(bufB, i * 4 + 1)
		local pB_b = buffer.readu8(bufB, i * 4 + 2)

		local diffR = pA_r - pB_r
		local diffG = pA_g - pB_g
		local diffB = pA_b - pB_b

		-- (1 - alpha) = (diff · d) / (d · d), clamped to [0, 1].
		local oneMinusA = (diffR * dR + diffG * dG + diffB * dB) / dDotD
		oneMinusA = math.clamp(oneMinusA, 0, 1)
		local alpha = 1 - oneMinusA

		-- Matte tightening: in practice, opaque pixels come out at ~0.85–0.95
		-- because the Neon backdrop emits light onto the model differently
		-- between the two captures, and the math interprets that diff as
		-- partial transparency. Snap near-opaque to fully opaque and
		-- near-transparent to fully transparent; stretch the middle to
		-- preserve genuine anti-aliased edges.
		local LO, HI = 0.05, 0.85
		if alpha < LO then
			alpha = 0
		elseif alpha > HI then
			alpha = 1
		else
			alpha = (alpha - LO) / (HI - LO)
		end
		-- Recompute (1-alpha) for foreground unmix so it stays consistent.
		oneMinusA = 1 - alpha

		local fr, fg, fb
		if alpha < 1e-3 then
			fr, fg, fb = 0, 0, 0
		else
			-- foreground = (P_A - (1-a) * colorA) / alpha
			fr = (pA_r - oneMinusA * colorA.R * 255) / alpha
			fg = (pA_g - oneMinusA * colorA.G * 255) / alpha
			fb = (pA_b - oneMinusA * colorA.B * 255) / alpha
		end

		buffer.writeu8(out, i * 4 + 0, math.clamp(math.floor(fr + 0.5), 0, 255))
		buffer.writeu8(out, i * 4 + 1, math.clamp(math.floor(fg + 0.5), 0, 255))
		buffer.writeu8(out, i * 4 + 2, math.clamp(math.floor(fb + 0.5), 0, 255))
		buffer.writeu8(out, i * 4 + 3, math.clamp(math.floor(alpha * 255 + 0.5), 0, 255))
	end
	return out
end

-- Alpha bleed: flood the color of opaque pixels outward into transparent ones,
-- leaving the alpha channel untouched. extractAlpha zeroes transparent pixels
-- to black; when Roblox later downscales the uploaded icon to render it in a
-- grid or button, that black bleeds into the edges and rings the silhouette
-- with a dark halo. By filling the transparent border with the nearest visible
-- color first, the engine's own bilinear shrink only ever blends real edge
-- colors, so the halo disappears. (Our own resize is already alpha-weighted,
-- but we cannot control the engine's render-time resize, hence this pass.)
--
-- Each iteration grows the filled region by one pixel ring: a still-empty pixel
-- adopts the average color of its already-valid 8-neighbors. `iterations`
-- therefore bounds how far color travels (default ~8px). Mutates `buf` in place
-- and returns it. Cost is O(iterations × width × height); buf is at most the
-- icon size (≤1024²) so this runs once per capture well within budget.
function CaptureMath.bleedAlpha(buf: buffer, width: number, height: number, iterations: number?): buffer
	local n = width * height
	if n == 0 then return buf end
	local passes = iterations or 8

	-- `valid` marks pixels whose color is usable as a bleed source. Seeded from
	-- any pixel with non-zero alpha; grown each pass as we fill neighbors.
	local valid = buffer.create(n)
	for i = 0, n - 1 do
		buffer.writeu8(valid, i, if buffer.readu8(buf, i * 4 + 3) > 0 then 1 else 0)
	end

	for _ = 1, passes do
		-- Snapshot so the whole pass reads a stable previous state (no pixel
		-- filled this pass feeds another fill until the next pass).
		local prevValid = buffer.create(n)
		buffer.copy(prevValid, 0, valid, 0, n)
		local prevRGB = buffer.create(n * 4)
		buffer.copy(prevRGB, 0, buf, 0, n * 4)

		local changed = false
		for y = 0, height - 1 do
			for x = 0, width - 1 do
				local i = y * width + x
				if buffer.readu8(prevValid, i) == 0 then
					local sr, sg, sb, cnt = 0, 0, 0, 0
					for dy = -1, 1 do
						local ny = y + dy
						if ny >= 0 and ny < height then
							for dx = -1, 1 do
								if not (dx == 0 and dy == 0) then
									local nx = x + dx
									if nx >= 0 and nx < width then
										local ni = ny * width + nx
										if buffer.readu8(prevValid, ni) == 1 then
											local noff = ni * 4
											sr += buffer.readu8(prevRGB, noff + 0)
											sg += buffer.readu8(prevRGB, noff + 1)
											sb += buffer.readu8(prevRGB, noff + 2)
											cnt += 1
										end
									end
								end
							end
						end
					end
					if cnt > 0 then
						local off = i * 4
						buffer.writeu8(buf, off + 0, math.floor(sr / cnt + 0.5))
						buffer.writeu8(buf, off + 1, math.floor(sg / cnt + 0.5))
						buffer.writeu8(buf, off + 2, math.floor(sb / cnt + 0.5))
						buffer.writeu8(valid, i, 1)
						changed = true
					end
				end
			end
		end
		if not changed then break end
	end
	return buf
end

-- HSV-style adjustments on an RGBA8 buffer.
--   hueShift   : degrees, -180..180   (0 = no change)
--   satAdj     : -1..1                 (-1 = grayscale, 0 = no change, 1 = boost)
--   valAdj     : -1..1                 (-1 = black, 0 = no change, 1 = boost)
--   contrastAdj: -1..1                 (0 = no change; positive widens around 0.5)
-- Alpha is preserved. Returns a fresh buffer so the caller can keep the
-- source pixels around as the immutable "original" for live re-renders.
function CaptureMath.applyHSV(
	srcBuf: buffer,
	width: number,
	height: number,
	hueShift: number,
	satAdj: number,
	valAdj: number,
	contrastAdj: number
): buffer
	local total = width * height
	local out = buffer.create(total * 4)
	local hueNorm = (hueShift / 360) % 1
	local satMul = math.max(0, 1 + satAdj)
	local valMul = math.max(0, 1 + valAdj)
	local cMul = 1 + contrastAdj
	for i = 0, total - 1 do
		local off = i * 4
		local r = buffer.readu8(srcBuf, off + 0) / 255
		local g = buffer.readu8(srcBuf, off + 1) / 255
		local b = buffer.readu8(srcBuf, off + 2) / 255
		local a = buffer.readu8(srcBuf, off + 3)

		local mx = math.max(r, g, b)
		local mn = math.min(r, g, b)
		local d = mx - mn
		local h: number
		if d < 1e-6 then
			h = 0
		elseif mx == r then
			h = ((g - b) / d) % 6
		elseif mx == g then
			h = (b - r) / d + 2
		else
			h = (r - g) / d + 4
		end
		h = h / 6
		local s = if mx < 1e-6 then 0 else d / mx
		local v = mx

		h = (h + hueNorm) % 1
		s = math.clamp(s * satMul, 0, 1)
		v = math.clamp(v * valMul, 0, 1)

		local hh = h * 6
		local i6 = math.floor(hh) % 6
		local f = hh - math.floor(hh)
		local pp = v * (1 - s)
		local qq = v * (1 - f * s)
		local tt = v * (1 - (1 - f) * s)
		local rr, gg, bb
		if i6 == 0 then rr, gg, bb = v, tt, pp
		elseif i6 == 1 then rr, gg, bb = qq, v, pp
		elseif i6 == 2 then rr, gg, bb = pp, v, tt
		elseif i6 == 3 then rr, gg, bb = pp, qq, v
		elseif i6 == 4 then rr, gg, bb = tt, pp, v
		else rr, gg, bb = v, pp, qq
		end

		if cMul ~= 1 then
			rr = math.clamp((rr - 0.5) * cMul + 0.5, 0, 1)
			gg = math.clamp((gg - 0.5) * cMul + 0.5, 0, 1)
			bb = math.clamp((bb - 0.5) * cMul + 0.5, 0, 1)
		end

		buffer.writeu8(out, off + 0, math.floor(rr * 255 + 0.5))
		buffer.writeu8(out, off + 1, math.floor(gg * 255 + 0.5))
		buffer.writeu8(out, off + 2, math.floor(bb * 255 + 0.5))
		buffer.writeu8(out, off + 3, a)
	end
	return out
end

-- Separable box-dilation of the alpha channel: for each pixel, the maximum
-- alpha within a Chebyshev radius of `radius` pixels. Returns a width*height
-- byte buffer (one u8 per pixel). Separable max-filter: O(W*H*radius) per
-- pass, two passes total. The result is what an outline "fills" — anywhere
-- the dilated alpha exceeds the original alpha is fresh edge.
local function dilateAlpha(srcBuf: buffer, width: number, height: number, radius: number): buffer
	local horiz = buffer.create(width * height)
	for y = 0, height - 1 do
		local rowOff = y * width
		for x = 0, width - 1 do
			local x0 = math.max(0, x - radius)
			local x1 = math.min(width - 1, x + radius)
			local m = 0
			for k = x0, x1 do
				local a = buffer.readu8(srcBuf, (rowOff + k) * 4 + 3)
				if a > m then m = a end
			end
			buffer.writeu8(horiz, rowOff + x, m)
		end
	end
	local out = buffer.create(width * height)
	for x = 0, width - 1 do
		for y = 0, height - 1 do
			local y0 = math.max(0, y - radius)
			local y1 = math.min(height - 1, y + radius)
			local m = 0
			for k = y0, y1 do
				local a = buffer.readu8(horiz, k * width + x)
				if a > m then m = a end
			end
			buffer.writeu8(out, y * width + x, m)
		end
	end
	return out
end

-- Shrink the source content into a centered rect with `pad` pixels of
-- transparent border on each side, preserving the source's aspect ratio.
-- Used before applyOutline's dilation so the stroke has room to render on
-- every side, even when the original silhouette ran to the buffer edge
-- (capture crop, model touching the image edge).
local function insetForOutline(srcBuf: buffer, width: number, height: number, pad: number): buffer
	local out = buffer.create(width * height * 4)
	if pad <= 0 then
		buffer.copy(out, 0, srcBuf, 0, width * height * 4)
		return out
	end
	local innerW = math.max(1, width - 2 * pad)
	local innerH = math.max(1, height - 2 * pad)
	local scale = math.min(innerW / width, innerH / height)
	local contentW = math.max(1, math.floor(width * scale + 0.5))
	local contentH = math.max(1, math.floor(height * scale + 0.5))
	local offsetX = math.floor((width - contentW) / 2)
	local offsetY = math.floor((height - contentH) / 2)
	for y = 0, contentH - 1 do
		local fy = ((y + 0.5) / contentH) * height - 0.5
		local y0 = math.floor(fy)
		local y1 = math.min(y0 + 1, height - 1)
		local ty = fy - y0
		y0 = math.max(0, math.min(y0, height - 1))
		local dstY = y + offsetY
		for x = 0, contentW - 1 do
			local fx = ((x + 0.5) / contentW) * width - 0.5
			local x0 = math.floor(fx)
			local x1 = math.min(x0 + 1, width - 1)
			local tx = fx - x0
			x0 = math.max(0, math.min(x0, width - 1))

			local i00 = (y0 * width + x0) * 4
			local i01 = (y0 * width + x1) * 4
			local i10 = (y1 * width + x0) * 4
			local i11 = (y1 * width + x1) * 4
			local dst = (dstY * width + (x + offsetX)) * 4

			for c = 0, 3 do
				local a = buffer.readu8(srcBuf, i00 + c)
				local b = buffer.readu8(srcBuf, i01 + c)
				local d = buffer.readu8(srcBuf, i10 + c)
				local e = buffer.readu8(srcBuf, i11 + c)
				local top = a + (b - a) * tx
				local bot = d + (e - d) * tx
				local v = top + (bot - top) * ty
				buffer.writeu8(out, dst + c, math.clamp(math.floor(v + 0.5), 0, 255))
			end
		end
	end
	return out
end

-- Add a colored outline around the alpha silhouette. The stroke is placed
-- UNDER the source pixels (so anti-aliased edges of the model stay clean and
-- the outline only appears where the source was transparent). The source
-- content is shrunk by `radius` pixels first so the stroke is always visible
-- on every side, including edges where the original silhouette was clipped.
--   radius : pixels of stroke width outward from the silhouette (0 = no-op)
--   color  : stroke color
--   opacity: 0..1 scaling on the stroke alpha
function CaptureMath.applyOutline(
	srcBuf: buffer,
	width: number,
	height: number,
	radius: number,
	color: Color3,
	opacity: number
): buffer
	local total = width * height
	local out = buffer.create(total * 4)
	if radius <= 0 or opacity <= 0 then
		buffer.copy(out, 0, srcBuf, 0, total * 4)
		return out
	end
	local inset = insetForOutline(srcBuf, width, height, radius)
	local dilated = dilateAlpha(inset, width, height, radius)
	local sr = color.R * 255
	local sg = color.G * 255
	local sb = color.B * 255
	for i = 0, total - 1 do
		local off = i * 4
		local origA = buffer.readu8(inset, off + 3)
		local dA = buffer.readu8(dilated, i)
		local addA = math.max(0, dA - origA) * opacity

		local srcAf = origA / 255
		local outAf = addA / 255
		local resAf = srcAf + outAf * (1 - srcAf)
		local resR, resG, resB
		if resAf < 1e-3 then
			resR, resG, resB = 0, 0, 0
		else
			local r = buffer.readu8(inset, off + 0)
			local g = buffer.readu8(inset, off + 1)
			local b = buffer.readu8(inset, off + 2)
			local w = outAf * (1 - srcAf)
			resR = (r * srcAf + sr * w) / resAf
			resG = (g * srcAf + sg * w) / resAf
			resB = (b * srcAf + sb * w) / resAf
		end
		buffer.writeu8(out, off + 0, math.clamp(math.floor(resR + 0.5), 0, 255))
		buffer.writeu8(out, off + 1, math.clamp(math.floor(resG + 0.5), 0, 255))
		buffer.writeu8(out, off + 2, math.clamp(math.floor(resB + 0.5), 0, 255))
		buffer.writeu8(out, off + 3, math.clamp(math.floor(resAf * 255 + 0.5), 0, 255))
	end
	return out
end

-- Compute the centered crop rect (in source pixels) that fits the target
-- aspect ratio inside a source image. Returns (cropX, cropY, cropW, cropH).
function CaptureMath.computeCrop(srcW: number, srcH: number, iconW: number, iconH: number): (number, number, number, number)
	local iconAR = iconW / iconH
	local vpAR = srcW / srcH
	local cropW, cropH
	if iconAR > vpAR then
		cropW = srcW
		cropH = srcW / iconAR
	else
		cropH = srcH
		cropW = srcH * iconAR
	end
	local cropX = (srcW - cropW) / 2
	local cropY = (srcH - cropH) / 2
	return cropX, cropY, cropW, cropH
end

return CaptureMath
