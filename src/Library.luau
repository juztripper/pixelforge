--!nocheck
-- Library storage: persists uploaded icons (and optional folders) to a single
-- plugin:SetSetting key. Items are auto-recorded by the upload flow when an
-- asset id comes back from the upload; the user can later rename, move
-- between folders, or remove them from the Library widget.
--
-- Storage shape (one JSON-encoded setting under SETTING_PREFIX .. "library"):
--   {
--     items   = { { id, assetId, name, folderId?, createdAt }, ... },
--     folders = { { id, name, createdAt }, ... },
--     nextId  = number,
--   }
--
-- Folders are flat (one level deep) — enough to organize the typical
-- icon collection without complicating the picker UI. Items with a missing
-- or unknown folderId are treated as living in the root.

local Library = {}

export type Item = {
	id: number,
	-- The Image asset id the user pastes into ImageLabel.Image. Uploads use
	-- assetType = "Image", so this is the Image id the upload returns directly.
	assetId: string,
	name: string,
	folderId: number?,
	createdAt: number,
	-- Legacy field: older versions uploaded as a Decal and stored its wrapper
	-- id here when it differed from the Image id. New uploads are Images, so
	-- this is nil; kept only so library entries saved by older versions still
	-- load and still expose "Copy Decal ID" in the kebab.
	decalId: string?,
}

export type Folder = {
	id: number,
	name: string,
	createdAt: number,
}

function Library.create(plugin: Plugin, settingKey: string)
	local store = {
		items = {} :: { Item },
		folders = {} :: { Folder },
		nextId = 1,
	}

	local listeners: { () -> () } = {}

	local function load()
		local ok, raw = pcall(function() return plugin:GetSetting(settingKey) end)
		if not ok or type(raw) ~= "table" then return end
		if type(raw.items) == "table" then
			for _, it in raw.items do
				if type(it) == "table"
					and type(it.id) == "number"
					and type(it.assetId) == "string"
					and type(it.name) == "string"
				then
					table.insert(store.items, {
						id = it.id,
						assetId = it.assetId,
						name = it.name,
						folderId = if type(it.folderId) == "number" then it.folderId else nil,
						createdAt = if type(it.createdAt) == "number" then it.createdAt else 0,
						decalId = if type(it.decalId) == "string" and it.decalId ~= "" then it.decalId else nil,
					})
				end
			end
		end
		if type(raw.folders) == "table" then
			for _, f in raw.folders do
				if type(f) == "table"
					and type(f.id) == "number"
					and type(f.name) == "string"
				then
					table.insert(store.folders, {
						id = f.id,
						name = f.name,
						createdAt = if type(f.createdAt) == "number" then f.createdAt else 0,
					})
				end
			end
		end
		if type(raw.nextId) == "number" then
			store.nextId = math.max(raw.nextId, 1)
		end
		-- Defensive: keep the counter ahead of every existing id even if the
		-- persisted nextId fell behind for any reason.
		for _, it in store.items do
			if it.id >= store.nextId then store.nextId = it.id + 1 end
		end
		for _, f in store.folders do
			if f.id >= store.nextId then store.nextId = f.id + 1 end
		end
	end

	local function save()
		pcall(function()
			plugin:SetSetting(settingKey, {
				items = store.items,
				folders = store.folders,
				nextId = store.nextId,
			})
		end)
	end

	local function notify()
		for _, cb in listeners do
			pcall(cb)
		end
	end

	local function newId(): number
		local id = store.nextId
		store.nextId = id + 1
		return id
	end

	load()

	local api = {}

	function api.getItems(): { Item }
		return store.items
	end

	function api.getFolders(): { Folder }
		return store.folders
	end

	function api.getFolder(id: number?): Folder?
		if id == nil then return nil end
		for _, f in store.folders do
			if f.id == id then return f end
		end
		return nil
	end

	-- True if `folderId` refers to a folder that still exists. nil = root, which
	-- is always valid.
	function api.folderExists(folderId: number?): boolean
		if folderId == nil then return true end
		return api.getFolder(folderId) ~= nil
	end

	function api.addItem(assetId: string, name: string, folderId: number?, decalId: string?): Item
		local item: Item = {
			id = newId(),
			assetId = assetId,
			name = name,
			folderId = folderId,
			createdAt = os.time(),
			decalId = if decalId and decalId ~= "" and decalId ~= assetId then decalId else nil,
		}
		table.insert(store.items, item)
		save()
		notify()
		return item
	end

	function api.renameItem(itemId: number, newName: string)
		for _, it in store.items do
			if it.id == itemId then
				it.name = newName
				save()
				notify()
				return
			end
		end
	end

	function api.deleteItem(itemId: number)
		for i, it in store.items do
			if it.id == itemId then
				table.remove(store.items, i)
				save()
				notify()
				return
			end
		end
	end

	function api.moveItem(itemId: number, folderId: number?)
		for _, it in store.items do
			if it.id == itemId then
				it.folderId = folderId
				save()
				notify()
				return
			end
		end
	end

	function api.addFolder(name: string): Folder
		local folder: Folder = {
			id = newId(),
			name = name,
			createdAt = os.time(),
		}
		table.insert(store.folders, folder)
		save()
		notify()
		return folder
	end

	function api.renameFolder(folderId: number, newName: string)
		for _, f in store.folders do
			if f.id == folderId then
				f.name = newName
				save()
				notify()
				return
			end
		end
	end

	-- Removes the folder AND the icon entries inside it (the user expects a
	-- folder delete to take its contents). Only the Library records are removed;
	-- the uploaded Roblox assets themselves are untouched (a plugin can't delete
	-- those). The confirm dialog in LibraryUI warns before this runs.
	function api.deleteFolder(folderId: number)
		for i, f in store.folders do
			if f.id == folderId then
				table.remove(store.folders, i)
				-- Walk backwards so table.remove doesn't skip entries.
				for j = #store.items, 1, -1 do
					if store.items[j].folderId == folderId then
						table.remove(store.items, j)
					end
				end
				save()
				notify()
				return
			end
		end
	end

	function api.subscribe(cb: () -> ()): () -> ()
		table.insert(listeners, cb)
		return function()
			for i, l in listeners do
				if l == cb then
					table.remove(listeners, i)
					return
				end
			end
		end
	end

	return api
end

return Library
