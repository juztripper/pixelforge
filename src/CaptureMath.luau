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
-- color. This matters because reverseBlend leaves transparent pixels as black,
-- so a plain bilinear downscale would drag that black into anti-aliased edges
-- and ring the silhouette with a dark halo. Alpha itself is plain bilinear, so
-- for fully-opaque images (Solid mode, all alpha = 255) the result is identical
-- to the old straight interpolation.
--
-- `transparentOutside` treats taps beyond the source as fully transparent
-- instead of clamping to the edge. Silhouette Fit and effect-space fitting use
-- it when the new crop extends past the captured region, which is background
-- by construction there.
function CaptureMath.resizeAndCrop(
	srcBuf: buffer,
	srcW: number,
	srcH: number,
	cropX: number,
	cropY: number,
	cropW: number,
	cropH: number,
	targetW: number,
	targetH: number,
	transparentOutside: boolean?
): buffer
	local out = buffer.create(targetW * targetH * 4)
	local outside = transparentOutside == true
	for y = 0, targetH - 1 do
		local fy = cropY + ((y + 0.5) / targetH) * cropH - 0.5
		local y0 = math.floor(fy)
		local ty = fy - y0
		-- Out-of-range rows contribute zero alpha (and therefore no colour).
		local rowIn0 = if outside then (y0 >= 0 and y0 < srcH) else true
		local rowIn1 = if outside then (y0 + 1 >= 0 and y0 + 1 < srcH) else true
		local y1 = math.max(0, math.min(y0 + 1, srcH - 1))
		y0 = math.max(0, math.min(y0, srcH - 1))
		for x = 0, targetW - 1 do
			local fx = cropX + ((x + 0.5) / targetW) * cropW - 0.5
			local x0 = math.floor(fx)
			local tx = fx - x0
			local colIn0 = if outside then (x0 >= 0 and x0 < srcW) else true
			local colIn1 = if outside then (x0 + 1 >= 0 and x0 + 1 < srcW) else true
			local x1 = math.max(0, math.min(x0 + 1, srcW - 1))
			x0 = math.max(0, math.min(x0, srcW - 1))

			local i00 = (y0 * srcW + x0) * 4
			local i01 = (y0 * srcW + x1) * 4
			local i10 = (y1 * srcW + x0) * 4
			local i11 = (y1 * srcW + x1) * 4

			-- Spatial bilinear weights for the four taps.
			local w00 = if rowIn0 and colIn0 then (1 - tx) * (1 - ty) else 0
			local w01 = if rowIn0 and colIn1 then tx * (1 - ty) else 0
			local w10 = if rowIn1 and colIn0 then (1 - tx) * ty else 0
			local w11 = if rowIn1 and colIn1 then tx * ty else 0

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

-- Two-background alpha extraction ("reverse blend"): triangulation matting,
-- after Smith & Blinn, "Blue Screen Matting" (SIGGRAPH 1996) -- solve per-pixel
-- coverage from two shots of the subject against known distinct backgrounds.
-- Here both backgrounds come from the SAME unlit fog backdrop set to pure
-- black then pure white; the amount the background shows through is the
-- pixel's transparency, independent of the subject's own color. This is strictly better than the old colored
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
-- tonemapper + exposure, which can lift and tint "black". Dividing that pedestal
-- by a small edge alpha explodes it into a bright coloured fringe.
--
-- `backgroundBuf`, when supplied, is a graded clean plate captured with the
-- subject hidden but the user's Atmosphere, colour grading, tonemapper, lights,
-- and exposure unchanged. It gives the exact background colour at EVERY pixel,
-- including view-dependent Atmosphere gradients that a four-corner average can
-- never represent. We can therefore do the proper background-subtracting unmix:
--   F = (colorBuf - (1 - alpha) * bg) / alpha
-- The local background cancels, so edge pixels resolve to the subject's graded
-- colour without inheriting a blue/coloured stroke from the scene. If no clean
-- plate is supplied (legacy/pure callers), the old four-corner average remains
-- as a conservative fallback.
--
-- Hiding a large bright subject can move the renderer's adaptive exposure
-- between the subject and clean-plate frames. Before comparing them, we learn a
-- per-channel clean-plate -> subject-frame mapping from pixels the linear matte
-- proves are background, removing coherent whole-frame drift.
--
-- `keepEffects` (opt-in, "Keep glow & bloom") additionally keeps graded post
-- effects which extend beyond the linear silhouette (Bloom, Neon glow, sun
-- rays) by unioning the matte with the graded difference
-- max(abs(colour - exposureMatchedBackground)) / 255. In 2.1-2.2 this union was
-- always on with a 2-byte floor, and it was the root cause of three reports:
-- frame-to-frame render noise became grain across the whole background, bright
-- subjects grew a white Bloom halo, and outlines traced the halo around Neon
-- parts instead of the model. So it is now opt-in and gated twice: the
-- difference must survive a 3x3 mean above EFFECT_NOISE_FLOOR (isolated noise
-- spikes average away, smooth glow does not), and it may only appear within a
-- band around the real silhouette (glow belongs to the subject; a speck far
-- away cannot). Without it the alpha is the exact geometric Retro matte.
local EFFECT_NOISE_FLOOR = 6
local EFFECT_BAND_FRACTION = 0.06

-- Pixels of `mask` (one byte per pixel, nonzero = set) within a Chebyshev
-- `radius`, as a 0/1 byte buffer. Separable running counts keep it O(W*H)
-- regardless of radius.
local function dilateBinary(mask: buffer, width: number, height: number, radius: number): buffer
	local readu8, writeu8 = buffer.readu8, buffer.writeu8
	local horizontal = buffer.create(width * height)
	for y = 0, height - 1 do
		local row = y * width
		local count = 0
		for x = 0, math.min(width - 1, radius) do
			if readu8(mask, row + x) ~= 0 then count += 1 end
		end
		for x = 0, width - 1 do
			writeu8(horizontal, row + x, if count > 0 then 1 else 0)
			local leaving = x - radius
			local entering = x + radius + 1
			if leaving >= 0 and readu8(mask, row + leaving) ~= 0 then count -= 1 end
			if entering < width and readu8(mask, row + entering) ~= 0 then count += 1 end
		end
	end
	local out = buffer.create(width * height)
	for x = 0, width - 1 do
		local count = 0
		for y = 0, math.min(height - 1, radius) do
			count += readu8(horizontal, y * width + x)
		end
		for y = 0, height - 1 do
			writeu8(out, y * width + x, if count > 0 then 1 else 0)
			local leaving = y - radius
			local entering = y + radius + 1
			if leaving >= 0 then count -= readu8(horizontal, leaving * width + x) end
			if entering < height then count += readu8(horizontal, entering * width + x) end
		end
	end
	return out
