--!nocheck
-- The one post-capture effects inspector (Style + Color adjustments +
-- silhouette effects + chromatic). PixelForge Studio binds it to the live
-- state; Batch Export binds it to a single icon's override values. Both render
-- through EffectsPipeline, so what the controls promise is what every path
-- exports.
--
-- Data-driven: each effect is a switch plus the few controls that matter,
-- shown only while that switch is on, so the panel reads as a short list.
--
-- EffectsInspector.build(opts) -> api
--   opts = {
--     ui, Colors, parent,
--     values,              -- table with state-shaped fields (Color3 colours)
--     onChanged = fn(),    -- any value changed (caller re-renders/writes through)
--     hasTransparency = fn() -> boolean,  -- silhouette effects need alpha
--     resetLabel? = string,
--   }
--   api.refresh()          -- silent resync of every control + visibility
--   api.setValues(values)  -- rebind to another values table, then refresh
--   api.reset()            -- effects back to defaults (fires onChanged)

local Presets = require(script.Parent.Presets)
local Stylize = require(script.Parent.Stylize)

local EffectsInspector = {}

local STYLE_HINTS = {
	Original = "No style. Your capture as rendered.",
	Silhouette = "A flat single-colour shape. Great for locked or undiscovered items.",
	Sketch = "Ink lines drawn from the model's edges and details. Line width is a % of the icon's longer side.",
	["Cel shade"] = "Toon shading with flat light bands and optional ink edges.",
	["Pixel art"] = "Chunky pixels with a reduced palette and crisp edges. Pixel size is a % of the icon's longer side.",
	Halftone = "Comic-book dots sized by how dark each area is. Dot size is a % of the icon's longer side.",
	Duotone = "Two-colour poster look mapped from shadows to highlights.",
}

-- "2.5%": style sizes are a share of the icon, so they hold at any export size.
local function percent(v: number): string
	return (string.gsub(string.format("%.2f", v), "%.?0+$", "")) .. "%"
end

-- Each mode reads a subset of the shared style fields with its own meaning
-- and range. { label, kind, key, min?, max?, step?, format? };
-- kinds: color|slider|check.
local STYLE_LAYOUT = {
	Silhouette = {
		{ "Fill color", "color", "styleColorA" },
		{ "Fill strength", "slider", "styleAmount", 0, 1, 0.01 },
	},
	Sketch = {
		{ "Ink color", "color", "styleColorA" },
		{ "Line strength", "slider", "styleAmount", 0, 1, 0.01 },
		{ "Line width", "slider", "styleSize", 0.1, 2, 0.05, format = percent },
		{ "Detail", "slider", "styleDetail", 0, 1, 0.01 },
		{ "Keep model colors", "check", "styleKeepColors" },
		{ "Paper color", "color", "styleColorB" },
	},
	["Cel shade"] = {
		{ "Light bands", "slider", "styleBands", 2, 8, 1 },
		{ "Edge ink", "slider", "styleAmount", 0, 1, 0.01 },
		{ "Ink color", "color", "styleColorA" },
	},
	["Pixel art"] = {
		{ "Pixel size", "slider", "styleSize", 0.4, 8, 0.1, format = percent },
		{ "Palette detail", "slider", "styleDetail", 0, 1, 0.01 },
	},
	Halftone = {
		{ "Dot size", "slider", "styleSize", 0.6, 8, 0.1, format = percent },
		{ "Darkness", "slider", "styleAmount", 0, 1, 0.01 },
		{ "Use model colors", "check", "styleKeepColors" },
		{ "Dot color", "color", "styleColorA", hideWhenKeepColors = true },
		{ "Paper color", "color", "styleColorB" },
	},
	Duotone = {
		{ "Shadows", "color", "styleColorA" },
		{ "Highlights", "color", "styleColorB" },
		{ "Mix", "slider", "styleAmount", 0, 1, 0.01 },
	},
}

