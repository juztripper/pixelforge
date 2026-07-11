--!nocheck
-- Design tokens for the v2 frontend, resolved live from Studio's own theme.
--
-- Every neutral comes from Enum.StudioStyleGuideColor so the plugin reads as a
-- native Studio panel in both dark and light themes. Unlike the old kit (which
-- sampled once at load), tokens re-resolve on settings().Studio.ThemeChanged
-- and repaint every UI built by UI.luau through role attributes:
--
--   Theme.mark(instance, "surface")      -- tag a role at build time
--   Theme.addRoot(guiRoot)               -- register a tree for repaint sweeps
--
-- On a theme flip, each registered root is swept once and every tagged
-- instance is repainted from the fresh tokens. Components whose colors depend
-- on their own state (selected/hover) additionally re-assert via
-- Theme.onChanged callbacks. Both paths are cheap because theme flips are rare.
--
-- pcall discipline: some StudioStyleGuideColor entries do not exist on older
-- Studio builds, so every GetColor goes through a fallback.

local Theme = {}

local ATTR = "PFRole"

local studioSettings = nil
pcall(function()
	studioSettings = settings().Studio
end)

local function styleColor(name: string, fallback: Color3, modifierName: string?): Color3
	local ok, c = pcall(function()
		local modifier = if modifierName then Enum.StudioStyleGuideModifier[modifierName] else nil
		return studioSettings.Theme:GetColor(Enum.StudioStyleGuideColor[name], modifier)
	end)
	if ok and typeof(c) == "Color3" then
		return c
	end
	return fallback
end

-- Tokens table is REPLACED (not mutated) on each resolve so stale references
-- are at worst one flip behind, never half-updated.
local tokens = nil

local function luminance(c: Color3): number
	return 0.299 * c.R + 0.587 * c.G + 0.114 * c.B
end

local function resolve()
	local main = styleColor("MainBackground", Color3.fromRGB(37, 37, 37))
	local dark = luminance(main) < 0.5
	tokens = {
		isDark = dark,

		-- Layered neutrals (background depth: sunken < main < surface < raised).
		main = main,
		titlebar = styleColor("Titlebar", Color3.fromRGB(30, 30, 30)),
		surface = styleColor("CategoryItem", if dark then Color3.fromRGB(45, 45, 45) else Color3.fromRGB(242, 242, 242)),
		sunken = styleColor("InputFieldBackground", if dark then Color3.fromRGB(30, 30, 30) else Color3.fromRGB(255, 255, 255)),
		header = styleColor("HeaderSection", if dark then Color3.fromRGB(44, 44, 44) else Color3.fromRGB(235, 235, 235)),

		border = styleColor("Border", if dark then Color3.fromRGB(66, 66, 66) else Color3.fromRGB(200, 200, 200)),
		separator = styleColor("Separator", if dark then Color3.fromRGB(57, 57, 57) else Color3.fromRGB(220, 220, 220)),

		text = styleColor("MainText", if dark then Color3.fromRGB(225, 225, 225) else Color3.fromRGB(30, 30, 30)),
		subText = styleColor("SubText", if dark then Color3.fromRGB(184, 184, 184) else Color3.fromRGB(90, 90, 90)),
		dimText = styleColor("DimmedText", if dark then Color3.fromRGB(145, 145, 145) else Color3.fromRGB(140, 140, 140)),
		buttonText = styleColor("ButtonText", if dark then Color3.fromRGB(235, 235, 235) else Color3.fromRGB(30, 30, 30)),

		button = styleColor("Button", if dark then Color3.fromRGB(60, 60, 60) else Color3.fromRGB(245, 245, 245)),
		buttonHover = styleColor("Button", if dark then Color3.fromRGB(70, 70, 70) else Color3.fromRGB(235, 235, 235), "Hover"),
		buttonPressed = styleColor("Button", if dark then Color3.fromRGB(50, 50, 50) else Color3.fromRGB(225, 225, 225), "Pressed"),
		buttonBorder = styleColor("ButtonBorder", if dark then Color3.fromRGB(80, 80, 80) else Color3.fromRGB(180, 180, 180)),

		input = styleColor("InputFieldBackground", if dark then Color3.fromRGB(30, 30, 30) else Color3.fromRGB(255, 255, 255)),
		inputBorder = styleColor("InputFieldBorder", if dark then Color3.fromRGB(73, 73, 73) else Color3.fromRGB(190, 190, 190)),

		-- Accent: Studio's own selection blue family, used for primary actions,
		-- the capture frame, selected states, and links.
		accent = styleColor("DialogMainButton", Color3.fromRGB(0, 116, 189)),
		accentText = styleColor("DialogMainButtonText", Color3.fromRGB(255, 255, 255)),
		selected = styleColor("Item", Color3.fromRGB(11, 90, 175), "Selected"),
		link = styleColor("LinkText", Color3.fromRGB(75, 156, 255)),

		error = styleColor("ErrorText", Color3.fromRGB(255, 115, 115)),
		warning = styleColor("WarningText", Color3.fromRGB(255, 200, 100)),
		-- StyleGuide has no green; pick one per theme so it stays legible.
		success = if dark then Color3.fromRGB(115, 200, 130) else Color3.fromRGB(30, 130, 60),
	}
