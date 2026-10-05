--!nocheck
-- Live "Preview in my UI": show PixelForge icons inside the user's real game
-- UI (a hotbar slot, a shop card, an inventory grid) in the Studio viewport,
-- live, before anything is exported.
--
-- The user selects one or more ImageLabels/ImageButtons; we point their
-- ImageContent at our EditableImage(s). Pointing the REAL element (rather
-- than drawing an overlay on top) is what makes the preview faithful: the
-- user's own UICorner, aspect constraints, ZIndex layering (a keybind number
-- drawn over the slot), ScrollingFrame clipping and ImageColor3 tint all
-- apply exactly as in game.
--
-- That borrows the user's instance, so it is treated like the lighting stash:
--   * the original Image is written to an attribute BEFORE we change anything,
--   * stop() restores every element, and init calls it on session end, Start
--     over, Batch close and plugin unload,
--   * recover() runs at load and restores any element still carrying the
--     attribute, so even a crash or a save mid-preview self-heals on reopen.
-- A hidden container (a shop frame that opens in game, a disabled ScreenGui)
-- is switched on for the preview the same way: marker first, switched back
-- off by stop() and recover().
-- Nothing is created, uploaded, or written outside these properties.

local Selection = game:GetService("Selection")

local UIPreview = {}

local ATTRIBUTE = "PixelForgePreviewOriginal"
-- On a container we made visible: which property to switch back off.
local SHOWN_ATTRIBUTE = "PixelForgePreviewShown"

local function isImageElement(inst: Instance): boolean
	return inst:IsA("ImageLabel") or inst:IsA("ImageButton")
end

-- Put one element back exactly as authored and drop our marker.
local function restoreElement(element: Instance)
	pcall(function()
		local original = element:GetAttribute(ATTRIBUTE)
		if type(original) == "string" then
			(element :: any).Image = original
		end
		element:SetAttribute(ATTRIBUTE, nil)
	end)
end

-- Switch a container we revealed back off and drop our marker.
local function unreveal(node: Instance)
	pcall(function()
		local property = node:GetAttribute(SHOWN_ATTRIBUTE)
		if property == "Visible" or property == "Enabled" then
			(node :: any)[property] = false
		end
		node:SetAttribute(SHOWN_ATTRIBUTE, nil)
	end)
end

-- Every place a borrowed element can live (StarterGui templates, Workspace
-- SurfaceGuis, storage templates). A full sweep only runs at plugin load.
local function recoverAll()
	for _, serviceName in { "StarterGui", "Workspace", "ReplicatedStorage", "ServerStorage", "StarterPack" } do
		local ok, service = pcall(function() return game:GetService(serviceName) end)
		if ok and service then
			for _, d in service:GetDescendants() do
				if isImageElement(d) and d:GetAttribute(ATTRIBUTE) ~= nil then
					restoreElement(d)
				end
				if d:GetAttribute(SHOWN_ATTRIBUTE) ~= nil then
					unreveal(d)
				end
			end
		end
	end
end
UIPreview.recover = recoverAll

-- Why a borrowed element may be invisible in the editor, in plain words.
local function visibilityProblem(element: GuiObject): string?
	local node: Instance? = element
	while node do
		if node:IsA("GuiObject") and not node.Visible then
			return string.format("'%s' is hidden (Visible is off)", node.Name)
		end
		if node:IsA("LayerCollector") then
			if not (node :: any).Enabled then
				return string.format("'%s' is disabled (Enabled is off)", node.Name)
			end
			break
		end
		node = node.Parent
	end
	return nil
end

-- Make every hidden ancestor of an element visible up to its ScreenGui (or
-- SurfaceGui), recording each one in `revealed` for stop().
local function reveal(element: Instance, revealed: { Instance })
	local node: Instance? = element
	while node do
		local property = nil
		if node:IsA("LayerCollector") then
			if not (node :: any).Enabled then property = "Enabled" end
		elseif node:IsA("GuiObject") and not (node :: any).Visible then
			property = "Visible"
		end
		if property and node:GetAttribute(SHOWN_ATTRIBUTE) == nil then
			local target = node
			local ok = pcall(function()
				target:SetAttribute(SHOWN_ATTRIBUTE, property);
				(target :: any)[property] = true
			end)
			if ok then table.insert(revealed, target) end
		end
		if node:IsA("LayerCollector") then break end
		node = node.Parent
	end
end

