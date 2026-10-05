-- SubjectSandbox: disposable per-job working copies for Batch workflows.
-- Source models are never reparented, pivoted, or visually edited. Each job
-- clones the source, applies its typed mutation recipe, stages the clone, and
-- destroys it through an idempotent cleanup handle.

local Workspace = game:GetService("Workspace")
local ContentProvider = game:GetService("ContentProvider")

local SubjectSandbox = {}

local STAGE_POSITION = Vector3.new(0, 2048, 0)
local TEMP_ATTRIBUTE = "PixelForgeWorkflowTemp"

function SubjectSandbox.recover()
	for _, child in Workspace:GetChildren() do
		if child:GetAttribute(TEMP_ATTRIBUTE) == true then pcall(function() child:Destroy() end) end
	end
end

local function cloneSource(source: Instance): (Instance?, string?)
	local wasArchivable = source.Archivable
	local clone = nil
	local ok, err = pcall(function()
		source.Archivable = true
		clone = source:Clone()
	end)
	source.Archivable = wasArchivable
	if not ok then return nil, "Could not clone target: " .. tostring(err) end
	if not clone then return nil, "The target could not be cloned safely." end
	return clone, nil
end

function SubjectSandbox.open(Schema: any, source: Instance, changes: { any }): (any?, string?)
	SubjectSandbox.recover()
	if not source or not source.Parent then return nil, "The source target no longer exists." end
	local clone, cloneError = cloneSource(source)
	if not clone then return nil, cloneError end
	local closed = false
	local handle = {
		target = clone,
		source = source,
		changedInstances = {},
	}
	function handle.close()
		if closed then return end
		closed = true
		pcall(function() clone:Destroy() end)
	end
	-- Preloads the whole clone, not only changed content: Studio streams a
	-- texture at low resolution until something close needs it, so a model
	-- never viewed up close was captured with a blurry texture. Only changed
	-- content is required to load; the rest is best effort.
	function handle.awaitReady(timeoutSeconds: number?): (boolean, string?)
		local finished = false
		local loadError = nil
		task.spawn(function()
			local loaded, err = pcall(function() ContentProvider:PreloadAsync({ clone }) end)
			if not loaded then loadError = tostring(err) end
			finished = true
		end)
		local deadline = os.clock() + (timeoutSeconds or 3)
		while not finished and os.clock() < deadline do task.wait(0.05) end
		if #handle.changedInstances == 0 then return true, nil end
		if not finished then return false, "Changed visual content did not finish loading within the timeout." end
		if loadError then return false, "Changed visual content failed to load: " .. loadError end
		return true, nil
	end

	local ok, err = xpcall(function()
		clone.Name = source.Name
		clone.Archivable = false
		clone:SetAttribute(TEMP_ATTRIBUTE, true)
		clone.Parent = Workspace
		local pivot = clone:GetPivot()
		local _, _, _, r00, r01, r02, r10, r11, r12, r20, r21, r22 = pivot:GetComponents()
		clone:PivotTo(CFrame.new(
			STAGE_POSITION.X, STAGE_POSITION.Y, STAGE_POSITION.Z,
			r00, r01, r02, r10, r11, r12, r20, r21, r22
		))
		for _, change in changes or {} do
			local target, pathError = Schema.resolveSelector(clone, change.selector)
			if not target then error(pathError) end
			if not Schema.isPropertyAllowed(target, change.property) then
				error(string.format("%s.%s is not an allowed workflow property.", target.ClassName, change.property))
			end
			target[change.property] = change.value
			if not table.find(handle.changedInstances, target) then table.insert(handle.changedInstances, target) end
		end
	end, debug.traceback)
	if not ok then
		handle.close()
		return nil, tostring(err)
	end
	return handle, nil
end

SubjectSandbox.recover()

return SubjectSandbox