end
--
-- `outBuf` is optional and may alias `colorBuf`; exposure matching finishes its
-- read-only calibration pass before output begins, and each compositing source
-- pixel is read before its aliased output pixel is written. Capture uses that
-- alias to pay for the clean plate without increasing the peak number of
-- full-resolution buffers.
local function buildExposureMap(sums: { number }, counts: { number }, minSamples: number): { number }?
	local mapped = table.create(256, 0)
	local validValues = {}
	for value = 0, 255 do
		local count = counts[value + 1]
		if count >= minSamples then
			mapped[value + 1] = sums[value + 1] / count
			table.insert(validValues, value)
		end
	end
	if #validValues == 0 then return nil end

	-- The fog/Atmosphere background can use only a narrow byte range. Fill gaps
	-- by interpolating between observed values; outside that range, carry the
	-- nearest observed exposure delta rather than flattening to a constant.
	local nextIndex = 1
	for value = 0, 255 do
		while nextIndex <= #validValues and validValues[nextIndex] < value do
			nextIndex += 1
		end
		if counts[value + 1] < minSamples then
			local upper = validValues[nextIndex]
			local lower = validValues[nextIndex - 1]
			local estimate: number
			if lower and upper then
				local t = (value - lower) / (upper - lower)
				estimate = mapped[lower + 1] + (mapped[upper + 1] - mapped[lower + 1]) * t
			elseif lower then
				estimate = value + (mapped[lower + 1] - lower)
			else
				estimate = value + (mapped[(upper :: number) + 1] - (upper :: number))
			end
			mapped[value + 1] = estimate
		end
		mapped[value + 1] = math.clamp(math.floor(mapped[value + 1] + 0.5), 0, 255)
	end
	return mapped
end

