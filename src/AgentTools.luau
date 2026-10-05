--!nocheck
-- AgentTools: what an AI agent may do inside Studio, one handler per tool of
-- the Uploader's catalog (helper/lib/tools.js; keep the two in sync).
--
-- Every argument is untrusted JSON. Paths resolve through FindFirstChild-style
-- lookups only, capture settings and effects pass an allowlist and then
-- Presets' sanitizers, and nothing here can run code or write a script, so
-- the store-scanner rules hold by construction. Permissions and approvals are
-- enforced by the Uploader before a command ever reaches this module.
--
-- Captures reuse JobCapture (the Batch Export core): each target is cloned,
-- staged away from the scene, shot, and destroyed; the user's models are never
-- moved or edited. Shots live here in memory (`s1`, `s2`, ...) until
-- discarded, keeping the UNGRADED pixels so effects can change without a
-- recapture.
--
-- Everything a person can do by hand is reachable here too: Capture Workflows
-- (run, preview, save), typed visual changes on the staged copy, a picked
-- orbit pivot, Whole view (scene) shots and saved views, the PixelForge
-- Studio filmstrip both ways, and Library organizing. Changes and workflows
-- are the same allowlisted data the workflow editor writes (WorkflowSchema).
--
-- AgentTools.create(deps) -> { run(command, ctx) -> (result, images?), cleanup() }

local AgentTools = {}

local MAX_JOBS = 60
local MAX_SHOTS = 200
local MAX_SHOT_BYTES = 256 * 1024 * 1024
local MAX_SCAN = 60000
-- Typed changes per shot ("*" expands to every part of the model).
local MAX_CHANGES = 2000
local SEARCH_ROOTS = { "Workspace", "ReplicatedStorage", "ServerStorage", "ReplicatedFirst", "StarterPack", "StarterPlayer" }
-- Uploader.batch chunking (same budget Batch Export uses).
local CHUNK_UPLOADS, CHUNK_ENTRIES, CHUNK_BYTES = 8, 32, 32 * 1024 * 1024

local function fail(message: string)
	error(message, 0)
end

-- ---------------------------------------------------------------------
-- Paths: "ReplicatedStorage/Pets/Doggy"; "Name#2" is the second child with
-- that name, so same-named siblings stay addressable.

local function pathOf(inst: Instance, root: Instance): string
	local parts = {}
	local node = inst
	while node and node ~= root do
		local name = node.Name
		local parent = node.Parent
		if parent and parent ~= root then
			local seen, index = 0, 1
			for _, sibling in parent:GetChildren() do
				if sibling.Name == name then
					seen += 1
					if sibling == node then index = seen end
				end
			end
			if index > 1 then name = name .. "#" .. index end
		end
		table.insert(parts, 1, name)
		node = parent
	end
	return table.concat(parts, "/")
end

local function resolvePath(path: any, root: Instance): (Instance?, string?)
	if type(path) ~= "string" or path == "" then return nil, "Empty path." end
	local text = string.gsub(path, "^game[/.]", "")
	-- Agents sometimes write Luau-style dotted paths.
	if not string.find(text, "/", 1, true) then text = string.gsub(text, "%.", "/") end
	local node: Instance = root
	for segment in string.gmatch(text, "[^/]+") do
		local name, index = string.match(segment, "^(.-)#(%d+)$")
		if not name then name, index = segment, "1" end
		local wanted = tonumber(index) or 1
		local found, seen = nil, 0
		for _, child in node:GetChildren() do
			if child.Name == name then
				seen += 1
				if seen == wanted then
					found = child
					break
				end
			end
		end
		if not found then
			return nil, "Nothing at \"" .. path .. "\" (no \"" .. segment .. "\" in " .. (if node == root then "the place" else node.Name) .. ")."
		end
		node = found
	end
	return node, nil
end

local function isTarget(inst: Instance): boolean
	return (inst:IsA("Model") and not inst:IsA("WorldRoot")) or inst:IsA("BasePart")
end

-- Inside another Model (below `root`)? Then it is part of that model.
local function insideModel(inst: Instance, root: Instance): boolean
	local node = inst.Parent
	while node and node ~= root and node.Parent ~= nil do
		if node:IsA("Model") and not node:IsA("WorldRoot") then return true end
		node = node.Parent
	end
	return false
end

local function cleanName(value: any, maxLength: number): string
	if type(value) ~= "string" then return "" end
	local out = string.gsub(value, "[%c/\\:*?\"<>|%%]", "")
	out = string.gsub(string.gsub(out, "^%s+", ""), "%s+$", "")
	return string.sub(out, 1, maxLength)
end

local function round(n: number, step: number): number
	return math.floor(n / step + 0.5) * step
end

-- Workflow values are text the workflow coercion types against the live
-- property ("#ff0000", "Neon", "0.5", "true", "255, 0, 0").
local function valueText(value: any): string?
	if type(value) == "string" then return value end
	if type(value) == "number" or type(value) == "boolean" then return tostring(value) end
	if type(value) == "table" and #value == 3 then
		return string.format("%s, %s, %s", tostring(value[1]), tostring(value[2]), tostring(value[3]))
	end
	return nil
end

