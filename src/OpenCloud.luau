--!nocheck
-- Upload module. Used by the Upload to Roblox button when
-- AssetService:CreateAssetAsync isn't available (store-distributed installs
-- can't call it: "CreateAssetAsync and CreateAssetVersionAsync can not be
-- used from store plugins yet").
--
-- A Studio plugin can't upload an asset on its own, and it can't make remote
-- HTTP requests to do it for them without being flagged. What it CAN do is
-- talk to a server on localhost (this is exactly how the Rojo plugin reaches
-- `rojo serve`). So PixelForge sends the finished PNG to a small local app -
-- the "PixelForge Uploader" (source in helper/ at the repo root) - which the
-- user runs on their own machine, and that app performs the Open Cloud upload
-- from the user's own connection. The plugin only ever talks to localhost.
--
-- Transport (kept simple so the plugin never references a Roblox API):
--   POST http://localhost:<port>/upload
--     headers: x-pf-api-key, x-pf-creator-type, x-pf-creator-id,
--              x-pf-name + x-pf-description (URL-encoded), Content-Type image/png
--     body:    the raw PNG bytes
--   -> 200 { imageId } on success, else { error }.
--   GET /ping is used to detect whether the app is running.
--
-- Config (apiKey + creatorType + creatorId + port) is persisted under
-- `PixelForge_openCloud` via plugin:SetSetting. port "" means "use the default".

local HttpService = game:GetService("HttpService")

local OpenCloud = {}

export type Config = {
	apiKey: string,
	creatorType: string, -- "user" or "group"
	creatorId: string,   -- numeric id as a string (TextBox-friendly)
	-- Port the PixelForge Uploader app listens on. Empty string means "use the
	-- bundled default"; non-empty lets a user who changed the app's port match it.
	port: string,
}

-- Must match the default in helper/src.js.
local DEFAULT_PORT = "34890"

local function defaultConfig(): Config
	return { apiKey = "", creatorType = "user", creatorId = "", port = "" }
end

-- Port arrives from a TextBox; keep digits only. Empty (or junk) falls back to
-- the default at use time.
local function normalizePort(s: string): string
	s = (s or ""):gsub("%s+", "")
	if not s:match("^%d+$") then return "" end
	return s
end