function CaptureMath.reverseBlend(
	whiteBuf: buffer,
	blackBuf: buffer,
	colorBuf: buffer,
	width: number,
	height: number,
	backgroundBuf: buffer?,
	outBuf: buffer?,
	keepEffects: boolean?
): buffer
	local n = width * height
	local out = outBuf or buffer.create(n * 4)
	local SNAP_LO, SNAP_HI = 0.02, 0.98
	local plateMaps: { { number } }? = nil

	if backgroundBuf then
		-- Calibrate only when the clean-plate mismatch is coherent across most
		-- definite-background pixels. Localized Bloom/Blur/SunRays differences are
		-- deliberately sparse and must remain available to effectAlpha below.
		local sumsR = table.create(256, 0)
		local sumsG = table.create(256, 0)
		local sumsB = table.create(256, 0)
		local countsR = table.create(256, 0)
		local countsG = table.create(256, 0)
		local countsB = table.create(256, 0)
		local backgroundSamples = 0
		local shiftedSamples = 0
		-- The mapping is a 256-entry colour transform, so examining every pixel of
		-- an 8M+ ROI adds no useful precision. Keep a uniform, bounded sample across
		-- the full image; small captures still use every pixel.
		local sampleStride = math.max(1, math.floor(n / 131072))
		for i = 0, n - 1, sampleStride do
			local o = i * 4
			local matteAlpha = math.max(
				1 - (buffer.readu8(whiteBuf, o + 0) - buffer.readu8(blackBuf, o + 0)) / 255,
				1 - (buffer.readu8(whiteBuf, o + 1) - buffer.readu8(blackBuf, o + 1)) / 255,
				1 - (buffer.readu8(whiteBuf, o + 2) - buffer.readu8(blackBuf, o + 2)) / 255
			)
			if matteAlpha <= SNAP_LO then
				local bgR = buffer.readu8(backgroundBuf, o + 0)
				local bgG = buffer.readu8(backgroundBuf, o + 1)
				local bgB = buffer.readu8(backgroundBuf, o + 2)
				local colorR = buffer.readu8(colorBuf, o + 0)
				local colorG = buffer.readu8(colorBuf, o + 1)
				local colorB = buffer.readu8(colorBuf, o + 2)
				backgroundSamples += 1
				if math.max(
					math.abs(colorR - bgR),
					math.abs(colorG - bgG),
					math.abs(colorB - bgB)
				) > 2 then
					shiftedSamples += 1
				end
				local ri, gi, bi = bgR + 1, bgG + 1, bgB + 1
				sumsR[ri] += colorR
				sumsG[gi] += colorG
				sumsB[bi] += colorB
				countsR[ri] += 1
				countsG[gi] += 1
				countsB[bi] += 1
			end
		end

		-- At least 75% of the known background must move before we call it an
		-- exposure transition. The sample floor keeps tiny synthetic/local effects
		-- from teaching a bogus global transform.
		if backgroundSamples >= 256 and shiftedSamples * 4 >= backgroundSamples * 3 then
			local minSamples = math.max(8, math.floor(backgroundSamples / (256 * 128)))
			local mapR = buildExposureMap(sumsR, countsR, minSamples)
			local mapG = buildExposureMap(sumsG, countsG, minSamples)
			local mapB = buildExposureMap(sumsB, countsB, minSamples)
			if mapR and mapG and mapB then
				plateMaps = { mapR, mapG, mapB }
			end
		end
	end

	-- Legacy fallback: sample one global pedestal from the four corner patches.
	-- The live capture path always supplies a per-pixel graded clean plate.
	local bgR, bgG, bgB, bgN = 0, 0, 0, 0
	if not backgroundBuf then
		local PATCH, MARGIN = 8, 2
		local function patch(x0: number, y0: number)
			for y = math.max(0, y0), math.min(height - 1, y0 + PATCH - 1) do
				for x = math.max(0, x0), math.min(width - 1, x0 + PATCH - 1) do
					local i = (y * width + x) * 4
					bgR += buffer.readu8(colorBuf, i + 0)
					bgG += buffer.readu8(colorBuf, i + 1)
					bgB += buffer.readu8(colorBuf, i + 2)
					bgN += 1
				end
			end
		end
		patch(MARGIN, MARGIN)
		patch(width - MARGIN - PATCH, MARGIN)
		patch(MARGIN, height - MARGIN - PATCH)
		patch(width - MARGIN - PATCH, height - MARGIN - PATCH)
	end
	local pedR = if bgN > 0 then bgR / bgN else 0
	local pedG = if bgN > 0 then bgG / bgN else 0
	local pedB = if bgN > 0 then bgB / bgN else 0

	-- Opt-in effect retention: decide up front, per pixel, where a graded
	-- difference may become alpha (see the EFFECT_* notes above).
	local effectGate: buffer? = nil
	if keepEffects == true and backgroundBuf then
		local readu8, writeu8 = buffer.readu8, buffer.writeu8
		local difference = buffer.create(n)
		local matteMask = buffer.create(n)
		for i = 0, n - 1 do
			local o = i * 4
			local matteAlpha = math.max(
				1 - (readu8(whiteBuf, o + 0) - readu8(blackBuf, o + 0)) / 255,
				1 - (readu8(whiteBuf, o + 1) - readu8(blackBuf, o + 1)) / 255,
				1 - (readu8(whiteBuf, o + 2) - readu8(blackBuf, o + 2)) / 255
			)
			if matteAlpha > SNAP_LO then writeu8(matteMask, i, 1) end
			local bgR = readu8(backgroundBuf, o + 0)
			local bgG = readu8(backgroundBuf, o + 1)
			local bgB = readu8(backgroundBuf, o + 2)
			if plateMaps then
				bgR = plateMaps[1][bgR + 1]
				bgG = plateMaps[2][bgG + 1]
				bgB = plateMaps[3][bgB + 1]
			end
			writeu8(difference, i, math.min(255, math.max(
				math.abs(readu8(colorBuf, o + 0) - bgR),
				math.abs(readu8(colorBuf, o + 1) - bgG),
				math.abs(readu8(colorBuf, o + 2) - bgB)
			)))
		end
		local bandRadius = math.max(4, math.floor(math.max(width, height) * EFFECT_BAND_FRACTION + 0.5))
		local gate = dilateBinary(matteMask, width, height, bandRadius)
		-- 3x3 mean over in-bounds BACKGROUND neighbours only: the subject's own
		-- pixels differ hugely from the clean plate and would otherwise wave
		-- through every noise spike along the silhouette. Subject pixels need no
		-- gate (their matte already wins). Reuses the band buffer in place: each
		-- pixel only clears its own entry.
		for y = 0, height - 1 do
			for x = 0, width - 1 do
				local i = y * width + x
				if readu8(gate, i) ~= 0 and readu8(matteMask, i) == 0 then
					local sum, count = 0, 0
					for yy = math.max(0, y - 1), math.min(height - 1, y + 1) do
						local row = yy * width
						for xx = math.max(0, x - 1), math.min(width - 1, x + 1) do
							if readu8(matteMask, row + xx) == 0 then
								sum += readu8(difference, row + xx)
								count += 1
							end
						end
					end
					if sum <= EFFECT_NOISE_FLOOR * count then
						writeu8(gate, i, 0)
					end
				end
			end
		end
		effectGate = gate
	end

	-- Below SNAP_LO -> fully transparent, above SNAP_HI -> fully opaque. A gentle
	-- snap only (the linear/fog setup yields clean mattes) so genuine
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
		local matteAlpha = math.max(aR, aG, aB)
		if matteAlpha < 0 then matteAlpha = 0 elseif matteAlpha > 1 then matteAlpha = 1 end
		if matteAlpha <= SNAP_LO then
			matteAlpha = 0
		elseif matteAlpha >= SNAP_HI then
			matteAlpha = 1
		end

		-- With a clean plate, read BOTH sources before any aliased output write.
		local localBgR, localBgG, localBgB = pedR, pedG, pedB
		local colorR: number? = nil
		local colorG: number? = nil
		local colorB: number? = nil
		local effectAlpha = 0
		if backgroundBuf then
			localBgR = buffer.readu8(backgroundBuf, o + 0)
			localBgG = buffer.readu8(backgroundBuf, o + 1)
			localBgB = buffer.readu8(backgroundBuf, o + 2)
			if plateMaps then
				localBgR = plateMaps[1][localBgR + 1]
				localBgG = plateMaps[2][localBgG + 1]
				localBgB = plateMaps[3][localBgB + 1]
			end
			colorR = buffer.readu8(colorBuf, o + 0)
			colorG = buffer.readu8(colorBuf, o + 1)
			colorB = buffer.readu8(colorBuf, o + 2)
			if effectGate and buffer.readu8(effectGate, i) ~= 0 then
				effectAlpha = math.max(
					math.abs((colorR :: number) - localBgR),
					math.abs((colorG :: number) - localBgG),
					math.abs((colorB :: number) - localBgB)
				) / 255
			end
		end
		local alpha = math.max(matteAlpha, effectAlpha)

		if alpha <= 0 then
			buffer.writeu8(out, o + 0, 0)
			buffer.writeu8(out, o + 1, 0)
			buffer.writeu8(out, o + 2, 0)
			buffer.writeu8(out, o + 3, 0)
		else
			-- Background-subtracting unmix. The scalar pedestal exists only for
			-- legacy callers; clean-plate values were read before any aliased write.
			local oneMinusA = 1 - alpha
			if not colorR then colorR = buffer.readu8(colorBuf, o + 0) end
			if not colorG then colorG = buffer.readu8(colorBuf, o + 1) end
			if not colorB then colorB = buffer.readu8(colorBuf, o + 2) end
			local cr = ((colorR :: number) - oneMinusA * localBgR) / alpha
			local cg = ((colorG :: number) - oneMinusA * localBgG) / alpha
			local cb = ((colorB :: number) - oneMinusA * localBgB) / alpha
			buffer.writeu8(out, o + 0, math.clamp(math.floor(cr + 0.5), 0, 255))
			buffer.writeu8(out, o + 1, math.clamp(math.floor(cg + 0.5), 0, 255))
			buffer.writeu8(out, o + 2, math.clamp(math.floor(cb + 0.5), 0, 255))
			buffer.writeu8(out, o + 3, math.clamp(math.floor(alpha * 255 + 0.5), 0, 255))
		end
	end
	return out
