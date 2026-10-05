-- AgentTools regressions with a fake data model, fake capture core and fake
-- Uploader: settings allowlist/clamping, variants, effects-only edits,
-- presets, publish ids, find, and path round trips; plus the parity tools:
-- inline changes, picked pivot, workflows (run/save/get/preview), Whole view
-- + saved views, the PixelForge Studio filmstrip, and Library organizing.
-- Run with: luau tests/AgentTools.spec.luau

local Presets = require("../src/Presets")
local Stylize = require("../src/Stylize")
local AgentTools = require("../src/AgentTools")

local function deepCopy(value)
	if type(value) ~= "table" then return value end
	local out = {}
	for k, v in value do out[k] = deepCopy(v) end
	return out
end

-- ---------------------------------------------------------------------
-- Fake instances

local ISA = {
	DataModel = {},
	Workspace = { Model = true, WorldRoot = true },
	Service = {},
	Folder = { Folder = true },
	Model = { Model = true },
	Part = { BasePart = true, Part = true },
	SurfaceGui = { SurfaceGui = true },
}

local function node(kind: string, name: string, parent)
	local n = { ClassName = kind, Name = name, Parent = parent, children = {} }
	function n:GetChildren() return table.clone(self.children) end
	function n:GetDescendants()
		local out = {}
		local function walk(x)
			for _, c in x.children do
				table.insert(out, c)
				walk(c)
			end
		end
		walk(self)
		return out
	end
	function n:FindFirstChild(wanted)
		for _, c in self.children do
			if c.Name == wanted then return c end
		end
		return nil
	end
	function n:IsA(className) return (ISA[kind] or {})[className] == true end
	function n:IsDescendantOf(ancestor)
		local x = self.Parent
		while x do
			if x == ancestor then return true end
			x = x.Parent
		end
		return false
	end
	if kind == "Part" then
		n.Color, n.Material, n.Transparency = "Medium stone grey", "Plastic", 0
	end
	if parent then table.insert(parent.children, n) end
	return n
end

local place = node("DataModel", "TestPlace", nil)
local workspace = node("Workspace", "Workspace", place)
local storage = node("Service", "ReplicatedStorage", place)
local pets = node("Folder", "Pets", storage)
local doggy = node("Model", "Doggy", pets)
node("Part", "Body", doggy)
local head = node("Folder", "Head", doggy)
node("Part", "Ear", head)
node("SurfaceGui", "Face", head)
local doggy2 = node("Model", "Doggy", pets)
local cat = node("Model", "Cat", pets)
local robot = node("Model", "Robot", workspace)
node("Part", "Baseplate", workspace)

-- ---------------------------------------------------------------------
-- Fake dependencies

local jobs = {}
local captures = { begin = 0, finish = 0 }
local selection = {}
local presetList = {}
local saved, uploaded, libraryItems = {}, {}, {}
local folders = {}
local uploaderStatus = { running = true, configured = true, features = {} }

-- The user's current setup (colors as Color3-like tables).
local userState = {
	iconWidth = 256, iconHeight = 256, fov = 50, orbitYaw = 0, orbitPitch = -15,
	keyA = { R = 1, G = 0, B = 1 }, keyB = { R = 0, G = 1, B = 0 }, solidBg = { R = 0, G = 0, B = 0 },
}

