-- Only destination names live in plugin settings; the Uploader owns the base path.
local SaveFolders = {}

function SaveFolders.validate(raw, allowMain)
	if type(raw) ~= "string" then return nil, "Enter a folder name." end
	local name = raw:gsub("^%s+", ""):gsub("%s+$", "")
	if name == "" then
		if allowMain then return "" end
		return nil, "Enter a folder name, or choose Main folder."
	end
	if #name > 160 or not utf8.len(name) then return nil, "Use a shorter folder name (up to 160 bytes)." end
	if name:find('[%c/\\:*?"<>|]') or name:match("^%.") or name:match("[. ]$") then
		return nil, "Use one folder name without slashes, reserved punctuation, or leading dots."
	end
	local stem = name:match("^[^.]+") or name
	stem = stem:upper()
	if stem == "CON" or stem == "PRN" or stem == "AUX" or stem == "NUL" or stem:match("^COM[1-9]$") or stem:match("^LPT[1-9]$") then
		return nil, "That name is reserved by the operating system. Choose another name."
	end
	return name
end

function SaveFolders.create(plugin)
	local key = "PixelForge_save_folders_v1"
	local selected, recent = "", {}
	local ok, saved = pcall(function() return plugin:GetSetting(key) end)
	if ok and type(saved) == "table" then
		selected = SaveFolders.validate(saved.selected, true) or ""
		for _, name in if type(saved.recent) == "table" then saved.recent else {} do
			local valid = SaveFolders.validate(name, false)
			if valid and not table.find(recent, valid) and #recent < 6 then table.insert(recent, valid) end
		end
	end
	return {
		get = function() return { selected = selected, recent = table.clone(recent) } end,
		select = function(raw, isNew)
			local name, err = SaveFolders.validate(raw, not isNew)
			if not name then return false, err end
			local nextRecent = table.clone(recent)
			local old = table.find(nextRecent, name)
			if old then table.remove(nextRecent, old) end
			if name ~= "" then table.insert(nextRecent, 1, name) end
			while #nextRecent > 6 do table.remove(nextRecent) end
			local persisted = pcall(function() plugin:SetSetting(key, { version = 1, selected = name, recent = nextRecent }) end)
			if not persisted then return false, "Could not remember this folder. Try selecting it again." end
			selected, recent = name, nextRecent
			return true, name
		end,
	}
end

return SaveFolders