end

-- Sanity check for the matte pair. Pixels where the graded pass equals the
-- subject-hidden clean plate are background, and a working fog/backstop makes
-- the white and black passes differ there (alpha ~0). When the renderer did
-- not pick up the background swap (seen with Studio's Device Simulator at high
-- resolution on some Windows GPUs: "Error creating texture: 80070057"), the
-- passes are identical and that background comes out fully opaque sky. Returns
-- true only when most known background is opaque; too little known background
-- (subject fills the frame, exposure shift) answers false.
local LEAK_PLATE_TOLERANCE = 3
local LEAK_MIN_BACKGROUND_FRACTION = 0.02
local LEAK_OPAQUE_FRACTION = 0.5

function CaptureMath.matteBackgroundLeaked(
	whiteBuf: buffer,
	blackBuf: buffer,
	colorBuf: buffer,
	backgroundBuf: buffer,
	width: number,
	height: number
): boolean
	local readu8 = buffer.readu8
	local n = width * height
	local stride = math.max(1, math.floor(n / 65536))
	local samples, background, opaque = 0, 0, 0
	for i = 0, n - 1, stride do
		local o = i * 4
		samples += 1
		if math.abs(readu8(colorBuf, o) - readu8(backgroundBuf, o)) <= LEAK_PLATE_TOLERANCE
			and math.abs(readu8(colorBuf, o + 1) - readu8(backgroundBuf, o + 1)) <= LEAK_PLATE_TOLERANCE
			and math.abs(readu8(colorBuf, o + 2) - readu8(backgroundBuf, o + 2)) <= LEAK_PLATE_TOLERANCE then
			background += 1
			-- Same test as reverseBlend's SNAP_HI: every channel within ~5/255.
			if readu8(whiteBuf, o) - readu8(blackBuf, o) <= 5
				and readu8(whiteBuf, o + 1) - readu8(blackBuf, o + 1) <= 5
				and readu8(whiteBuf, o + 2) - readu8(blackBuf, o + 2) <= 5 then
				opaque += 1
			end
		end
	end
	if background < 64 or background < samples * LEAK_MIN_BACKGROUND_FRACTION then
		return false
	end
	return opaque >= background * LEAK_OPAQUE_FRACTION
end

-- Alpha bleed (a.k.a. edge padding / dilation): fill the RGB of EVERY
-- transparent pixel with the color of a nearby reliable visible pixel, leaving the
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
-- Every pixel tracks the coordinate of the best nearby visible "seed" found so
-- far. Seed distance includes a small reliability penalty for low-alpha pixels:
-- reverse-unmixing necessarily magnifies one-byte screenshot quantisation as
-- alpha approaches zero, so letting an alpha=1 fringe seed an entire transparent
-- region can turn that harmless subpixel noise into a coloured mipmap stroke.
-- A more-opaque seed up to roughly four pixels farther away wins instead; an
-- isolated translucent particle still seeds its own neighbourhood once no
-- reliable surface is nearby. Visible pixels and every alpha value stay intact.
-- A forward raster sweep propagates seeds from already-visited neighbors
-- (W, NW, N, NE); a backward sweep propagates from the other four (E, SE, S, SW).
-- After both sweeps each transparent pixel knows a near-best visible seed and
-- copies its RGB. O(width*height) total, so it stays cheap even at 1024². Mutates
-- `buf` in place and returns it. Fully opaque buffers (Solid / scene mode) have
-- every pixel as a seed, so nothing is filled and the output equals the input.
function CaptureMath.bleedAlpha(buf: buffer, width: number, height: number): buffer
	local n = width * height
	if n == 0 then return buf end

	local INF = 1e30
	local NO_SEED = 0xFFFFFFFF
	local RELIABILITY_RADIUS_SQ = 16 -- low-alpha seed yields to a solid seed within ~4px
	-- A packed u32 seed index replaces separate x/y coordinate planes. Deriving
	-- x/y in relax saves four bytes per pixel (64 MiB at 4096 squared).
	local seedIndex = buffer.create(n * 4) -- nearest seed's y*width+x (u32)
	local dist = buffer.create(n * 4) -- squared distance + seed reliability cost
	-- Lookup avoids repeating the divide/multiply cost in every neighbour relax.
	local seedCosts = table.create(256, 0)
	for alphaByte = 0, 255 do
		local weakness = 1 - alphaByte / 255
		seedCosts[alphaByte] = weakness * weakness * RELIABILITY_RADIUS_SQ
	end

	local anySeed = false
	for y = 0, height - 1 do
		local row = y * width
		for x = 0, width - 1 do
			local i = row + x
			local alphaByte = buffer.readu8(buf, i * 4 + 3)
			if alphaByte > 0 then
				buffer.writeu32(seedIndex, i * 4, i)
				buffer.writef32(dist, i * 4, seedCosts[alphaByte])
				anySeed = true
			else
				buffer.writeu32(seedIndex, i * 4, NO_SEED)
				buffer.writef32(dist, i * 4, INF)
			end
		end
	end
	if not anySeed then return buf end -- nothing visible to bleed from

	-- Adopt neighbor `ni`'s seed for pixel `i` if it is nearer than i's current.
	local function relax(i: number, x: number, y: number, ni: number)
		if buffer.readf32(dist, ni * 4) >= INF then return end
		local candidateSeed = buffer.readu32(seedIndex, ni * 4)
		if candidateSeed == NO_SEED then return end
		local nsx = candidateSeed % width
		local nsy = math.floor(candidateSeed / width)
		local ddx = x - nsx
		local ddy = y - nsy
		local seedAlpha = buffer.readu8(buf, candidateSeed * 4 + 3)
		local cand = ddx * ddx + ddy * ddy + seedCosts[seedAlpha]
		if cand < buffer.readf32(dist, i * 4) then
			buffer.writef32(dist, i * 4, cand)
			buffer.writeu32(seedIndex, i * 4, candidateSeed)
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
			local sourceIndex = buffer.readu32(seedIndex, off)
			local soff = sourceIndex * 4
			buffer.writeu8(buf, off + 0, buffer.readu8(buf, soff + 0))
			buffer.writeu8(buf, off + 1, buffer.readu8(buf, soff + 1))
			buffer.writeu8(buf, off + 2, buffer.readu8(buf, soff + 2))
		end
	end
	return buf