-- WorkflowSchema stand-in (the real one needs Roblox types): parts allow
-- Color/Material/Transparency, selectors are name paths.
local Schema = {
	deepCopy = deepCopy,
	isPropertyAllowed = function(inst, prop)
		if inst:IsA("SurfaceGui") then return prop == "Enabled" end
		return inst:IsA("BasePart") and (prop == "Color" or prop == "Material" or prop == "Transparency")
	end,
	allowedProperties = function(inst)
		if inst:IsA("SurfaceGui") then return { "Enabled" } end
		return if inst:IsA("BasePart") then { "Color", "Material", "Transparency" } else {}
	end,
	matchDisplay = function(match)
		return if match.className ~= "" then "Every " .. match.className else "Everything in the model"
	end,
	coerceValue = function(raw, original)
		if type(original) == "number" then
			local n = tonumber(raw)
			return n, if n then nil else "Expected a number."
		end
		return raw, nil
	end,
	selectorFromInstances = function(rootInst, leaf)
		local names, x = {}, leaf
		while x and x ~= rootInst do
			table.insert(names, 1, x.Name)
			x = x.Parent
		end
		if x ~= rootInst then return nil, "outside the target" end
		local segments = {}
		for _, name in names do table.insert(segments, { name = name, className = "Part", occurrence = 1 }) end
		return { segments = segments, displayPath = if #names > 0 then table.concat(names, "/") else "(target)", expectedClass = leaf.ClassName }
	end,
	resolveSelector = function(rootInst, selector)
		local x = rootInst
		for _, seg in selector.segments do
			x = x:FindFirstChild(seg.name)
			if not x then return nil, "missing " .. seg.name end
		end
		return x
	end,
	sanitizeSelector = function(raw)
		if type(raw) ~= "table" or type(raw.segments) ~= "table" then return nil end
		if raw.match then
			return { segments = {}, match = raw.match, displayPath = if raw.match.className ~= "" then "Every " .. raw.match.className else "Everything in the model" }
		end
		return raw
	end,
	sanitize = function(raw)
		local out = deepCopy(raw)
		out.id = out.id or ("workflow_" .. out.name)
		out.targetCondition = out.targetCondition or { mode = "all", rules = {} }
		for _, g in out.groups do
			g.name = g.name or "Step"
			g.nameTemplate = g.nameTemplate or (if g.kind == "variants" then "{name}_{variant}" else "{name}")
			g.condition = g.condition or { mode = "all", rules = {} }
			g.columns = g.columns or {}
			g.rows = g.rows or {}
		end
		return out
	end,
}

function Schema.expandMatch(rootInst, match, property)
	local out = {}
	local function consider(x)
		if match.name ~= "" and x.Name ~= match.name then return end
		if match.className ~= "" and not x:IsA(match.className) then return end
		if Schema.isPropertyAllowed(x, property) then table.insert(out, x) end
	end
	consider(rootInst)
	for _, x in rootInst:GetDescendants() do consider(x) end
	return out
end

-- Workflows: a store and a compiler that expands rows into jobs (skips Cat,
-- as a target filter would).
local savedWorkflows = {}
local workflows = {
	store = {
		list = function() return savedWorkflows end,
		save = function(wf)
			for i, w in savedWorkflows do
				if w.id == wf.id then
					savedWorkflows[i] = wf
					return true
				end
			end
			table.insert(savedWorkflows, wf)
			return true
		end,
		remove = function(id)
			for i, w in savedWorkflows do
				if w.id == id then
					table.remove(savedWorkflows, i)
					return true
				end
			end
			return false, "gone"
		end,
	},
	compile = function(wf, sources)
		local plan = { jobs = {}, skipped = {}, diagnostics = {}, blocking = false }
		for _, source in sources do
			if source.Name == "Cat" then
				table.insert(plan.skipped, { source = source, name = "Cat", reason = "Target condition: tag 'Pet' was missing" })
				continue
			end
			for _, g in wf.groups do
				local rows = if g.kind == "variants" then g.rows else { { label = "", values = {} } }
				for _, row in rows do
					local changes = {}
					for _, c in g.changes do
						local value = string.gsub(c.valueTemplate, "{value}", row.values.value or "")
						local leaves = if c.selector.match then Schema.expandMatch(source, c.selector.match, c.property) else { "path" }
						for _, leaf in leaves do
							local selector = if leaf == "path" then c.selector else Schema.selectorFromInstances(source, leaf)
							table.insert(changes, { selector = selector, property = c.property, value = value, displayValue = value })
						end
					end
					table.insert(plan.jobs, {
						source = source,
						name = (string.gsub(string.gsub(g.nameTemplate, "{name}", source.Name), "{variant}", row.label)),
						groupLabel = g.name,
						variantLabel = row.label,
						presetName = g.presetName or "Current setup",
						presetValues = Presets.sanitizeValues(Presets.fromState("Current setup", userState).values),
						width = 256, height = 256,
						changes = changes,
					})
				end
			end
		end
		return plan
	end,
}

-- Whole view: a fake camera, CFrame/Vector3 and the headless capture.
local function cframe(c)
	return { c = c, GetComponents = function(self) return table.unpack(self.c) end }
end
local vmt = {}
local function v3(x, y, z)
	return setmetatable({ X = x, Y = y, Z = z, Magnitude = math.sqrt(x * x + y * y + z * z) }, vmt)
end
vmt.__sub = function(a, b) return v3(a.X - b.X, a.Y - b.Y, a.Z - b.Z) end
local userCamera = cframe({ 1, 2, 3, 1, 0, 0, 0, 1, 0, 0, 0, 1 })
local camera = {
	CFrame = userCamera, FieldOfView = 70, CameraType = "Fixed", Focus = "focus",
	ViewportSize = { X = 1600, Y = 900 },
}
workspace.CurrentCamera = camera
local sceneCalls = {}
local views = {}

-- The PixelForge Studio filmstrip.
local filmstripShots, pushed, shown = {}, {}, {}
table.insert(filmstripShots, {
	id = 1, name = "HandShot", buffer = buffer.create(32 * 32 * 4), width = 32, height = 32,
	hasTransparency = true, keptGlow = false, edits = { glowEnabled = true }, uploadedId = "555",
})

local tools = AgentTools.create({
	state = userState,
	Presets = Presets,
	Stylize = Stylize,
	Schema = Schema,
	workflows = workflows,
	captureTarget = function(target, opts)
		assert(target == nil and opts.sceneMode == true, "Whole view captures the scene, no target")
		table.insert(sceneCalls, { opts = opts, cf = camera.CFrame, fov = camera.FieldOfView, kind = camera.CameraType })
		return buffer.create(opts.iconWidth * opts.iconHeight * 4)
	end,
	rig = {
		orbitTargetCFrame = function() return cframe({ 0, 10, 20, 1, 0, 0, 0, 1, 0, 0, 0, 1 }) end,
		computeFitOrbit = function() return 1, 0, 0 end,
	},
	scenePresetStore = {
		list = function() return views end,
		find = function(name)
			for _, p in views do if p.name == name then return p end end
			return nil
		end,
		put = function(name, preset, overwrite)
			for i, p in views do
				if p.name == name then
					if not overwrite then return false, "exists" end
					views[i] = preset
					return true
				end
			end
			table.insert(views, preset)
			return true
		end,
		remove = function() return false, "nope" end,
	},
	filmstrip = {
		list = function() return filmstripShots end,
		selectedId = function() return 1 end,
		push = function(data)
			table.insert(pushed, data)
			if data.replaceId then
				for _, s in filmstripShots do
					if s.id == data.replaceId then return s end
				end
			end
			local s = { id = #filmstripShots + 1, name = data.name, buffer = data.buffer, width = data.width, height = data.height, edits = data.edits }
			table.insert(filmstripShots, s)
			return s
		end,
		show = function(id)
			table.insert(shown, id)
			return true
		end,
	},
	RANGES = {
		fovMin = 5, fovMax = 90, yawMin = -180, yawMax = 180, pitchMin = -89, pitchMax = 89,
		rollMin = -180, rollMax = 180, distMin = 0.3, distMax = 4, panMin = -2, panMax = 2,
	},
	root = place,
	yield = function() end,
	services = {
		Selection = {
			Get = function() return selection end,
			Set = function(_, list) selection = list end,
		},
		CollectionService = { HasTag = function() return false end },
		RunService = { IsRunning = function() return false end },
		AssetService = {},
		Workspace = workspace,
		CFrame = {
			new = function(...) return cframe({ ... }) end,
			lookAt = function(p) return cframe({ p.X, p.Y, p.Z, 1, 0, 0, 0, 1, 0, 0, 0, 1 }) end,
		},
		Vector3 = { new = v3 },
		CameraType = { Scriptable = "Scriptable" },
		Color3 = { new = function(r, g, b) return { R = r, G = g, B = b } end },
	},
	jobCapture = {
		capture = function(job, hooks)
			-- Like JobCapture: prepare (pose, pivot) runs on a private copy.
			local v = deepCopy(job.presetValues)
			if hooks.prepare then hooks.prepare(job.source, v) end
			if hooks.cleanup then hooks.cleanup() end
			job.prepared = v
			job.pivot = v.centerCustomPart and v.centerCustomPart.Name
			table.insert(jobs, job)
			return true, {
				values = v,
				frameValues = {},
				raw = buffer.tostring(buffer.create(job.width * job.height * 4)),
				hasTransparency = true,
			}
		end,
		renderItem = function(item, w, h)
			return buffer.create((w or item.width) * (h or item.height) * 4)
		end,
	},
	AnimationPose = {
		create = function()
			return { apply = function() return true end, setTime = function() end, clear = function() end }
		end,
		optionsFor = function() return { { label = "Wave", animation = { Name = "WaveAnim" } } } end,
		isRig = function(target) return target.Name == "Robot" end,
	},
	uploader = {
		getStatus = function() return uploaderStatus end,
		save = function(_, opts)
			table.insert(saved, opts)
			return true, "/icons/" .. opts.name .. ".png"
		end,
		upload = function(_, opts)
			table.insert(uploaded, opts)
			return true, tostring(1000 + #uploaded)
		end,
	},
	library = {
		getFolders = function() return folders end,
		addFolder = function(name)
			local f = { id = 100 + #folders, name = name }
			table.insert(folders, f)
			return f
		end,
		addItem = function(assetId, name, folderId)
			table.insert(libraryItems, { id = #libraryItems + 1, assetId = assetId, name = name, folderId = folderId })
		end,
		getItems = function() return libraryItems end,
		renameItem = function(id, name)
			for _, it in libraryItems do if it.id == id then it.name = name end end
		end,
		moveItem = function(id, folderId)
			for _, it in libraryItems do if it.id == id then it.folderId = folderId end end
		end,
		deleteItem = function(id)
			for i, it in libraryItems do
				if it.id == id then table.remove(libraryItems, i) return end
			end
		end,
		renameFolder = function(id, name)
			for _, f in folders do if f.id == id then f.name = name end end
		end,
		deleteFolder = function(id)
			for i, f in folders do
				if f.id == id then table.remove(folders, i) break end
			end
			for i = #libraryItems, 1, -1 do
				if libraryItems[i].folderId == id then table.remove(libraryItems, i) end
			end
		end,
	},
	uiPreview = {},
	presetStore = {
		list = function() return presetList end,
		find = function(name)
			for _, p in presetList do if p.name == name then return p end end
			return nil
		end,
		put = function(name, values)
			local clean = Presets.sanitize({ name = name, values = values })
			table.insert(presetList, clean)
			return true
		end,
		remove = function() return false, "nope" end,
	},
	setStatus = function() end,
	batchOpen = function() return false end,
	beginCapture = function() captures.begin += 1 end,
	endCapture = function() captures.finish += 1 end,
})

local ctx = { progress = function() end, cancelled = function() return false end }
local function run(tool, args)
	return tools.run({ tool = tool, args = args }, ctx)
end
local function expectError(pattern: string, tool: string, args)
	local ok, err = pcall(run, tool, args)
	assert(not ok, tool .. " should fail")
	assert(string.find(tostring(err), pattern), "unexpected error: " .. tostring(err))
end

-- ---------------------------------------------------------------------
-- capture: allowlist, clamping, style starting values, variants, names

do
	local result, images = run("capture", {
		targets = { "ReplicatedStorage/Pets/Doggy", "ReplicatedStorage.Pets.Cat" },
		settings = { fov = 500, orbitYaw = 145, styleMode = "Pixel art", outlineColor = "#ff0000", bogus = 1, iconWidth = 64, iconHeight = 64 },
		variants = { { label = "Front", settings = { orbitYaw = 180 } }, { settings = { orbitPitch = 30, pose = { animation = "wave" } } } },
	})
	assert(#result.shots == 4, "two targets x two variants")
	assert(#images == 4 and images[1].label == "s1", "one labelled preview per shot")
	assert(images[1].w == 64, "previews are never upscaled")
	assert(captures.begin == 1 and captures.finish == 1, "the viewport is borrowed once per call")
	local v = jobs[1].presetValues
	assert(v.fov == 90, "fov clamps to the camera range")
	assert(v.framingMode == "Auto", "agents default to Auto framing")
	assert(v.orbitYaw == 180, "variant settings layer over the common settings")
	assert(jobs[2].presetValues.orbitYaw == 145 and jobs[2].presetValues.orbitPitch == 30)
	assert(v.styleMode == "Pixel art")
	assert(math.abs(v.styleSize - Stylize.MODE_FIELDS["Pixel art"].styleSize.default) < 1e-9, "picking a style applies its starting look")
	assert(v.outlineColor[1] == 1 and v.outlineColor[2] == 0, "hex colors are accepted")
	assert(v.bogus == nil, "unknown keys never reach the capture")
	assert(result.ignored[1] == "settings.bogus" and result.hint, "unknown keys are reported, not silently dropped")
	assert(result.shots[1].name == "Doggy_Front" and result.shots[2].name == "Doggy_B", "variant labels name the shots")
	assert(result.shots[3].target == "ReplicatedStorage/Pets/Cat")
end

expectError("not a Model or Part", "capture", { targets = { "ReplicatedStorage/Pets" } })
expectError("No preset named", "capture", { targets = { "ReplicatedStorage/Pets/Cat" }, preset = "Missing" })
expectError("Nothing at", "capture", { targets = { "ReplicatedStorage/Pets/Ghost" } })
expectError("more than 60", "capture", { targets = table.create(61, "ReplicatedStorage/Pets/Cat") })

-- ---------------------------------------------------------------------
-- edit: effects only, reset

do
	local result = run("edit", { shots = { "s1" }, effects = { fov = 10, glowEnabled = true, glowColor = { 255, 128, 0 } } })
	assert(result.shots[1].camera.fov == 90, "edit never changes capture settings")
	assert(table.find(result.shots[1].effects, "glow"), "glow is on")
	run("edit", { shots = { "s1" }, reset = true })
	local listed = run("shots", { action = "list" })
	assert(not table.find(listed.shots[1].effects, "glow"), "reset clears effects")
	expectError("Unknown shot", "edit", { shots = { "s99" }, effects = {} })
end

-- ---------------------------------------------------------------------
-- shots, presets

do
	assert(run("shots", { action = "rename", names = { S2 = "Pupper" } }).renamed == 1, "ids are case-insensitive")
	assert(run("shots", { action = "discard", ids = { "s4" } }).remaining == 3)
	local saved = run("presets", { action = "save", name = "Pet icons", fromShot = "s2" })
	assert(saved.saved == "Pet icons")
	assert(presetList[1].values.framingMode == "Auto", "saved presets keep explicit Auto framing")
	local listed = run("presets", { action = "list" })
	assert(listed.presets[1].name == "Pet icons")
	local _, images = run("capture", { targets = { "ReplicatedStorage/Pets/Cat" }, preset = "Pet icons" })
	assert(#images == 1)
end

-- ---------------------------------------------------------------------
-- publish: per-icon path, names, ids table, Library folder

do
	local result = run("publish", { shots = { "s1", "s2" }, mode = "both", folder = "Pets", names = { s1 = "DoggyIcon" } })
	assert(result.saved == 2 and result.uploaded == 2 and result.failed == 0)
	assert(result.ids.DoggyIcon == "rbxassetid://1001", "ids map names to rbxassetid urls")
	assert(result.ids.Pupper ~= nil, "renamed shots publish under their new name")
	assert(string.find(result.luau, "[\"DoggyIcon\"] = \"rbxassetid://1001\"", 1, true), "Luau table is ready to paste")
	assert(saved[1].subdir == "Pets", "the folder is the save subfolder")
	assert(#folders == 1 and libraryItems[1].folderId == folders[1].id, "uploads are recorded in one Library folder")
	uploaderStatus = { running = true, configured = false, features = {} }
	expectError("save%-only", "publish", { shots = { "all" }, mode = "upload" })
	uploaderStatus = { running = false, configured = false, error = "offline" }
	expectError("offline", "publish", { shots = { "all" }, mode = "save" })
end

-- ---------------------------------------------------------------------
-- find, select, paths

do
	local found = run("find", { query = "pet" })
	assert(found.total == 3, "a matching folder name counts for the models inside")
	assert(found.containers[1].path == "ReplicatedStorage/Pets" and found.containers[1].count == 3)
	local paths = {}
	for _, r in found.results do paths[r.path] = true end
	assert(paths["ReplicatedStorage/Pets/Doggy#2"], "same-named siblings get #n paths")
	local rigs = run("find", { query = "robot" })
	assert(rigs.results[1].poses[1] == "Wave", "rigs list their poses")
	local everything = run("find", {})
	for _, r in everything.results do assert(r.name ~= "Body", "parts inside models are not separate targets") end
	local sel = run("select", { paths = { "ReplicatedStorage/Pets/Doggy#2", "Nope/Nothing" } })
	assert(sel.selected == 1 and selection[1] == doggy2 and sel.missing[1] == "Nope/Nothing")
	assert(run("status", {}).place == "TestPlace")
end

-- ---------------------------------------------------------------------
-- capture: inline changes ("*" = every part), picked pivot

do
	table.clear(jobs)
	local result = run("capture", {
		targets = { "ReplicatedStorage/Pets/Doggy" },
		settings = { centerPart = "Head/Ear" },
		variants = {
			{ label = "Red", changes = { { part = "Body", property = "Color", value = "#ff0000" } } },
			{ label = "Gold", changes = { { part = "*", property = "Material", value = "Foil" } } },
			{ label = "Clear", changes = { { part = "", property = "Transparency", value = 0.5 } } },
		},
	})
	assert(#jobs == 2 and #result.shots == 3, "a change the target can't take fails only that shot")
	assert(result.shots[3].ok == false and string.find(result.shots[3].error, "can't change"), "the error names the problem")
	local red, gold = jobs[1], jobs[2]
	assert(#red.changes == 1 and red.changes[1].selector.displayPath == "Body" and red.changes[1].value == "#ff0000")
	assert(#gold.changes == 2, "\"*\" expands to everything that can take the property (Body, Ear)")
	assert(result.shots[2].changes[1] == "everything in the model: Material = Foil (2 found)", "shots list their changes")
	assert(result.shots[1].name == "Doggy_Red")
	assert(red.prepared.centerMode == "Custom" and red.pivot == "Ear", "centerPart orbits the picked part")
	expectError("has no part", "capture", { targets = { "ReplicatedStorage/Pets/Cat" }, changes = { { part = "Body", property = "Color", value = "#00ff00" } } })
	table.clear(jobs)
	local faces = run("capture", {
		targets = { "ReplicatedStorage/Pets/Doggy", "ReplicatedStorage/Pets/Cat" },
		changes = { { part = "*", className = "SurfaceGui", property = "Enabled", value = false } },
	})
	assert(#jobs == 2 and #jobs[1].changes == 1 and jobs[1].changes[1].selector.displayPath == "Head/Face", "every SurfaceGui, wherever it sits")
	assert(jobs[1].changes[1].value == "false" and faces.shots[1].changes[1] == "every surfacegui: Enabled = false (1 found)")
	assert(#jobs[2].changes == 0 and string.find(faces.shots[2].changes[1], "none here"), "a model without one still captures")
	expectError("centerPart must be a part", "capture", { targets = { "ReplicatedStorage/Pets/Doggy" }, settings = { centerPart = "Head" } })
end

-- ---------------------------------------------------------------------
-- workflows: save from the agent shape, get round trip, preview, run

do
	local saved = run("workflows", {
		action = "save",
		sample = "ReplicatedStorage/Pets/Doggy",
		workflow = {
			name = "Pet colors",
			filter = { rules = { { kind = "tag", value = "Pet" } } },
			steps = {
				{ name = "Original", kind = "capture" },
				{ name = "Colors", kind = "variants", changes = { { part = "Body", property = "Color", value = "{value}" } },
					rows = { { label = "Red", value = "#ff0000" }, { label = "Blue", value = { 0, 0, 255 } } } },
			},
		},
	})
	assert(saved.saved == "Pet colors" and saved.preview.icons == 3, "save previews on the sample: original + 2 colors")
	local wf = savedWorkflows[1]
	assert(wf.targetCondition.rules[1].key == "Pet", "a tag rule's value becomes its key")
	local colors = wf.groups[2]
	assert(colors.changes[1].selector.displayPath == "Body" and colors.changes[1].valueTemplate == "{value}")
	assert(colors.rows[2].values.value == "0, 0, 255" and colors.columns[1].key == "value", "rows get a value column")
	expectError("exists", "workflows", { action = "save", workflow = { name = "pet colors", steps = { { kind = "capture" } } } })
	expectError("Pass sample", "workflows", { action = "save", workflow = { name = "X", steps = { { changes = { { part = "Body", property = "Color", value = "#fff" } } } } } })
	expectError("Workflows have no steps%[1%]%.hide", "workflows", { action = "save", workflow = { name = "Y", steps = { { kind = "capture", hide = { "Face" } } } } })
	local faceless = run("workflows", {
		action = "save",
		workflow = { name = "No faces", steps = { { name = "Faceless", nameTemplate = "{name}_NoFace", changes = { { part = "*", className = "SurfaceGui", property = "Enabled", value = false } } } } },
	})
	assert(faceless.saved == "No faces", "class-wide changes need no sample")
	local fgot = run("workflows", { action = "get", name = "No faces" }).workflow.steps[1].changes[1]
	assert(fgot.part == "*" and fgot.className == "SurfaceGui" and fgot.selector == nil, "get reads them back as \"*\" + className")
	table.clear(jobs)
	local fshots = run("capture", { targets = { "ReplicatedStorage/Pets/Doggy" }, workflow = "No faces" })
	assert(fshots.shots[1].name == "Doggy_NoFace" and jobs[1].changes[1].selector.displayPath == "Head/Face", "the workflow finds each model's SurfaceGui")
	run("workflows", { action = "delete", name = "No faces" })

	local got = run("workflows", { action = "get", name = "PET COLORS" }).workflow
	assert(got.steps[2].changes[1].part == "Body" and got.steps[2].rows[1].label == "Red", "get returns parts as paths")
	-- What get returns saves back unchanged, no sample needed (selectors ride along).
	local again = run("workflows", { action = "save", overwrite = true, workflow = got })
	assert(again.saved == "Pet colors" and #savedWorkflows == 1, "overwrite replaces in place")
	assert(run("workflows", {}).workflows[1].steps[2].variants == 2)

	local preview = run("workflows", { action = "preview", name = "Pet colors", targets = { "ReplicatedStorage/Pets/Doggy", "ReplicatedStorage/Pets/Cat" } })
	assert(preview.icons == 3 and preview.notes[1].skipped == "Cat", "preview names the icons and the skips")

	table.clear(jobs)
	local result = run("capture", { targets = { "ReplicatedStorage/Pets/Doggy", "ReplicatedStorage/Pets/Cat" }, workflow = "Pet colors", settings = { iconWidth = 64, iconHeight = 64 } })
	assert(result.workflow == "Pet colors" and #result.shots == 3 and #jobs == 3)
	assert(result.shots[2].name == "Doggy_Red" and result.shots[2].step == "Colors", "workflow names and steps carry over")
	assert(jobs[2].changes[1].value == "#ff0000" and jobs[2].presetValues.framingMode == "Auto", "workflow changes run, framed with Auto fit")
	assert(jobs[1].width == 64, "agent settings layer over the workflow's preset")
	assert(result.skipped[1].name == "Cat", "skips are reported")
	expectError("not both", "capture", { targets = { "ReplicatedStorage/Pets/Doggy" }, workflow = "Pet colors", variants = { {}, {} } })
	expectError("No workflow named", "capture", { targets = { "ReplicatedStorage/Pets/Doggy" }, workflow = "Nope" })
	assert(table.find(run("status", {}).workflows, "Pet colors"), "status lists workflows")
end

-- ---------------------------------------------------------------------
-- capture_view: current view, explicit camera, around a model; saved views

do
	local result = run("capture_view", {
		settings = { iconWidth = 160, iconHeight = 90 },
		variants = { { label = "Here" }, { label = "High", camera = { position = { 0, 50, 0 }, lookAt = { 0, 0, 10 } }, settings = { fov = 40 } } },
	})
	assert(#result.shots == 2 and result.shots[1].name == "View_Here")
	assert(sceneCalls[1].cf == userCamera and sceneCalls[1].fov == 70, "no camera = the user's current view")
	assert(sceneCalls[2].cf.c[2] == 50 and sceneCalls[2].fov == 40 and sceneCalls[2].kind == "Scriptable")
	assert(camera.CFrame == userCamera and camera.FieldOfView == 70 and camera.CameraType == "Fixed", "the user's camera comes back")
	assert(result.shots[1].camera.wholeView and result.shots[1].size[1] == 160)
	local id = result.shots[2].id
	assert(run("presets", { action = "save", kind = "scene", name = "Lobby", fromShot = id }).saved == "Lobby")
	assert(views[1].values.cam[2] == 50 and views[1].values.fov == 40 and views[1].values.aspectRatio == "16:9", "a view stores the camera")
	expectError("capture_view shot", "presets", { action = "save", kind = "scene", name = "Bad", fromShot = "s1" })
	expectError("Whole view shot", "presets", { action = "save", name = "Bad", fromShot = id })
	local again = run("capture_view", { view = "Lobby" })
	assert(again.shots[1].name == "Lobby" and sceneCalls[3].cf.c[2] == 50 and sceneCalls[3].opts.iconWidth == 160, "views replay camera and size")
	assert(run("presets", { action = "list", kind = "scene" }).views[1].name == "Lobby")
	local around = run("capture_view", { around = "Workspace/Robot" })
	assert(around.shots[1].name == "Robot_Scene" and sceneCalls[4].cf.c[3] == 20, "around frames the model in its scene")
	expectError("isn't in Workspace", "capture_view", { around = "ReplicatedStorage/Pets/Cat" })
	expectError("No saved view", "capture_view", { view = "Nope" })
end

-- ---------------------------------------------------------------------
-- filmstrip: list, import the user's shot, send it back in place, send new

do
	local listed = run("filmstrip", {})
	assert(listed.shots[1].name == "HandShot" and listed.shots[1].selected and listed.shots[1].uploaded == "rbxassetid://555")
	assert(table.find(listed.shots[1].effects, "glow"))
	local imported = run("filmstrip", { action = "import", ids = { "1" } })
	local sid = imported.shots[1].id
	assert(imported.shots[1].name == "HandShot" and imported.shots[1].camera.capturedBy, "imports keep the user's name")
	assert(table.find(imported.shots[1].effects, "glow"), "imports keep the user's effects")
	run("edit", { shots = { sid }, effects = { outlineEnabled = true } })
	local sent = run("filmstrip", { action = "send", shots = { sid, "s1" } })
	assert(#sent.sent == 2 and sent.opened, "send opens PixelForge Studio")
	assert(pushed[1].replaceId == 1 and pushed[1].edits.outlineEnabled == true, "an imported shot is updated in place")
	assert(pushed[2].replaceId == nil and #filmstripShots == 2 and shown[1] == 2, "new shots join the filmstrip")
	expectError("No filmstrip shot", "filmstrip", { action = "import", ids = { "9" } })
end

-- ---------------------------------------------------------------------
-- library: search ids, folders, move, rename, remove, delete_folder

do
	local found = run("library", { search = "doggy" })
	local entry = found.items[1]
	assert(entry.id and entry.imageId == "rbxassetid://1001")
	assert(run("library", { action = "create_folder", name = "Shop" }).created)
	assert(run("library", { action = "create_folder", name = "shop" }).existed, "folder names are case-insensitive")
	assert(run("library", { action = "move", items = { entry.imageId }, folder = "Shop" }).moved == 1)
	assert(run("library", { folder = "Shop" }).total == 1, "search filters by folder")
	assert(run("library", { action = "rename", items = { tostring(entry.id) }, name = "Dog" }).renamed == "Dog")
	assert(run("library", { action = "rename", folder = "Shop", name = "Store" }).renamedFolder == "Store")
	assert(run("library", { action = "move", items = { entry.id } }).folder == "(top level)")
	local removed = run("library", { action = "remove", items = { "rbxassetid://1002", "404" } })
	assert(removed.removed == 1 and removed.missing[1] == "404")
	run("library", { action = "move", items = { entry.id }, folder = "Old" })
	assert(run("library", { action = "delete_folder", folder = "Old" }).removedEntries == 1)
	expectError("None of those", "library", { action = "remove", items = { "999999999999" } })
end

-- ---------------------------------------------------------------------
-- angles wrap instead of clamping

do
	table.clear(jobs)
	run("capture", {
		targets = { "ReplicatedStorage/Pets/Cat" },
		variants = { { settings = { orbitYaw = 215 } }, { settings = { orbitYaw = 180, orbitRoll = -190 } } },
	})
	assert(jobs[1].presetValues.orbitYaw == -145, "yaw wraps around instead of clamping to 180")
	assert(jobs[2].presetValues.orbitYaw == 180 and jobs[2].presetValues.orbitRoll == 170, "180 stays 180; roll wraps too")
end

print("AgentTools.spec: all passed")
