--!nocheck
-- WorkflowEditor: structured Capture Workflow board.
--
-- This deliberately avoids an unrestricted node graph. The fixed target and
-- Review anchors, ordered output groups, finite variant tables, and typed
-- property inspector keep execution obvious and make invalid graphs impossible.

local Selection = game:GetService("Selection")
local HttpService = game:GetService("HttpService")

local Theme = require(script.Parent.Theme)

local WorkflowEditor = {}
local makeScroll

local function dryRunChangeSummary(job): string
	if not job.changes or #job.changes == 0 then return "Original model · no temporary changes" end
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
	local back = ui.makeButton("Back to workflow", toolbar, { width = 116, height = 28 })
	back.Position = UDim2.fromOffset(10, 10); back.ZIndex = 52
	local summary = ui.makeLabel(string.format("%d ready · %d skipped · %.1f MB",
		#plan.jobs, #plan.skipped, plan.totalBytes / 1048576), toolbar, { size = 12, weight = Enum.FontWeight.SemiBold })
	summary.Position = UDim2.fromOffset(138, 0); summary.Size = UDim2.new(1, -480, 1, 0); summary.ZIndex = 52
	local capture = ui.makeButton("Continue to Batch Export", toolbar, { width = 178, height = 28, variant = "primary" })
	capture.AnchorPoint = Vector2.new(1, 0); capture.Position = UDim2.new(1, -10, 0, 10); capture.ZIndex = 52
	local canCapture = not plan.blocking and #plan.jobs > 0 and callbacks.capture ~= nil
	capture.Active = canCapture; capture.AutoButtonColor = canCapture; capture.TextTransparency = if canCapture then 0 else 0.45

	local controls = Instance.new("Frame")
	controls.Position = UDim2.fromOffset(10, 58); controls.Size = UDim2.new(1, -20, 0, 30)
	controls.BackgroundTransparency = 1; controls.ZIndex = 51; controls.Parent = frame
	local search = ui.makeTextBox(c.drySearch or "", controls, { width = 230, height = 28, placeholder = "Search target, output, group…" })
	search.ZIndex = 52
	local filter = ui.makeSegmented(controls, {
		options = { "All", "Ready", "Skipped", "Warnings", "Errors" }, default = c.dryFilter or "All",
		onChange = function(value) c.dryFilter = value; buildDryRunSurface(c, callbacks) end,
	})
	filter.frame.Position = UDim2.fromOffset(240, 2); filter.frame.Size = UDim2.new(1, -430, 0, 26); filter.frame.ZIndex = 52
	local grouping = ui.makeSegmented(controls, {
		options = { "Target", "Group" }, default = c.dryGrouping or "Target",
		onChange = function(value) c.dryGrouping = value; buildDryRunSurface(c, callbacks) end,
	})
	grouping.frame.AnchorPoint = Vector2.new(1, 0); grouping.frame.Position = UDim2.new(1, 0, 0, 2)
	grouping.frame.Size = UDim2.fromOffset(180, 26); grouping.frame.ZIndex = 52
	search.FocusLost:Connect(function()
		c.drySearch = search.Text; buildDryRunSurface(c, callbacks)
	end)

	local scroll = makeScroll(frame, UDim2.fromOffset(0, 96), UDim2.new(1, 0, 1, -96))
	scroll.ZIndex = 51; ui.padding(scroll, 10); ui.vlist(scroll, 6)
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
			group = skipped.groupLabel or "Target conditions", detail = skipped.reason,
		})
	end
	for _, diagnostic in plan.diagnostics do
		table.insert(entries, {
			status = diagnostic.severity == "error" and "Error" or "Warning",
			source = diagnostic.source, name = diagnostic.source and diagnostic.source.Name or "Workflow",
			groupId = diagnostic.groupId, group = diagnostic.groupId and (groupNames[diagnostic.groupId] or "Output group") or "Workflow",
			detail = diagnostic.message,
		})
	end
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
			local edit = ui.makeButton(if entry.groupId then "Edit group" else "Edit rules", row, { width = 94, height = 24, size = 11 })
			edit.AnchorPoint = Vector2.new(1, 0.5); edit.Position = UDim2.new(1, -6, 0.5, 0)
			edit.MouseButton1Click:Connect(function()
				if entry.groupId then callbacks.editGroup(entry.groupId) else callbacks.editTarget() end
			end)
		end
	end
	if #filtered == 0 then
		local empty = ui.makeLabel("No preflight results match these filters.", scroll, { size = 12, role = "dimText", height = 40 })
		empty.LayoutOrder = 1; empty.TextXAlignment = Enum.TextXAlignment.Center
	end
	back.MouseButton1Click:Connect(callbacks.close)
	capture.MouseButton1Click:Connect(function() if canCapture then callbacks.capture() end end)
end

local function showTextModal(c, opts)
	if c.modalFrame then c.modalFrame:Destroy() end
	local shade = Instance.new("Frame")
	shade.Size = UDim2.fromScale(1, 1); shade.BorderSizePixel = 0; shade.BackgroundColor3 = Color3.new()
	shade.BackgroundTransparency = 0.25; shade.ZIndex = 100; shade.Parent = c.root; c.modalFrame = shade
	local card = Instance.new("Frame")
	card.AnchorPoint = Vector2.new(0.5, 0.5); card.Position = UDim2.fromScale(0.5, 0.5)
	card.Size = UDim2.new(0.72, 0, 0.72, 0); card.BorderSizePixel = 0; card.ZIndex = 101
	Theme.mark(card, "surfaceBg"); c.ui.corner(card, 5); c.ui.themedStroke(card, "border"); card.Parent = shade
	local title = c.ui.makeLabel(opts.title, card, { size = 15, weight = Enum.FontWeight.Bold })
	title.Position = UDim2.fromOffset(14, 8); title.Size = UDim2.new(1, -28, 0, 26); title.ZIndex = 102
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
	local function close() if shade.Parent then shade:Destroy() end; if c.modalFrame == shade then c.modalFrame = nil end end
	cancel.MouseButton1Click:Connect(close)
	action.MouseButton1Click:Connect(function() if opts.onAction then opts.onAction(box.Text, box, close) end end)
	if opts.focus then task.defer(function() if box.Parent then box:CaptureFocus() end end) end
	return box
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