end

-- Whether a buffer contains any pixel that is not fully opaque. Silhouette
-- effects (outline / glow / shadow) need that alpha boundary; on a Solid or
-- Whole-view capture the entire canvas is opaque, so applying them would either
-- do nothing or outline the rectangular image edge instead of the subject.
function CaptureMath.hasTransparency(buf: buffer, width: number, height: number): boolean
	for i = 0, width * height - 1 do
		if buffer.readu8(buf, i * 4 + 3) < 255 then return true end
	end
	return false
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
--   alphaSrc: optional buffer whose alpha defines the silhouette (see
--             coreAlphaSource); the stroke still composites under srcBuf
--   skipInset: the caller already reserved room (fitWithMargin), so do not
--             shrink the content again
function CaptureMath.applyOutline(
	srcBuf: buffer,
	width: number,
	height: number,
	radius: number,
	color: Color3,
	opacity: number,
	alphaSrc: buffer?,
	skipInset: boolean?
): buffer
	local total = width * height
	local out = buffer.create(total * 4)
	if radius <= 0 or opacity <= 0 then
		buffer.copy(out, 0, srcBuf, 0, total * 4)
		return out
	end
	local pad = if skipInset then 0 else radius
	local inset = insetForOutline(srcBuf, width, height, pad)
	local shape = if alphaSrc then insetForOutline(alphaSrc, width, height, pad) else inset
	local dilated = dilateAlpha(shape, width, height, radius)
	local sr = color.R * 255
	local sg = color.G * 255
	local sb = color.B * 255
	for i = 0, total - 1 do
		local off = i * 4
		local origA = buffer.readu8(inset, off + 3)
		local dA = buffer.readu8(dilated, i)
		-- The stroke fills where the dilated silhouette exceeds the silhouette
		-- itself; with a core shape that includes under a kept glow halo.
		local addA = math.max(0, dA - buffer.readu8(shape, off + 3)) * opacity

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

-- One separable box-blur pass over a one-byte-per-pixel alpha field. Running
-- sums keep the pass O(width*height), rather than rescanning every tap for every
-- pixel. Samples outside the image are transparent (zero), so effects naturally
-- fade into -- and clip at -- the canvas edge.
local function boxBlurAlpha(alpha: buffer, width: number, height: number, radius: number): buffer
	local total = width * height
	local out = buffer.create(total)
	if radius <= 0 or total == 0 then
		buffer.copy(out, 0, alpha, 0, total)
		return out
	end

	local horizontal = buffer.create(total)
	local kernelSize = radius * 2 + 1
	for y = 0, height - 1 do
		local row = y * width
		local sum = 0
		for x = 0, math.min(width - 1, radius) do
			sum += buffer.readu8(alpha, row + x)
		end
		for x = 0, width - 1 do
			buffer.writeu8(horizontal, row + x, math.clamp(math.floor(sum / kernelSize + 0.5), 0, 255))
			local leaving = x - radius
			local entering = x + radius + 1
			if leaving >= 0 then
				sum -= buffer.readu8(alpha, row + leaving)
			end
			if entering < width then
				sum += buffer.readu8(alpha, row + entering)
			end
		end
	end

	for x = 0, width - 1 do
		local sum = 0
		for y = 0, math.min(height - 1, radius) do
			sum += buffer.readu8(horizontal, y * width + x)
		end
		for y = 0, height - 1 do
			buffer.writeu8(out, y * width + x, math.clamp(math.floor(sum / kernelSize + 0.5), 0, 255))
			local leaving = y - radius
			local entering = y + radius + 1
			if leaving >= 0 then
				sum -= buffer.readu8(horizontal, leaving * width + x)
			end
			if entering < height then
				sum += buffer.readu8(horizontal, entering * width + x)
			end
		end
	end
	return out
end

-- A few small box blurs convolved together give a much softer, more circular
-- falloff than one large box. Splitting the requested radius across at most
-- three passes keeps the total support equal to `radius`, while each pass uses
-- running sums, so this remains O(width*height) for a fixed number of passes
-- (and comfortably within the requested O(width*height*radius) ceiling).
local function softenAlpha(alpha: buffer, width: number, height: number, radius: number): buffer
	local roundedRadius = math.max(0, math.floor(radius + 0.5))
	local total = width * height
	if roundedRadius <= 0 or total == 0 then
		local copy = buffer.create(total)
		buffer.copy(copy, 0, alpha, 0, total)
		return copy
	end

	local current = alpha
	local baseRadius = math.floor(roundedRadius / 3)
	local extra = roundedRadius % 3
	for pass = 1, 3 do
		local passRadius = baseRadius + (if pass <= extra then 1 else 0)
		if passRadius > 0 then
			current = boxBlurAlpha(current, width, height, passRadius)
		end
	end
	return current
end

