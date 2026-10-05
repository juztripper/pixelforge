-- WorkflowCompiler: expands one saved workflow + Batch target queue into a
-- finite, validated list of immutable capture jobs before Studio is touched.

local CollectionService = game:GetService("CollectionService")
local Presets = require(script.Parent.Presets)

local WorkflowCompiler = {}

WorkflowCompiler.MAX_JOBS = 500
WorkflowCompiler.WARNING_BYTES = 128 * 1024 * 1024
WorkflowCompiler.MAX_BYTES = 512 * 1024 * 1024

local function sanitizeName(raw: any): string
	local source = tostring(raw or "")
	local out = {}
	for index = 1, #source do
		local byte = string.byte(source, index)
		if byte >= 32 and byte <= 126
			and byte ~= 37 and byte ~= 47 and byte ~= 92 and byte ~= 58
			and byte ~= 42 and byte ~= 63 and byte ~= 34 and byte ~= 60
			and byte ~= 62 and byte ~= 124 then
			table.insert(out, string.char(byte))
		end
	end
	local result = table.concat(out):gsub("^%s+", ""):gsub("%s+$", "")
	return result ~= "" and result or "Icon"
end

local function substitute(template: string, values: any): string
	local result = template
	for key, value in values do
		-- Function replacement: a value containing '%' must stay literal, not
		-- act as a gsub capture reference.
		result = result:gsub("{" .. key .. "}", function()
			return tostring(value or "")
		end)
	end
	return result
end

-- Shared with WorkflowEditor so its live "Will be named:" examples resolve
-- through the exact same pipeline as real export names.
WorkflowCompiler.substitute = substitute
WorkflowCompiler.sanitizeName = sanitizeName

local function unresolvedToken(value: string): string?
	return value:match("{([%a_][%w_]*)}")
end

local function addDiagnostic(plan: any, severity: string, message: string, data: any?)
	local diagnostic = {
		severity = severity,
		message = message,
		source = data and data.source or nil,
		groupId = data and data.groupId or nil,
		rowId = data and data.rowId or nil,
	}
	table.insert(plan.diagnostics, diagnostic)
	if severity == "error" then plan.blocking = true end
end

local function resolvePreset(name: string, options: any): any?
	if name == "Current setup" then return options.currentPreset end
	return options.getPreset(name)
end

