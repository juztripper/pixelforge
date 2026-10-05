--!nocheck
-- Efficient animation posing on the REAL selected Studio model. Unlike a
-- ViewportFrame clone, this preserves the exact workspace surface PixelForge
-- captures: VFX, SurfaceGuis, lighting, materials, and external adornments.
--
-- Edit mode never steps Animators on its own: a playing AnimationTrack only
-- writes Motor6D/Bone.Transform when a plugin calls Animator:StepAnimations
-- (the same call Roblox's Animation Editor uses). Every time change here sets
-- TimePosition and then steps by 0, so the viewport and every capture pass see
-- exactly the chosen frame and nothing moves between screenshots.
--
-- Everything borrowed is reversible:
--   * joint transforms are snapshotted before the first frame and written back
--     on clear (deselect, Start over, session end, Unloading);
--   * an Animator we had to add is non-archivable and destroyed on clear;
--   * anchored joint parts (which cannot follow a joint) are unanchored only
--     while posing, with the attribute below written FIRST so recover() at
--     plugin load re-anchors them even after a crash.

local AnimationPose = {}

local ANCHOR_ATTRIBUTE = "PixelForgePoseAnchored"
local TEMP_ANIMATOR_NAME = "PixelForgePoseAnimator"
local LOAD_TIMEOUT = 10
local FRAME_STEP = 1 / 30
local DEFAULT_TIME = 0.5
-- Looped tracks wrap TimePosition == Length back to 0; stay just inside it.
local END_EPSILON = 1e-3

-- Re-anchor parts and drop temporary Animators left by an interrupted session.
function AnimationPose.recover(root: Instance?)
	root = root or game:GetService("Workspace")
	for _, d in (root :: Instance):GetDescendants() do
		if d:IsA("BasePart") and d:GetAttribute(ANCHOR_ATTRIBUTE) ~= nil then
			pcall(function()
				d.Anchored = true
				d:SetAttribute(ANCHOR_ATTRIBUTE, nil)
			end)
		elseif d:IsA("Animator") and d.Name == TEMP_ANIMATOR_NAME and not d.Archivable then
			pcall(function() d:Destroy() end)
		end
	end
end

-- The Humanoid/AnimationController that drives this rig, and its Animator.
local function findRig(target)
	if not target then return nil, nil end
	local host = target:FindFirstChildOfClass("Humanoid")
		or target:FindFirstChildOfClass("AnimationController")
		or target:FindFirstChildWhichIsA("Humanoid", true)
		or target:FindFirstChildWhichIsA("AnimationController", true)
	if host then
		return host, host:FindFirstChildOfClass("Animator")
	end
	local animator = target:FindFirstChildWhichIsA("Animator", true)
	return if animator then animator.Parent else nil, animator
end

local function insideScript(inst: Instance): boolean
	return inst:FindFirstAncestorWhichIsA("LuaSourceContainer") ~= nil
end

-- Animation objects stored in the rig, one entry per AnimationId. Authored
-- folders (an "Emotes" folder) win over copies inside the Animate script, and
-- the Animate script's generic children read as "dance 2" instead of
-- "Animation2".
local function animationsFor(target)
	local list = {}
	if not target then return list end
	local candidates = {}
	for _, inst in target:GetDescendants() do
		if inst:IsA("Animation") and inst.AnimationId ~= "" then
			table.insert(candidates, inst)
		end
	end
	table.sort(candidates, function(a, b)
		local sa, sb = insideScript(a), insideScript(b)
		if sa ~= sb then return not sa end
		return a:GetFullName() < b:GetFullName()
	end)
	local seen = {}
	for _, anim in candidates do
		if not seen[anim.AnimationId] then
			seen[anim.AnimationId] = true
			local label = anim.Name
			local parent = anim.Parent
			if parent and parent:IsA("StringValue") then
				local n = string.match(anim.Name, "^Animation(%d+)$")
				label = if n then parent.Name .. " " .. n else parent.Name
			end
			table.insert(list, { label = label, animation = anim })
		end
	end
	table.sort(list, function(a, b) return a.label:lower() < b.label:lower() end)
	return list
end

-- Poseable without a session: the AI agent's `find` lists these per rig.
function AnimationPose.optionsFor(target)
	return animationsFor(target)
end

function AnimationPose.isRig(target): boolean
	return findRig(target) ~= nil
end

-- deps: { getSelectedModel }. RunService/newInstance/spawn/clock are optional
-- injections for tests/AnimationPose.spec.luau; Studio uses the engine's.
function AnimationPose.create(deps)
	local RunService = deps.RunService or game:GetService("RunService")
	local newInstance = deps.newInstance or Instance.new
	local spawn = deps.spawn or task.spawn
	local clock = deps.clock or os.clock
	local listeners = {}
	local generation = 0

	-- Active pose (all nil when the rig is at rest).
	local activeTarget = nil
	local activeAnimation = nil
	local activeLabel = nil
	local activeAnimator = nil
	local activeTrack = nil
	local createdAnimator = nil
	local jointSnapshot = nil
	local anchorSnapshot = nil
	local loading = false
	local playing = false
	local playConn = nil
	local normalizedTime = 0

	local function notify()
		for _, cb in listeners do
			spawn(cb)
		end
	end

	local function getTarget()
		return deps.getSelectedModel()
	end

	local function snapshotJoints(target)
		local joints, anchored = {}, {}
		for _, inst in target:GetDescendants() do
			if inst:IsA("Motor6D") or inst:IsA("Bone") then
				table.insert(joints, { instance = inst, transform = inst.Transform })
			end
			if inst:IsA("Motor6D") then
				local part1 = inst.Part1
				if part1 and part1.Anchored and not anchored[part1] then
					anchored[part1] = true
				end
			end
		end
		local parts = {}
		for part in anchored do table.insert(parts, part) end
		return joints, parts
	end

	-- Anchored Part1s are their own assembly roots, so Transform would never
	-- move them. Edit mode runs no physics, so unanchoring them for the preview
	-- cannot drop anything; the marker makes it crash-safe.
	local function releaseAnchors(parts)
		local released = {}
		for _, part in parts do
			local cframe = part.CFrame
			local ok = pcall(function()
				part:SetAttribute(ANCHOR_ATTRIBUTE, true)
				part.Anchored = false
			end)
			if ok then table.insert(released, { part = part, cframe = cframe }) end
		end
		return released
	end

	local function stopPlayback()
		playing = false
		if playConn then
			playConn:Disconnect()
			playConn = nil
		end
	end

	-- Synchronous, so a new pose applied right after can never be overwritten
	-- by a late restore of the previous one.
	local function restoreRest()
		generation += 1
		stopPlayback()
		local hadPose = activeTarget ~= nil
		local track, animator = activeTrack, activeAnimator
		if track then
			pcall(function() track:Stop(0) end)
			if animator then pcall(function() animator:StepAnimations(0) end) end
		end
		if jointSnapshot then
			for _, item in jointSnapshot do
				if item.instance.Parent then
					pcall(function() item.instance.Transform = item.transform end)
				end
			end
		end
		if anchorSnapshot then
			-- Re-anchor everything first, then put each part back exactly where
			-- it was authored (an anchored rig need not sit on its joint offsets).
			for _, item in anchorSnapshot do
				pcall(function()
					item.part.Anchored = true
					item.part:SetAttribute(ANCHOR_ATTRIBUTE, nil)
				end)
			end
			for _, item in anchorSnapshot do
				pcall(function() item.part.CFrame = item.cframe end)
			end
		end
		if track then pcall(function() track:Destroy() end) end
		if createdAnimator then pcall(function() createdAnimator:Destroy() end) end
		activeTarget = nil
		activeAnimation = nil
		activeLabel = nil
		activeAnimator = nil
		activeTrack = nil
		createdAnimator = nil
		jointSnapshot = nil
		anchorSnapshot = nil
		loading = false
		normalizedTime = 0
		if hadPose then notify() end
	end

	-- Write the current frame into the joints.
	local function evaluate(): boolean
		local track, animator = activeTrack, activeAnimator
		if not track or not animator then return false end
		local ok = pcall(function()
			local length = track.Length
			if length <= 0 then error("not loaded") end
			track:AdjustSpeed(0)
			track.TimePosition = math.clamp(normalizedTime * length, 0, math.max(0, length - END_EPSILON))
			animator:StepAnimations(0)
		end)
		return ok
	end

	local api = {}

	function api.onChanged(callback)
		table.insert(listeners, callback)
	end

	function api.options()
		return animationsFor(getTarget())
	end

	function api.available(): boolean
		local target = getTarget()
		if not target then return false end
		local host = findRig(target)
		return host ~= nil and #animationsFor(target) > 0
	end

	-- Loads `animation` and holds it mid-way (DEFAULT_TIME). Yields while Studio
	-- fetches the asset (track.Length stays 0 until then).
	function api.apply(animation): (boolean, string?)
		local target = getTarget()
		if not target then return false, "Select a Model or Part first." end
		local host, animator = findRig(target)
		if not host then return false, "This model has no Humanoid or AnimationController to pose." end
		if RunService:IsRunning() then return false, "Posing works in the editor, not during a playtest." end
		restoreRest()
		generation += 1
		local myGeneration = generation

		if not animator then
			local ok, created = pcall(function()
				local a = newInstance("Animator")
				a.Name = TEMP_ANIMATOR_NAME
				a.Archivable = false
				a.Parent = host
				return a
			end)
			if not ok then return false, "PixelForge could not prepare this rig for posing." end
			animator = created
			createdAnimator = created
		end

		local joints, anchoredParts = snapshotJoints(target)
		jointSnapshot = joints
		-- Frame 0 of most emotes is close to the rest pose and reads as "nothing
		-- happened"; open mid-animation, where the pose is most expressive.
		normalizedTime = DEFAULT_TIME
		activeTarget = target
		activeAnimation = animation
		activeLabel = animation.Name
		for _, option in animationsFor(target) do
			if option.animation == animation then activeLabel = option.label break end
		end
		activeAnimator = animator
		loading = true
		notify()

		local okLoad, track = pcall(function() return animator:LoadAnimation(animation) end)
		if not okLoad or not track then
			restoreRest()
			return false, "PixelForge could not load that animation."
		end
		activeTrack = track
		local played = pcall(function() track:Play(0, 1, 0) end)
		if not played then
			restoreRest()
			return false, "PixelForge could not preview that animation."
		end

		local deadline = clock() + LOAD_TIMEOUT
		while true do
			if generation ~= myGeneration then return false, nil end
			local okLen, length = pcall(function() return track.Length end)
			if okLen and length > 0 then break end
			if clock() > deadline then
				restoreRest()
				return false, "That animation did not load. Studio can only preview animations owned by you, your group, or Roblox."
			end
			RunService.Heartbeat:Wait()
		end

		anchorSnapshot = releaseAnchors(anchoredParts)
		loading = false
		if not evaluate() then
			restoreRest()
			return false, "Studio could not evaluate that animation in edit mode."
		end
		notify()
		return true
	end

	function api.setTime(value: number)
		normalizedTime = math.clamp(value, 0, 1)
		if not loading then evaluate() end
		notify()
	end

	-- Move by whole 1/30 s frames, wrapping at the ends like the playback.
	function api.step(frames: number)
		local length = api.length()
		if length <= 0 then return end
		stopPlayback()
		local seconds = normalizedTime * length + frames * FRAME_STEP
		if seconds > length then
			seconds = 0
		elseif seconds < 0 then
			seconds = length
		end
		api.setTime(seconds / length)
	end

	-- Live preview loop. We advance the frame ourselves and keep the single
	-- TimePosition + StepAnimations(0) path, so pausing always holds exactly
	-- the frame shown.
	function api.setPlaying(on: boolean)
		if not on then
			if playing then
				stopPlayback()
				notify()
			end
			return
		end
		if playing or loading or not activeTrack then return end
		playing = true
		playConn = RunService.Heartbeat:Connect(function(dt)
			local length = api.length()
			if length <= 0 or not activeTrack then
				stopPlayback()
				return
			end
			normalizedTime = (normalizedTime + dt / length) % 1
			evaluate()
			notify()
		end)
		notify()
	end

	function api.length(): number
		if not activeTrack or loading then return 0 end
		local ok, length = pcall(function() return activeTrack.Length end)
		return if ok then length else 0
	end

	function api.time() return normalizedTime end
	function api.isActive() return activeTarget ~= nil end
	function api.isLoading() return loading end
	function api.isPlaying() return playing end
	function api.activeAnimation() return activeAnimation end
	function api.activeName() return activeLabel end
	function api.clear() restoreRest() end
	function api.targetStillValid()
		if activeTarget == nil then return true end
		return activeTarget.Parent ~= nil and activeTarget == getTarget()
	end

	return api
end

return AnimationPose
