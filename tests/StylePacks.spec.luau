-- Style pack catalog + resolve order.
-- Run with: luau tests/StylePacks.spec.luau

local Presets = require("../src/Presets")
local StylePacks = require("../src/StylePacks")

local function packNames()
	return StylePacks.names()
end

do
	local names = packNames()
	assert(#names == 4, "four first-party packs")
	local seen = {}
	for _, name in names do
		assert(type(name) == "string" and name ~= "", "pack name")
		assert(not seen[name], "pack names must be unique: " .. name)
		seen[name] = true
		assert(StylePacks.isPack(name), name .. " should be a pack")
	end
	assert(seen["Pet Simulator"] and seen["Adopt Me"] and seen["Murder Mystery"] and seen["Pet Shop"])
	assert(not StylePacks.isPack("Current setup"))
	assert(StylePacks.find("Adopt Me").blurb ~= "", "packs carry a blurb")
end

-- Every pack must survive sanitize as a complete model preset.
do
	for _, pack in StylePacks.list() do
		local clean = Presets.sanitize(pack)
		assert(clean ~= nil, pack.name .. " should sanitize")
		assert(clean.values.framingMode == "Auto", pack.name .. " should opt into Auto Fit")
		assert(clean.values.framingModeExplicit == true, pack.name .. " Auto must be explicit")
		assert(clean.values.backgroundMode == "Transparent", pack.name .. " stays transparent")
		assert(clean.values.iconWidth == 256 and clean.values.iconHeight == 256)
		assert(clean.values.frameLocked == false, pack.name .. " must not surprise with lock on")
		assert(clean.values.bloomHalo >= 0 and clean.values.bloomHalo <= 1)
		assert(clean.values.outlineThickness == clean.values.outlineThickness)
	end
end

-- Resolve order: Current setup, then user preset, then pack.
do
	local live = {
		iconWidth = 128,
		iconHeight = 128,
		aspectRatio = "1:1",
		fov = 50,
		orbitYaw = 0,
		orbitPitch = -15,
		orbitRoll = 0,
		orbitDistance = 1,
		panX = 0,
		panY = 0,
		framingMode = "Manual",
		fitPadding = 0,
		centerMode = "Model",
		particleMode = "As authored",
		studioLightEnabled = false,
		studioLightAzimuth = -35,
		studioLightElevation = 35,
		studioLightStrength = 2,
		studioFillStrength = 0.35,
		studioLightShadows = true,
		backgroundMode = "Transparent",
		keyA = { R = 1, G = 0, B = 1 },
		keyB = { R = 0, G = 1, B = 0 },
		solidBg = { R = 0.1, G = 0.1, B = 0.1 },
		hueShift = 0,
		adjustmentsEnabled = false,
		saturation = 0,
		brightness = 0,
		contrast = 0,
		outlineThickness = 0,
		outlineEnabled = false,
		outlineColor = { R = 0, G = 0, B = 0 },
		outlineOpacity = 1,
		chromaticEnabled = false,
		chromaticAmount = 2,
		glowEnabled = false,
		glowRadius = 8,
		glowColor = { R = 0.4, G = 0.7, B = 1 },
		glowOpacity = 0.75,
		shadowEnabled = false,
		shadowOffsetX = 4,
		shadowOffsetY = 6,
		shadowBlur = 8,
		shadowColor = { R = 0, G = 0, B = 0 },
		shadowOpacity = 0.55,
		innerShadowEnabled = false,
		innerShadowOffsetX = 3,
		innerShadowOffsetY = 3,
		innerShadowBlur = 6,
		innerShadowColor = { R = 0, G = 0, B = 0 },
		innerShadowOpacity = 0.35,
		bloomHalo = 0.55,
		frameLocked = false,
	}

	local current = Presets.resolve("Current setup", {}, live, StylePacks.list())
	assert(current ~= nil and current.values.iconWidth == 128, "Current setup uses live state")

	local pack = Presets.resolve("Pet Simulator", {}, nil, StylePacks.list())
	assert(pack ~= nil and pack.values.outlineEnabled == true, "pack apply should resolve")

	local userCopy = Presets.sanitize({
		name = "Pet Simulator",
		values = {
			iconWidth = 512,
			iconHeight = 512,
			framingMode = "Manual",
			framingModeExplicit = true,
		},
	})
	local userWins = Presets.resolve("Pet Simulator", { userCopy }, nil, StylePacks.list())
	assert(userWins ~= nil, "user preset with a pack name should resolve")
	assert(userWins.values.iconWidth == 512, "user preset wins over the first-party pack")
	assert(userWins.values.framingMode == "Manual", "user framing is kept")

	assert(Presets.resolve("No Such Look", {}, nil, StylePacks.list()) == nil)
end

print("Style pack catalog and resolve passed")