local function aspectText(w: number, h: number): string
	local a, b = math.floor(w), math.floor(h)
	while b ~= 0 do a, b = b, a % b end
	return string.format("%d:%d", w // math.max(a, 1), h // math.max(a, 1))
end

-- ---------------------------------------------------------------------
-- Saved workflow <-> the shape agents read and write: parts are plain paths
-- inside the target ("" = the target itself); the raw selector rides along so
-- a workflow read with `get` saves back unchanged.

local RULE_KINDS = { tag = true, name = true, class = true, attribute = true, descendant = true, property = true }

local function partOf(selector): string
	if selector and selector.match then return "*" end
	if not selector or selector.displayPath == "(target)" or #(selector.segments or {}) == 0 then return "" end
	return selector.displayPath
end

-- A change's target as agents write it: { part } or { part: "*", className?, name? }.
local function agentChange(selector, property: string, value: string)
	local out = { part = partOf(selector), property = property, value = value }
	if selector.match then
		out.className = if selector.match.className ~= "" then selector.match.className else nil
		out.name = if selector.match.name ~= "" then selector.match.name else nil
	else
		out.selector = selector
	end
	return out
end

-- The fields each level of an agent-written workflow may have. Anything else
-- is refused with a pointer to the real shape (silently dropping a made-up
-- "hide" option would save a workflow that quietly does nothing).
local KNOWN_FIELDS = {
	workflow = { name = true, filter = true, steps = true },
	step = { name = true, kind = true, preset = true, nameTemplate = true, when = true, changes = true, rows = true, columns = true },
	change = { part = true, className = true, name = true, property = true, value = true, selector = true },
	row = { label = true, value = true, values = true },
	filter = { mode = true, rules = true },
	rule = { kind = true, key = true, operator = true, value = true, part = true, property = true, negate = true, selector = true },
	column = { key = true, label = true },
}

local function unknownFields(t: any, level: string, where: string, out: { string })
	if type(t) ~= "table" then return end
	for k in t do
		if type(k) == "string" and not KNOWN_FIELDS[level][k] then table.insert(out, where .. "." .. k) end
	end
end

local function agentRules(condition)
	if not condition or #condition.rules == 0 then return nil end
	local rules = {}
	for _, r in condition.rules do
		local out = { kind = r.kind, operator = r.operator, negate = if r.negate then true else nil }
		if r.kind == "tag" or r.kind == "attribute" then out.key = r.key end
		if r.kind ~= "tag" and r.kind ~= "descendant" then out.value = r.value end
		if r.selector then
			out.part = partOf(r.selector)
			out.selector = r.selector
		end
		if r.kind == "property" then out.property = r.property end
		table.insert(rules, out)
	end
	return { mode = condition.mode, rules = rules }
end

local function agentWorkflow(wf)
	local steps = {}
	for _, g in wf.groups do
		local step = {
			name = g.name, kind = g.kind, preset = g.presetName, nameTemplate = g.nameTemplate,
			when = agentRules(g.condition),
		}
		if #g.changes > 0 then
			step.changes = {}
			for _, c in g.changes do
				table.insert(step.changes, agentChange(c.selector, c.property, c.valueTemplate))
			end
		end
		if g.kind == "variants" then
			step.columns, step.rows = {}, {}
			for _, column in g.columns do table.insert(step.columns, { key = column.key, label = column.label }) end
			for _, row in g.rows do table.insert(step.rows, { label = row.label, values = row.values }) end
		end
		table.insert(steps, step)
	end
	return { name = wf.name, filter = agentRules(wf.targetCondition), steps = steps }
end

-- ---------------------------------------------------------------------
-- Settings: an allowlist of preset keys, coerced and clamped, then the
-- regular Presets sanitizer. Capture keys need a recapture; effect keys don't.

local function hexColor(text: string): { number }?
	local hex = string.match(text, "^#?(%x%x%x%x%x%x)$")
	if not hex then return nil end
	return {
		tonumber(string.sub(hex, 1, 2), 16) / 255,
		tonumber(string.sub(hex, 3, 4), 16) / 255,
		tonumber(string.sub(hex, 5, 6), 16) / 255,
	}
end

local function coerce(spec, value: any): any
	local kind = spec.kind
	if kind == "num" then
		if type(value) ~= "number" or value ~= value or math.abs(value) > 1e7 then return nil end
		if spec.wrap then
			-- Angles wrap instead of clamping: 215 means -145, not 180.
			local wrapped = (value + 180) % 360 - 180
			return if wrapped == -180 and value > 0 then 180 else wrapped
		end
		return if spec.min then math.clamp(value, spec.min, spec.max) else value
	elseif kind == "bool" then
		return if type(value) == "boolean" then value else nil
	elseif kind == "enum" then
		return if type(value) == "string" and table.find(spec.options, value) then value else nil
	elseif kind == "rgb" then
		if type(value) == "string" then return hexColor(value) end
		if type(value) ~= "table" then return nil end
		local out = {}
		for i = 1, 3 do
			local c = value[i]
			if type(c) ~= "number" or c ~= c then return nil end
			-- Accept 0-255 bytes as well as 0-1 floats.
			out[i] = math.clamp(if c > 1 then c / 255 else c, 0, 1)
		end
		return out
	end
	return nil
end

function AgentTools.create(deps)
	local state = deps.state
	local Presets = deps.Presets
	local Stylize = deps.Stylize
	local Schema = deps.Schema
	local jobCapture = deps.jobCapture
	local uploader = deps.uploader
	local library = deps.library
	local uiPreview = deps.uiPreview
	local presetStore = deps.presetStore
	local R = deps.RANGES
	-- Optional surfaces (older hosts and tests may leave them out):
	--   workflows = { store, compile(workflow, sources) -> plan }
	--   filmstrip = { list(), push(data) -> (shot?, err?), show(id) -> (ok, err?) }
	--   scenePresetStore = { list, find, put, remove }, captureTarget, rig
	local workflows = deps.workflows
	local filmstrip = deps.filmstrip
	local scenePresetStore = deps.scenePresetStore
	local captureTarget = deps.captureTarget
	local rig = deps.rig or {}
	-- Test seams (tests/AgentTools.spec.luau): the data model and services.
	local root = deps.root or game
	local services = deps.services or {}
	local Selection = services.Selection or game:GetService("Selection")
	local CollectionService = services.CollectionService or game:GetService("CollectionService")
	local AssetService = services.AssetService or game:GetService("AssetService")
	local RunService = services.RunService or game:GetService("RunService")
	local Workspace = services.Workspace or game:GetService("Workspace")
	local CF = services.CFrame or CFrame
	local V3 = services.Vector3 or Vector3
	local CameraTypes = services.CameraType or Enum.CameraType
	local Color = services.Color3 or Color3
	local yield = deps.yield or task.wait
	local function pathFor(inst: Instance): string
		return pathOf(inst, root)
	end
	local function resolve(path: any)
		return resolvePath(path, root)
	end

	-- The settings an agent may set: capture keys + every effect field.
	local SPEC = {
		iconWidth = { kind = "num", min = Presets.MIN_OUTPUT_SIZE, max = Presets.MAX_OUTPUT_SIZE },
		iconHeight = { kind = "num", min = Presets.MIN_OUTPUT_SIZE, max = Presets.MAX_OUTPUT_SIZE },
		framingMode = { kind = "enum", options = { "Auto", "Manual" } },
		fitPadding = { kind = "num", min = 0, max = 20 },
		fov = { kind = "num", min = R.fovMin, max = R.fovMax },
		orbitYaw = { kind = "num", min = R.yawMin, max = R.yawMax, wrap = true },
		orbitPitch = { kind = "num", min = R.pitchMin, max = R.pitchMax },
		orbitRoll = { kind = "num", min = R.rollMin, max = R.rollMax, wrap = true },
		orbitDistance = { kind = "num", min = R.distMin, max = R.distMax },
		panX = { kind = "num", min = R.panMin, max = R.panMax },
		panY = { kind = "num", min = R.panMin, max = R.panMax },
		centerMode = { kind = "enum", options = { "Model", "PrimaryPart" } },
		particleMode = { kind = "enum", options = { "As authored", "Hidden", "Upright sprites" } },
		studioLightEnabled = { kind = "bool" },
		studioLightAzimuth = { kind = "num", min = -180, max = 180 },
		studioLightElevation = { kind = "num", min = -80, max = 80 },
		studioLightStrength = { kind = "num", min = 0, max = 8 },
		studioFillStrength = { kind = "num", min = 0, max = 4 },
		studioLightShadows = { kind = "bool" },
		keepGlow = { kind = "bool" },
	}
	for _, f in Presets.EFFECT_FIELDS do
		SPEC[f.key] = { kind = f.kind, min = f.min, max = f.max, options = f.options, effect = true }
	end

	-- values: sanitized preset values. Returns a new sanitized table.
	local function applySettings(values, overrides, effectsOnly: boolean?)
		local out = Schema.deepCopy(values)
		if type(overrides) == "table" then
			-- Picking a style applies its tuned starting look first, so a bare
			-- { styleMode = "Pixel art" } reads well; explicit fields still win.
			local style = overrides.styleMode
			if type(style) == "string" and style ~= out.styleMode and table.find(Presets.STYLE_MODES, style) then
				for key, value in Stylize.modeChanges(out, style) do
					out[key] = if type(value) == "table" and value.R ~= nil then { value.R, value.G, value.B } else value
				end
			end
			for key, value in overrides do
				local spec = type(key) == "string" and SPEC[key]
				if spec and (spec.effect or not effectsOnly) then
					local clean = coerce(spec, value)
					if clean ~= nil then out[key] = clean end
				end
			end
		end
		out.framingModeExplicit = true
		return Presets.sanitizeValues(out) or out
	end

	local function presetValues(name: any)
		if type(name) ~= "string" or name == "" then return nil end
		local preset = presetStore.find(name)
		if not preset then fail("No preset named \"" .. name .. "\". Use presets {action: \"list\"}.") end
		return Presets.sanitizeValues(Schema.deepCopy(preset.values))
	end

	-- A preset, or the user's current setup with Auto framing (agents should
	-- not inherit a hand-tuned Manual zoom meant for one model).
	local function baseValues(presetName: any)
		local fromPreset = presetValues(presetName)
		if fromPreset then return fromPreset end
		local v = Presets.fromState("Current setup", state).values
		v.framingMode = "Auto"
		return Presets.sanitizeValues(v) or v
	end

	local function activeEffects(v): { string }
		local out = {}
		if v.adjustmentsEnabled then table.insert(out, "color") end
		if v.styleMode and v.styleMode ~= "Original" then table.insert(out, "style:" .. v.styleMode) end
		if v.outlineEnabled then table.insert(out, "outline") end
		if v.glowEnabled then table.insert(out, "glow") end
		if v.shadowEnabled then table.insert(out, "shadow") end
		if v.innerShadowEnabled then table.insert(out, "inner shadow") end
		if v.chromaticEnabled then table.insert(out, "chromatic") end
		return out
	end

	-- ---------------------------------------------------------------------
	-- Shots

	local shots = {}
	local order = {}
	local nextShot = 0
	local shotBytes = 0

	-- source is nil for Whole view shots and filmstrip imports (pass a name).
	local function storeShot(source: Instance?, variant: string?, captured, name: string?)
		nextShot += 1
		local v = captured.values
		-- A picked pivot is a part of the (destroyed) staged copy: never keep it.
		v.centerCustomPart = nil
		local shot = {
			id = "s" .. nextShot,
			name = name or ((source :: any).Name .. (if variant then "_" .. variant else "")),
			path = if source then pathFor(source) else nil,
			variant = variant,
			raw = captured.raw,
			width = v.iconWidth,
			height = v.iconHeight,
			hasTransparency = captured.hasTransparency,
			keptGlow = v.keepGlow == true,
			values = v,
			effects = v, -- JobCapture.renderItem reads item.effects
		}
		shots[shot.id] = shot
		table.insert(order, shot.id)
		shotBytes += #captured.raw
		return shot
	end

	local function discard(id: string)
		local shot = shots[id]
		if not shot then return end
		shots[id] = nil
		local i = table.find(order, id)
		if i then table.remove(order, i) end
		shotBytes -= #shot.raw
	end

	local function shotSummary(shot)
		local v = shot.values
		local camera
		if shot.scene then
			local c = shot.scene.cam
			camera = {
				wholeView = true, fov = round(shot.scene.fov, 0.1),
				position = { round(c[1], 0.01), round(c[2], 0.01), round(c[3], 0.01) },
			}
		elseif shot.imported then
			camera = { capturedBy = "the user in PixelForge Studio" }
		else
			camera = {
				orbitYaw = round(v.orbitYaw, 0.1), orbitPitch = round(v.orbitPitch, 0.1), orbitRoll = round(v.orbitRoll, 0.1),
				fov = round(v.fov, 0.1), framingMode = v.framingMode, fitPadding = v.fitPadding,
			}
		end
		return {
			id = shot.id,
			name = shot.name,
			target = shot.path,
			variant = shot.variant,
			step = shot.step,
			size = { shot.width, shot.height },
			camera = camera,
			changes = shot.changes,
			effects = activeEffects(v),
			inStudio = shot.studioId,
			published = shot.published,
		}
	end

	local function pickShots(ids: any)
		if type(ids) ~= "table" or #ids == 0 then fail("Pass shot ids like [\"s1\"], or [\"all\"].") end
		local out = {}
		if ids[1] == "all" then
			for _, id in order do table.insert(out, shots[id]) end
			if #out == 0 then fail("No shots in memory yet: capture first.") end
			return out
		end
		for _, raw in ids do
			local shot = shots[string.lower(tostring(raw))]
			if not shot then fail("Unknown shot \"" .. tostring(raw) .. "\". Use shots {action: \"list\"}.") end
			table.insert(out, shot)
		end
		return out
	end

	local function sideFor(count: number): number
		return if count <= 1 then 512 elseif count <= 4 then 320 elseif count <= 9 then 256 elseif count <= 16 then 192 else 160
	end

	-- One preview image (effects applied), never upscaled.
	local function thumbOf(shot, side: number)
		local scale = math.min(1, side / math.max(shot.width, shot.height))
		local tw = math.max(1, math.floor(shot.width * scale + 0.5))
		local th = math.max(1, math.floor(shot.height * scale + 0.5))
		local buf = jobCapture.renderItem(shot, tw, th)
		return { rgba = buffer.tostring(buf), w = tw, h = th, label = shot.id }
	end

	local function thumbsOf(list, side: number?)
		local images = {}
		local s = side or sideFor(#list)
		for _, shot in list do
			table.insert(images, thumbOf(shot, s))
			yield()
		end
		return images
	end

	-- ---------------------------------------------------------------------
	-- Posing (on the staged clone, never on the user's rig)

	local poseTarget = nil
	local pose = deps.AnimationPose.create({ getSelectedModel = function() return poseTarget end })

	local function posePrepare(spec)
		if type(spec) ~= "table" or type(spec.animation) ~= "string" then return nil end
		return function(target)
			poseTarget = target
			local wanted = string.lower(spec.animation)
			local chosen = nil
			for _, option in deps.AnimationPose.optionsFor(target) do
				if string.lower(option.label) == wanted or string.lower(option.animation.Name) == wanted then
					chosen = option.animation
					break
				end
			end
			if not chosen then fail("\"" .. target.Name .. "\" has no animation called \"" .. spec.animation .. "\" (find lists each rig's poses).") end
			local ok, err = pose.apply(chosen)
			if not ok then fail(err or ("Could not pose " .. target.Name .. ".")) end
			if type(spec.at) == "number" and spec.at == spec.at then pose.setTime(math.clamp(spec.at, 0, 1)) end
		end
	end

	local function poseCleanup()
		pose.clear()
		poseTarget = nil
	end

	-- ---------------------------------------------------------------------
	-- Parts inside a target: a path relative to it ("Body", "Head/Eye#2"), or
	-- an absolute path from `find` that lands inside it. "" is the target.

	local function partIn(target: Instance, part: any): Instance
		if part == nil or part == "" or part == "." then return target end
		if type(part) ~= "string" then fail("Part paths are strings like \"Body\" or \"Head/Eye\".") end
		local inst = resolvePath(part, target)
		if inst then return inst end
		local abs = resolve(part)
		if abs and (abs == target or abs:IsDescendantOf(target)) then return abs end
		fail("\"" .. target.Name .. "\" has no part \"" .. part .. "\" (find {under: \"" .. pathFor(target) .. "\", className: \"BasePart\"} lists them).")
		return target
	end

	-- The relative path of a part inside `source`, re-resolved on the staged
	-- clone (same structure) when the job runs.
	local function relativePart(source: Instance, part: any): string?
		if part == nil or part == "" then return nil end
		local inst = partIn(source, part)
		if not inst:IsA("BasePart") then fail("centerPart must be a part; \"" .. tostring(part) .. "\" is a " .. inst.ClassName .. ".") end
		return pathOf(inst, source)
	end

	-- JobCapture's prepare hook: pose the staged copy, then orbit around the
	-- picked part (Custom pivot) when asked.
	local function prepareFor(poseSpec, centerPath: string?)
		local posing = posePrepare(poseSpec)
		if not posing and not centerPath then return nil end
		return function(target, v)
			if posing then posing(target) end
			if centerPath then
				v.centerMode = "Custom"
				v.centerCustomPart = partIn(target, centerPath)
			end
		end
	end

	-- Inline visual changes -> compiled workflow changes (selector + typed
	-- value) for SubjectSandbox. Only allowlisted visual properties, only ever
	-- applied to the staged copy.
	local function compileChanges(source: Instance, list): ({ any }, { string }?)
		local out, summary = {}, {}
		for i, change in list do
			if type(change) ~= "table" then fail("changes[" .. i .. "] must be { part, property, value }.") end
			local property = if type(change.property) == "string" then change.property else ""
			local text = valueText(change.value)
			if property == "" or text == nil then fail("changes[" .. i .. "] needs a property and a value.") end
			-- "*" (or a className/name without a part) = every object inside the
			-- target that can take the property, optionally only of that class
			-- or name: every SurfaceGui (faces), every part, every "Glow".
			local match = nil
			if change.part == "*" or (change.part == nil and (change.className ~= nil or change.name ~= nil)) then
				match = {
					className = if type(change.className) == "string" then change.className else "",
					name = if type(change.name) == "string" then change.name else "",
				}
			end
			local every = match ~= nil
			local leaves = if match then Schema.expandMatch(source, match, property) else { partIn(source, change.part) }
			local applied = 0
			for _, leaf in leaves do
				if not Schema.isPropertyAllowed(leaf, property) then
					if every then continue end
					local allowed = Schema.allowedProperties(leaf)
					fail(string.format("%s can't change on %s (a %s). Allowed: %s.", property, leaf.Name, leaf.ClassName,
						if #allowed > 0 then table.concat(allowed, ", ") else "nothing (pick a part, decal, texture or effect inside it)"))
				end
				local readOk, original = pcall(function() return (leaf :: any)[property] end)
				if not readOk then fail("Could not read " .. leaf.Name .. "." .. property .. ".") end
				local value, valueError = Schema.coerceValue(text, original)
				if valueError then fail(leaf.Name .. "." .. property .. ": " .. valueError) end
				local selector, selectorError = Schema.selectorFromInstances(source, leaf)
				if not selector then fail(selectorError or "Could not address that part.") end
				table.insert(out, { selector = selector, property = property, value = value, displayValue = text })
				applied += 1
				if #out > MAX_CHANGES then fail("Too many changes for one shot (over " .. MAX_CHANGES .. ").") end
			end
			if every then
				local what = string.lower(Schema.matchDisplay(match))
				table.insert(summary, if applied > 0
					then string.format("%s: %s = %s (%d found)", what, property, text, applied)
					else string.format("%s: %s = %s (none here, skipped)", what, property, text))
			else
				local where = partOf(out[#out].selector)
				table.insert(summary, string.format("%s.%s = %s", if where ~= "" then where else "(target)", property, text))
			end
		end
		return out, if #summary > 0 then summary else nil
	end

	-- ---------------------------------------------------------------------
	-- UI preview images (agent-owned; released on stop/cleanup)

	local previewImages = {}
	local function releasePreview()
		for _, image in previewImages do pcall(function() image:Destroy() end) end
		table.clear(previewImages)
	end

	-- ---------------------------------------------------------------------
	-- Handlers. Each returns (result, images?) or raises fail(message).

	local handlers = {}

	function handlers.status()
		local selection = {}
		for i, inst in Selection:Get() do
			if i > 20 then break end
			table.insert(selection, { path = pathFor(inst), className = inst.ClassName })
		end
		local presetNames, viewNames, workflowNames = {}, {}, {}
		for _, p in presetStore.list() do table.insert(presetNames, p.name) end
		if scenePresetStore then
			for _, p in scenePresetStore.list() do table.insert(viewNames, p.name) end
		end
		if workflows then
			for _, wf in workflows.store.list() do table.insert(workflowNames, wf.name) end
		end
		local v = Presets.fromState("Current setup", state).values
		return {
			place = root.Name,
			playtest = RunService:IsRunning(),
			selection = selection,
			presets = presetNames,
			views = viewNames,
			workflows = workflowNames,
			filmstrip = if filmstrip then #filmstrip.list() else nil,
			shots = #order,
			shotMemoryMB = math.floor(shotBytes / 1048576 + 0.5),
			batchExportOpen = deps.batchOpen(),
			currentSetup = {
				iconWidth = v.iconWidth, iconHeight = v.iconHeight, fov = v.fov,
				orbitYaw = v.orbitYaw, orbitPitch = v.orbitPitch, style = v.styleMode,
				effects = activeEffects(v),
			},
		}
	end

	function handlers.find(args)
		local limit = math.clamp(tonumber(args.limit) or 50, 1, 200)
		local query = if type(args.query) == "string" then string.lower(args.query) else ""
		local className = if type(args.className) == "string" and args.className ~= "" then args.className else nil
		local tag = if type(args.tag) == "string" and args.tag ~= "" then args.tag else nil
		local roots = {}
		if type(args.under) == "string" and args.under ~= "" then
			local root, err = resolve(args.under)
			if not root then fail(err) end
			table.insert(roots, root)
		else
			for _, name in SEARCH_ROOTS do
				local service = root:FindFirstChild(name)
				if service then table.insert(roots, service) end
			end
		end
		local results, containers = {}, {}
		local total, scanned, truncated = 0, 0, false
		for _, root in roots do
			for _, inst in root:GetDescendants() do
				scanned += 1
				if scanned > MAX_SCAN then
					truncated = true
					break
				end
				local candidate
				if className then
					local okIsA, isA = pcall(function() return inst:IsA(className) end)
					candidate = okIsA and isA
				else
					candidate = isTarget(inst) and not insideModel(inst, root)
				end
				if candidate and tag and not CollectionService:HasTag(inst, tag) then candidate = false end
				if candidate and query ~= "" then
					-- A match on a containing folder ("Pets") counts too.
					local hit, node = false, inst
					while node and node ~= root do
						if string.find(string.lower(node.Name), query, 1, true) then
							hit = true
							break
						end
						if node == root then break end
						node = node.Parent
					end
					candidate = hit
				end
				if candidate then
					total += 1
					local parent = inst.Parent
					if parent then containers[parent] = (containers[parent] or 0) + 1 end
					if #results < limit then
						local entry = { path = pathFor(inst), name = inst.Name, className = inst.ClassName }
						local okSize, size = pcall(function()
							return if inst:IsA("Model") then inst:GetExtentsSize() else (inst :: any).Size
						end)
						if okSize and typeof(size) == "Vector3" then
							entry.size = { round(size.X, 0.01), round(size.Y, 0.01), round(size.Z, 0.01) }
						end
						if inst:IsA("Model") and deps.AnimationPose.isRig(inst) then
							local poses = {}
							for i, option in deps.AnimationPose.optionsFor(inst) do
								if i > 12 then break end
								table.insert(poses, option.label)
							end
							entry.poses = poses
						end
						table.insert(results, entry)
					end
				end
			end
			if truncated then break end
		end
		local folderList = {}
		for parent, count in containers do table.insert(folderList, { parent = parent, count = count }) end
		table.sort(folderList, function(a, b) return a.count > b.count end)
		while #folderList > 10 do table.remove(folderList) end
		for i, entry in folderList do folderList[i] = { path = pathFor(entry.parent), count = entry.count } end
		return {
			results = results,
			total = total,
			containers = folderList,
			truncated = truncated or nil,
			hint = if total == 0
				then (if className then "Nothing matched." else "Nothing matched. find lists models and parts; to look inside a model pass className (e.g. \"SurfaceGui\", \"Decal\", \"BasePart\") with under = the model.")
					.. " Try another query, `under`, or ask the user where the models are."
				else nil,
		}
	end

	function handlers.select(args)
		local picked, missing = {}, {}
		for _, path in (if type(args.paths) == "table" then args.paths else {}) do
			local inst = resolve(path)
			if inst then table.insert(picked, inst) else table.insert(missing, tostring(path)) end
		end
		Selection:Set(picked)
		return { selected = #picked, missing = if #missing > 0 then missing else nil }
	end

	-- Settings keys an agent sent that PixelForge doesn't have: reported back
	-- (not silently dropped) so a guessed option never looks like it worked.
	local IGNORED_HINT = "Ignored: those aren't capture settings or effects. To hide, recolor or swap things inside the model use changes, e.g. { part: \"*\", className: \"SurfaceGui\", property: \"Enabled\", value: false }."
	local function ignoredKeys(list): { string }?
		local out = {}
		for _, entry in list do
			local where, t, known = entry[1], entry[2], entry[3]
			if type(t) == "table" then
				for k in t do
					if type(k) == "string" and not (if known then known[k] else (SPEC[k] or k == "pose" or k == "centerPart")) then
						table.insert(out, where .. "." .. k)
					end
				end
			end
		end
		return if #out > 0 then out else nil
	end

	local function memoryFull(w: number, h: number): boolean
		return #order >= MAX_SHOTS or shotBytes + w * h * 4 > MAX_SHOT_BYTES
	end
	local MEMORY_FULL = "Shot memory is full: discard shots you no longer need (shots {action: \"discard\"})."

	-- One capture run over planned jobs: borrow the viewport once, keep going
	-- past individual failures. job: { source, label?, name, values, changes,
	-- changeSummary?, step?, prepare?, presetName, error? }
	local function runJobs(planned, ctx)
		local results, captured = {}, {}
		local total = #planned
		deps.beginCapture()
		local ok, err = pcall(function()
			for n, job in planned do
				if ctx.cancelled() then return end
				if job.error then
					table.insert(results, { target = pathFor(job.source), name = job.name, variant = job.label, ok = false, error = job.error })
					continue
				end
				local w, h = job.values.iconWidth, job.values.iconHeight
				if memoryFull(w, h) then
					table.insert(results, { target = pathFor(job.source), name = job.name, variant = job.label, ok = false, error = MEMORY_FULL })
					return
				end
				ctx.progress(string.format("Capturing %d/%d: %s", n, total, job.name))
				deps.setStatus(string.format("AI agent: capturing %d/%d · %s", n, total, job.name))
				local okJob, result = jobCapture.capture({
					source = job.source, presetValues = job.values, width = w, height = h,
					changes = job.changes or {}, presetName = job.presetName,
				}, { prepare = job.prepare, cleanup = poseCleanup })
				if okJob then
					local shot = storeShot(job.source, job.label, result, job.name)
					shot.changes = job.changeSummary
					shot.step = job.step
					local summary = shotSummary(shot)
					summary.ok = true
					table.insert(results, summary)
					table.insert(captured, shot)
				else
					table.insert(results, { target = pathFor(job.source), name = job.name, variant = job.label, ok = false, error = tostring(result) })
				end
			end
		end)
		deps.endCapture()
		if not ok then fail(tostring(err)) end
		deps.setStatus(string.format("AI agent: captured %d of %d.", #captured, total))
		return results, captured
	end

	-- Refuse a run whose every job failed planning (one clear error beats a
	-- list of identical ones) before the viewport is borrowed.
	local function checkPlanned(planned)
		for _, job in planned do
			if not job.error then return end
		end
		if planned[1] then fail(planned[1].error) end
	end

	local function findWorkflow(name: any)
		if not workflows then fail("This PixelForge build has no Capture Workflows: update the plugin.") end
		local wanted = string.lower(tostring(name or ""))
		local names = {}
		for _, wf in workflows.store.list() do
			if string.lower(wf.name) == wanted or wf.id == name then return wf end
			table.insert(names, wf.name)
		end
		fail("No workflow named \"" .. tostring(name) .. "\"." .. (if #names > 0
			then " Saved: " .. table.concat(names, ", ") .. "."
			else " None saved yet: workflows {action: \"save\"} creates one."))
		return nil
	end

	-- A saved workflow over the targets, exactly as Batch Export would run it
	-- (same names, steps, filters and changes), framed with Auto fit unless the
	-- agent's settings say otherwise.
	local function planWorkflow(args, sources)
		local wf = findWorkflow(args.workflow)
		local plan = workflows.compile(wf, sources)
		local errors, warnings = {}, {}
		for _, d in plan.diagnostics do
			table.insert(if d.severity == "error" then errors else warnings, d.message)
		end
		if plan.blocking or #errors > 0 then
			fail("The workflow can't run on these targets: " .. table.concat(errors, " · ", 1, math.min(#errors, 6)))
		end
		local skipped = {}
		for _, s in plan.skipped do
			table.insert(skipped, { target = if s.source then pathFor(s.source) else nil, name = s.name, reason = s.reason })
		end
		if #plan.jobs == 0 then
			fail("The workflow makes no icons for these targets." .. (if skipped[1] then " " .. skipped[1].reason else ""))
		end
		if #plan.jobs > MAX_JOBS then
			fail(string.format("The workflow makes %d icons here; one call takes at most %d: split the targets.", #plan.jobs, MAX_JOBS))
		end
		local overrides = { framingMode = "Auto" }
		if type(args.settings) == "table" then
			for k, v in args.settings do overrides[k] = v end
		end
		local planned = {}
		for _, job in plan.jobs do
			local entry = {
				source = job.source,
				label = if job.variantLabel ~= "" then job.variantLabel else nil,
				name = job.name,
				step = job.groupLabel,
				presetName = job.presetName,
				values = applySettings(job.presetValues, overrides),
				changes = job.changes,
			}
			if #job.changes > 0 then
				entry.changeSummary = {}
				for _, c in job.changes do
					local where = partOf(c.selector)
					table.insert(entry.changeSummary, string.format("%s.%s = %s", if where ~= "" then where else "(target)", c.property, tostring(c.displayValue)))
				end
			end
			local okPlan, planErr = pcall(function()
				entry.prepare = prepareFor(overrides.pose, relativePart(job.source, overrides.centerPart))
			end)
			if not okPlan then entry.error = tostring(planErr) end
			table.insert(planned, entry)
		end
		return planned, { workflow = wf.name, skipped = if #skipped > 0 then skipped else nil, warnings = if #warnings > 0 then warnings else nil }
	end

	local function resolveTargets(targets): { Instance }
		if type(targets) ~= "table" or #targets == 0 then fail("Give at least one target path (use find).") end
		local sources = {}
		for _, path in targets do
			local inst, err = resolve(path)
			if not inst then fail(err) end
			if not isTarget(inst) then fail(tostring(path) .. " is a " .. inst.ClassName .. ", not a Model or Part.") end
			table.insert(sources, inst)
		end
		return sources
	end

	function handlers.capture(args, ctx)
		local targets = if type(args.targets) == "table" then args.targets else {}
		if #targets == 0 then fail("Give at least one target path (use find).") end
		local hasWorkflow = type(args.workflow) == "string" and args.workflow ~= ""
		local variants = if type(args.variants) == "table" and #args.variants > 0 then args.variants else { {} }
		if hasWorkflow and #variants > 1 then fail("Use a workflow or variants, not both: the workflow's steps are its variants.") end
		if #variants > 16 then fail("At most 16 variants per call.") end
		if not hasWorkflow and #targets * #variants > MAX_JOBS then
			fail(string.format("%d targets x %d variants is more than %d shots per call: split it into several captures.", #targets, #variants, MAX_JOBS))
		end
		local sources = resolveTargets(targets)
		local planned, extra
		if hasWorkflow then
			planned, extra = planWorkflow(args, sources)
		else
			planned, extra = {}, {}
			local common = applySettings(baseValues(args.preset), args.settings)
			local settings = if type(args.settings) == "table" then args.settings else {}
			local commonChanges = if type(args.changes) == "table" then args.changes else {}
			for _, source in sources do
				for vi, variant in variants do
					local vSettings = if type(variant) == "table" and type(variant.settings) == "table" then variant.settings else nil
					local label = if type(variant) == "table" then cleanName(variant.label, 40) else ""
					if label == "" then label = if #variants > 1 then string.char(64 + vi) else nil end
					local job = {
						source = source,
						label = label,
						name = source.Name .. (if label then "_" .. label else ""),
						values = if vSettings then applySettings(common, vSettings) else common,
						presetName = if type(args.preset) == "string" then args.preset else "agent settings",
					}
					local okPlan, planErr = pcall(function()
						local list = table.clone(commonChanges)
						if type(variant) == "table" and type(variant.changes) == "table" then
							for _, c in variant.changes do table.insert(list, c) end
						end
						job.changes, job.changeSummary = compileChanges(source, list)
						job.prepare = prepareFor((vSettings and vSettings.pose) or settings.pose,
							relativePart(source, (vSettings and vSettings.centerPart) or settings.centerPart))
					end)
					if not okPlan then job.error = tostring(planErr) end
					table.insert(planned, job)
				end
			end
		end
		checkPlanned(planned)
		local checks = { { "settings", args.settings } }
		for i, variant in (if type(args.variants) == "table" then args.variants else {}) do
			table.insert(checks, { "variants[" .. i .. "]", variant, { label = true, settings = true, changes = true } })
			if type(variant) == "table" then table.insert(checks, { "variants[" .. i .. "].settings", variant.settings }) end
		end
		local ignored = ignoredKeys(checks)
		local results, captured = runJobs(planned, ctx)
		return {
			ignored = ignored,
			hint = if ignored then IGNORED_HINT else nil,
			workflow = extra.workflow,
			shots = results,
			skipped = extra.skipped,
			warnings = extra.warnings,
			stopped = if ctx.cancelled() then true else nil,
			next = "Compare the sheet. Refine with edit (effects, no recapture) or capture again with new settings; publish when every icon looks right.",
		}, thumbsOf(captured)
	end

	-- ---------------------------------------------------------------------
	-- Whole view: the live scene from a camera, opaque, exactly as Studio
	-- renders it (no isolation). The user's camera is restored afterwards.

	local function vec3(raw: any)
		if type(raw) ~= "table" then return nil end
		local x, y, z = raw[1], raw[2], raw[3]
		if type(x) ~= "number" or type(y) ~= "number" or type(z) ~= "number" then return nil end
		if x ~= x or y ~= y or z ~= z or math.abs(x) > 1e6 or math.abs(y) > 1e6 or math.abs(z) > 1e6 then return nil end
		return V3.new(x, y, z)
	end

	-- -> (CFrame, fov). explicitFov is set when the agent asked for a FOV.
	local function viewCamera(cameraSpec, values, explicitFov: number?, scene, around, cam)
		if type(cameraSpec) == "table" then
			local position, lookAt = vec3(cameraSpec.position), vec3(cameraSpec.lookAt)
			if not position or not lookAt then fail("camera needs position [x, y, z] and lookAt [x, y, z] in studs.") end
			if (position - lookAt).Magnitude < 1e-3 then fail("camera position and lookAt must differ.") end
			return CF.lookAt(position, lookAt), explicitFov or values.fov
		end
		if around then
			local v = Schema.deepCopy(values)
			if v.framingMode == "Auto" and rig.computeFitOrbit then
				local size = cam.ViewportSize
				v.orbitDistance, v.panX, v.panY = rig.computeFitOrbit(around, v, if size.Y > 0 then size.X / size.Y else nil)
			end
			return rig.orbitTargetCFrame(around, v), v.fov
		end
		if scene then
			return CF.new(table.unpack(scene.values.cam)), explicitFov or scene.values.fov
		end
		return cam.CFrame, explicitFov or cam.FieldOfView
	end

	handlers["capture_view"] = function(args, ctx)
		if not captureTarget then fail("This PixelForge build can't capture Whole view for agents: update the plugin.") end
		local variants = if type(args.variants) == "table" and #args.variants > 0 then args.variants else { {} }
		if #variants > 16 then fail("At most 16 variants per call.") end
		local scene = nil
		if type(args.view) == "string" and args.view ~= "" then
			scene = scenePresetStore and scenePresetStore.find(args.view)
			if not scene then fail("No saved view named \"" .. args.view .. "\" (presets {action: \"list\", kind: \"scene\"}).") end
		end
		local around = nil
		if args.around ~= nil then
			local inst, err = resolve(args.around)
			if not inst then fail(err) end
			if not isTarget(inst) then fail("around must be a Model or Part.") end
			if not inst:IsDescendantOf(Workspace) then
				fail("\"" .. inst.Name .. "\" isn't in Workspace, so it isn't in the scene. Use capture for an isolated icon.")
			end
			around = inst
		end
		local base = baseValues(nil)
		if scene then
			base.iconWidth, base.iconHeight, base.fov = scene.values.iconWidth, scene.values.iconHeight, scene.values.fov
			for _, f in Presets.EFFECT_FIELDS do base[f.key] = Schema.deepCopy(scene.values[f.key]) end
		end
		local settings = if type(args.settings) == "table" then args.settings else {}
		local common = applySettings(base, settings)
		local baseName = cleanName(args.name, 60)
		if baseName == "" then baseName = if scene then scene.name elseif around then around.Name .. "_Scene" else "View" end
		local crop = scene and scene.values.cropRect
		local cam = Workspace.CurrentCamera
		if not cam then fail("Studio has no camera right now.") end

		local results, captured = {}, {}
		deps.beginCapture()
		local saved = { cf = cam.CFrame, fov = cam.FieldOfView, kind = cam.CameraType, focus = cam.Focus }
		local ok, err = pcall(function()
			for vi, variant in variants do
				if ctx.cancelled() then return end
				local vSettings = if type(variant) == "table" and type(variant.settings) == "table" then variant.settings else nil
				local values = if vSettings then applySettings(common, vSettings) else common
				local label = if type(variant) == "table" then cleanName(variant.label, 40) else ""
				if label == "" then label = if #variants > 1 then string.char(64 + vi) else nil end
				local name = baseName .. (if label then "_" .. label else "")
				local asked = (vSettings and vSettings.fov ~= nil) or settings.fov ~= nil
				local cameraSpec = (type(variant) == "table" and variant.camera) or args.camera
				local cf, fov = viewCamera(cameraSpec, values, if asked then values.fov else nil, scene, around, cam)
				local w, h = values.iconWidth, values.iconHeight
				if memoryFull(w, h) then
					table.insert(results, { name = name, ok = false, error = MEMORY_FULL })
					return
				end
				ctx.progress(string.format("Capturing view %d/%d: %s", vi, #variants, name))
				deps.setStatus(string.format("AI agent: capturing view %d/%d · %s", vi, #variants, name))
				cam.CameraType = CameraTypes.Scriptable
				cam.CFrame = cf
				cam.FieldOfView = fov
				yield(0.2) -- let streaming and level of detail catch up with the move
				local buf, capErr = captureTarget(nil, {
					sceneMode = true, iconWidth = w, iconHeight = h,
					cropRect = if crop then { cx = crop[1], cy = crop[2], w = crop[3], h = crop[4] } else nil,
				})
				if buf then
					local v = Schema.deepCopy(values)
					v.fov = fov
					local shot = storeShot(nil, label, { values = v, raw = buffer.tostring(buf), hasTransparency = false }, name)
					shot.scene = { cam = { cf:GetComponents() }, fov = fov, crop = crop }
					shot.path = if around then pathFor(around) else nil
					local summary = shotSummary(shot)
					summary.ok = true
					table.insert(results, summary)
					table.insert(captured, shot)
				else
					table.insert(results, { name = name, ok = false, error = tostring(capErr) })
				end
			end
		end)
		pcall(function()
			cam.CameraType = saved.kind
			cam.CFrame = saved.cf
			cam.FieldOfView = saved.fov
			cam.Focus = saved.focus
		end)
		deps.endCapture()
		if not ok then fail(tostring(err)) end
		deps.setStatus(string.format("AI agent: captured %d view%s.", #captured, if #captured == 1 then "" else "s"))
		local checks = { { "settings", args.settings } }
		for i, variant in variants do
			if type(variant) == "table" then table.insert(checks, { "variants[" .. i .. "].settings", variant.settings }) end
		end
		local ignored = ignoredKeys(checks)
		return {
			ignored = ignored,
			hint = if ignored then IGNORED_HINT else nil,
			shots = results,
			stopped = if ctx.cancelled() then true else nil,
			next = "Whole view shots are opaque. Refine with edit (color, style), save the camera as a view with presets {action: \"save\", kind: \"scene\", fromShot}, or publish.",
		}, thumbsOf(captured)
	end

	function handlers.edit(args)
		local list = pickShots(args.shots)
		local fromPreset = presetValues(args.preset)
		for _, shot in list do
			local v = Schema.deepCopy(shot.values)
			for _, f in Presets.EFFECT_FIELDS do
				if fromPreset then
					v[f.key] = Schema.deepCopy(fromPreset[f.key])
				elseif args.reset == true then
					v[f.key] = Schema.deepCopy(f.default)
				end
			end
			v = applySettings(v, args.effects, true)
			shot.values = v
			shot.effects = v
		end
		local summaries = {}
		for _, shot in list do table.insert(summaries, shotSummary(shot)) end
		local effectKeys = {}
		for _, f in Presets.EFFECT_FIELDS do effectKeys[f.key] = true end
		local ignored = ignoredKeys({ { "effects", args.effects, effectKeys } })
		return {
			shots = summaries,
			ignored = ignored,
			hint = if ignored then "Ignored: edit only changes effects; camera, size and light need a new capture." else nil,
		}, thumbsOf(list)
	end

	function handlers.view(args)
		local list = pickShots(args.shots)
		local size = if type(args.size) == "number" then math.clamp(args.size, 64, 1024) else nil
		local summaries = {}
		for _, shot in list do table.insert(summaries, shotSummary(shot)) end
		return { shots = summaries }, thumbsOf(list, size)
	end

	function handlers.shots(args)
		local action = args.action
		if action == "rename" then
			local renamed = 0
			for id, name in (if type(args.names) == "table" then args.names else {}) do
				local shot = shots[string.lower(tostring(id))]
				local clean = cleanName(name, 100)
				if shot and clean ~= "" then
					shot.name = clean
					renamed += 1
				end
			end
			return { renamed = renamed }
		elseif action == "discard" then
			local list = pickShots(args.ids)
			for _, shot in list do discard(shot.id) end
			return { discarded = #list, remaining = #order }
		end
		local list = {}
		for _, id in order do table.insert(list, shotSummary(shots[id])) end
		return { shots = list, memoryMB = math.floor(shotBytes / 1048576 + 0.5) }
	end

	-- Saved Whole view cameras ("views"): their own list, like the HUD's.
	local function scenePresets(args)
		if not scenePresetStore then fail("This PixelForge build has no saved views for agents: update the plugin.") end
		local action = args.action
		local name = cleanName(args.name, 60)
		local function describe(p)
			local v = p.values
			return {
				name = p.name, kind = "scene", size = { v.iconWidth, v.iconHeight }, fov = round(v.fov, 0.1),
				position = { round(v.cam[1], 0.01), round(v.cam[2], 0.01), round(v.cam[3], 0.01) },
				effects = activeEffects(v),
			}
		end
		if action == "get" then
			local p = scenePresetStore.find(name)
			if not p then fail("No saved view named \"" .. name .. "\".") end
			return describe(p)
		elseif action == "save" then
			if name == "" then fail("Give the view a name.") end
			local shot = if type(args.fromShot) == "string" then shots[string.lower(args.fromShot)] else nil
			if not shot or not shot.scene then fail("Save a view from a capture_view shot: fromShot \"s3\".") end
			local v = if type(args.settings) == "table" then applySettings(shot.values, args.settings, true) else shot.values
			local raw = {
				name = name, scene = true,
				values = {
					iconWidth = shot.width, iconHeight = shot.height, aspectRatio = aspectText(shot.width, shot.height),
					fov = shot.scene.fov, cam = shot.scene.cam, cropRect = shot.scene.crop,
				},
			}
			for _, f in Presets.EFFECT_FIELDS do raw.values[f.key] = v[f.key] end
			local clean = Presets.sanitizeScene(raw)
			if not clean then fail("That shot doesn't make a valid view.") end
			local ok, err = scenePresetStore.put(name, clean, args.overwrite == true)
			if not ok then fail(err) end
			return { saved = name, kind = "scene", note = "The user finds it in the capture bar's presets menu in Whole view; capture_view {view: \"" .. name .. "\"} shoots it again." }
		elseif action == "delete" then
			local ok, err = scenePresetStore.remove(name)
			if not ok then fail(err) end
			return { deleted = name, kind = "scene" }
		end
		local list = {}
		for _, p in scenePresetStore.list() do table.insert(list, describe(p)) end
		return { views = list }
	end

	function handlers.presets(args)
		if args.kind == "scene" then return scenePresets(args) end
		local action = args.action
		local name = cleanName(args.name, 60)
		if action == "get" then
			local v = presetValues(name)
			if not v then fail("Give the preset's name.") end
			return { name = name, values = v }
		elseif action == "save" then
			if name == "" then fail("Give the new preset a name.") end
			local base
			if type(args.fromShot) == "string" then
				local shot = shots[string.lower(args.fromShot)]
				if not shot then fail("Unknown shot \"" .. args.fromShot .. "\".") end
				if shot.scene then fail("That's a Whole view shot: save it as a view with kind \"scene\".") end
				base = shot.values
			else
				base = baseValues(nil)
			end
			local ok, err = presetStore.put(name, applySettings(base, args.settings), args.overwrite == true)
			if not ok then fail(err) end
			return { saved = name, note = "The user can now pick \"" .. name .. "\" in the capture bar's presets menu and in Batch Export." }
		elseif action == "delete" then
			local ok, err = presetStore.remove(name)
			if not ok then fail(err) end
			return { deleted = name }
		end
		local list = {}
		for _, p in presetStore.list() do
			local v = p.values
			table.insert(list, {
				name = p.name,
				size = { v.iconWidth, v.iconHeight },
				framingMode = v.framingMode,
				orbitYaw = v.orbitYaw, orbitPitch = v.orbitPitch, fov = v.fov,
				effects = activeEffects(v),
			})
		end
		return { presets = list }
	end

	local function libraryFolderId(name: string): number?
		if name == "" then return nil end
		for _, f in library.getFolders() do
			if f.name == name then return f.id end
		end
		return library.addFolder(name).id
	end

	-- Send rendered entries to the Uploader: chunked /batch when available
	-- (one request per few icons), one call per icon otherwise (itch Direct).
	local function sendEntries(entries, mode: string, folder: string, status, ctx)
		local subdir = if folder ~= "" then folder else nil
		local useBatch = status.running and status.features and status.features["batch-v2"] and not uploader.direct
		if useBatch then
			local i = 1
			while i <= #entries do
				if ctx.cancelled() then return end
				local chunk, bytes = {}, 0
				local cap = if mode == "save" then CHUNK_ENTRIES else CHUNK_UPLOADS
				while i <= #entries and #chunk < cap and (#chunk == 0 or bytes + #entries[i].rgba <= CHUNK_BYTES) do
					table.insert(chunk, entries[i])
					bytes += #entries[i].rgba
					i += 1
				end
				ctx.progress(string.format("Publishing %d/%d", i - 1, #entries))
				local ok, results = uploader.batch(chunk, { mode = mode, subdir = subdir })
				for k, entry in chunk do
					if ok then
						entry.imageId = results[k].imageId
						entry.path = results[k].savedPath
						entry.error = results[k].error
					else
						entry.error = tostring(results)
					end
				end
			end
			return
		end
		for k, entry in entries do
			if ctx.cancelled() then return end
			ctx.progress(string.format("Publishing %d/%d", k, #entries))
			local opts = { width = entry.width, height = entry.height, name = entry.name, subdir = subdir }
			if mode ~= "upload" then
				local ok, pathOrErr = uploader.save(entry.rgba, opts)
				if ok then entry.path = pathOrErr else entry.error = pathOrErr end
			end
			if mode ~= "save" then
				local ok, idOrErr = uploader.upload(entry.rgba, opts)
				if ok then entry.imageId = idOrErr else entry.error = (if entry.error then entry.error .. " " else "") .. tostring(idOrErr) end
			end
		end
	end

	function handlers.publish(args, ctx)
		local list = pickShots(args.shots)
		local mode = args.mode
		if mode ~= "save" and mode ~= "upload" and mode ~= "both" then fail("mode must be \"save\", \"upload\" or \"both\".") end
		local folder = cleanName(args.folder, 60)
		local names = if type(args.names) == "table" then args.names else {}
		ctx.progress("Checking the Uploader")
		local status = uploader.getStatus()
		local direct = uploader.direct ~= nil
		if not status.running and not (direct and mode == "upload") then
			fail(status.error or "The PixelForge Uploader isn't running.")
		end
		if mode ~= "save" and not status.configured and not direct then
			fail("Uploading isn't set up: the Uploader runs in save-only mode. Ask the user to set it up (Uploader > Settings), or publish with mode \"save\".")
		end
		local entries = {}
		for i, shot in list do
			if ctx.cancelled() then fail("Stopped by the user.") end
			ctx.progress(string.format("Rendering %d/%d: %s", i, #list, shot.name))
			local name = cleanName(names[shot.id] or names[string.upper(shot.id)], 100)
			if name ~= "" then shot.name = name end
			local buf = jobCapture.renderItem(shot)
			table.insert(entries, { shot = shot, name = shot.name, rgba = buffer.tostring(buf), width = shot.width, height = shot.height, mode = mode })
			yield()
		end
		sendEntries(entries, mode, folder, status, ctx)
		local folderId = nil
		local results, ids, lines = {}, {}, { "return {" }
		local saved, uploaded, failed = 0, 0, 0
		for _, entry in entries do
			local shot = entry.shot
			if entry.imageId then
				uploaded += 1
				if folderId == nil and folder ~= "" then
					local okFolder, id = pcall(libraryFolderId, folder)
					folderId = if okFolder then id else false
				end
				pcall(function() library.addItem(entry.imageId, entry.name, folderId or nil, nil) end)
				local key = entry.name
				local suffix = 2
				while ids[key] do
					key = entry.name .. " (" .. suffix .. ")"
					suffix += 1
				end
				ids[key] = "rbxassetid://" .. entry.imageId
				table.insert(lines, string.format("\t[%q] = %q,", key, ids[key]))
			end
			if entry.path then saved += 1 end
			if entry.error then failed += 1 end
			shot.published = { imageId = entry.imageId, path = entry.path }
			table.insert(results, {
				shot = shot.id, name = entry.name,
				imageId = if entry.imageId then "rbxassetid://" .. entry.imageId else nil,
				path = entry.path, error = entry.error,
			})
		end
		table.insert(lines, "}")
		deps.setStatus(string.format("AI agent: published %d icon%s.", #entries - failed, if #entries - failed == 1 then "" else "s"))
		return {
			results = results,
			saved = saved,
			uploaded = uploaded,
			failed = failed,
			ids = if uploaded > 0 then ids else nil,
			luau = if uploaded > 0 then table.concat(lines, "\n") else nil,
			note = if uploaded > 0
				then "Roblox moderates new images; they can look blank for a few minutes. Put the ids where the game reads them (a ModuleScript in the user's project, or the pets' config)."
				else nil,
		}
	end

	-- Library folders by name (case-insensitive).
	local function libraryFolder(name: string)
		local wanted = string.lower(name)
		for _, f in library.getFolders() do
			if string.lower(f.name) == wanted then return f end
		end
		return nil
	end

	-- Entries by Library id (a number from search) or image id
	-- ("rbxassetid://123" or "123"); image ids win for long digit strings.
	local function libraryItems(refs: any)
		if type(refs) ~= "table" or #refs == 0 then fail("Pass items: Library ids or image ids from library search.") end
		local out, missing = {}, {}
		for _, ref in refs do
			local text = string.gsub(tostring(ref), "^rbxassetid://", "")
			local found = nil
			for _, item in library.getItems() do
				if tostring(item.assetId) == text then found = item break end
			end
			if not found and (type(ref) == "number" or #text < 10) then
				for _, item in library.getItems() do
					if tostring(item.id) == text then found = item break end
				end
			end
			if found then table.insert(out, found) else table.insert(missing, tostring(ref)) end
		end
		if #out == 0 then fail("None of those items are in the Library: " .. table.concat(missing, ", ") .. ".") end
		return out, if #missing > 0 then missing else nil
	end

	function handlers.library(args)
		local action = args.action or "search"
		if action == "create_folder" then
			local name = cleanName(args.name or args.folder, 60)
			if name == "" then fail("Give the folder a name.") end
			local existing = libraryFolder(name)
			if existing then return { folder = existing.name, existed = true } end
			return { folder = library.addFolder(name).name, created = true }
		elseif action == "rename" then
			local name = cleanName(args.name, 100)
			if name == "" then fail("Give the new name.") end
			if args.items == nil and type(args.folder) == "string" then
				local f = libraryFolder(args.folder)
				if not f then fail("No Library folder named \"" .. args.folder .. "\".") end
				if libraryFolder(name) and libraryFolder(name) ~= f then fail("A folder named \"" .. name .. "\" already exists.") end
				library.renameFolder(f.id, name)
				return { renamedFolder = name }
			end
			local items = libraryItems(args.items)
			if #items > 1 then fail("Rename one entry at a time.") end
			library.renameItem(items[1].id, name)
			return { renamed = name, imageId = "rbxassetid://" .. tostring(items[1].assetId) }
		elseif action == "move" then
			local items, missing = libraryItems(args.items)
			local folderId, folderName = nil, nil
			if type(args.folder) == "string" and args.folder ~= "" then
				local f = libraryFolder(args.folder) or library.addFolder(cleanName(args.folder, 60))
				folderId, folderName = f.id, f.name
			end
			for _, item in items do library.moveItem(item.id, folderId) end
			return { moved = #items, folder = folderName or "(top level)", missing = missing }
		elseif action == "remove" then
			local items, missing = libraryItems(args.items)
			for _, item in items do library.deleteItem(item.id) end
			return { removed = #items, missing = missing, note = "Only the Library entries are gone; the images stay on Roblox." }
		elseif action == "delete_folder" then
			local f = if type(args.folder) == "string" then libraryFolder(args.folder) else nil
			if not f then fail("No Library folder named \"" .. tostring(args.folder) .. "\".") end
			local count = 0
			for _, item in library.getItems() do
				if item.folderId == f.id then count += 1 end
			end
			library.deleteFolder(f.id)
			return { deletedFolder = f.name, removedEntries = count, note = "Only the Library entries are gone; the images stay on Roblox." }
		end
		local search = if type(args.search) == "string" then string.lower(args.search) else ""
		local folderName = if type(args.folder) == "string" and args.folder ~= "" then args.folder else nil
		local limit = math.clamp(tonumber(args.limit) or 100, 1, 500)
		local folderById, folderNames = {}, {}
		for _, f in library.getFolders() do
			folderById[f.id] = f.name
			table.insert(folderNames, f.name)
		end
		local items, total = {}, 0
		for _, item in library.getItems() do
			local inFolder = if item.folderId then folderById[item.folderId] else nil
			local matches = search == ""
				or string.find(string.lower(item.name), search, 1, true) ~= nil
				or string.find(tostring(item.assetId), search, 1, true) ~= nil
			if matches and (folderName == nil or (inFolder and string.lower(inFolder) == string.lower(folderName))) then
				total += 1
				if #items < limit then
					table.insert(items, { id = item.id, name = item.name, imageId = "rbxassetid://" .. tostring(item.assetId), folder = inFolder, created = item.createdAt })
				end
			end
		end
		return { items = items, total = total, folders = folderNames }
	end

	-- ---------------------------------------------------------------------
	-- The PixelForge Studio filmstrip (the user's own captures), both ways.

	local function filmstripShots(ids: any)
		local all = filmstrip.list()
		if type(ids) ~= "table" or #ids == 0 then fail("Pass filmstrip ids from filmstrip {action: \"list\"}, or [\"all\"].") end
		if ids[1] == "all" then
			if #all == 0 then fail("The PixelForge Studio filmstrip is empty.") end
			return all
		end
		local out = {}
		for _, raw in ids do
			local wanted = tonumber((string.gsub(tostring(raw), "^[fF]", "")))
			local found = nil
			for _, s in all do
				if s.id == wanted then found = s break end
			end
			if not found then fail("No filmstrip shot " .. tostring(raw) .. " (filmstrip {action: \"list\"}).") end
			table.insert(out, found)
		end
		return out
	end

	function handlers.filmstrip(args)
		if not filmstrip then fail("This PixelForge build can't share the filmstrip with agents: update the plugin.") end
		local action = args.action or "list"
		if action == "import" then
			local list, imported = filmstripShots(args.ids), {}
			for _, s in list do
				if not s.buffer then continue end
				if memoryFull(s.width, s.height) then fail(MEMORY_FULL) end
				-- Their effects (state-shaped) over the current setup -> preset values.
				local edits = setmetatable(table.clone(s.edits), { __index = state })
				local v = Presets.fromState("PixelForge Studio shot", edits).values
				v.iconWidth, v.iconHeight = s.width, s.height
				v = Presets.sanitizeValues(v) or v
				local shot = storeShot(nil, nil, { values = v, raw = buffer.tostring(s.buffer), hasTransparency = s.hasTransparency }, s.name)
				shot.keptGlow = s.keptGlow == true
				shot.imported = true
				shot.studioId = s.id
				if s.uploadedId or s.savedPath then
					shot.published = { imageId = s.uploadedId, path = s.savedPath }
				end
				table.insert(imported, shot)
			end
			local summaries = {}
			for _, shot in imported do table.insert(summaries, shotSummary(shot)) end
			return {
				shots = summaries,
				next = "These are copies: edit, view, preview_ui and publish work on them. filmstrip {action: \"send\"} hands your changes back to the user's shot.",
			}, thumbsOf(imported)
		elseif action == "send" then
			local list, sent = pickShots(args.shots), {}
			local lastId = nil
			for _, shot in list do
				-- Preset-shaped effects -> the dock's state shape (Color3 colors).
				local edits = {}
				for _, f in Presets.EFFECT_FIELDS do
					local x = shot.values[f.key]
					edits[f.key] = if f.kind == "rgb" and type(x) == "table" then Color.new(x[1], x[2], x[3]) else Schema.deepCopy(x)
				end
				local studioShot, err = filmstrip.push({
					replaceId = shot.studioId,
					name = shot.name,
					buffer = buffer.fromstring(shot.raw),
					width = shot.width, height = shot.height,
					hasTransparency = shot.hasTransparency, keptGlow = shot.keptGlow,
					edits = edits,
					uploadedId = shot.published and shot.published.imageId,
					savedPath = shot.published and shot.published.path,
				})
				if not studioShot then fail(err or "PixelForge Studio couldn't take the shot.") end
				shot.studioId = studioShot.id
				lastId = studioShot.id
				table.insert(sent, { shot = shot.id, filmstrip = studioShot.id, name = shot.name })
			end
			local shown, showErr = filmstrip.show(lastId)
			return {
				sent = sent,
				opened = if shown then true else nil,
				warning = if not shown then showErr else nil,
				note = "The shots are in the user's PixelForge Studio filmstrip to fine-tune by hand. filmstrip {action: \"import\"} picks their changes back up.",
			}
		end
		local list = {}
		for _, s in filmstrip.list() do
			table.insert(list, {
				id = s.id, name = s.name, size = { s.width, s.height },
				selected = if filmstrip.selectedId and filmstrip.selectedId() == s.id then true else nil,
				effects = activeEffects(s.edits),
				uploaded = if s.uploadedId then "rbxassetid://" .. tostring(s.uploadedId) else nil,
				saved = s.savedPath,
			})
		end
		return {
			shots = list,
			hint = if #list == 0 then "The user hasn't captured anything in PixelForge Studio this session." else nil,
		}
	end

	-- ---------------------------------------------------------------------
	-- Capture Workflows: read, preview, save, delete (run them with capture).

	local function selectorFor(sample: Instance?, part: any, given: any, className: any, name: any)
		if type(given) == "table" then
			local clean = Schema.sanitizeSelector(given)
			if clean then return clean end
		end
		if part == "*" or (part == nil and (className ~= nil or name ~= nil)) then
			local clean = Schema.sanitizeSelector({
				segments = {},
				match = {
					className = if type(className) == "string" then className else "",
					name = if type(name) == "string" then name else "",
				},
			})
			if not clean then fail("className must be a Roblox class name like \"SurfaceGui\", \"Decal\" or \"BasePart\".") end
			return clean
		end
		if part == nil or part == "" then
			return { segments = {}, displayPath = "(target)", expectedClass = if sample then sample.ClassName else "" }
		end
		if not sample then
			fail("Pass sample: a model path that has the part \"" .. tostring(part) .. "\", so PixelForge can record where it is.")
		end
		local leaf = partIn(sample :: Instance, part)
		local selector, err = Schema.selectorFromInstances(sample, leaf)
		if not selector then fail(err or "Could not address that part.") end
		return selector
	end

	local function rulesFromAgent(condition: any, sample: Instance?)
		if type(condition) ~= "table" then return nil end
		local rules = {}
		for _, r in (if type(condition.rules) == "table" then condition.rules else {}) do
			if type(r) ~= "table" or not RULE_KINDS[r.kind] then
				fail("Filter rules need kind: tag, name, class, attribute, descendant or property.")
			end
			local rule = {
				kind = r.kind, negate = r.negate == true, operator = r.operator,
				key = valueText(r.key) or "", value = valueText(r.value) or "",
				property = if type(r.property) == "string" then r.property else "",
			}
			if r.kind == "tag" and rule.key == "" then rule.key = rule.value end
			if r.kind == "descendant" or r.kind == "property" then
				if r.part == "*" then fail("Filter rules name one part; \"*\" works in changes.") end
				rule.selector = selectorFor(sample, r.part, r.selector)
			end
			table.insert(rules, rule)
		end
		return { mode = if condition.mode == "any" then "any" else "all", rules = rules }
	end

	local function checkWorkflowFields(input: any)
		local bad = {}
		unknownFields(input, "workflow", "workflow", bad)
		local function rulesOf(condition, where)
			if type(condition) ~= "table" then return end
			unknownFields(condition, "filter", where, bad)
			for i, r in (if type(condition.rules) == "table" then condition.rules else {}) do
				unknownFields(r, "rule", where .. ".rules[" .. i .. "]", bad)
			end
		end
		rulesOf(input.filter, "filter")
		for i, step in (if type(input.steps) == "table" then input.steps else {}) do
			local where = "steps[" .. i .. "]"
			unknownFields(step, "step", where, bad)
			if type(step) == "table" then
				rulesOf(step.when, where .. ".when")
				for j, c in (if type(step.changes) == "table" then step.changes else {}) do unknownFields(c, "change", where .. ".changes[" .. j .. "]", bad) end
				for j, r in (if type(step.rows) == "table" then step.rows else {}) do unknownFields(r, "row", where .. ".rows[" .. j .. "]", bad) end
				for j, c in (if type(step.columns) == "table" then step.columns else {}) do unknownFields(c, "column", where .. ".columns[" .. j .. "]", bad) end
			end
		end
		if #bad > 0 then
			fail("Workflows have no " .. table.concat(bad, ", ", 1, math.min(#bad, 8))
				.. ". A step takes name, kind, preset, nameTemplate, when, changes, rows and columns. To hide, recolor or swap anything inside each model, add changes:"
				.. " { part: \"*\", className: \"SurfaceGui\", property: \"Enabled\", value: false } hides every SurfaceGui (faces, labels);"
				.. " { part: \"Body\", property: \"Color\", value: \"{value}\" } recolors per variant row.")
		end
	end

	local function workflowFromAgent(input: any, sample: Instance?, existing: any)
		if type(input) ~= "table" then fail("Pass workflow: { name, steps: [...] }.") end
		checkWorkflowFields(input)
		local name = cleanName(input.name, 60)
		if name == "" then fail("The workflow needs a name.") end
		if type(input.steps) ~= "table" or #input.steps == 0 then fail("Add at least one step.") end
		local groups = {}
		for i, step in input.steps do
			if type(step) ~= "table" then fail("Step " .. i .. " must be an object.") end
			local kind = if step.kind == "variants" then "variants" else "capture"
			local presetName = if type(step.preset) == "string" and step.preset ~= "" then step.preset else "Current setup"
			local snapshot = nil
			if presetName ~= "Current setup" then
				local p = presetStore.find(presetName)
				if not p then fail("Step " .. i .. ": no preset named \"" .. presetName .. "\".") end
				snapshot = Schema.deepCopy(p.values)
			end
			local changes = {}
			for _, c in (if type(step.changes) == "table" then step.changes else {}) do
				local property = if type(c) == "table" and type(c.property) == "string" then c.property else ""
				local text = if type(c) == "table" then valueText(c.value) else nil
				if property == "" or text == nil then fail("Step " .. i .. ": each change needs part, property and value.") end
				local selector = selectorFor(sample, c.part, c.selector, c.className, c.name)
				if sample and not selector.match then
					local leaf = Schema.resolveSelector(sample, selector)
					if leaf and not Schema.isPropertyAllowed(leaf, property) then
						fail(string.format("Step %d: %s can't change on %s. Allowed: %s.", i, property, leaf.Name, table.concat(Schema.allowedProperties(leaf), ", ")))
					end
				end
				table.insert(changes, { selector = selector, property = property, valueTemplate = text })
			end
			local columns, rows = nil, nil
			if kind == "variants" then
				rows = {}
				local keys, seen = {}, {}
				for j, row in (if type(step.rows) == "table" then step.rows else {}) do
					if type(row) ~= "table" then fail("Step " .. i .. ": rows look like { label: \"Red\", value: \"#ff0000\" }.") end
					local values = {}
					if type(row.values) == "table" then
						for k, val in row.values do values[tostring(k)] = valueText(val) or "" end
					end
					if row.value ~= nil then values.value = valueText(row.value) or "" end
					for k in values do
						if not seen[k] then seen[k] = true table.insert(keys, k) end
					end
					table.insert(rows, { label = cleanName(row.label, 60) ~= "" and cleanName(row.label, 60) or ("Variant " .. j), values = values, value = values.value })
				end
				if #rows == 0 then fail("Step " .. i .. " is a variants step: give rows like [{ label: \"Red\", value: \"#ff0000\" }].") end
				if type(step.columns) == "table" and #step.columns > 0 then
					columns = step.columns
				else
					table.sort(keys, function(a, b)
						if a == "value" then return b ~= "value" end
						if b == "value" then return false end
						return a < b
					end)
					columns = {}
					for _, k in keys do table.insert(columns, { key = k, label = k }) end
				end
			end
			table.insert(groups, {
				kind = kind,
				name = if type(step.name) == "string" then step.name else nil,
				presetName = presetName,
				presetSnapshot = snapshot,
				nameTemplate = step.nameTemplate,
				changes = changes,
				condition = rulesFromAgent(step.when, sample),
				columns = columns,
				rows = rows,
			})
		end
		local clean = Schema.sanitize({
			id = if existing then existing.id else nil,
			name = name,
			targetCondition = rulesFromAgent(input.filter, sample),
			groups = groups,
		})
		if not clean then fail("Those steps don't make a valid workflow.") end
		return clean
	end

	-- Dry run: what the workflow would make for these targets, no capture.
	local function previewPlan(wf, sources)
		local plan = workflows.compile(wf, sources)
		local rows, problems = {}, {}
		for i, job in plan.jobs do
			if i > 60 then break end
			table.insert(rows, { name = job.name, target = pathFor(job.source), step = job.groupLabel, variant = if job.variantLabel ~= "" then job.variantLabel else nil })
		end
		for _, s in plan.skipped do
			table.insert(problems, { skipped = s.name, target = if s.source then pathFor(s.source) else nil, reason = s.reason })
		end
		for _, d in plan.diagnostics do
			table.insert(problems, { [d.severity] = d.message })
		end
		return { icons = #plan.jobs, names = rows, notes = if #problems > 0 then problems else nil, ready = not plan.blocking and #plan.jobs > 0 }
	end

	function handlers.workflows(args)
		if not workflows then fail("This PixelForge build has no Capture Workflows: update the plugin.") end
		local action = args.action or "list"
		if action == "get" then
			return { workflow = agentWorkflow(findWorkflow(args.name)) }
		elseif action == "preview" then
			return previewPlan(findWorkflow(args.name), resolveTargets(args.targets))
		elseif action == "save" then
			local sample = nil
			if args.sample ~= nil then
				local inst, err = resolve(args.sample)
				if not inst then fail(err) end
				if not isTarget(inst) then fail("sample must be a Model or Part.") end
				sample = inst
			end
			local wanted = if type(args.workflow) == "table" then string.lower(cleanName(args.workflow.name, 60)) else ""
			local existing = nil
			for _, wf in workflows.store.list() do
				if string.lower(wf.name) == wanted then existing = wf end
			end
			if existing and args.overwrite ~= true then
				fail("A workflow named \"" .. existing.name .. "\" exists: pass overwrite: true to replace it.")
			end
			local clean = workflowFromAgent(args.workflow, sample, existing)
			local ok, err = workflows.store.save(clean)
			if not ok then fail(err) end
			return {
				saved = clean.name,
				steps = #clean.groups,
				preview = if sample then previewPlan(clean, { sample }) else nil,
				note = "Saved for the user too: Batch Export > Use a workflow, or the Capture Workflows window. capture {targets, workflow: \"" .. clean.name .. "\"} runs it now.",
			}
		elseif action == "delete" then
			local wf = findWorkflow(args.name)
			local ok, err = workflows.store.remove(wf.id)
			if not ok then fail(err) end
			return { deleted = wf.name }
		end
		local list = {}
		for _, wf in workflows.store.list() do
			local steps = {}
			for _, g in wf.groups do
				table.insert(steps, {
					name = g.name, kind = g.kind, preset = g.presetName, nameTemplate = g.nameTemplate,
					variants = if g.kind == "variants" then #g.rows else nil,
					changes = if #g.changes > 0 then #g.changes else nil,
				})
			end
			table.insert(list, { name = wf.name, steps = steps, filtered = if #wf.targetCondition.rules > 0 then true else nil })
		end
		return {
			workflows = list,
			hint = if #list == 0 then "No workflows saved yet. workflows {action: \"save\"} creates one (variants steps make color or material versions)." else nil,
		}
	end

	handlers["preview_ui"] = function(args)
		if args.stop == true then
			uiPreview.stop()
			releasePreview()
			return { stopped = true }
		end
		local list = pickShots(args.shots)
		local guis, missing = {}, {}
		for _, path in (if type(args.gui) == "table" then args.gui else {}) do
			local inst = resolve(path)
			if inst then table.insert(guis, inst) else table.insert(missing, tostring(path)) end
		end
		if #guis == 0 then fail("Give gui paths (ImageLabels or the frame holding them), e.g. \"StarterGui/Shop/Grid\".") end
		-- Binding reads the selection; give the user's own selection back after.
		local before = Selection:Get()
		Selection:Set(guis)
		local okBind, bound, warning = pcall(uiPreview.bindSelection)
		pcall(function() Selection:Set(before) end)
		if not okBind then fail(tostring(bound)) end
		if bound == 0 then fail(warning or "No image elements found there.") end
		releasePreview()
		for _, shot in list do
			local thumb = thumbOf(shot, 256)
			local ok, image = pcall(function()
				local img = AssetService:CreateEditableImage({ Size = Vector2.new(thumb.w, thumb.h) })
				img:WritePixelsBuffer(Vector2.zero, Vector2.new(thumb.w, thumb.h), buffer.fromstring(thumb.rgba))
				return img
			end)
			if ok then table.insert(previewImages, image) end
		end
		uiPreview.show(previewImages)
		return {
			slots = bound,
			shown = math.min(bound, #previewImages),
			warning = warning,
			missing = if #missing > 0 then missing else nil,
			note = "The user sees the icons in their UI in Studio now. Call preview_ui {stop: true} to restore the original images.",
		}
	end

	-- Tools that borrow the viewport, Selection or shared shot data run one at
	-- a time; lookups answer immediately even during a long capture.
	local function concurrent(tool: string, args): boolean
		if tool == "status" or tool == "find" then return true end
		if tool == "library" then return (args.action or "search") == "search" end
		if tool == "workflows" then return args.action == nil or args.action == "list" or args.action == "get" end
		if tool == "filmstrip" then return (args.action or "list") == "list" end
		return false
	end
	local busy = false

	local api = {}

	function api.run(command, ctx)
		local handler = handlers[command.tool]
		if not handler then fail("PixelForge in Studio doesn't know \"" .. tostring(command.tool) .. "\": update the plugin.") end
		local args = if type(command.args) == "table" then command.args else {}
		if concurrent(command.tool, args) then return handler(args, ctx) end
		while busy do
			if ctx.cancelled() then fail("Stopped by the user.") end
			yield(0.05)
		end
		busy = true
		local ok, result, images = pcall(handler, args, ctx)
		busy = false
		if not ok then fail(tostring(result)) end
		return result, images
	end

	-- Agent access turned off / plugin unloading: give everything back.
	function api.cleanup()
		pcall(poseCleanup)
		if #previewImages > 0 then
			pcall(uiPreview.stop)
			releasePreview()
		end
	end

	return api
end


return AgentTools
