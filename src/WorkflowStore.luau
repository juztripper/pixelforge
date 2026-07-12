-- WorkflowStore: sanitized local persistence for Capture Workflows.
-- Writes are explicit and infrequent; editor drag frames never touch settings.

local WorkflowStore = {}

function WorkflowStore.create(plugin: Plugin, Schema: any)
	local workflows = {}
	local templates = {}
	local listeners = {}

	local raw = plugin:GetSetting(Schema.SETTING_KEY)
	if type(raw) == "table" then
		for _, entry in raw do
			local clean = Schema.sanitize(entry)
			if clean then table.insert(workflows, clean) end
		end
	end
	local rawTemplates = plugin:GetSetting("PixelForge_workflow_group_templates_v1")
	if type(rawTemplates) == "table" then
		for _, entry in rawTemplates do
			local clean = Schema.sanitizeGroup(entry.group)
			if clean then table.insert(templates, { id = tostring(entry.id or Schema.newId("template")), name = tostring(entry.name or clean.name), group = clean }) end
		end
	end

	local function notify()
		for _, callback in listeners do pcall(callback, workflows) end
	end

	local function persist(): (boolean, string?)
		local payload = {}
		for _, workflow in workflows do table.insert(payload, Schema.sanitize(workflow)) end
		local ok, err = pcall(function() plugin:SetSetting(Schema.SETTING_KEY, payload) end)
		if ok then notify(); return true, nil end
		return false, tostring(err)
	end

	local store = {}
	local function persistTemplates(): (boolean, string?)
		local ok, err = pcall(function() plugin:SetSetting("PixelForge_workflow_group_templates_v1", templates) end)
		return ok, if ok then nil else tostring(err)
	end

	function store.list()
		return workflows
	end

	function store.get(id: string)
		for _, workflow in workflows do if workflow.id == id then return workflow end end
		return nil
	end

	function store.save(workflow: any): (boolean, string?)
		local clean = Schema.sanitize(workflow)
		if not clean then return false, "Workflow data is invalid." end
		for _, existing in workflows do
			if existing.id ~= clean.id and string.lower(existing.name) == string.lower(clean.name) then
				return false, "Another workflow already uses that name."
			end
		end
		local replaced = false
		for index, existing in workflows do
			if existing.id == clean.id then workflows[index] = clean; replaced = true; break end
		end
		if not replaced then table.insert(workflows, clean) end
		return persist()
	end

	function store.remove(id: string): (boolean, string?)
		for index, workflow in workflows do
			if workflow.id == id then table.remove(workflows, index); return persist() end
		end
		return false, "Workflow no longer exists."
	end

	function store.onChanged(callback)
		table.insert(listeners, callback)
		return function()
			local index = table.find(listeners, callback)
			if index then table.remove(listeners, index) end
		end
	end

	function store.listTemplates() return templates end

	function store.saveTemplate(name: string, group: any): (boolean, string?)
		local clean = Schema.sanitizeGroup(group)
		if not clean then return false, "Group template is invalid." end
		table.insert(templates, { id = Schema.newId("template"), name = name, group = clean })
		return persistTemplates()
	end

	function store.removeTemplate(id: string): (boolean, string?)
		for index, template in templates do
			if template.id == id then table.remove(templates, index); return persistTemplates() end
		end
		return false, "Template no longer exists."
	end

	return store
end

return WorkflowStore
