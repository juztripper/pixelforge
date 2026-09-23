-- Shared immutable renderer for Edit, presets, Batch, recapture and export.
-- Pure factory: colors may be Color3 values or persisted primitive triples.
local EditPipeline = {}

function EditPipeline.create(CaptureMath)
	local api = {}
	local function color(value)
		if type(value) == "table" and value[1] then return { R = value[1], G = value[2], B = value[3] } end
		return value or { R = 0, G = 0, B = 0 }
	end
	local function pixels(value, scale)
		return if (value or 0) > 0 then math.max(1, math.floor(value * scale + 0.5)) else 0
	end

	function api.margins(v, w, h, scale)
		scale = scale or 1
		local outline = if v.outlineEnabled and (v.outlineOpacity or 0) > 0 then pixels(v.outlineThickness, scale) else 0
		local glow = if v.glowEnabled and (v.glowOpacity or 0) > 0 then pixels(v.glowRadius, scale) else 0
		local shadow = v.shadowEnabled and (v.shadowOpacity or 0) > 0
		local blur = if shadow then pixels(v.shadowBlur, scale) else 0
		local dx = if shadow then math.floor((v.shadowOffsetX or 0) * scale + 0.5) else 0
		local dy = if shadow then math.floor((v.shadowOffsetY or 0) * scale + 0.5) else 0
		local active = outline + glow + blur + math.abs(dx) + math.abs(dy) > 0
		local base = outline + glow + (if active then 1 else 0)
		-- Each effect reads the preceding result: their supports ADD, including
		-- the shadow of the glow and outline. softenAlpha's exact reach is radius.
		local m = { left = base + math.max(0, blur - dx), right = base + math.max(0, blur + dx),
			top = base + math.max(0, blur - dy), bottom = base + math.max(0, blur + dy), active = active, limited = false }
		for _, side in { "left", "right", "top", "bottom" } do
			local cap = math.floor((if side == "left" or side == "right" then w else h) * 0.4)
			if m[side] > cap then m.limited = true; m[side] = cap end
		end
		return m
	end

	local function inset(src, mask, w, h, m)
		local scale = math.min((w - m.left - m.right) / w, (h - m.top - m.bottom) / h)
		local cw, ch = math.max(1, math.floor(w * scale)), math.max(1, math.floor(h * scale))
		local x = m.left + math.floor((w - m.left - m.right - cw) / 2)
		local y = m.top + math.floor((h - m.top - m.bottom - ch) / 2)
		local small = CaptureMath.resizeAndCrop(src, w, h, 0, 0, w, h, cw, ch)
		local out = buffer.create(w * h * 4)
		for row = 0, ch - 1 do buffer.copy(out, ((y + row) * w + x) * 4, small, row * cw * 4, cw * 4) end
		local outMask = nil
		if mask then
			local smallMask = CaptureMath.resizeMask(mask, w, h, 0, 0, w, h, cw, ch)
			outMask = buffer.create(w * h)
			for row = 0, ch - 1 do buffer.copy(outMask, (y + row) * w + x, smallMask, row * cw, cw) end
		end
		return out, outMask
	end

	function api.render(src, w, h, v, mask, scale, canUseSilhouette)
		scale = scale or 1
		if canUseSilhouette == nil then canUseSilhouette = CaptureMath.hasTransparency(src, w, h) end
		local m = api.margins(v, w, h, scale)
		local auto = canUseSilhouette and v.effectSpace == "Auto" and m.active
		local working = buffer.create(w * h * 4)
		buffer.copy(working, 0, src)
		if auto then working, mask = inset(working, mask, w, h, m) end
		if v.adjustmentsEnabled ~= false and ((v.hueShift or 0) ~= 0 or (v.saturation or 0) ~= 0 or (v.brightness or 0) ~= 0 or (v.contrast or 0) ~= 0) then
			working = CaptureMath.applyHSV(working, w, h, v.hueShift or 0, v.saturation or 0, v.brightness or 0, v.contrast or 0)
		end
		local bleed = auto
		if v.chromaticEnabled and (v.chromaticAmount or 0) ~= 0 then
			working = CaptureMath.applyChromaticAberration(working, w, h, v.chromaticAmount * scale)
			bleed = true
		end
		if canUseSilhouette then
			if v.innerShadowEnabled and (v.innerShadowOpacity or 0) > 0 then
				working = CaptureMath.applyInnerShadow(working, w, h, (v.innerShadowOffsetX or 0) * scale,
					(v.innerShadowOffsetY or 0) * scale, pixels(v.innerShadowBlur, scale), color(v.innerShadowColor), v.innerShadowOpacity)
			end
			if v.outlineEnabled and (v.outlineThickness or 0) > 0 and (v.outlineOpacity or 0) > 0 then
				working = CaptureMath.applyOutline(working, w, h, pixels(v.outlineThickness, scale), color(v.outlineColor),
					v.outlineOpacity, if v.outlineFollows == "Subject" then mask else nil, auto)
				bleed = true
			end
			if v.glowEnabled and (v.glowRadius or 0) > 0 and (v.glowOpacity or 0) > 0 then
				working = CaptureMath.applyOuterGlow(working, w, h, pixels(v.glowRadius, scale), color(v.glowColor), v.glowOpacity)
				bleed = true
			end
			if v.shadowEnabled and (v.shadowOpacity or 0) > 0 then
				working = CaptureMath.applyDropShadow(working, w, h, (v.shadowOffsetX or 0) * scale,
					(v.shadowOffsetY or 0) * scale, pixels(v.shadowBlur, scale), color(v.shadowColor), v.shadowOpacity)
				bleed = true
			end
		end
		return if bleed then CaptureMath.bleedAlpha(working, w, h) else working, m
	end
	return api
end

return EditPipeline
