-- Preset serialization for PixelForge.
--
-- A preset captures everything the user can tweak that affects the icon
-- (camera framing, size, background). Applied to a different Model it
-- reproduces the same icon style. Stored via plugin:SetSetting which
-- serializes through JSON internally, so all values here are primitives
-- or arrays of primitives — Color3 lives as `{R, G, B}` triples.

local Presets = {}

-- One output-size contract for every entry point (HUD typing, saved presets,
-- workflow snapshots, and preset apply). Keep this centralized so imported or
-- legacy data cannot bypass the UI's bounds.
Presets.MIN_OUTPUT_SIZE = 16
Presets.MAX_OUTPUT_SIZE = 4096

function Presets.clampOutputDimension(value: any, default: number?): number
	local n = tonumber(value)
	if not n or n ~= n then
		n = tonumber(default) or 256
	end
	return math.clamp(
		math.floor(n + 0.5),
		Presets.MIN_OUTPUT_SIZE,
		Presets.MAX_OUTPUT_SIZE
	)
end

export type PresetValues = {
	iconWidth: number,
	iconHeight: number,
	aspectRatio: string,
	fov: number,
	orbitYaw: number,
	orbitPitch: number,
	orbitRoll: number,
	orbitDistance: number,
	panX: number,
	panY: number,
	framingMode: string,    -- "Auto" / "Manual"
	framingModeExplicit: boolean, -- distinguishes new opt-in Auto from legacy implicit defaults
	fitPadding: number,     -- percent inset per edge, 0..20
	centerMode: string,     -- "Model" / "PrimaryPart" / "Custom"
	particleMode: string,   -- "As authored" / "Hidden" / "Upright sprites"
	studioLightEnabled: boolean,
	studioLightAzimuth: number,
	studioLightElevation: number,
	studioLightStrength: number,
	studioFillStrength: number,
	studioLightShadows: boolean,
	backgroundMode: string, -- "Transparent" / "Solid"
	keyA: { number },       -- {R, G, B} floats 0..1
	keyB: { number },
	solidBg: { number },
	cropRect: { number }?, -- normalized {cx, cy, w, h}; exact HUD capture area
	-- Post-capture editor. All optional: older presets default these to no-op.
	hueShift: number,           -- degrees, -180..180
	adjustmentsEnabled: boolean,
	saturation: number,         -- -1..1 (0 = no change)
	brightness: number,         -- -1..1
	contrast: number,           -- -1..1
	outlineThickness: number,   -- pixels, 0..16
	outlineEnabled: boolean,
	outlineColor: { number },   -- {R, G, B}
	outlineOpacity: number,     -- 0..1
	chromaticEnabled: boolean,
	chromaticAmount: number,
	glowEnabled: boolean,
	glowRadius: number,
	glowColor: { number },
	glowOpacity: number,
	shadowEnabled: boolean,
	shadowOffsetX: number,
	shadowOffsetY: number,
	shadowBlur: number,
	shadowColor: { number },
	shadowOpacity: number,
	innerShadowEnabled: boolean,
	innerShadowOffsetX: number,
	innerShadowOffsetY: number,
	innerShadowBlur: number,
	innerShadowColor: { number },
	innerShadowOpacity: number,
	keepGlow: boolean,          -- capture: keep graded Bloom/Neon glow as alpha (opt-in)
	reserveEffectSpace: boolean,
	styleMode: string,          -- one of Presets.STYLE_MODES
	styleColorA: { number },
	styleColorB: { number },
	styleAmount: number,
	styleSize: number,          -- percent of the output's longer side
	styleBands: number,         -- Cel shade light bands
	styleDetail: number,
	styleKeepColors: boolean,
	styleLastMode: string,      -- style the fields were last set up for
}

export type Preset = {
	name: string,
	values: PresetValues,
}

local function rgbFromColor3(c: Color3): { number }
	return { c.R, c.G, c.B }
end

local function isRGB(t: any): boolean
	return type(t) == "table" and type(t[1]) == "number" and type(t[2]) == "number" and type(t[3]) == "number"
end

local function cropFromState(state: any): { number }?
	local r = state.cropRect
	if type(r) ~= "table" then return nil end
	if type(r.cx) ~= "number" or type(r.cy) ~= "number" or type(r.w) ~= "number" or type(r.h) ~= "number" then
		return nil
	end
	return { r.cx, r.cy, r.w, r.h }
end

