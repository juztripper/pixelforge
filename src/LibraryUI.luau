--!nocheck
-- Library widget UI.
--
-- Builds a separate DockWidgetPluginGui populated from the Library store. The
-- root view shows folders (sorted newest first) followed by items in the root;
-- entering a folder swaps the list to that folder's items. Renames happen via
-- double-click → inline TextBox; moving an item happens via the Move to… popup
-- or by drag-and-drop onto a folder row (or onto the Back button when inside
-- a folder, which drops it back to the root).
--
-- Wired in init.server.luau via:
--   LibraryUI.create({ widget, plugin, ui, library })
-- The caller owns the widget creation (so it can be linked to a toolbar button)
-- and just hands the configured PluginGui to this module to fill in. `ui` is
-- the v2 kit bound to the widget (UI.bind); colors come from Theme roles or
-- live `ui.theme.*` reads at paint time so the dock re-themes on Studio flips.

local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local AssetService = game:GetService("AssetService")

local Theme = require(script.Parent.Theme)

local LibraryUI = {}

-- 8px pad top/bottom + the 64px thumbnail exactly: anything taller leaves a
-- dead strip under the thumb.
local CARD_HEIGHT = 80
local THUMB_SIZE = 64
local FOLDER_ROW_HEIGHT = 40
local ACTION_COL_W = 96
-- Two MouseButton1Click events within this window count as a double-click.
-- Roblox has no built-in DoubleClick on GuiObject, so we track timing manually.
local DOUBLE_CLICK_S = 0.4

local function trim(s: string): string
	return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

local function shortDate(t: number): string
	if t <= 0 then return "" end
	return os.date("%Y-%m-%d", t) :: string
end

-- `rbxthumb://type=Asset&id=<id>&w=N&h=N` is the universal Roblox thumbnail
-- content URL. It works for any asset type (Decal, Image, Model, etc.) and
-- bypasses the historical quirk where ImageButton.Image with a raw
-- "rbxassetid://<decalId>" sometimes fails to resolve the underlying image
-- in Studio. The width/height must be one of Roblox's supported thumb
-- sizes (150, 420, 720 for Asset); 150 is the smallest and gets scaled
-- down to THUMB_SIZE by ScaleType.Fit.
local function thumbUrl(assetId: string): string
	return "rbxthumb://type=Asset&id=" .. assetId .. "&w=150&h=150"
end

-- Captured icons usually have a transparent background (the whole point of
-- the chroma-key pipeline). When the thumbnail is rendered straight onto the
-- dark Library row, transparent areas blend in and the icon looks like a
-- black box. Putting a checker pattern behind every thumbnail (matching the
-- Capture preview's checker) keeps the transparency legible. Built once
-- lazily and shared across all rows; AssetService:CreateEditableImage is
-- cheap but no point doing it per-card.
-- Returns nil if EditableImage is unavailable (e.g. during a playtest before
-- the Mesh / Image API is enabled). Callers must skip the checker in that case
-- rather than assign a nil Content.
local sharedCheckerContent: Content? = nil
local function getCheckerContent(): Content?
	if sharedCheckerContent then return sharedCheckerContent end
	local ok = pcall(function()
		local img = AssetService:CreateEditableImage({ Size = Vector2.new(16, 16) })
		local buf = buffer.create(16 * 16 * 4)
		for y = 0, 15 do
			for x = 0, 15 do
				local on = (math.floor(x / 8) + math.floor(y / 8)) % 2 == 0
				local c = if on then 180 else 130
				local i = (y * 16 + x) * 4
				buffer.writeu8(buf, i + 0, c)
				buffer.writeu8(buf, i + 1, c)
				buffer.writeu8(buf, i + 2, c)
				buffer.writeu8(buf, i + 3, 255)
			end
		end
		img:WritePixelsBuffer(Vector2.zero, Vector2.new(16, 16), buf)
		sharedCheckerContent = Content.fromObject(img)
	end)
	if not ok then return nil end
	return sharedCheckerContent
end

-- Read-only name (TextLabel) that swaps to an editable TextBox on double-click
-- of an invisible click-catcher. FocusLost commits via opts.onCommit(newName)
-- and reverts to the label.
--
-- The catcher is sized to match the *rendered text width* (label.TextBounds.X),
-- not the full allotted opts.size. That way clicks on empty space inside the
-- name's allotment fall through to the parent row (so a folder row can still
-- open on click, even if you tap to the right of the visible text).
-- The catcher width is capped at the label's AbsoluteSize.X so an overflow
-- name doesn't push the catcher past the visible area.
local CATCHER_PADDING = 4

-- `onSingleClick`, when provided, takes over the single-click action on the
-- catcher: instead of waiting for a possible second click (the double-click-
-- to-rename path), the catcher just calls onSingleClick immediately. Useful
-- for folder rows where a single click should open the folder — rename then
-- has to come from the kebab menu, which calls the returned `enterEditMode`.
local function makeRenameableName(parent: Instance, opts: {
	text: string,
	font: Enum.Font,
	textSize: number,
	position: UDim2,
	size: UDim2,
	placeholder: string?,
	onCommit: ((string) -> ())?,
	onSingleClick: (() -> ())?,
	getLogicalSize: ((GuiObject) -> Vector2)?,
})
	local label = Instance.new("TextLabel")
	label.BackgroundTransparency = 1
	label.Font = opts.font
	label.TextSize = opts.textSize
	label.TextXAlignment = Enum.TextXAlignment.Left
	label.TextTruncate = Enum.TextTruncate.AtEnd
	label.Text = opts.text
	label.Size = opts.size
	label.Position = opts.position
	Theme.mark(label, "text")
	label.Parent = parent

	local input = Instance.new("TextBox")
	input.BackgroundTransparency = 1
	input.Font = opts.font
	input.TextSize = opts.textSize
	input.TextXAlignment = Enum.TextXAlignment.Left
	input.ClearTextOnFocus = false
	input.Text = opts.text
	input.PlaceholderText = opts.placeholder or ""
	input.PlaceholderColor3 = Theme.get().dimText
	input.Visible = false
	input.Size = opts.size
	input.Position = opts.position
	Theme.mark(input, "text")
	input.Parent = parent

	local catcher = Instance.new("TextButton")
	catcher.Text = ""
	catcher.AutoButtonColor = false
	catcher.BackgroundTransparency = 1
	catcher.BorderSizePixel = 0
	catcher.Size = UDim2.new(0, 0, opts.size.Y.Scale, opts.size.Y.Offset)
	catcher.Position = opts.position
	catcher.Parent = parent

	local function syncCatcherWidth()
		local textWidth = label.TextBounds.X
		local allotted = if opts.getLogicalSize
			then opts.getLogicalSize(label).X
			else label.AbsoluteSize.X
		local target = textWidth + CATCHER_PADDING * 2
		if allotted > 0 and target > allotted then target = allotted end
		catcher.Size = UDim2.new(0, target, opts.size.Y.Scale, opts.size.Y.Offset)
	end
	-- Both TextBounds and AbsoluteSize change after parenting / first render;
	-- the signals fire then, so the catcher arrives at the right size without
	-- a layout pass. Initial call covers the case where both are already set.
	label:GetPropertyChangedSignal("TextBounds"):Connect(syncCatcherWidth)
	label:GetPropertyChangedSignal("AbsoluteSize"):Connect(syncCatcherWidth)
	syncCatcherWidth()

	local function enterEditMode()
		label.Visible = false
		catcher.Visible = false
		input.Text = label.Text
		input.PlaceholderColor3 = Theme.get().dimText -- live read: theme may have flipped
		input.Visible = true
		input:CaptureFocus()
		task.defer(function()
			input.CursorPosition = #input.Text + 1
			input.SelectionStart = 1
		end)
	end

	local lastClick = 0
	catcher.MouseButton1Click:Connect(function()
		if opts.onSingleClick then
			opts.onSingleClick()
			return
		end
		local now = tick()
		if now - lastClick < DOUBLE_CLICK_S then
			lastClick = 0
			enterEditMode()
		else
			lastClick = now
		end
	end)

	input.FocusLost:Connect(function()
		local newName = trim(input.Text)
		if newName == "" then
			newName = label.Text
		end
		local changed = newName ~= label.Text
		label.Text = newName
		input.Visible = false
		label.Visible = true
		catcher.Visible = true
		syncCatcherWidth() -- new text → new catcher width
		if changed and opts.onCommit then
			opts.onCommit(newName)
		end
	end)

	-- Expose enterEditMode so kebab-menu "Rename" can trigger the same flow
	-- the double-click does.
	return { enterEditMode = enterEditMode }
