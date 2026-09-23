-- Disposable static GUI context for Batch Review. Originals are read-only;
-- scripts are stripped while the clone is unparented, before it can render.
local AssetService = game:GetService("AssetService")
local Selection = game:GetService("Selection")
local RunService = game:GetService("RunService")
local ContextPreview = {}

local function cloneContext(slot)
	if not slot or not slot.Parent or not (slot:IsA("ImageLabel") or slot:IsA("ImageButton")) then
		error("Select an ImageLabel or ImageButton in Explorer.")
	end
	local source = slot
	for _ = 1, 2 do
		if source.Parent and source.Parent:IsA("GuiObject") then source = source.Parent else break end
	end
	if #source:GetDescendants() > 2000 then error("This GUI is too large to preview. Select an image inside a smaller frame.") end
	local path, current = {}, slot
	while current ~= source do
		if not current.Archivable then error("The selected slot cannot be cloned. Enable Archivable on its GUI branch or use a built-in context.") end
		local index = 0
		for _, child in current.Parent:GetChildren() do
			if child.Archivable and child.Name == current.Name and child.ClassName == current.ClassName then index += 1 end
			if child == current then break end
		end
		table.insert(path, 1, { name = current.Name, class = current.ClassName, index = index })
		current = current.Parent
	end
	local clone = source:Clone()
	if not clone then error("This GUI cannot be cloned. Enable Archivable or use a built-in context.") end
	local ok, result = pcall(function()
		local target = clone
		for _, step in path do
			local index, found = 0, nil
			for _, child in target:GetChildren() do
				if child.Name == step.name and child.ClassName == step.class then
					index += 1
					if index == step.index then found = child; break end
				end
			end
			if not found then error("The selected image slot was not available in the clone.") end
			target = found
		end
		for _, child in clone:GetDescendants() do
			if child:IsA("LuaSourceContainer") then child:Destroy() end
		end
		-- Freeze the measured parent extent; scale/crop/constraints BELOW it are
		-- preserved. No runtime script or binding runs in this static preview.
		local size = source.AbsoluteSize
		if size.X <= 0 or size.Y <= 0 then error("The selected GUI has no visible size in Studio. Open its screen GUI or use a built-in context.") end
		local ownScale = source:FindFirstChildOfClass("UIScale")
		local scale = if ownScale and ownScale.Scale > 0 then ownScale.Scale else 1
		-- An excluded ancestor's UIScale also scales offset-sized children.
		-- Fold that inherited scale into the copied root before freezing its size.
		local ancestor, inheritedScale = source.Parent, 1
		while ancestor do
			if ancestor:IsA("GuiObject") then
				local inherited = ancestor:FindFirstChildOfClass("UIScale")
				if inherited then inheritedScale *= inherited.Scale end
			end
			ancestor = ancestor.Parent
		end
		if inheritedScale <= 0 then error("The selected GUI is scaled to zero. Use a visible image slot.") end
		local copiedScale = clone:FindFirstChildOfClass("UIScale")
		if not copiedScale then copiedScale = Instance.new("UIScale"); copiedScale.Parent = clone end
		copiedScale.Scale = scale * inheritedScale
		clone.Size = UDim2.fromOffset(size.X / (scale * inheritedScale), size.Y / (scale * inheritedScale))
		clone.AutomaticSize = Enum.AutomaticSize.None
		clone.AnchorPoint = Vector2.zero
		clone.Position = UDim2.fromOffset(0, 0)
		clone.Visible = true
		for _, child in clone:GetChildren() do
			if child:IsA("UISizeConstraint") or child:IsA("UIAspectRatioConstraint") then child:Destroy() end
		end
		clone.Archivable = false
		return { root = clone, target = target, width = size.X, height = size.Y }
	end)
	if not ok then clone:Destroy(); error(result) end
	return result
end

