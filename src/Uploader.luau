--!nocheck
-- Upload module: hands the captured image to the local PixelForge Uploader
-- over localhost and gets back the Image id.
--
-- The plugin holds NO API key and performs NO upload itself - it only POSTs raw
-- pixels to localhost. The local helper holds the key, encodes the PNG, and
-- performs the Open Cloud upload from the user's own machine. The plugin offloads
-- the upload to that helper (an npm tool the user runs with
-- `npx pixelforge-uploader`); the plugin only ever talks to localhost.
--
--   POST http://localhost:34890/upload
--     headers: x-pf-width, x-pf-height, x-pf-name (plain text)
--     body:    raw RGBA bytes (width*height*4)
--   -> 200 { imageId } | { error }
--   POST http://localhost:34890/save  (same headers + body)
--   -> 200 { path }    | { error }    -- writes a PNG to disk instead
--   GET /ping detects whether the Uploader is running.

local HttpService = game:GetService("HttpService")

local Uploader = {}

-- Must match the default PORT in helper/src.js.
local BASE_URL = "http://localhost:34890"

-- HttpService rejects '%' and control/non-ASCII bytes in header values, so the
-- icon name is sent as plain printable ASCII (minus '%').
local function headerSafe(s: string?): string
	s = s or ""
	local out = {}
	for i = 1, #s do
		local b = string.byte(s, i)
		if b >= 32 and b <= 126 and b ~= 37 then
			out[#out + 1] = string.char(b)
		end
	end
	return table.concat(out)
end

local function translateNetworkError(raw: any): string
	local s = tostring(raw)
	if string.find(s, "ConnectFail", 1, true) or string.find(s, "ConnectionRefused", 1, true)
		or string.find(s, "DnsResolve", 1, true) or string.find(s, "InvalidUrl", 1, true)
		or string.find(s, "imedout", 1, true) or string.find(s, "imeout", 1, true)
	then
		return "Can't reach the PixelForge Uploader. Open it (it should say \"running\"), then try again."
	end
	if string.find(s, "HttpPermissionDenied", 1, true) or string.find(s, "not allowed to access", 1, true) then
		return "Studio refused the request. Try Upload again and approve the HTTP permission prompt the first time."
	end
	if string.find(s, "Http requests", 1, true) or string.find(s, "HttpEnabled", 1, true) then
		return "Enable HTTP requests in Game Settings (Security > Allow HTTP Requests), then try again."
	end
	return "Upload helper error: " .. s
end

-- Returns the Uploader's full readiness state. `/ping` deliberately exposes
-- only non-sensitive local information: whether uploading is configured, the
-- save folder, and the helper protocol version. Keeping this structured lets
-- the UI distinguish "offline" from the perfectly valid save-only mode.
function Uploader.getStatus(): any
	local ok, resp = pcall(function()
		return HttpService:RequestAsync({ Url = BASE_URL .. "/ping", Method = "GET" })
	end)
	if not ok or not resp.Success then
		return {
			running = false,
			configured = false,
			error = translateNetworkError(if ok then resp.StatusMessage else resp),
		}
	end
	local okDec, dec = pcall(HttpService.JSONDecode, HttpService, resp.Body)
	if not okDec or type(dec) ~= "table" or dec.ok ~= true then
		return { running = false, configured = false, error = "Unexpected response from the PixelForge Uploader." }
	end
	return {
		running = true,
		configured = dec.configured == true,
		saveDir = if type(dec.saveDir) == "string" then dec.saveDir else nil,
		version = if type(dec.version) == "string" then dec.version else nil,
	}
end

-- Sends raw RGBA pixels to the Uploader, which encodes the PNG and uploads it.
-- Returns (true, imageId, nil) on success or (false, errorMessage). The nil
-- third value keeps the (imageId, decalId) shape some callers destructure.
function Uploader.upload(rgba: string, opts: { width: number, height: number, name: string? }): (boolean, string, string?)
	local request = {
		Url = BASE_URL .. "/upload",
		Method = "POST",
		Headers = {
			["Content-Type"] = "application/octet-stream",
			["x-pf-width"] = tostring(opts.width),
			["x-pf-height"] = tostring(opts.height),
			["x-pf-name"] = headerSafe(opts.name or "Icon"),
		},
		Body = rgba,
	}
	local ok, resp = pcall(function() return HttpService:RequestAsync(request) end)
	if not ok then
		return false, translateNetworkError(resp)
	end
	local okDec, dec = pcall(HttpService.JSONDecode, HttpService, resp.Body)
	if not resp.Success then
		if okDec and type(dec) == "table" and type(dec.error) == "string" then
			return false, dec.error
		end
		return false, "Upload failed (HTTP " .. tostring(resp.StatusCode) .. ")."
	end
	if not okDec or type(dec) ~= "table" or dec.imageId == nil then
		return false, "Unexpected response from the PixelForge Uploader."
	end
	return true, tostring(dec.imageId), nil
end

-- Sends the same raw RGBA pixels to the Uploader, which encodes the PNG and
-- writes it to a folder on disk (no Open Cloud, no API key). Returns
-- (true, savedPath) or (false, errorMessage). Requires the Uploader to be
-- running -- a plugin can't write files itself, so there is no fallback.
function Uploader.save(rgba: string, opts: { width: number, height: number, name: string?, subdir: string? }): (boolean, string)
	local headers = {
		["Content-Type"] = "application/octet-stream",
		["x-pf-width"] = tostring(opts.width),
		["x-pf-height"] = tostring(opts.height),
		["x-pf-name"] = headerSafe(opts.name or "Icon"),
	}
	-- Optional subfolder: mass exports group their PNGs under one named folder.
	if opts.subdir and opts.subdir ~= "" then
		headers["x-pf-subdir"] = headerSafe(opts.subdir)
	end
	local request = {
		Url = BASE_URL .. "/save",
		Method = "POST",
		Headers = headers,
		Body = rgba,
	}
	local ok, resp = pcall(function() return HttpService:RequestAsync(request) end)
	if not ok then
		return false, translateNetworkError(resp)
	end
	local okDec, dec = pcall(HttpService.JSONDecode, HttpService, resp.Body)
	if not resp.Success then
		if okDec and type(dec) == "table" and type(dec.error) == "string" then
			return false, dec.error
		end
		return false, "Save failed (HTTP " .. tostring(resp.StatusCode) .. ")."
	end
	if not okDec or type(dec) ~= "table" or dec.path == nil then
		return false, "Unexpected response from the PixelForge Uploader."
	end
	return true, tostring(dec.path)
end

-- Saves plain text (the Batch Export icon-id manifest) as a .txt file via the
-- Uploader (POST /save-text; needs helper >= 2.5.0). Returns (true, savedPath)
-- or (false, errorMessage).
function Uploader.saveText(text: string, opts: { name: string?, subdir: string? }): (boolean, string)
	local headers = {
		["Content-Type"] = "text/plain",
		["x-pf-name"] = headerSafe(opts.name or "Text"),
	}
	if opts.subdir and opts.subdir ~= "" then
		headers["x-pf-subdir"] = headerSafe(opts.subdir)
	end
	local ok, resp = pcall(function()
		return HttpService:RequestAsync({
			Url = BASE_URL .. "/save-text",
			Method = "POST",
			Headers = headers,
			Body = text,
		})
	end)
	if not ok then
		return false, translateNetworkError(resp)
	end
	local okDec, dec = pcall(HttpService.JSONDecode, HttpService, resp.Body)
	if not resp.Success then
		-- An older helper has no /save-text route: its /save handler catches the
		-- URL (startsWith match) and 400s "Missing image dimensions.". Translate
		-- that into an update hint instead of a baffling image error.
		if okDec and type(dec) == "table" and type(dec.error) == "string" then
			if string.find(dec.error, "image dimensions", 1, true) then
				return false, "The Uploader is too old for text saves. Update it (rerun npx pixelforge-uploader@latest)."
			end
			return false, dec.error
		end
		return false, "Save failed (HTTP " .. tostring(resp.StatusCode) .. ")."
	end
	if not okDec or type(dec) ~= "table" or dec.path == nil then
		return false, "Unexpected response from the PixelForge Uploader."
	end
	return true, tostring(dec.path)
end

return Uploader