-- HttpService REJECTS header values containing '%' (and control / non-ASCII
-- bytes) - "Header ... has unallowed character % in value". So we can't put a
-- URL-encoded name/description in a header. Send them as plain text, stripped
-- to printable ASCII minus '%'. This is also a no-op through the helper's
-- decodeURIComponent (a '%'-free string decodes to itself), so it stays
-- compatible with the already-published Uploader app.
local function headerSafe(s: string?): string
	s = s or ""
	local out = {}
	for i = 1, #s do
		local b = string.byte(s, i)
		if b >= 32 and b <= 126 and b ~= 37 then -- printable ASCII, not '%'
			out[#out + 1] = string.char(b)
		end
	end
	return table.concat(out)
end

-- HttpService:RequestAsync errors come back as raw Roblox strings. The common
-- case here is "the user hasn't started the Uploader app", so lead with that.
local function translateNetworkError(raw: any): string
	local s = tostring(raw)
	if string.find(s, "ConnectFail", 1, true)
		or string.find(s, "ConnectionRefused", 1, true)
		or string.find(s, "DnsResolve", 1, true)
		or string.find(s, "InvalidUrl", 1, true)
		or string.find(s, "imedout", 1, true)
		or string.find(s, "imeout", 1, true)
	then
		return "Can't reach the PixelForge Uploader app. Open it (it should say \"running\"), check the port matches Upload settings, then try again."
	end
	if string.find(s, "HttpPermissionDenied", 1, true)
		or string.find(s, "not allowed to access", 1, true)
	then
		return "Studio refused the request. Try Upload again and approve the HTTP permission prompt the first time."
	end
	if string.find(s, "Http requests", 1, true) or string.find(s, "HttpEnabled", 1, true) then
		return "Enable HTTP requests in Game Settings (Security > Allow HTTP Requests), then try again."
	end
	return "Upload helper error: " .. s
end

function OpenCloud.create(plugin: Plugin, settingKey: string)
	local current: Config = defaultConfig()

	local function load()
		local ok, raw = pcall(function() return plugin:GetSetting(settingKey) end)
		if not ok or type(raw) ~= "table" then return end
		if type(raw.apiKey) == "string" then current.apiKey = raw.apiKey end
		if raw.creatorType == "group" or raw.creatorType == "user" then
			current.creatorType = raw.creatorType
		end
		if type(raw.creatorId) == "string" then
			current.creatorId = raw.creatorId
		elseif type(raw.creatorId) == "number" then
			current.creatorId = tostring(raw.creatorId)
		end
		if type(raw.port) == "string" then
			current.port = normalizePort(raw.port)
		elseif type(raw.port) == "number" then
			current.port = normalizePort(tostring(raw.port))
		end
	end

	local function save()
		pcall(function()
			plugin:SetSetting(settingKey, {
				apiKey = current.apiKey,
				creatorType = current.creatorType,
				creatorId = current.creatorId,
				port = current.port,
			})
		end)
	end

	load()

	local api = {}

	function api.getConfig(): Config
		return {
			apiKey = current.apiKey,
			creatorType = current.creatorType,
			creatorId = current.creatorId,
			port = current.port,
		}
	end

	function api.setConfig(cfg: Config)
		current.apiKey = cfg.apiKey or ""
		current.creatorType = (cfg.creatorType == "group") and "group" or "user"
		current.creatorId = cfg.creatorId or ""
		current.port = normalizePort(cfg.port or "")
		save()
	end

	-- The port the next upload will hit: the user's override or the default.
	function api.getEffectivePort(): string
		if current.port ~= "" then return current.port end
		return DEFAULT_PORT
	end

	local function baseUrl(): string
		return "http://localhost:" .. api.getEffectivePort()
	end

	-- apiKey + numeric creatorId are the only required fields; the port always
	-- has a default and the Uploader app supplies everything Roblox-specific.
	function api.isConfigured(): boolean
		if current.apiKey == "" then return false end
		if current.creatorId == "" then return false end
		if not tonumber(current.creatorId) then return false end
		return true
	end

	-- True iff the local Uploader app answers on the configured port. Used by
	-- the Upload settings dialog to show a live "app running" indicator.
	function api.pingHelper(): boolean
		local ok, resp = pcall(function()
			return HttpService:RequestAsync({ Url = baseUrl() .. "/ping", Method = "GET" })
		end)
		if not ok or not resp.Success then return false end
		local okDec, dec = pcall(HttpService.JSONDecode, HttpService, resp.Body)
		return okDec and type(dec) == "table" and dec.ok == true
	end

	-- The actual upload. `pngBytes` is a binary string (PNG file contents).
	-- Returns (true, imageId, nil) on success or (false, errorMessage) on
	-- failure. The third value is kept as nil for backward compatibility with
	-- callers that still destructure a decalId.
	function api.upload(pngBytes: string, opts: { name: string?, description: string? }): (boolean, string, string?)
		if not api.isConfigured() then
			return false, "Not configured. Open Upload settings, paste your API key and creator id, and start the PixelForge Uploader app."
		end

		local request = {
			Url = baseUrl() .. "/upload",
			Method = "POST",
			Headers = {
				["Content-Type"] = "image/png",
				["x-pf-api-key"] = current.apiKey,
				["x-pf-creator-type"] = current.creatorType,
				["x-pf-creator-id"] = current.creatorId,
				["x-pf-name"] = headerSafe(opts.name or "Icon"),
				["x-pf-description"] = headerSafe(opts.description or ""),
			},
			Body = pngBytes,
		}

		local ok, resp = pcall(function()
			return HttpService:RequestAsync(request)
		end)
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
			return false, "Unexpected response from the PixelForge Uploader app."
		end
		return true, tostring(dec.imageId), nil
	end

	return api
end

return OpenCloud
