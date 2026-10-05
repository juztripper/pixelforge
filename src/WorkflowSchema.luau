-- WorkflowSchema: versioned, scanner-safe data model for Batch workflows.
--
-- Workflows are declarative data. There is deliberately no expression source,
-- arbitrary Luau, remote loading, or unrestricted property setter. The editor
-- builds this schema; WorkflowCompiler expands it into finite capture jobs; and
-- SubjectSandbox applies only the visual properties allowlisted below.

local HttpService = game:GetService("HttpService")

local WorkflowSchema = {}

WorkflowSchema.VERSION = 2
WorkflowSchema.SETTING_KEY = "PixelForge_workflows_v1"

WorkflowSchema.MAX_VARIANT_COLUMNS = 12

local RESERVED_TOKENS = {
	name = true, parent = true, index = true, group = true,
	variant = true, date = true,
}

local PROPERTY_RULES = {
	{ class = "ImageLabel", properties = { "Image", "ImageColor3", "ImageTransparency", "Visible" } },
	{ class = "ImageButton", properties = { "Image", "ImageColor3", "ImageTransparency", "Visible" } },
	{ class = "Decal", properties = { "Texture", "Color3", "Transparency" } },
	{ class = "Texture", properties = { "Texture", "Color3", "Transparency" } },
	{ class = "MeshPart", properties = { "TextureID", "Color", "Material", "Transparency" } },
	{ class = "BasePart", properties = { "Color", "Material", "Transparency" } },
	{ class = "ParticleEmitter", properties = { "Texture", "Color", "Transparency", "Enabled", "Rate" } },
	{ class = "Beam", properties = { "Texture", "Color", "Transparency", "Enabled" } },
	{ class = "Trail", properties = { "Texture", "Color", "Transparency", "Enabled" } },
	{ class = "SurfaceGui", properties = { "Enabled" } },
	{ class = "BillboardGui", properties = { "Enabled" } },
	{ class = "Highlight", properties = { "Enabled", "FillColor", "FillTransparency", "OutlineColor", "OutlineTransparency" } },
}

local PROPERTY_SET = {}
for _, rule in PROPERTY_RULES do
	for _, property in rule.properties do PROPERTY_SET[property] = true end
end

local CONDITION_KINDS = { tag = true, name = true, class = true, descendant = true, attribute = true, property = true }
local CONDITION_OPERATORS = {
	has = true, exists = true, equals = true, notEquals = true,
	contains = true, startsWith = true, endsWith = true,
	greaterThan = true, greaterOrEqual = true, lessThan = true, lessOrEqual = true,
}

local function trim(value: any): string
	return tostring(value or ""):gsub("^%s+", ""):gsub("%s+$", "")
end

local function deepCopy(value: any): any
	if type(value) ~= "table" then return value end
	local out = {}
	for key, child in value do out[deepCopy(key)] = deepCopy(child) end
	return out
end

local function id(prefix: string): string
	return prefix .. "_" .. HttpService:GenerateGUID(false)
end

WorkflowSchema.newId = id
WorkflowSchema.deepCopy = deepCopy

function WorkflowSchema.defaultWorkflow(name: string?): any
	return {
		version = WorkflowSchema.VERSION,
		id = id("workflow"),
		name = trim(name) ~= "" and trim(name) or "New workflow",
		skipTag = "",
		targetCondition = { mode = "all", rules = {} },
		groups = {
			{
				id = id("group"),
				kind = "capture",
				name = "Original",
				presetName = "Current setup",
				nameTemplate = "{name}",
				changes = {},
				condition = { mode = "all", rules = {} },
				rows = {},
			},
		},
	}
end

function WorkflowSchema.defaultGroup(kind: string?): any
	local variants = kind == "variants"
	return {
		id = id("group"),
		kind = if variants then "variants" else "capture",
		name = if variants then "Variants" else "Capture",
		presetName = "Current setup",
		nameTemplate = if variants then "{name}_{variant}" else "{name}",
		changes = {},
		condition = { mode = "all", rules = {} },
		columns = if variants then {
			{ id = id("column"), key = "value", label = "Value" },
		} else {},
		rows = if variants then {
			{ id = id("row"), label = "Variant 1", value = "", values = { value = "" } },
		} else {},
	}
end

function WorkflowSchema.defaultConditionRule(kind: string?): any
	local safeKind = CONDITION_KINDS[kind or ""] and kind or "tag"
	return {
		id = id("rule"), kind = safeKind, negate = false,
		operator = if safeKind == "tag" then "has" elseif safeKind == "descendant" then "exists" else "equals",
		key = "", value = "", selector = nil, property = "",
	}
end