end

function LibraryUI.create(deps: {
	widget: DockWidgetPluginGui,
	plugin: Plugin,
	ui: any,
	library: any,
})
	local widget = deps.widget
	local ui = deps.ui
	local library = deps.library

	local corner = ui.corner
	local stroke = ui.stroke
	local themedStroke = ui.themedStroke
	local onTheme = ui.onTheme
	local makeLabel = ui.makeLabel
	local makeButton = ui.makeButton
	local makeGlyphButton = ui.makeGlyphButton
	local makeTextBox = ui.makeTextBox
	local applyFont = ui.applyFont
	-- Live token proxy: every `theme.X` read resolves against the CURRENT
	-- Studio theme, so reading it inside paint/refresh functions (instead of
	-- caching Color3s at create time) keeps state-driven colors theme-correct.
	local theme = ui.theme

	-- Track which folder we are looking at. nil = root.
	local currentFolderId: number? = nil
	local pendingEditFolderId: number? = nil

	-- Only one popup may be open at a time. Closing destroys both the menu
	-- and the click-catcher overlay that dismisses it on outside-click.
	local activePopupClose: (() -> ())? = nil
	local function closePopup()
		if activePopupClose then
			local fn = activePopupClose
			activePopupClose = nil
			pcall(fn)
		end
	end

	-- Root background. Registered with Theme so every role-marked descendant
	-- (including rows built later by rebuild) repaints on Studio theme flips.
	local root = Instance.new("Frame")
	root.BorderSizePixel = 0
	root.Size = UDim2.fromScale(1, 1)
	Theme.mark(root, "mainBg")
	root.Parent = widget
	ui.registerScaleRoot(root)
	Theme.addRoot(root)

	-- Header: title + breadcrumb (left) with the nav buttons right-aligned on
	-- the SAME band (bottom-aligned to the crumb line — a separate button row
	-- left a strip of dead space), then the live search below.
	local HEADER_H = 96
	local header = Instance.new("Frame")
	header.BorderSizePixel = 0
	header.Size = UDim2.new(1, 0, 0, HEADER_H)
	Theme.mark(header, "titlebarBg")
	header.Parent = root

	local headerPad = Instance.new("UIPadding")
	headerPad.PaddingTop = UDim.new(0, 10)
	headerPad.PaddingBottom = UDim.new(0, 10)
	headerPad.PaddingLeft = UDim.new(0, 12)
	headerPad.PaddingRight = UDim.new(0, 12)
	headerPad.Parent = header

	local title = makeLabel("Library", header, { size = 16, weight = Enum.FontWeight.Bold, height = 22 })
	title.Position = UDim2.new(0, 0, 0, 0)

	local crumb = makeLabel("All icons", header, { size = 12, role = "subText", height = 16 })
	crumb.Position = UDim2.new(0, 0, 0, 24)
	-- Buttons share this band now; keep long folder names from running under them.
	crumb.Size = UDim2.new(1, -212, 0, 16)

	local newFolderBtn = makeButton("New folder", header, { variant = "primary", width = 116, height = 26, size = 12 })
	newFolderBtn.AnchorPoint = Vector2.new(1, 1)
	newFolderBtn.Position = UDim2.new(1, 0, 0, 40)
	ui.addButtonIcon(newFolderBtn, "folderPlus", { size = 13, role = "imageAccentText" })

	local backBtn = makeButton("Back", header, { width = 78, height = 26, size = 12 })
	backBtn.AnchorPoint = Vector2.new(1, 1)
	backBtn.Position = UDim2.new(1, -124, 0, 40)
	backBtn.Visible = false
	ui.addButtonIcon(backBtn, "chevronLeft", { size = 10 })

	local searchBox = makeTextBox("", header, {
		fullWidth = true,
		height = 28,
		mono = false,
		textSize = 12,
		placeholder = "Search icons, folders, or asset IDs",
	})
	searchBox.Position = UDim2.new(0, 0, 0, 48)
	do
		-- Magnifier inside the field; widen the box's text padding past it.
		local mag = ui.makeIcon("magnifier", searchBox, { size = 13, role = "imageDimText" })
		mag.AnchorPoint = Vector2.new(0, 0.5)
		mag.Position = UDim2.new(0, 0, 0.5, 0)
		local boxPad = searchBox:FindFirstChildWhichIsA("UIPadding")
		if boxPad then
			boxPad.PaddingLeft = UDim.new(0, 24)
			mag.Position = UDim2.new(0, -17, 0.5, 0)
		end
	end

	-- Scrolling content area for folders + item cards.
	local scroll = Instance.new("ScrollingFrame")
	scroll.BackgroundTransparency = 1
	scroll.Size = UDim2.new(1, 0, 1, -HEADER_H)
	scroll.Position = UDim2.new(0, 0, 0, HEADER_H)
	scroll.CanvasSize = UDim2.new()
	scroll.AutomaticCanvasSize = Enum.AutomaticSize.Y
	scroll.ScrollBarThickness = 6
	scroll.BorderSizePixel = 0
	onTheme(scroll, function() scroll.ScrollBarImageColor3 = theme.separator end)
	scroll.Parent = root

	local scrollPad = Instance.new("UIPadding")
	scrollPad.PaddingTop = UDim.new(0, 10)
	scrollPad.PaddingBottom = UDim.new(0, 12)
	scrollPad.PaddingLeft = UDim.new(0, 12)
	scrollPad.PaddingRight = UDim.new(0, 12)
	scrollPad.Parent = scroll

	local scrollList = Instance.new("UIListLayout")
	scrollList.Padding = UDim.new(0, 8)
	scrollList.SortOrder = Enum.SortOrder.LayoutOrder
	scrollList.Parent = scroll

	-- Empty-state label (shown when the current view has no items + no folders).
	local emptyLabel = makeLabel(
		"No icons yet.\n\nUpload one from PixelForge to start your library.",
		scroll,
		{ size = 13, role = "subText", wrap = true, xAlign = Enum.TextXAlignment.Center }
	)
	emptyLabel.TextYAlignment = Enum.TextYAlignment.Top
	emptyLabel.Size = UDim2.new(1, 0, 0, 80)
	emptyLabel.LayoutOrder = 1000
	emptyLabel.Visible = false

	local rebuild: () -> ()

	-- Best-effort clipboard. setclipboard isn't reliable in plugin context, so
	-- the caller is responsible for showing a fallback hint if needed.
	local function tryClipboard(text: string): boolean
		if not setclipboard then return false end
		local ok = pcall(setclipboard, text)
		return ok
	end

	-- Centered confirm dialog with a dimmed-background click-catcher. Clicking
	-- outside the card OR the Cancel button closes via `closePopup`; the
	-- Confirm button fires `onConfirm` then closes. Used for destructive
	-- actions like deleting a folder that still has icons inside.
	local function openConfirm(opts: {
		title: string,
		body: string,
		confirmLabel: string,
		onConfirm: () -> (),
	})
		closePopup()

		local catcher = Instance.new("TextButton")
		catcher.Text = ""
		catcher.AutoButtonColor = false
		catcher.BackgroundColor3 = Color3.fromRGB(0, 0, 0)
		catcher.BackgroundTransparency = 0.5
		catcher.BorderSizePixel = 0
		catcher.Size = UDim2.fromScale(1, 1)
		catcher.ZIndex = 100
		catcher.Parent = root
		catcher.MouseButton1Click:Connect(closePopup)

		local card = Instance.new("Frame")
		card.BorderSizePixel = 0
		card.AnchorPoint = Vector2.new(0.5, 0.5)
		card.Position = UDim2.fromScale(0.5, 0.5)
		card.Size = UDim2.new(1, -40, 0, 0)
		card.AutomaticSize = Enum.AutomaticSize.Y
		card.ZIndex = 101
		Theme.mark(card, "surfaceBg")
		corner(card, 3)
		-- Danger accent: paint-time read is enough for a transient dialog.
		stroke(card, theme.error, 1)
		card.Parent = root

		local pad = Instance.new("UIPadding")
		pad.PaddingTop = UDim.new(0, 14)
		pad.PaddingBottom = UDim.new(0, 14)
		pad.PaddingLeft = UDim.new(0, 16)
		pad.PaddingRight = UDim.new(0, 16)
		pad.Parent = card

		local list = Instance.new("UIListLayout")
		list.Padding = UDim.new(0, 10)
		list.SortOrder = Enum.SortOrder.LayoutOrder
		list.Parent = card

		local titleLbl = makeLabel(opts.title, card, {
			size = 15,
			weight = Enum.FontWeight.Bold,
			wrap = true,
			autoHeight = true,
		})
		titleLbl.LayoutOrder = 1
		titleLbl.ZIndex = 102

		local bodyLbl = makeLabel(opts.body, card, {
			size = 13,
			role = "subText",
			wrap = true,
			autoHeight = true,
		})
		bodyLbl.TextYAlignment = Enum.TextYAlignment.Top
		bodyLbl.LayoutOrder = 2
		bodyLbl.ZIndex = 102

		local row = Instance.new("Frame")
		row.BackgroundTransparency = 1
		row.Size = UDim2.new(1, 0, 0, 32)
		row.LayoutOrder = 3
		row.ZIndex = 102
		row.Parent = card

		local rowLayout = Instance.new("UIListLayout")
		rowLayout.FillDirection = Enum.FillDirection.Horizontal
		rowLayout.HorizontalAlignment = Enum.HorizontalAlignment.Right
		rowLayout.Padding = UDim.new(0, 8)
		rowLayout.SortOrder = Enum.SortOrder.LayoutOrder
		rowLayout.Parent = row

		local cancelBtn = makeButton("Cancel", row, { size = 13 })
		cancelBtn.Size = UDim2.new(0, 84, 1, 0)
		cancelBtn.LayoutOrder = 1
		cancelBtn.ZIndex = 103
		cancelBtn.MouseButton1Click:Connect(closePopup)

		local confirmBtn = makeButton(opts.confirmLabel, row, { variant = "danger", size = 13 })
		confirmBtn.Size = UDim2.new(0, 140, 1, 0)
		confirmBtn.LayoutOrder = 2
		confirmBtn.ZIndex = 103
		confirmBtn.MouseButton1Click:Connect(function()
			closePopup()
			opts.onConfirm()
		end)

		activePopupClose = function()
			pcall(function() card:Destroy() end)
			pcall(function() catcher:Destroy() end)
		end
	end

	-- Small popup menu (the kebab ⋯ button on rows/cards uses this). Entries
	-- are `{ label, onClick, danger?, disabled? }`. A transparent click-catcher beneath
	-- the menu dismisses it on outside-click; clicks on entries take input
	-- first thanks to ZIndex layering.
	-- Kept local (not the kit's openMenu) so the single-popup discipline
	-- (`activePopupClose`) covers menus AND confirm dialogs together.
	local function openMenu(anchor: GuiObject, entries: { {
		label: string,
		onClick: () -> (),
		danger: boolean?,
		disabled: boolean?,
	} }, width: number?)
		closePopup()

		local catcher = Instance.new("TextButton")
		catcher.Text = ""
		catcher.AutoButtonColor = false
		catcher.BackgroundTransparency = 1
		catcher.BorderSizePixel = 0
		catcher.Size = UDim2.fromScale(1, 1)
		catcher.ZIndex = 50
		catcher.Parent = root
		catcher.MouseButton1Click:Connect(closePopup)

		local menu = Instance.new("ScrollingFrame")
		menu.BorderSizePixel = 0
		menu.ZIndex = 51
		menu.CanvasSize = UDim2.new()
		menu.AutomaticCanvasSize = Enum.AutomaticSize.Y
		menu.ScrollBarThickness = 4
		menu.ScrollBarImageColor3 = theme.border -- transient popup: painted at open
		menu.ScrollingDirection = Enum.ScrollingDirection.Y
		menu.AnchorPoint = Vector2.zero
		Theme.mark(menu, "titlebarBg")
		corner(menu, 3)
		themedStroke(menu, "border")

		local pad = Instance.new("UIPadding")
		pad.PaddingTop = UDim.new(0, 4)
		pad.PaddingBottom = UDim.new(0, 4)
		pad.Parent = menu

		local list = Instance.new("UIListLayout")
		list.SortOrder = Enum.SortOrder.LayoutOrder
		list.Parent = menu

		for i, entry in entries do
			-- Entry colors read live at open; the menu never outlives a flip.
			local restColor = if entry.disabled then theme.dimText
				elseif entry.danger then theme.error
				else theme.text
			local b = Instance.new("TextButton")
			b.AutoButtonColor = false
			b.BackgroundTransparency = 1
			b.BorderSizePixel = 0
			b.TextColor3 = restColor
			applyFont(b)
			b.TextSize = 12
			b.TextXAlignment = Enum.TextXAlignment.Left
			b.TextTruncate = Enum.TextTruncate.AtEnd
			b.Text = "  " .. entry.label
			b.Size = UDim2.new(1, 0, 0, 24)
			b.ZIndex = 52
			b.LayoutOrder = i
			b.Parent = menu
			if not entry.disabled then
				b.MouseEnter:Connect(function()
					b.BackgroundTransparency = 0
					b.BackgroundColor3 = theme.selected
				end)
				b.MouseLeave:Connect(function()
					b.BackgroundTransparency = 1
				end)
				b.MouseButton1Click:Connect(function()
					closePopup()
					entry.onClick()
				end)
			end
		end

		-- Keep long Move-to lists bounded and scrollable, then flip above a low
		-- anchor when needed. Clamp both axes so every destination stays reachable.
		local anchorPos = ui.getLogicalPosition(anchor, root)
		local anchorSize = ui.getLogicalAbsoluteSize(anchor)
		local rootSize = ui.getLogicalAbsoluteSize(root)
		local menuWidth = math.min(width or 140, math.max(120, rootSize.X - 8))
		local menuHeight = math.min(#entries, 10) * 24 + 8
		menuHeight = math.min(menuHeight, math.max(32, rootSize.Y - 8))
		local x = anchorPos.X + anchorSize.X - menuWidth
		local y = anchorPos.Y + anchorSize.Y + 2
		if y + menuHeight > rootSize.Y - 4 then
			y = anchorPos.Y - menuHeight - 2
		end
		x = math.clamp(x, 4, math.max(4, rootSize.X - menuWidth - 4))
		y = math.clamp(y, 4, math.max(4, rootSize.Y - menuHeight - 4))
		menu.Position = UDim2.fromOffset(x, y)
		menu.Size = UDim2.fromOffset(menuWidth, menuHeight)
		menu.Parent = root

		activePopupClose = function()
			pcall(function() menu:Destroy() end)
			pcall(function() catcher:Destroy() end)
		end
	end

	-- Discoverable alternative to thumbnail drag-and-drop. The Library store
	-- already owns `moveItem`, so this picker is only UI: root plus every flat
	-- folder, with the current destination visibly checked and disabled.
	local function openMoveMenu(anchor: GuiObject, item: any)
		local entries = {}
		table.insert(entries, {
			label = if item.folderId == nil then "✓ All icons" else "All icons",
			disabled = item.folderId == nil,
			onClick = function() library.moveItem(item.id, nil) end,
		})

		local folders = table.clone(library.getFolders())
		table.sort(folders, function(a, b)
			return string.lower(a.name) < string.lower(b.name)
		end)
		for _, folder in folders do
			local isCurrent = item.folderId == folder.id
			table.insert(entries, {
				label = (if isCurrent then "✓ " else "") .. folder.name,
				disabled = isCurrent,
				onClick = function() library.moveItem(item.id, folder.id) end,
			})
		end

		openMenu(anchor, entries, 190)
	end

	-- Navigate between root and a folder. Thin wrapper around `currentFolderId
	-- = ...; rebuild()` so the row click handler and the kebab menu paths
	-- both go through the same entry point.
	local suppressSearchRebuild = false
	local function navigate(folderId: number?)
		currentFolderId = folderId
		if searchBox.Text ~= "" then
			-- Clear the query without waiting for the debounced Text handler:
			-- navigation should feel instant, so rebuild directly below.
			suppressSearchRebuild = true
			searchBox.Text = ""
		end
		rebuild()
	end

	-- ---------- Drag-and-drop --------------------------------------------
	--
	-- Item thumbnails act as drag handles. On mouse-down we record a start
	-- position and begin a Heartbeat poll; once the cursor has moved past
	-- DRAG_THRESHOLD pixels we materialize a floating ghost (a copy of the
	-- thumbnail) that follows the cursor, and we hit-test every folder row
	-- (plus the ← Back button, when visible) to highlight a drop target.
	-- Release commits the move via library.moveItem; releasing over no
	-- target cancels.
	--
	-- Heartbeat polls `ui.getMouse()` in logical root coordinates — the same
	-- pattern the slider in UI.luau uses, since `UserInputService.InputChanged` does
	-- not fire over a DockWidgetPluginGui. Mouse-up detection is delegated
	-- to `UserInputService.InputEnded` (also slider-proven): polling
	-- `IsMouseButtonPressed` on the very first Heartbeat after InputBegan
	-- was unreliable in plugin context and aborted the drag immediately.

	local DRAG_THRESHOLD = 6
	-- Drop-target tint: the theme's selection blue rather than green. Green
	-- clashed with the danger red and washed out the gray item count. Read
	-- live (`theme.selected`) at highlight time, never cached.

	-- Lookup of currently-rendered folder rows. Each entry stores the row
	-- TextButton plus a couple of callbacks: `refresh()` recomputes the
	-- background from the row's current selected/hover/drag-hover state (so
	-- external code — selection swap, drag system — doesn't poke colors
	-- directly), and `setDragHover(bool)` flips the drag-target flag and
	-- refreshes. Repopulated by rebuild.
	local folderRowsByFolderId: { [number]: { row: GuiObject, refresh: () -> (), setDragHover: (boolean) -> () } } = {}

	-- Single drag at a time; nil when idle.
	local drag: any = nil

	local function clearDragHover()
		if not drag then return end
		if drag.hoveredFolderId then
			local entry = folderRowsByFolderId[drag.hoveredFolderId]
			if entry then pcall(entry.setDragHover, false) end
			drag.hoveredFolderId = nil
		end
		if drag.hoveredBack then
			pcall(function() backBtn.BackgroundColor3 = theme.button end)
			drag.hoveredBack = false
		end
	end

	local function endDrag()
		if not drag then return end
		clearDragHover()
		if drag.heartbeat then drag.heartbeat:Disconnect() end
		if drag.ghost then pcall(function() drag.ghost:Destroy() end) end
		drag = nil
	end

	local function commitDrop()
		if not drag or not drag.started then return end
		local item = drag.item
		if drag.hoveredFolderId and drag.hoveredFolderId ~= item.folderId then
			library.moveItem(item.id, drag.hoveredFolderId)
		elseif drag.hoveredBack then
			-- Inside a folder, the back button is the drop zone for "send to root".
			if item.folderId ~= nil then
				library.moveItem(item.id, nil)
			end
		end
	end

	-- Hit-test current cursor position against every known drop target and
	-- update the highlight state. Cheap: a handful of bounding-box checks per
	-- frame, all in widget-relative space.
	local function updateDragHover(mouse: Vector2)
		if not drag or not drag.started then return end

		-- Reset previous frame's highlight; we'll re-set if we find a target.
		if drag.hoveredFolderId then
			local prev = folderRowsByFolderId[drag.hoveredFolderId]
			if prev then pcall(prev.setDragHover, false) end
			drag.hoveredFolderId = nil
		end
		if drag.hoveredBack then
			pcall(function() backBtn.BackgroundColor3 = theme.button end)
			drag.hoveredBack = false
		end

		for folderId, entry in folderRowsByFolderId do
			-- Skip the item's current folder — dropping there is a no-op, and
			-- the lack of highlight is the cue.
			if folderId ~= drag.item.folderId then
				local pos = ui.getLogicalPosition(entry.row, root)
				local size = ui.getLogicalAbsoluteSize(entry.row)
				if mouse.X >= pos.X and mouse.X < pos.X + size.X
					and mouse.Y >= pos.Y and mouse.Y < pos.Y + size.Y
				then
					drag.hoveredFolderId = folderId
					entry.setDragHover(true)
					return
				end
			end
		end

		if backBtn.Visible and drag.item.folderId ~= nil then
			local pos = ui.getLogicalPosition(backBtn, root)
			local size = ui.getLogicalAbsoluteSize(backBtn)
			if mouse.X >= pos.X and mouse.X < pos.X + size.X
				and mouse.Y >= pos.Y and mouse.Y < pos.Y + size.Y
			then
				drag.hoveredBack = true
				backBtn.BackgroundColor3 = theme.selected
			end
		end
	end

	local function beginDrag(item: any)
		endDrag() -- defensive: any leftover state from a weird previous frame.
		drag = {
			item = item,
			ghost = nil,
			startMouse = ui.getMouse(),
			started = false,
			heartbeat = nil,
			hoveredFolderId = nil,
			hoveredBack = false,
		}
		drag.heartbeat = RunService.Heartbeat:Connect(function()
			if not drag then return end
			local mouse = ui.getMouse()
			if not drag.started then
				local dx = mouse.X - drag.startMouse.X
				local dy = mouse.Y - drag.startMouse.Y
				if (dx * dx + dy * dy) < DRAG_THRESHOLD * DRAG_THRESHOLD then
					return -- not yet a drag — could still resolve as a plain click
				end
				drag.started = true
				-- Materialize the ghost only once we've crossed the threshold,
				-- so a normal click on the thumbnail doesn't flash a ghost.
				-- Ghost colors are paint-time reads; it lives for one drag.
				local ghost = Instance.new("Frame")
				ghost.BackgroundColor3 = theme.input
				ghost.BackgroundTransparency = 0.15
				ghost.BorderSizePixel = 0
				ghost.ClipsDescendants = true
				ghost.AnchorPoint = Vector2.new(0.5, 0.5)
				ghost.Size = UDim2.fromOffset(THUMB_SIZE, THUMB_SIZE)
				ghost.ZIndex = 200
				corner(ghost, 2)
				stroke(ghost, theme.link, 2)
				local ghostChecker = Instance.new("ImageLabel")
				ghostChecker.BackgroundTransparency = 1
				ghostChecker.BorderSizePixel = 0
				ghostChecker.ScaleType = Enum.ScaleType.Tile
				ghostChecker.TileSize = UDim2.fromOffset(16, 16)
				local ghostCheckerContent = getCheckerContent()
				if ghostCheckerContent then ghostChecker.ImageContent = ghostCheckerContent end
				ghostChecker.Size = UDim2.new(1, 0, 1, 0)
				ghostChecker.ZIndex = 200
				ghostChecker.Parent = ghost
				local ghostImg = Instance.new("ImageLabel")
				ghostImg.BackgroundTransparency = 1
				ghostImg.ScaleType = Enum.ScaleType.Fit
				ghostImg.Size = UDim2.new(1, -4, 1, -4)
				ghostImg.Position = UDim2.new(0, 2, 0, 2)
				ghostImg.Image = thumbUrl(item.assetId)
				ghostImg.ZIndex = 201
				ghostImg.Parent = ghost
				ghost.Parent = root
				drag.ghost = ghost
			end
			if drag.ghost then
				drag.ghost.Position = UDim2.fromOffset(mouse.X, mouse.Y)
			end
			updateDragHover(mouse)
		end)
	end

	-- Mouse-up finalization. UIS.InputEnded fires reliably over the 3D
	-- viewport even when the press started over the plugin GUI; the slider
	-- in UI.luau relies on the same listener.
	UserInputService.InputEnded:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.MouseButton1 and drag then
			commitDrop()
			endDrag()
		end
	end)

	-- ---------- Folder row -----------------------------------------------

	local function buildFolderRow(folder: any, order: number, itemCount: number)
		-- Single click anywhere on the row opens the folder. The name catcher
		-- inside `makeRenameableName` also routes its single-clicks here, so
		-- clicking the visible text opens too — rename moved to the kebab
		-- menu now that double-click on the name would race with single-
		-- click-to-open.
		local row = Instance.new("TextButton")
		row.AutoButtonColor = false
		row.Text = ""
		row.BorderSizePixel = 0
		row.Size = UDim2.new(1, 0, 0, FOLDER_ROW_HEIGHT)
		row.LayoutOrder = order
		corner(row, 3)
		themedStroke(row, "border")
		row.Parent = scroll

		local hovered = false
		local dragHover = false

		-- All three states read tokens live so a theme flip mid-hover (or the
		-- sweep after one) never strands a stale color.
		local function refreshBg()
			if dragHover then
				row.BackgroundColor3 = theme.selected
			elseif hovered then
				row.BackgroundColor3 = theme.buttonHover
			else
				row.BackgroundColor3 = theme.surface
			end
		end
		-- onTheme paints now AND re-asserts the state-derived color on flips
		-- (a plain Theme.mark can't know about hover/dragHover).
		onTheme(row, refreshBg)

		row.MouseEnter:Connect(function()
			hovered = true
			refreshBg()
		end)
		row.MouseLeave:Connect(function()
			hovered = false
			refreshBg()
		end)

		row.MouseButton1Click:Connect(function()
			navigate(folder.id)
		end)

		local pad = Instance.new("UIPadding")
		pad.PaddingLeft = UDim.new(0, 10)
		pad.PaddingRight = UDim.new(0, 10)
		pad.Parent = row

		-- Folder glyph (image asset kept; only its tint is themed).
		local glyph = Instance.new("ImageLabel")
		glyph.BackgroundTransparency = 1
		glyph.Image = ui.ICONS.folder
		glyph.ScaleType = Enum.ScaleType.Fit
		glyph.Size = UDim2.fromOffset(16, 16)
		glyph.AnchorPoint = Vector2.new(0, 0.5)
		glyph.Position = UDim2.new(0, 0, 0.5, 0)
		onTheme(glyph, function() glyph.ImageColor3 = theme.warning end)
		glyph.Parent = row

		-- The name catcher forwards single clicks to the row's open action
		-- (otherwise it would swallow clicks on the text and the user would
		-- have to aim for the empty space around it). Renaming is reachable
		-- exclusively through the kebab menu (which calls enterEditMode).
		local nameHandle = makeRenameableName(row, {
			text = folder.name,
			font = Enum.Font.SourceSansSemibold,
			textSize = 13,
			size = UDim2.new(1, -130, 1, 0),
			position = UDim2.new(0, 22, 0, 0),
			placeholder = "Folder name",
			getLogicalSize = ui.getLogicalAbsoluteSize,
			onSingleClick = function() navigate(folder.id) end,
			onCommit = function(newName)
				library.renameFolder(folder.id, newName)
			end,
		})

		local countLabel = makeLabel(
			string.format("%d item%s", itemCount, if itemCount == 1 then "" else "s"),
			row,
			{ size = 11, role = "dimText", xAlign = Enum.TextXAlignment.Right }
		)
		countLabel.Size = UDim2.new(0, 70, 1, 0)
		countLabel.Position = UDim2.new(1, -104, 0, 0)
		-- A bare TextLabel doesn't absorb clicks, so the row's MouseButton1Click
		-- still fires when the user clicks over the count text. Good — keeps
		-- the open-on-click affordance broad.

		-- Kebab menu (kit glyph button; hover handled by AutoButtonColor).
		-- Hosts Rename + Delete.
		local kebab = makeGlyphButton("⋯", row, { size = 24, glyphSize = 14, variant = "button" })
		kebab.AnchorPoint = Vector2.new(1, 0.5)
		kebab.Position = UDim2.new(1, 0, 0.5, 0)
		if ui.addTooltip then ui.addTooltip(kebab, "Rename or delete this folder.") end

		kebab.MouseButton1Click:Connect(function()
			openMenu(kebab, {
				{ label = "Rename", onClick = function() nameHandle.enterEditMode() end },
				{
					label = "Delete folder",
					danger = true,
					onClick = function()
						-- Empty folders disappear silently. Non-empty ones prompt
						-- because deleting now removes the icons inside too, and
						-- those represent real upload work.
						if itemCount > 0 then
							openConfirm({
								title = "Delete this folder?",
								body = string.format(
									"\"%s\" has %d icon%s inside. Deleting it removes %s from your library too. Your uploaded images on Roblox are not affected.",
									folder.name,
									itemCount,
									if itemCount == 1 then "" else "s",
									if itemCount == 1 then "it" else "them"
								),
								confirmLabel = "Delete folder and icons",
								onConfirm = function()
									library.deleteFolder(folder.id)
								end,
							})
						else
							library.deleteFolder(folder.id)
						end
					end,
				},
			})
		end)

		-- Register for drag hit-testing AND state-driven repaint. Registration
		-- happens at the end (rather than right after the row is created) so
		-- setDragHover can directly reference the countLabel + kebab created
		-- above. Hiding them while a drop is hovering keeps the blue
		-- highlight clean — their muted text / dark surface clashed against
		-- it. The glyph + name remain so the user can still tell which
		-- folder they're about to drop into.
		folderRowsByFolderId[folder.id] = {
			row = row,
			refresh = refreshBg,
			setDragHover = function(active: boolean)
				dragHover = active
				refreshBg()
				countLabel.Visible = not active
				kebab.Visible = not active
			end,
		}
		if pendingEditFolderId == folder.id then
			pendingEditFolderId = nil
			-- Let the rebuilt row finish joining the scrolling layout before
			-- focusing and selecting its full default name.
			task.defer(nameHandle.enterEditMode)
		end
	end

	-- ---------- Item card -------------------------------------------------

	local function buildItemCard(item: any, order: number, folderPath: string?)
		local card = Instance.new("Frame")
		card.BorderSizePixel = 0
		card.Size = UDim2.new(1, 0, 0, CARD_HEIGHT)
		card.LayoutOrder = order
		Theme.mark(card, "surfaceBg")
		corner(card, 3)
		themedStroke(card, "border")
		card.Parent = scroll

		local pad = Instance.new("UIPadding")
		pad.PaddingTop = UDim.new(0, 8)
		pad.PaddingBottom = UDim.new(0, 8)
		pad.PaddingLeft = UDim.new(0, 8)
		pad.PaddingRight = UDim.new(0, 8)
		pad.Parent = card

		-- Thumbnail wrap. Hosts (a) a tiled checker background so transparent
		-- icons stay legible and (b) the actual icon ImageButton on top.
		-- ImageButton instead of ImageLabel so it can receive MouseButton1
		-- input directly; AutoButtonColor off so we don't get the default
		-- tint on press.
		local thumbWrap = Instance.new("Frame")
		thumbWrap.BorderSizePixel = 0
		thumbWrap.ClipsDescendants = true
		thumbWrap.Size = UDim2.fromOffset(THUMB_SIZE, THUMB_SIZE)
		thumbWrap.Position = UDim2.new(0, 0, 0, 0)
		Theme.mark(thumbWrap, "sunkenBg")
		corner(thumbWrap, 2)
		themedStroke(thumbWrap, "border")
		thumbWrap.Parent = card

		local checkerBg = Instance.new("ImageLabel")
		checkerBg.BackgroundTransparency = 1
		checkerBg.BorderSizePixel = 0
		checkerBg.ScaleType = Enum.ScaleType.Tile
		checkerBg.TileSize = UDim2.fromOffset(16, 16)
		local checkerContent = getCheckerContent()
		if checkerContent then checkerBg.ImageContent = checkerContent end
		checkerBg.Size = UDim2.new(1, 0, 1, 0)
		checkerBg.Parent = thumbWrap

		local thumb = Instance.new("ImageButton")
		thumb.AutoButtonColor = false
		thumb.BackgroundTransparency = 1
		thumb.BorderSizePixel = 0
		thumb.ScaleType = Enum.ScaleType.Fit
		thumb.Size = UDim2.new(1, -4, 1, -4)
		thumb.Position = UDim2.new(0, 2, 0, 2)
		-- Use the rbxthumb:// content URL (see thumbUrl): renders any asset id
		-- (Decal, Image, etc.) consistently, sidestepping the "Decal id won't
		-- resolve in ImageButton.Image" quirk that bit pre-rbxthumb code paths.
		thumb.Image = thumbUrl(item.assetId)
		thumb.Parent = thumbWrap
		if ui.addTooltip then ui.addTooltip(thumb, "Drag this thumbnail onto a folder to move it.") end
		-- MouseButton1Down (rather than InputBegan) is the explicit press
		-- event on a GuiButton; mirrors the slider's startDrag pattern.
		thumb.MouseButton1Down:Connect(function()
			beginDrag(item)
		end)
		-- Extra release listener: covers the case where the user presses and
		-- releases over the same thumbnail without moving (UIS.InputEnded
		-- usually fires too, but layering events here matches how the slider
		-- in UI.luau guards against missed events over the plugin GUI).
		thumb.InputEnded:Connect(function(input)
			if input.UserInputType == Enum.UserInputType.MouseButton1 and drag then
				commitDrop()
				endDrag()
			end
		end)

		-- Middle column: read-only name (double-click to rename), selectable
		-- id box, small date.
		local MID_LEFT = THUMB_SIZE + 12
		local nameHandle = makeRenameableName(card, {
			text = item.name,
			font = Enum.Font.SourceSansSemibold,
			textSize = 13,
			size = UDim2.new(1, -MID_LEFT - ACTION_COL_W - 8, 0, 20),
			position = UDim2.new(0, MID_LEFT, 0, 0),
			placeholder = "Icon name",
			getLogicalSize = ui.getLogicalAbsoluteSize,
			onCommit = function(newName)
				library.renameItem(item.id, newName)
			end,
		})

		local idBox = Instance.new("TextBox")
		idBox.BorderSizePixel = 0
		idBox.Font = Enum.Font.Code
		idBox.TextSize = 12
		idBox.Text = item.assetId
		idBox.ClearTextOnFocus = false
		-- Read-only: selectable (so Ctrl+C still works) but not user-editable.
		idBox.TextEditable = false
		idBox.MultiLine = false
		idBox.TextXAlignment = Enum.TextXAlignment.Left
		idBox.TextTruncate = Enum.TextTruncate.AtEnd
		idBox.Size = UDim2.new(1, -MID_LEFT - ACTION_COL_W - 8, 0, 20)
		idBox.Position = UDim2.new(0, MID_LEFT, 0, 22)
		Theme.mark(idBox, "inputBg")
		onTheme(idBox, function() idBox.TextColor3 = theme.subText end)
		corner(idBox, 2)
		themedStroke(idBox, "inputBorder")
		local idPad = Instance.new("UIPadding")
		idPad.PaddingLeft = UDim.new(0, 6)
		idPad.PaddingRight = UDim.new(0, 6)
		idPad.Parent = idBox
		idBox.Parent = card
		idBox.Focused:Connect(function()
			task.defer(function()
				idBox.CursorPosition = #idBox.Text + 1
				idBox.SelectionStart = 1
			end)
		end)

		local dateText = shortDate(item.createdAt)
		if folderPath then
			-- Root search spans every folder. Make a nested result's location
			-- explicit and clickable so the user can jump straight to its folder.
			local pathBtn = Instance.new("TextButton")
			pathBtn.AutoButtonColor = false
			pathBtn.BackgroundTransparency = 1
			pathBtn.BorderSizePixel = 0
			applyFont(pathBtn)
			pathBtn.TextSize = 11
			pathBtn.TextXAlignment = Enum.TextXAlignment.Left
			pathBtn.TextTruncate = Enum.TextTruncate.AtEnd
			pathBtn.Text = folderPath .. (if dateText ~= "" then "  ·  " .. dateText else "")
			pathBtn.Size = UDim2.new(1, -MID_LEFT - ACTION_COL_W - 8, 0, 14)
			pathBtn.Position = UDim2.new(0, MID_LEFT, 0, 46)
			Theme.mark(pathBtn, "subText")
			pathBtn.Parent = card
			-- Hover swaps to the live link color; leave re-reads subText.
			pathBtn.MouseEnter:Connect(function() pathBtn.TextColor3 = theme.link end)
			pathBtn.MouseLeave:Connect(function() pathBtn.TextColor3 = theme.subText end)
			pathBtn.MouseButton1Click:Connect(function() navigate(item.folderId) end)
			if ui.addTooltip then ui.addTooltip(pathBtn, "Open this icon's folder.") end
		else
			local dateLbl = makeLabel(dateText, card, { size = 11, role = "dimText" })
			dateLbl.Size = UDim2.new(1, -MID_LEFT - ACTION_COL_W - 8, 0, 14)
			dateLbl.Position = UDim2.new(0, MID_LEFT, 0, 46)
		end

		-- Right column: action buttons stacked vertically.
		local actionCol = Instance.new("Frame")
		actionCol.BackgroundTransparency = 1
		actionCol.Size = UDim2.new(0, ACTION_COL_W, 1, 0)
		actionCol.Position = UDim2.new(1, -ACTION_COL_W, 0, 0)
		actionCol.Parent = card

		local actionList = Instance.new("UIListLayout")
		actionList.Padding = UDim.new(0, 4)
		actionList.SortOrder = Enum.SortOrder.LayoutOrder
		actionList.VerticalAlignment = Enum.VerticalAlignment.Center
		actionList.Parent = actionCol

		-- Keep the compact two-row action column: Move is an explicit entry in
		-- the More menu below, and thumbnail drag-and-drop remains the fast path.

		local copyBtn = makeButton("Copy ID", actionCol, { size = 12, height = 22 })
		copyBtn.LayoutOrder = 2
		ui.addButtonIcon(copyBtn, "copy", { size = 11, pad = 6 })
		copyBtn.MouseButton1Click:Connect(function()
			local copied = tryClipboard(item.assetId)
			-- Always reselect for the manual Ctrl+C fallback.
			idBox:CaptureFocus()
			task.defer(function()
				idBox.CursorPosition = #idBox.Text + 1
				idBox.SelectionStart = 1
			end)
			local prev = copyBtn.Text
			copyBtn.Text = if copied then "Copied ✓" else ui.shortcut("C")
			task.delay(1.0, function() copyBtn.Text = prev end)
		end)

		-- Kebab menu (full-width kit button carrying the ⋯ glyph). Holds Move,
		-- Rename + Remove (parallel to the folder row kebab) so users who don't
		-- know the double-click rename trick still have a discoverable path.
		local kebab = makeButton("", actionCol, { size = 14, height = 22 })
		kebab.LayoutOrder = 3
		do
			local dots = ui.makeIcon("kebab", kebab, { size = 12, role = "imageButtonText" })
			dots.AnchorPoint = Vector2.new(0.5, 0.5)
			dots.Position = UDim2.fromScale(0.5, 0.5)
		end

		kebab.MouseButton1Click:Connect(function()
			local entries = {
				{ label = "Rename", onClick = function() nameHandle.enterEditMode() end },
				{ label = "Move to…", onClick = function() openMoveMenu(kebab, item) end },
			}
			-- "Copy Decal ID" only when an older upload stored a Decal wrapper id
			-- distinct from the Image id. New Image uploads have no Decal id and
			-- never see this row.
			if item.decalId then
				table.insert(entries, {
					label = "Copy Decal ID",
					onClick = function()
						-- Same dual-path as the Image ID copy button: best-effort
						-- setclipboard, then swap the visible idBox to the Decal
						-- id with selection so Ctrl+C also works. Restore after
						-- a beat so the row keeps showing the Image id (the
						-- more commonly-used one) by default.
						tryClipboard(item.decalId)
						idBox.Text = item.decalId
						idBox:CaptureFocus()
						task.defer(function()
							idBox.CursorPosition = #idBox.Text + 1
							idBox.SelectionStart = 1
						end)
						task.delay(5, function()
							if idBox and idBox.Parent then
								idBox.Text = item.assetId
							end
						end)
					end,
				})
			end
			table.insert(entries, {
				label = "Remove",
				danger = true,
				onClick = function() library.deleteItem(item.id) end,
			})
			openMenu(kebab, entries)
		end)
	end

	-- ---------- Rebuild ---------------------------------------------------

	rebuild = function()
		closePopup()
		-- A rebuild destroys the row / card that may be the drag source or the
		-- drop target. Easiest to just cancel: commitDrop earlier today would
		-- have already moved the item if the drop was real, and starting over
		-- on the next press is fine.
		endDrag()
		table.clear(folderRowsByFolderId)

		-- Clear previous rows but keep the empty-state label and the layout
		-- meta-instances (UIListLayout / UIPadding are UIBase, not GuiObject).
		for _, child in scroll:GetChildren() do
			if child ~= emptyLabel and child:IsA("GuiObject") then
				child:Destroy()
			end
		end

		local folders = library.getFolders()
		local items = library.getItems()

		-- Resolve current folder; if the user opened a folder that was later
		-- deleted from another widget (or by a future tool), fall back to root.
		local folder = library.getFolder(currentFolderId)
		if currentFolderId ~= nil and not folder then
			currentFolderId = nil
		end

		-- Header state.
		backBtn.Visible = currentFolderId ~= nil
		newFolderBtn.Visible = currentFolderId == nil
		if folder then
			crumb.Text = "Library  ›  " .. folder.name
		else
			crumb.Text = "All icons"
		end

		-- Sort by createdAt descending (newest first). Stable, in-place would
		-- mutate the store; copy first.
		local function sortedCopy(list, key)
			local out = table.clone(list)
			table.sort(out, function(a, b)
				return (a[key] or 0) > (b[key] or 0)
			end)
			return out
		end

		local query = string.lower(searchBox.Text:gsub("^%s+", ""):gsub("%s+$", ""))
		local function matches(value: any): boolean
			return query == "" or string.find(string.lower(tostring(value or "")), query, 1, true) ~= nil
		end
		local visibleFolders = {}
		if currentFolderId == nil then
			for _, f in folders do
				if matches(f.name) then table.insert(visibleFolders, f) end
			end
			visibleFolders = sortedCopy(visibleFolders, "createdAt")
		end
		local visibleItems = {}
		for _, it in items do
			-- At the Library root, an active search spans every folder. With no
			-- query, root still shows only unfiled icons as before.
			local inScope = if currentFolderId ~= nil
				then (it.folderId or nil) == currentFolderId
				else (query ~= "" or it.folderId == nil)
			if inScope and (matches(it.name) or matches(it.assetId)) then
				table.insert(visibleItems, it)
			end
		end
		visibleItems = sortedCopy(visibleItems, "createdAt")

		-- Count items in each folder for the row label (root view only).
		local itemCountsByFolder = {}
		if currentFolderId == nil then
			for _, it in items do
				if it.folderId then
					itemCountsByFolder[it.folderId] = (itemCountsByFolder[it.folderId] or 0) + 1
				end
			end
		end

		local order = 0
		for _, f in visibleFolders do
			order = order + 1
			buildFolderRow(f, order, itemCountsByFolder[f.id] or 0)
		end
		for _, it in visibleItems do
			order = order + 1
			local folderPath = nil
			if query ~= "" and currentFolderId == nil and it.folderId ~= nil then
				local resultFolder = library.getFolder(it.folderId)
				if resultFolder then
					folderPath = "All icons  ›  " .. resultFolder.name
				end
			end
			buildItemCard(it, order, folderPath)
		end

		emptyLabel.Visible = (#visibleFolders == 0 and #visibleItems == 0)
		if query ~= "" then
			emptyLabel.Text = "No matches for \"" .. searchBox.Text .. "\"."
		elseif currentFolderId ~= nil then
			emptyLabel.Text = "This folder is empty.\n\nGo back to All icons, then drag an icon onto this folder or choose Move to… from its More menu."
		else
			emptyLabel.Text = "No icons yet.\n\nUpload one from PixelForge to start your library."
		end
	end

	-- ---------- Wiring ----------------------------------------------------

	backBtn.MouseButton1Click:Connect(function()
		navigate(nil)
	end)

	newFolderBtn.MouseButton1Click:Connect(function()
		local existing = library.getFolders()
		local base = "New folder"
		local name = base
		local n = 1
		-- Avoid duplicate default names so the list stays scannable.
		local function clash(candidate: string): boolean
			for _, f in existing do
				if f.name == candidate then return true end
			end
			return false
		end
		while clash(name) do
			n = n + 1
			name = base .. " " .. n
		end
		local folder = library.addFolder(name)
		-- addFolder notifies subscribers before returning, so that first rebuild
		-- creates the row normally. Rebuild once more with its id marked to enter
		-- the existing inline rename mode immediately.
		pendingEditFolderId = folder.id
		rebuild()
	end)

	-- Debounce typing: rebuild() tears down and recreates every card (and
	-- re-requests every thumbnail), so run it once per typing pause instead of
	-- on every keystroke.
	do
		local pending = 0
		searchBox:GetPropertyChangedSignal("Text"):Connect(function()
			if suppressSearchRebuild then
				suppressSearchRebuild = false
				return
			end
			pending += 1
			local token = pending
			task.delay(0.25, function()
				if token == pending then rebuild() end
			end)
		end)
	end

	library.subscribe(rebuild)
	rebuild()

	return {
		root = root,
		refresh = rebuild,
		setCurrentFolder = function(folderId: number?)
			currentFolderId = folderId
			rebuild()
		end,
	}
end

return LibraryUI
