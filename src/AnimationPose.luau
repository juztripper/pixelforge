--!nocheck
-- Efficient animation posing on the REAL selected Studio model. Unlike a
-- ViewportFrame clone, this preserves the exact workspace surface PixelForge
-- captures: VFX, SurfaceGuis, lighting, materials, and external adornments.
-- The controller snapshots joint transforms before loading a track and always
-- restores them when the pose is cleared, the target changes, or the plugin
-- session closes.

local AnimationPose = {}

-- Length is 0 until the animation asset finishes loading. First-click pose
-- must wait; a single deferred setTime is what made reselect appear required.
function AnimationPose.lengthIsReady(length: any): boolean
	return type(length) == "number" and length > 0 and length == length
end

function AnimationPose.timePosition(normalizedTime: number, length: number): number?
	if not AnimationPose.lengthIsReady(length) then return nil end
	return math.clamp(normalizedTime, 0, 1) * length
end

function AnimationPose.create(deps)
	local RunService = game:GetService("RunService")
	local activeTarget = nil
	local activeTrack = nil
	local activeAnimation = nil
	local jointSnapshot = nil
	local normalizedTime = 0
	local poseGeneration = 0
	local lengthConn = nil
	local lengthPoll = nil

	local function disconnectLengthWait()
		if lengthConn then
			pcall(function() lengthConn:Disconnect() end)
			lengthConn = nil
		end
		if lengthPoll then
			pcall(function() lengthPoll:Disconnect() end)
			lengthPoll = nil
		end
	end

	local function snapshotJoints(target)
		local snap = {}
		for _, inst in target:GetDescendants() do
			if inst:IsA("Motor6D") or inst:IsA("Bone") then
				table.insert(snap, { instance = inst, transform = inst.Transform })
			end
		end
		return snap
	end

	local function restoreJoints()
		poseGeneration += 1
		disconnectLengthWait()
		local track = activeTrack
		local snap = jointSnapshot
		local restoreGen = poseGeneration
		if activeTrack then
			pcall(function() activeTrack:Stop(0) end)
		end
		if snap then
			for _, item in snap do
				if item.instance and item.instance.Parent then
					pcall(function() item.instance.Transform = item.transform end)
				end
			end
		end
		activeTarget = nil
		activeTrack = nil
		activeAnimation = nil
		jointSnapshot = nil
		normalizedTime = 0
		-- Animation evaluation can write once more after Stop. Reassert the saved
		-- edit-time pose on the next scheduler turn, then release the track.
		if snap then
			task.defer(function()
				if poseGeneration ~= restoreGen then return end
				for _, item in snap do
					if item.instance and item.instance.Parent then
						pcall(function() item.instance.Transform = item.transform end)
					end
				end
				if track then pcall(function() track:Destroy() end) end
			end)
		elseif track then
			pcall(function() track:Destroy() end)
		end
	end

	local function getTarget()
		return deps.getSelectedModel()
	end

	local function findAnimator(target)
		if not target then return nil end
		return target:FindFirstChildWhichIsA("Animator", true)
	end

	local function animationsFor(target)
		local list = {}
		if not target then return list end
		local seen = {}
		for _, inst in target:GetDescendants() do
			if inst:IsA("Animation") and inst.AnimationId ~= "" and not seen[inst.AnimationId] then
				seen[inst.AnimationId] = true
				table.insert(list, inst)
			end
		end
		table.sort(list, function(a, b) return a.Name:lower() < b.Name:lower() end)
		return list
	end

	local api = {}

	function api.options()
		local target = getTarget()
		local result = {}
		for _, anim in animationsFor(target) do
			table.insert(result, { label = anim.Name, animation = anim })
		end
		return result
	end

	function api.available(): boolean
		local target = getTarget()
		return target ~= nil and findAnimator(target) ~= nil and #animationsFor(target) > 0
	end

	function api.apply(animation): (boolean, string?)
		local target = getTarget()
		local animator = findAnimator(target)
		if not target then return false, "Select a Model or Part first." end
		if not animator then return false, "This model has no Animator to pose." end
		restoreJoints()
		jointSnapshot = snapshotJoints(target)
		activeTarget = target
		activeAnimation = animation
		local ok, track = pcall(function() return animator:LoadAnimation(animation) end)
		if not ok or not track then
			restoreJoints()
			return false, "PixelForge could not load that animation."
		end
		activeTrack = track
		local played = pcall(function()
			track:Play(0, 1, 0)
			track:AdjustSpeed(0)
		end)
		if not played then
			restoreJoints()
			return false, "PixelForge could not preview that animation."
		end
		api.setTime(normalizedTime)
		return true
	end

	local function applyTrackTime(track)
		if activeTrack ~= track then return end
		pcall(function()
			track:AdjustSpeed(0)
			local t = AnimationPose.timePosition(normalizedTime, track.Length)
			if t then track.TimePosition = t end
		end)
	end

	function api.setTime(value)
		normalizedTime = math.clamp(value, 0, 1)
		local track = activeTrack
		if not track then return end
		applyTrackTime(track)
		if AnimationPose.lengthIsReady(track.Length) then
			disconnectLengthWait()
			return
		end
		disconnectLengthWait()
		local gen = poseGeneration
		pcall(function()
			lengthConn = track:GetPropertyChangedSignal("Length"):Connect(function()
				if poseGeneration ~= gen then return end
				if AnimationPose.lengthIsReady(track.Length) then
					applyTrackTime(track)
					disconnectLengthWait()
				end
			end)
		end)
		local elapsed = 0
		lengthPoll = RunService.Heartbeat:Connect(function(dt)
			if poseGeneration ~= gen or activeTrack ~= track then
				disconnectLengthWait()
				return
			end
			elapsed += dt
			if AnimationPose.lengthIsReady(track.Length) then
				applyTrackTime(track)
				disconnectLengthWait()
			elseif elapsed > 2 then
				disconnectLengthWait()
			end
		end)
	end

	function api.time() return normalizedTime end
	function api.isActive() return activeTrack ~= nil end
	function api.activeName() return if activeAnimation then activeAnimation.Name else nil end
	function api.clear() restoreJoints() end
	function api.targetStillValid() return activeTarget == nil or activeTarget == getTarget() end

	return api
end

return AnimationPose
