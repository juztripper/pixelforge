-- Creator Store install detection. Fail closed for itch/local rbxmx.
-- Run with: luau tests/StoreInstall.spec.luau

local StoreInstall = require("../src/StoreInstall")

assert(StoreInstall.CREATOR_STORE_ASSET_ID == 103129928198990)

assert(StoreInstall.isCreatorStore(nil) == false)
assert(StoreInstall.isCreatorStore({}) == false)
assert(StoreInstall.isCreatorStore({ AssetId = 0 }) == false, "local/itch rbxmx")
assert(StoreInstall.isCreatorStore({ AssetId = 1 }) == false, "some other plugin")
assert(StoreInstall.isCreatorStore({ AssetId = StoreInstall.CREATOR_STORE_ASSET_ID }) == true)
assert(StoreInstall.isCreatorStore({ AssetId = "103129928198990" }) == false, "string id is not trusted")

-- AssetId throws (restricted plugin host): omit the prompt.
local throwing = {}
setmetatable(throwing, {
	__index = function()
		error("AssetId unavailable")
	end,
})
assert(StoreInstall.isCreatorStore(throwing) == false)

print("Store install detection passed")