function UIPreview.create()
	local api = {}
	local targets: { GuiObject } = {}
	local revealed: { Instance } = {}
	local connections: { RBXScriptConnection } = {}
	local listeners = {}

	local function notify()
		for _, cb in listeners do
			pcall(cb)
		end
	end

	function api.onChanged(cb): () -> ()
		table.insert(listeners, cb)
		return function()
			local i = table.find(listeners, cb)
			if i then table.remove(listeners, i) end
		end
	end

	local function disconnectAll()
		for _, c in connections do c:Disconnect() end
		table.clear(connections)
	end

	function api.stop()
		disconnectAll()
		for _, element in targets do
			restoreElement(element)
		end
		table.clear(targets)
		for _, node in revealed do
			unreveal(node)
		end
		table.clear(revealed)
		notify()
	end

	function api.isActive(): boolean
		return #targets > 0
	end

	function api.count(): number
		return #targets
	end

	-- Bind the image elements currently selected in Explorer. Selecting a
	-- container (a grid, a hotbar) binds every image element inside it in
	-- layout order, so one click previews a whole shop page.
	-- Returns (count, warning?) or (0, error).
	function api.bindSelection(): (number, string?)
		local picked: { GuiObject } = {}
		local seen = {}
		local function add(inst: Instance)
			if isImageElement(inst) and not seen[inst] then
				seen[inst] = true
				table.insert(picked, inst :: GuiObject)
			end
		end
		for _, inst in Selection:Get() do
			if isImageElement(inst) then
				add(inst)
			elseif inst:IsA("GuiBase2d") then
				-- Containers hold slot backgrounds and frames as well as icons.
				-- Bind only leaf image elements, and if any are named like an
				-- icon ("Icon", "ItemIcon"), only those.
				local leaves, iconNamed = {}, {}
				for _, d in inst:GetDescendants() do
					if isImageElement(d) then
						local hasImageChild = false
						for _, sub in d:GetDescendants() do
							if isImageElement(sub) then hasImageChild = true; break end
						end
						if not hasImageChild then
							table.insert(leaves, d)
							if string.find(string.lower(d.Name), "icon", 1, true) then
								table.insert(iconNamed, d)
							end
						end
					end
				end
				for _, d in (if #iconNamed > 0 then iconNamed else leaves) do add(d) end
			end
		end
		if #picked == 0 then
			return 0, "Select an ImageLabel or ImageButton (or a frame that contains them) in Explorer first."
		end
		-- Reading order on screen (rows top to bottom, then left to right), so
		-- batch icon N lands in the Nth visible slot of a grid or hotbar.
		table.sort(picked, function(a, b)
			local pa, pb = a.AbsolutePosition, b.AbsolutePosition
			if math.abs(pa.Y - pb.Y) > 4 then return pa.Y < pb.Y end
			return pa.X < pb.X
		end)

		-- Rebinding releases the previous elements first.
		api.stop()
		for _, element in picked do
			local ok = pcall(function()
				if element:GetAttribute(ATTRIBUTE) == nil then
					element:SetAttribute(ATTRIBUTE, (element :: any).Image)
				end
			end)
			if ok then
				table.insert(targets, element)
				-- An element deleted or moved out of the place stops being ours.
				table.insert(connections, element.AncestryChanged:Connect(function(_, parent)
					if parent == nil then
						local i = table.find(targets, element)
						if i then table.remove(targets, i) end
						notify()
					end
				end))
			end
		end
		for _, element in targets do
			reveal(element, revealed)
		end
		notify()
		local problem = visibilityProblem(targets[1])
		local devGuiHidden = false
		pcall(function()
			devGuiHidden = game:GetService("StarterGui").ShowDevelopmentGui == false
		end)
		if devGuiHidden then
			problem = "StarterGui.ShowDevelopmentGui is off, so game UI is hidden in the editor"
		end
		return #targets, problem
	end

	-- images: one EditableImage shown in every bound element, or a list shown
	-- element-by-element (extra elements keep their own art).
	function api.show(images: { any })
		if #targets == 0 or #images == 0 then return end
		for index, element in targets do
			local image = if #images == 1 then images[1] else images[index]
			pcall(function()
				if image then
					(element :: any).ImageContent = Content.fromObject(image)
				else
					local original = element:GetAttribute(ATTRIBUTE)
					if type(original) == "string" then (element :: any).Image = original end
				end
			end)
		end
	end

	-- "GameHUD › Hotbar › Slot › ImageLabel" for the first element (+N more).
	function api.describe(): string
		local first = targets[1]
		if not first then return "" end
		local parts = {}
		local node: Instance? = first
		while node and not node:IsA("LayerCollector") and #parts < 4 do
			table.insert(parts, 1, node.Name)
			node = node.Parent
		end
		if node and node:IsA("LayerCollector") then table.insert(parts, 1, node.Name) end
		local path = table.concat(parts, " › ")
		return if #targets > 1 then string.format("%s (+%d more)", path, #targets - 1) else path
	end

	return api
end

return UIPreview
