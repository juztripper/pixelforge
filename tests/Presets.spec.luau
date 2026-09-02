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

-- New capture fields must default safely so existing presets are not surprised.
do
	local values = Presets.sanitizeValues(legacyValues())
	assert(values.frameLocked == false, "legacy presets must not enable frame-lock")
	assert(values.bloomHalo == 1, "missing bloomHalo must keep the pre-2.4 full fringe")
end

do
	local raw = legacyValues()
	raw.frameLocked = true
	raw.bloomHalo = 0.4
	local values = Presets.sanitizeValues(raw)
	assert(values.frameLocked == true, "explicit frame-lock must round-trip")
	assert(math.abs(values.bloomHalo - 0.4) < 1e-6, "explicit bloomHalo must round-trip")
end

do
	local raw = legacyValues()
	raw.bloomHalo = 9
	local values = Presets.sanitizeValues(raw)
	assert(values.bloomHalo == 1, "bloomHalo should clamp to 1")
end

print("Preset migration regressions passed")
