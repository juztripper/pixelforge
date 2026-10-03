-- Primitive-only preset migration regressions.
-- Run with: luau tests/Presets.spec.luau

local Presets = require("../src/Presets")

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
	assert(values.styleAmount == 0.75 and values.styleSize == 2, "style defaults")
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
	assert(hostile.styleSize == 2, "NaN size falls back to the default")
	assert(hostile.styleColorA[1] == 0, "bad colour falls back")
	assert(hostile.keepGlow == false, "non-boolean keepGlow falls back")

	local styled = legacyValues()
	styled.styleMode = "Pixel art"
	styled.styleSize = 12
	styled.keepGlow = true
	local kept = Presets.sanitizeValues(styled)
	assert(kept ~= nil and kept.styleMode == "Pixel art" and kept.styleSize == 12 and kept.keepGlow == true)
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
