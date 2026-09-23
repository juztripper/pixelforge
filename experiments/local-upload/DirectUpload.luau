-- LOCAL-ONLY experiment. Not included by default.project.json or the review place.
-- Calling upload publishes a real image; invoke only for an approved test asset.
local DirectUpload = {}
function DirectUpload.upload(rgba, width, height, name)
	assert(not game:GetService("RunService"):IsRunning(), "Use Studio edit mode")
	assert(width >= 1 and height >= 1 and width <= 1024 and height <= 1024, "EditableImage experiment is limited to 1024px")
	assert(buffer.len(rgba) == width * height * 4, "Unexpected pixels")
	local service = game:GetService("AssetService")
	local started = os.clock()
	local image = service:CreateEditableImage({Size=Vector2.new(width,height)})
	assert(image, "Studio image memory budget exhausted")
	local ok, result, id = pcall(function()
		image:WritePixelsBuffer(Vector2.zero,Vector2.new(width,height),rgba)
		return service:CreateAssetAsync(image,Enum.AssetType.Image,{Name=name,Description="PixelForge local upload experiment"})
	end)
	image:Destroy()
	return {ok=ok and result==Enum.CreateAssetResult.Success, result=tostring(result), imageId=if ok and result==Enum.CreateAssetResult.Success then tostring(id) else nil,
		error=if not ok then tostring(result) else if result~=Enum.CreateAssetResult.Success then tostring(id) else nil,elapsedMs=(os.clock()-started)*1000}
end
return DirectUpload
