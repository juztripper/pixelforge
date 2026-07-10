--!native
--!optimize 2
-- Pure pixel-buffer operations used by the capture pipeline. No plugin state;
-- all inputs/outputs are explicit. Kept in one place so the math is easy to
-- audit independently of the UI / orchestration code in init.server.luau.
--
-- `--!native` requests Luau native codegen for this module: everything here is
-- tight buffer math (the ideal native target), and it makes full-res
-- reverse-blend / bleed / HSV / outline passes several times faster with zero
-- semantic change — the same lever PhotoBooth pulls with per-worker @native.

local CaptureMath = {}

-- Bilinear resample of a cropped rect from `srcBuf` (RGBA8, srcW × srcH) into
-- a freshly allocated targetW × targetH RGBA8 buffer.
--
-- RGB is interpolated ALPHA-WEIGHTED (premultiplied): each of the four samples
-- contributes its color in proportion to (spatial weight × its own alpha), and
-- we divide by the summed alpha-weight. Transparent pixels therefore add no
-- color. This matters because reverseBlend leaves transparent pixels as black,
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

-- Two-background alpha extraction ("reverse blend"), the standard white/black
-- matting technique (as used by PhotoBooth). The subject is photographed twice
-- against the SAME unlit fog background set to pure black then pure white; the
-- amount the background shows through is the pixel's transparency, independent
-- of the subject's own color. This is strictly better than the old colored
-- (magenta/green) two-pass for two reasons:
--   * Hue-agnostic. A model whose color resembles a chroma key is no longer
--     confused with the background (the old failure mode).
--   * No colored spill. The background is painted by FOG (a screen-space
--     effect), so unlike a near solid Part it never bounces colored light onto
--     matte faces. A near magenta/green backdrop GI-bounces onto the model and
--     the differential reads that as false transparency -- the bug this fixes.
--
-- A pixel composited over background B at coverage alpha renders as
--   P = alpha * F + (1 - alpha) * B           (linear blend; we force the
-- Retro/linear tonemapper at capture so this holds). With black (B=0) and white
-- (B=255) backgrounds:
--   P_white - P_black = (1 - alpha) * 255   =>   alpha = 1 - (P_white - P_black)/255
-- We take the MAX alpha across channels (most-opaque channel wins) and recover
-- the foreground by un-premultiplying the color-on-black: F = P_black / alpha.
--
-- `colorBuf` is the pixel source used for the recovered RGB: a separately
-- captured "graded" (normally-lit) on-black image, so the icon keeps the user's
-- vibrant look while the matte comes from the linear white/black pair.
--
-- Recovering F by a plain `colorBuf / alpha` only works if colorBuf's background
-- is mathematically pure black. It is NOT: the graded pass runs under the user's
-- tonemapper + exposure, which lift "black" to a dark-grey pedestal (~15-25).
-- Dividing that pedestal by a small edge alpha explodes it to white -- the white
-- halo bug. So we measure the pedestal (`bg`, averaged from the frame corners,
-- which the centred framing guarantees are pure background) and do the proper
-- background-subtracting unmix:
--   F = (colorBuf - (1 - alpha) * bg) / alpha
-- The pedestal cancels, so edge pixels resolve to the model's real colour and
-- the halo disappears. (Also corrects edges when an Atmosphere makes the colour
-- pass background non-black.)
function CaptureMath.reverseBlend(
	whiteBuf: buffer,
	blackBuf: buffer,
	colorBuf: buffer,
	width: number,
	height: number
): buffer
	local n = width * height
	local out = buffer.create(n * 4)

	-- Below SNAP_LO -> fully transparent, above SNAP_HI -> fully opaque (used by
	-- the main loop below; SNAP_LO doubles as the pedestal sampler's definition
	-- of "background" so the two can never disagree).
	local SNAP_LO, SNAP_HI = 0.02, 0.98

	-- Sample the colour pass's background pedestal -- but only from pixels the
	-- matte pair says ARE background (alpha ~ 0). A tight framing can push the
	-- subject into the frame corners; blindly averaging corner patches then mixes
	-- subject colour into the pedestal and skews every anti-aliased edge. The
	-- matte is already in hand, so filter by it: corners first, then the whole
	-- 1px border ring if the corners are covered, then pedestal 0 (plain unmix)
	-- if the subject touches the entire border.
	local bgR, bgG, bgB, bgN = 0, 0, 0, 0
	do
		local function tryAdd(x: number, y: number)
			local i = (y * width + x) * 4
			local dR = buffer.readu8(whiteBuf, i + 0) - buffer.readu8(blackBuf, i + 0)
			local dG = buffer.readu8(whiteBuf, i + 1) - buffer.readu8(blackBuf, i + 1)
			local dB = buffer.readu8(whiteBuf, i + 2) - buffer.readu8(blackBuf, i + 2)
			-- Most-opaque channel: max over c of (1 - d_c/255) = 1 - min(d)/255,
			-- the same alpha the main loop below computes per channel.
			local alpha = 1 - math.min(dR, dG, dB) / 255
			if alpha > SNAP_LO then return end
			bgR += buffer.readu8(colorBuf, i + 0)
			bgG += buffer.readu8(colorBuf, i + 1)
			bgB += buffer.readu8(colorBuf, i + 2)
			bgN += 1
		end
		local PATCH, MARGIN = 8, 2
		local function patch(x0: number, y0: number)
			for y = math.max(0, y0), math.min(height - 1, y0 + PATCH - 1) do
				for x = math.max(0, x0), math.min(width - 1, x0 + PATCH - 1) do
					tryAdd(x, y)
				end
			end
		end
		patch(MARGIN, MARGIN)
		patch(width - MARGIN - PATCH, MARGIN)
		patch(MARGIN, height - MARGIN - PATCH)
		patch(width - MARGIN - PATCH, height - MARGIN - PATCH)
		if bgN == 0 then
			for x = 0, width - 1 do
				tryAdd(x, 0)
				tryAdd(x, height - 1)
			end
			for y = 1, height - 2 do
				tryAdd(0, y)
				tryAdd(width - 1, y)
			end
		end
	end
	local pedR = if bgN > 0 then bgR / bgN else 0
	local pedG = if bgN > 0 then bgG / bgN else 0
	local pedB = if bgN > 0 then bgB / bgN else 0

	-- The snap is gentle (the linear/fog setup yields clean mattes) so genuine
	-- anti-aliased edges survive; it just kills sensor-noise speckle that would
	-- otherwise leave near-0 alpha in the background or near-1 holes in the body.
	for i = 0, n - 1 do
		local o = i * 4
		local wR = buffer.readu8(whiteBuf, o + 0)
		local wG = buffer.readu8(whiteBuf, o + 1)
		local wB = buffer.readu8(whiteBuf, o + 2)
		local bR = buffer.readu8(blackBuf, o + 0)
		local bG = buffer.readu8(blackBuf, o + 1)
		local bB = buffer.readu8(blackBuf, o + 2)

		-- Per-channel alpha = 1 - (white - black)/255, take the most opaque.
		local aR = 1 - (wR - bR) / 255
		local aG = 1 - (wG - bG) / 255
		local aB = 1 - (wB - bB) / 255
		local alpha = math.max(aR, aG, aB)
		if alpha < 0 then alpha = 0 elseif alpha > 1 then alpha = 1 end
		if alpha <= SNAP_LO then
			alpha = 0
		elseif alpha >= SNAP_HI then
			alpha = 1
		end

		if alpha <= 0 then
			buffer.writeu8(out, o + 0, 0)
			buffer.writeu8(out, o + 1, 0)
			buffer.writeu8(out, o + 2, 0)
			buffer.writeu8(out, o + 3, 0)
		else
			-- Background-subtracting unmix: F = (colour - (1-a)*pedestal) / a.
			local oneMinusA = 1 - alpha
			local cr = (buffer.readu8(colorBuf, o + 0) - oneMinusA * pedR) / alpha
			local cg = (buffer.readu8(colorBuf, o + 1) - oneMinusA * pedG) / alpha
			local cb = (buffer.readu8(colorBuf, o + 2) - oneMinusA * pedB) / alpha
			buffer.writeu8(out, o + 0, math.clamp(math.floor(cr + 0.5), 0, 255))
			buffer.writeu8(out, o + 1, math.clamp(math.floor(cg + 0.5), 0, 255))
			buffer.writeu8(out, o + 2, math.clamp(math.floor(cb + 0.5), 0, 255))
			buffer.writeu8(out, o + 3, math.clamp(math.floor(alpha * 255 + 0.5), 0, 255))
		end
	end
	return out
