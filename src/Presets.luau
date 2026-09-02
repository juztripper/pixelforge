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
	bloomHalo: number,      -- 0..1 scales capture Bloom/SunRays fringe alpha
	frameLocked: boolean,   -- pin crop in screen space; independent of Auto Fit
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

function Presets.fromState(name: string, state: any): Preset
	return {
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
			bloomHalo = state.bloomHalo,
			frameLocked = state.frameLocked == true,
			backgroundMode = state.backgroundMode,
			keyA = rgbFromColor3(state.keyA),
			keyB = rgbFromColor3(state.keyB),
			solidBg = rgbFromColor3(state.solidBg),
			cropRect = cropFromState(state),
			hueShift = state.hueShift,
			adjustmentsEnabled = state.adjustmentsEnabled,
			saturation = state.saturation,
			brightness = state.brightness,
			contrast = state.contrast,
			outlineThickness = state.outlineThickness,
			outlineEnabled = state.outlineEnabled,
			outlineColor = rgbFromColor3(state.outlineColor),
			outlineOpacity = state.outlineOpacity,
			chromaticEnabled = state.chromaticEnabled,
			chromaticAmount = state.chromaticAmount,
			glowEnabled = state.glowEnabled,
			glowRadius = state.glowRadius,
			glowColor = rgbFromColor3(state.glowColor),
			glowOpacity = state.glowOpacity,
			shadowEnabled = state.shadowEnabled,
			shadowOffsetX = state.shadowOffsetX,
			shadowOffsetY = state.shadowOffsetY,
			shadowBlur = state.shadowBlur,
			shadowColor = rgbFromColor3(state.shadowColor),
			shadowOpacity = state.shadowOpacity,
			innerShadowEnabled = state.innerShadowEnabled,
			innerShadowOffsetX = state.innerShadowOffsetX,
			innerShadowOffsetY = state.innerShadowOffsetY,
			innerShadowBlur = state.innerShadowBlur,
			innerShadowColor = rgbFromColor3(state.innerShadowColor),
			innerShadowOpacity = state.innerShadowOpacity,
		},
	}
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

	return {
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
			-- Missing bloomHalo keeps the pre-2.4 full fringe (1). New captures
			-- default lower in live state; only an explicit save stores that.
			bloomHalo = math.clamp(num(v.bloomHalo, 1), 0, 1),
			frameLocked = bool(v.frameLocked, false),
			-- Solid capture was removed from the UI; coerce older saved presets
			-- so applying one can never strand the state in a mode with no
			-- controls to leave it.
			backgroundMode = "Transparent",
			keyA = rgb(v.keyA, { 1, 0, 1 }),
			keyB = rgb(v.keyB, { 0, 1, 0 }),
			solidBg = rgb(v.solidBg, { 40 / 255, 44 / 255, 52 / 255 }),
			cropRect = sanitizeCrop(v.cropRect),
			hueShift = num(v.hueShift, 0),
			adjustmentsEnabled = bool(v.adjustmentsEnabled, false),
			saturation = num(v.saturation, 0),
			brightness = num(v.brightness, 0),
			contrast = num(v.contrast, 0),
			outlineThickness = num(v.outlineThickness, 0),
			outlineEnabled = bool(v.outlineEnabled, num(v.outlineThickness, 0) > 0),
			outlineColor = rgb(v.outlineColor, { 0, 0, 0 }),
			outlineOpacity = num(v.outlineOpacity, 1),
			chromaticEnabled = bool(v.chromaticEnabled, false),
			chromaticAmount = num(v.chromaticAmount, 2),
			glowEnabled = bool(v.glowEnabled, false),
			glowRadius = num(v.glowRadius, 8),
			glowColor = rgb(v.glowColor, { 110 / 255, 175 / 255, 1 }),
			glowOpacity = num(v.glowOpacity, 0.75),
			shadowEnabled = bool(v.shadowEnabled, false),
			shadowOffsetX = num(v.shadowOffsetX, 4),
			shadowOffsetY = num(v.shadowOffsetY, 6),
			shadowBlur = num(v.shadowBlur, 8),
			shadowColor = rgb(v.shadowColor, { 0, 0, 0 }),
			shadowOpacity = num(v.shadowOpacity, 0.55),
			innerShadowEnabled = bool(v.innerShadowEnabled, false),
			innerShadowOffsetX = num(v.innerShadowOffsetX, 3),
			innerShadowOffsetY = num(v.innerShadowOffsetY, 3),
			innerShadowBlur = num(v.innerShadowBlur, 6),
			innerShadowColor = rgb(v.innerShadowColor, { 0, 0, 0 }),
			innerShadowOpacity = num(v.innerShadowOpacity, 0.35),
		},
	}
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

