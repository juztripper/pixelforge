--!nocheck
-- Snapshot / restore for the bits of Studio state PixelForge borrows while
-- the widget is open: Camera.CFrame / Focus / FieldOfView / CameraType /
-- Archivable, and StarterGui.ShowDevelopmentGui. The plugin treats these as transient
-- and always reverses them on widget close, plugin unload, or Studio close.
--
-- The factory keeps the snapshot encapsulated (no global state) so the rest
-- of the plugin only sees `take()` and `restore()`. Extracted from
-- init.server.luau to keep the main chunk under Luau's 200-local register
-- limit. Behaviour identical to the previous inline code.

local Workspace = game:GetService("Workspace")

local StudioSnapshot = {}

type CameraSnap = { cframe: CFrame, focus: CFrame, fov: number, cameraType: Enum.CameraType, archivable: boolean, instance: Camera }
type Snap = { camera: CameraSnap?, showDevGui: boolean? }

function StudioSnapshot.create()
	local snapshot: Snap? = nil

	local function take()
		if snapshot then return end
		local snap: Snap = {}
		local cam = Workspace.CurrentCamera
		if cam then
			snap.camera = {
				cframe = cam.CFrame,
				-- Studio's edit camera orbits and zooms around Focus.
				focus = cam.Focus,
				fov = cam.FieldOfView,
				cameraType = cam.CameraType,
				archivable = cam.Archivable,
				instance = cam,
			}
			-- Archivable=false means Studio leaves the Camera out of the saved
			-- place file. Without this, if plugin.Unloading misses on Studio
			-- close (it's unreliable when close races autosave), our tweaks
			-- could end up persisted. Studio recreates a default Camera on
			-- next load if none is found.
			pcall(function() cam.Archivable = false end)
		end
		pcall(function()
			snap.showDevGui = game:GetService("StarterGui").ShowDevelopmentGui
		end)
		snapshot = snap
	end

	local function restore()
		local snap = snapshot
		if not snap then return end
		snapshot = nil -- clear first so a partial failure doesn't loop

		local cam = Workspace.CurrentCamera
		if cam and snap.camera then
			pcall(function()
				-- Setting CFrame on a non-Scriptable camera in edit mode is
				-- sometimes ignored; flip to Scriptable, write, then restore.
				cam.CameraType = Enum.CameraType.Scriptable
				cam.CFrame = snap.camera.cframe
				cam.Focus = snap.camera.focus
				cam.FieldOfView = snap.camera.fov
				cam.CameraType = snap.camera.cameraType
			end)
		end
		if snap.camera and snap.camera.instance then
			pcall(function() snap.camera.instance.Archivable = snap.camera.archivable end)
		end
		if snap.showDevGui ~= nil then
			pcall(function()
				game:GetService("StarterGui").ShowDevelopmentGui = snap.showDevGui
			end)
		end
	end

	local function cameraFov(): number?
		return if snapshot and snapshot.camera then snapshot.camera.fov else nil
	end

	local function isHeld(): boolean
		return snapshot ~= nil
	end

	return { take = take, restore = restore, cameraFov = cameraFov, isHeld = isHeld }
end

return StudioSnapshot