local function sanitizeCrop(raw: any): { number }?
	if type(raw) ~= "table" then return nil end
	for i = 1, 4 do if type(raw[i]) ~= "number" then return nil end end
	if raw[3] <= 0 or raw[4] <= 0 then return nil end
	return {
		math.clamp(raw[1], 0, 1), math.clamp(raw[2], 0, 1),
		math.clamp(raw[3], 0.005, 1), math.clamp(raw[4], 0.005, 1),
	}
end

-- =====================================================================
-- Post-capture effect fields, shared by model presets, scene presets, Session
-- shots and Batch. ONE table drives copy-from-state and sanitising so the four
-- serializers can never drift (they used to repeat this list by hand).
--   kind "num"  : number, optional clamp, default
--   kind "bool" : boolean default ("outlineEnabled" derives from thickness)
--   kind "rgb"  : Color3 in state, {R, G, B} on disk
--   kind "enum" : string from `options`
-- =====================================================================
local STYLE_MODES = { "Original", "Silhouette", "Sketch", "Cel shade", "Pixel art", "Halftone", "Duotone" }
Presets.STYLE_MODES = STYLE_MODES

Presets.EFFECT_FIELDS = {
	{ key = "adjustmentsEnabled", kind = "bool", default = false },
	{ key = "hueShift", kind = "num", default = 0 },
	{ key = "saturation", kind = "num", default = 0 },
	{ key = "brightness", kind = "num", default = 0 },
	{ key = "contrast", kind = "num", default = 0 },
	{ key = "outlineThickness", kind = "num", default = 4 }, -- visible the moment Outline is switched on
	{ key = "outlineEnabled", kind = "bool", default = false, fromThickness = true },
	{ key = "outlineColor", kind = "rgb", default = { 0, 0, 0 } },
	{ key = "outlineOpacity", kind = "num", default = 1 },
	{ key = "chromaticEnabled", kind = "bool", default = false },
	{ key = "chromaticAmount", kind = "num", default = 2 },
	{ key = "glowEnabled", kind = "bool", default = false },
	{ key = "glowRadius", kind = "num", default = 8 },
	{ key = "glowColor", kind = "rgb", default = { 110 / 255, 175 / 255, 1 } },
	{ key = "glowOpacity", kind = "num", default = 0.75 },
	{ key = "shadowEnabled", kind = "bool", default = false },
	{ key = "shadowOffsetX", kind = "num", default = 4 },
	{ key = "shadowOffsetY", kind = "num", default = 6 },
	{ key = "shadowBlur", kind = "num", default = 8 },
	{ key = "shadowColor", kind = "rgb", default = { 0, 0, 0 } },
	{ key = "shadowOpacity", kind = "num", default = 0.55 },
	{ key = "innerShadowEnabled", kind = "bool", default = false },
	{ key = "innerShadowOffsetX", kind = "num", default = 3 },
	{ key = "innerShadowOffsetY", kind = "num", default = 3 },
	{ key = "innerShadowBlur", kind = "num", default = 6 },
	{ key = "innerShadowColor", kind = "rgb", default = { 0, 0, 0 } },
	{ key = "innerShadowOpacity", kind = "num", default = 0.35 },
	-- 2.5.0: effects never clip at the canvas edge (content shrinks only as
	-- much as the active effects need). On by default; a no-op with no effects.
	{ key = "reserveEffectSpace", kind = "bool", default = true },
	-- 2.5.0 Stylize (see Stylize.luau for how each mode reads these). These
	-- defaults only stand while the style is Original: picking a style applies
	-- its own starting values (Stylize.MODE_FIELDS via Stylize.modeChanges).
	{ key = "styleMode", kind = "enum", default = "Original", options = STYLE_MODES },
	{ key = "styleColorA", kind = "rgb", default = { 0, 0, 0 } },
	{ key = "styleColorB", kind = "rgb", default = { 1, 1, 1 } },
	{ key = "styleAmount", kind = "num", default = 0.75, min = 0, max = 1 },
	-- Percent of the output's longer side, so a style holds at any export size
	-- (2.5.0 stored pixels; see migrateStyleSize). Bounds = Stylize.SIZE_MIN/MAX.
	{ key = "styleSize", kind = "num", default = 2.5, min = 0.01, max = 100 },
	{ key = "styleBands", kind = "num", default = 3, min = 2, max = 8 },
	{ key = "styleDetail", kind = "num", default = 0.6, min = 0, max = 1 },
	{ key = "styleKeepColors", kind = "bool", default = true },
	-- The style the fields above belong to (also kept while Original is
	-- picked), so a style switch can tell starting values from tuned ones.
	{ key = "styleLastMode", kind = "enum", default = "Original", options = STYLE_MODES },
}