-- Resolve a named look for apply / Batch / Workflows.
-- Order: Current setup (live state) → user-saved preset → first-party pack.
-- User names win so a saved copy of a pack is never shadowed.
function Presets.resolve(name: string, userPresets: { any }?, liveState: any?, packs: { any }?): Preset?
	if type(name) ~= "string" or name == "" then return nil end
	if name == "Current setup" and liveState then
		return Presets.fromState("Current setup", liveState)
	end
	if type(userPresets) == "table" then
		for _, preset in userPresets do
			if type(preset) == "table" and preset.name == name then
				return Presets.sanitize(preset) or preset
			end
		end
	end
	if type(packs) == "table" then
		for _, pack in packs do
			if type(pack) == "table" and pack.name == name then
				return Presets.sanitize(pack)
			end
		end
	end
	return nil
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
}

export type ScenePreset = {
	name: string,
	scene: boolean,
	values: ScenePresetValues,
}

function Presets.sceneFromState(name: string, state: any, camCFrame: CFrame, camFov: number): ScenePreset
	return {
		name = name,
		scene = true,
		values = {
			iconWidth = Presets.clampOutputDimension(state.iconWidth, 256),
			iconHeight = Presets.clampOutputDimension(state.iconHeight, 256),
			aspectRatio = state.aspectRatio,
			fov = camFov,
			cam = { camCFrame:GetComponents() },
			cropRect = cropFromState(state),
			hueShift = state.hueShift,
			adjustmentsEnabled = state.adjustmentsEnabled,
			saturation = state.saturation,
			brightness = state.brightness,
			contrast = state.contrast,
			outlineThickness = state.outlineThickness,
			outlineEnabled = state.outlineEnabled,
			outlineColor = rgbFromColor3(state.outlineColor),
			outlineOpacity = state.outlineOpacity,
			chromaticEnabled = state.chromaticEnabled,
			chromaticAmount = state.chromaticAmount,
			glowEnabled = state.glowEnabled,
			glowRadius = state.glowRadius,
			glowColor = rgbFromColor3(state.glowColor),
			glowOpacity = state.glowOpacity,
			shadowEnabled = state.shadowEnabled,
			shadowOffsetX = state.shadowOffsetX,
			shadowOffsetY = state.shadowOffsetY,
			shadowBlur = state.shadowBlur,
			shadowColor = rgbFromColor3(state.shadowColor),
			shadowOpacity = state.shadowOpacity,
			innerShadowEnabled = state.innerShadowEnabled,
			innerShadowOffsetX = state.innerShadowOffsetX,
			innerShadowOffsetY = state.innerShadowOffsetY,
			innerShadowBlur = state.innerShadowBlur,
			innerShadowColor = rgbFromColor3(state.innerShadowColor),
			innerShadowOpacity = state.innerShadowOpacity,
		},
	}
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

	return {
		name = raw.name,
		scene = true,
		values = {
			iconWidth = Presets.clampOutputDimension(v.iconWidth, 256),
			iconHeight = Presets.clampOutputDimension(v.iconHeight, 256),
			aspectRatio = str(v.aspectRatio, "1:1"),
			fov = num(v.fov, 70),
			cam = cam,
			cropRect = sanitizeCrop(v.cropRect),
			hueShift = num(v.hueShift, 0),
			adjustmentsEnabled = bool(v.adjustmentsEnabled, false),
			saturation = num(v.saturation, 0),
			brightness = num(v.brightness, 0),
			contrast = num(v.contrast, 0),
			outlineThickness = num(v.outlineThickness, 0),
			outlineEnabled = bool(v.outlineEnabled, num(v.outlineThickness, 0) > 0),
			outlineColor = rgb(v.outlineColor, { 0, 0, 0 }),
			outlineOpacity = num(v.outlineOpacity, 1),
			chromaticEnabled = bool(v.chromaticEnabled, false),
			chromaticAmount = num(v.chromaticAmount, 2),
			glowEnabled = bool(v.glowEnabled, false),
			glowRadius = num(v.glowRadius, 8),
			glowColor = rgb(v.glowColor, { 110 / 255, 175 / 255, 1 }),
			glowOpacity = num(v.glowOpacity, 0.75),
			shadowEnabled = bool(v.shadowEnabled, false),
			shadowOffsetX = num(v.shadowOffsetX, 4),
			shadowOffsetY = num(v.shadowOffsetY, 6),
			shadowBlur = num(v.shadowBlur, 8),
			shadowColor = rgb(v.shadowColor, { 0, 0, 0 }),
			shadowOpacity = num(v.shadowOpacity, 0.55),
			innerShadowEnabled = bool(v.innerShadowEnabled, false),
			innerShadowOffsetX = num(v.innerShadowOffsetX, 3),
			innerShadowOffsetY = num(v.innerShadowOffsetY, 3),
			innerShadowBlur = num(v.innerShadowBlur, 6),
			innerShadowColor = rgb(v.innerShadowColor, { 0, 0, 0 }),
			innerShadowOpacity = num(v.innerShadowOpacity, 0.35),
		},
	}
end

function Presets.cframeFromComponents(c: { number }): CFrame
	return CFrame.new(c[1], c[2], c[3], c[4], c[5], c[6], c[7], c[8], c[9], c[10], c[11], c[12])
end

return Presets
