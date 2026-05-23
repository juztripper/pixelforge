--!nocheck
-- Open Cloud uploader. Used by the Upload to Roblox button on Creator-Store
-- distributions of the plugin, where AssetService:CreateAssetAsync is blocked
-- ("CreateAssetAsync and CreateAssetVersionAsync can not be used from store
-- plugins yet").
--
-- Plugins can NOT call apis.roblox.com directly via HttpService; Roblox
-- returns "HttpService is not allowed to access that Roblox resource" no
-- matter what permissions the user grants. The "Open Cloud via HttpService
-- Without Proxies" beta only applies to game-script (DataModel runtime)
-- traffic. So PixelForge forwards uploads through a Cloudflare Worker (the
-- script in proxy/worker.js at the repo root).
--
-- Hybrid proxy setup:
--   - DEFAULT_PROXY_URL points at the worker the plugin author hosts. This
--     is what most buyers use; they only need to paste an API key.
--   - Users who don't trust the author's worker (or are hitting its
--     free-tier cap) flip the proxy mode in Upload settings to "Custom"
--     and paste their own Cloudflare Worker URL. That value, when present,
--     completely shadows the default at upload time.
--
-- Flow per upload (with `proxy` = getEffectiveProxyUrl()):
--   1. POST <proxy>/assets/v1/assets with multipart/form-data: `request`
--      (JSON metadata) + `fileContent` (PNG bytes). Response is an
--      Operation object: { path = "operations/<id>", done = false }.
--   2. Poll GET <proxy>/assets/v1/operations/<id> until done = true.
--   3. The completed response includes the new assetId.
--
-- Config (apiKey + creatorType + creatorId + proxyUrl) is persisted under
-- `PixelForge_openCloud` as a single dict via plugin:SetSetting. proxyUrl
-- saved as "" means "use the default"; non-empty means "use the user's
-- custom override". The plugin does not validate any of it; we let the
-- first upload either succeed or surface the API error message back.

local HttpService = game:GetService("HttpService")
local InsertService = game:GetService("InsertService")

local OpenCloud = {}

export type Config = {
	apiKey: string,
	creatorType: string, -- "user" or "group"
	creatorId: string,   -- numeric id as a string (TextBox-friendly)
	-- Empty string ("") means "use the bundled PixelForge default proxy"; any
	-- non-empty value is treated as a user-hosted override. The UI cycles
	-- between "Default" and "Custom" against this exact shape.
	proxyUrl: string,
}

-- PixelForge-hosted Cloudflare Worker that buyers route through by default.
-- Edit this string BEFORE each release: it must point at the live worker you
-- (the plugin author) operate, otherwise out-of-the-box uploads fail with a
-- DNS error. The Upload settings dialog hides this fact from buyers; if they
-- want full control they can switch the proxy mode to "Custom" and paste
-- their own worker URL, which shadows this default at upload time.
local DEFAULT_PROXY_URL = "https://pixelforge-proxy.juztripper.workers.dev"

local PATH_CREATE = "/assets/v1/assets"
local PATH_OPERATION = "/assets/v1/operations/"

-- User-pasted proxy URL may arrive with or without scheme, with or without a
-- trailing slash. Strip the trailing slash so endpoint concatenation can't
-- produce "//". If the scheme is missing we prepend https:// because every
-- Cloudflare Worker serves over HTTPS and a missing scheme would otherwise
-- produce an opaque InvalidUrl error.
local function normalizeProxyUrl(s: string): string
	s = s:gsub("^%s+", ""):gsub("%s+$", "")
	while s:sub(-1) == "/" do s = s:sub(1, -2) end
	if s ~= "" and not (s:match("^https?://")) then
		s = "https://" .. s
	end
	return s
end

-- Polling cap: Roblox usually returns the assetId within a few seconds, but
-- moderation can push it longer. 60 s total with 1 s interval is the trade
-- between giving the API a chance and not freezing the user's expectations.
local POLL_INTERVAL = 1.0
local POLL_TIMEOUT = 60

local function defaultConfig(): Config
	return { apiKey = "", creatorType = "user", creatorId = "", proxyUrl = "" }
end

-- Multipart bodies in Roblox are built by hand: HttpService:RequestAsync
-- accepts any string body and we set Content-Type ourselves. The boundary is
-- a fixed prefix plus random suffix so it never collides with PNG bytes.
local function newBoundary(): string
	return string.format("----PixelForgeBoundary%X%X", os.time(), math.random(0, 0xFFFFFFFF))
end

local function buildMultipart(boundary: string, metaJson: string, pngBytes: string): string
	local CRLF = "\r\n"
	return table.concat({
		"--", boundary, CRLF,
		"Content-Disposition: form-data; name=\"request\"", CRLF,
		"Content-Type: application/json", CRLF, CRLF,
		metaJson, CRLF,
		"--", boundary, CRLF,
		"Content-Disposition: form-data; name=\"fileContent\"; filename=\"icon.png\"", CRLF,
		"Content-Type: image/png", CRLF, CRLF,
		pngBytes, CRLF,
		"--", boundary, "--", CRLF,
	})
end

-- HttpService:RequestAsync errors come back as raw Roblox strings like
-- "HttpError: DnsResolve" or "HttpService request timed out". Those are
-- accurate but unhelpful to a buyer who doesn't know what either means;
-- translate the common cases into something actionable.
local function translateNetworkError(raw: any, usingCustomProxy: boolean): string
	local s = tostring(raw)
	if string.find(s, "DnsResolve", 1, true)
		or string.find(s, "ConnectFail", 1, true)
		or string.find(s, "InvalidUrl", 1, true)
	then
		if usingCustomProxy then
			return "Can't reach your custom worker. Check the Worker URL in Upload settings; the worker may not be deployed yet."
		end
		return "Can't reach the PixelForge upload proxy. Open Upload settings and switch the proxy mode to Custom (then deploy your own worker via Show proxy script)."
	end
	if string.find(s, "imedout", 1, true) or string.find(s, "imeout", 1, true) then
		return "Upload proxy timed out. Try again in a moment."
	end
	if string.find(s, "HttpPermissionDenied", 1, true)
		or string.find(s, "not allowed to access", 1, true)
	then
		return "Studio refused the HTTP request. Open Upload settings, try again, and approve the permission prompt when Studio asks."
	end
	return "Upload proxy error: " .. s
end

-- Best-effort: turn whatever the API returned (string, table, nested) into a
-- one-line message we can show in the status bar. Pulls the literal API
-- message when present, then adds a short hint based on the status code so
-- the user knows whether to look at their key, their worker, or our proxy.
local function extractErrorMessage(body: any, statusCode: number?, statusMessage: string?): string
	local hint: string? = nil
	if statusCode == 401 or statusCode == 403 then
		hint = "API key rejected. Check it has asset:write permission and the creator id matches the key's scope."
	elseif statusCode == 404 then
		hint = "Proxy returned 404. Make sure your worker.js matches the one in \"Show proxy script\"."
	elseif statusCode == 413 then
		hint = "Icon is too large for Roblox to accept (Decal limit is 8000x8000)."
	elseif statusCode == 429 then
		hint = "Rate-limited by Roblox. Wait a minute and try again."
	elseif statusCode and statusCode >= 500 then
		hint = "Upstream Roblox error; try again shortly."
	end

	local detail: string? = nil
	if type(body) == "string" and body ~= "" then
		local ok, decoded = pcall(HttpService.JSONDecode, HttpService, body)
		if ok and type(decoded) == "table" then
			if type(decoded.message) == "string" then
				detail = decoded.message
			elseif type(decoded.error) == "table" and type(decoded.error.message) == "string" then
				detail = decoded.error.message
			end
		end
		if not detail then
			detail = if #body > 160 then string.sub(body, 1, 160) .. "..." else body
		end
	end

	local code = string.format("HTTP %s", tostring(statusCode or "?"))
	if detail and hint then return code .. ": " .. hint .. " (" .. detail .. ")" end
	if hint then return code .. ": " .. hint end
	if detail then return code .. ": " .. detail end
	return code .. " " .. tostring(statusMessage or "")
end

-- Open Cloud's Asset upload returns the Decal's asset id. Buyers actually
-- want the underlying Image id so they can paste it into ImageLabel.Image
-- (ImageButton.Image, etc.) without relying on Roblox's flaky Decal-to-
-- Image auto-resolution in Studio. InsertService:LoadAsset(decalId) gives
-- us a Model containing a Decal whose Texture property is the Image
-- content-id, from which we parse the numeric Image asset id. Yields,
-- network-dependent, wrapped in pcall so a failure just falls through to
-- "user keeps the Decal id" rather than blocking the upload UX.
-- Walks an Instance + its descendants for any image-bearing class (Decal,
-- Texture, ImageLabel, ImageButton) and pulls the numeric asset id out of
-- whatever content property it carries. LoadAsset behaviour for non-Model
-- assets isn't perfectly documented; covering several classes here is the
-- defensive move.
-- Decal.Texture comes back from LoadAsset as the LEGACY
-- "http://www.roblox.com/asset/?id=<id>" URL, not "rbxassetid://<id>" as one
-- might assume. Match both so we work regardless of which form Roblox
-- decides to ship a given asset in.
local function extractAssetIdFromContent(content: string?): string?
	if not content or content == "" then return nil end
	return content:match("rbxassetid://(%d+)") or content:match("[?&]id=(%d+)")
end

local function scanForImageId(root: Instance): string?
	local function check(inst: Instance): string?
		if inst:IsA("Decal") or inst:IsA("Texture") then
			return extractAssetIdFromContent(inst.Texture)
		elseif inst:IsA("ImageLabel") or inst:IsA("ImageButton") then
			return extractAssetIdFromContent(inst.Image)
		end
		return nil
	end
	local found = check(root)
	if found then return found end
	for _, desc in root:GetDescendants() do
		found = check(desc)
		if found then return found end
	end
	return nil
end

-- Retry schedule for LoadAsset. The asset is created on the Roblox side
-- the moment Open Cloud's operation completes, but indexing + permission
-- propagation can lag by a few seconds. Total worst-case wait is ~17 s
-- which is added to the upload's visible "Uploading..." window.
local LOAD_ASSET_DELAYS = { 0, 2, 5, 10 }

local function dumpContainerStructure(decalId: string, container: Instance)
	warn(("[PixelForge] Dump of LoadAsset(%s) container '%s' (%s):"):format(decalId, container.Name, container.ClassName))
	local function dumpProps(inst: Instance, indent: string)
		local props: { string } = {}
		for _, name in { "Texture", "Image", "ImageContent", "TextureContent", "TextureId" } do
			local okp, v = pcall(function() return (inst :: any)[name] end)
			if okp and v ~= nil and tostring(v) ~= "" then
				table.insert(props, name .. "=" .. tostring(v))
			end
		end
		if #props > 0 then
			warn(indent .. "  props: " .. table.concat(props, ", "))
		end
	end
	dumpProps(container, "")
	for _, desc in container:GetDescendants() do
		warn(("  %s '%s' at %s"):format(desc.ClassName, desc.Name, desc:GetFullName()))
		dumpProps(desc, "  ")
	end
end

local function resolveDecalToImage(decalId: string): string?
	local idNum = tonumber(decalId)
	if not idNum then
		warn("[PixelForge] resolveDecalToImage: not numeric: " .. tostring(decalId))
		return nil
	end
	local lastErr: any = nil
	local lastContainer: Instance? = nil
	for attempt, delay in LOAD_ASSET_DELAYS do
		if delay > 0 then task.wait(delay) end
		local ok, container = pcall(function()
			return InsertService:LoadAsset(idNum)
		end)
		if not ok then
			lastErr = container
		elseif typeof(container) ~= "Instance" then
			lastErr = "LoadAsset returned " .. typeof(container)
		else
			local imageId = scanForImageId(container)
			if imageId then
				pcall(function() container:Destroy() end)
				if attempt > 1 then
					print(("[PixelForge] LoadAsset(%s) resolved on attempt %d"):format(decalId, attempt))
				end
				return imageId
			end
			lastErr = "scan found no asset id"
			-- Hold the last container so we can dump its shape after the loop,
			-- since the dump tells us what class/property to look at next.
			if lastContainer then pcall(function() lastContainer:Destroy() end) end
			lastContainer = container
		end
		warn(("[PixelForge] LoadAsset(%s) attempt %d/%d failed: %s"):format(decalId, attempt, #LOAD_ASSET_DELAYS, tostring(lastErr)))
	end
	if lastContainer then
		dumpContainerStructure(decalId, lastContainer)
		pcall(function() lastContainer:Destroy() end)
	end
	return nil
end

-- Used by both POST and GET response parsing: an Operation object with
-- response.assetId is the success terminal state.
local function readAssetIdFromOperation(op: any): (string?, string?)
	if type(op) ~= "table" then return nil, nil end
	if op.done == true then
		if type(op.error) == "table" and type(op.error.message) == "string" then
			return nil, op.error.message
		end
		if type(op.response) == "table" then
			local r = op.response
			if r.assetId ~= nil then return tostring(r.assetId), nil end
		end
	end
	return nil, nil
end

local function operationId(op: any): string?
	if type(op) ~= "table" then return nil end
	local p = op.path
	if type(p) ~= "string" then return nil end
	-- path = "operations/<id>"
	local id = string.match(p, "operations/(.+)$")
	return id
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
		if type(raw.proxyUrl) == "string" then
			current.proxyUrl = normalizeProxyUrl(raw.proxyUrl)
		end
	end

	local function save()
		pcall(function()
			plugin:SetSetting(settingKey, {
				apiKey = current.apiKey,
				creatorType = current.creatorType,
				creatorId = current.creatorId,
				proxyUrl = current.proxyUrl,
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
			proxyUrl = current.proxyUrl,
		}
	end

	function api.setConfig(cfg: Config)
		current.apiKey = cfg.apiKey or ""
		current.creatorType = (cfg.creatorType == "group") and "group" or "user"
		current.creatorId = cfg.creatorId or ""
		current.proxyUrl = normalizeProxyUrl(cfg.proxyUrl or "")
		save()
	end

	-- The effective proxy URL the next upload will hit: either the user's
	-- saved custom worker or the bundled default. Always non-empty.
	function api.getEffectiveProxyUrl(): string
		if current.proxyUrl ~= "" then return current.proxyUrl end
		return DEFAULT_PROXY_URL
	end

	-- True iff the user has explicitly set a custom proxy URL (i.e. they
	-- self-host instead of using the PixelForge default). The Upload settings
	-- dialog uses this to pick the initial state of the proxy-mode cycle.
	function api.isUsingCustomProxy(): boolean
		return current.proxyUrl ~= ""
	end

	-- ProxyUrl no longer gates configuration: a sensible default ships with
	-- the plugin, so the only fields a buyer MUST fill are the API key and
	-- the numeric creator id. Custom proxy is purely an opt-in override.
	function api.isConfigured(): boolean
		if current.apiKey == "" then return false end
		if current.creatorId == "" then return false end
		if not tonumber(current.creatorId) then return false end
		return true
	end

	-- Resolve the Decal id returned by Open Cloud to the underlying Image id.
	-- On success returns (true, imageId, decalId); on failure (true, decalId,
	-- decalId) so the caller still has a usable handle. Wrapped here so both
	-- the "operation already done" and the "poll until done" paths funnel
	-- through one resolver.
	local function successWithResolvedId(decalId: string): (boolean, string, string)
		local imageId = resolveDecalToImage(decalId)
		if imageId and imageId ~= "" then
			return true, imageId, decalId
		end
		return true, decalId, decalId
	end

	-- The actual upload. `pngBytes` is a binary string (PNG file contents);
	-- caller is responsible for encoding the EditableImage buffer. Returns
	-- (true, imageAssetId, decalAssetId) on success or (false, errorMessage)
	-- on failure. The two-id success shape exists because Open Cloud uploads
	-- the PNG as a Decal asset, but buyers actually want the underlying
	-- Image id to plug into ImageLabel.Image; the Decal id is exposed
	-- separately so users can grab it from the Library kebab if they need
	-- the wrapper for a Decal Instance.
	function api.upload(pngBytes: string, opts: { name: string?, description: string? }): (boolean, string, string?)
		if not api.isConfigured() then
			return false, "Open Cloud not configured. Open Upload settings and paste your API key and creator id."
		end
		local proxy = api.getEffectiveProxyUrl()

		local creatorIdNum = tonumber(current.creatorId)
		if not creatorIdNum then
			return false, "Creator ID must be numeric."
		end

		local creationContext: any
		if current.creatorType == "group" then
			creationContext = { creator = { groupId = creatorIdNum } }
		else
			creationContext = { creator = { userId = creatorIdNum } }
		end

		local meta = {
			assetType = "Decal",
			displayName = opts.name or "Icon",
			description = opts.description or "",
			creationContext = creationContext,
		}
		local metaJson = HttpService:JSONEncode(meta)

		local boundary = newBoundary()
		local body = buildMultipart(boundary, metaJson, pngBytes)

		local request = {
			Url = proxy .. PATH_CREATE,
			Method = "POST",
			Headers = {
				["x-api-key"] = current.apiKey,
				["Content-Type"] = "multipart/form-data; boundary=" .. boundary,
			},
			Body = body,
		}

		local ok, response = pcall(function()
			return HttpService:RequestAsync(request)
		end)
		if not ok then
			return false, translateNetworkError(response, api.isUsingCustomProxy())
		end
		if not response.Success then
			return false, extractErrorMessage(response.Body, response.StatusCode, response.StatusMessage)
		end

		-- Initial response is an Operation; rarely it might already be done.
		local decoded: any
		do
			local okDec, dec = pcall(HttpService.JSONDecode, HttpService, response.Body)
			if not okDec or type(dec) ~= "table" then
				return false, "Unexpected response shape from /assets POST."
			end
			decoded = dec
		end

		local assetId, opError = readAssetIdFromOperation(decoded)
		if assetId then return successWithResolvedId(assetId) end
		if opError then return false, "Asset rejected: " .. opError end

		local opId = operationId(decoded)
		if not opId then
			return false, "POST succeeded but no operation id was returned."
		end

		-- Poll until done. Each iteration waits POLL_INTERVAL so we don't hammer
		-- the API. Capped at POLL_TIMEOUT seconds: moderation can stretch, but
		-- the user shouldn't be left staring at the Upload button forever.
		local elapsed = 0
		while elapsed < POLL_TIMEOUT do
			task.wait(POLL_INTERVAL)
			elapsed = elapsed + POLL_INTERVAL

			local pollReq = {
				Url = proxy .. PATH_OPERATION .. opId,
				Method = "GET",
				Headers = { ["x-api-key"] = current.apiKey },
			}
			local okPoll, pollResp = pcall(function()
				return HttpService:RequestAsync(pollReq)
			end)
			if not okPoll then
				return false, translateNetworkError(pollResp, api.isUsingCustomProxy())
			end
			if not pollResp.Success then
				return false, "While polling: " .. extractErrorMessage(pollResp.Body, pollResp.StatusCode, pollResp.StatusMessage)
			end
			local okDec, dec = pcall(HttpService.JSONDecode, HttpService, pollResp.Body)
			if not okDec or type(dec) ~= "table" then
				return false, "Unexpected response shape from /operations GET."
			end
			local pollId, pollErr = readAssetIdFromOperation(dec)
			if pollId then return successWithResolvedId(pollId) end
			if pollErr then return false, "Asset rejected: " .. pollErr end
		end

		return false, "Timed out waiting for the asset to finish processing."
	end

	return api
end

return OpenCloud