local function effectField(key: string): any
	for _, f in Presets.EFFECT_FIELDS do
		if f.key == key then return f end
	end
	return nil
end

-- 2.5.0 stored styleSize in export pixels, and it doubled as Cel shade's band
-- count; styleBands arrived with relative sizes, so its absence marks an old
-- preset. Convert with the preset's own output size so the saved look is
-- reproduced exactly at that size, using the pixel clamps 2.5.0 rendered with.
local LEGACY_STYLE_PX = { Sketch = { 1, 8 }, ["Pixel art"] = { 2, 32 }, Halftone = { 3, 32 } }

local function migrateStyleSize(out: any, v: any)
	if v.styleBands ~= nil then return end
	local raw = v.styleSize
	local size = math.floor(math.clamp(if type(raw) == "number" and raw == raw then raw else 2, 1, 32) + 0.5)
	local field = effectField("styleSize")
	out.styleSize = field.default
	if out.styleMode == "Cel shade" then
		out.styleBands = math.clamp(size, 2, 8)
		return
	end
	local px = LEGACY_STYLE_PX[out.styleMode]
	if px then
		local long = math.max(out.iconWidth, out.iconHeight)
		out.styleSize = math.clamp(math.clamp(size, px[1], px[2]) / long * 100, field.min, field.max)
	end
end

-- State (Color3) -> disk primitives for every effect field.
local function writeEffectsFromState(out: any, state: any)
	for _, f in Presets.EFFECT_FIELDS do
		local value = state[f.key]
		if f.kind == "rgb" then
			out[f.key] = if typeof(value) == "Color3" then rgbFromColor3(value) else f.default
		else
			out[f.key] = value
		end
	end
end

-- Untrusted disk table -> clean primitives (defaults for anything missing).
-- `out` must already carry the sanitized iconWidth/iconHeight.
local function writeSanitizedEffects(out: any, v: any)
	for _, f in Presets.EFFECT_FIELDS do
		local x = v[f.key]
		if f.kind == "num" then
			local n = if type(x) == "number" and x == x then x else f.default
			if f.min then n = math.clamp(n, f.min, f.max) end
			out[f.key] = n
		elseif f.kind == "bool" then
			local default = f.default
			if f.fromThickness then
				default = type(v.outlineThickness) == "number" and v.outlineThickness > 0
			end
			out[f.key] = if type(x) == "boolean" then x else default
		elseif f.kind == "rgb" then
			out[f.key] = if isRGB(x) then { x[1], x[2], x[3] } else { f.default[1], f.default[2], f.default[3] }
		elseif f.kind == "enum" then
			out[f.key] = if type(x) == "string" and table.find(f.options, x) then x else f.default
		end
	end
	migrateStyleSize(out, v)
end

-- Disk/preset value -> state value (Color3 for colours) for one field spec.
function Presets.effectStateValue(field: any, value: any): any
	if field.kind == "rgb" then
		return if isRGB(value) then Color3.new(value[1], value[2], value[3])
			else Color3.new(field.default[1], field.default[2], field.default[3])
	end
	return value
end

-- Sanitized preset values -> live state, for every effect field.
function Presets.applyEffectsToState(state: any, v: any)
	for _, f in Presets.EFFECT_FIELDS do
		state[f.key] = Presets.effectStateValue(f, v[f.key])
	end
end

-- Default effect state (fresh plugin load and Start over).
function Presets.resetEffects(state: any)
	for _, f in Presets.EFFECT_FIELDS do
		state[f.key] = Presets.effectStateValue(f, f.default)
	end
end