local function targetRootFor(leaf, selected)
	for _, candidate in selected do
		if (candidate:IsA("Model") or candidate:IsA("BasePart"))
			and (leaf == candidate or leaf:IsDescendantOf(candidate)) then
			return candidate
		end
	end
	local cursor = leaf
	while cursor do
		if cursor:IsA("Model") then return cursor end
		cursor = cursor.Parent
	end
	return if leaf:IsA("BasePart") then leaf else nil
end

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
		inspectorScroll = nil,
		statusLabel = nil,
		dirtyPill = nil,
		draft = nil,
		selectedGroupId = nil,
		selectedMode = "workflow",
		dirty = false,
		deleteArmed = false,
		groupCards = {},
		dryPlan = nil,
		drySources = nil,
		dryRunFrame = nil,
		dryFilter = "All",
		dryGrouping = "Target",
		drySearch = "",
	}

	local rebuildAll, rebuildList, rebuildBoard, rebuildInspector
	local closeDryRun

	local function setStatus(text, isError)
		if not c.statusLabel then return end
		c.statusLabel.Text = text or ""
		Theme.mark(c.statusLabel, if isError then "errorText" else "subText")
	end

	local function setDirty(value)
		c.dirty = value == true
		if c.dirtyPill then
			c.dirtyPill.setState(if c.dirty then "warning" else "success", if c.dirty then "Unsaved" else "Saved")
		end
	end

	local function selectWorkflow(workflow)
		if closeDryRun then closeDryRun() end
		c.draft = Schema.deepCopy(workflow)
		c.selectedGroupId = nil
		c.selectedMode = "workflow"
		c.deleteArmed = false
		setDirty(false)
		rebuildAll()
	end

	local function selectedGroup()
		if not c.draft or not c.selectedGroupId then return nil end
		for _, group in c.draft.groups do if group.id == c.selectedGroupId then return group end end
		return nil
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
		selectWorkflow(copy); setDirty(true); setStatus("Duplicated workflow. Save when ready.")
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
		if not ok then setStatus("Could not save workflow: " .. tostring(err), true); return false end
		c.draft = Schema.deepCopy(clean)
		setDirty(false)
		setStatus("Saved " .. clean.name .. ".")
		if deps.onSaved then deps.onSaved(clean) end
		rebuildList()
		return true
	end

	local function exportWorkflowJson()
		local clean = Schema.sanitize(c.draft)
		local ok, encoded = pcall(HttpService.JSONEncode, HttpService, clean)
		if not ok then setStatus("Could not encode workflow JSON: " .. tostring(encoded), true); return end
		showTextModal(c, {
			title = "Export workflow JSON", text = encoded, readOnly = true,
			hint = "Primitive-only PixelForge workflow data. Copy it to share or archive this workflow.",
			actionLabel = "Copy JSON",
			onAction = function(text, box)
				local copied = setclipboard and pcall(setclipboard, text)
				if copied then setStatus("Workflow JSON copied.")
				else box.TextEditable = true; box:CaptureFocus(); box.CursorPosition = #box.Text + 1; box.SelectionStart = 1; setStatus("JSON selected. Press Ctrl+C.") end
			end,
		})
	end

	local function importWorkflowJson()
		showTextModal(c, {
			title = "Import workflow JSON", text = "", focus = true,
			hint = "Paste exported PixelForge JSON. It is sanitized into declarative data; code and unknown fields are discarded.",
			actionLabel = "Import",
			onAction = function(text, _, close)
				local ok, decoded = pcall(HttpService.JSONDecode, HttpService, text)
				if not ok then setStatus("Invalid workflow JSON: " .. tostring(decoded), true); return end
				local clean = Schema.sanitize(decoded)
				if not clean then setStatus("That JSON is not a valid workflow.", true); return end
				clean.id = Schema.newId("workflow"); clean.name = clean.name .. " imported"
				for index, group in clean.groups do clean.groups[index] = freshenGroup(group) end
				selectWorkflow(clean); setDirty(true); close(); setStatus("Imported workflow. Review it, then Save.")
			end,
		})
	end

	local function pasteVariantMatrix(group)
		showTextModal(c, {
			title = "Paste variant matrix", text = "", focus = true,
			hint = "Paste TSV from a spreadsheet, or simple CSV. First column is the variant label; remaining headers become matrix tokens. Import replaces the current rows.",
			actionLabel = "Replace rows",
			onAction = function(text, _, close)
				local lines = text:gsub("\r\n", "\n"):gsub("\r", "\n"):split("\n")
				while #lines > 0 and lines[#lines]:match("^%s*$") do table.remove(lines) end
				if #lines < 2 then setStatus("Paste a header and at least one data row.", true); return end
				local delimiter = lines[1]:find("\t", 1, true) and "\t" or ","
				local headers = lines[1]:split(delimiter)
				if #headers < 2 then setStatus("The matrix needs a Variant column and at least one value column.", true); return end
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
				if #rows == 0 then setStatus("The pasted matrix has no data rows.", true); return end
				group.columns = columns; group.rows = rows; setDirty(true); close(); rebuildInspector(); rebuildBoard()
				setStatus(string.format("Imported %d variants and %d columns.", #rows, #columns))
			end,
		})
	end

	local function addGroup(kind)
		if not c.draft then return end
		local group = Schema.defaultGroup(kind)
		table.insert(c.draft.groups, group)
		c.selectedGroupId = group.id
		c.selectedMode = "group"
		setDirty(true)
		rebuildBoard(); rebuildInspector()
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
		c.selectedGroupId = nil
		c.selectedMode = "workflow"
		setDirty(true); rebuildBoard(); rebuildInspector()
	end

	local function selectionForSelector(requireProperties: boolean?): (any?, any?, string?)
		local selected = Selection:Get()
		if #selected == 0 then return nil, nil, "Select a visual instance in Explorer first." end
		local leaf = selected[#selected]
		local root = targetRootFor(leaf, selected)
		if not root then return nil, nil, "Select an instance inside a Model, or a BasePart target." end
		local properties = Schema.allowedProperties(leaf)
		if requireProperties and #properties == 0 then
			return nil, nil, leaf.ClassName .. " has no workflow-safe visual properties."
		end
		local selector, selectorError = Schema.selectorFromInstances(root, leaf)
		if not selector then return nil, nil, selectorError end
		return selector, properties, nil
	end

	local function selectionForProperty(): (any?, any?, string?)
		return selectionForSelector(true)
	end

	local function addChangeFromSelection()
		local group = selectedGroup()
		if not group then return end
		local selector, properties, err = selectionForProperty()
		if not selector then setStatus(err, true); return end
		local change = {
			id = Schema.newId("change"),
			selector = selector,
			property = properties[1],
			valueTemplate = if group.kind == "variants" then "{" .. group.columns[1].key .. "}" else "",
			_propertyOptions = properties,
		}
		table.insert(group.changes, change)
		setDirty(true)
		setStatus("Added " .. selector.displayPath .. ". Choose its property and value.")
		rebuildInspector(); rebuildBoard()
	end

	local function dryRun()
		if not c.draft then return end
		local selected = Selection:Get()
		local sources = {}
		local seen = {}
		for _, instance in selected do
			local root = targetRootFor(instance, selected)
			if root and not seen[root] then seen[root] = true; table.insert(sources, root) end
		end
		if #sources == 0 then
			setStatus("Select a sample Model or Part in Explorer for the dry run.", true)
			return
		end
		local plan = compile(c.draft, sources)
		c.dryPlan = plan
		c.drySources = sources
		local errors, warnings = 0, 0
		for _, diagnostic in plan.diagnostics do
			if diagnostic.severity == "error" then errors += 1 else warnings += 1 end
		end
		if errors > 0 then
			setStatus(string.format("Dry run: %d error%s, %d warning%s. %s", errors,
				if errors == 1 then "" else "s", warnings, if warnings == 1 then "" else "s",
				plan.diagnostics[1] and plan.diagnostics[1].message or ""), true)
		else
			setStatus(string.format("Dry run passed: %d output%s, %d skipped, about %.1f MB.",
				#plan.jobs, if #plan.jobs == 1 then "" else "s", #plan.skipped, plan.totalBytes / 1048576))
		end
		buildDryRunSurface(c, {
			close = function() closeDryRun() end,
			editGroup = function(groupId)
				closeDryRun()
				c.selectedMode = "group"; c.selectedGroupId = groupId; rebuildInspector(); rebuildBoard()
			end,
			editTarget = function()
				closeDryRun()
				c.selectedMode = "condition"; c.selectedGroupId = nil; rebuildInspector(); rebuildBoard()
			end,
			capture = deps.onCaptureRequested and function()
				if c.dirty and not commitDraft() then return end
				deps.onCaptureRequested(c.draft.id, c.drySources)
			end or nil,
		})
	end

	closeDryRun = function()
		if c.dryRunFrame then c.dryRunFrame:Destroy(); c.dryRunFrame = nil end
		c.dryPlan = nil; c.drySources = nil
		if c.ui then pcall(c.ui.closeMenus) end
	end

	local function makeAnchor(text, subtitle, parent, order)
		local panel = c.ui.makePanel(parent, { order = order, gap = 2 })
		local title = c.ui.makeLabel(text, panel.content, { size = 13, weight = Enum.FontWeight.SemiBold })
		title.LayoutOrder = 1
		local sub = c.ui.makeLabel(subtitle, panel.content, { size = 11, role = "dimText", wrap = true, autoHeight = true })
		sub.LayoutOrder = 2
		return panel
	end

	rebuildList = function()
		if not c.listScroll then return end
		c.listScroll:ClearAllChildren()
		c.ui.padding(c.listScroll, 8)
		c.ui.vlist(c.listScroll, 6)
		local heading = c.ui.makeLabel("WORKFLOWS", c.listScroll, { size = 10, role = "dimText", height = 18 })
		heading.LayoutOrder = 1
		local newButton = c.ui.makeButton("New workflow", c.listScroll, { height = 28 })
		newButton.LayoutOrder = 2
		c.ui.addButtonIcon(newButton, "folderPlus", { size = 11 })
		newButton.MouseButton1Click:Connect(function()
			selectWorkflow(Schema.defaultWorkflow("New workflow"))
			setDirty(true)
		end)
		for index, workflow in store.list() do
			local button = c.ui.makeButton(workflow.name, c.listScroll, {
				height = 28,
				variant = c.draft and c.draft.id == workflow.id and "primary" or "default",
			})
			button.LayoutOrder = 10 + index
			button.TextXAlignment = Enum.TextXAlignment.Left
			c.ui.padding(button, 8, 0, 6, 0)
			button.MouseButton1Click:Connect(function() selectWorkflow(workflow) end)
		end
	end

	rebuildBoard = function()
		if not c.boardScroll or not c.draft then return end
		c.boardScroll:ClearAllChildren()
		c.groupCards = {}
		c.ui.padding(c.boardScroll, 18)
		c.ui.vlist(c.boardScroll, 10)
		makeAnchor("Every queued target", "Each output begins from a disposable clone of the original.", c.boardScroll, 1)

		local condition = c.ui.makePanel(c.boardScroll, { title = "Target conditions", order = 2, gap = 3 })
		condition.frame.Active = true
		local targetRuleCount = #(c.draft.targetCondition and c.draft.targetCondition.rules or {})
		local ruleText = c.ui.makeLabel(
			if targetRuleCount > 0 then string.format("Include targets when %s of %d rule%s match",
				c.draft.targetCondition.mode, targetRuleCount, if targetRuleCount == 1 then "" else "s")
			else "No target conditions — every valid target continues",
			condition.content, { size = 12, role = targetRuleCount > 0 and "text" or "dimText", wrap = true, autoHeight = true })
		ruleText.LayoutOrder = 1
		condition.frame.InputBegan:Connect(function(input)
			if input.UserInputType == Enum.UserInputType.MouseButton1 then
				c.selectedMode = "condition"; c.selectedGroupId = nil; rebuildInspector()
			end
		end)

		for index, group in c.draft.groups do
			local panel = c.ui.makePanel(c.boardScroll, {
				title = string.format("%d  %s", index, group.name), order = 10 + index, gap = 4,
			})
			panel.frame.Active = true
			c.groupCards[group.id] = panel.frame
			local meta = c.ui.makeLabel(string.format("%s · %s · %s",
				if group.kind == "variants" then string.format("%d variants × %d fields", #group.rows, #group.columns) else "1 output",
				group.presetName, group.nameTemplate), panel.content, {
				size = 11, role = "subText", wrap = true, autoHeight = true,
			})
			meta.LayoutOrder = 1
			local groupRuleCount = #(group.condition and group.condition.rules or {})
			if groupRuleCount > 0 then
				local conditions = c.ui.makeLabel(string.format("Runs when %s of %d condition%s match",
					group.condition.mode, groupRuleCount, if groupRuleCount == 1 then "" else "s"), panel.content, {
					size = 11, role = "linkText", height = 16,
				})
				conditions.LayoutOrder = 2
			end
			if #group.changes == 0 then
				local unchanged = c.ui.makeLabel("Original model · no temporary changes", panel.content, {
					size = 11, role = "dimText", height = 16,
				})
				unchanged.LayoutOrder = 2 + (if groupRuleCount > 0 then 1 else 0)
			else
				for ci, change in group.changes do
					local changeLabel = c.ui.makeLabel(string.format("%s.%s ← %s",
						change.selector.displayPath, change.property, change.valueTemplate), panel.content, {
						size = 11, role = "dimText", height = 16,
					})
					changeLabel.LayoutOrder = 1 + ci + (if groupRuleCount > 0 then 1 else 0)
				end
			end
			local controls = panel.titleRow
			local up = c.ui.makeGlyphButton("↑", controls, { size = 20, glyphSize = 12 })
			up.AnchorPoint = Vector2.new(1, 0.5); up.Position = UDim2.new(1, -44, 0.5, 0); up.ZIndex = 4
			local down = c.ui.makeGlyphButton("↓", controls, { size = 20, glyphSize = 12 })
			down.AnchorPoint = Vector2.new(1, 0.5); down.Position = UDim2.new(1, -22, 0.5, 0); down.ZIndex = 4
			local remove = c.ui.makeGlyphButton("✕", controls, { size = 20, glyphSize = 10 })
			remove.AnchorPoint = Vector2.new(1, 0.5); remove.Position = UDim2.new(1, 0, 0.5, 0); remove.ZIndex = 4
			up.MouseButton1Click:Connect(function() moveGroup(group.id, -1) end)
			down.MouseButton1Click:Connect(function() moveGroup(group.id, 1) end)
			remove.MouseButton1Click:Connect(function() deleteGroup(group.id) end)
			panel.frame.InputBegan:Connect(function(input)
				if input.UserInputType == Enum.UserInputType.MouseButton1 then
					c.selectedMode = "group"; c.selectedGroupId = group.id; rebuildInspector()
				end
			end)
		end

		local addRow = Instance.new("Frame")
		addRow.BackgroundTransparency = 1
		addRow.Size = UDim2.new(1, 0, 0, 28)
		addRow.LayoutOrder = 1000
		addRow.Parent = c.boardScroll
		local addCapture = c.ui.makeButton("+ Capture", addRow, { height = 28 })
		addCapture.Size = UDim2.new(0.5, -3, 1, 0)
		local addVariants = c.ui.makeButton("+ Variants", addRow, { height = 28 })
		addVariants.Position = UDim2.new(0.5, 3, 0, 0); addVariants.Size = UDim2.new(0.5, -3, 1, 0)
		addCapture.MouseButton1Click:Connect(function() addGroup("capture") end)
		addVariants.MouseButton1Click:Connect(function() addGroup("variants") end)
		makeAnchor("Review", "Every success, skip, warning, and failure remains visible before export.", c.boardScroll, 1100)
	end

	local function inspectorLabel(text, order)
		local label = c.ui.makeLabel(text, c.inspectorScroll, { size = 11, role = "dimText", height = 16 })
		label.LayoutOrder = order
		return label
	end

	local CONDITION_KIND_LABELS = {
		Tag = "tag", Name = "name", Class = "class", Attribute = "attribute",
		["Explorer exists"] = "descendant", ["Explorer property"] = "property",
	}
	local CONDITION_KIND_NAMES = {
		tag = "Tag", name = "Name", class = "Class", attribute = "Attribute",
		descendant = "Explorer exists", property = "Explorer property",
	}
	local TEXT_OPERATORS = { "equals", "notEquals", "contains", "startsWith", "endsWith" }
	local VALUE_OPERATORS = { "equals", "notEquals", "greaterThan", "greaterOrEqual", "lessThan", "lessOrEqual" }

	local function buildConditionEditor(conditionData, title, order)
		conditionData.mode = conditionData.mode == "any" and "any" or "all"
		conditionData.rules = conditionData.rules or {}
		inspectorLabel(title, order); order += 1
		local mode = c.ui.makeSegmented(c.inspectorScroll, {
			options = { "all", "any" }, default = conditionData.mode,
			onChange = function(value)
				conditionData.mode = value; setDirty(true); rebuildBoard()
			end,
		})
		mode.frame.LayoutOrder = order; order += 1
		for ruleIndex, rule in conditionData.rules do
			local panel = c.ui.makePanel(c.inspectorScroll, {
				title = (rule.negate and "NOT · " or "") .. (CONDITION_KIND_NAMES[rule.kind] or rule.kind),
				order = order, gap = 4,
			})
			order += 1
			local negate = c.ui.makeCheckbox(panel.content, {
				label = "Not — invert this rule", default = rule.negate,
				onChange = function(value) rule.negate = value; setDirty(true); rebuildInspector(); rebuildBoard() end,
			})
			negate.frame.LayoutOrder = 1
			local kind = c.ui.makeDropdown(panel.content, {
				label = "Rule", options = { "Tag", "Name", "Class", "Attribute", "Explorer exists", "Explorer property" },
				default = CONDITION_KIND_NAMES[rule.kind] or "Tag",
				onChange = function(label)
					local replacement = Schema.defaultConditionRule(CONDITION_KIND_LABELS[label])
					replacement.id = rule.id
					if replacement.kind == "descendant" or replacement.kind == "property" then
						local selector, properties, selectorError = selectionForSelector(replacement.kind == "property")
						if not selector then setStatus(selectorError, true); rebuildInspector(); return end
						replacement.selector = selector
						if replacement.kind == "property" then
							replacement.property = properties[1]; replacement._propertyOptions = properties
						end
					end
					conditionData.rules[ruleIndex] = replacement
					setDirty(true); rebuildInspector(); rebuildBoard()
				end,
			})
			kind.frame.LayoutOrder = 2
			local fieldOrder = 3
			if rule.kind == "tag" then
				local key = c.ui.makeTextBox(rule.key, panel.content, { fullWidth = true, height = 24, placeholder = "Tag name" })
				key.LayoutOrder = fieldOrder
				key.FocusLost:Connect(function() rule.key = key.Text; setDirty(true) end)
			elseif rule.kind == "name" or rule.kind == "class" then
				local operator = c.ui.makeDropdown(panel.content, {
					label = "Compare", options = TEXT_OPERATORS, default = rule.operator,
					onChange = function(value) rule.operator = value; setDirty(true) end,
				})
				operator.frame.LayoutOrder = fieldOrder; fieldOrder += 1
				local value = c.ui.makeTextBox(rule.value, panel.content, {
					fullWidth = true, height = 24, placeholder = if rule.kind == "class" then "Model or Part" else "Name",
				})
				value.LayoutOrder = fieldOrder
				value.FocusLost:Connect(function() rule.value = value.Text; setDirty(true) end)
			elseif rule.kind == "attribute" then
				local key = c.ui.makeTextBox(rule.key, panel.content, { fullWidth = true, height = 24, placeholder = "Attribute name" })
				key.LayoutOrder = fieldOrder; fieldOrder += 1
				key.FocusLost:Connect(function() rule.key = key.Text; setDirty(true) end)
				local operator = c.ui.makeDropdown(panel.content, {
					label = "Compare", options = { "exists", "equals", "notEquals", "greaterThan", "greaterOrEqual", "lessThan", "lessOrEqual" },
					default = rule.operator, onChange = function(value) rule.operator = value; setDirty(true); rebuildInspector() end,
				})
				operator.frame.LayoutOrder = fieldOrder; fieldOrder += 1
				if rule.operator ~= "exists" then
					local value = c.ui.makeTextBox(rule.value, panel.content, { fullWidth = true, height = 24, placeholder = "Comparison value" })
					value.LayoutOrder = fieldOrder
					value.FocusLost:Connect(function() rule.value = value.Text; setDirty(true) end)
				end
			elseif rule.kind == "descendant" then
				local path = rule.selector and rule.selector.displayPath or "Missing Explorer path"
				local label = c.ui.makeLabel(path .. " · exists", panel.content, { size = 11, role = "subText", wrap = true, autoHeight = true })
				label.LayoutOrder = fieldOrder
			elseif rule.kind == "property" then
				local path = rule.selector and rule.selector.displayPath or "Missing Explorer path"
				local label = c.ui.makeLabel(path, panel.content, { size = 11, role = "subText", wrap = true, autoHeight = true })
				label.LayoutOrder = fieldOrder; fieldOrder += 1
				local property = c.ui.makeDropdown(panel.content, {
					label = "Property", options = rule._propertyOptions or { rule.property }, default = rule.property,
					onChange = function(value) rule.property = value; setDirty(true) end,
				})
				property.frame.LayoutOrder = fieldOrder; fieldOrder += 1
				local operator = c.ui.makeDropdown(panel.content, {
					label = "Compare", options = VALUE_OPERATORS, default = rule.operator,
					onChange = function(value) rule.operator = value; setDirty(true) end,
				})
				operator.frame.LayoutOrder = fieldOrder; fieldOrder += 1
				local value = c.ui.makeTextBox(rule.value, panel.content, { fullWidth = true, height = 24, placeholder = "Comparison value" })
				value.LayoutOrder = fieldOrder
				value.FocusLost:Connect(function() rule.value = value.Text; setDirty(true) end)
			end
			local remove = c.ui.makeGlyphButton("✕", panel.titleRow, { size = 20, glyphSize = 9 })
			remove.AnchorPoint = Vector2.new(1, 0.5); remove.Position = UDim2.new(1, 0, 0.5, 0)
			remove.MouseButton1Click:Connect(function()
				table.remove(conditionData.rules, ruleIndex); setDirty(true); rebuildInspector(); rebuildBoard()
			end)
		end
		local addKind = "Tag"
		local addType = c.ui.makeDropdown(c.inspectorScroll, {
			label = "New rule", options = { "Tag", "Name", "Class", "Attribute", "Explorer exists", "Explorer property" },
			default = addKind, onChange = function(value) addKind = value end,
		})
		addType.frame.LayoutOrder = order; order += 1
		local add = c.ui.makeButton("Add condition", c.inspectorScroll, { height = 26 })
		add.LayoutOrder = order; order += 1
		add.MouseButton1Click:Connect(function()
			local rule = Schema.defaultConditionRule(CONDITION_KIND_LABELS[addKind])
			if rule.kind == "descendant" or rule.kind == "property" then
				local selector, properties, selectorError = selectionForSelector(rule.kind == "property")
				if not selector then setStatus(selectorError, true); return end
				rule.selector = selector
				if rule.kind == "property" then rule.property = properties[1]; rule._propertyOptions = properties end
			end
			table.insert(conditionData.rules, rule); setDirty(true); rebuildInspector(); rebuildBoard()
		end)
		return order
	end

	rebuildInspector = function()
		if not c.inspectorScroll or not c.draft then return end
		c.inspectorScroll:ClearAllChildren()
		c.ui.padding(c.inspectorScroll, 12)
		c.ui.vlist(c.inspectorScroll, 7)
		local heading = c.ui.makeLabel(
			if c.selectedMode == "group" and selectedGroup() then "OUTPUT GROUP"
			elseif c.selectedMode == "condition" then "TARGET RULE" else "WORKFLOW",
			c.inspectorScroll, { size = 10, role = "dimText", height = 18 })
		heading.LayoutOrder = 1

		if c.selectedMode == "condition" then
			c.ui.makeLabel("Only targets matching these rules enter the workflow. Non-matches remain visible in Review with the reason.",
				c.inspectorScroll, { size = 11, role = "subText", wrap = true, autoHeight = true }).LayoutOrder = 2
			buildConditionEditor(c.draft.targetCondition, "INCLUDE TARGET WHEN", 3)
			return
		end

		local group = selectedGroup()
		if not group then
			inspectorLabel("Workflow name", 2)
			local nameBox = c.ui.makeTextBox(c.draft.name, c.inspectorScroll, {
				fullWidth = true, height = 26, mono = false,
			})
			nameBox.LayoutOrder = 3
			nameBox.FocusLost:Connect(function()
				local name = nameBox.Text:gsub("^%s+", ""):gsub("%s+$", "")
				if name == "" then name = "Workflow" end
				c.draft.name = name; nameBox.Text = name; setDirty(true); rebuildList()
			end)
			c.ui.makeLabel("Select a target rule or output card to edit it. Use the arrow buttons to reorder outputs.",
				c.inspectorScroll, { size = 11, role = "subText", wrap = true, autoHeight = true }).LayoutOrder = 4
			local duplicate = c.ui.makeButton("Duplicate workflow", c.inspectorScroll, { height = 28 })
			duplicate.LayoutOrder = 5; duplicate.MouseButton1Click:Connect(duplicateCurrentWorkflow)
			local export = c.ui.makeButton("Export JSON", c.inspectorScroll, { height = 28 })
			export.LayoutOrder = 6; export.MouseButton1Click:Connect(exportWorkflowJson)
			local import = c.ui.makeButton("Import JSON", c.inspectorScroll, { height = 28 })
			import.LayoutOrder = 7; import.MouseButton1Click:Connect(importWorkflowJson)
			if store.get(c.draft.id) then
				local remove = c.ui.makeButton(if c.deleteArmed then "Confirm delete" else "Delete workflow", c.inspectorScroll, {
					height = 28, variant = "danger",
				})
				remove.LayoutOrder = 8
				remove.MouseButton1Click:Connect(function()
					if not c.deleteArmed then c.deleteArmed = true; rebuildInspector(); return end
					local ok, err = store.remove(c.draft.id)
					if not ok then setStatus("Could not delete workflow: " .. tostring(err), true); return end
					local nextWorkflow = store.list()[1] or Schema.defaultWorkflow("New workflow")
					selectWorkflow(nextWorkflow)
					if not store.get(nextWorkflow.id) then setDirty(true)
					elseif deps.onSaved then deps.onSaved(nextWorkflow) end
				end)
			end
			return
		end

		inspectorLabel("Group name", 2)
		local groupName = c.ui.makeTextBox(group.name, c.inspectorScroll, { fullWidth = true, height = 26, mono = false })
		groupName.LayoutOrder = 3
		groupName.FocusLost:Connect(function()
			local value = groupName.Text:gsub("^%s+", ""):gsub("%s+$", "")
			group.name = value ~= "" and value or (if group.kind == "variants" then "Variants" else "Capture")
			setDirty(true); rebuildBoard()
		end)
		local preset = c.ui.makeDropdown(c.inspectorScroll, {
			label = "Preset", options = getPresetNames, default = group.presetName,
			onChange = function(value) group.presetName = value; setDirty(true); rebuildBoard() end,
		})
		preset.frame.LayoutOrder = 4
		local tokenNames = { "{name}", "{parent}", "{index}", "{group}", "{variant}", "{date}" }
		if group.kind == "variants" then
			for _, column in group.columns or {} do table.insert(tokenNames, "{" .. column.key .. "}") end
		end
		inspectorLabel("Output name · " .. table.concat(tokenNames, " "), 5)
		local outputName = c.ui.makeTextBox(group.nameTemplate, c.inspectorScroll, { fullWidth = true, height = 26 })
		outputName.LayoutOrder = 6
		outputName.FocusLost:Connect(function()
			local value = outputName.Text:gsub("^%s+", ""):gsub("%s+$", "")
			group.nameTemplate = value ~= "" and value or "{name}"
			outputName.Text = group.nameTemplate; setDirty(true); rebuildBoard()
		end)

		local order = 10
		local groupActions = Instance.new("Frame")
		groupActions.BackgroundTransparency = 1; groupActions.Size = UDim2.new(1, 0, 0, 28)
		groupActions.LayoutOrder = 7; groupActions.Parent = c.inspectorScroll
		local duplicateGroup = c.ui.makeButton("Duplicate group", groupActions, { height = 28, size = 11 })
		duplicateGroup.Size = UDim2.new(0.5, -3, 1, 0)
		duplicateGroup.MouseButton1Click:Connect(function()
			local copy = freshenGroup(group); copy.name = copy.name .. " copy"
			local index = table.find(c.draft.groups, group) or #c.draft.groups
			table.insert(c.draft.groups, index + 1, copy); c.selectedGroupId = copy.id
			setDirty(true); rebuildBoard(); rebuildInspector()
		end)
		local saveTemplate = c.ui.makeButton("Save template", groupActions, { height = 28, size = 11 })
		saveTemplate.Position = UDim2.new(0.5, 3, 0, 0); saveTemplate.Size = UDim2.new(0.5, -3, 1, 0)
		saveTemplate.MouseButton1Click:Connect(function()
			local ok, templateError = store.saveTemplate(group.name, group)
			setStatus(if ok then "Saved reusable group template '" .. group.name .. "'." else "Could not save template: " .. tostring(templateError), not ok)
			if ok then rebuildInspector() end
		end)
		local templates = store.listTemplates()
		if #templates > 0 then
			local selectedTemplate = templates[1].id
			local templateNames = {}; local idsByName = {}
			for _, template in templates do table.insert(templateNames, template.name); idsByName[template.name] = template.id end
			local templateDrop = c.ui.makeDropdown(c.inspectorScroll, {
				label = "Add template", options = templateNames, default = templates[1].name,
				onChange = function(name) selectedTemplate = idsByName[name] end,
			})
			templateDrop.frame.LayoutOrder = 8
			local addTemplate = c.ui.makeButton("Insert template after this group", c.inspectorScroll, { height = 26 })
			addTemplate.LayoutOrder = 9
			addTemplate.MouseButton1Click:Connect(function()
				for _, template in store.listTemplates() do
					if template.id == selectedTemplate then
						local copy = freshenGroup(template.group)
						local index = table.find(c.draft.groups, group) or #c.draft.groups
						table.insert(c.draft.groups, index + 1, copy); c.selectedGroupId = copy.id
						setDirty(true); rebuildBoard(); rebuildInspector(); return
					end
				end
			end)
			local deleteTemplate = c.ui.makeButton("Delete selected template", c.inspectorScroll, { height = 24, variant = "danger", size = 11 })
			deleteTemplate.LayoutOrder = 10
			deleteTemplate.MouseButton1Click:Connect(function()
				local ok, templateError = store.removeTemplate(selectedTemplate)
				setStatus(if ok then "Deleted group template." else "Could not delete template: " .. tostring(templateError), not ok)
				if ok then rebuildInspector() end
			end)
		end
		order = buildConditionEditor(group.condition, "RUN THIS OUTPUT WHEN", if #templates > 0 then 11 else order)
		if group.kind == "variants" then
			inspectorLabel("VARIANT COLUMNS", order); order += 1
			c.ui.makeLabel("Each column becomes a token you can use in property values and output names.",
				c.inspectorScroll, { size = 11, role = "subText", wrap = true, autoHeight = true }).LayoutOrder = order
			order += 1
			for columnIndex, column in group.columns do
				local host = Instance.new("Frame")
				host.BackgroundTransparency = 1; host.Size = UDim2.new(1, 0, 0, 26); host.LayoutOrder = order; host.Parent = c.inspectorScroll
				order += 1
				local labelBox = c.ui.makeTextBox(column.label, host, { height = 24, mono = false, placeholder = "Label" })
				labelBox.Size = UDim2.new(0.46, -3, 0, 24)
				local keyBox = c.ui.makeTextBox(column.key, host, { height = 24, placeholder = "token" })
				keyBox.Position = UDim2.new(0.46, 3, 0, 0); keyBox.Size = UDim2.new(0.54, -27, 0, 24)
				local remove = c.ui.makeGlyphButton("✕", host, { size = 20, glyphSize = 9 })
				remove.AnchorPoint = Vector2.new(1, 0.5); remove.Position = UDim2.new(1, 0, 0.5, 0)
				labelBox.FocusLost:Connect(function()
					column.label = labelBox.Text ~= "" and labelBox.Text or column.key
					setDirty(true); rebuildInspector()
				end)
				keyBox.FocusLost:Connect(function()
					local nextKey = keyBox.Text:gsub("^%s+", ""):gsub("%s+$", "")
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
					setDirty(true); rebuildInspector(); rebuildBoard()
				end)
				remove.MouseButton1Click:Connect(function()
					if #group.columns <= 1 then setStatus("A variant matrix needs at least one column.", true); return end
					local token = "{" .. column.key .. "}"
					if group.nameTemplate:find(token, 1, true) then
						setStatus("Remove " .. token .. " from the output name before deleting this column.", true); return
					end
					for _, change in group.changes do
						if change.valueTemplate:find(token, 1, true) then
							setStatus("Remove " .. token .. " from temporary changes before deleting this column.", true); return
						end
					end
					table.remove(group.columns, columnIndex)
					for _, row in group.rows do
						if row.values then row.values[column.key] = nil end
						row.value = row.values and row.values.value or ""
					end
					setDirty(true); rebuildInspector(); rebuildBoard()
				end)
			end
			local addColumn = c.ui.makeButton("Add column", c.inspectorScroll, { height = 26 })
			addColumn.LayoutOrder = order; order += 1
			addColumn.MouseButton1Click:Connect(function()
				if #group.columns >= Schema.MAX_VARIANT_COLUMNS then
					setStatus("Variant matrices support up to " .. tostring(Schema.MAX_VARIANT_COLUMNS) .. " columns.", true); return
				end
				local suffix = #group.columns + 1
				local key = "field" .. tostring(suffix)
				while not Schema.isVariantColumnKeyValid(key, group.columns) do suffix += 1; key = "field" .. tostring(suffix) end
				table.insert(group.columns, { id = Schema.newId("column"), key = key, label = "Field " .. tostring(suffix) })
				for _, row in group.rows do row.values = row.values or {}; row.values[key] = "" end
				setDirty(true); rebuildInspector(); rebuildBoard()
			end)

			inspectorLabel("VARIANT ROWS", order); order += 1
			for rowIndex, row in group.rows do
				local host = c.ui.makePanel(c.inspectorScroll, { title = row.label, order = order, gap = 4 })
				order += 1
				local labelBox = c.ui.makeTextBox(row.label, host.content, { fullWidth = true, height = 24, mono = false, placeholder = "Variant label" })
				labelBox.LayoutOrder = 1
				labelBox.FocusLost:Connect(function()
					row.label = labelBox.Text ~= "" and labelBox.Text or ("Variant " .. rowIndex)
					setDirty(true); rebuildBoard(); rebuildInspector()
				end)
				row.values = row.values or { value = row.value or "" }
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
					cell.FocusLost:Connect(function()
						row.values[column.key] = cell.Text
						row.value = row.values.value or ""
						setDirty(true)
					end)
				end
				local remove = c.ui.makeGlyphButton("✕", host.titleRow, { size = 20, glyphSize = 9 })
				remove.AnchorPoint = Vector2.new(1, 0.5); remove.Position = UDim2.new(1, 0, 0.5, 0)
				local duplicateRow = c.ui.makeGlyphButton("+", host.titleRow, { size = 20, glyphSize = 11 })
				duplicateRow.AnchorPoint = Vector2.new(1, 0.5); duplicateRow.Position = UDim2.new(1, -22, 0.5, 0)
				c.ui.addTooltip(duplicateRow, "Duplicate this variant row")
				duplicateRow.MouseButton1Click:Connect(function()
					local copy = Schema.deepCopy(row); copy.id = Schema.newId("row"); copy.label = copy.label .. " copy"
					table.insert(group.rows, rowIndex + 1, copy); setDirty(true); rebuildInspector(); rebuildBoard()
				end)
				remove.MouseButton1Click:Connect(function()
					if #group.rows <= 1 then setStatus("A variant group needs at least one row.", true); return end
					table.remove(group.rows, rowIndex); setDirty(true); rebuildInspector(); rebuildBoard()
				end)
			end
			local addRow = c.ui.makeButton("Add variant row", c.inspectorScroll, { height = 26 })
			addRow.LayoutOrder = order; order += 1
			addRow.MouseButton1Click:Connect(function()
				local values = {}
				for _, column in group.columns do values[column.key] = "" end
				table.insert(group.rows, { id = Schema.newId("row"), label = "Variant " .. tostring(#group.rows + 1), value = values.value or "", values = values })
				setDirty(true); rebuildInspector(); rebuildBoard()
			end)
			local pasteMatrix = c.ui.makeButton("Paste matrix from spreadsheet", c.inspectorScroll, { height = 26 })
			pasteMatrix.LayoutOrder = order; order += 1
			pasteMatrix.MouseButton1Click:Connect(function() pasteVariantMatrix(group) end)
		end

		inspectorLabel("TEMPORARY VISUAL CHANGES", order); order += 1
		for changeIndex, change in group.changes do
			local panel = c.ui.makePanel(c.inspectorScroll, {
				title = change.selector.displayPath, order = order, gap = 5,
			})
			order += 1
			local options = change._propertyOptions or { change.property }
			local property = c.ui.makeDropdown(panel.content, {
				label = "Property", options = options, default = change.property,
				onChange = function(value) change.property = value; setDirty(true); rebuildBoard() end,
			})
			property.frame.LayoutOrder = 1
			local valueLabel = c.ui.makeLabel(
				if group.kind == "variants" then "Value · use a matrix token such as {" .. group.columns[1].key .. "}" else "Value",
				panel.content, { size = 11, role = "dimText", height = 15 })
			valueLabel.LayoutOrder = 2
			local value = c.ui.makeTextBox(change.valueTemplate, panel.content, { fullWidth = true, height = 24 })
			value.LayoutOrder = 3
			value.FocusLost:Connect(function() change.valueTemplate = value.Text; setDirty(true); rebuildBoard() end)
			local remove = c.ui.makeGlyphButton("✕", panel.titleRow, { size = 20, glyphSize = 9 })
			remove.AnchorPoint = Vector2.new(1, 0.5); remove.Position = UDim2.new(1, 0, 0.5, 0)
			remove.MouseButton1Click:Connect(function()
				table.remove(group.changes, changeIndex); setDirty(true); rebuildInspector(); rebuildBoard()
			end)
		end
		local addChange = c.ui.makeButton("Use Explorer selection", c.inspectorScroll, { height = 28 })
		addChange.LayoutOrder = order
		c.ui.addButtonIcon(addChange, "folderPlus", { size = 11 })
		addChange.MouseButton1Click:Connect(addChangeFromSelection)
	end

	rebuildAll = function()
		if not c.built then return end
		rebuildList(); rebuildBoard(); rebuildInspector()
	end

	local function ensureBuilt()
		if c.built then return end
		c.built = true
		widget:ClearAllChildren()
		local root = Instance.new("Frame")
		root.Size = UDim2.fromScale(1, 1); root.BorderSizePixel = 0; Theme.mark(root, "mainBg"); root.Parent = widget
		c.root = root; c.ui = UIModule.bind(widget, root); Theme.addRoot(root)
		local header = Instance.new("Frame")
		header.Size = UDim2.new(1, 0, 0, 48); header.BorderSizePixel = 0; Theme.mark(header, "headerBg"); header.Parent = root
		local title = c.ui.makeLabel("Capture Workflows", header, { size = 15, weight = Enum.FontWeight.Bold })
		title.Position = UDim2.fromOffset(14, 0); title.Size = UDim2.new(0, 190, 1, 0)
		c.statusLabel = c.ui.makeLabel("", header, { size = 11, role = "subText" })
		c.statusLabel.Position = UDim2.new(0, 205, 0, 0); c.statusLabel.Size = UDim2.new(1, -520, 1, 0); c.statusLabel.TextTruncate = Enum.TextTruncate.AtEnd
		c.dirtyPill = c.ui.makePill(header)
		c.dirtyPill.label.AnchorPoint = Vector2.new(1, 0.5); c.dirtyPill.label.Position = UDim2.new(1, -194, 0.5, 0)
		local dry = c.ui.makeButton("Dry run selection", header, { width = 124, height = 28 })
		dry.AnchorPoint = Vector2.new(1, 0.5); dry.Position = UDim2.new(1, -62, 0.5, 0); dry.MouseButton1Click:Connect(dryRun)
		local save = c.ui.makeButton("Save", header, { width = 56, height = 28, variant = "primary" })
		save.AnchorPoint = Vector2.new(1, 0.5); save.Position = UDim2.new(1, -4, 0.5, 0); save.MouseButton1Click:Connect(commitDraft)
		local divider = Instance.new("Frame")
		divider.Position = UDim2.new(0, 190, 0, 48); divider.Size = UDim2.new(0, 1, 1, -48); divider.BorderSizePixel = 0; Theme.mark(divider, "headerBg"); divider.Parent = root
		local divider2 = Instance.new("Frame")
		divider2.AnchorPoint = Vector2.new(1, 0); divider2.Position = UDim2.new(1, -300, 0, 48); divider2.Size = UDim2.new(0, 1, 1, -48); divider2.BorderSizePixel = 0; Theme.mark(divider2, "headerBg"); divider2.Parent = root
		c.listScroll = makeScroll(root, UDim2.fromOffset(0, 48), UDim2.new(0, 190, 1, -48))
		c.boardScroll = makeScroll(root, UDim2.fromOffset(191, 48), UDim2.new(1, -492, 1, -48))
		c.inspectorScroll = makeScroll(root, UDim2.new(1, -300, 0, 48), UDim2.new(0, 300, 1, -48))
		setDirty(false)
	end

	local handle = {}

	function handle.open(workflowId)
		ensureBuilt()
		widget.Enabled = true
		local workflow = workflowId and store.get(workflowId) or nil
		if not workflow then workflow = store.list()[1] end
		if not workflow then workflow = Schema.defaultWorkflow("Pet icon workflow"); c.dirty = true end
		selectWorkflow(workflow)
		if not store.get(workflow.id) then setDirty(true) end
	end

	function handle.openNew()
		ensureBuilt()
		widget.Enabled = true
		selectWorkflow(Schema.defaultWorkflow("New workflow"))
		setDirty(true)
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
