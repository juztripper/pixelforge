--!nocheck
-- WorkflowEditor: the Capture Workflows editor ("icon recipes" for Batch Export).
--
-- Design rules, learned after the first three-pane version confused testers:
-- everything is ONE story column of cards that expand in place (no separate
-- inspector pane whose context silently changes), every label is a plain
-- sentence (no "target conditions" / "output groups" / "dry run" jargon on
-- the surface), name templates always show a live resolved example, and
-- power features (filters, extra columns, templates, JSON) stay folded until
-- opened. The declarative schema underneath is unchanged; this file is
-- presentation only.
--
-- Rebuild policy (do not regress): TextBox/dropdown/checkbox commits update
-- labels IN PLACE — never rebuildBoard from FocusLost, because the rebuild
-- destroys the control the user is clicking next and eats that click. Only
-- structural actions (add/remove/reorder/expand/import) rebuild, and the
-- scroll position is restored through an AbsoluteCanvasSize settle window.

local Selection = game:GetService("Selection")
local HttpService = game:GetService("HttpService")

local Theme = require(script.Parent.Theme)
local Icons = require(script.Parent.Icons)
local Compiler = require(script.Parent.WorkflowCompiler)

local WorkflowEditor = {}
local makeScroll

-- Studio TextBoxes silently clip around 16k characters. Keep workflow-share
-- chunks well below that limit so even very large workflows round-trip
-- reliably without depending on a non-standard clipboard API.
local TEXT_CHUNK_CHARS = 12000

-- ---------------------------------------------------------------------------
-- Plain-language dictionaries. Internal operator/kind ids never reach the UI.

local OPERATOR_LABELS = {
	equals = "is exactly",
	notEquals = "is not",
	contains = "contains",
	startsWith = "starts with",
	endsWith = "ends with",
	greaterThan = "is more than",
	greaterOrEqual = "is at least",
	lessThan = "is less than",
	lessOrEqual = "is at most",
	exists = "exists",
	has = "has",
}

local TEXT_OPS = {
	{ op = "equals", label = "is exactly" },
	{ op = "notEquals", label = "is not" },
	{ op = "contains", label = "contains" },
	{ op = "startsWith", label = "starts with" },
	{ op = "endsWith", label = "ends with" },
}
-- Class equals/notEquals run through IsA, so they read as "is a".
local CLASS_OPS = {
	{ op = "equals", label = "is a" },
	{ op = "notEquals", label = "is not a" },
	{ op = "contains", label = "contains" },
	{ op = "startsWith", label = "starts with" },
	{ op = "endsWith", label = "ends with" },
}
local NUMBER_OPS = {
	{ op = "equals", label = "is exactly" },
	{ op = "notEquals", label = "is not" },
	{ op = "greaterThan", label = "is more than" },
	{ op = "greaterOrEqual", label = "is at least" },
	{ op = "lessThan", label = "is less than" },
	{ op = "lessOrEqual", label = "is at most" },
}
local ATTRIBUTE_OPS = {
	{ op = "exists", label = "exists (any value)" },
	{ op = "equals", label = "is exactly" },
	{ op = "notEquals", label = "is not" },
	{ op = "greaterThan", label = "is more than" },
	{ op = "greaterOrEqual", label = "is at least" },
	{ op = "lessThan", label = "is less than" },
	{ op = "lessOrEqual", label = "is at most" },
}

local RULE_KIND_TITLES = {
	tag = "Tag",
	name = "Model name",
	class = "Object type",
	attribute = "Attribute",
	descendant = "Contains a child",
	property = "Child property",
}

local ADD_RULE_MENU = {
	{ kind = "tag", label = "It has a tag…" },
	{ kind = "name", label = "Its name…" },
	{ kind = "class", label = "What kind of object it is…" },
	{ kind = "attribute", label = "One of its attributes…" },
	{ kind = "descendant", label = "It contains the child selected in Explorer" },
	{ kind = "property", label = "A property of the child selected in Explorer" },
}

local function describeRule(rule): string
	local opLabel = OPERATOR_LABELS[rule.operator] or rule.operator
	local text
	if rule.kind == "tag" then
		text = if rule.key ~= "" then string.format("Has the tag \"%s\"", rule.key) else "Has a tag (type it below)"
	elseif rule.kind == "name" then
		text = if rule.value ~= "" then string.format("Name %s \"%s\"", opLabel, rule.value) else "Name (fill in below)"
	elseif rule.kind == "class" then
		local classLabel = if rule.operator == "equals" then "Is a"
			elseif rule.operator == "notEquals" then "Is not a"
			else "Object type " .. opLabel
		text = if rule.value ~= "" then string.format("%s \"%s\"", classLabel, rule.value) else "Object type (fill in below)"
	elseif rule.kind == "attribute" then
		if rule.key == "" then
			text = "Attribute (fill in below)"
		elseif rule.operator == "exists" then
			text = string.format("Attribute \"%s\" exists", rule.key)
		else
			text = string.format("Attribute \"%s\" %s \"%s\"", rule.key, opLabel, rule.value)
		end
	elseif rule.kind == "descendant" then
		text = "Contains " .. (rule.selector and rule.selector.displayPath or "…")
	elseif rule.kind == "property" then
		text = string.format("%s.%s %s \"%s\"",
			rule.selector and rule.selector.displayPath or "…", rule.property, opLabel, rule.value)
	else
		text = rule.kind
	end
	return (if rule.negate then "NOT: " else "") .. text
end

-- ---------------------------------------------------------------------------
-- Target resolution: which model a selected part/decal/effect belongs to.
-- Changes and filters are recorded relative to this root, so it must be the
-- model Batch Export queues, never the clicked part itself (a part-as-root
-- records "(target)" and the change silently misses every real model).

-- Workspace and WorldModels are Models too (WorldRoot); they are never targets.
local function isTargetModel(instance): boolean
	return instance:IsA("Model") and not instance:IsA("WorldRoot")
end

-- The outermost Model in the unbroken Model chain above `leaf`, i.e. what
-- Batch's folder expansion queues: Folder > Avatar > Hat > Handle resolves
-- to Avatar, Car > Wheel (Model) > Rim to Car. Non-Model containers inside
-- a model (Accessory, Folder) are walked through until a Model is found.
local function enclosingModel(leaf)
	local found = nil
	local cursor = leaf
	while cursor and cursor ~= game do
		if isTargetModel(cursor) then
			found = cursor
		elseif found then
			break
		end
		cursor = cursor.Parent
	end
	return found
end

local function targetRootFor(leaf, selected)
	-- An explicitly selected Model that contains the leaf wins.
	for _, candidate in selected do
		if isTargetModel(candidate) and (leaf == candidate or leaf:IsDescendantOf(candidate)) then
			return candidate
		end
	end
	local model = enclosingModel(leaf)
	if model then return model end
	-- Loose parts (no Model above) are their own target, as in Batch.
	for _, candidate in selected do
		if candidate:IsA("BasePart") and (leaf == candidate or leaf:IsDescendantOf(candidate)) then
			return candidate
		end
	end
	local cursor, part = leaf, nil
	while cursor and cursor ~= game do
		if cursor:IsA("BasePart") then part = cursor end
		cursor = cursor.Parent
	end
	return part
end

-- ---------------------------------------------------------------------------
-- Live examples: resolved through the COMPILER's own substitute/sanitizeName
-- so "Will be named:" always matches what Batch Export actually produces.

-- Same resolution as recorded changes: a selected UpperTorso names the
-- example after its rig ("Avatar_Red"), not after the part.
local function sampleTargetName(): string
	local selected = Selection:Get()
	for _, instance in selected do
		local root = targetRootFor(instance, selected)
		if root then return root.Name end
	end
	return "MyModel"
end

local function exampleNames(group, sampleName: string): string
	local base = {
		name = sampleName,
		parent = "Models",
		index = 1,
		group = group.name,
		date = os.date("%Y-%m-%d"),
	}
	local out = {}
	if group.kind == "variants" then
		for rowIndex, row in group.rows do
			if rowIndex > 3 then
				table.insert(out, "…")
				break
			end
			local tokens = table.clone(base)
			tokens.variant = row.label
			for _, column in group.columns or {} do
				tokens[column.key] = row.values and row.values[column.key] or ""
			end
			table.insert(out, Compiler.sanitizeName(Compiler.substitute(group.nameTemplate, tokens)))
		end
	else
		base.variant = group.name
		table.insert(out, Compiler.sanitizeName(Compiler.substitute(group.nameTemplate, base)))
	end
	return table.concat(out, "  ·  ")
end

-- True when several variant rows would all resolve to one identical name.
local function variantRowsCollide(group): boolean
	if group.kind ~= "variants" or #group.rows <= 1 then return false end
	if group.nameTemplate:find("{variant}", 1, true) then return false end
	for _, column in group.columns or {} do
		if group.nameTemplate:find("{" .. column.key .. "}", 1, true) then return false end
	end
	return true
end

local function outputCountText(group): string
	if group.kind == "variants" then
		local count = #group.rows
		return string.format("makes %d icon%s per model", count, if count == 1 then "" else "s")
	end
	return "makes 1 icon per model"
end

-- Segmented control whose display labels map to internal values, so a label
-- reword can never silently break the value comparison.
local function makeMappedSegmented(ui, parent, entries, currentValue, onCommit)
	local labels, byLabel, currentLabel = {}, {}, nil
	for _, entry in entries do
		table.insert(labels, entry.label)
		byLabel[entry.label] = entry.value
		if entry.value == currentValue then currentLabel = entry.label end
	end
	return ui.makeSegmented(parent, {
		options = labels, default = currentLabel or labels[1],
		onChange = function(label) onCommit(byLabel[label]) end,
	})
end

-- ---------------------------------------------------------------------------
-- Preview (dry-run) surface: what WILL happen, in rows a person can read.

