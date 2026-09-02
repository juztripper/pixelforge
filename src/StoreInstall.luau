-- Creator Store vs itch/local install detection.
-- Local and itch buyers drop a rbxmx into Plugins, so Plugin.AssetId is 0.
-- A Creator Store install carries the published asset id. Missing or
-- unexpected ids fail closed: never show the review prompt.

local StoreInstall = {}

StoreInstall.CREATOR_STORE_ASSET_ID = 103129928198990

function StoreInstall.isCreatorStore(plugin: any): boolean
	if plugin == nil then return false end
	local ok, id = pcall(function()
		return plugin.AssetId
	end)
	return ok and type(id) == "number" and id == StoreInstall.CREATOR_STORE_ASSET_ID
end

return StoreInstall