local function sanitizeSegment(raw: any): any?
	if type(raw) ~= "table" then return nil end
	local name = trim(raw.name)
	local className = trim(raw.className)
	if name == "" or className == "" then return nil end
	return {
		name = name,
		className = className,
		occurrence = math.max(1, math.floor(tonumber(raw.occurrence) or 1)),
	}
end

-- A match selector targets EVERY object inside the model (and the model
-- itself) of a class and/or name, e.g. every SurfaceGui (pet faces) or every
-- part, so one change works across models whose insides differ. The compiler
-- expands it into ordinary path selectors per model.
local function sanitizeMatch(raw: any): any?
	if type(raw) ~= "table" then return nil end
	local className = string.sub(trim(raw.className), 1, 60)
	if className ~= "" and not className:match("^%a%w*$") then return nil end
	return { className = className, name = string.sub(trim(raw.name), 1, 100) }
end

function WorkflowSchema.matchDisplay(match: any): string
	if match.className ~= "" and match.name ~= "" then
		return "Every " .. match.className .. " named " .. match.name
	elseif match.className ~= "" then
		return "Every " .. match.className
	elseif match.name ~= "" then
		return "Everything named " .. match.name
	end
	return "Everything in the model"
end

function WorkflowSchema.sanitizeSelector(raw: any): any?
	if type(raw) ~= "table" or type(raw.segments) ~= "table" then return nil end
	local segments = {}
	for _, segment in raw.segments do
		local clean = sanitizeSegment(segment)
		if not clean then return nil end
		table.insert(segments, clean)
	end
	local match = sanitizeMatch(raw.match)
	if raw.match ~= nil and not match then return nil end
	if match then segments = {} end
	return {
		segments = segments,
		match = match,
		displayPath = if match then WorkflowSchema.matchDisplay(match) else trim(raw.displayPath),
		expectedClass = trim(raw.expectedClass),
	}
end

-- The objects a match selector covers in `root` that can take `property`
-- (root included), in tree order.
function WorkflowSchema.expandMatch(root: Instance, match: any, property: string): { Instance }
	local out = {}
	local function consider(inst: Instance)
		if match.name ~= "" and inst.Name ~= match.name then return end
		if match.className ~= "" then
			local ok, isClass = pcall(function() return inst:IsA(match.className) end)
			if not ok or not isClass then return end
		end
		if WorkflowSchema.isPropertyAllowed(inst, property) then table.insert(out, inst) end
	end
	consider(root)
	for _, inst in root:GetDescendants() do consider(inst) end
	return out
end

local function sanitizeChange(raw: any): any?
	if type(raw) ~= "table" then return nil end
	local selector = WorkflowSchema.sanitizeSelector(raw.selector)
	local property = trim(raw.property)
	if not selector or not PROPERTY_SET[property] then return nil end
	return {
		id = trim(raw.id) ~= "" and trim(raw.id) or id("change"),
		selector = selector,
		property = property,
		valueTemplate = tostring(raw.valueTemplate or ""),
	}
end

local function sanitizeConditionRule(raw: any): any?
	if type(raw) ~= "table" or not CONDITION_KINDS[raw.kind] then return nil end
	local selector = nil
	if raw.kind == "descendant" or raw.kind == "property" then
		selector = WorkflowSchema.sanitizeSelector(raw.selector)
		if not selector then return nil end
	end
	local property = trim(raw.property)
	if raw.kind == "property" and not PROPERTY_SET[property] then return nil end
	local operator = CONDITION_OPERATORS[raw.operator] and raw.operator
		or (if raw.kind == "tag" then "has" elseif raw.kind == "descendant" then "exists" else "equals")
	return {
		id = trim(raw.id) ~= "" and trim(raw.id) or id("rule"),
		kind = raw.kind,
		negate = raw.negate == true,
		operator = operator,
		key = trim(raw.key),
		value = tostring(raw.value or ""),
		selector = selector,
		property = property,
	}
end

function WorkflowSchema.sanitizeCondition(raw: any): any
	local condition = { mode = "all", rules = {} }
	if type(raw) ~= "table" then return condition end
	condition.mode = raw.mode == "any" and "any" or "all"
	for _, rule in if type(raw.rules) == "table" then raw.rules else {} do
		local clean = sanitizeConditionRule(rule)
		if clean then table.insert(condition.rules, clean) end
	end
	return condition
end