local function dryRunChangeSummary(job): string
	if not job.changes or #job.changes == 0 then return "Captured as-is — nothing changed on the model" end
	local parts = {}
	for index, change in job.changes do
		if index > 3 then table.insert(parts, "+" .. tostring(#job.changes - 3) .. " more"); break end
		table.insert(parts, string.format("%s.%s → %s",
			change.selector.displayPath, change.property, tostring(change.displayValue)))
	end
	return table.concat(parts, " · ")
end

local function buildDryRunSurface(c, callbacks)
	if c.dryRunFrame then c.dryRunFrame:Destroy(); c.dryRunFrame = nil end
	local plan = c.dryPlan
	if not plan or not c.root then return end
	local ui = c.ui
	local frame = Instance.new("Frame")
	frame.Position = UDim2.fromOffset(0, 48); frame.Size = UDim2.new(1, 0, 1, -48)
	frame.BorderSizePixel = 0; frame.ZIndex = 50; Theme.mark(frame, "mainBg"); frame.Parent = c.root
	c.dryRunFrame = frame

	local toolbar = Instance.new("Frame")
	toolbar.Size = UDim2.new(1, 0, 0, 48); toolbar.BorderSizePixel = 0; toolbar.ZIndex = 51
	Theme.mark(toolbar, "headerBg"); toolbar.Parent = frame
	local back = ui.makeButton("‹ Back to editing", toolbar, { width = 124, height = 28 })
	back.Position = UDim2.fromOffset(10, 10); back.ZIndex = 52
	local summary = ui.makeLabel(string.format("Will make %d icon%s · %d model%s skipped · about %.1f MB",
		#plan.jobs, if #plan.jobs == 1 then "" else "s",
		#plan.skipped, if #plan.skipped == 1 then "" else "s",
		plan.totalBytes / 1048576), toolbar, { size = 12, weight = Enum.FontWeight.SemiBold })
	summary.Position = UDim2.fromOffset(146, 0); summary.Size = UDim2.new(1, -490, 1, 0); summary.ZIndex = 52
	local capture = ui.makeButton("Continue to Batch Export", toolbar, { width = 178, height = 28, variant = "primary" })
	capture.AnchorPoint = Vector2.new(1, 0); capture.Position = UDim2.new(1, -10, 0, 10); capture.ZIndex = 52
	local canCapture = not plan.blocking and #plan.jobs > 0 and callbacks.capture ~= nil
	capture.Active = canCapture; capture.AutoButtonColor = canCapture; capture.TextTransparency = if canCapture then 0 else 0.45

	-- Entries are derived once; filter/search/grouping only re-render rows so
	-- the search box (and keyboard focus) survives refinement.
	local entries = {}
	local groupNames = {}
	for _, group in plan.workflow and plan.workflow.groups or {} do groupNames[group.id] = group.name end
	for _, job in plan.jobs do
		table.insert(entries, {
			status = "Ready", source = job.source, name = job.name, groupId = job.groupId,
			group = job.groupLabel, preset = job.presetName,
			detail = dryRunChangeSummary(job), dimensions = string.format("%d×%d", job.width, job.height),
		})
	end
	for _, skipped in plan.skipped do
		table.insert(entries, {
			status = "Skipped", source = skipped.source, name = skipped.name or skipped.source.Name,
			groupId = skipped.groupId, editTarget = skipped.groupId == nil,
			group = skipped.groupLabel or "Model filters", detail = skipped.reason,
		})
	end
	for _, diagnostic in plan.diagnostics do
		table.insert(entries, {
			status = diagnostic.severity == "error" and "Error" or "Warning",
			source = diagnostic.source, name = diagnostic.source and diagnostic.source.Name or "Workflow",
			groupId = diagnostic.groupId, group = diagnostic.groupId and (groupNames[diagnostic.groupId] or "Step") or "Workflow",
			detail = diagnostic.message,
		})
	end

	local scroll = makeScroll(frame, UDim2.fromOffset(0, 96), UDim2.new(1, 0, 1, -96))
	scroll.ZIndex = 51

	local function renderRows()
		scroll:ClearAllChildren()
		ui.padding(scroll, 10); ui.vlist(scroll, 6)
		local wanted = c.dryFilter or "All"
		local query = string.lower(c.drySearch or "")
		local filtered = {}
		for _, entry in entries do
			local statusMatch = wanted == "All" or wanted == entry.status
				or (wanted == "Warnings" and entry.status == "Warning") or (wanted == "Errors" and entry.status == "Error")
			local haystack = string.lower(table.concat({ entry.name or "", entry.group or "", entry.detail or "", entry.preset or "" }, " "))
			if statusMatch and (query == "" or haystack:find(query, 1, true)) then table.insert(filtered, entry) end
		end
		table.sort(filtered, function(a, b)
			local aKey = if c.dryGrouping == "Group" then (a.group or "") else (a.source and a.source.Name or a.name)
			local bKey = if c.dryGrouping == "Group" then (b.group or "") else (b.source and b.source.Name or b.name)
			if aKey == bKey then return (a.name or "") < (b.name or "") end
			return aKey < bKey
		end)
		local lastGroup = nil
		local order = 0
		for _, entry in filtered do
			local groupKey = if c.dryGrouping == "Group" then (entry.group or "Workflow")
				else (entry.source and entry.source.Name or "Workflow")
			if groupKey ~= lastGroup then
				lastGroup = groupKey; order += 1
				local heading = ui.makeLabel(string.upper(groupKey), scroll, { size = 10, role = "dimText", height = 20 })
				heading.LayoutOrder = order
			end
			order += 1
			local row = Instance.new("Frame")
			row.Size = UDim2.new(1, 0, 0, 62); row.BorderSizePixel = 0; row.LayoutOrder = order
			Theme.mark(row, "surfaceBg"); ui.corner(row, 3); ui.themedStroke(row, "border"); row.Parent = scroll
			local role = if entry.status == "Error" then "errorText" elseif entry.status == "Warning" or entry.status == "Skipped" then "warningText" else "successText"
			local status = ui.makePill(row); status.label.Position = UDim2.fromOffset(8, 8); status.label.AnchorPoint = Vector2.zero
			status.setState(if entry.status == "Error" then "error" elseif entry.status == "Ready" then "success" else "warning", entry.status)
			local name = ui.makeLabel(entry.name, row, { size = 12, weight = Enum.FontWeight.SemiBold })
			name.Position = UDim2.fromOffset(92, 4); name.Size = UDim2.new(1, -310, 0, 24); name.TextTruncate = Enum.TextTruncate.AtEnd
			local meta = ui.makeLabel(table.concat({ entry.group or "", entry.preset or "", entry.dimensions or "" }, " · "), row, { size = 10, role = "dimText" })
			meta.Position = UDim2.fromOffset(92, 23); meta.Size = UDim2.new(1, -310, 0, 15); meta.TextTruncate = Enum.TextTruncate.AtEnd
			local detail = ui.makeLabel(entry.detail or "", row, { size = 10, role = role })
			detail.Position = UDim2.fromOffset(92, 40); detail.Size = UDim2.new(1, -310, 0, 16); detail.TextTruncate = Enum.TextTruncate.AtEnd
			if entry.source and entry.source.Parent then
				local select = ui.makeButton("Select", row, { width = 62, height = 24, size = 11 })
				select.AnchorPoint = Vector2.new(1, 0.5); select.Position = UDim2.new(1, -104, 0.5, 0)
				select.MouseButton1Click:Connect(function() Selection:Set({ entry.source }) end)
			end
			if entry.groupId or entry.editTarget then
				local edit = ui.makeButton(if entry.groupId then "Edit step" else "Edit filters", row, { width = 94, height = 24, size = 11 })
				edit.AnchorPoint = Vector2.new(1, 0.5); edit.Position = UDim2.new(1, -6, 0.5, 0)
				edit.MouseButton1Click:Connect(function()
					if entry.groupId then callbacks.editGroup(entry.groupId) else callbacks.editTarget() end
				end)
			end
		end
		if #filtered == 0 then
			local empty = ui.makeLabel("Nothing matches these filters.", scroll, { size = 12, role = "dimText", height = 40 })
			empty.LayoutOrder = 1; empty.TextXAlignment = Enum.TextXAlignment.Center
		end
		-- The dry-run surface is an overlay at ZIndex 50. Roblox GuiObjects do
		-- not inherit their parent's ZIndex, so newly built rows otherwise remain
		-- at the default layer and render behind the overlay's background. The
		-- scrollbar was visible (it belongs to the raised ScrollingFrame), while
		-- every result and even the empty-state label appeared blank.
		for _, child in scroll:GetChildren() do
			if child:IsA("GuiObject") then child.ZIndex = 52 end
			for _, descendant in child:GetDescendants() do
				if descendant:IsA("GuiObject") then descendant.ZIndex = 52 end
			end
		end
	end

	local controls = Instance.new("Frame")
	controls.Position = UDim2.fromOffset(10, 58); controls.Size = UDim2.new(1, -20, 0, 30)
	controls.BackgroundTransparency = 1; controls.ZIndex = 51; controls.Parent = frame
	local search = ui.makeTextBox(c.drySearch or "", controls, { width = 220, height = 28, placeholder = "Search…" })
	search.ZIndex = 52
	local filter = ui.makeSegmented(controls, {
		options = { "All", "Ready", "Skipped", "Warnings", "Errors" }, default = c.dryFilter or "All",
		onChange = function(value) c.dryFilter = value; renderRows() end,
	})
	filter.frame.Position = UDim2.fromOffset(230, 2); filter.frame.Size = UDim2.new(1, -420, 0, 26); filter.frame.ZIndex = 52
	local grouping = makeMappedSegmented(ui, controls, {
		{ value = "Target", label = "By model" },
		{ value = "Group", label = "By step" },
	}, c.dryGrouping or "Target", function(value)
		c.dryGrouping = value; renderRows()
	end)
	grouping.frame.AnchorPoint = Vector2.new(1, 0); grouping.frame.Position = UDim2.new(1, 0, 0, 2)
	grouping.frame.Size = UDim2.fromOffset(180, 26); grouping.frame.ZIndex = 52
	search.FocusLost:Connect(function()
		c.drySearch = search.Text; renderRows()
	end)

	renderRows()
	back.MouseButton1Click:Connect(callbacks.close)
	capture.MouseButton1Click:Connect(function() if canCapture then callbacks.capture() end end)
end

-- ---------------------------------------------------------------------------
-- Modals: one shared shade+card shell.

local function openModalShell(c, opts)
	if c.modalFrame then c.modalFrame:Destroy() end
	local shade = Instance.new("Frame")
	shade.Size = UDim2.fromScale(1, 1); shade.BorderSizePixel = 0; shade.BackgroundColor3 = Color3.new()
	shade.BackgroundTransparency = 0.25; shade.ZIndex = 100; shade.Parent = c.root; c.modalFrame = shade
	local card = Instance.new("Frame")
	card.AnchorPoint = Vector2.new(0.5, 0.5); card.Position = UDim2.fromScale(0.5, 0.5)
	card.Size = opts.size; card.BorderSizePixel = 0; card.ZIndex = 101
	Theme.mark(card, "surfaceBg"); c.ui.corner(card, 5); c.ui.themedStroke(card, "border"); card.Parent = shade
	local title = c.ui.makeLabel(opts.title, card, { size = opts.titleSize or 15, weight = Enum.FontWeight.Bold })
	title.Position = UDim2.fromOffset(14, 8); title.Size = UDim2.new(1, -28, 0, 26); title.ZIndex = 102
	local function close()
		if shade.Parent then shade:Destroy() end
		if c.modalFrame == shade then c.modalFrame = nil end
	end
	return card, close
end

local function showTextModal(c, opts)
	local card, close = openModalShell(c, { title = opts.title, size = UDim2.new(0.72, 0, 0.72, 0) })
	local hint = c.ui.makeLabel(opts.hint or "", card, { size = 11, role = "subText", wrap = true })
	hint.Position = UDim2.fromOffset(14, 36); hint.Size = UDim2.new(1, -28, 0, 34); hint.ZIndex = 102
	local box = c.ui.makeTextBox(opts.text or "", card, { fullWidth = true, height = 100, textSize = 12 })
	box.Position = UDim2.fromOffset(14, 74); box.Size = UDim2.new(1, -28, 1, -124); box.ZIndex = 102
	box.MultiLine = true; box.TextWrapped = false; box.TextYAlignment = Enum.TextYAlignment.Top
	box.ClearTextOnFocus = false; box.TextEditable = opts.readOnly ~= true
	local cancel = c.ui.makeButton("Close", card, { width = 82, height = 28 })
	cancel.AnchorPoint = Vector2.new(1, 1); cancel.Position = UDim2.new(1, -14, 1, -12); cancel.ZIndex = 102
	local action = c.ui.makeButton(opts.actionLabel or "Apply", card, { width = 126, height = 28, variant = "primary" })
	action.AnchorPoint = Vector2.new(1, 1); action.Position = UDim2.new(1, -102, 1, -12); action.ZIndex = 102
	cancel.MouseButton1Click:Connect(close)
	action.MouseButton1Click:Connect(function() if opts.onAction then opts.onAction(box.Text, box, close) end end)
	if opts.focus then task.defer(function() if box.Parent then box:CaptureFocus() end end) end
	return box
end

local function selectTextBox(box)
	box.TextEditable = true
	box:CaptureFocus()
	box.CursorPosition = #box.Text + 1
	box.SelectionStart = 1
end

local function setModalStatus(c, text, isError)
	if not c.statusLabel then return end
	c.statusLabel.Text = text or ""
	Theme.mark(c.statusLabel, if isError then "errorText" else "subText")
end

-- Export JSON in independently copyable pieces. `setclipboard` is not part
-- of the normal Studio plugin API, so the selectable TextBox fallback must
-- also be safe for payloads larger than one TextBox can hold.
local function showChunkedTextModal(c, title, text)
	local card, close = openModalShell(c, { title = title, size = UDim2.new(0.72, 0, 0.72, 0) })
	local chunks = {}
	for start = 1, #text, TEXT_CHUNK_CHARS do
		table.insert(chunks, text:sub(start, start + TEXT_CHUNK_CHARS - 1))
	end
	if #chunks == 0 then chunks[1] = "" end
	local hint = c.ui.makeLabel(
		if #chunks == 1
			then "Copy the text below. Paste it into Import in one part."
			else string.format("This workflow is split into %d parts so Studio cannot truncate it. Copy and paste the parts in order into Import.", #chunks),
		card, { size = 11, role = "subText", wrap = true })
	hint.Position = UDim2.fromOffset(14, 36); hint.Size = UDim2.new(1, -28, 0, 34); hint.ZIndex = 102
	local scroll = makeScroll(card, UDim2.fromOffset(14, 74), UDim2.new(1, -28, 1, -124))
	scroll.ZIndex = 102
	c.ui.padding(scroll, 0, 0, 8, 0); c.ui.vlist(scroll, 8)
	for index, chunk in chunks do
		local holder = Instance.new("Frame")
		holder.BackgroundTransparency = 1; holder.Size = UDim2.new(1, 0, 0, 92); holder.LayoutOrder = index; holder.ZIndex = 103; holder.Parent = scroll
		local label = c.ui.makeLabel(string.format("PART %d OF %d", index, #chunks), holder, { size = 10, role = "dimText" })
		label.Size = UDim2.new(1, -104, 0, 18); label.ZIndex = 104
		local box = c.ui.makeTextBox(chunk, holder, { fullWidth = true, height = 64, textSize = 12 })
		box.Position = UDim2.fromOffset(0, 22); box.Size = UDim2.new(1, 0, 0, 64); box.ZIndex = 104
		box.MultiLine = true; box.TextWrapped = false; box.TextYAlignment = Enum.TextYAlignment.Top
		box.ClearTextOnFocus = false; box.TextEditable = false
		local copy = c.ui.makeButton("Copy part", holder, { width = 92, height = 20, size = 10 })
		copy.AnchorPoint = Vector2.new(1, 0); copy.Position = UDim2.new(1, 0, 0, 0); copy.ZIndex = 104
		copy.MouseButton1Click:Connect(function()
			local copied = setclipboard and pcall(setclipboard, chunk)
			if copied then setModalStatus(c, "Copied part " .. tostring(index) .. ".")
			else selectTextBox(box); setModalStatus(c, "Part selected — press " .. c.ui.shortcut("C") .. ".") end
		end)
	end
	local closeButton = c.ui.makeButton("Close", card, { width = 82, height = 28 })
	closeButton.AnchorPoint = Vector2.new(1, 1); closeButton.Position = UDim2.new(1, -14, 1, -12); closeButton.ZIndex = 104
	closeButton.MouseButton1Click:Connect(close)
	if #chunks > 1 and setclipboard then
		local copyAll = c.ui.makeButton("Copy all", card, { width = 92, height = 28, variant = "primary" })
		copyAll.AnchorPoint = Vector2.new(1, 1); copyAll.Position = UDim2.new(1, -104, 1, -12); copyAll.ZIndex = 104
		copyAll.MouseButton1Click:Connect(function()
			if pcall(setclipboard, text) then setModalStatus(c, "Workflow text copied.")
			else setModalStatus(c, "Could not access the clipboard — copy each part instead.", true) end
		end)
	end
end

-- Import has the reciprocal multi-part surface. Empty parts are harmless;
-- a missing or out-of-order part naturally fails JSON validation instead of
-- producing a silently shortened workflow.
local function showChunkedImportModal(c, opts)
	local card, close = openModalShell(c, { title = opts.title, size = UDim2.new(0.72, 0, 0.72, 0) })
	local hint = c.ui.makeLabel(opts.hint or "", card, { size = 11, role = "subText", wrap = true })
	hint.Position = UDim2.fromOffset(14, 36); hint.Size = UDim2.new(1, -28, 0, 34); hint.ZIndex = 102
	local scroll = makeScroll(card, UDim2.fromOffset(14, 74), UDim2.new(1, -28, 1, -164))
	scroll.ZIndex = 102
	c.ui.padding(scroll, 0, 0, 8, 0); c.ui.vlist(scroll, 8)
	local boxes = {}
	local function addPart()
		local index = #boxes + 1
		local holder = Instance.new("Frame")
		holder.BackgroundTransparency = 1; holder.Size = UDim2.new(1, 0, 0, 92); holder.LayoutOrder = index; holder.ZIndex = 103; holder.Parent = scroll
		local label = c.ui.makeLabel(string.format("PART %d (up to %d characters)", index, TEXT_CHUNK_CHARS), holder, { size = 10, role = "dimText" })
		label.Size = UDim2.new(1, 0, 0, 18); label.ZIndex = 104
		local box = c.ui.makeTextBox("", holder, { fullWidth = true, height = 64, textSize = 12, placeholder = "Paste this part here" })
		box.Position = UDim2.fromOffset(0, 22); box.Size = UDim2.new(1, 0, 0, 64); box.ZIndex = 104
		box.MultiLine = true; box.TextWrapped = false; box.TextYAlignment = Enum.TextYAlignment.Top; box.ClearTextOnFocus = false
		table.insert(boxes, box)
		return box
	end
	local first = addPart()
	local add = c.ui.makeButton("+ Add next part", card, { width = 122, height = 28 })
	add.AnchorPoint = Vector2.new(0, 1); add.Position = UDim2.new(0, 14, 1, -12); add.ZIndex = 104
	add.MouseButton1Click:Connect(function()
		local box = addPart()
		task.defer(function() if box.Parent then box:CaptureFocus() end end)
	end)
	local cancel = c.ui.makeButton("Close", card, { width = 82, height = 28 })
	cancel.AnchorPoint = Vector2.new(1, 1); cancel.Position = UDim2.new(1, -14, 1, -12); cancel.ZIndex = 104
	cancel.MouseButton1Click:Connect(close)
	local action = c.ui.makeButton(opts.actionLabel or "Import", card, { width = 100, height = 28, variant = "primary" })
	action.AnchorPoint = Vector2.new(1, 1); action.Position = UDim2.new(1, -104, 1, -12); action.ZIndex = 104
	action.MouseButton1Click:Connect(function()
		local parts = {}
		for index, box in boxes do
			if #box.Text > TEXT_CHUNK_CHARS then
				setModalStatus(c, string.format("Part %d is too large. Split it into pieces of %d characters or fewer.", index, TEXT_CHUNK_CHARS), true)
				return
			end
			table.insert(parts, box.Text)
		end
		if opts.onAction then opts.onAction(table.concat(parts), close) end
	end)
	task.defer(function() if first.Parent then first:CaptureFocus() end end)
end

-- Small yes/no card for destructive choices (delete, discard unsaved edits).
local function showConfirmModal(c, opts)
	local card, close = openModalShell(c, { title = opts.title, size = UDim2.fromOffset(380, 150), titleSize = 14 })
	local body = c.ui.makeLabel(opts.body or "", card, { size = 12, role = "subText", wrap = true })
	body.Position = UDim2.fromOffset(14, 36); body.Size = UDim2.new(1, -28, 0, 66); body.ZIndex = 102
	local cancel = c.ui.makeButton(opts.cancelLabel or "Cancel", card, { width = 96, height = 28 })
	cancel.AnchorPoint = Vector2.new(1, 1); cancel.Position = UDim2.new(1, -14, 1, -12); cancel.ZIndex = 102
	cancel.MouseButton1Click:Connect(close)
	local confirm = c.ui.makeButton(opts.confirmLabel or "Confirm", card, { width = 150, height = 28, variant = "danger" })
	confirm.AnchorPoint = Vector2.new(1, 1); confirm.Position = UDim2.new(1, -116, 1, -12); confirm.ZIndex = 102
	confirm.MouseButton1Click:Connect(function()
		close()
		if opts.onConfirm then opts.onConfirm() end
	end)
end

makeScroll = function(parent, position, size)
	local scroll = Instance.new("ScrollingFrame")
	scroll.BackgroundTransparency = 1
	scroll.BorderSizePixel = 0
	scroll.Position = position
	scroll.Size = size
	scroll.ScrollBarThickness = 6
	scroll.AutomaticCanvasSize = Enum.AutomaticSize.Y
	scroll.CanvasSize = UDim2.new()
	scroll.Parent = parent
	return scroll
end

-- Share/export payload: strip every GUID id. Schema.sanitize regenerates them
-- on import, and the ids are the bulk of the JSON (a Roblox TextBox clips
-- around ~16k characters, so smaller payloads survive the round trip).
local function stripIdsForShare(workflow)
	workflow.id = nil
	for _, rule in workflow.targetCondition and workflow.targetCondition.rules or {} do rule.id = nil end
	for _, group in workflow.groups do
		group.id = nil
		for _, change in group.changes or {} do change.id = nil end
		for _, column in group.columns or {} do column.id = nil end
		for _, row in group.rows or {} do row.id = nil end
		for _, rule in group.condition and group.condition.rules or {} do rule.id = nil end
	end
	return workflow
end

-- ---------------------------------------------------------------------------

function WorkflowEditor.create(deps)
	local widget = deps.widget
	local UIModule = deps.UIModule
	local Schema = deps.Schema
	local store = deps.store
	local getPresetNames = deps.getPresetNames
	local getPresetSnapshot = deps.getPresetSnapshot
	local compile = deps.compile

	local c = {
		built = false,
		ui = nil,
		root = nil,
		listScroll = nil,
		boardScroll = nil,
		statusLabel = nil,
		dirtyPill = nil,
		draft = nil,
		-- Which card is open in place: nil, "models", or a group id.
		expandedId = nil,
		expandedCard = nil,
		scrollToExpanded = false,
		canvasEpoch = 0,
		-- Collapsible sub-panels keep their open state across rebuilds
		-- (keyed by group id; reset when switching workflows).
		advancedOpen = {},
		columnsOpen = {},
		dirty = false,
		sampleName = "MyModel",
		dryPlan = nil,
		dryRunFrame = nil,
		dryFilter = "All",
		dryGrouping = "Target",
		drySearch = "",
	}

	local rebuildAll, rebuildList, rebuildBoard
	local closeDryRun

	local function setStatus(text, isError)
		if not c.statusLabel then return end
		c.statusLabel.Text = text or ""
		Theme.mark(c.statusLabel, if isError then "errorText" else "subText")
	end

	local function setDirty(value)
		c.dirty = value == true
		if c.dirtyPill then
			c.dirtyPill.setState(if c.dirty then "warning" else "success", if c.dirty then "Unsaved changes" else "Saved")
		end
	end

	local function selectWorkflow(workflow)
		if closeDryRun then closeDryRun() end
		c.draft = Schema.deepCopy(workflow)
		c.expandedId = nil
		c.advancedOpen = {}
		c.columnsOpen = {}
		setDirty(false)
		rebuildAll()
	end

	-- Example starter shown to first-time users: a real two-step recipe
	-- teaches the model faster than an empty board.
	local function starterWorkflow()
		local workflow = Schema.defaultWorkflow("Example workflow")
		local variants = Schema.defaultGroup("variants")
		variants.name = "Color variants"
		variants.rows = {}
		for _, label in { "Red", "Blue", "Gold" } do
			table.insert(variants.rows, {
				id = Schema.newId("row"), label = label, value = "", values = { value = "" },
			})
		end
		table.insert(workflow.groups, variants)
		return workflow
	end

	-- Switching drafts silently would eat unsaved edits; always ask first.
	-- opts.markDirty/opts.status apply only if the switch really happens.
	local function requestSelectWorkflow(workflow, opts)
		local function apply()
			selectWorkflow(workflow)
			if opts and opts.markDirty then setDirty(true) end
			if opts and opts.status then setStatus(opts.status) end
		end
		if c.dirty and c.draft then
			showConfirmModal(c, {
				title = "Discard unsaved changes?",
				body = string.format("\"%s\" has changes that are not saved yet. Switch anyway and lose them?", c.draft.name),
				confirmLabel = "Discard changes",
				cancelLabel = "Keep editing",
				onConfirm = apply,
			})
			return
		end
		apply()
	end

	local function freshenGroup(rawGroup)
		local group = Schema.deepCopy(rawGroup)
		group.id = Schema.newId("group")
		for _, change in group.changes or {} do change.id = Schema.newId("change") end
		for _, column in group.columns or {} do column.id = Schema.newId("column") end
		for _, row in group.rows or {} do row.id = Schema.newId("row") end
		for _, rule in group.condition and group.condition.rules or {} do rule.id = Schema.newId("rule") end
		return group
	end

	local function duplicateCurrentWorkflow()
		if not c.draft then return end
		local copy = Schema.deepCopy(c.draft)
		copy.id = Schema.newId("workflow"); copy.name = copy.name .. " copy"
		for index, group in copy.groups do copy.groups[index] = freshenGroup(group) end
		for _, rule in copy.targetCondition and copy.targetCondition.rules or {} do rule.id = Schema.newId("rule") end
		selectWorkflow(copy); setDirty(true)
		setStatus("This is a copy — rename it, then press Save.")
	end

	local function commitDraft(): boolean
		if not c.draft then return false end
		if getPresetSnapshot then
			for _, group in c.draft.groups do
				local snapshot = getPresetSnapshot(group.presetName)
				if snapshot then group.presetSnapshot = Schema.deepCopy(snapshot) end
			end
		end
		local clean = Schema.sanitize(c.draft)
		local ok, err = store.save(clean)
		if not ok then setStatus("Could not save: " .. tostring(err), true); return false end
		c.draft = Schema.deepCopy(clean)
		setDirty(false)
		if deps.onSaved then deps.onSaved(clean) end
		-- Remount the board on the fresh draft copy: controls built against the
		-- pre-save tables would otherwise write edits into orphaned tables.
		rebuildAll()
		setStatus("Saved. Batch Export now uses the updated \"" .. clean.name .. "\".")
		return true
	end

	local function deleteCurrentWorkflow()
		local ok, err = store.remove(c.draft.id)
		if not ok then setStatus("Could not delete: " .. tostring(err), true); return end
		local nextWorkflow = store.list()[1]
		if nextWorkflow then
			selectWorkflow(nextWorkflow)
		else
			selectWorkflow(starterWorkflow())
			setDirty(true)
		end
		setStatus("Workflow deleted.")
	end

	local function exportWorkflowJson()
		local clean = stripIdsForShare(Schema.sanitize(c.draft))
		local ok, encoded = pcall(HttpService.JSONEncode, HttpService, clean)
		if not ok then setStatus("Could not export: " .. tostring(encoded), true); return end
		showChunkedTextModal(c, "Share this workflow", encoded)
	end

	local function importWorkflowJson()
		showChunkedImportModal(c, {
			title = "Import a workflow",
			hint = "Paste workflow text that was exported from PixelForge. If the export has several parts, click Add next part and paste each one in order. It is checked and cleaned on the way in — only plain settings survive, never code.",
			actionLabel = "Import",
			onAction = function(text, close)
				local ok, decoded = pcall(HttpService.JSONDecode, HttpService, text)
				local clean = ok and Schema.sanitize(decoded) or nil
				if not clean then
					setStatus("That text is not a complete PixelForge workflow. Check that every exported part was pasted, in order.", true)
					return
				end
				clean.id = Schema.newId("workflow"); clean.name = clean.name .. " imported"
				for index, group in clean.groups do clean.groups[index] = freshenGroup(group) end
				close()
				requestSelectWorkflow(clean, {
					markDirty = true, status = "Imported. Look it over, then press Save.",
				})
			end,
		})
	end

	local function pasteVariantMatrix(group)
		showTextModal(c, {
			title = "Paste variants from a spreadsheet", text = "", focus = true,
			hint = "Copy cells in Excel or Google Sheets and paste them here. First row = headers, first column = variant names. This replaces the current rows.",
			actionLabel = "Replace rows",
			onAction = function(text, _, close)
				local lines = text:gsub("\r\n", "\n"):gsub("\r", "\n"):split("\n")
				while #lines > 0 and lines[#lines]:match("^%s*$") do table.remove(lines) end
				if #lines < 2 then setStatus("Paste a header row and at least one data row.", true); return end
				local delimiter = lines[1]:find("\t", 1, true) and "\t" or ","
				local headers = lines[1]:split(delimiter)
				if #headers < 2 then setStatus("The paste needs a variant-name column and at least one value column.", true); return end
				local columns, seen = {}, {}
				local existingKeys = {}
				for _, existing in group.columns do existingKeys[string.lower(existing.label)] = existing.key end
				for index = 2, math.min(#headers, Schema.MAX_VARIANT_COLUMNS + 1) do
					local label = headers[index]:gsub("^%s+", ""):gsub("%s+$", "")
					local key = existingKeys[string.lower(label)] or label:gsub("[^%w_]", "_"):gsub("^%d", "_%0")
					key = key:sub(1, 1):lower() .. key:sub(2)
					if key == "" then key = "field" .. tostring(index - 1) end
					local suffix, base = 1, key
					while not Schema.isVariantColumnKeyValid(key, columns) or seen[key] do suffix += 1; key = base .. tostring(suffix) end
					seen[key] = true; table.insert(columns, { id = Schema.newId("column"), key = key, label = label ~= "" and label or key })
				end
				local rows = {}
				for lineIndex = 2, #lines do
					local cells = lines[lineIndex]:split(delimiter)
					if #cells > 0 and not lines[lineIndex]:match("^%s*$") then
						local values = {}
						for columnIndex, column in columns do values[column.key] = cells[columnIndex + 1] or "" end
						table.insert(rows, { id = Schema.newId("row"), label = cells[1] ~= "" and cells[1] or ("Variant " .. tostring(lineIndex - 1)), value = values.value or "", values = values })
					end
				end
				if #rows == 0 then setStatus("The paste has no data rows.", true); return end
				group.columns = columns; group.rows = rows; setDirty(true); close(); rebuildBoard()
				setStatus(string.format("Imported %d variant%s.", #rows, if #rows == 1 then "" else "s"))
			end,
		})
	end

	local function addGroup(kind)
		if not c.draft then return end
		local group = Schema.defaultGroup(kind)
		table.insert(c.draft.groups, group)
		c.expandedId = group.id
		c.scrollToExpanded = true
		setDirty(true)
		rebuildBoard()
	end

	local function moveGroup(groupId, delta)
		if not c.draft then return end
		for index, group in c.draft.groups do
			if group.id == groupId then
				local nextIndex = math.clamp(index + delta, 1, #c.draft.groups)
				if nextIndex ~= index then
					table.remove(c.draft.groups, index)
					table.insert(c.draft.groups, nextIndex, group)
					setDirty(true); rebuildBoard()
				end
				return
			end
		end
	end

	local function deleteGroup(groupId)
		if not c.draft then return end
		for index, group in c.draft.groups do
			if group.id == groupId then table.remove(c.draft.groups, index); break end
		end
		if c.expandedId == groupId then c.expandedId = nil end
		setDirty(true); rebuildBoard()
	end

	local function selectionForSelector(requireProperties: boolean?): (any?, any?, string?)
		local selected = Selection:Get()
		if #selected == 0 then return nil, nil, "First click something in Explorer — the part, decal, or effect inside one of your models." end
		local leaf = selected[#selected]
		local root = targetRootFor(leaf, selected)
		if not root then return nil, nil, "Select something inside a Model (or a single Part)." end
		local properties = Schema.allowedProperties(leaf)
		if requireProperties and #properties == 0 then
			return nil, nil, "A " .. leaf.ClassName .. " has nothing PixelForge can safely change. Click the part, decal, or effect itself."
		end
		local selector, selectorError = Schema.selectorFromInstances(root, leaf)
		if not selector then return nil, nil, selectorError end
		return selector, properties, nil
	end

	local function addChangeToGroup(group)
		local selector, properties, err = selectionForSelector(true)
		if not selector then setStatus(err, true); return end
		local change = {
			id = Schema.newId("change"),
			selector = selector,
			property = properties[1],
			valueTemplate = if group.kind == "variants" and group.columns[1] then "{" .. group.columns[1].key .. "}" else "",
			_propertyOptions = properties,
		}
		table.insert(group.changes, change)
		setDirty(true)
		setStatus("Added " .. selector.displayPath .. " — now pick which property to change, and what to set it to.")
		rebuildBoard()
	end

	local function dryRun()
		if not c.draft then return end
		-- Match Batch Export's own queue expansion (folders included) so
		-- Preview and a real run agree on the same Explorer selection.
		local sources
		if deps.gatherTargets then
			sources = deps.gatherTargets(Selection:Get())
		else
			sources = {}
			local seen = {}
			local selected = Selection:Get()
			for _, instance in selected do
				local root = targetRootFor(instance, selected)
				if root and not seen[root] then seen[root] = true; table.insert(sources, root) end
			end
		end
		if #sources == 0 then
			setStatus("Select models (or a folder of models) in Explorer first — Preview then shows exactly which icons this workflow makes for them.", true)
			return
		end
		local plan = compile(c.draft, sources)
		c.dryPlan = plan
		local errors = 0
		for _, diagnostic in plan.diagnostics do
			if diagnostic.severity == "error" then errors += 1 end
		end
		if errors > 0 then
			setStatus(string.format("Preview found %d problem%s to fix — check the rows marked Error.",
				errors, if errors == 1 then "" else "s"), true)
		else
			setStatus(string.format("Preview: this recipe makes %d icon%s from your selection.",
				#plan.jobs, if #plan.jobs == 1 then "" else "s"))
		end
		buildDryRunSurface(c, {
			close = function() closeDryRun() end,
			editGroup = function(groupId)
				closeDryRun()
				c.expandedId = groupId
				c.scrollToExpanded = true
				rebuildBoard()
			end,
			editTarget = function()
				closeDryRun()
				c.expandedId = "models"
				c.scrollToExpanded = true
				rebuildBoard()
			end,
			capture = deps.onCaptureRequested and function()
				if c.dirty and not commitDraft() then return end
				if deps.onCaptureRequested(c.draft.id, sources) == false then
					setStatus("Batch Export is busy — finish or cancel the current run first.", true)
				end
			end or nil,
		})
	end

	closeDryRun = function()
		if c.dryRunFrame then c.dryRunFrame:Destroy(); c.dryRunFrame = nil end
		c.dryPlan = nil
		if c.ui then pcall(c.ui.closeMenus) end
	end

	-- -------------------------------------------------------------------
	-- Small builders shared by the board cards.

	local function counterFactory(start)
		local n = start or 0
		return function()
			n += 1
			return n
		end
	end

	local function sectionLabel(parent, text, order)
		local label = c.ui.makeLabel(text, parent, { size = 10, role = "dimText", height = 16 })
		label.LayoutOrder = order
		return label
	end

	local function hintLabel(parent, text, order)
		local label = c.ui.makeLabel(text, parent, { size = 11, role = "subText", wrap = true, autoHeight = true })
		label.LayoutOrder = order
		return label
	end

	local function makeCard(parent, order, expanded)
		local card = Instance.new("Frame")
		card.AutomaticSize = Enum.AutomaticSize.Y
		card.Size = UDim2.new(1, 0, 0, 0)
		card.BorderSizePixel = 0
		card.LayoutOrder = order
		Theme.mark(card, "surfaceBg")
		c.ui.corner(card, 3)
		c.ui.themedStroke(card, if expanded then "accentStroke" else "border")
		card.Parent = parent
		c.ui.padding(card, 10)
		c.ui.vlist(card, 6)
		if expanded then c.expandedCard = card end
		return card
	end

	local function cardHeader(card, titleText, expanded, onToggle)
		local header = Instance.new("TextButton")
		header.Text = ""
		header.BackgroundTransparency = 1
		header.Size = UDim2.new(1, 0, 0, 22)
		header.LayoutOrder = -2
		header.Parent = card
		local caret = Icons.make(if expanded then "chevronDown" else "chevronRight", header, { size = 10, role = "imageSubText" })
		caret.AnchorPoint = Vector2.new(0, 0.5)
		caret.Position = UDim2.new(0, 2, 0.5, 0)
		local title = c.ui.makeLabel(titleText, header, { size = 13, weight = Enum.FontWeight.SemiBold })
		title.Position = UDim2.fromOffset(18, 0)
		title.Size = UDim2.new(1, -104, 1, 0)
		header.MouseButton1Click:Connect(onToggle)
		return header, title
	end

	-- Collapsed cards keep their summary clickable so the whole card opens.
	local function summaryButton(card, onToggle)
		local btn = Instance.new("TextButton")
		btn.Text = ""
		btn.BackgroundTransparency = 1
		btn.AutomaticSize = Enum.AutomaticSize.Y
		btn.Size = UDim2.new(1, 0, 0, 0)
		btn.LayoutOrder = -1
		btn.Parent = card
		c.ui.vlist(btn, 3)
		btn.MouseButton1Click:Connect(onToggle)
		return btn
	end

	local function makeTokenChip(flow, labelText, tooltip, onClick)
		local chip = c.ui.makeButton(labelText, flow, { size = 11, height = 20 })
		chip.AutomaticSize = Enum.AutomaticSize.X
		chip.Size = UDim2.fromOffset(0, 20)
		c.ui.padding(chip, 8, 0, 8, 0)
		if tooltip then c.ui.addTooltip(chip, tooltip) end
		if onClick then chip.MouseButton1Click:Connect(onClick) end
		return chip
	end

	-- Mutates the template only; the caller refreshes its own labels in place.
	local function appendNameToken(group, token)
		local template = group.nameTemplate or ""
		-- Auto-add a separator so two chips don't glue words together.
		if template ~= "" and not template:match("[_%-%s%.]$") then
			template ..= "_"
		end
		group.nameTemplate = template .. token
		setDirty(true)
	end

	local function makeOperatorDropdown(parent, labelText, pairsList, currentOp, onCommit)
		local labels, byLabel, currentLabel = {}, {}, nil
		for _, entry in pairsList do
			table.insert(labels, entry.label)
			byLabel[entry.label] = entry.op
			if entry.op == currentOp then currentLabel = entry.label end
		end
		if not currentLabel then
			-- Imported data may carry any schema-valid operator; show the truth
			-- instead of silently displaying the first curated option.
			currentLabel = OPERATOR_LABELS[currentOp] or currentOp
			table.insert(labels, currentLabel)
			byLabel[currentLabel] = currentOp
		end
		return c.ui.makeDropdown(parent, {
			label = labelText, options = labels, default = currentLabel,
			onChange = function(value) onCommit(byLabel[value]) end,
		})
	end

	-- -------------------------------------------------------------------
	-- Filter (condition) editor, shared by "Which models?" and step Advanced.

	local function buildRulePanel(conditionData, ruleIndex, rule, parent, order)
		local panel = c.ui.makePanel(parent, { title = RULE_KIND_TITLES[rule.kind] or "Filter", order = order, gap = 4 })
		local fieldOrder = counterFactory(1)
		local summary = c.ui.makeLabel(describeRule(rule), panel.content, { size = 11, wrap = true, autoHeight = true })
		summary.LayoutOrder = 1
		local function refreshSummary()
			summary.Text = describeRule(rule)
		end
		if rule.kind == "tag" then
			local key = c.ui.makeTextBox(rule.key, panel.content, {
				fullWidth = true, height = 24, mono = false, placeholder = "Tag name (from the Tag Editor)",
			})
			key.LayoutOrder = fieldOrder()
			key.FocusLost:Connect(function() rule.key = key.Text; setDirty(true); refreshSummary() end)
		elseif rule.kind == "name" or rule.kind == "class" then
			local operator = makeOperatorDropdown(panel.content, "Compare",
				if rule.kind == "class" then CLASS_OPS else TEXT_OPS, rule.operator,
				function(op) rule.operator = op; setDirty(true); refreshSummary() end)
			operator.frame.LayoutOrder = fieldOrder()
			local value = c.ui.makeTextBox(rule.value, panel.content, {
				fullWidth = true, height = 24, mono = false,
				placeholder = if rule.kind == "class" then "e.g. Model, MeshPart, Tool" else "e.g. Pet",
			})
			value.LayoutOrder = fieldOrder()
			value.FocusLost:Connect(function() rule.value = value.Text; setDirty(true); refreshSummary() end)
		elseif rule.kind == "attribute" then
			local key = c.ui.makeTextBox(rule.key, panel.content, {
				fullWidth = true, height = 24, mono = false, placeholder = "Attribute name (e.g. Rarity)",
			})
			key.LayoutOrder = fieldOrder()
			key.FocusLost:Connect(function() rule.key = key.Text; setDirty(true); refreshSummary() end)
			local value = nil
			local operator = makeOperatorDropdown(panel.content, "Compare", ATTRIBUTE_OPS, rule.operator,
				function(op)
					rule.operator = op; setDirty(true); refreshSummary()
					if value then value.Visible = op ~= "exists" end
				end)
			operator.frame.LayoutOrder = fieldOrder()
			value = c.ui.makeTextBox(rule.value, panel.content, {
				fullWidth = true, height = 24, mono = false, placeholder = "Value to compare with",
			})
			value.LayoutOrder = fieldOrder()
			value.Visible = rule.operator ~= "exists"
			value.FocusLost:Connect(function() rule.value = value.Text; setDirty(true); refreshSummary() end)
		elseif rule.kind == "descendant" then
			local path = rule.selector and rule.selector.displayPath or "(missing path)"
			hintLabel(panel.content, "Looks for " .. path .. " inside each model.", fieldOrder())
		elseif rule.kind == "property" then
			hintLabel(panel.content, "Reads " .. (rule.selector and rule.selector.displayPath or "(missing path)") .. " inside each model.", fieldOrder())
			local property = c.ui.makeDropdown(panel.content, {
				label = "Property", options = rule._propertyOptions or { rule.property }, default = rule.property,
				onChange = function(propertyName) rule.property = propertyName; setDirty(true); refreshSummary() end,
			})
			property.frame.LayoutOrder = fieldOrder()
			local operator = makeOperatorDropdown(panel.content, "Compare", NUMBER_OPS, rule.operator,
				function(op) rule.operator = op; setDirty(true); refreshSummary() end)
			operator.frame.LayoutOrder = fieldOrder()
			local value = c.ui.makeTextBox(rule.value, panel.content, {
				fullWidth = true, height = 24, mono = false, placeholder = "Value to compare with",
			})
			value.LayoutOrder = fieldOrder()
			value.FocusLost:Connect(function() rule.value = value.Text; setDirty(true); refreshSummary() end)
		end
		local negate = c.ui.makeCheckbox(panel.content, {
			label = "Reverse it (match when this is NOT true)", default = rule.negate,
			onChange = function(value) rule.negate = value; setDirty(true); refreshSummary() end,
		})
		negate.frame.LayoutOrder = fieldOrder()
		local remove = c.ui.makeGlyphButton("✕", panel.titleRow, { size = 20, glyphSize = 9 })
		remove.AnchorPoint = Vector2.new(1, 0.5); remove.Position = UDim2.new(1, 0, 0.5, 0)
		remove.MouseButton1Click:Connect(function()
			table.remove(conditionData.rules, ruleIndex); setDirty(true); rebuildBoard()
		end)
	end

	local function addRule(conditionData, kind)
		local rule = Schema.defaultConditionRule(kind)
		if kind == "descendant" or kind == "property" then
			local selector, properties, selectorError = selectionForSelector(kind == "property")
			if not selector then setStatus(selectorError, true); return end
			rule.selector = selector
			if kind == "property" then rule.property = properties[1]; rule._propertyOptions = properties end
		end
		table.insert(conditionData.rules, rule)
		setDirty(true)
		rebuildBoard()
	end

	local function buildConditionEditor(conditionData, parent, nextOrder, addLabel)
		conditionData.mode = conditionData.mode == "any" and "any" or "all"
		conditionData.rules = conditionData.rules or {}
		-- ALL/ANY only matters once there are two rules; hide it until then.
		if #conditionData.rules >= 2 then
			local mode = makeMappedSegmented(c.ui, parent, {
				{ value = "all", label = "Match ALL of these" },
				{ value = "any", label = "Match ANY of these" },
			}, conditionData.mode, function(value)
				conditionData.mode = value
				setDirty(true)
			end)
			mode.frame.LayoutOrder = nextOrder()
		end
		for ruleIndex, rule in conditionData.rules do
			buildRulePanel(conditionData, ruleIndex, rule, parent, nextOrder())
		end
		local add = c.ui.makeMenuButton(addLabel or "Add a filter", parent, { height = 26 })
		add.LayoutOrder = nextOrder()
		add.MouseButton1Click:Connect(function()
			local entries = {}
			for _, option in ADD_RULE_MENU do
				local kind = option.kind
				table.insert(entries, { label = option.label, onClick = function() addRule(conditionData, kind) end })
			end
			c.ui.openMenu(add, entries, 280)
		end)
	end

	-- -------------------------------------------------------------------
	-- Step editor sections (inside an expanded step card). `edit` is the
	-- per-card ctx of in-place refreshers shared between sections.

	local function buildNameSection(group, card, nextOrder, edit)
		sectionLabel(card, "ICON NAME", nextOrder())
		local nameBox = c.ui.makeTextBox(group.nameTemplate, card, { fullWidth = true, height = 26 })
		nameBox.LayoutOrder = nextOrder()
		local flow = Instance.new("Frame")
		flow.BackgroundTransparency = 1
		flow.AutomaticSize = Enum.AutomaticSize.Y
		flow.Size = UDim2.new(1, 0, 0, 0)
		flow.LayoutOrder = nextOrder()
		flow.Parent = card
		local flowLayout = Instance.new("UIListLayout")
		flowLayout.FillDirection = Enum.FillDirection.Horizontal
		flowLayout.SortOrder = Enum.SortOrder.LayoutOrder
		-- Wraps is a newer engine property; without it chips just stay one row.
		pcall(function() flowLayout.Wraps = true end)
		flowLayout.Padding = UDim.new(0, 4)
		flowLayout.Parent = flow
		local example = c.ui.makeLabel("", card, {
			size = 11, role = "successText", wrap = true, autoHeight = true,
		})
		example.LayoutOrder = nextOrder()
		local warn = nil
		if group.kind == "variants" then
			warn = c.ui.makeLabel("Heads up: every row would get the same name. Click \"+ Variant name\" above so each icon is named after its row.", card, {
				size = 11, role = "warningText", wrap = true, autoHeight = true,
			})
			warn.LayoutOrder = nextOrder()
		end
		local function refreshNames()
			if nameBox.Text ~= group.nameTemplate then nameBox.Text = group.nameTemplate end
			example.Text = "Will be named:  " .. exampleNames(group, c.sampleName)
			if warn then warn.Visible = variantRowsCollide(group) end
		end
		edit.refreshNames = refreshNames
		refreshNames()
		nameBox.FocusLost:Connect(function()
			local value = nameBox.Text:gsub("^%s+", ""):gsub("%s+$", "")
			group.nameTemplate = value ~= "" and value or "{name}"
			setDirty(true)
			refreshNames()
		end)
		local function chip(labelText, tooltip, token)
			makeTokenChip(flow, labelText, tooltip, function()
				appendNameToken(group, token)
				refreshNames()
			end)
		end
		chip("+ Model name", "Adds {name} — each model's own name.", "{name}")
		if group.kind == "variants" then
			chip("+ Variant name", "Adds {variant} — the row's name, like Red or Blue.", "{variant}")
			for _, column in group.columns or {} do
				local token = "{" .. column.key .. "}"
				chip("+ " .. column.label, "Adds " .. token .. " — that column's value for each row.", token)
			end
		end
		chip("+ Number", "Adds {index} — 1, 2, 3… per model.", "{index}")
		local more
		more = makeTokenChip(flow, "More ▾", nil, function()
			local function pick(token)
				return function()
					appendNameToken(group, token)
					refreshNames()
				end
			end
			c.ui.openMenu(more, {
				{ label = "Date  {date}", onClick = pick("{date}") },
				{ label = "Folder name  {parent}", onClick = pick("{parent}") },
				{ label = "Step name  {group}", onClick = pick("{group}") },
			}, 200)
		end)
	end

	local function buildPresetSection(group, card, nextOrder)
		sectionLabel(card, "CAMERA & STYLE", nextOrder())
		local preset = c.ui.makeDropdown(card, {
			label = "Preset", options = getPresetNames, default = group.presetName,
			onChange = function(value) group.presetName = value; setDirty(true) end,
		})
		preset.frame.LayoutOrder = nextOrder()
		c.ui.addTooltip(preset.button,
			"Camera angle, icon size, background, and effects. \"Current setup\" copies the main PixelForge window at export time; save named presets there for repeatable looks.")
	end

	local function buildColumnsAdvanced(group, card, nextOrder)
		-- `nil` means the user has not expressed a preference yet; after that,
		-- preserve both an explicit open AND an explicit close across rebuilds.
		local rememberedOpen = c.columnsOpen[group.id]
		local panel = c.ui.makePanel(card, {
			title = "Extra value columns (advanced)", collapsible = true,
			startCollapsed = if rememberedOpen == nil then #group.columns <= 1 else not rememberedOpen,
			onToggle = function(open) c.columnsOpen[group.id] = open end,
			order = nextOrder(), gap = 5,
		})
		hintLabel(panel.content, "Each column gives every variant row one more value, usable as a token like {value} in icon names and model changes.", 1)
		for columnIndex, column in group.columns do
			local host = Instance.new("Frame")
			host.BackgroundTransparency = 1; host.Size = UDim2.new(1, 0, 0, 26)
			host.LayoutOrder = 1 + columnIndex; host.Parent = panel.content
			local labelBox = c.ui.makeTextBox(column.label, host, { height = 24, mono = false, placeholder = "Column name" })
			labelBox.Size = UDim2.new(0.46, -3, 0, 24)
			local keyBox = c.ui.makeTextBox(column.key, host, { height = 24, placeholder = "token" })
			keyBox.Position = UDim2.new(0.46, 3, 0, 0); keyBox.Size = UDim2.new(0.54, -27, 0, 24)
			c.ui.addTooltip(keyBox, "The token: type {" .. column.key .. "} anywhere a value goes.")
			local remove = c.ui.makeGlyphButton("✕", host, { size = 20, glyphSize = 9 })
			remove.AnchorPoint = Vector2.new(1, 0.5); remove.Position = UDim2.new(1, 0, 0.5, 0)
			labelBox.FocusLost:Connect(function()
				column.label = labelBox.Text ~= "" and labelBox.Text or column.key
				setDirty(true)
			end)
			keyBox.FocusLost:Connect(function()
				local nextKey = keyBox.Text:gsub("^%s+", ""):gsub("%s+$", "")
				-- Unchanged key must be a no-op: the rename below would otherwise
				-- copy the cells onto themselves and then nil them out.
				if nextKey == column.key then keyBox.Text = column.key; return end
				local valid, keyError = Schema.isVariantColumnKeyValid(nextKey, group.columns, column.id)
				if not valid then keyBox.Text = column.key; setStatus(keyError, true); return end
				local previousKey = column.key
				column.key = nextKey
				group.nameTemplate = group.nameTemplate:gsub("{" .. previousKey .. "}", "{" .. nextKey .. "}")
				for _, change in group.changes do
					change.valueTemplate = change.valueTemplate:gsub("{" .. previousKey .. "}", "{" .. nextKey .. "}")
				end
				for _, row in group.rows do
					row.values = row.values or {}
					row.values[nextKey] = row.values[previousKey] or ""
					row.values[previousKey] = nil
					row.value = row.values.value or ""
				end
				setDirty(true); rebuildBoard()
			end)
			remove.MouseButton1Click:Connect(function()
				if #group.columns <= 1 then setStatus("Variants need at least one value column.", true); return end
				local token = "{" .. column.key .. "}"
				if group.nameTemplate:find(token, 1, true) then
					setStatus("Take " .. token .. " out of the icon name first, then delete this column.", true); return
				end
				for _, change in group.changes do
					if change.valueTemplate:find(token, 1, true) then
						setStatus("Take " .. token .. " out of the model changes first, then delete this column.", true); return
					end
				end
				table.remove(group.columns, columnIndex)
				for _, row in group.rows do
					if row.values then row.values[column.key] = nil end
					row.value = row.values and row.values.value or ""
				end
				setDirty(true); rebuildBoard()
			end)
		end
		local addColumn = c.ui.makeButton("Add a column", panel.content, { height = 26 })
		addColumn.LayoutOrder = 100
		addColumn.MouseButton1Click:Connect(function()
			if #group.columns >= Schema.MAX_VARIANT_COLUMNS then
				setStatus("Variants support up to " .. tostring(Schema.MAX_VARIANT_COLUMNS) .. " columns.", true); return
			end
			local suffix = #group.columns + 1
			local key = "field" .. tostring(suffix)
			while not Schema.isVariantColumnKeyValid(key, group.columns) do suffix += 1; key = "field" .. tostring(suffix) end
			table.insert(group.columns, { id = Schema.newId("column"), key = key, label = "Field " .. tostring(suffix) })
			for _, row in group.rows do row.values = row.values or {}; row.values[key] = "" end
			setDirty(true); rebuildBoard()
		end)
	end

	local function buildVariantRowControls(group, rowIndex, row, host)
		local duplicateRow = c.ui.makeGlyphButton("+", host, { size = 20, glyphSize = 11 })
		duplicateRow.AnchorPoint = Vector2.new(1, 0.5); duplicateRow.Position = UDim2.new(1, -22, 0.5, 0)
		c.ui.addTooltip(duplicateRow, "Duplicate this variant")
		duplicateRow.MouseButton1Click:Connect(function()
			local copy = Schema.deepCopy(row); copy.id = Schema.newId("row"); copy.label = copy.label .. " copy"
			table.insert(group.rows, rowIndex + 1, copy); setDirty(true); rebuildBoard()
		end)
		local remove = c.ui.makeGlyphButton("✕", host, { size = 20, glyphSize = 9 })
		remove.AnchorPoint = Vector2.new(1, 0.5); remove.Position = UDim2.new(1, 0, 0.5, 0)
		remove.MouseButton1Click:Connect(function()
			if #group.rows <= 1 then setStatus("Keep at least one variant row.", true); return end
			table.remove(group.rows, rowIndex); setDirty(true); rebuildBoard()
		end)
	end

	local function buildVariantsSection(group, card, nextOrder, edit)
		sectionLabel(card, "VARIANTS — ONE ICON PER ROW", nextOrder())
		hintLabel(card, "Each row makes its own icon of every model. The row's name fills {variant} in the icon name above.", nextOrder())
		local rowsHost = Instance.new("Frame")
		rowsHost.BackgroundTransparency = 1
		rowsHost.AutomaticSize = Enum.AutomaticSize.Y
		rowsHost.Size = UDim2.new(1, 0, 0, 0)
		rowsHost.LayoutOrder = nextOrder()
		rowsHost.Parent = card
		c.ui.vlist(rowsHost, 3)
		local function bindLabelBox(labelBox, row, rowIndex)
			labelBox.FocusLost:Connect(function()
				row.label = labelBox.Text ~= "" and labelBox.Text or ("Variant " .. rowIndex)
				labelBox.Text = row.label
				setDirty(true)
				if edit.refreshNames then edit.refreshNames() end
			end)
		end
		local function bindCellBox(cell, row, key)
			cell.FocusLost:Connect(function()
				row.values[key] = cell.Text
				row.value = row.values.value or ""
				setDirty(true)
				if edit.refreshNames then edit.refreshNames() end
			end)
		end
		if #group.columns == 1 then
			local key = group.columns[1].key
			local head = Instance.new("Frame")
			head.BackgroundTransparency = 1; head.Size = UDim2.new(1, 0, 0, 14); head.LayoutOrder = 0; head.Parent = rowsHost
			local nameHead = c.ui.makeLabel("VARIANT NAME", head, { size = 9, role = "dimText" })
			nameHead.Size = UDim2.new(0.5, -4, 1, 0)
			local valueHead = c.ui.makeLabel(string.upper(group.columns[1].label) .. "  ⓘ", head, { size = 9, role = "dimText" })
			valueHead.Position = UDim2.new(0.5, 0, 0, 0); valueHead.Size = UDim2.new(0.5, -50, 1, 0)
			c.ui.addTooltip(valueHead, "Optional. Type {" .. key .. "} in a model change below (for example a Color) and each row plugs its own value in.")
			for rowIndex, row in group.rows do
				row.values = row.values or { value = row.value or "" }
				local host = Instance.new("Frame")
				host.BackgroundTransparency = 1; host.Size = UDim2.new(1, 0, 0, 24)
				host.LayoutOrder = rowIndex; host.Parent = rowsHost
				local labelBox = c.ui.makeTextBox(row.label, host, { height = 24, mono = false, placeholder = "e.g. Red" })
				labelBox.Size = UDim2.new(0.5, -4, 0, 24)
				bindLabelBox(labelBox, row, rowIndex)
				local cell = c.ui.makeTextBox(row.values[key] or "", host, { height = 24, placeholder = "optional" })
				cell.Position = UDim2.new(0.5, 0, 0, 0); cell.Size = UDim2.new(0.5, -50, 0, 24)
				bindCellBox(cell, row, key)
				buildVariantRowControls(group, rowIndex, row, host)
			end
		else
			for rowIndex, row in group.rows do
				row.values = row.values or { value = row.value or "" }
				local host = c.ui.makePanel(rowsHost, { order = rowIndex, gap = 4 })
				local labelRow = Instance.new("Frame")
				labelRow.BackgroundTransparency = 1; labelRow.Size = UDim2.new(1, 0, 0, 24)
				labelRow.LayoutOrder = 1; labelRow.Parent = host.content
				local labelBox = c.ui.makeTextBox(row.label, labelRow, { height = 24, mono = false, placeholder = "Variant name" })
				labelBox.Size = UDim2.new(1, -50, 0, 24)
				bindLabelBox(labelBox, row, rowIndex)
				buildVariantRowControls(group, rowIndex, row, labelRow)
				for cellIndex, column in group.columns do
					local cellHost = Instance.new("Frame")
					cellHost.BackgroundTransparency = 1; cellHost.Size = UDim2.new(1, 0, 0, 24)
					cellHost.LayoutOrder = 1 + cellIndex; cellHost.Parent = host.content
					local cellLabel = c.ui.makeLabel(column.label, cellHost, { size = 11, role = "dimText" })
					cellLabel.Size = UDim2.new(0.38, -4, 1, 0); cellLabel.TextTruncate = Enum.TextTruncate.AtEnd
					local cell = c.ui.makeTextBox(row.values[column.key] or "", cellHost, {
						height = 24, placeholder = "{" .. column.key .. "}",
					})
					cell.Position = UDim2.new(0.38, 0, 0, 0); cell.Size = UDim2.new(0.62, 0, 1, 0)
					bindCellBox(cell, row, column.key)
				end
			end
		end
		local buttons = Instance.new("Frame")
		buttons.BackgroundTransparency = 1; buttons.Size = UDim2.new(1, 0, 0, 26)
		buttons.LayoutOrder = nextOrder(); buttons.Parent = card
		local addRow = c.ui.makeButton("+ Add variant", buttons, { height = 26 })
		addRow.Size = UDim2.new(0.5, -3, 1, 0)
		addRow.MouseButton1Click:Connect(function()
			local values = {}
			for _, column in group.columns do values[column.key] = "" end
			table.insert(group.rows, { id = Schema.newId("row"), label = "Variant " .. tostring(#group.rows + 1), value = values.value or "", values = values })
			setDirty(true); rebuildBoard()
		end)
		local pasteMatrix = c.ui.makeButton("Paste from spreadsheet…", buttons, { height = 26 })
		pasteMatrix.Position = UDim2.new(0.5, 3, 0, 0); pasteMatrix.Size = UDim2.new(0.5, -3, 1, 0)
		pasteMatrix.MouseButton1Click:Connect(function() pasteVariantMatrix(group) end)
		buildColumnsAdvanced(group, card, nextOrder)
	end

	local function buildChangesSection(group, card, nextOrder)
		sectionLabel(card, "CHANGES TO THE MODEL — OPTIONAL", nextOrder())
		local hint = "Temporarily change a color, texture, or visibility for this icon only. It happens on a throwaway copy — your real model is never touched."
		if group.kind == "variants" and group.columns[1] then
			hint ..= " Type {" .. group.columns[1].key .. "} as the value and each variant row plugs in its own."
		end
		hintLabel(card, hint, nextOrder())
		for changeIndex, change in group.changes do
			local panel = c.ui.makePanel(card, {
				title = change.selector.displayPath, order = nextOrder(), gap = 5,
			})
			local options = change._propertyOptions or { change.property }
			local property = c.ui.makeDropdown(panel.content, {
				label = "Change its", options = options, default = change.property,
				onChange = function(value) change.property = value; setDirty(true) end,
			})
			property.frame.LayoutOrder = 1
			local valueLabel = c.ui.makeLabel("To this value", panel.content, { size = 11, role = "dimText", height = 15 })
			valueLabel.LayoutOrder = 2
			local value = c.ui.makeTextBox(change.valueTemplate, panel.content, {
				fullWidth = true, height = 24,
				placeholder = if group.kind == "variants" and group.columns[1] then "{" .. group.columns[1].key .. "}  or e.g. 255, 0, 0" else "e.g. 255, 0, 0",
			})
			value.LayoutOrder = 3
			value.FocusLost:Connect(function() change.valueTemplate = value.Text; setDirty(true) end)
			local remove = c.ui.makeGlyphButton("✕", panel.titleRow, { size = 20, glyphSize = 9 })
			remove.AnchorPoint = Vector2.new(1, 0.5); remove.Position = UDim2.new(1, 0, 0.5, 0)
			remove.MouseButton1Click:Connect(function()
				table.remove(group.changes, changeIndex); setDirty(true); rebuildBoard()
			end)
		end
		hintLabel(card, "In Explorer, click the part, decal, or effect you want to change (inside one of your models), then:", nextOrder())
		local addChange = c.ui.makeButton("Add a change to the selected object", card, { height = 28 })
		addChange.LayoutOrder = nextOrder()
		c.ui.addButtonIcon(addChange, "folderPlus", { size = 11 })
		addChange.MouseButton1Click:Connect(function() addChangeToGroup(group) end)
	end

	local function buildAdvancedSection(group, card, nextOrder, edit)
		local hasConditions = #(group.condition and group.condition.rules or {}) > 0
		-- Conditions make the first visit useful, but must not override the
		-- user's later choice after an add/delete/reorder rebuild.
		local rememberedOpen = c.advancedOpen[group.id]
		local panel = c.ui.makePanel(card, {
			title = "Advanced", collapsible = true,
			startCollapsed = if rememberedOpen == nil then not hasConditions else not rememberedOpen,
			onToggle = function(open) c.advancedOpen[group.id] = open end,
			order = nextOrder(), gap = 6,
		})
		local inner = counterFactory(0)
		sectionLabel(panel.content, "STEP NAME — SHOWN IN REVIEW", inner())
		local groupName = c.ui.makeTextBox(group.name, panel.content, { fullWidth = true, height = 24, mono = false })
		groupName.LayoutOrder = inner()
		groupName.FocusLost:Connect(function()
			local value = groupName.Text:gsub("^%s+", ""):gsub("%s+$", "")
			group.name = value ~= "" and value or (if group.kind == "variants" then "Variants" else "Capture")
			groupName.Text = group.name
			setDirty(true)
			if edit.setHeaderTitle then edit.setHeaderTitle() end
			if edit.refreshNames then edit.refreshNames() end
		end)
		sectionLabel(panel.content, "ONLY RUN THIS STEP FOR SOME MODELS", inner())
		hintLabel(panel.content, "Add filters and this step is skipped for models that don't match (they stay visible in Review with the reason).", inner())
		buildConditionEditor(group.condition, panel.content, inner, "Add a filter")
		local actions = Instance.new("Frame")
		actions.BackgroundTransparency = 1; actions.Size = UDim2.new(1, 0, 0, 26)
		actions.LayoutOrder = inner(); actions.Parent = panel.content
		local duplicateGroup = c.ui.makeButton("Duplicate step", actions, { height = 26, size = 11 })
		duplicateGroup.Size = UDim2.new(0.5, -3, 1, 0)
		duplicateGroup.MouseButton1Click:Connect(function()
			local copy = freshenGroup(group); copy.name = copy.name .. " copy"
			local index = table.find(c.draft.groups, group) or #c.draft.groups
			table.insert(c.draft.groups, index + 1, copy); c.expandedId = copy.id
			c.scrollToExpanded = true
			setDirty(true); rebuildBoard()
		end)
		local saveTemplate = c.ui.makeButton("Save as template", actions, { height = 26, size = 11 })
		saveTemplate.Position = UDim2.new(0.5, 3, 0, 0); saveTemplate.Size = UDim2.new(0.5, -3, 1, 0)
		c.ui.addTooltip(saveTemplate, "Templates let you reuse this step in other workflows.")
		saveTemplate.MouseButton1Click:Connect(function()
			local ok, templateError = store.saveTemplate(group.name, group)
			setStatus(if ok then "Saved template \"" .. group.name .. "\" — insert it from any step's Advanced section." else "Could not save template: " .. tostring(templateError), not ok)
			if ok then rebuildBoard() end
		end)
		local templates = store.listTemplates()
		if #templates > 0 then
			-- Labels are deduped ("name (2)") so same-named templates stay
			-- individually selectable; ids do the real addressing.
			local entries = {}
			local usedLabels = {}
			for _, template in templates do
				local label = template.name
				local suffix = 2
				while usedLabels[label] do label = template.name .. " (" .. tostring(suffix) .. ")"; suffix += 1 end
				usedLabels[label] = true
				table.insert(entries, { label = label, id = template.id })
			end
			local idsByLabel = {}
			local labels = {}
			for _, entry in entries do table.insert(labels, entry.label); idsByLabel[entry.label] = entry.id end
			local selectedTemplate = entries[1].id
			local templateDrop = c.ui.makeDropdown(panel.content, {
				label = "Template", options = labels, default = entries[1].label,
				onChange = function(label) selectedTemplate = idsByLabel[label] end,
			})
			templateDrop.frame.LayoutOrder = inner()
			local templateActions = Instance.new("Frame")
			templateActions.BackgroundTransparency = 1; templateActions.Size = UDim2.new(1, 0, 0, 24)
			templateActions.LayoutOrder = inner(); templateActions.Parent = panel.content
			local addTemplate = c.ui.makeButton("Insert after this step", templateActions, { height = 24, size = 11 })
			addTemplate.Size = UDim2.new(0.58, -3, 1, 0)
			addTemplate.MouseButton1Click:Connect(function()
				for _, template in store.listTemplates() do
					if template.id == selectedTemplate then
						local copy = freshenGroup(template.group)
						local index = table.find(c.draft.groups, group) or #c.draft.groups
						table.insert(c.draft.groups, index + 1, copy); c.expandedId = copy.id
						c.scrollToExpanded = true
						setDirty(true); rebuildBoard(); return
					end
				end
			end)
			local deleteTemplate = c.ui.makeButton("Delete template", templateActions, { height = 24, variant = "danger", size = 11 })
			deleteTemplate.Position = UDim2.new(0.58, 3, 0, 0); deleteTemplate.Size = UDim2.new(0.42, -3, 1, 0)
			deleteTemplate.MouseButton1Click:Connect(function()
				local ok, templateError = store.removeTemplate(selectedTemplate)
				setStatus(if ok then "Template deleted." else "Could not delete template: " .. tostring(templateError), not ok)
				if ok then rebuildBoard() end
			end)
		end
	end

	local function buildGroupEditor(group, card, edit)
		local nextOrder = counterFactory(0)
		buildNameSection(group, card, nextOrder, edit)
		buildPresetSection(group, card, nextOrder)
		if group.kind == "variants" then
			buildVariantsSection(group, card, nextOrder, edit)
		end
		buildChangesSection(group, card, nextOrder)
		buildAdvancedSection(group, card, nextOrder, edit)
	end

	-- -------------------------------------------------------------------
	-- Board cards

	local function buildModelsCard(column, order)
		local rules = c.draft.targetCondition and c.draft.targetCondition.rules or {}
		local expanded = c.expandedId == "models"
		local function toggle()
			c.expandedId = if expanded then nil else "models"
			rebuildBoard()
		end
		local card = makeCard(column, order, expanded)
		cardHeader(card, "Which models?", expanded, toggle)
		if expanded then
			local nextOrder = counterFactory(0)
			hintLabel(card, "Every model you queue in Batch Export goes through this workflow. Add filters to skip some automatically — skipped models still show up in Review with the reason why.", nextOrder())
			buildConditionEditor(c.draft.targetCondition, card, nextOrder, "Add a filter")
		else
			local summary = summaryButton(card, toggle)
			local text = if #rules == 0 then "All models in the Batch Export queue — no filters."
				else string.format("Only models that match %s of %d filter%s.",
					if c.draft.targetCondition.mode == "any" then "any" else "all",
					#rules, if #rules == 1 then "" else "s")
			local label = c.ui.makeLabel(text, summary, { size = 12, role = if #rules == 0 then "dimText" else "text", wrap = true, autoHeight = true })
			label.LayoutOrder = 1
		end
	end

	local function buildGroupCard(column, group, index, total)
		local expanded = c.expandedId == group.id
		local function toggle()
			c.expandedId = if expanded then nil else group.id
			rebuildBoard()
		end
		local card = makeCard(column, 20 + index, expanded)
		local header, headerTitle = cardHeader(card, string.format("Step %d · %s", index, group.name), expanded, toggle)
		if index > 1 then
			local up = c.ui.makeGlyphButton("↑", header, { size = 20, glyphSize = 12 })
			up.AnchorPoint = Vector2.new(1, 0.5); up.Position = UDim2.new(1, -44, 0.5, 0)
			up.MouseButton1Click:Connect(function() moveGroup(group.id, -1) end)
		end
		if index < total then
			local down = c.ui.makeGlyphButton("↓", header, { size = 20, glyphSize = 12 })
			down.AnchorPoint = Vector2.new(1, 0.5); down.Position = UDim2.new(1, -22, 0.5, 0)
			down.MouseButton1Click:Connect(function() moveGroup(group.id, 1) end)
		end
		local remove = c.ui.makeGlyphButton("✕", header, { size = 20, glyphSize = 10 })
		remove.AnchorPoint = Vector2.new(1, 0.5); remove.Position = UDim2.new(1, 0, 0.5, 0)
		c.ui.addTooltip(remove, "Remove this step")
		remove.MouseButton1Click:Connect(function() deleteGroup(group.id) end)
		if expanded then
			local edit = {
				setHeaderTitle = function()
					headerTitle.Text = string.format("Step %d · %s", index, group.name)
				end,
			}
			buildGroupEditor(group, card, edit)
			return
		end
		local summary = summaryButton(card, toggle)
		local names = c.ui.makeLabel("Named:  " .. exampleNames(group, c.sampleName), summary, {
			size = 12, wrap = true, autoHeight = true,
		})
		names.LayoutOrder = 1
		local metaParts = { outputCountText(group), "style: " .. group.presetName }
		if #group.changes > 0 then
			table.insert(metaParts, string.format("%d temporary change%s", #group.changes, if #group.changes == 1 then "" else "s"))
		end
		if #(group.condition and group.condition.rules or {}) > 0 then
			table.insert(metaParts, "only for some models")
		end
		local meta = c.ui.makeLabel(table.concat(metaParts, " · "), summary, {
			size = 11, role = "dimText", wrap = true, autoHeight = true,
		})
		meta.LayoutOrder = 2
	end

	local function openWorkflowMenu(anchor)
		c.ui.openMenu(anchor, {
			{ label = "Duplicate workflow", onClick = duplicateCurrentWorkflow },
			{ label = "Share / export as text", onClick = exportWorkflowJson },
			{ label = "Import from text…", onClick = importWorkflowJson },
			{
				label = "Delete workflow…", danger = true,
				disabled = store.get(c.draft.id) == nil,
				onClick = function()
					showConfirmModal(c, {
						title = "Delete this workflow?",
						body = string.format("\"%s\" will be gone for good. Icons it already made are not affected.", c.draft.name),
						confirmLabel = "Delete workflow",
						onConfirm = deleteCurrentWorkflow,
					})
				end,
			},
		}, 210)
	end

	-- -------------------------------------------------------------------
	-- Rebuilds

	rebuildList = function()
		if not c.listScroll then return end
		c.listScroll:ClearAllChildren()
		c.ui.padding(c.listScroll, 8)
		c.ui.vlist(c.listScroll, 6)
		local heading = c.ui.makeLabel("MY WORKFLOWS", c.listScroll, { size = 10, role = "dimText", height = 18 })
		heading.LayoutOrder = 1
		local newButton = c.ui.makeButton("New workflow", c.listScroll, { height = 28 })
		newButton.LayoutOrder = 2
		c.ui.addButtonIcon(newButton, "folderPlus", { size = 11 })
		newButton.MouseButton1Click:Connect(function()
			requestSelectWorkflow(Schema.defaultWorkflow("New workflow"), {
				markDirty = true, status = "New workflow — add steps, then press Save.",
			})
		end)
		for index, workflow in store.list() do
			local button = c.ui.makeButton(workflow.name, c.listScroll, {
				height = 28,
				variant = c.draft and c.draft.id == workflow.id and "primary" or "default",
			})
			button.LayoutOrder = 10 + index
			button.TextXAlignment = Enum.TextXAlignment.Left
			c.ui.padding(button, 8, 0, 6, 0)
			button.MouseButton1Click:Connect(function()
				if c.draft and c.draft.id == workflow.id then return end
				requestSelectWorkflow(workflow)
			end)
		end
		local tip = c.ui.makeLabel("A workflow is a saved recipe. Pick one inside Batch Export and it makes the same set of icons for every queued model.", c.listScroll, {
			size = 10, role = "dimText", wrap = true, autoHeight = true,
		})
		tip.LayoutOrder = 1000
	end

	rebuildBoard = function()
		if not c.boardScroll or not c.draft then return end
		local keepCanvas = c.boardScroll.CanvasPosition
		local wantScroll = c.scrollToExpanded
		c.scrollToExpanded = false
		c.expandedCard = nil
		c.boardScroll:ClearAllChildren()
		c.sampleName = sampleTargetName()
		c.ui.padding(c.boardScroll, 18, 12, 18, 18)
		local boardLayout = c.ui.vlist(c.boardScroll, 0)
		boardLayout.HorizontalAlignment = Enum.HorizontalAlignment.Center
		-- One centered reading column: long lines full-width read badly.
		local column = Instance.new("Frame")
		column.BackgroundTransparency = 1
		column.AutomaticSize = Enum.AutomaticSize.Y
		column.Size = UDim2.new(1, 0, 0, 0)
		local widthCap = Instance.new("UISizeConstraint")
		widthCap.MaxSize = Vector2.new(660, math.huge)
		widthCap.Parent = column
		column.Parent = c.boardScroll
		c.ui.vlist(column, 10)

		local nameRow = Instance.new("Frame")
		nameRow.BackgroundTransparency = 1
		nameRow.Size = UDim2.new(1, 0, 0, 30)
		nameRow.LayoutOrder = 1
		nameRow.Parent = column
		local nameBox = c.ui.makeTextBox(c.draft.name, nameRow, { height = 30, mono = false, textSize = 15, placeholder = "Workflow name" })
		nameBox.Size = UDim2.new(1, -36, 0, 30)
		nameBox.FocusLost:Connect(function()
			local name = nameBox.Text:gsub("^%s+", ""):gsub("%s+$", "")
			if name == "" then name = "Workflow" end
			c.draft.name = name; nameBox.Text = name; setDirty(true); rebuildList()
		end)
		local menuButton = c.ui.makeGlyphButton("⋯", nameRow, { size = 28, variant = "button" })
		menuButton.AnchorPoint = Vector2.new(1, 0.5)
		menuButton.Position = UDim2.new(1, 0, 0.5, 0)
		c.ui.addTooltip(menuButton, "Duplicate, share, import, delete…")
		menuButton.MouseButton1Click:Connect(function() openWorkflowMenu(menuButton) end)

		local intro = c.ui.makeLabel(
			"Batch Export runs this recipe on every model in its queue. Each step below captures icons from a throwaway copy — your real models are never touched — and nothing is saved or uploaded until you approve it in Review.",
			column, { size = 11, role = "dimText", wrap = true, autoHeight = true })
		intro.LayoutOrder = 2

		sectionLabel(column, "WHICH MODELS RUN?", 3)
		buildModelsCard(column, 4)

		sectionLabel(column, "ICONS TO MAKE — EACH STEP RUNS ONCE PER MODEL", 10)
		for index, group in c.draft.groups do
			buildGroupCard(column, group, index, #c.draft.groups)
		end

		local addRow = Instance.new("Frame")
		addRow.BackgroundTransparency = 1
		addRow.Size = UDim2.new(1, 0, 0, 28)
		addRow.LayoutOrder = 800
		addRow.Parent = column
		local addCapture = c.ui.makeButton("+ Add an icon", addRow, { height = 28 })
		addCapture.Size = UDim2.new(0.5, -3, 1, 0)
		local addVariants = c.ui.makeButton("+ Add a variant set", addRow, { height = 28 })
		addVariants.Position = UDim2.new(0.5, 3, 0, 0); addVariants.Size = UDim2.new(0.5, -3, 1, 0)
		addCapture.MouseButton1Click:Connect(function() addGroup("capture") end)
		addVariants.MouseButton1Click:Connect(function() addGroup("variants") end)
		local addHint = c.ui.makeLabel(
			"An icon = one picture per model. A variant set = several pictures per model (recolors, styles…), one per row.",
			column, { size = 10, role = "dimText", wrap = true, autoHeight = true })
		addHint.LayoutOrder = 801

		-- Restore (or aim) the scroll once layout has actually resolved:
		-- AutomaticCanvasSize settles a frame or two after the rebuild, and a
		-- plain deferred write gets clamped to 0 against the empty canvas.
		c.canvasEpoch += 1
		local epoch = c.canvasEpoch
		local function applyScroll()
			if c.canvasEpoch ~= epoch or not c.boardScroll then return end
			if wantScroll and c.expandedCard and c.expandedCard.Parent then
				local cardOffset = c.ui.getLogicalPosition(c.expandedCard, c.boardScroll).Y
				local target = cardOffset + c.boardScroll.CanvasPosition.Y - 10
				c.boardScroll.CanvasPosition = Vector2.new(0, math.max(0, target))
			else
				c.boardScroll.CanvasPosition = keepCanvas
			end
		end
		task.defer(applyScroll)
		local settle = c.boardScroll:GetPropertyChangedSignal("AbsoluteCanvasSize"):Connect(applyScroll)
		task.delay(0.3, function() settle:Disconnect() end)
	end

	rebuildAll = function()
		if not c.built then return end
		rebuildList(); rebuildBoard()
	end

	local function ensureBuilt()
		if c.built then return end
		c.built = true
		widget:ClearAllChildren()
		local root = Instance.new("Frame")
		root.Size = UDim2.fromScale(1, 1); root.BorderSizePixel = 0; Theme.mark(root, "mainBg"); root.Parent = widget
		UIModule.registerScaleRoot(root)
		c.root = root; c.ui = UIModule.bind(widget, root); Theme.addRoot(root)
		local header = Instance.new("Frame")
		header.Size = UDim2.new(1, 0, 0, 48); header.BorderSizePixel = 0; Theme.mark(header, "headerBg"); header.Parent = root
		local title = c.ui.makeLabel("Capture Workflows", header, { size = 15, weight = Enum.FontWeight.Bold })
		title.Position = UDim2.fromOffset(14, 5); title.Size = UDim2.new(0, 220, 0, 22)
		local subtitle = c.ui.makeLabel("Icon recipes for Batch Export", header, { size = 10, role = "dimText" })
		subtitle.Position = UDim2.fromOffset(14, 27); subtitle.Size = UDim2.new(0, 220, 0, 14)
		c.statusLabel = c.ui.makeLabel("", header, { size = 11, role = "subText" })
		c.statusLabel.Position = UDim2.new(0, 240, 0, 0); c.statusLabel.Size = UDim2.new(1, -560, 1, 0); c.statusLabel.TextTruncate = Enum.TextTruncate.AtEnd
		c.dirtyPill = c.ui.makePill(header)
		c.dirtyPill.label.AnchorPoint = Vector2.new(1, 0.5); c.dirtyPill.label.Position = UDim2.new(1, -196, 0.5, 0)
		local preview = c.ui.makeButton("Preview", header, { width = 96, height = 28 })
		preview.AnchorPoint = Vector2.new(1, 0.5); preview.Position = UDim2.new(1, -66, 0.5, 0)
		c.ui.addTooltip(preview, "Select models in Explorer, then see exactly which icons this workflow will make — nothing is captured yet.")
		preview.MouseButton1Click:Connect(dryRun)
		local save = c.ui.makeButton("Save", header, { width = 56, height = 28, variant = "primary" })
		save.AnchorPoint = Vector2.new(1, 0.5); save.Position = UDim2.new(1, -4, 0.5, 0); save.MouseButton1Click:Connect(commitDraft)
		local divider = Instance.new("Frame")
		divider.Position = UDim2.new(0, 190, 0, 48); divider.Size = UDim2.new(0, 1, 1, -48); divider.BorderSizePixel = 0; Theme.mark(divider, "headerBg"); divider.Parent = root
		c.listScroll = makeScroll(root, UDim2.fromOffset(0, 48), UDim2.new(0, 190, 1, -48))
		c.boardScroll = makeScroll(root, UDim2.fromOffset(191, 48), UDim2.new(1, -191, 1, -48))
		setDirty(false)
	end

	local handle = {}

	function handle.open(workflowId)
		ensureBuilt()
		widget.Enabled = true
		local workflow = workflowId and store.get(workflowId) or nil
		if not workflow then workflow = store.list()[1] end
		if not workflow then
			if c.draft then
				-- Nothing saved yet but an unsaved draft is open: keep it.
				rebuildAll()
				return
			end
			-- First run: hand over a filled-in example instead of a blank board.
			selectWorkflow(starterWorkflow())
			setDirty(true)
			setStatus("Here's an example recipe to start from — change it, then press Save.")
			return
		end
		if c.draft and c.draft.id == workflow.id then
			-- Reopening the same workflow keeps unsaved edits instead of clobbering them.
			rebuildAll()
			return
		end
		requestSelectWorkflow(workflow)
	end

	function handle.openNew()
		-- With nothing saved, Batch's "New" is the only way in (its "Edit
		-- workflow" is disabled), so it must land on the example too.
		if #store.list() == 0 then
			handle.open(nil)
			return
		end
		ensureBuilt()
		widget.Enabled = true
		requestSelectWorkflow(Schema.defaultWorkflow("New workflow"), {
			markDirty = true, status = "New workflow — add steps below, then press Save.",
		})
	end

	function handle.refresh()
		if c.built then rebuildAll() end
	end

	function handle.onClose()
		if closeDryRun then closeDryRun() end
		if c.ui then pcall(c.ui.closeMenus) end
	end

	return handle
end

return WorkflowEditor
