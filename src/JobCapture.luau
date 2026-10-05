--!nocheck
-- JobCapture: the one "capture this model with these preset values" core,
-- shared by Batch Export and the AI agent bridge so an agent's icon is
-- byte-for-byte what Batch would produce.
--
-- A job never touches the user's model: SubjectSandbox clones it, applies the
-- job's typed changes, stages the clone at (0, 2048, 0) and destroys it after
-- the shot. The capture viewport (HUD batch mode) is borrowed only between
-- viewport.begin and viewport.finish.
--
-- JobCapture.create(deps) -> {
--   frameTarget(model, v),                 -- snap the camera to v's orbit (Auto refits)
--   captureOptsFor(v, w, h, frameValues),  -- captureTarget options for one icon
--   effectsFromPreset(v),                  -- state-shaped effect values from preset values
--   renderItem(item, w?, h?),              -- item.raw through EffectsPipeline
--   capture(job, hooks) -> (true, captured) | (false, message)
-- }
-- deps: { rig = { orbitTargetCFrame, computeFitOrbit }, viewport, captureTarget,
--         CaptureMath, Presets, Schema (WorkflowSchema), SubjectSandbox }

local Workspace = game:GetService("Workspace")

local EffectsPipeline = require(script.Parent.EffectsPipeline)

local JobCapture = {}

function JobCapture.create(deps)
	local rig = deps.rig
	local viewport = deps.viewport
	local captureTarget = deps.captureTarget
	local CaptureMath = deps.CaptureMath
	local Presets = deps.Presets
	local Schema = deps.Schema
	local SubjectSandbox = deps.SubjectSandbox

	local api = {}

	-- Snap the camera to the preset's orbit around a model (no tween: nothing
	-- watches this camera mid-job).
	function api.frameTarget(model, v)
		local cam = Workspace.CurrentCamera
		if not cam then return end
		if v.framingMode == "Auto" and rig.computeFitOrbit then
			local viewportSize = cam.ViewportSize
			local viewportAspect = if viewportSize.Y > 0 then viewportSize.X / viewportSize.Y else nil
			v.orbitDistance, v.panX, v.panY = rig.computeFitOrbit(model, v, viewportAspect)
		end
		local cf = rig.orbitTargetCFrame(model, v)
		cam.CameraType = Enum.CameraType.Scriptable
		cam.CFrame = cf
		cam.FieldOfView = v.fov
	end

	-- captureTarget options for one icon from its sanitized preset values and
	-- the live framing snapshot (shared by the capture loop and Recapture).
	function api.captureOptsFor(v, width, height, frameValues)
		local c3f = Presets.color3FromRGB
		local crop = frameValues and frameValues.cropRect
		return {
			iconWidth = width, iconHeight = height,
			backgroundMode = v.backgroundMode,
			keyA = c3f(v.keyA), keyB = c3f(v.keyB), solidBg = c3f(v.solidBg),
			particleMode = v.particleMode,
			studioLightEnabled = v.studioLightEnabled,
			studioLightAzimuth = v.studioLightAzimuth,
			studioLightElevation = v.studioLightElevation,
			studioLightStrength = v.studioLightStrength,
			studioFillStrength = v.studioFillStrength,
			studioLightShadows = v.studioLightShadows,
			keepGlow = v.keepGlow == true,
			-- Auto-fitted icons get the same silhouette refinement as a manual
			-- Auto capture: centred and tight on the real rendered shape.
			fitToSilhouette = (frameValues or v).framingMode == "Auto",
			fitPadding = (frameValues or v).fitPadding,
			frameValues = frameValues,
			cropRect = if crop then { cx = crop[1], cy = crop[2], w = crop[3], h = crop[4] } else nil,
		}
	end

	-- Icons keep their UNGRADED capture (`raw`) plus their own effect values,
	-- so a review can change one icon's look without re-shooting it.
	function api.effectsFromPreset(v)
		local effects = {}
		Presets.applyEffectsToState(effects, v)
		return effects
	end

	-- item: { raw (string), width, height, effects, keptGlow?, hasTransparency? }
	function api.renderItem(item, width: number?, height: number?)
		local raw = buffer.fromstring(item.raw)
		local w, h = width or item.width, height or item.height
		local src = raw
		if w ~= item.width or h ~= item.height then
			src = CaptureMath.resizeAndCrop(raw, item.width, item.height, 0, 0, item.width, item.height, w, h)
		end
		return EffectsPipeline.render(src, w, h, item.effects, {
			scale = w / item.width,
			keptGlow = item.keptGlow == true,
			hasTransparency = item.hasTransparency == true,
		}), w, h
	end

	-- job:   { source, presetValues, width, height, changes?, presetName? }
	-- hooks: { trace?, onViewport?(active), prepare?(target, values), cleanup?() }
	--   prepare runs on the staged clone before framing (posing); raising
	--   fails the job. cleanup always runs before the clone is destroyed.
	-- Returns (true, { values, frameValues, raw, hasTransparency }) or (false, message).
	function api.capture(job, hooks)
		hooks = hooks or {}
		local trace = hooks.trace or {}
		local sandbox = nil
		local viewportOn = false
		local function setViewport(on: boolean)
			viewportOn = on
			if hooks.onViewport then hooks.onViewport(on) end
		end
		local ok, result = pcall(function()
			table.insert(trace, "Sandbox: cloning original target")
			local handle, sandboxError = SubjectSandbox.open(Schema, job.source, job.changes or {})
			if not handle then error(sandboxError, 0) end
			sandbox = handle
			table.insert(trace, "Sandbox: clone created and changes applied")
			local ready, readyError = handle.awaitReady(3)
			if not ready then error(readyError, 0) end
			table.insert(trace, "Assets: preload complete")
			local target = handle.target
			task.wait(0.15)
			local rawValues = Schema.deepCopy(job.presetValues)
			local v = Presets.sanitizeValues(rawValues) or rawValues
			v.iconWidth, v.iconHeight = job.width, job.height
			if hooks.prepare then hooks.prepare(target, v) end
			api.frameTarget(target, v)
			viewport.begin(target, v)
			setViewport(true)
			table.insert(trace, "Viewport: framed with " .. tostring(job.presetName or "preset"))
			task.wait(0.05)
			local frameValues = viewport.snapshot()
			viewport.setBusy(true)
			local buf, capErr = captureTarget(target, api.captureOptsFor(v, job.width, job.height, frameValues))
			if not buf then error(capErr or "Capture failed.", 0) end
			table.insert(trace, "Capture: pixels received")
			return {
				values = v,
				frameValues = frameValues,
				raw = buffer.tostring(buf),
				hasTransparency = CaptureMath.hasTransparency(buf, job.width, job.height),
			}
		end)
		if viewportOn then
			pcall(function()
				viewport.setBusy(false)
				viewport.finish()
			end)
			setViewport(false)
		end
		if hooks.cleanup then pcall(hooks.cleanup) end
		if sandbox then sandbox.close() end
		return ok, result
	end

	return api
end

return JobCapture