function ContextPreview.create(deps)
	local ui, Theme = deps.ui, deps.Theme
	local panel = ui.makePanel(deps.parent, { title = "Preview in UI", order = 5, gap = 6 })
	panel.frame.Visible = false
	local notice = ui.makeLabel("Static Studio preview. Runtime scripts and data are not included.", panel.content,
		{ size = 11, role = "subText", wrap = true, autoHeight = true })
	local contextMode = if deps.getSlot() then "Selected image slot" else "Shop tile"
	local mode, item, scene, editable = "Actual size", nil, nil, nil
	local renderContext, renderImage
	local contextDrop = ui.makeDropdown(panel.content, {
		label = "Context", options = { "Selected image slot", "Shop tile", "Hotbar slot" }, default = contextMode,
		onChange = function(value) contextMode = value; renderContext() end,
	})
	local slotBtn = ui.makeButton("Use selected image slot", panel.content, { fullWidth = true, height = 26 })
	slotBtn.Activated:Connect(function()
		local selected = Selection:Get()
		local slot = selected[1]
		if not slot or not (slot:IsA("ImageLabel") or slot:IsA("ImageButton")) then
			notice.Text = "Select an ImageLabel or ImageButton in Explorer, then use the selected image slot."
			return
		end
		deps.setSlot(slot)
		slotBtn.Text = "Change slot to selection"
		contextMode = "Selected image slot"
		contextDrop.setValue(contextMode)
		renderContext()
	end)
	local sizeControl = ui.makeSegmented(panel.content, {
		options = { "Actual size", "Fit view" }, default = mode,
		onChange = function(value) mode = value; if renderContext then renderContext(true) end end,
	})
	local stage = Instance.new("ScrollingFrame")
	stage.Size = UDim2.new(1, 0, 0, 190)
	stage.BorderSizePixel = 0
	stage.ScrollBarThickness = 6
	stage.CanvasSize = UDim2.new()
	stage.ClipsDescendants = true
	Theme.mark(stage, "sunkenBg")
	stage.Parent = panel.content
	local holder = Instance.new("Frame")
	holder.BackgroundTransparency = 1
	holder.Parent = stage
	local fitScale = Instance.new("UIScale")
	fitScale.Parent = holder
	local function layout()
		if not scene then return end
		local available = ui.getLogicalAbsoluteSize(stage)
		local scale = if mode == "Fit view" then math.min(1, math.max(1, available.X - 16) / scene.width, 174 / scene.height)
			else 1 / ui.getUserScale()
		fitScale.Scale = scale
		holder.Size = UDim2.fromOffset(scene.width, scene.height)
		holder.Position = UDim2.fromOffset(math.max(8, (available.X - scene.width * scale) / 2), 8)
		stage.CanvasSize = UDim2.fromOffset(scene.width * scale + 16, scene.height * scale + 16)
	end
	stage:GetPropertyChangedSignal("AbsoluteSize"):Connect(layout)
	local function clear()
		if scene then scene.root:Destroy(); scene = nil end
		if editable then editable:Destroy(); editable = nil end
	end
	renderImage = function()
		if not scene or not item then return end
		local nextImage
		local ok, err = pcall(function()
			local scale = math.min(1, 1024 / math.max(item.width, item.height))
			local w, h = math.max(1, math.floor(item.width * scale)), math.max(1, math.floor(item.height * scale))
			local pixels = deps.CaptureMath.resizeAndCrop(buffer.fromstring(item.buf), item.width, item.height, 0, 0, item.width, item.height, w, h)
			nextImage = AssetService:CreateEditableImage({ Size = Vector2.new(w, h) })
			if not nextImage then error("Studio could not allocate a preview image") end
			nextImage:WritePixelsBuffer(Vector2.zero, Vector2.new(w, h), pixels)
			scene.target.ImageContent = Content.fromObject(nextImage)
		end)
		if not ok then
			if nextImage then nextImage:Destroy() end
			-- Never leave the previous icon looking like the newly selected one.
			pcall(function() scene.target.ImageContent = Content.none end)
			if editable then editable:Destroy(); editable = nil end
			notice.Text = "Could not preview " .. item.name .. ": " .. tostring(err) .. ". Review and export are still available."
			return
		end
		if editable then editable:Destroy() end
		editable = nextImage
	end
	renderContext = function(layoutOnly)
		if layoutOnly then layout(); return end
		clear()
		local ok, err = pcall(function()
			if contextMode == "Selected image slot" then
				scene = cloneContext(deps.getSlot())
				notice.Text = "Static Studio preview: " .. deps.getSlot().Name .. ". Runtime scripts and data are not included."
			else
				local hotbar = contextMode == "Hotbar slot"
				local root = Instance.new("Frame")
				root.Size = UDim2.fromOffset(if hotbar then 80 else 164, if hotbar then 80 else 174)
				root.BorderSizePixel = 0
				Theme.mark(root, "surfaceBg"); ui.corner(root, 3); ui.themedStroke(root, "inputBorder")
				local image = Instance.new("ImageLabel")
				image.BackgroundTransparency = 1
				image.Position = UDim2.fromOffset(8, 8)
				image.Size = UDim2.fromOffset(if hotbar then 64 else 148, if hotbar then 64 else 132)
				image.ScaleType = Enum.ScaleType.Fit
				image.Parent = root
				local label = ui.makeLabel(if hotbar then "1" else "Example shop item", root, { size = 11, role = "subText" })
				label.Position = UDim2.fromOffset(8, if hotbar then 58 else 146)
				label.Size = UDim2.new(1, -16, 0, 18)
				scene = { root = root, target = image, width = if hotbar then 80 else 164, height = if hotbar then 80 else 174 }
				notice.Text = "Built-in " .. contextMode:lower() .. " comparison. Select an ImageLabel or ImageButton in Explorer to use your own UI."
			end
			scene.root.Parent = holder
		end)
		if not ok then clear(); notice.Text = tostring(err); return end
		layout(); renderImage()
	end
	local closeBtn = ui.makeButton("Close preview", panel.content, { height = 24, variant = "ghost" })
	local api = {}
	function api.close() clear(); panel.frame.Visible = false end
	function api.show(nextItem)
		if RunService:IsRunning() then notice.Text = "Preview is available in Studio edit mode."; return end
		item = nextItem
		panel.frame.Visible = true
		if scene then renderImage() else renderContext() end
	end
	function api.update(nextItem) if panel.frame.Visible then api.show(nextItem) end end
	closeBtn.Activated:Connect(api.close)
	panel.frame.Destroying:Connect(clear)
	return api
end

return ContextPreview