function Presets.fromState(name: string, state: any): Preset
	local preset = {
		name = name,
		values = {
			iconWidth = Presets.clampOutputDimension(state.iconWidth, 256),
			iconHeight = Presets.clampOutputDimension(state.iconHeight, 256),
			aspectRatio = state.aspectRatio,
			fov = state.fov,
			orbitYaw = state.orbitYaw,
			orbitPitch = state.orbitPitch,
			orbitRoll = state.orbitRoll,
			orbitDistance = state.orbitDistance,
			panX = state.panX,
			panY = state.panY,
			framingMode = state.framingMode,
			framingModeExplicit = true,
			fitPadding = state.fitPadding,
			centerMode = state.centerMode,
			particleMode = state.particleMode,
			studioLightEnabled = state.studioLightEnabled,
			studioLightAzimuth = state.studioLightAzimuth,
			studioLightElevation = state.studioLightElevation,
			studioLightStrength = state.studioLightStrength,
			studioFillStrength = state.studioFillStrength,
			studioLightShadows = state.studioLightShadows,
			backgroundMode = state.backgroundMode,
			keyA = rgbFromColor3(state.keyA),
			keyB = rgbFromColor3(state.keyB),
			solidBg = rgbFromColor3(state.solidBg),
			cropRect = cropFromState(state),
			keepGlow = state.keepGlow == true,
		},
	}
	writeEffectsFromState(preset.values, state)
	return preset
end

-- Validate a raw entry (e.g. read from settings, possibly written by an older
-- plugin version). Returns nil if the entry is unusable.
function Presets.sanitize(raw: any): Preset?
	if type(raw) ~= "table" then return nil end
	if type(raw.name) ~= "string" or raw.name == "" then return nil end
	if type(raw.values) ~= "table" then return nil end
	local v = raw.values

	local function num(x: any, default: number): number
		return if type(x) == "number" then x else default
	end
	local function str(x: any, default: string): string
		return if type(x) == "string" then x else default
	end
	local function bool(x: any, default: boolean): boolean
		return if type(x) == "boolean" then x else default
	end
	local function rgb(x: any, default: { number }): { number }
		if isRGB(x) then return { x[1], x[2], x[3] } end
		return default
	end
	local function framingMode(x: any, explicit: any): string
		-- Auto Fit is opt-in. Builds from the first 2.2 preview wrote Auto into
		-- sanitized/new presets without recording whether the user chose it, so
		-- only the new marker may carry Auto forward. Manual is always safe.
		return if x == "Auto" and explicit == true then "Auto" else "Manual"
	end
	local function particleMode(x: any): string
		if x == "Hidden" or x == "Upright sprites" then return x end
		return "As authored"
	end

	local clean = {
		name = raw.name,
		values = {
			iconWidth = Presets.clampOutputDimension(v.iconWidth, 256),
			iconHeight = Presets.clampOutputDimension(v.iconHeight, 256),
			aspectRatio = str(v.aspectRatio, "1:1"),
			fov = num(v.fov, 50),
			orbitYaw = num(v.orbitYaw, 0),
			orbitPitch = num(v.orbitPitch, -15),
			orbitRoll = num(v.orbitRoll, 0),
			orbitDistance = num(v.orbitDistance, 1.0),
			panX = num(v.panX, 0),
			panY = num(v.panY, 0),
			-- Legacy/unmarked presets preserve the camera composition and never
			-- turn on a persistent behavior the user did not explicitly choose.
			framingMode = framingMode(v.framingMode, v.framingModeExplicit),
			framingModeExplicit = true,
			fitPadding = math.clamp(num(v.fitPadding, 0), 0, 20),
			centerMode = str(v.centerMode, "Model"),
			particleMode = particleMode(v.particleMode),
			studioLightEnabled = bool(v.studioLightEnabled, false),
			studioLightAzimuth = math.clamp(num(v.studioLightAzimuth, -35), -180, 180),
			studioLightElevation = math.clamp(num(v.studioLightElevation, 35), -80, 80),
			studioLightStrength = math.clamp(num(v.studioLightStrength, 2), 0, 8),
			studioFillStrength = math.clamp(num(v.studioFillStrength, 0.35), 0, 4),
			studioLightShadows = bool(v.studioLightShadows, true),
			-- Solid capture was removed from the UI; coerce older saved presets
			-- so applying one can never strand the state in a mode with no
			-- controls to leave it.
			backgroundMode = "Transparent",
			keyA = rgb(v.keyA, { 1, 0, 1 }),
			keyB = rgb(v.keyB, { 0, 1, 0 }),
			solidBg = rgb(v.solidBg, { 40 / 255, 44 / 255, 52 / 255 }),
			cropRect = sanitizeCrop(v.cropRect),
			-- 2.5.0: graded glow/bloom retention is opt-in (it caused halos/grain).
			keepGlow = bool(v.keepGlow, false),
		},
	}
	writeSanitizedEffects(clean.values, v)
	return clean