-- Bilinear alpha lookup with transparent sampling beyond the canvas. Fractional
-- offsets therefore move a shadow smoothly instead of snapping it to pixels.
local function sampleAlpha(srcBuf: buffer, width: number, height: number, x: number, y: number): number
	local x0 = math.floor(x)
	local y0 = math.floor(y)
	local tx = x - x0
	local ty = y - y0
	local value = 0
	for iy = 0, 1 do
		local py = y0 + iy
		if py >= 0 and py < height then
			local wy = if iy == 0 then 1 - ty else ty
			for ix = 0, 1 do
				local px = x0 + ix
				if px >= 0 and px < width then
					local wx = if ix == 0 then 1 - tx else tx
					value += buffer.readu8(srcBuf, (py * width + px) * 4 + 3) * wx * wy
				end
			end
		end
	end
	return value
end

-- Composite a constant-colour alpha field UNDER an RGBA source. Inputs and
-- output use straight (un-premultiplied) RGBA, so RGB is accumulated in
-- premultiplied form and divided by the combined alpha only at the end:
--   A = As + Ab(1-As)
--   C = (Cs*As + Cb*Ab(1-As)) / A
-- Fully-transparent pixels retain the source's RGB bleed. It is invisible at
-- this stage but prevents Roblox's later, alpha-unweighted mipmaps from pulling
-- black into the silhouette.
local function compositeTintUnder(
	srcBuf: buffer,
	alpha: buffer,
	width: number,
	height: number,
	color: Color3,
	opacity: number
): buffer
	local total = width * height
	local out = buffer.create(total * 4)
	local opacityClamped = math.clamp(opacity, 0, 1)
	if opacityClamped <= 0 then
		buffer.copy(out, 0, srcBuf, 0, total * 4)
		return out
	end

	local tintR = math.clamp(color.R, 0, 1) * 255
	local tintG = math.clamp(color.G, 0, 1) * 255
	local tintB = math.clamp(color.B, 0, 1) * 255
	for i = 0, total - 1 do
		local off = i * 4
		local srcA = buffer.readu8(srcBuf, off + 3) / 255
		local backA = buffer.readu8(alpha, i) / 255 * opacityClamped
		local backWeight = backA * (1 - srcA)
		local resultA = srcA + backWeight

		if resultA > 1e-6 then
			local resultR = (buffer.readu8(srcBuf, off + 0) * srcA + tintR * backWeight) / resultA
			local resultG = (buffer.readu8(srcBuf, off + 1) * srcA + tintG * backWeight) / resultA
			local resultB = (buffer.readu8(srcBuf, off + 2) * srcA + tintB * backWeight) / resultA
			buffer.writeu8(out, off + 0, math.clamp(math.floor(resultR + 0.5), 0, 255))
			buffer.writeu8(out, off + 1, math.clamp(math.floor(resultG + 0.5), 0, 255))
			buffer.writeu8(out, off + 2, math.clamp(math.floor(resultB + 0.5), 0, 255))
		else
			-- Preserve capture-time alpha bleed when neither layer is visible.
			buffer.writeu8(out, off + 0, buffer.readu8(srcBuf, off + 0))
			buffer.writeu8(out, off + 1, buffer.readu8(srcBuf, off + 1))
			buffer.writeu8(out, off + 2, buffer.readu8(srcBuf, off + 2))
		end
		buffer.writeu8(out, off + 3, math.clamp(math.floor(resultA * 255 + 0.5), 0, 255))
	end
	return out
end

-- Add a blurred, offset copy of the source silhouette beneath the image.
-- Offsets and blurRadius are measured in pixels; offsets may be fractional.
-- The canvas size is unchanged, so a shadow extending beyond it is clipped.
function CaptureMath.applyDropShadow(
	srcBuf: buffer,
	width: number,
	height: number,
	offsetX: number,
	offsetY: number,
	blurRadius: number,
	color: Color3,
	opacity: number,
	alphaSrc: buffer?
): buffer
	local total = width * height
	if total == 0 or opacity <= 0 then
		local out = buffer.create(total * 4)
		buffer.copy(out, 0, srcBuf, 0, total * 4)
		return out
	end

	local shapeBuf = alphaSrc or srcBuf
	local shiftedAlpha = buffer.create(total)
	for y = 0, height - 1 do
		for x = 0, width - 1 do
			-- output(x,y) = source(x-offset), which moves the silhouette by offset.
			local a = sampleAlpha(shapeBuf, width, height, x - offsetX, y - offsetY)
			buffer.writeu8(shiftedAlpha, y * width + x, math.clamp(math.floor(a + 0.5), 0, 255))
		end
	end
	local shadowAlpha = softenAlpha(shiftedAlpha, width, height, blurRadius)
	return compositeTintUnder(srcBuf, shadowAlpha, width, height, color, opacity)
end

-- Shade the INSIDE edge of the alpha silhouette. This is the inset counterpart
-- to a drop shadow: an inverted, offset silhouette is softened, masked by the
-- original alpha, then composited over the source without changing its alpha.
-- It remains O(width*height) because it reuses the running-sum blur above.
function CaptureMath.applyInnerShadow(
	srcBuf: buffer,
	width: number,
	height: number,
	offsetX: number,
	offsetY: number,
	blurRadius: number,
	color: Color3,
	opacity: number
): buffer
	local total = width * height
	local out = buffer.create(total * 4)
	if total == 0 or opacity <= 0 then
		buffer.copy(out, 0, srcBuf, 0, total * 4)
		return out
	end

	local outside = buffer.create(total)
	for y = 0, height - 1 do
		for x = 0, width - 1 do
			-- Move the transparent exterior inward from the requested direction.
			local shiftedA = sampleAlpha(srcBuf, width, height, x + offsetX, y + offsetY)
			buffer.writeu8(outside, y * width + x, math.clamp(math.floor(255 - shiftedA + 0.5), 0, 255))
		end
	end
	local softened = softenAlpha(outside, width, height, blurRadius)
	local tintR = math.clamp(color.R, 0, 1) * 255
	local tintG = math.clamp(color.G, 0, 1) * 255
	local tintB = math.clamp(color.B, 0, 1) * 255
	local op = math.clamp(opacity, 0, 1)
	for i = 0, total - 1 do
		local off = i * 4
		local srcA = buffer.readu8(srcBuf, off + 3) / 255
		local shade = buffer.readu8(softened, i) / 255 * srcA * op
		buffer.writeu8(out, off + 0, math.clamp(math.floor(buffer.readu8(srcBuf, off + 0) * (1 - shade) + tintR * shade + 0.5), 0, 255))
		buffer.writeu8(out, off + 1, math.clamp(math.floor(buffer.readu8(srcBuf, off + 1) * (1 - shade) + tintG * shade + 0.5), 0, 255))
		buffer.writeu8(out, off + 2, math.clamp(math.floor(buffer.readu8(srcBuf, off + 2) * (1 - shade) + tintB * shade + 0.5), 0, 255))
		buffer.writeu8(out, off + 3, buffer.readu8(srcBuf, off + 3))
	end
	return out