end

-- Alpha bleed (a.k.a. edge padding / dilation): fill the RGB of EVERY
-- transparent pixel with the color of the nearest opaque pixel, leaving the
-- alpha channel untouched. reverseBlend zeroes transparent pixels to black;
-- when Roblox renders the uploaded icon at any smaller size it builds mipmaps
-- by averaging neighboring texels WITHOUT weighting by alpha, so that black
-- bleeds into the silhouette and rings it with a grey/black halo. Flooding the
-- transparent region with real edge colors first means every average the engine
-- takes (at any mip level / downscale) only ever blends plausible colors, so the
-- halo never appears. (Our own resize is alpha-weighted, but we cannot control
-- the engine's render-time downscale, hence this pass.)
--
-- We must fill the WHOLE transparent area, not just a thin border: a 1024px icon
-- shown as a tiny thumbnail samples a deep mip whose footprint reaches far past
-- any fixed-width edge, so a shallow bleed leaves the halo intact.
--
-- Implementation: a two-sweep approximate-Euclidean flood (dead reckoning).
-- Every pixel tracks the coordinate of the nearest opaque "seed" found so far.
-- A forward raster sweep propagates seeds from already-visited neighbors
-- (W, NW, N, NE); a backward sweep propagates from the other four (E, SE, S, SW).
-- After both sweeps each transparent pixel knows a near-nearest opaque pixel and
-- copies its RGB. O(width*height) total, so it stays cheap even at 1024². Mutates
-- `buf` in place and returns it. Fully opaque buffers (Solid / scene mode) have
-- every pixel as a seed, so nothing is filled and the output equals the input.
function CaptureMath.bleedAlpha(buf: buffer, width: number, height: number): buffer
	local n = width * height
	if n == 0 then return buf end

	local INF = 1e30
	local sx = buffer.create(n * 4) -- nearest seed x (f32, holds exact integers)
	local sy = buffer.create(n * 4) -- nearest seed y
	local dist = buffer.create(n * 4) -- squared distance to that seed

	local anySeed = false
	for y = 0, height - 1 do
		local row = y * width
		for x = 0, width - 1 do
			local i = row + x
			if buffer.readu8(buf, i * 4 + 3) > 0 then
				buffer.writef32(sx, i * 4, x)
				buffer.writef32(sy, i * 4, y)
				buffer.writef32(dist, i * 4, 0)
				anySeed = true
			else
				buffer.writef32(dist, i * 4, INF)
			end
		end
	end
	if not anySeed then return buf end -- nothing opaque to bleed from

	-- Adopt neighbor `ni`'s seed for pixel `i` if it is nearer than i's current.
	local function relax(i: number, x: number, y: number, ni: number)
		if buffer.readf32(dist, ni * 4) >= INF then return end
		local nsx = buffer.readf32(sx, ni * 4)
		local nsy = buffer.readf32(sy, ni * 4)
		local ddx = x - nsx
		local ddy = y - nsy
		local cand = ddx * ddx + ddy * ddy
		if cand < buffer.readf32(dist, i * 4) then
			buffer.writef32(dist, i * 4, cand)
			buffer.writef32(sx, i * 4, nsx)
			buffer.writef32(sy, i * 4, nsy)
		end
	end

	-- Forward sweep: pull from W, NW, N, NE (all already visited this raster).
	for y = 0, height - 1 do
		local row = y * width
		for x = 0, width - 1 do
			local i = row + x
			if buffer.readf32(dist, i * 4) > 0 then
				if x > 0 then relax(i, x, y, i - 1) end
				if y > 0 then
					local up = i - width
					relax(i, x, y, up)
					if x > 0 then relax(i, x, y, up - 1) end
					if x < width - 1 then relax(i, x, y, up + 1) end
				end
			end
		end
	end

	-- Backward sweep: pull from E, SE, S, SW.
	for y = height - 1, 0, -1 do
		local row = y * width
		for x = width - 1, 0, -1 do
			local i = row + x
			if buffer.readf32(dist, i * 4) > 0 then
				if x < width - 1 then relax(i, x, y, i + 1) end
				if y < height - 1 then
					local dn = i + width
					relax(i, x, y, dn)
					if x < width - 1 then relax(i, x, y, dn + 1) end
					if x > 0 then relax(i, x, y, dn - 1) end
				end
			end
		end
	end

	-- Copy each transparent pixel's nearest-seed RGB. We only ever write RGB of
	-- transparent pixels and only ever read RGB from seeds (alpha > 0), so there
	-- is no read-after-write hazard.
	for i = 0, n - 1 do
		local off = i * 4
		if buffer.readu8(buf, off + 3) == 0 and buffer.readf32(dist, off) < INF then
			local seedX = math.floor(buffer.readf32(sx, off))
			local seedY = math.floor(buffer.readf32(sy, off))
			local soff = (seedY * width + seedX) * 4
			buffer.writeu8(buf, off + 0, buffer.readu8(buf, soff + 0))
			buffer.writeu8(buf, off + 1, buffer.readu8(buf, soff + 1))
			buffer.writeu8(buf, off + 2, buffer.readu8(buf, soff + 2))
		end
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

-- Layered under-effects for the post-capture editor: outer glow, drop shadow,
-- and a background fill (solid or vertical gradient), all composited UNDER the
-- source in one pass. One chamfer distance transform of the alpha silhouette
-- powers both the glow (falloff around the silhouette) and the shadow (the
-- same falloff sampled at an offset), so the cost is O(W*H) regardless of
-- radius — no per-radius dilation loops.
--
-- opts = {
--   glowRadius: number (px, 0 = off), glowR/G/B: 0..255, glowOpacity: 0..1,
--   shadowOffset: number (px, 0 = off; applied +x +y), shadowOpacity: 0..1,
--   bgMode: "None" | "Color" | "Gradient",
--   bgR/G/B: 0..255, bg2R/G/B: 0..255 (gradient bottom),
-- }
-- Returns a new buffer; `src` is untouched.
function CaptureMath.applyEffects(src: buffer, width: number, height: number, opts: any): buffer
	local n = width * height
	local out = buffer.create(n * 4)

	local glowRadius = opts.glowRadius or 0
	local glowOpacity = opts.glowOpacity or 0
	local shadowOffset = opts.shadowOffset or 0
	local shadowOpacity = opts.shadowOpacity or 0
	local bgMode = opts.bgMode or "None"
	local wantGlow = glowRadius >= 1 and glowOpacity > 0
	local wantShadow = shadowOffset >= 1 and shadowOpacity > 0
	local wantBg = bgMode == "Color" or bgMode == "Gradient"

	-- Chamfer distance to the nearest opaque-ish pixel (3-4 metric, halved to
	-- ~pixel units). Only needed when glow or shadow is on.
	local dist: buffer? = nil
	if wantGlow or wantShadow then
		local INF = 1e30
		dist = buffer.create(n * 4)
		local d = dist :: buffer
		for i = 0, n - 1 do
			if buffer.readu8(src, i * 4 + 3) > 8 then
				buffer.writef32(d, i * 4, 0)
			else
				buffer.writef32(d, i * 4, INF)
			end
		end
		-- Forward sweep (W, N, NW, NE), then backward (E, S, SE, SW).
		for y = 0, height - 1 do
			local row = y * width
			for x = 0, width - 1 do
				local i = row + x
				local cur = buffer.readf32(d, i * 4)
				if cur > 0 then
					if x > 0 then cur = math.min(cur, buffer.readf32(d, (i - 1) * 4) + 1) end
					if y > 0 then
						cur = math.min(cur, buffer.readf32(d, (i - width) * 4) + 1)
						if x > 0 then cur = math.min(cur, buffer.readf32(d, (i - width - 1) * 4) + 1.4) end
						if x < width - 1 then cur = math.min(cur, buffer.readf32(d, (i - width + 1) * 4) + 1.4) end
					end
					buffer.writef32(d, i * 4, cur)
				end
			end
		end
		for y = height - 1, 0, -1 do
			local row = y * width
			for x = width - 1, 0, -1 do
				local i = row + x
				local cur = buffer.readf32(d, i * 4)
				if cur > 0 then
					if x < width - 1 then cur = math.min(cur, buffer.readf32(d, (i + 1) * 4) + 1) end
					if y < height - 1 then
						cur = math.min(cur, buffer.readf32(d, (i + width) * 4) + 1)
						if x < width - 1 then cur = math.min(cur, buffer.readf32(d, (i + width + 1) * 4) + 1.4) end
						if x > 0 then cur = math.min(cur, buffer.readf32(d, (i + width - 1) * 4) + 1.4) end
					end
					buffer.writef32(d, i * 4, cur)
				end
			end
		end
	end

	-- Shadow softness scales with its offset so a further shadow reads softer,
	-- matching the usual design-tool behaviour without a second parameter.
	local shadowSoft = math.max(2, shadowOffset * 0.75)
	local offI = math.floor(shadowOffset + 0.5)

	for y = 0, height - 1 do
		local row = y * width
		for x = 0, width - 1 do
			local i = row + x
			local o = i * 4

			-- Bottom layer: background fill.
			local accR, accG, accB, accA = 0, 0, 0, 0
			if wantBg then
				if bgMode == "Gradient" and height > 1 then
					local t = y / (height - 1)
					accR = (opts.bgR or 0) * (1 - t) + (opts.bg2R or 0) * t
					accG = (opts.bgG or 0) * (1 - t) + (opts.bg2G or 0) * t
					accB = (opts.bgB or 0) * (1 - t) + (opts.bg2B or 0) * t
				else
					accR, accG, accB = opts.bgR or 0, opts.bgG or 0, opts.bgB or 0
				end
				accA = 1
			end

			-- Straight-alpha OVER: fg onto the accumulator.
			local function over(fr: number, fg: number, fb: number, fa: number)
				if fa <= 0 then return end
				local outA = fa + accA * (1 - fa)
				if outA <= 0 then return end
				accR = (fr * fa + accR * accA * (1 - fa)) / outA
				accG = (fg * fa + accG * accA * (1 - fa)) / outA
				accB = (fb * fa + accB * accA * (1 - fa)) / outA
				accA = outA
			end

			if wantShadow then
				local sx, sy = x - offI, y - offI
				local sd = 1e30
				if sx >= 0 and sy >= 0 and sx < width and sy < height then
					sd = buffer.readf32(dist :: buffer, (sy * width + sx) * 4)
				end
				local t = 1 - sd / shadowSoft
				if t > 0 then
					over(0, 0, 0, math.min(1, t) * shadowOpacity)
				end
			end

			if wantGlow then
				local gd = buffer.readf32(dist :: buffer, o)
				local t = 1 - gd / glowRadius
				if t > 0 then
					-- Squared falloff: bright core, soft tail.
					over(opts.glowR or 255, opts.glowG or 255, opts.glowB or 255, t * t * glowOpacity)
				end
			end

			over(
				buffer.readu8(src, o + 0),
				buffer.readu8(src, o + 1),
				buffer.readu8(src, o + 2),
				buffer.readu8(src, o + 3) / 255
			)

			buffer.writeu8(out, o + 0, math.clamp(math.floor(accR + 0.5), 0, 255))
			buffer.writeu8(out, o + 1, math.clamp(math.floor(accG + 0.5), 0, 255))
			buffer.writeu8(out, o + 2, math.clamp(math.floor(accB + 0.5), 0, 255))
			buffer.writeu8(out, o + 3, math.clamp(math.floor(accA * 255 + 0.5), 0, 255))
		end
	end
	return out
end

return CaptureMath
