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
-- AgentTools.create(deps) -> { run(command, ctx) -> (result, images?), cleanup() }

local AgentTools = {}

local MAX_JOBS = 60
local MAX_SHOTS = 200
local MAX_SHOT_BYTES = 256 * 1024 * 1024
local MAX_SCAN = 60000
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
	-- Test seams (tests/AgentTools.spec.luau): the data model and services.
	local root = deps.root or game
	local services = deps.services or {}
	local Selection = services.Selection or game:GetService("Selection")
	local CollectionService = services.CollectionService or game:GetService("CollectionService")
	local AssetService = services.AssetService or game:GetService("AssetService")
	local RunService = services.RunService or game:GetService("RunService")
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
		orbitYaw = { kind = "num", min = R.yawMin, max = R.yawMax },
		orbitPitch = { kind = "num", min = R.pitchMin, max = R.pitchMax },
		orbitRoll = { kind = "num", min = R.rollMin, max = R.rollMax },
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

	local function storeShot(source: Instance, variant: string?, captured)
		nextShot += 1
		local v = captured.values
		local shot = {
			id = "s" .. nextShot,
			name = source.Name .. (if variant then "_" .. variant else ""),
			path = pathFor(source),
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
		return {
			id = shot.id,
			name = shot.name,
			target = shot.path,
			variant = shot.variant,
			size = { shot.width, shot.height },
			camera = {
				orbitYaw = round(v.orbitYaw, 0.1), orbitPitch = round(v.orbitPitch, 0.1), orbitRoll = round(v.orbitRoll, 0.1),
				fov = round(v.fov, 0.1), framingMode = v.framingMode, fitPadding = v.fitPadding,
			},
			effects = activeEffects(v),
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
		local presetNames = {}
		for _, p in presetStore.list() do table.insert(presetNames, p.name) end
		local v = Presets.fromState("Current setup", state).values
		return {
			place = root.Name,
			playtest = RunService:IsRunning(),
			selection = selection,
			presets = presetNames,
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
			hint = if total == 0 then "Nothing matched. Try another query, `under`, or ask the user where the models are." else nil,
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

	function handlers.capture(args, ctx)
		local targets = if type(args.targets) == "table" then args.targets else {}
		if #targets == 0 then fail("Give at least one target path (use find).") end
		local variants = if type(args.variants) == "table" and #args.variants > 0 then args.variants else { {} }
		if #variants > 16 then fail("At most 16 variants per call.") end
		if #targets * #variants > MAX_JOBS then
			fail(string.format("%d targets x %d variants is more than %d shots per call: split it into several captures.", #targets, #variants, MAX_JOBS))
		end
		local common = applySettings(baseValues(args.preset), args.settings)
		local sources = {}
		for _, path in targets do
			local inst, err = resolve(path)
			if not inst then fail(err) end
			if not isTarget(inst) then fail(tostring(path) .. " is a " .. inst.ClassName .. ", not a Model or Part.") end
			table.insert(sources, inst)
		end
		local commonPose = if type(args.settings) == "table" then args.settings.pose else nil
		local results, captured = {}, {}
		local total = #sources * #variants
		local n = 0
		deps.beginCapture()
		local ok, err = pcall(function()
			for _, source in sources do
				for vi, variant in variants do
					if ctx.cancelled() then return end
					n += 1
					local vSettings = if type(variant) == "table" and type(variant.settings) == "table" then variant.settings else nil
					local label = if type(variant) == "table" then cleanName(variant.label, 40) else ""
					if label == "" then label = if #variants > 1 then string.char(64 + vi) else nil end
					local values = if vSettings then applySettings(common, vSettings) else common
					local w, h = values.iconWidth, values.iconHeight
					if #order >= MAX_SHOTS or shotBytes + w * h * 4 > MAX_SHOT_BYTES then
						table.insert(results, { target = pathFor(source), variant = label, ok = false,
							error = "Shot memory is full: discard shots you no longer need (shots {action: \"discard\"})." })
						return
					end
					local name = source.Name .. (if label then "_" .. label else "")
					ctx.progress(string.format("Capturing %d/%d: %s", n, total, name))
					deps.setStatus(string.format("AI agent: capturing %d/%d · %s", n, total, name))
					local job = {
						source = source, presetValues = values, width = w, height = h, changes = {},
						presetName = if type(args.preset) == "string" then args.preset else "agent settings",
					}
					local okJob, result = jobCapture.capture(job, {
						prepare = posePrepare((vSettings and vSettings.pose) or commonPose),
						cleanup = poseCleanup,
					})
					if okJob then
						local shot = storeShot(source, label, result)
						local summary = shotSummary(shot)
						summary.ok = true
						table.insert(results, summary)
						table.insert(captured, shot)
					else
						table.insert(results, { target = pathFor(source), variant = label, ok = false, error = tostring(result) })
					end
				end
			end
		end)
		deps.endCapture()
		if not ok then fail(tostring(err)) end
		deps.setStatus(string.format("AI agent: captured %d of %d.", #captured, total))
		return {
			shots = results,
			stopped = if ctx.cancelled() then true else nil,
			next = "Compare the sheet. Refine with edit (effects, no recapture) or capture again with new settings; publish when every icon looks right.",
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
		return { shots = summaries }, thumbsOf(list)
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

	function handlers.presets(args)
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

	function handlers.library(args)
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
			if matches and (folderName == nil or inFolder == folderName) then
				total += 1
				if #items < limit then
					table.insert(items, { name = item.name, imageId = "rbxassetid://" .. tostring(item.assetId), folder = inFolder, created = item.createdAt })
				end
			end
		end
		return { items = items, total = total, folders = folderNames }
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
		Selection:Set(guis)
		local bound, warning = uiPreview.bindSelection()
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
	local CONCURRENT = { status = true, find = true, library = true }
	local busy = false

	local api = {}

	function api.run(command, ctx)
		local handler = handlers[command.tool]
		if not handler then fail("PixelForge in Studio doesn't know \"" .. tostring(command.tool) .. "\": update the plugin.") end
		local args = if type(command.args) == "table" then command.args else {}
		if CONCURRENT[command.tool] then return handler(args, ctx) end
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