end

-- Add a soft colour halo around the source alpha silhouette. The blurred alpha
-- is composited underneath the unmodified source, so opaque source pixels stay
-- byte-for-byte visually unchanged and anti-aliased edges combine correctly.
function CaptureMath.applyOuterGlow(
	srcBuf: buffer,
	width: number,
	height: number,
	radius: number,
	color: Color3,
	opacity: number,
	alphaSrc: buffer?
): buffer
	local total = width * height
	local roundedRadius = math.max(0, math.floor(radius + 0.5))
	if total == 0 or roundedRadius <= 0 or opacity <= 0 then
		local out = buffer.create(total * 4)
		buffer.copy(out, 0, srcBuf, 0, total * 4)
		return out
	end

	local shapeBuf = alphaSrc or srcBuf
	local sourceAlpha = buffer.create(total)
	for i = 0, total - 1 do
		buffer.writeu8(sourceAlpha, i, buffer.readu8(shapeBuf, i * 4 + 3))
	end
	local glowAlpha = softenAlpha(sourceAlpha, width, height, roundedRadius)
	return compositeTintUnder(srcBuf, glowAlpha, width, height, color, opacity)
end

-- Alpha-weighted bilinear sample of one straight-RGB channel. Weighting RGB by
-- alpha before interpolation prevents fully-transparent bleed colours from
-- becoming visible when a shifted channel crosses the silhouette boundary.
local function sampleColorChannel(
	srcBuf: buffer,
	width: number,
	height: number,
	x: number,
	y: number,
	channel: number
): number
	local x0 = math.floor(x)
	local y0 = math.floor(y)
	local tx = x - x0
	local ty = y - y0
	local weightedColor = 0
	local weightedAlpha = 0
	for iy = 0, 1 do
		local py = y0 + iy
		if py >= 0 and py < height then
			local wy = if iy == 0 then 1 - ty else ty
			for ix = 0, 1 do
				local px = x0 + ix
				if px >= 0 and px < width then
					local wx = if ix == 0 then 1 - tx else tx
					local off = (py * width + px) * 4
					local weight = wx * wy * buffer.readu8(srcBuf, off + 3)
					weightedColor += buffer.readu8(srcBuf, off + channel) * weight
					weightedAlpha += weight
				end
			end
		end
	end
	return if weightedAlpha > 1e-6 then weightedColor / weightedAlpha else 0
end

-- Horizontal RGB channel separation. Red is shifted left and blue right by
-- `amount` pixels while green remains anchored; a negative amount reverses the
-- direction. The original alpha is preserved exactly, so the effect changes
-- colour without growing or eroding the icon silhouette. Fractional amounts
-- use alpha-correct bilinear sampling for smooth live-slider updates.
function CaptureMath.applyChromaticAberration(
	srcBuf: buffer,
	width: number,
	height: number,
	amount: number
): buffer
	local total = width * height
	local out = buffer.create(total * 4)
	if total == 0 or math.abs(amount) < 1e-6 then
		buffer.copy(out, 0, srcBuf, 0, total * 4)
		return out
	end

	for y = 0, height - 1 do
		for x = 0, width - 1 do
			local off = (y * width + x) * 4
			local alpha = buffer.readu8(srcBuf, off + 3)
			if alpha == 0 then
				-- Effect is invisible here; retain the source's mip-safe RGB bleed.
				buffer.writeu8(out, off + 0, buffer.readu8(srcBuf, off + 0))
				buffer.writeu8(out, off + 1, buffer.readu8(srcBuf, off + 1))
				buffer.writeu8(out, off + 2, buffer.readu8(srcBuf, off + 2))
			else
				-- Sampling x+amount moves the red image left; x-amount moves blue right.
				local red = sampleColorChannel(srcBuf, width, height, x + amount, y, 0)
				local blue = sampleColorChannel(srcBuf, width, height, x - amount, y, 2)
				buffer.writeu8(out, off + 0, math.clamp(math.floor(red + 0.5), 0, 255))
				buffer.writeu8(out, off + 1, buffer.readu8(srcBuf, off + 1))
				buffer.writeu8(out, off + 2, math.clamp(math.floor(blue + 0.5), 0, 255))
			end
			buffer.writeu8(out, off + 3, alpha)
		end
	end
	return out
end

-- Compute the centered crop rect (in source pixels) that fits the target
-- aspect ratio inside a source image. Returns (cropX, cropY, cropW, cropH).
-- Inclusive bounding box of pixels with alpha above `threshold` (0..255,
-- default 2: alpha-quantisation dust must not define the silhouette). Returns
-- nil for an empty image.
function CaptureMath.alphaBounds(
	buf: buffer,
	width: number,
	height: number,
	threshold: number?
): (number?, number?, number?, number?)
	local cut = threshold or 2
	local readu8 = buffer.readu8
	local minX, minY, maxX, maxY = width, height, -1, -1
	for y = 0, height - 1 do
		local row = y * width
		local first = -1
		for x = 0, width - 1 do
			if readu8(buf, (row + x) * 4 + 3) > cut then
				first = x
				break
			end
		end
		if first >= 0 then
			if y < minY then minY = y end
			maxY = y
			if first < minX then minX = first end
			-- Scan back from the right edge only as far as the current maximum.
			for x = width - 1, math.max(first, maxX + 1), -1 do
				if readu8(buf, (row + x) * 4 + 3) > cut then
					maxX = x
					break
				end
			end
		end
	end
	if maxY < 0 then return nil, nil, nil, nil end
	if maxX < minX then maxX = minX end
	return minX, minY, maxX, maxY
