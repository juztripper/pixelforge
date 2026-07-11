-- Preset serialization for PixelForge.
--
-- A preset captures everything the user can tweak that affects the icon
-- (camera framing, size, background). Applied to a different Model it
-- reproduces the same icon style. Stored via plugin:SetSetting which
-- serializes through JSON internally, so all values here are primitives
-- or arrays of primitives — Color3 lives as `{R, G, B}` triples.

local Presets = {}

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
	centerMode: string,     -- "Model" / "PrimaryPart" / "Custom"
	backgroundMode: string, -- "Transparent" / "Solid"
	keyA: { number },       -- {R, G, B} floats 0..1
	keyB: { number },
	solidBg: { number },
	-- Post-capture editor. All optional: older presets default these to no-op.
	hueShift: number,           -- degrees, -180..180
	saturation: number,         -- -1..1 (0 = no change)
	brightness: number,         -- -1..1
	contrast: number,           -- -1..1
	outlineThickness: number,   -- pixels, 0..16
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

function Presets.fromState(name: string, state: any): Preset
	return {
		name = name,
		values = {
			iconWidth = state.iconWidth,
			iconHeight = state.iconHeight,
			aspectRatio = state.aspectRatio,
			fov = state.fov,
			orbitYaw = state.orbitYaw,
			orbitPitch = state.orbitPitch,
			orbitRoll = state.orbitRoll,
			orbitDistance = state.orbitDistance,
			panX = state.panX,
			panY = state.panY,
			centerMode = state.centerMode,
			backgroundMode = state.backgroundMode,
			keyA = rgbFromColor3(state.keyA),
			keyB = rgbFromColor3(state.keyB),
			solidBg = rgbFromColor3(state.solidBg),
			hueShift = state.hueShift,
			saturation = state.saturation,
			brightness = state.brightness,
			contrast = state.contrast,
			outlineThickness = state.outlineThickness,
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

	return {
		name = raw.name,
		values = {
			iconWidth = num(v.iconWidth, 256),
			iconHeight = num(v.iconHeight, 256),
			aspectRatio = str(v.aspectRatio, "1:1"),
			fov = num(v.fov, 50),
			orbitYaw = num(v.orbitYaw, 0),
			orbitPitch = num(v.orbitPitch, -15),
			orbitRoll = num(v.orbitRoll, 0),
			orbitDistance = num(v.orbitDistance, 1.0),
			panX = num(v.panX, 0),
			panY = num(v.panY, 0),
			centerMode = str(v.centerMode, "Model"),
			-- Solid capture was removed from the UI; coerce older saved presets
			-- so applying one can never strand the state in a mode with no
			-- controls to leave it.
			backgroundMode = "Transparent",
			keyA = rgb(v.keyA, { 1, 0, 1 }),
			keyB = rgb(v.keyB, { 0, 1, 0 }),
			solidBg = rgb(v.solidBg, { 40 / 255, 44 / 255, 52 / 255 }),
			hueShift = num(v.hueShift, 0),
			saturation = num(v.saturation, 0),
			brightness = num(v.brightness, 0),
			contrast = num(v.contrast, 0),
			outlineThickness = num(v.outlineThickness, 0),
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
		},
	}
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
	hueShift: number,
	saturation: number,
	brightness: number,
	contrast: number,
	outlineThickness: number,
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
			iconWidth = state.iconWidth,
			iconHeight = state.iconHeight,
			aspectRatio = state.aspectRatio,
			fov = camFov,
			cam = { camCFrame:GetComponents() },
			hueShift = state.hueShift,
			saturation = state.saturation,
			brightness = state.brightness,
			contrast = state.contrast,
			outlineThickness = state.outlineThickness,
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
			iconWidth = num(v.iconWidth, 256),
			iconHeight = num(v.iconHeight, 256),
			aspectRatio = str(v.aspectRatio, "1:1"),
			fov = num(v.fov, 70),
			cam = cam,
			hueShift = num(v.hueShift, 0),
			saturation = num(v.saturation, 0),
			brightness = num(v.brightness, 0),
			contrast = num(v.contrast, 0),
			outlineThickness = num(v.outlineThickness, 0),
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
		},
	}
end

function Presets.cframeFromComponents(c: { number }): CFrame
	return CFrame.new(c[1], c[2], c[3], c[4], c[5], c[6], c[7], c[8], c[9], c[10], c[11], c[12])
end

return Presets