local function sanitizeColumn(raw: any, index: number, used: any): any
	local requested = type(raw) == "table" and trim(raw.key) or ""
	local key = requested:match("^[%a_][%w_]*$") and requested or ("field" .. tostring(index))
	if RESERVED_TOKENS[key] or used[key] then
		local base = if RESERVED_TOKENS[key] then key .. "Value" else key
		local suffix = 1
		key = base
		while RESERVED_TOKENS[key] or used[key] do suffix += 1; key = base .. tostring(suffix) end
	end
	used[key] = true
	return {
		id = type(raw) == "table" and trim(raw.id) ~= "" and trim(raw.id) or id("column"),
		key = key,
		label = type(raw) == "table" and trim(raw.label) ~= "" and trim(raw.label) or key,
	}
end

local function sanitizeRow(raw: any, index: number, columns: any): any
	local rawValues = type(raw) == "table" and type(raw.values) == "table" and raw.values or {}
	local legacyValue = type(raw) == "table" and tostring(raw.value or "") or ""
	local values = {}
	for columnIndex, column in columns do
		local cell = rawValues[column.key]
		if cell == nil and column.key == "value" then cell = legacyValue end
		values[column.key] = tostring(cell or "")
	end
	return {
		id = type(raw) == "table" and trim(raw.id) ~= "" and trim(raw.id) or id("row"),
		label = type(raw) == "table" and trim(raw.label) ~= "" and trim(raw.label) or ("Variant " .. tostring(index)),
		-- Keep value as a compatibility alias for old readers and `{value}`.
		value = values.value or "",
		values = values,
	}
end

local function sanitizeGroup(raw: any): any?
	if type(raw) ~= "table" then return nil end
	local kind = raw.kind == "variants" and "variants" or "capture"
	local changes = {}
	for _, change in if type(raw.changes) == "table" then raw.changes else {} do
		local clean = sanitizeChange(change)
		if clean then table.insert(changes, clean) end
	end
	local rows = {}
	local columns = {}
	if kind == "variants" then
		local used = {}
		local rawColumns = type(raw.columns) == "table" and raw.columns or {}
		if #rawColumns == 0 then rawColumns = { { key = "value", label = "Value" } } end
		for columnIndex, column in rawColumns do
			if #columns >= WorkflowSchema.MAX_VARIANT_COLUMNS then break end
			table.insert(columns, sanitizeColumn(column, columnIndex, used))
		end
		for index, row in if type(raw.rows) == "table" then raw.rows else {} do
			table.insert(rows, sanitizeRow(row, index, columns))
		end
		if #rows == 0 then table.insert(rows, sanitizeRow(nil, 1, columns)) end
	end
	return {
		id = trim(raw.id) ~= "" and trim(raw.id) or id("group"),
		kind = kind,
		name = trim(raw.name) ~= "" and trim(raw.name) or (if kind == "variants" then "Variants" else "Capture"),
		presetName = trim(raw.presetName) ~= "" and trim(raw.presetName) or "Current setup",
		presetSnapshot = type(raw.presetSnapshot) == "table" and deepCopy(raw.presetSnapshot) or nil,
		nameTemplate = trim(raw.nameTemplate) ~= "" and trim(raw.nameTemplate)
			or (if kind == "variants" then "{name}_{variant}" else "{name}"),
		changes = changes,
		condition = WorkflowSchema.sanitizeCondition(raw.condition),
		columns = columns,
		rows = rows,
	}
end

WorkflowSchema.sanitizeGroup = sanitizeGroup

function WorkflowSchema.isVariantColumnKeyValid(key: any, columns: any, ignoreId: string?): (boolean, string?)
	local clean = trim(key)
	if not clean:match("^[%a_][%w_]*$") then
		return false, "Use letters, numbers, and underscores; start with a letter or underscore."
	end
	if RESERVED_TOKENS[clean] then return false, "That name is reserved by PixelForge." end
	for _, column in columns or {} do
		if column.id ~= ignoreId and column.key == clean then return false, "Column names must be unique." end
	end
	return true, nil
end

function WorkflowSchema.sanitize(raw: any): any?
	if type(raw) ~= "table" then return nil end
	local groups = {}
	for _, group in if type(raw.groups) == "table" then raw.groups else {} do
		local clean = sanitizeGroup(group)
		if clean then table.insert(groups, clean) end
	end
	if #groups == 0 then groups = WorkflowSchema.defaultWorkflow().groups end
	local targetCondition = WorkflowSchema.sanitizeCondition(raw.targetCondition)
	-- v1 compatibility: the old root skip tag means "include when NOT tagged".
	if #targetCondition.rules == 0 and trim(raw.skipTag) ~= "" then
		local rule = WorkflowSchema.defaultConditionRule("tag")
		rule.key = trim(raw.skipTag)
		rule.negate = true
		table.insert(targetCondition.rules, rule)
	end
	return {
		version = WorkflowSchema.VERSION,
		id = trim(raw.id) ~= "" and trim(raw.id) or id("workflow"),
		name = trim(raw.name) ~= "" and trim(raw.name) or "Workflow",
		-- Legacy field is consumed into targetCondition above and then cleared so
		-- deleting the migrated rule does not resurrect it on the next save.
		skipTag = "",
		targetCondition = targetCondition,
		groups = groups,
	}
