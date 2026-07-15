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
--     headers: x-pf-width, x-pf-height, x-pf-name (ASCII fallback),
--              x-pf-name-b64 (UTF-8 base64)
--     body:    raw RGBA bytes (width*height*4)
--   -> 200 { imageId } | { error }
--   POST http://localhost:34890/save  (same headers + body)
--   -> 200 { path }    | { error }    -- writes a PNG to disk instead
--   GET /ping detects readiness and verifies protocol compatibility.

local HttpService = game:GetService("HttpService")

local Uploader = {}

-- Must match the default PORT in helper/src.js.
local BASE_URL = "http://localhost:34890"
local EXPECTED_PROTOCOL_VERSION = "6"
local BASE64_ALPHABET = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"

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

-- Roblox custom headers must be ASCII, but model names are UTF-8. Send a
-- readable ASCII fallback for older helpers plus a lossless base64 header for
-- protocol 6+ helpers. This is encoding only, not encryption.
local function base64Encode(s: string): string
	local out = {}
	for i = 1, #s, 3 do
		local a = string.byte(s, i)
		local b = string.byte(s, i + 1)
		local c = string.byte(s, i + 2)
		local value = a * 65536 + (b or 0) * 256 + (c or 0)
		local i1 = math.floor(value / 262144) % 64 + 1
		local i2 = math.floor(value / 4096) % 64 + 1
		local i3 = math.floor(value / 64) % 64 + 1
		local i4 = value % 64 + 1
		out[#out + 1] = string.sub(BASE64_ALPHABET, i1, i1)
		out[#out + 1] = string.sub(BASE64_ALPHABET, i2, i2)
		out[#out + 1] = if b then string.sub(BASE64_ALPHABET, i3, i3) else "="
		out[#out + 1] = if c then string.sub(BASE64_ALPHABET, i4, i4) else "="
	end
	return table.concat(out)
end

function Uploader.addTextHeader(headers: { [string]: string }, headerName: string, value: string?)
	local text = value or ""
	headers[headerName] = headerSafe(text)
	headers[headerName .. "-b64"] = base64Encode(text)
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
	local protocolVersion = if type(dec.protocolVersion) == "string"
		then dec.protocolVersion
		else if type(dec.version) == "string" then dec.version else nil
	if protocolVersion ~= EXPECTED_PROTOCOL_VERSION then
		return {
			running = false,
			configured = false,
			compatible = false,
			packageVersion = if type(dec.packageVersion) == "string" then dec.packageVersion else nil,
			protocolVersion = protocolVersion,
			error = "PixelForge and the Uploader versions don't match. Close the Uploader, run npx pixelforge-uploader@latest, then try again.",
		}
	end
	return {
		running = true,
		configured = dec.configured == true,
		compatible = true,
		saveDir = if type(dec.saveDir) == "string" then dec.saveDir else nil,
		version = protocolVersion,
		protocolVersion = protocolVersion,
		packageVersion = if type(dec.packageVersion) == "string" then dec.packageVersion else nil,
	}
end

-- Sends raw RGBA pixels to the Uploader, which encodes the PNG and uploads it.
-- Returns (true, imageId, nil) on success or (false, errorMessage). The nil
-- third value keeps the (imageId, decalId) shape some callers destructure.
function Uploader.upload(rgba: string, opts: { width: number, height: number, name: string? }): (boolean, string, string?)
	local headers = {
		["Content-Type"] = "application/octet-stream",
		["x-pf-width"] = tostring(opts.width),
		["x-pf-height"] = tostring(opts.height),
	}
	Uploader.addTextHeader(headers, "x-pf-name", opts.name or "Icon")
	local request = {
		Url = BASE_URL .. "/upload",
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
	}
	Uploader.addTextHeader(headers, "x-pf-name", opts.name or "Icon")
	-- Optional subfolder: mass exports group their PNGs under one named folder.
	if opts.subdir and opts.subdir ~= "" then
		Uploader.addTextHeader(headers, "x-pf-subdir", opts.subdir)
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

return Uploader
