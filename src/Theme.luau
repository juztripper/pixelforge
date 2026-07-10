--!nocheck
-- Studio-theme token layer: every UI colour in the plugin resolves through a
-- semantic token here instead of a hardcoded Color3, so the plugin follows
-- Studio's light/dark theme live (the pre-2.0 UI hardcoded 341 dark-slate
-- literals and rendered as an unreadable dark island in light theme).
--
-- Tokens map to Enum.StudioStyleGuideColor where Studio has a matching role;
-- the few semantic colours Studio lacks (success green, the accent-selected
-- state we use for segmented controls) are per-theme literals chosen to sit
-- correctly on Studio's own backgrounds.
--
-- API:
--   Theme.color(token [, modifier]) -> Color3      current value
--   Theme.apply(inst, { Prop = "Token", ... })     set now + live repaint
--   Theme.onChanged(fn)                            custom repaint hooks
--   Theme.isDark() -> boolean
--   Theme.FONT / FONT_MED / FONT_BOLD / FONT_CODE  Studio-native font family
--
-- Instances registered via apply() are held weakly: destroyed UI drops out of
-- the registry on the next repaint with no explicit unregister call.

local Theme = {}

local studioSettings = settings().Studio

-- Studio's own UI uses the Source Sans family; the old Gotham set is the
-- in-game font and was a big part of the "doesn't feel like Studio" problem.
Theme.FONT = Enum.Font.SourceSans
Theme.FONT_MED = Enum.Font.SourceSansSemibold
Theme.FONT_BOLD = Enum.Font.SourceSansBold
Theme.FONT_CODE = Enum.Font.Code

local SG = Enum.StudioStyleGuideColor

-- Token -> StudioStyleGuideColor. Anything not listed here must be a
-- semantic per-theme literal in SEMANTIC below.
local STYLE_GUIDE_MAP = {
	MainBackground = SG.MainBackground,
	Titlebar = SG.Titlebar,
	PanelBackground = SG.CategoryItem, -- section/card bodies
	Border = SG.Border,
	MainText = SG.MainText,
	SubText = SG.SubText,
	DimText = SG.DimmedText,
	BrightText = SG.BrightText,
	Button = SG.Button,
	ButtonText = SG.ButtonText,
	ButtonBorder = SG.ButtonBorder,
	Accent = SG.DialogMainButton,      -- the ONE primary action per surface
	AccentText = SG.DialogMainButtonText,
	InputBackground = SG.InputFieldBackground,
	InputBorder = SG.InputFieldBorder,
	SelectedBorder = SG.LinkText,      -- focus/selection outlines
	TableItem = SG.TableItem,          -- list rows
	Tooltip = SG.Tooltip,
	ScrollBar = SG.ScrollBar,
	ErrorText = SG.ErrorText,
	WarningText = SG.WarningText,
	InfoText = SG.InfoText,
	LinkText = SG.LinkText,
	Shadow = SG.Shadow,
}

-- Semantic colours Studio's style guide does not carry, per theme.
local SEMANTIC = {
	dark = {
		SuccessText = Color3.fromRGB(120, 200, 130),
		SaveOnlyText = Color3.fromRGB(120, 170, 220),
		Overlay = Color3.fromRGB(0, 0, 0), -- viewport dimmer (theme-stable)
	},
	light = {
		SuccessText = Color3.fromRGB(20, 130, 50),
		SaveOnlyText = Color3.fromRGB(20, 100, 180),
		Overlay = Color3.fromRGB(0, 0, 0),
	},
}

function Theme.isDark(): boolean
	-- Judge by the actual background luminance, not the theme's display name,
	-- so custom themes resolve sensibly.
	local ok, bg = pcall(function()
		return studioSettings.Theme:GetColor(SG.MainBackground)
	end)
	if not ok then return true end
	return (0.299 * bg.R + 0.587 * bg.G + 0.114 * bg.B) < 0.5
end

function Theme.color(token: string, modifier: Enum.StudioStyleGuideModifier?): Color3
	local sg = STYLE_GUIDE_MAP[token]
	if sg then
		local ok, c = pcall(function()
			return studioSettings.Theme:GetColor(sg, modifier or Enum.StudioStyleGuideModifier.Default)
		end)
		if ok then return c end
	end
	local pack = if Theme.isDark() then SEMANTIC.dark else SEMANTIC.light
	return pack[token] or Color3.fromRGB(255, 0, 255) -- loud magenta = unknown token
end

-- Weak-keyed registry: { [Instance] = { Prop = token } }. Repainted in bulk on
-- ThemeChanged; destroyed instances fall out via the weak key.
local registry: { [Instance]: { [string]: string } } = setmetatable({}, { __mode = "k" }) :: any
local changedHooks: { () -> () } = {}

function Theme.apply(inst: Instance, props: { [string]: string })
	local existing = registry[inst]
	if existing then
		for prop, token in props do existing[prop] = token end
	else
		registry[inst] = table.clone(props)
	end
	for prop, token in props do
		pcall(function() (inst :: any)[prop] = Theme.color(token) end)
	end
end

-- For colours that can't be expressed as a static prop->token map (semantic
-- status text, canvases redrawn per state). Called after every theme flip.
function Theme.onChanged(fn: () -> ())
	table.insert(changedHooks, fn)
end

local function repaintAll()
	for inst, props in registry do
		for prop, token in props do
			pcall(function() (inst :: any)[prop] = Theme.color(token) end)
		end
	end
	for _, fn in changedHooks do
		pcall(fn)
	end
end

pcall(function()
	studioSettings.ThemeChanged:Connect(repaintAll)
end)

return Theme
