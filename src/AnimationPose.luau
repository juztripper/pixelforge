--!nocheck
-- Efficient animation posing on the REAL selected Studio model. Unlike a
-- ViewportFrame clone, this preserves the exact workspace surface PixelForge
-- captures: VFX, SurfaceGuis, lighting, materials, and external adornments.
-- The controller snapshots joint transforms before loading a track and always
-- restores them when the pose is cleared, the target changes, or the plugin
-- session closes.

local AnimationPose = {}

function AnimationPose.create(deps)
	local activeTarget = nil
	local activeTrack = nil
	local activeAnimation = nil
	local jointSnapshot = nil
	local normalizedTime = 0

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
		local track = activeTrack
		local snap = jointSnapshot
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
		task.defer(function()
			if activeTrack == track then api.setTime(normalizedTime) end
		end)
		return true
	end

	function api.setTime(value)
		normalizedTime = math.clamp(value, 0, 1)
		if not activeTrack then return end
		pcall(function()
			activeTrack:AdjustSpeed(0)
			local length = activeTrack.Length
			if length > 0 then activeTrack.TimePosition = normalizedTime * length end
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
