--!nocheck
-- CaptureAppearance: short-lived, fully reversible renderer policy for a
-- selected-model capture. Whole-view capture deliberately never calls this.
--
-- Roblox Humanoid name/health displays are engine renderers, not BillboardGui
-- instances, so ordinary GUI isolation cannot hide them. VFX renderers can
-- likewise live below Attachments and escape a direct-part-child walk.

local Workspace = game:GetService("Workspace")

local CaptureAppearance = {}

local VFX_CLASSES = {
	ParticleEmitter = true,
	Beam = true,
	Trail = true,
	Fire = true,
	Smoke = true,
	Sparkles = true,
}
local PARTICLE_CLASSES = {
	ParticleEmitter = true,
	Fire = true,
	Smoke = true,
	Sparkles = true,
}

local function normalizeParticleMode(raw: any): string
	if raw == "Hidden" then return "Hidden" end
	if raw == "Upright sprites" or raw == "Upright" then return "Upright sprites" end
	return "As authored"
end

-- Returns one idempotent restore closure. Every write is independently guarded:
-- a removed renderer must not prevent the rest of the user's scene restoring.
function CaptureAppearance.apply(target: Instance, opts: any?): () -> ()
	opts = opts or {}
	local particleMode = normalizeParticleMode(opts.particleMode)
	local restorations = {}
	local restored = false

	local function set(obj: Instance, prop: string, value: any): boolean
		local okRead, current = pcall(function() return (obj :: any)[prop] end)
		if not okRead then return false end
		if current == value then return true end
		local okSet = pcall(function() (obj :: any)[prop] = value end)
		if not okSet then return false end
		table.insert(restorations, { obj = obj, prop = prop, value = current })
		return true
	end

	-- Non-target emitters only: also stop emission and drop the particles that
	-- already exist. A user on 2.7.2 still got a neighbour's particles in the
	-- icon with the transparency modifier alone. Edit-mode particles simply
	-- re-emit once Enabled is restored.
	local function silenceEmitter(obj: Instance)
		if not obj:IsA("ParticleEmitter") then return end
		set(obj, "Enabled", false)
		pcall(function() (obj :: any):Clear() end)
	end

	local function hideRenderer(obj: Instance)
		-- LocalTransparencyModifier hides particles that already exist as well as
		-- future emission, without clearing or rewriting the authored curve.
		if set(obj, "LocalTransparencyModifier", 1) then return end

		if obj:IsA("ParticleEmitter") or obj:IsA("Beam") or obj:IsA("Trail") then
			-- Compatibility fallback for a Studio build/class without the local
			-- modifier. Transparency updates existing renderer pixels immediately.
			set(obj, "Transparency", NumberSequence.new(1))
		else
			-- Legacy Fire/Smoke/Sparkles do not expose a transparency sequence.
			set(obj, "Enabled", false)
		end
	end

	-- One global pass covers engine Humanoid labels and VFX parented through
	-- Attachments. The target's VFX follow the explicit capture policy; every
	-- non-target renderer is always isolated out of a selected-model icon.
	for _, descendant in Workspace:GetDescendants() do
		if descendant:IsA("Humanoid") then
			set(descendant, "DisplayDistanceType", Enum.HumanoidDisplayDistanceType.None)
		elseif VFX_CLASSES[descendant.ClassName] then
			local belongsToTarget = descendant:IsDescendantOf(target)
			if not belongsToTarget
				or (particleMode == "Hidden" and PARTICLE_CLASSES[descendant.ClassName])
			then
				hideRenderer(descendant)
				if not belongsToTarget then silenceEmitter(descendant) end
			elseif particleMode == "Upright sprites" and descendant:IsA("ParticleEmitter") then
				-- This changes only billboard orientation. It deliberately does
				-- not claim to redirect particle travel, which remains authored.
				set(descendant, "Orientation", Enum.ParticleOrientation.FacingCameraWorldUp)
			end
		end
	end

	return function()
		if restored then return end
		restored = true
		for i = #restorations, 1, -1 do
			local r = restorations[i]
			pcall(function() (r.obj :: any)[r.prop] = r.value end)
		end
		table.clear(restorations)
	end
end

return CaptureAppearance
