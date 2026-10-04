-- Primitive-only preset migration regressions.
-- Run with: luau tests/Presets.spec.luau

local Presets = require("../src/Presets")
local Stylize = require("../src/Stylize")

local function legacyValues()
	return {
		iconWidth = 512,
		iconHeight = 512,
		fov = 50,
		orbitYaw = 20,
		orbitPitch = -10,
		orbitRoll = 0,
		orbitDistance = 1.4,
		panX = 0.2,
		panY = -0.1,
		centerMode = "Model",
		keyA = { 1, 0, 1 },
		keyB = { 0, 1, 0 },
		solidBg = { 0.1, 0.1, 0.1 },
	}
end

-- Legacy presets had no persistent fit policy. They must preserve the saved
-- camera and never opt the user into Auto Fit.
do
	local values = Presets.sanitizeValues(legacyValues())
	assert(values ~= nil, "legacy values should migrate")
	assert(values.framingMode == "Manual", "legacy model presets must migrate to Manual")
	assert(values.framingModeExplicit == true, "sanitized values should carry the new explicit marker")
	assert(values.fitPadding == 0, "legacy presets should touch the limiting frame edges")
	assert(values.particleMode == "As authored", "legacy particle behavior should be preserved")
	assert(values.studioLightEnabled == false, "capture lighting must remain opt-in")
end

-- The first 2.2 preview could write Auto without knowing whether it was chosen.
-- Unmarked Auto is therefore legacy/implicit and must become Manual.
do
	local raw = legacyValues()
	raw.framingMode = "Auto"
	local values = Presets.sanitizeValues(raw)
	assert(values ~= nil)
	assert(values.framingMode == "Manual", "unmarked Auto must not re-enable itself")
end

-- Presets saved after this migration record the user's explicit choice.
do
	local raw = legacyValues()
	raw.framingMode = "Auto"
	raw.framingModeExplicit = true
	local values = Presets.sanitizeValues(raw)
	assert(values ~= nil)
	assert(values.framingMode == "Auto", "explicit Auto must round-trip")
end

-- An explicit Manual preset remains exact and every new capture option is
-- bounded before it reaches CameraRig or Capture.
do
	local raw = legacyValues()
	raw.framingMode = "Manual"
	raw.fitPadding = 999
	raw.particleMode = "Upright sprites"
	raw.studioLightEnabled = true
	raw.studioLightAzimuth = -999
	raw.studioLightElevation = 999
	raw.studioLightStrength = 999
	raw.studioFillStrength = -2
	raw.studioLightShadows = false

	local values = Presets.sanitizeValues(raw)
	assert(values ~= nil, "manual values should sanitize")
	assert(values.framingMode == "Manual", "Manual must remain opt-in and exact")
	assert(values.fitPadding == 20, "fit padding should clamp")
	assert(values.particleMode == "Upright sprites", "valid particle mode should survive")
	assert(values.studioLightEnabled == true, "light enabled should survive")
	assert(values.studioLightAzimuth == -180, "azimuth should clamp")
	assert(values.studioLightElevation == 80, "elevation should clamp")
	assert(values.studioLightStrength == 8, "key strength should clamp")
	assert(values.studioFillStrength == 0, "fill strength should clamp")
	assert(values.studioLightShadows == false, "shadow choice should survive")
end

-- Unknown enum-like values degrade to safe, understandable defaults.
do
	local raw = legacyValues()
	raw.framingMode = "Mystery"
	raw.particleMode = "Aim velocity upward"
	local values = Presets.sanitizeValues(raw)
	assert(values ~= nil)
	assert(values.framingMode == "Manual")
	assert(values.particleMode == "As authored")
end

-- Solid capture left the UI in v1.8. Migrated presets must still run the
-- transparent fog/matte path; they cannot strand capture in an opaque mode.
do
	local raw = legacyValues()
	raw.backgroundMode = "Solid"
	raw.orbitYaw = 90
	raw.orbitPitch = 0
	local values = Presets.sanitizeValues(raw)
	assert(values ~= nil)
	assert(values.backgroundMode == "Transparent", "v1.8 Solid must coerce to Transparent")
	assert(values.orbitYaw == 90)
	assert(values.orbitPitch == 0)
end

