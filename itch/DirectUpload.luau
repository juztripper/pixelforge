--!nocheck
-- Direct upload (itch.io build ONLY): upload icons straight from Studio with
-- AssetService:CreateAssetAsync, no Node.js and no Open Cloud API key.
--
-- Why this file lives outside src/: Roblox only allows CreateAssetAsync in
-- LOCALLY installed plugins (a .rbxmx in the Plugins folder). Creator Store
-- installs get "CreateAssetAsync ... can not be used from store plugins yet",
-- so the store build (default.project.json) never includes this module. The
-- itch build (itch.project.json) adds it as a child named "DirectUpload";
-- Uploader.luau looks for it with FindFirstChild and falls back to the local
-- Uploader when it is absent or fails.
--
-- Requirements on the user's side (shown in the error text when missing):
--   * File > Beta Features > "CreateAssetAsync Luau API" turned on.
-- Uploads go to the logged-in Studio user, are moderated like any Studio
-- upload, and are limited by Roblox to roughly 60 per minute, which the
-- throttle below respects so a Batch Export never trips it.

local AssetService = game:GetService("AssetService")

local DirectUpload = {}

-- EditableImages created from plugins are capped (2048 px per side in plugin
-- context as of 2026; 1024 elsewhere). Larger icons use the Uploader.
DirectUpload.MAX_SIDE = 2048

local MIN_INTERVAL = 1.05 -- seconds between uploads (60/min ceiling)
local lastUploadAt = 0

local BETA_HINT = "Direct upload needs a Studio beta: File > Beta Features > turn on \"CreateAssetAsync Luau API\", restart Studio, then try again."

local function explain(raw: any): string
	local s = tostring(raw)
	local lower = string.lower(s)
	if string.find(lower, "beta", 1, true) or string.find(lower, "not enabled", 1, true)
		or string.find(lower, "not available", 1, true) then
		return BETA_HINT
	end
	if string.find(lower, "store plugin", 1, true) then
		return "Direct upload only works in the itch.io build installed from your Plugins folder. Use the PixelForge Uploader instead."
	end
	return "Direct upload failed: " .. s
end

-- rgba: raw RGBA string (width*height*4). Returns (true, imageId) or
-- (false, message). Yields (throttle + the upload itself).
function DirectUpload.upload(rgba: string, opts: { width: number, height: number, name: string? }): (boolean, string)
	local w, h = opts.width, opts.height
	if w > DirectUpload.MAX_SIDE or h > DirectUpload.MAX_SIDE then
		return false, string.format(
			"Direct upload supports icons up to %d px. Use the PixelForge Uploader for larger sizes.",
			DirectUpload.MAX_SIDE
		)
	end

	local wait = lastUploadAt + MIN_INTERVAL - os.clock()
	if wait > 0 then task.wait(wait) end
	lastUploadAt = os.clock()

	local okImage, image = pcall(function()
		local editable = AssetService:CreateEditableImage({ Size = Vector2.new(w, h) })
		editable:WritePixelsBuffer(Vector2.zero, Vector2.new(w, h), buffer.fromstring(rgba))
		return editable
	end)
	if not okImage then
		return false, "Could not prepare the image for upload: " .. tostring(image)
	end

	local okCall, result, idOrError = pcall(function()
		return AssetService:CreateAssetAsync(image, Enum.AssetType.Image, {
			Name = string.sub(opts.name or "Icon", 1, 50),
			Description = "Made with PixelForge",
		})
	end)
	pcall(function() image:Destroy() end)

	if not okCall then
		return false, explain(result)
	end
	if result == Enum.CreateAssetResult.Success then
		return true, tostring(idOrError)
	end
	if result == Enum.CreateAssetResult.PermissionDenied then
		return false, "Roblox denied the upload (permission). Check that you are logged in to Studio and allowed to create assets."
	end
	return false, explain(idOrError or result)
end

return DirectUpload
