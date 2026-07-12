--!nocheck
-- Icon assets: the single source of truth for every image glyph in the UI.
-- All icons are pure-white 64x64 PNGs tinted at runtime through ImageColor3
-- (Theme's image* roles), so ONE asset serves both dark and light Studio
-- themes. Never bake colors into the source art.

local Theme = require(script.Parent.Theme)

local Icons = {}

Icons.IDS = {
	chevronDown = "rbxassetid://100706099582433",
	chevronRight = "rbxassetid://101062139730465",
	chevronLeft = "rbxassetid://95739654789978",
	close = "rbxassetid://81557118212842",
	check = "rbxassetid://92829596336423",
	kebab = "rbxassetid://100784190962565",
	gear = "rbxassetid://118230644143147",
	camera = "rbxassetid://133433294988098",
	lockClosed = "rbxassetid://124124308079546",
	lockOpen = "rbxassetid://100718589392230",
	move = "rbxassetid://128351288154947",
	save = "rbxassetid://98943975834262",
	upload = "rbxassetid://117418911704528",
	copy = "rbxassetid://113359607049645",
	reset = "rbxassetid://128738837447295",
	folder = "rbxassetid://111035644913622",
	folderPlus = "rbxassetid://104614371245329",
	magnifier = "rbxassetid://106301267499645",
	info = "rbxassetid://79731502084766",
	editName = "rbxassetid://132868828295650",
	deletePreset = "rbxassetid://70647243995937",
}

-- Tinted icon ImageLabel. opts: { size?=14, role? (a Theme image* role,
-- default "imageText"; pass false to manage the tint yourself), zindex? }
function Icons.make(name: string, parent: Instance, opts): ImageLabel
	opts = opts or {}
	local img = Instance.new("ImageLabel")
	img.BackgroundTransparency = 1
	img.Image = Icons.IDS[name] or ""
	img.ScaleType = Enum.ScaleType.Fit
	local s = opts.size or 14
	img.Size = UDim2.fromOffset(s, s)
	if opts.zindex then
		img.ZIndex = opts.zindex
	end
	if opts.role ~= false then
		Theme.mark(img, opts.role or "imageText")
	end
	img.Parent = parent
	return img
end

-- Swap which icon an existing ImageLabel shows (lock toggle, panel caret).
function Icons.set(img: ImageLabel, name: string)
	img.Image = Icons.IDS[name] or ""
end

return Icons