end

function WorkflowSchema.allowedProperties(instance: Instance): { string }
	local out, seen = {}, {}
	for _, rule in PROPERTY_RULES do
		if instance:IsA(rule.class) then
			for _, property in rule.properties do
				if not seen[property] then seen[property] = true; table.insert(out, property) end
			end
		end
	end
	return out
end

function WorkflowSchema.isPropertyAllowed(instance: Instance, property: string): boolean
	for _, allowed in WorkflowSchema.allowedProperties(instance) do
		if allowed == property then return true end
	end
	return false
end

function WorkflowSchema.selectorFromInstances(root: Instance, leaf: Instance): (any?, string?)
	if leaf ~= root and not leaf:IsDescendantOf(root) then return nil, "The selected instance is not inside the sample target." end
	local reversed = {}
	local cursor = leaf
	while cursor and cursor ~= root do
		local parent = cursor.Parent
		if not parent then return nil, "The selected path is no longer valid." end
		local occurrence = 0
		for _, sibling in parent:GetChildren() do
			if sibling.Name == cursor.Name and sibling.ClassName == cursor.ClassName then
				occurrence += 1
				if sibling == cursor then break end
			end
		end
		table.insert(reversed, {
			name = cursor.Name,
			className = cursor.ClassName,
			occurrence = math.max(1, occurrence),
		})
		cursor = parent
	end
	if cursor ~= root then return nil, "Could not make a path relative to the sample target." end
	local segments = {}
	local names = {}
	for index = #reversed, 1, -1 do
		table.insert(segments, reversed[index])
		table.insert(names, reversed[index].name)
	end
	return {
		segments = segments,
		displayPath = #names > 0 and table.concat(names, "/") or "(target)",
		expectedClass = leaf.ClassName,
	}, nil
end

function WorkflowSchema.resolveSelector(root: Instance, selector: any): (Instance?, string?)
	local cursor = root
	for _, segment in selector.segments or {} do
		local occurrence = 0
		local found = nil
		for _, child in cursor:GetChildren() do
			if child.Name == segment.name and child.ClassName == segment.className then
				occurrence += 1
				if occurrence == segment.occurrence then found = child; break end
			end
		end
		if not found then
			return nil, string.format("Missing %s '%s' under %s.", segment.className, segment.name, cursor:GetFullName())
		end
		cursor = found
	end
	return cursor, nil
end

local function parseColor(raw: string): Color3?
	local hex = raw:gsub("#", "")
	if #hex == 6 and hex:match("^[%da-fA-F]+$") then
		return Color3.fromRGB(
			tonumber(hex:sub(1, 2), 16),
			tonumber(hex:sub(3, 4), 16),
			tonumber(hex:sub(5, 6), 16)
		)
	end
	local parts = {}
	for part in raw:gmatch("[^,%s]+") do table.insert(parts, tonumber(part)) end
	if #parts == 3 and parts[1] and parts[2] and parts[3] then
		local scale = if math.max(parts[1], parts[2], parts[3]) > 1 then 255 else 1
		return Color3.new(
			math.clamp(parts[1] / scale, 0, 1),
			math.clamp(parts[2] / scale, 0, 1),
			math.clamp(parts[3] / scale, 0, 1)
		)
	end
	return nil
end

function WorkflowSchema.coerceValue(raw: string, original: any): (any?, string?)
	local valueType = typeof(original)
	if valueType == "string" then return raw, nil end
	if valueType == "number" then
		local numberValue = tonumber(raw)
		return numberValue, if numberValue == nil then "Expected a number." else nil
	end
	if valueType == "boolean" then
		local lower = string.lower(trim(raw))
		if lower == "true" or lower == "1" or lower == "yes" or lower == "on" then return true, nil end
		if lower == "false" or lower == "0" or lower == "no" or lower == "off" then return false, nil end
		return nil, "Expected true or false."
	end
	if valueType == "Color3" then
		local color = parseColor(raw)
		return color, if not color then "Expected #RRGGBB or R, G, B." else nil
	end
	if valueType == "EnumItem" then
		local wanted = trim(raw):match("([%w_]+)$")
		for _, item in original.EnumType:GetEnumItems() do
			if string.lower(item.Name) == string.lower(wanted or "") then return item, nil end
		end
		return nil, "Unknown " .. tostring(original.EnumType) .. " item."
	end
	return nil, "Property type " .. valueType .. " is not supported by workflows."
end

return WorkflowSchema
