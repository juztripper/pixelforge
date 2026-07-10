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
	-- (Older presets may also carry keyA/keyB from the retired chroma-key
	-- capture; sanitize simply drops them.)
	solidBg: { number },    -- {R, G, B} floats 0..1
	-- Post-capture editor. All optional: older presets default these to no-op.
	hueShift: number,           -- degrees, -180..180
	saturation: number,         -- -1..1 (0 = no change)
	brightness: number,         -- -1..1
	contrast: number,           -- -1..1
	outlineThickness: number,   -- pixels, 0..16
	outlineColor: { number },   -- {R, G, B}
	outlineOpacity: number,     -- 0..1
	-- Layered under-effects (2.0). Optional: older presets default to off.
	glowSize: number,           -- pixels, 0..32 (0 = off)
	glowOpacity: number,        -- 0..1
	glowColor: { number },      -- {R, G, B}
	shadowOffset: number,       -- pixels, 0..32 (0 = off)
	shadowOpacity: number,      -- 0..1
	bgFill: string,             -- "None" / "Color" / "Gradient"
	bgColor1: { number },       -- {R, G, B}
	bgColor2: { number },       -- {R, G, B} (gradient bottom)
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
			solidBg = rgbFromColor3(state.solidBg),
			hueShift = state.hueShift,
			saturation = state.saturation,
			brightness = state.brightness,
			contrast = state.contrast,
			outlineThickness = state.outlineThickness,
			outlineColor = rgbFromColor3(state.outlineColor),
			outlineOpacity = state.outlineOpacity,
			glowSize = state.glowSize,
			glowOpacity = state.glowOpacity,
			glowColor = rgbFromColor3(state.glowColor),
			shadowOffset = state.shadowOffset,
			shadowOpacity = state.shadowOpacity,
			bgFill = state.bgFill,
			bgColor1 = rgbFromColor3(state.bgColor1),
			bgColor2 = rgbFromColor3(state.bgColor2),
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
			backgroundMode = str(v.backgroundMode, "Transparent"),
			solidBg = rgb(v.solidBg, { 40 / 255, 44 / 255, 52 / 255 }),
			hueShift = num(v.hueShift, 0),
			saturation = num(v.saturation, 0),
			brightness = num(v.brightness, 0),
			contrast = num(v.contrast, 0),
			outlineThickness = num(v.outlineThickness, 0),
			outlineColor = rgb(v.outlineColor, { 0, 0, 0 }),
			outlineOpacity = num(v.outlineOpacity, 1),
			glowSize = num(v.glowSize, 0),
			glowOpacity = num(v.glowOpacity, 0.6),
			glowColor = rgb(v.glowColor, { 1, 220 / 255, 120 / 255 }),
			shadowOffset = num(v.shadowOffset, 0),
			shadowOpacity = num(v.shadowOpacity, 0.5),
			bgFill = str(v.bgFill, "None"),
			bgColor1 = rgb(v.bgColor1, { 60 / 255, 60 / 255, 70 / 255 }),
			bgColor2 = rgb(v.bgColor2, { 20 / 255, 20 / 255, 28 / 255 }),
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
			glowSize = state.glowSize,
			glowOpacity = state.glowOpacity,
			glowColor = rgbFromColor3(state.glowColor),
			shadowOffset = state.shadowOffset,
			shadowOpacity = state.shadowOpacity,
			bgFill = state.bgFill,
			bgColor1 = rgbFromColor3(state.bgColor1),
			bgColor2 = rgbFromColor3(state.bgColor2),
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
			glowSize = num(v.glowSize, 0),
			glowOpacity = num(v.glowOpacity, 0.6),
			glowColor = rgb(v.glowColor, { 1, 220 / 255, 120 / 255 }),
			shadowOffset = num(v.shadowOffset, 0),
			shadowOpacity = num(v.shadowOpacity, 0.5),
			bgFill = str(v.bgFill, "None"),
			bgColor1 = rgb(v.bgColor1, { 60 / 255, 60 / 255, 70 / 255 }),
			bgColor2 = rgb(v.bgColor2, { 20 / 255, 20 / 255, 28 / 255 }),
		},
	}
end

function Presets.cframeFromComponents(c: { number }): CFrame
	return CFrame.new(c[1], c[2], c[3], c[4], c[5], c[6], c[7], c[8], c[9], c[10], c[11], c[12])
end

return Presets