-- Switch-gated effect groups, in panel order. `silhouette` groups need a
-- transparent capture (they would outline the rectangular canvas otherwise).
local EFFECT_GROUPS = {
	{
		toggle = "adjustmentsEnabled", label = "Color adjustments",
		rows = {
			{ "Hue", "slider", "hueShift", -180, 180, 1 },
			{ "Saturation", "slider", "saturation", -1, 1, 0.01 },
			{ "Brightness", "slider", "brightness", -1, 1, 0.01 },
			{ "Contrast", "slider", "contrast", -1, 1, 0.01 },
		},
	},
	{
		toggle = "outlineEnabled", label = "Outline", silhouette = true,
		rows = {
			{ "Thickness", "slider", "outlineThickness", 1, 16, 1 },
			{ "Outline color", "color", "outlineColor" },
			{ "Outline opacity", "slider", "outlineOpacity", 0, 1, 0.01 },
		},
	},
	{
		toggle = "innerShadowEnabled", label = "Inner shadow", silhouette = true,
		rows = {
			{ "Offset X", "slider", "innerShadowOffsetX", -24, 24, 1 },
			{ "Offset Y", "slider", "innerShadowOffsetY", -24, 24, 1 },
			{ "Softness", "slider", "innerShadowBlur", 0, 32, 1 },
			{ "Color", "color", "innerShadowColor" },
			{ "Opacity", "slider", "innerShadowOpacity", 0, 1, 0.01 },
		},
	},
	{
		toggle = "glowEnabled", label = "Outer glow", silhouette = true,
		rows = {
			{ "Glow radius", "slider", "glowRadius", 1, 32, 1 },
			{ "Glow color", "color", "glowColor" },
			{ "Glow opacity", "slider", "glowOpacity", 0, 1, 0.01 },
		},
	},
	{
		toggle = "shadowEnabled", label = "Drop shadow", silhouette = true,
		rows = {
			{ "Offset X", "slider", "shadowOffsetX", -24, 24, 1 },
			{ "Offset Y", "slider", "shadowOffsetY", -24, 24, 1 },
			{ "Shadow blur", "slider", "shadowBlur", 0, 32, 1 },
			{ "Shadow color", "color", "shadowColor" },
			{ "Shadow opacity", "slider", "shadowOpacity", 0, 1, 0.01 },
		},
	},
	{
		toggle = "chromaticEnabled", label = "Chromatic aberration",
		rows = {
			{ "Split (px)", "slider", "chromaticAmount", -12, 12, 0.5 },
		},
	},
}

local function makeGroup(parent)
	local group = Instance.new("Frame")
	group.BackgroundTransparency = 1
	group.AutomaticSize = Enum.AutomaticSize.Y
	group.Size = UDim2.new(1, 0, 0, 0)
	group.Parent = parent
	return group
end

