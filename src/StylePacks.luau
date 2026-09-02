-- First-party game-style packs. These are a read-only catalog layered on
-- Presets: each pack is a named PresetValues table that apply/save/Batch/
-- Workflows already understand. User-saved presets stay in their own list
-- and win on a name collision so a customized copy is never shadowed.

local StylePacks = {}

export type Pack = {
	name: string,
	blurb: string,
	values: { [string]: any },
}

-- Sparse values are fine: Presets.sanitize fills every missing field.
local CATALOG: { Pack } = {
	{
		name = "Pet Simulator",
		blurb = "Bright ¾ shop icon: fills the frame, thin dark stroke, hidden particles.",
		values = {
			iconWidth = 256,
			iconHeight = 256,
			aspectRatio = "1:1",
			fov = 42,
			orbitYaw = 32,
			orbitPitch = -18,
			orbitRoll = 0,
			orbitDistance = 1.05,
			panX = 0,
			panY = 0.04,
			framingMode = "Auto",
			framingModeExplicit = true,
			fitPadding = 8,
			centerMode = "Model",
			particleMode = "Hidden",
			studioLightEnabled = true,
			studioLightAzimuth = -28,
			studioLightElevation = 38,
			studioLightStrength = 1.2,
			studioFillStrength = 0.3,
			studioLightShadows = true,
			bloomHalo = 0.45,
			frameLocked = false,
			adjustmentsEnabled = true,
			saturation = 0.12,
			brightness = 0.04,
			contrast = 0.08,
			outlineEnabled = true,
			outlineThickness = 2,
			outlineColor = { 0.08, 0.08, 0.1 },
			outlineOpacity = 0.92,
			shadowEnabled = true,
			shadowOffsetX = 2,
			shadowOffsetY = 4,
			shadowBlur = 6,
			shadowColor = { 0, 0, 0 },
			shadowOpacity = 0.38,
		},
	},
	{
		name = "Adopt Me",
		blurb = "Softer front-¾ pet pose with extra padding and warm fill light.",
		values = {
			iconWidth = 256,
			iconHeight = 256,
			aspectRatio = "1:1",
			fov = 48,
			orbitYaw = 18,
			orbitPitch = -8,
			orbitRoll = 0,
			orbitDistance = 1.15,
			panX = 0,
			panY = 0.02,
			framingMode = "Auto",
			framingModeExplicit = true,
			fitPadding = 12,
			centerMode = "Model",
			particleMode = "Hidden",
			studioLightEnabled = true,
			studioLightAzimuth = -20,
			studioLightElevation = 32,
			studioLightStrength = 0.95,
			studioFillStrength = 0.5,
			studioLightShadows = false,
			bloomHalo = 0.4,
			frameLocked = false,
			adjustmentsEnabled = true,
			hueShift = 8,
			saturation = 0.08,
			brightness = 0.06,
			contrast = 0.02,
			outlineEnabled = false,
			shadowEnabled = true,
			shadowOffsetX = 1,
			shadowOffsetY = 5,
			shadowBlur = 10,
			shadowColor = { 0.12, 0.08, 0.1 },
			shadowOpacity = 0.28,
		},
	},
	{
		name = "Murder Mystery",
		blurb = "Dramatic item card: tighter crop, harder key, thin stroke, inner shade.",
		values = {
			iconWidth = 256,
			iconHeight = 256,
			aspectRatio = "1:1",
			fov = 38,
			orbitYaw = 40,
			orbitPitch = -12,
			orbitRoll = 0,
			orbitDistance = 1.0,
			panX = 0,
			panY = 0.02,
			framingMode = "Auto",
			framingModeExplicit = true,
			fitPadding = 6,
			centerMode = "Model",
			particleMode = "Hidden",
			studioLightEnabled = true,
			studioLightAzimuth = -42,
			studioLightElevation = 28,
			studioLightStrength = 1.5,
			studioFillStrength = 0.18,
			studioLightShadows = true,
			bloomHalo = 0.35,
			frameLocked = false,
			adjustmentsEnabled = true,
			saturation = -0.04,
			brightness = -0.06,
			contrast = 0.18,
			outlineEnabled = true,
			outlineThickness = 2,
			outlineColor = { 0, 0, 0 },
			outlineOpacity = 1,
			innerShadowEnabled = true,
			innerShadowOffsetX = 2,
			innerShadowOffsetY = 3,
			innerShadowBlur = 5,
			innerShadowColor = { 0, 0, 0 },
			innerShadowOpacity = 0.4,
			shadowEnabled = true,
			shadowOffsetX = 3,
			shadowOffsetY = 5,
			shadowBlur = 7,
			shadowColor = { 0, 0, 0 },
			shadowOpacity = 0.5,
		},
	},
	{
		name = "Pet Shop",
		blurb = "Clean inventory pet: consistent ¾, readable stroke, shop-shelf shadow.",
		values = {
			iconWidth = 256,
			iconHeight = 256,
			aspectRatio = "1:1",
			fov = 44,
			orbitYaw = 28,
			orbitPitch = -20,
			orbitRoll = 0,
			orbitDistance = 1.08,
			panX = 0,
			panY = 0.03,
			framingMode = "Auto",
			framingModeExplicit = true,
			fitPadding = 10,
			centerMode = "Model",
			particleMode = "Hidden",
			studioLightEnabled = true,
			studioLightAzimuth = -30,
			studioLightElevation = 36,
			studioLightStrength = 1.1,
			studioFillStrength = 0.32,
			studioLightShadows = true,
			bloomHalo = 0.5,
			frameLocked = false,
			adjustmentsEnabled = false,
			outlineEnabled = true,
			outlineThickness = 2,
			outlineColor = { 0.05, 0.05, 0.06 },
			outlineOpacity = 0.88,
			shadowEnabled = true,
			shadowOffsetX = 2,
			shadowOffsetY = 4,
			shadowBlur = 8,
			shadowColor = { 0, 0, 0 },
			shadowOpacity = 0.34,
		},
	},
}

function StylePacks.list(): { Pack }
	return CATALOG
end

function StylePacks.find(name: string): Pack?
	if type(name) ~= "string" or name == "" then return nil end
	for _, pack in CATALOG do
		if pack.name == name then return pack end
	end
	return nil
end

function StylePacks.names(): { string }
	local names = {}
	for _, pack in CATALOG do
		table.insert(names, pack.name)
	end
	return names
end

function StylePacks.isPack(name: string): boolean
	return StylePacks.find(name) ~= nil
end

return StylePacks
