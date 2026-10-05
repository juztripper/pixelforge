-- AgentTools regressions with a fake data model, fake capture core and fake
-- Uploader: settings allowlist/clamping, variants, effects-only edits,
-- presets, publish ids, find, and path round trips.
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
	if parent then table.insert(parent.children, n) end
	return n
end

local place = node("DataModel", "TestPlace", nil)
local workspace = node("Workspace", "Workspace", place)
local storage = node("Service", "ReplicatedStorage", place)
local pets = node("Folder", "Pets", storage)
local doggy = node("Model", "Doggy", pets)
node("Part", "Body", doggy)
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

local tools = AgentTools.create({
	-- The user's current setup (colors as Color3-like tables).
	state = {
		iconWidth = 256, iconHeight = 256, fov = 50, orbitYaw = 0, orbitPitch = -15,
		keyA = { R = 1, G = 0, B = 1 }, keyB = { R = 0, G = 1, B = 0 }, solidBg = { R = 0, G = 0, B = 0 },
	},
	Presets = Presets,
	Stylize = Stylize,
	Schema = { deepCopy = deepCopy },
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
	},
	jobCapture = {
		capture = function(job, hooks)
			if hooks.prepare then hooks.prepare(job.source, job.presetValues) end
			if hooks.cleanup then hooks.cleanup() end
			table.insert(jobs, job)
			return true, {
				values = deepCopy(job.presetValues),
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
			local f = { id = #folders + 1, name = name }
			table.insert(folders, f)
			return f
		end,
		addItem = function(assetId, name, folderId)
			table.insert(libraryItems, { assetId = assetId, name = name, folderId = folderId })
		end,
		getItems = function() return libraryItems end,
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
	assert(v.bogus == nil, "unknown keys are dropped")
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
	assert(#folders == 1 and libraryItems[1].folderId == 1, "uploads are recorded in one Library folder")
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

print("AgentTools.spec: all passed")