-- 2.5.0 fields: pre-2.5 presets gain safe defaults (no style, effects kept
-- inside the canvas, clean matte without kept glow); hostile values degrade.
do
	local values = Presets.sanitizeValues(legacyValues())
	assert(values ~= nil)
	assert(values.styleMode == "Original", "legacy presets have no style")
	assert(values.reserveEffectSpace == true, "effects stay inside the image by default")
	assert(values.keepGlow == false, "glow retention is opt-in")
	assert(values.styleAmount == 0.75 and values.styleSize == 2.5 and values.styleBands == 3, "style defaults")
	assert(values.styleLastMode == "Original", "no style was set up")
	assert(values.styleColorA[1] == 0 and values.styleColorB[1] == 1, "style colours are {R,G,B}")

	local raw = legacyValues()
	raw.styleMode = "Watercolor"
	raw.styleAmount = 9
	raw.styleSize = 0 / 0
	raw.styleColorA = "red"
	raw.keepGlow = "yes"
	local hostile = Presets.sanitizeValues(raw)
	assert(hostile ~= nil)
	assert(hostile.styleMode == "Original", "unknown style falls back")
	assert(hostile.styleAmount == 1, "amount clamps to 0..1")
	assert(hostile.styleSize == 2.5, "NaN size falls back to the default")
	assert(hostile.styleColorA[1] == 0, "bad colour falls back")
	assert(hostile.keepGlow == false, "non-boolean keepGlow falls back")

	local styled = legacyValues()
	styled.styleMode = "Pixel art"
	styled.styleSize = 12
	styled.keepGlow = true
	local kept = Presets.sanitizeValues(styled)
	assert(kept ~= nil and kept.styleMode == "Pixel art" and kept.keepGlow == true)
	assert(kept.styleSize == 12 / 512 * 100, "12px on a 512px preset becomes a percent")
end