end

-- Workflow fallback snapshots and other primitive-only callers may carry only
-- a values table, bypassing the normal saved-preset load path. Route them
-- through the same migration/default contract so every consumer agrees that a
-- missing/unmarked framingMode means Manual; persistent Auto is explicit only.
function Presets.sanitizeValues(raw: any): PresetValues?
	local clean = Presets.sanitize({
		name = "__values__",
		values = raw,
	})
	return if clean then clean.values else nil
end

function Presets.color3FromRGB(rgb: { number }): Color3
	return Color3.new(rgb[1], rgb[2], rgb[3])
end

-- =====================================================================
-- Scene (whole-view) presets.
--
-- A whole-view shot has no model to orbit, so instead of orbit angles it stores
-- the ABSOLUTE Studio camera placement (CFrame + FOV) the user aimed, plus size
-- + the Adjust grade. Kept in their own list under their own settings key so
-- they never mix with model presets. The CFrame is stored as its 12 components
-- (JSON-safe numbers); no orbit/background fields (whole-view captures as-is).
-- =====================================================================

export type ScenePresetValues = {
	iconWidth: number,
	iconHeight: number,
	aspectRatio: string,
	fov: number,
	cam: { number }, -- CFrame:GetComponents(), 12 numbers
	cropRect: { number }?,
	hueShift: number,
	adjustmentsEnabled: boolean,
	saturation: number,
	brightness: number,
	contrast: number,
	outlineThickness: number,
	outlineEnabled: boolean,
	outlineColor: { number },
	outlineOpacity: number,
	chromaticEnabled: boolean,
	chromaticAmount: number,
	glowEnabled: boolean,
	glowRadius: number,
	glowColor: { number },
	glowOpacity: number,
	shadowEnabled: boolean,
	shadowOffsetX: number,
	shadowOffsetY: number,
	shadowBlur: number,
	shadowColor: { number },
	shadowOpacity: number,
	innerShadowEnabled: boolean,
	innerShadowOffsetX: number,
	innerShadowOffsetY: number,
	innerShadowBlur: number,
	innerShadowColor: { number },
	innerShadowOpacity: number,
	reserveEffectSpace: boolean,
	styleMode: string,
	styleColorA: { number },
	styleColorB: { number },
	styleAmount: number,
	styleSize: number,
	styleBands: number,
	styleDetail: number,
	styleKeepColors: boolean,
	styleLastMode: string,
}

export type ScenePreset = {
	name: string,
	scene: boolean,
	values: ScenePresetValues,
}

function Presets.sceneFromState(name: string, state: any, camCFrame: CFrame, camFov: number): ScenePreset
	local preset = {
		name = name,
		scene = true,
		values = {
			iconWidth = Presets.clampOutputDimension(state.iconWidth, 256),
			iconHeight = Presets.clampOutputDimension(state.iconHeight, 256),
			aspectRatio = state.aspectRatio,
			fov = camFov,
			cam = { camCFrame:GetComponents() },
			cropRect = cropFromState(state),
		},
	}
	writeEffectsFromState(preset.values, state)
	return preset
end

function Presets.sanitizeScene(raw: any): ScenePreset?
	if type(raw) ~= "table" then return nil end
	if type(raw.name) ~= "string" or raw.name == "" then return nil end
	if type(raw.values) ~= "table" then return nil end
	local v = raw.values
	-- A valid camera placement is required; reject anything without 12 numbers.
	if type(v.cam) ~= "table" then return nil end
	local cam = {}
	for i = 1, 12 do
		if type(v.cam[i]) ~= "number" then return nil end
		cam[i] = v.cam[i]
	end

	local clean = {
		name = raw.name,
		scene = true,
		values = {
			iconWidth = Presets.clampOutputDimension(v.iconWidth, 256),
			iconHeight = Presets.clampOutputDimension(v.iconHeight, 256),
			aspectRatio = if type(v.aspectRatio) == "string" then v.aspectRatio else "1:1",
			fov = if type(v.fov) == "number" then v.fov else 70,
			cam = cam,
			cropRect = sanitizeCrop(v.cropRect),
		},
	}
	writeSanitizedEffects(clean.values, v)
	return clean
end

function Presets.cframeFromComponents(c: { number }): CFrame
	return CFrame.new(c[1], c[2], c[3], c[4], c[5], c[6], c[7], c[8], c[9], c[10], c[11], c[12])
end

return Presets