function EffectsInspector.build(opts)
	local ui = opts.ui
	local Colors = opts.Colors
	local parent = opts.parent
	local values = opts.values
	local onChanged = opts.onChanged
	local hasTransparency = opts.hasTransparency or function() return true end

	local api = {}
	-- Every bound control: { control, key, kind } -> resynced by refresh().
	local bindings = {}
	local visibilityRules = {} -- fn() run by refreshVisibility

	-- Compact colour row: label + swatch (palette popover) + hex box.
	local function colorRow(group, label, key)
		local row = Instance.new("Frame")
		row.BackgroundTransparency = 1
		row.Size = UDim2.new(1, 0, 0, 24)
		row.Parent = group
		local l = ui.makeLabel(label, row, { size = 12, role = "subText" })
		l.Size = UDim2.new(0.42, -4, 1, 0)
		local swatch = Instance.new("TextButton")
		swatch.Text = ""
		swatch.AutoButtonColor = true
		swatch.Position = UDim2.new(0.42, 0, 0.5, -10)
		swatch.Size = UDim2.fromOffset(20, 20)
		swatch.BorderSizePixel = 0
		ui.corner(swatch, 2)
		ui.themedStroke(swatch, "inputBorder")
		swatch.Parent = row
		local hex = ui.makeTextBox("", row, { width = 74, height = 20 })
		hex.AnchorPoint = Vector2.new(1, 0.5)
		hex.Position = UDim2.new(1, 0, 0.5, 0)
		local function paint()
			local c = values[key]
			if typeof(c) ~= "Color3" then return end
			swatch.BackgroundColor3 = c
			hex.Text = Colors.toHex(c)
		end
		swatch.MouseButton1Click:Connect(function()
			ui.openColorPicker(swatch, values[key], function(c)
				values[key] = c
				paint()
				onChanged()
			end)
		end)
		hex.FocusLost:Connect(function()
			local c = Colors.parseHex(hex.Text)
			if c then
				values[key] = c
				onChanged()
			end
			paint()
		end)
		paint()
		return { frame = row, refresh = paint }
	end

	local function addRow(group, spec, order)
		local label, kind, key = spec[1], spec[2], spec[3]
		local control
		if kind == "color" then
			control = colorRow(group, label, key)
		elseif kind == "slider" then
			local min, max = spec[4], spec[5]
			control = ui.makeSlider(group, {
				label = label, min = min, max = max, step = spec[6], format = spec.format,
				default = math.clamp(tonumber(values[key]) or min, min, max),
				onChange = function(v)
					values[key] = v
					onChanged()
				end,
			})
		else
			control = ui.makeCheckbox(group, {
				label = label,
				default = values[key] == true,
				onChange = function(v)
					values[key] = v
					api.refreshVisibility()
					onChanged()
				end,
			})
		end
		control.frame.LayoutOrder = order
		table.insert(bindings, { control = control, key = key, kind = kind })
		return control
	end

	local help = ui.makeLabel("Pick a style and enable only the effects you want.", parent, {
		size = 11, role = "subText", wrap = true, autoHeight = true,
	})
	help.LayoutOrder = 0

	-- Style: one choice (never conflicting checkboxes), then only the controls
	-- that mode reads. Picking a style loads its starting values so it reads
	-- clearly at once; values the user tuned for the same purpose are kept.
	local styleDrop = ui.makeDropdown(parent, {
		label = "Style",
		options = Presets.STYLE_MODES,
		default = values.styleMode,
		onChange = function(v)
			for key, value in Stylize.modeChanges(values, v) do
				values[key] = if type(value) == "table" then Color3.new(value.R, value.G, value.B) else value
			end
			api.refresh()
			onChanged()
		end,
	})
	table.insert(bindings, { control = styleDrop, key = "styleMode", kind = "dropdown" })
	local styleHint = ui.makeLabel("", parent, { size = 11, role = "dimText", wrap = true, autoHeight = true })
	local styleGroups = {}
	for mode, rows in STYLE_LAYOUT do
		local group = makeGroup(parent)
		group.Visible = false
		ui.vlist(group, 4)
		styleGroups[mode] = group
		for index, spec in rows do
			local control = addRow(group, spec, index)
			if spec.hideWhenKeepColors then
				table.insert(visibilityRules, function()
					control.frame.Visible = values.styleKeepColors ~= true
				end)
			end
		end
	end
	table.insert(visibilityRules, function()
		local mode = values.styleMode or "Original"
		styleHint.Text = STYLE_HINTS[mode] or ""
		for name, group in styleGroups do
			group.Visible = name == mode
		end
	end)

	-- Silhouette-only block (hidden for opaque Whole-view captures).
	local silhouetteBlock
	local function ensureSilhouetteBlock()
		if silhouetteBlock then return silhouetteBlock end
		silhouetteBlock = makeGroup(parent)
		ui.vlist(silhouetteBlock, 4)
		ui.makeDivider(silhouetteBlock)
		addRow(silhouetteBlock, { "Keep effects inside the image", "check", "reserveEffectSpace" }, 1)
		local reserveHint = ui.makeLabel(
			"Shrinks the icon only as much as outline, glow, shadow and sketch lines need, so they fade out instead of clipping at the edge.",
			silhouetteBlock,
			{ size = 11, role = "dimText", wrap = true, autoHeight = true }
		)
		reserveHint.LayoutOrder = 2
		table.insert(visibilityRules, function()
			silhouetteBlock.Visible = hasTransparency()
		end)
		return silhouetteBlock
	end

	-- Every group lives in its own host frame so its divider/switch/controls
	-- keep their internal order regardless of the parent's layout.
	for groupIndex, def in EFFECT_GROUPS do
		local host = makeGroup(if def.silhouette then ensureSilhouetteBlock() else parent)
		host.LayoutOrder = if def.silhouette then 10 + groupIndex else 0
		ui.vlist(host, 4)
		ui.makeDivider(host)
		addRow(host, { def.label, "check", def.toggle }, 1)
		local group = makeGroup(host)
		group.LayoutOrder = 2
		ui.vlist(group, 4)
		for index, spec in def.rows do
			addRow(group, spec, index)
		end
		table.insert(visibilityRules, function()
			group.Visible = values[def.toggle] == true
		end)
	end

	local resetBtn = ui.makeButton(opts.resetLabel or "Reset effects", parent, { height = 24, size = 12 })
	ui.addButtonIcon(resetBtn, "reset", { size = 12 })
	resetBtn.MouseButton1Click:Connect(function()
		api.reset()
	end)

	function api.refreshVisibility()
		for _, rule in visibilityRules do rule() end
	end

	function api.refresh()
		for _, b in bindings do
			local c = b.control
			if b.kind == "color" then
				c.refresh()
			elseif b.kind == "slider" then
				c.setValue(values[b.key])
			elseif b.kind == "check" then
				c.setValue(values[b.key] == true)
			else
				c.setValue(values[b.key])
			end
		end
		api.refreshVisibility()
	end

	function api.setValues(newValues)
		values = newValues
		api.refresh()
	end

	function api.reset()
		Presets.resetEffects(values)
		api.refresh()
		onChanged()
	end

	api.refresh()
	return api
end

return EffectsInspector
