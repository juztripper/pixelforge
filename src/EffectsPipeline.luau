-- The one post-capture effects pipeline. PixelForge Studio (live preview,
-- settle render, Save/Upload) and Batch Export both render through here, so a
-- batch icon can never look different from the same preset applied by hand
-- (the two used to keep hand-maintained twin copies).
--
-- Order:
--   1. Color adjustments (HSV + contrast)
--   2. Reserve space: shrink the content just enough that every active
--      silhouette effect fades out inside the canvas instead of clipping
--   3. Style (Stylize.luau)
--   4. Chromatic aberration
--   5. Inner shadow, Outline, Outer glow, Drop shadow (transparent captures only)
--   6. Alpha bleed whenever alpha or edge RGB changed
--
-- `v` is either live state (Color3 colours) or sanitized preset values
-- ({R, G, B} arrays); both are accepted. Pixel-measured fields are in EXPORT
-- pixels (style sizes are a percent of the export's longer side) and scaled by
-- opts.scale (= renderWidth / exportWidth), so previews are faithful
-- miniatures of the export.

local CaptureMath = require(script.Parent.CaptureMath)
local Stylize = require(script.Parent.Stylize)

local EffectsPipeline = {}

local function color3(c: any, fallback: Color3): Color3
	local kind = typeof(c)
	if kind == "Color3" then return c end
	if kind == "table" and type(c[1]) == "number" then
		return Color3.new(math.clamp(c[1], 0, 1), math.clamp(c[2] or 0, 0, 1), math.clamp(c[3] or 0, 0, 1))
	end
	return fallback
end

local BLACK = Color3.new(0, 0, 0)
local WHITE = Color3.new(1, 1, 1)

local function n(x: any, default: number): number
	return if type(x) == "number" and x == x then x else default
end

-- Scaled pixel radius that never rounds a real effect away entirely.
local function scaledPx(value: number, scale: number): number
	if value <= 0 then return 0 end
	return math.max(1, math.floor(value * scale + 0.5))
end

function EffectsPipeline.hasGrade(v: any): boolean
	return v.adjustmentsEnabled ~= false
		and (n(v.hueShift, 0) ~= 0 or n(v.saturation, 0) ~= 0 or n(v.brightness, 0) ~= 0 or n(v.contrast, 0) ~= 0)
end

-- The values Stylize reads, with colours normalised to Color3.
local function styleValues(v: any): any
	return {
		styleMode = v.styleMode,
		styleColorA = color3(v.styleColorA, BLACK),
		styleColorB = color3(v.styleColorB, WHITE),
		styleAmount = v.styleAmount,
		styleSize = v.styleSize,
		styleBands = v.styleBands,
		styleDetail = v.styleDetail,
		styleKeepColors = v.styleKeepColors,
	}
end

-- Which silhouette effects are live (they need real transparency).
local function activeSilhouetteEffects(v: any)
	return {
		inner = v.innerShadowEnabled == true and n(v.innerShadowOpacity, 0) > 0,
		outline = v.outlineEnabled == true and n(v.outlineThickness, 0) > 0 and n(v.outlineOpacity, 0) > 0,
		glow = v.glowEnabled == true and n(v.glowRadius, 0) > 0 and n(v.glowOpacity, 0) > 0,
		shadow = v.shadowEnabled == true and n(v.shadowOpacity, 0) > 0,
	}
end

-- Export-pixel margin the active effects need outside the silhouette, for an
-- export whose longer side is `longSide` px. Glow and shadow grow from the
-- outlined shape, so outline adds to the larger of them.
function EffectsPipeline.effectMarginPx(v: any, hasTransparency: boolean, longSide: number?): number
	local margin = 0
	if Stylize.isActive(styleValues(v)) then
		margin += Stylize.paddingPx(styleValues(v), longSide)
	end
	if hasTransparency then
		local fx = activeSilhouetteEffects(v)
		local outline = if fx.outline then n(v.outlineThickness, 0) else 0
		local outer = 0
		if fx.glow then outer = math.max(outer, n(v.glowRadius, 0)) end
		if fx.shadow then
			local offset = math.max(math.abs(n(v.shadowOffsetX, 0)), math.abs(n(v.shadowOffsetY, 0)))
			outer = math.max(outer, offset + n(v.shadowBlur, 0))
		end
		margin += outline + outer
	end
	if v.chromaticEnabled == true then
		margin += math.abs(n(v.chromaticAmount, 0))
	end
	-- One pixel of slack so the faintest falloff texel never touches the edge.
	return if margin > 0 then margin + 1 else 0
end

-- True when rendering `v` changes the pixels at all (Capture uses it to decide
-- whether the first preview needs an effects pass).
function EffectsPipeline.hasEffects(v: any, hasTransparency: boolean): boolean
	if EffectsPipeline.hasGrade(v) or Stylize.isActive(styleValues(v)) then return true end
	if v.chromaticEnabled == true and n(v.chromaticAmount, 0) ~= 0 then return true end
	if not hasTransparency then return false end
	local fx = activeSilhouetteEffects(v)
	return fx.inner or fx.outline or fx.glow or fx.shadow
end

-- opts: { scale: number?, hasTransparency: boolean?, keptGlow: boolean? }
-- Returns a NEW buffer; `src` is never mutated.
function EffectsPipeline.render(src: buffer, w: number, h: number, v: any, opts: any?): buffer
	local o = opts or {}
	local scale = n(o.scale, 1)
	local hasTransparency = if o.hasTransparency == nil
		then CaptureMath.hasTransparency(src, w, h)
		else o.hasTransparency == true

	local working: buffer
	if EffectsPipeline.hasGrade(v) then
		working = CaptureMath.applyHSV(src, w, h, n(v.hueShift, 0), n(v.saturation, 0), n(v.brightness, 0), n(v.contrast, 0))
	else
		working = buffer.create(w * h * 4)
		buffer.copy(working, 0, src, 0, w * h * 4)
	end

	local needsBleed = false
	local reserved = false
	if v.reserveEffectSpace ~= false and hasTransparency then
		local longSide = Stylize.exportLongSide(w, h, scale)
		local margin = EffectsPipeline.effectMarginPx(v, hasTransparency, longSide) * scale
		if margin > 0 then
			local fitted, changed = CaptureMath.fitWithMargin(working, w, h, math.ceil(margin))
			if changed then
				working = fitted
				needsBleed = true
			end
			reserved = true
		end
	end

	local style = styleValues(v)
	if Stylize.isActive(style) then
		working = Stylize.apply(working, w, h, style, scale)
		needsBleed = true
		-- Pixel art snaps alpha and Sketch adds an outer contour.
		if Stylize.changesAlpha(style) then
			hasTransparency = hasTransparency or CaptureMath.hasTransparency(working, w, h)
		end
	end

	if v.chromaticEnabled == true and math.abs(n(v.chromaticAmount, 0)) > 0 then
		working = CaptureMath.applyChromaticAberration(working, w, h, n(v.chromaticAmount, 0) * scale)
		needsBleed = true
	end

	if hasTransparency then
		local fx = activeSilhouetteEffects(v)
		-- A capture that kept graded glow carries a soft halo in its alpha;
		-- silhouette effects follow the solid core underneath it.
		local shapeFor = function(buf: buffer): buffer?
			return if o.keptGlow then CaptureMath.coreAlphaSource(buf, w, h) else nil
		end
		if fx.inner then
			working = CaptureMath.applyInnerShadow(
				working, w, h,
				n(v.innerShadowOffsetX, 3) * scale, n(v.innerShadowOffsetY, 3) * scale,
				scaledPx(n(v.innerShadowBlur, 6), scale),
				color3(v.innerShadowColor, BLACK), n(v.innerShadowOpacity, 0.35)
			)
		end
		if fx.outline then
			working = CaptureMath.applyOutline(
				working, w, h,
				scaledPx(n(v.outlineThickness, 0), scale),
				color3(v.outlineColor, BLACK), n(v.outlineOpacity, 1),
				shapeFor(working), reserved
			)
			needsBleed = true
		end
		if fx.glow then
			working = CaptureMath.applyOuterGlow(
				working, w, h,
				scaledPx(n(v.glowRadius, 8), scale),
				color3(v.glowColor, WHITE), n(v.glowOpacity, 0.75),
				shapeFor(working)
			)
			needsBleed = true
		end
		if fx.shadow then
			working = CaptureMath.applyDropShadow(
				working, w, h,
				n(v.shadowOffsetX, 4) * scale, n(v.shadowOffsetY, 6) * scale,
				scaledPx(n(v.shadowBlur, 8), scale),
				color3(v.shadowColor, BLACK), n(v.shadowOpacity, 0.55),
				shapeFor(working)
			)
			needsBleed = true
		end
	end

	-- Alpha-producing effects write into formerly-transparent pixels; re-run the
	-- full bleed so render-time mipmaps never ring the silhouette.
	return if needsBleed then CaptureMath.bleedAlpha(working, w, h) else working
end

return EffectsPipeline
