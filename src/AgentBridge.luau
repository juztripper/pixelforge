--!nocheck
-- AgentBridge: the plugin side of the Uploader's agent bridge (localhost only,
-- like every other PixelForge request).
--
-- A plugin cannot receive connections, so while agent access is on it keeps
-- ONE long-poll open (POST /agent/poll, held up to ~10 s by the Uploader).
-- Each response may carry commands (run concurrently, results POSTed to
-- /agent/result), cancellations, and Studio's view of approvals, permissions
-- and activity. Nothing here interprets a command; AgentTools does.
-- Idle cost: about six small localhost requests a minute.
--
-- AgentBridge.create(deps) -> { start, stop, isRunning, status, studioAction }
-- deps: {
--   onCommand(command, ctx) -> (result, images?)  -- may raise error(message, 0)
--     ctx: { progress(text), cancelled() -> boolean }
--     images: { { rgba = string, w, h, label? } }
--   onState(state), onStatus(status, detail)
-- }
-- status: "off" | "connecting" | "connected" | "offline" | "conflict" | "outdated"

local HttpService = game:GetService("HttpService")

local Uploader = require(script.Parent.Uploader)

local AgentBridge = {}

local MAX_BACKOFF = 15
local CONFLICT_RETRY = 10
local PROGRESS_INTERVAL = 0.4

function AgentBridge.create(deps)
	local running = false
	local generation = 0
	local session = ""
	local stateVersion = 0
	local status, statusDetail = "off", nil
	local cancelled = {}

	local function setStatus(next: string, detail: string?)
		if status == next and statusDetail == detail then return end
		status, statusDetail = next, detail
		pcall(deps.onStatus, next, detail)
	end

	local function request(path: string, body: string?, headers: { [string]: string }?)
		local h = headers or {}
		h["x-pf-agent"] = "1"
		-- Header values must not be empty in Studio; no header = new session.
		if session ~= "" then h["x-pf-session"] = session end
		return pcall(function()
			return HttpService:RequestAsync({
				Url = Uploader.BASE_URL .. path,
				Method = "POST",
				Headers = h,
				Body = body or "",
			})
		end)
	end

	local function postJson(path: string, value: any, headers)
		local okEncode, body = pcall(HttpService.JSONEncode, HttpService, value)
		if not okEncode then return false, body end
		local h = headers or {}
		h["Content-Type"] = "application/json"
		return request(path, body, h)
	end

	-- One line of JSON, then the raw RGBA of every image in order.
	local function postResult(id: string, ok: boolean, value: any, images: { any }?)
		local meta = { ok = ok }
		local blobs = {}
		if ok then
			meta.result = value
			if images and #images > 0 then
				meta.images = table.create(#images)
				for i, img in images do
					meta.images[i] = { w = img.w, h = img.h, label = img.label }
					blobs[i] = img.rgba
				end
			end
		else
			meta.error = tostring(value)
		end
		local okEncode, head = pcall(HttpService.JSONEncode, HttpService, meta)
		if not okEncode then
			head = HttpService:JSONEncode({ ok = false, error = "PixelForge could not encode the result: " .. tostring(head) })
			blobs = {}
		end
		local headers = { ["x-pf-id"] = id, ["Content-Type"] = "application/octet-stream" }
		local body = head .. "\n" .. table.concat(blobs)
		-- Retry only connections that never landed (same rule as uploads).
		for attempt = 1, 3 do
			local okRequest, resp = request("/agent/result", body, headers)
			if okRequest then return resp.Success end
			if not string.find(tostring(resp), "Connect", 1, true) then return false end
			task.wait(attempt * 0.5)
		end
		return false
	end

	local function runCommand(command)
		if type(command) ~= "table" or type(command.id) ~= "string" or type(command.tool) ~= "string" then return end
		local id = command.id
		local lastProgress = 0
		local ctx = {
			progress = function(text: string)
				local now = os.clock()
				if now - lastProgress < PROGRESS_INTERVAL then return end
				lastProgress = now
				task.spawn(postJson, "/agent/progress", { text = text }, { ["x-pf-id"] = id })
			end,
			cancelled = function(): boolean
				return cancelled[id] == true or not running
			end,
		}
		local ok, result, images = pcall(deps.onCommand, command, ctx)
		cancelled[id] = nil
		if not running then return end
		postResult(id, ok, result, images)
	end

	local function handleResponse(body: string)
		local okDecode, dec = pcall(HttpService.JSONDecode, HttpService, body)
		if not okDecode or type(dec) ~= "table" then return end
		if type(dec.session) == "string" then session = dec.session end
		if dec.closed then
			-- The Uploader dropped this session (closing, or Studio replaced):
			-- the next poll reconnects with a fresh one.
			session = ""
			stateVersion = 0
			return
		end
		setStatus("connected")
		if type(dec.state) == "table" then
			stateVersion = tonumber(dec.state.version) or stateVersion
			pcall(deps.onState, dec.state)
		end
		if type(dec.cancel) == "table" then
			for _, id in dec.cancel do
				cancelled[tostring(id)] = true
			end
		end
		if type(dec.commands) == "table" then
			for _, command in dec.commands do
				task.spawn(runCommand, command)
			end
		end
	end

	local function loop(myGeneration: number)
		local backoff = 1
		while running and generation == myGeneration do
			local ok, resp = request("/agent/poll", "", { ["x-pf-state"] = tostring(stateVersion) })
			if not running or generation ~= myGeneration then break end
			if not ok then
				setStatus("offline", Uploader.networkError(resp))
				task.wait(backoff)
				backoff = math.min(backoff * 2, MAX_BACKOFF)
			elseif resp.StatusCode == 409 then
				local okDecode, dec = pcall(HttpService.JSONDecode, HttpService, resp.Body)
				session = ""
				stateVersion = 0
				setStatus("conflict", if okDecode and type(dec) == "table" and type(dec.error) == "string"
					then dec.error else "Another Studio window is using the agent bridge.")
				task.wait(CONFLICT_RETRY)
			elseif resp.StatusCode == 404 then
				setStatus("outdated", "This Uploader is too old for agents. Close it and run: " .. Uploader.UPDATE_COMMAND)
				task.wait(MAX_BACKOFF)
			elseif not resp.Success then
				setStatus("offline", "The Uploader answered HTTP " .. tostring(resp.StatusCode) .. ".")
				task.wait(backoff)
				backoff = math.min(backoff * 2, MAX_BACKOFF)
			else
				backoff = 1
				handleResponse(resp.Body)
			end
		end
	end

	local api = {}

	function api.start()
		if running then return end
		running = true
		generation += 1
		setStatus("connecting")
		task.spawn(loop, generation)
	end

	function api.stop()
		if not running then return end
		running = false
		generation += 1
		if session ~= "" then
			task.spawn(postJson, "/agent/studio", { action = "bye" })
		end
		session = ""
		stateVersion = 0
		table.clear(cancelled)
		setStatus("off")
	end

	function api.isRunning(): boolean
		return running
	end

	function api.status(): (string, string?)
		return status, statusDetail
	end

	-- Approve/deny, change a permission, stop work. Only this Studio session
	-- may do these; the Uploader confirms through the next state update.
	function api.studioAction(body: { [string]: any })
		if not running or session == "" then return false end
		task.spawn(postJson, "/agent/studio", body)
		return true
	end

	return api
end

return AgentBridge