end

resolve()

-- Role → how to paint an instance carrying that role. Kept tiny on purpose:
-- roles cover the static 90%; stateful components repaint via onChanged.
local PAINTERS = {
	mainBg = function(i) i.BackgroundColor3 = tokens.main end,
	titlebarBg = function(i) i.BackgroundColor3 = tokens.titlebar end,
	surfaceBg = function(i) i.BackgroundColor3 = tokens.surface end,
	sunkenBg = function(i) i.BackgroundColor3 = tokens.sunken end,
	headerBg = function(i) i.BackgroundColor3 = tokens.header end,
	buttonBg = function(i) i.BackgroundColor3 = tokens.button end,
	accentBg = function(i) i.BackgroundColor3 = tokens.accent end,
	inputBg = function(i) i.BackgroundColor3 = tokens.input end,

	text = function(i) i.TextColor3 = tokens.text end,
	subText = function(i) i.TextColor3 = tokens.subText end,
	dimText = function(i) i.TextColor3 = tokens.dimText end,
	buttonText = function(i) i.TextColor3 = tokens.buttonText end,
	accentText = function(i) i.TextColor3 = tokens.accentText end,
	linkText = function(i) i.TextColor3 = tokens.link end,
	errorText = function(i) i.TextColor3 = tokens.error end,
	warningText = function(i) i.TextColor3 = tokens.warning end,
	successText = function(i) i.TextColor3 = tokens.success end,

	-- Icon tinting (Icons.luau ships pure-white art; these paint ImageColor3).
	imageText = function(i) i.ImageColor3 = tokens.text end,
	imageSubText = function(i) i.ImageColor3 = tokens.subText end,
	imageDimText = function(i) i.ImageColor3 = tokens.dimText end,
	imageButtonText = function(i) i.ImageColor3 = tokens.buttonText end,
	imageAccentText = function(i) i.ImageColor3 = tokens.accentText end,
	imageAccent = function(i) i.ImageColor3 = tokens.accent end,
	imageSuccess = function(i) i.ImageColor3 = tokens.success end,
	imageError = function(i) i.ImageColor3 = tokens.error end,

	border = function(i) i.Color = tokens.border end,           -- UIStroke
	separator = function(i) i.Color = tokens.separator end,     -- UIStroke
	buttonBorder = function(i) i.Color = tokens.buttonBorder end,
	inputBorder = function(i) i.Color = tokens.inputBorder end,
	accentStroke = function(i) i.Color = tokens.accent end,
}

-- Repaint roots: weak values so a destroyed root just drops out.
local roots = setmetatable({}, { __mode = "v" })
local listeners = {}

function Theme.get(): any
	return tokens
end

-- Tag an instance so theme sweeps repaint it. Applies the paint immediately.
function Theme.mark(instance: Instance, role: string)
	local painter = PAINTERS[role]
	if not painter then return end
	instance:SetAttribute(ATTR, role)
	pcall(painter, instance)
end

function Theme.addRoot(root: Instance)
	table.insert(roots, root)
end

-- Stateful components (selected toggles, readiness pills) re-assert here.
function Theme.onChanged(cb: () -> ()): () -> ()
	table.insert(listeners, cb)
	return function()
		local idx = table.find(listeners, cb)
		if idx then table.remove(listeners, idx) end
	end
end

local function sweep(root: Instance)
	if root:GetAttribute(ATTR) then
		local p = PAINTERS[root:GetAttribute(ATTR)]
		if p then pcall(p, root) end
	end
	for _, d in root:GetDescendants() do
		local role = d:GetAttribute(ATTR)
		if role then
			local p = PAINTERS[role]
			if p then pcall(p, d) end
		end
	end
end

local function onThemeFlip()
	resolve()
	for _, root in roots do
		pcall(sweep, root)
	end
	for _, cb in listeners do
		pcall(cb)
	end
end

pcall(function()
	studioSettings.ThemeChanged:Connect(onThemeFlip)
end)

return Theme