local function compareValue(Schema: any, actual: any, expectedRaw: string, operator: string): (boolean?, string?)
	if operator == "exists" then return actual ~= nil, nil end
	if actual == nil then return false, nil end
	if operator == "contains" or operator == "startsWith" or operator == "endsWith" then
		local left, right = string.lower(tostring(actual)), string.lower(expectedRaw)
		if operator == "contains" then return left:find(right, 1, true) ~= nil, nil end
		if operator == "startsWith" then return left:sub(1, #right) == right, nil end
		return right == "" or left:sub(-#right) == right, nil
	end
	local expected, coercionError = Schema.coerceValue(expectedRaw, actual)
	if coercionError then return nil, coercionError end
	if operator == "equals" then return actual == expected, nil end
	if operator == "notEquals" then return actual ~= expected, nil end
	if typeof(actual) ~= "number" or typeof(expected) ~= "number" then
		return nil, "This comparator requires a number."
	end
	if operator == "greaterThan" then return actual > expected, nil end
	if operator == "greaterOrEqual" then return actual >= expected, nil end
	if operator == "lessThan" then return actual < expected, nil end
	if operator == "lessOrEqual" then return actual <= expected, nil end
	return nil, "Unknown comparator."
end

local function evaluateCondition(Schema: any, source: Instance, condition: any): (boolean?, string?, string?)
	if not condition or #condition.rules == 0 then return true, "No conditions.", nil end
	local matchedCount = 0
	local firstFailure = nil
	for _, rule in condition.rules do
		local matched, detail, evalError = false, "Condition did not match.", nil
		if rule.kind == "tag" then
			matched = rule.key ~= "" and CollectionService:HasTag(source, rule.key)
			detail = "tag '" .. rule.key .. "' was " .. (matched and "present" or "missing")
		elseif rule.kind == "name" then
			matched, evalError = compareValue(Schema, source.Name, rule.value, rule.operator)
			detail = "name " .. rule.operator .. " '" .. rule.value .. "'"
		elseif rule.kind == "class" then
			if rule.operator == "equals" or rule.operator == "notEquals" then
				local ok, isClass = pcall(function() return source:IsA(rule.value) end)
				if not ok then evalError = "Unknown Roblox class '" .. rule.value .. "'."
				else matched = if rule.operator == "equals" then isClass else not isClass end
			else
				matched, evalError = compareValue(Schema, source.ClassName, rule.value, rule.operator)
			end
			detail = "class " .. rule.operator .. " '" .. rule.value .. "'"
		elseif rule.kind == "descendant" then
			local target = Schema.resolveSelector(source, rule.selector)
			matched = target ~= nil
			detail = rule.selector.displayPath .. (matched and " exists" or " is missing")
		elseif rule.kind == "attribute" then
			local actual = source:GetAttribute(rule.key)
			matched, evalError = compareValue(Schema, actual, rule.value, rule.operator)
			detail = "attribute '" .. rule.key .. "' " .. rule.operator .. " '" .. rule.value .. "'"
		elseif rule.kind == "property" then
			local target = Schema.resolveSelector(source, rule.selector)
			if target then
				if not Schema.isPropertyAllowed(target, rule.property) then
					evalError = target.ClassName .. "." .. rule.property .. " is not workflow-safe."
				else
					local ok, actual = pcall(function() return target[rule.property] end)
					if ok then matched, evalError = compareValue(Schema, actual, rule.value, rule.operator)
					else evalError = "Could not read " .. rule.selector.displayPath .. "." .. rule.property .. "." end
				end
			else
				matched = false
			end
			detail = rule.selector.displayPath .. "." .. rule.property .. " " .. rule.operator .. " '" .. rule.value .. "'"
		end
		if evalError then return nil, nil, detail .. ": " .. evalError end
		if rule.negate then matched = not matched; detail = "NOT (" .. detail .. ")" end
		if matched then matchedCount += 1 elseif not firstFailure then firstFailure = detail end
	end
	local passed = if condition.mode == "any" then matchedCount > 0 else matchedCount == #condition.rules
	return passed, if passed then string.format("%s condition matched.", condition.mode) else (firstFailure or "No condition matched."), nil
end

local function validateChanges(Schema: any, source: Instance, group: any, row: any, tokens: any, plan: any): any?
	local compiled = {}
	local where = { source = source, groupId = group.id, rowId = row and row.id }
	for _, change in group.changes do
		local rawValue = substitute(change.valueTemplate, tokens)
		local unknown = unresolvedToken(rawValue)
		if unknown then
			addDiagnostic(plan, "error", string.format("%s / %s: Unknown matrix token {%s}.",
				source.Name, group.name, unknown), where)
			return nil
		end
		-- A match ("every SurfaceGui") becomes one ordinary change per object it
		-- finds in this model; a model without any simply skips the change.
		local targets = {}
		if change.selector.match then
			targets = Schema.expandMatch(source, change.selector.match, change.property)
			if #targets == 0 then
				addDiagnostic(plan, "warning", string.format("%s / %s: %s here can't take %s, so that change is skipped.",
					source.Name, group.name, change.selector.displayPath, change.property), where)
				continue
			end
		else
			local target, pathError = Schema.resolveSelector(source, change.selector)
			if not target then
				addDiagnostic(plan, "error", string.format("%s / %s: %s", source.Name, group.name, pathError), where)
				return nil
			end
			targets[1] = target
		end
		for _, target in targets do
			if not Schema.isPropertyAllowed(target, change.property) then
				addDiagnostic(plan, "error", string.format(
					"%s / %s: %s.%s is not an allowed visual property.",
					source.Name, group.name, target.ClassName, change.property
				), where)
				return nil
			end
			local readOk, original = pcall(function() return target[change.property] end)
			if not readOk then
				addDiagnostic(plan, "error", string.format("%s / %s: Could not read %s.%s.",
					source.Name, group.name, target:GetFullName(), change.property), where)
				return nil
			end
			local coerced, valueError = Schema.coerceValue(rawValue, original)
			if valueError then
				addDiagnostic(plan, "error", string.format("%s / %s / %s: %s",
					source.Name, group.name, change.selector.displayPath, valueError), where)
				return nil
			end
			if coerced == original and not change.selector.match then
				addDiagnostic(plan, "warning", string.format("%s / %s: %s.%s already has that value.",
					source.Name, group.name, change.selector.displayPath, change.property), where)
			end
			local selector = Schema.deepCopy(change.selector)
			if change.selector.match then
				local selectorError
				selector, selectorError = Schema.selectorFromInstances(source, target)
				if not selector then
					addDiagnostic(plan, "error", string.format("%s / %s: %s", source.Name, group.name, tostring(selectorError)), where)
					return nil
				end
			end
			table.insert(compiled, {
				selector = selector,
				property = change.property,
				value = coerced,
				displayValue = rawValue,
			})
		end
	end
	return compiled
end

function WorkflowCompiler.compile(Schema: any, workflow: any, sources: { Instance }, options: any): any
	local clean = Schema.sanitize(workflow)
	local plan = {
		workflow = clean,
		jobs = {},
		skipped = {},
		diagnostics = {},
		totalBytes = 0,
		blocking = false,
	}
	if not clean then
		addDiagnostic(plan, "error", "The selected workflow is invalid.")
		return plan
	end
	if #sources == 0 then
		addDiagnostic(plan, "error", "Add at least one Model or Part to the Batch queue.")
		return plan
	end

	local nameOwners = {}
	for sourceIndex, source in sources do
		if not source or not source.Parent or not (source:IsA("Model") or source:IsA("BasePart")) then
			addDiagnostic(plan, "warning", "A queued target no longer exists and will be skipped.", { source = source })
			continue
		end
		local targetMatches, targetReason, targetError = evaluateCondition(Schema, source, clean.targetCondition)
		if targetError then
			addDiagnostic(plan, "error", source.Name .. ": " .. targetError, { source = source })
			continue
		end
		if not targetMatches then
			table.insert(plan.skipped, {
				source = source,
				name = source.Name,
				reason = "Target condition: " .. targetReason,
				trace = { "Target preflight", targetReason, "Result: skipped before output expansion" },
			})
			continue
		end

		for groupIndex, group in clean.groups do
			local preset = resolvePreset(group.presetName, options)
			if (not preset or type(preset.values) ~= "table") and type(group.presetSnapshot) == "table" then
				preset = { name = group.presetName, values = group.presetSnapshot }
				addDiagnostic(plan, "warning", string.format("%s: preset '%s' was removed or renamed; using the workflow's saved snapshot.",
					group.name, group.presetName), { source = source, groupId = group.id })
			end
			if not preset or type(preset.values) ~= "table" then
				addDiagnostic(plan, "error", string.format("%s: preset '%s' no longer exists.", group.name, group.presetName), {
					source = source, groupId = group.id,
				})
				continue
			end
			local rows = if group.kind == "variants" then group.rows else {
				{ id = group.id .. "_single", label = group.name, value = "" },
			}
			for rowIndex, row in rows do
				local tokens = {
					name = source.Name,
					parent = source.Parent and source.Parent.Name or "",
					index = sourceIndex,
					group = group.name,
					variant = row.label,
					date = os.date("%Y-%m-%d"),
				}
				for _, column in group.columns or {} do
					tokens[column.key] = row.values and row.values[column.key] or ""
				end
				local groupMatches, groupReason, groupError = evaluateCondition(Schema, source, group.condition)
				if groupError then
					addDiagnostic(plan, "error", source.Name .. " / " .. group.name .. ": " .. groupError, {
						source = source, groupId = group.id, rowId = row.id,
					})
					continue
				end
				if not groupMatches then
					table.insert(plan.skipped, {
						id = string.format("skip:%d:%d:%d:%s", sourceIndex, groupIndex, rowIndex, row.id),
						source = source,
						name = sanitizeName(substitute(group.nameTemplate, tokens)),
						groupId = group.id,
						groupLabel = group.name,
						reason = group.name .. ": " .. groupReason,
						trace = { "Target: " .. targetReason, "Output condition: " .. groupReason, "Result: skipped" },
					})
					continue
				end
				local changes = validateChanges(Schema, source, group, row, tokens, plan)
				if not changes then continue end
				local resolvedName = substitute(group.nameTemplate, tokens)
				local unknownNameToken = unresolvedToken(resolvedName)
				if unknownNameToken then
					addDiagnostic(plan, "error", string.format("%s / %s: Output name uses unknown token {%s}.",
						source.Name, group.name, unknownNameToken), {
						source = source, groupId = group.id, rowId = row.id,
					})
					continue
				end
				local outputName = sanitizeName(resolvedName)
				local nameKey = string.lower(outputName)
				if nameOwners[nameKey] then
					addDiagnostic(plan, "error", string.format("Duplicate output name '%s' from %s and %s.",
						outputName, nameOwners[nameKey].source.Name, source.Name), {
						source = source, groupId = group.id, rowId = row.id,
					})
				else
					nameOwners[nameKey] = { source = source, group = group }
				end
				local values = Schema.deepCopy(preset.values)
				local width = Presets.clampOutputDimension(values.iconWidth, 256)
				local height = Presets.clampOutputDimension(values.iconHeight, 256)
				-- Jobs own an immutable, sanitized preset snapshot; keep the values
				-- consumed by capture identical to the dimensions used for preflight.
				values.iconWidth = width
				values.iconHeight = height
				plan.totalBytes += width * height * 4
				local trace = {
					"Target condition: " .. targetReason,
					"Output condition: " .. groupReason,
					"Preset: " .. group.presetName,
				}
				for _, change in changes do
					table.insert(trace, string.format("Change: %s.%s = %s", change.selector.displayPath, change.property, tostring(change.displayValue)))
				end
				table.insert(plan.jobs, {
					id = string.format("%d:%d:%d:%s", sourceIndex, groupIndex, rowIndex, row.id),
					source = source,
					name = outputName,
					groupId = group.id,
					groupLabel = group.name,
					variantLabel = if group.kind == "variants" then row.label else "",
					presetName = group.presetName,
					presetValues = values,
					width = width,
					height = height,
					changes = changes,
					trace = trace,
				})
			end
		end
	end

	if #plan.jobs == 0 and not plan.blocking then
		addDiagnostic(plan, "warning", "The workflow produces no captures for the current queue.")
	end
	if #plan.jobs > WorkflowCompiler.MAX_JOBS then
		addDiagnostic(plan, "error", string.format("The workflow expands to %d captures; the safety limit is %d.",
			#plan.jobs, WorkflowCompiler.MAX_JOBS))
	end
	if plan.totalBytes > WorkflowCompiler.MAX_BYTES then
		addDiagnostic(plan, "error", string.format("The expanded RGBA buffers need about %.0f MB; the safety limit is %.0f MB.",
			plan.totalBytes / 1048576, WorkflowCompiler.MAX_BYTES / 1048576))
	elseif plan.totalBytes > WorkflowCompiler.WARNING_BYTES then
		addDiagnostic(plan, "warning", string.format("The expanded icons may hold about %.0f MB in Review.",
			plan.totalBytes / 1048576))
	end
	return plan
end

return WorkflowCompiler
