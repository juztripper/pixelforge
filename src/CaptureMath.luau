-- Pure pixel-buffer operations used by the capture pipeline. No plugin state;
-- all inputs/outputs are explicit. Kept in one place so the math is easy to
-- audit independently of the UI / orchestration code in init.server.luau.

local CaptureMath = {}

-- Bilinear resample of a cropped rect from `srcBuf` (RGBA8, srcW × srcH) into
-- a freshly allocated targetW × targetH RGBA8 buffer.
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

			for c = 0, 3 do
				local a = buffer.readu8(srcBuf, i00 + c)
				local b = buffer.readu8(srcBuf, i01 + c)
				local d = buffer.readu8(srcBuf, i10 + c)
				local e = buffer.readu8(srcBuf, i11 + c)
				local top = a + (b - a) * tx
				local bot = d + (e - d) * tx
				local v = top + (bot - top) * ty
				buffer.writeu8(out, (y * targetW + x) * 4 + c, math.clamp(math.floor(v + 0.5), 0, 255))
			end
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