-- 2.5.0 presets stored styleSize in export pixels (and Cel shade's bands in it).
-- They migrate to the relative size that reproduces the saved look at the
-- preset's own output size, using the pixel clamps 2.5.0 rendered with.
do
	local function legacyStyle(mode: string, size: any, w: number?, h: number?)
		local raw = legacyValues()
		raw.iconWidth, raw.iconHeight = w or 512, h or 512
		raw.styleMode = mode
		raw.styleSize = size
		raw.styleAmount = 0.75
		raw.styleDetail = 0.6
		raw.styleKeepColors = true
		raw.styleColorA = { 0, 0, 0 }
		raw.styleColorB = { 1, 1, 1 }
		return Presets.sanitizeValues(raw)
	end

	-- The migrated preset renders the exact 2.5.0 grid at its own size.
	local pixel = legacyStyle("Pixel art", 12)
	local w = 512
	local opaque = buffer.create(w * 4)
	for x = 0, w - 1 do
		buffer.writeu32(opaque, x * 4, 0xFF000000 + ((x * 2654435761) % 0xFFFFFF))
	end
	local values = table.clone(pixel)
	values.styleColorA = { R = 0, G = 0, B = 0 }
	values.styleColorB = { R = 1, G = 1, B = 1 }
	local out = Stylize.apply(opaque, w, 1, values)
	local run = 1
	while buffer.readu32(out, (256 + run) * 4) == buffer.readu32(out, 256 * 4) do
		run += 1
	end
	assert(run == 12, "12px pixel art blocks survive migration")

	-- Sketch on a wide 256x128 icon: the long side is the reference.
	local sketch = legacyStyle("Sketch", 3, 256, 128)
	assert(sketch.styleSize == 3 / 256 * 100 and sketch.styleBands == 3)
	assert(math.abs(Stylize.paddingPx(sketch, 256) - 3) < 1e-9, "3px sketch line at its own size")
	-- 2.5.0 clamped the line to 8px and Halftone dots to at least 3px.
	assert(legacyStyle("Sketch", 20).styleSize == 8 / 512 * 100)
	assert(legacyStyle("Halftone", 2).styleSize == 3 / 512 * 100, "the 2px default rendered 3px dots")
	assert(legacyStyle("Pixel art", 0 / 0).styleSize == 2 / 512 * 100, "NaN rendered as the 2px default")

	-- Cel shade kept its band count in styleSize.
	local cel = legacyStyle("Cel shade", 5)
	assert(cel.styleBands == 5 and cel.styleSize == 2.5, "cel bands move to styleBands")
	assert(legacyStyle("Cel shade", 30).styleBands == 8, "bands clamp like 2.5.0")

	-- Styles that never read a size get plain defaults.
	for _, mode in { "Original", "Silhouette", "Duotone" } do
		local v = legacyStyle(mode, 7)
		assert(v.styleSize == 2.5 and v.styleBands == 3, mode .. " drops the meaningless pixel size")
	end

	-- Tiny and huge outputs stay inside the field range and keep their pixels.
	local tiny = legacyStyle("Halftone", 32, 16, 16)
	assert(tiny.styleSize == 100, "32px dots on a 16px icon clamp to the whole icon")
	local huge = legacyStyle("Sketch", 1, 4096, 4096)
	assert(math.abs(Stylize.paddingPx(huge, 4096) - 1) < 1e-9, "1px line at 4096px survives")

	-- Scene presets migrate the same way.
	local scene = Presets.sanitizeScene({
		name = "View",
		values = {
			iconWidth = 1024, iconHeight = 576, fov = 70,
			cam = { 0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0, 1 },
			styleMode = "Halftone", styleSize = 16,
		},
	})
	assert(scene ~= nil and scene.values.styleSize == 16 / 1024 * 100, "scene preset migrates")

	-- New presets (styleBands present) already store a percent: no conversion.
	local raw = legacyValues()
	raw.styleMode = "Pixel art"
	raw.styleSize = 4
	raw.styleBands = 3
	local current = Presets.sanitizeValues(raw)
	assert(current ~= nil and current.styleSize == 4, "percent sizes are kept")
	raw.styleSize = 400
	assert(Presets.sanitizeValues(raw).styleSize == 100, "percent sizes clamp")
	raw.styleLastMode = "Bogus"
	assert(Presets.sanitizeValues(raw).styleLastMode == "Original", "unknown last style falls back")
end

-- The preset field spec and Stylize agree: same modes, same base values, and
-- every mode's starting values survive sanitize untouched.
do
	for i, mode in Stylize.MODES do
		assert(Presets.STYLE_MODES[i] == mode, "style mode lists match")
	end
	assert(#Presets.STYLE_MODES == #Stylize.MODES)
	local fields = {}
	for _, f in Presets.EFFECT_FIELDS do
		fields[f.key] = f
	end
	for key, value in Stylize.DEFAULTS do
		local f = fields[key]
		assert(f ~= nil, "Stylize default without a preset field: " .. key)
		if f.kind == "rgb" then
			assert(f.default[1] == value.R and f.default[2] == value.G and f.default[3] == value.B, key)
		else
			assert(f.default == value, "base default differs: " .. key)
		end
	end
	for key, f in fields do
		if string.sub(key, 1, 5) == "style" then
			assert(Stylize.DEFAULTS[key] ~= nil, "preset style field unknown to Stylize: " .. key)
		end
	end
	assert(fields.styleSize.min == Stylize.SIZE_MIN and fields.styleSize.max == Stylize.SIZE_MAX, "size bounds match")
	for mode, modeFields in Stylize.MODE_FIELDS do
		local raw = legacyValues()
		raw.styleMode = mode
		raw.styleBands = 3
		for key, spec in modeFields do
			assert(fields[key] ~= nil, mode .. " reads an unknown field " .. key)
			local d = spec.default
			raw[key] = if type(d) == "table" then { d.R, d.G, d.B } else d
		end
		local clean = Presets.sanitizeValues(raw)
		assert(clean ~= nil)
		for key, spec in modeFields do
			local d = spec.default
			if type(d) == "table" then
				assert(clean[key][1] == d.R and clean[key][2] == d.G and clean[key][3] == d.B, mode .. " " .. key)
			else
				assert(clean[key] == d, mode .. " starting value outside the field range: " .. key)
			end
		end
	end
end

-- The one effect field spec drives every serializer: each field survives a
-- sanitize round trip, and outlineEnabled still derives from thickness.
do
	local raw = legacyValues()
	raw.outlineThickness = 6
	local values = Presets.sanitizeValues(raw)
	assert(values ~= nil)
	for _, field in Presets.EFFECT_FIELDS do
		assert(values[field.key] ~= nil, "missing effect field " .. field.key)
	end
	assert(values.outlineEnabled == true, "legacy thickness implies an enabled outline")
	local again = Presets.sanitizeValues(values)
	assert(again ~= nil)
	for _, field in Presets.EFFECT_FIELDS do
		if field.kind == "rgb" then
			assert(again[field.key][1] == values[field.key][1], "colour round trip " .. field.key)
		else
			assert(again[field.key] == values[field.key], "round trip " .. field.key)
		end
	end
end

print("Preset migration regressions passed")