end

-- Effect-safe fit ("Reserve space for effects"): guarantee `margin` px of
-- transparent border around the visible content so outlines, glows, shadows
-- and sketch strokes fade out instead of clipping at the canvas edge. Content
-- that already has room is returned untouched (same buffer, false); otherwise
-- it is scaled down only as much as needed and nudged the minimum distance,
-- so a centred icon stays centred and an off-centre layout is respected.
function CaptureMath.fitWithMargin(src: buffer, width: number, height: number, margin: number): (buffer, boolean)
	local m = math.max(0, margin)
	if m <= 0 then return src, false end
	local minX, minY, maxX, maxY = CaptureMath.alphaBounds(src, width, height)
	if not minX then return src, false end
	local x0, y0, x1, y1 = minX :: number, minY :: number, (maxX :: number) + 1, (maxY :: number) + 1
	if x0 >= m and y0 >= m and width - x1 >= m and height - y1 >= m then
		return src, false
	end
	local bw, bh = x1 - x0, y1 - y0
	local s = math.min(1, (width - 2 * m) / bw, (height - 2 * m) / bh)
	s = math.max(s, 0.05)
	local cx, cy = (x0 + x1) / 2, (y0 + y1) / 2
	local halfW, halfH = bw * s / 2, bh * s / 2
	local function place(center: number, half: number, size: number): number
		local lo, hi = m + half, size - m - half
		if lo > hi then return size / 2 end
		return math.clamp(center, lo, hi)
	end
	local tx = place(cx, halfW, width)
	local ty = place(cy, halfH, height)
	-- Output pixel x samples source cx + (x - tx) / s.
	local out = CaptureMath.resizeAndCrop(
		src, width, height,
		cx - tx / s, cy - ty / s, width / s, height / s,
		width, height, true
	)
	return out, true
end

-- Silhouette Fit: refine an Auto Fit crop to the subject's ACTUAL rendered
-- silhouette. Auto Fit solves against part bounding boxes (the only geometry a
-- store plugin can read without the mesh APIs that trip the Creator Store
-- scanner), which is loose and off-centre on rolled or irregular models. The
-- capture already has the exact alpha, so: centre the crop on the alpha bounds
-- and size it so the limiting axis fills the frame minus `padding` (fraction
-- per edge, 0..0.2).
--
-- Never zooms past one source pixel per output pixel (`limited` reports that,
-- so the caller can move the camera and re-shoot at full sharpness). Returns
-- nil when there is nothing to improve or the subject touches the frame (a
-- clipped silhouette has unknown true bounds, so WYSIWYG wins). The returned
-- crop may extend past the buffer: sample it with transparentOutside.
--   dx, dy      : silhouette-centre offset from the crop centre, crop fractions
--   zoom        : crop width / width the framing needs (> 1 = camera should
--                 move closer); this drives the camera correction
--   appliedZoom : what the returned crop itself applied (<= zoom)
function CaptureMath.silhouetteCrop(
	buf: buffer,
	bufW: number,
	bufH: number,
	cropX: number,
	cropY: number,
	cropW: number,
	cropH: number,
	outW: number,
	outH: number,
	padding: number
): any?
	local minX, minY, maxX, maxY = CaptureMath.alphaBounds(buf, bufW, bufH, 8)
	if not minX then return nil end
	local x0, y0 = minX :: number, minY :: number
	local x1, y1 = (maxX :: number) + 1, (maxY :: number) + 1
	-- The buffer is only the crop plus a 1 px read gutter, so a silhouette the
	-- frame cut simply ends AT the crop edge. Treat edge contact as cut: its
	-- true bounds are unknown, and refitting would move the camera on a guess.
	local slack = 0.5
	if x0 <= cropX + slack or y0 <= cropY + slack
		or x1 >= cropX + cropW - slack or y1 >= cropY + cropH - slack then
		return nil
	end
	local bw, bh = math.max(1, x1 - x0), math.max(1, y1 - y0)
	local aspect = outW / outH
	local inner = 1 - 2 * math.clamp(padding, 0, 0.2)
	local needW = math.max(bw, bh * aspect) / inner
	local minW = math.min(cropW, outW)
	local w = math.max(needW, minW)
	local h = w / aspect
	local cx, cy = (x0 + x1) / 2, (y0 + y1) / 2
	local dx = (cx - (cropX + cropW / 2)) / cropW
	local dy = (cy - (cropY + cropH / 2)) / cropH
	-- What the framing NEEDS (for the camera) vs what this crop could apply
	-- without upscaling. When the frame is already about output-sized (the
	-- Device Simulator supersamples to exactly that), the crop can only
	-- re-centre, and the camera must do the zooming.
	local desiredZoom = cropW / needW
	if math.abs(dx) < 0.002 and math.abs(dy) < 0.002 and math.abs(desiredZoom - 1) < 0.004 then
		return nil
	end
	return {
		x = cx - w / 2,
		y = cy - h / 2,
		w = w,
		h = h,
		dx = dx,
		dy = dy,
		zoom = desiredZoom,
		appliedZoom = cropW / w,
		limited = needW < minW - 0.5,
	}
end

-- Alpha source for silhouette effects on a capture that kept glow/bloom: the
-- soft halo (low alpha) is remapped away so Outline / Outer glow / Drop shadow
-- hug the solid model instead of tracing the glow around Neon parts. RGB is
-- copied but irrelevant; callers pass this only as the effects' alpha source.
function CaptureMath.coreAlphaSource(src: buffer, width: number, height: number): buffer
	local total = width * height
	local out = buffer.create(total * 4)
	buffer.copy(out, 0, src, 0, total * 4)
	local LO, HI = 0.35 * 255, 0.65 * 255
	for i = 0, total - 1 do
		local o = i * 4 + 3
		local a = buffer.readu8(src, o)
		local t = math.clamp((a - LO) / (HI - LO), 0, 1)
		buffer.writeu8(out, o, math.floor(t * t * (3 - 2 * t) * 255 + 0.5))
	end
	return out
end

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
