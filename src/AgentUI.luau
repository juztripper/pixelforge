--!nocheck
-- AgentUI: the "PixelForge - Agent" dock. One place to turn agent access on,
-- answer approvals, see what the agent is doing (and stop it), choose what
-- agents may do, and learn how to connect an AI tool. Everything shown comes
-- from the Uploader (permissions live there, so the dashboard and Studio
-- always agree); this module only renders and forwards clicks.
--
-- AgentUI.create(deps) -> { build, setStatus(status, detail), setState(state), setWorking(id, text?) }
-- deps: { widget, ui (UI module), bridge (AgentBridge), getEnabled(), setEnabled(on),
--         runCommand, onNewApproval() }

local Theme = require(script.Parent.Theme)

local AgentUI = {}

local MODES = { "Allow", "Ask", "Block" }
local PILL = {
	off = { "dim", "Off" },
	connecting = { "info", "Connecting…" },
	connected = { "success", "Connected" },
	offline = { "warning", "Uploader not running" },
	conflict = { "warning", "Busy in another Studio" },
	outdated = { "warning", "Update the Uploader" },
}

function AgentUI.create(deps)
	local widget = deps.widget
	local ui = deps.ui
	local bridge = deps.bridge

	local built = false
	local current = { status = "off", detail = nil, state = nil }
	local working = {} -- command id -> latest progress text
	local seenApprovals = {}
	local refs = {}
	local api = {}

	local function label(text: string, parent: Instance, opts)
		opts = opts or {}
		opts.wrap = opts.wrap ~= false
		opts.autoHeight = opts.wrap
		return ui.makeLabel(text, parent, opts)
	end

	-- A read-only command line with a Copy button (setclipboard is unreliable
	-- in plugins: fall back to selecting the text, like the Uploader dialog).
	local function commandRow(text: string, parent: Instance, order: number)
		local row = Instance.new("Frame")
		row.BackgroundTransparency = 1
		row.Size = UDim2.new(1, 0, 0, 26)
		row.LayoutOrder = order
		row.Parent = parent
		local box = ui.makeTextBox(text, row, { fullWidth = true, height = 26, textSize = 12 })
		box.Size = UDim2.new(1, -84, 0, 26)
		box.FocusLost:Connect(function() box.Text = text end)
		local button = ui.makeButton("Copy", row, { width = 78, height = 26, size = 12 })
		button.AnchorPoint = Vector2.new(1, 0)
		button.Position = UDim2.new(1, 0, 0, 0)
		local token = 0
		button.MouseButton1Click:Connect(function()
			box:CaptureFocus()
			box.CursorPosition = #box.Text + 1
			box.SelectionStart = 1
			local copied = setclipboard ~= nil and pcall(setclipboard, text)
			button.Text = if copied then "Copied ✓" else ui.shortcut("C")
			token += 1
			local mine = token
			task.delay(1.5, function()
				if mine == token then button.Text = "Copy" end
			end)
		end)
		return row
	end

	local function clearList(frame: Instance)
		for _, child in frame:GetChildren() do
			if child:IsA("GuiObject") then child:Destroy() end
		end
	end

	-- ---------------------------------------------------------------------
	-- Painters (no-ops until built; build() paints everything once)

	local function paintStatus()
		if not built then return end
		local pill = PILL[current.status] or PILL.off
		refs.pill.setState(pill[1], pill[2])
		local detail = current.detail
		if current.status == "connected" then
			local clients = (current.state and current.state.clients) or {}
			if #clients == 0 then
				detail = "Ready. No AI tool has called PixelForge yet: see Connect your AI tool below."
			else
				local names = {}
				for _, c in clients do table.insert(names, string.format("%s (%d calls)", tostring(c.name), tonumber(c.calls) or 0)) end
				detail = "Agents: " .. table.concat(names, ", ")
			end
		elseif current.status == "off" then
			detail = "Agents can't reach PixelForge while this is off."
		elseif current.status == "offline" then
			detail = "Start the PixelForge Uploader on this computer (step 1 below). " .. (detail or "")
		end
		refs.detail.Text = detail or ""
		refs.detail.Visible = refs.detail.Text ~= ""
		refs.toggle.setValue(deps.getEnabled(), false)
		if refs.setup and current.status ~= "connected" and refs.setup.isCollapsed and refs.setup.isCollapsed() then
			refs.setup.setCollapsed(false)
		end
	end

	local function paintApprovals()
		if not built then return end
		local approvals = (current.state and current.state.approvals) or {}
		clearList(refs.approvals.content)
		refs.approvals.frame.Visible = #approvals > 0
		for i, approval in approvals do
			local who = label(tostring(approval.client) .. " wants to:", refs.approvals.content, { size = 12, role = "subText" })
			who.LayoutOrder = i * 10
			local what = label(tostring(approval.summary), refs.approvals.content, { size = 14, weight = Enum.FontWeight.SemiBold })
			what.LayoutOrder = i * 10 + 1
			local row = Instance.new("Frame")
			row.BackgroundTransparency = 1
			row.Size = UDim2.new(1, 0, 0, 28)
			row.LayoutOrder = i * 10 + 2
			row.Parent = refs.approvals.content
			ui.hlist(row, 6)
			local choices = {
				{ "Allow once", "once", "primary", 96 },
				{ "Allow this session", "session", "default", 136 },
				{ "Deny", "deny", "danger", 64 },
			}
			for order, choice in choices do
				local button = ui.makeButton(choice[1], row, { variant = choice[3], width = choice[4], height = 28, size = 12 })
				button.LayoutOrder = order
				button.MouseButton1Click:Connect(function()
					if bridge.studioAction({ action = "decide", id = approval.id, decision = choice[2] }) then
						row.Visible = false
						who.Text = "Answered: " .. choice[1]
					end
				end)
			end
		end
	end

	local function paintWorking()
		if not built then return end
		local text = nil
		for _, t in working do text = t end
		refs.working.frame.Visible = text ~= nil
		refs.workingLabel.Text = text or ""
	end

	local function paintPermissions()
		if not built then return end
		local st = current.state
		local categories = (st and st.categories) or {}
		local signature = ""
		for _, c in categories do signature ..= tostring(c.id) .. ";" end
		if signature ~= refs.permissionSignature then
			refs.permissionSignature = signature
			clearList(refs.permissions.content)
			refs.segments = {}
			for i, category in categories do
				local title = label(tostring(category.label), refs.permissions.content, { size = 13, weight = Enum.FontWeight.SemiBold })
				title.LayoutOrder = i * 10
				local detail = label(tostring(category.detail), refs.permissions.content, { size = 11, role = "dimText" })
				detail.LayoutOrder = i * 10 + 1
				local id = category.id
				local segment
				segment = ui.makeSegmented(refs.permissions.content, {
					options = MODES,
					default = "Ask",
					height = 22,
					onChange = function(value)
						local mode = string.lower(value)
						if not bridge.studioAction({ action = "permission", category = id, mode = mode }) then
							local previous = st and st.permissions and st.permissions[id]
							if previous then segment.setValue(string.upper(string.sub(previous, 1, 1)) .. string.sub(previous, 2), false) end
						end
					end,
				})
				segment.frame.LayoutOrder = i * 10 + 2
				refs.segments[id] = segment
			end
			local reset = ui.makeButton("Reset to recommended", refs.permissions.content, { variant = "ghost", height = 22, size = 12 })
			reset.LayoutOrder = 10000
			reset.MouseButton1Click:Connect(function() bridge.studioAction({ action = "resetPermissions" }) end)
		end
		local perms = (st and st.permissions) or {}
		local grants = {}
		for _, g in (st and st.grants) or {} do grants[g] = true end
		for id, segment in refs.segments or {} do
			local mode = perms[id]
			if type(mode) == "string" then
				segment.setValue(string.upper(string.sub(mode, 1, 1)) .. string.sub(mode, 2), false)
			end
		end
		refs.permissions.frame.Visible = #categories > 0
		local granted = {}
		for _, category in categories do
			if grants[category.id] then table.insert(granted, category.label) end
		end
		refs.grantNote.Text = if #granted > 0 then "Allowed for this session: " .. table.concat(granted, ", ") .. "." else ""
		refs.grantNote.Visible = #granted > 0
	end

	local function paintActivity()
		if not built then return end
		local activity = (current.state and current.state.activity) or {}
		clearList(refs.activity.content)
		refs.activity.frame.Visible = #activity > 0
		local first = math.max(1, #activity - 7)
		for i = #activity, first, -1 do
			local entry = activity[i]
			local role = if entry.kind == "error" then "errorText" elseif entry.kind == "warn" then "warningText"
				elseif entry.kind == "ok" then "successText" else "subText"
			local line = label(tostring(entry.text), refs.activity.content, { size = 12, role = role })
			line.LayoutOrder = #activity - i
		end
	end

	local function paintAll()
		paintStatus()
		paintApprovals()
		paintWorking()
		paintPermissions()
		paintActivity()
	end

	-- ---------------------------------------------------------------------

	function api.build()
		if built then return end
		built = true

		local root = Instance.new("Frame")
		root.BorderSizePixel = 0
		root.Size = UDim2.fromScale(1, 1)
		Theme.mark(root, "mainBg")
		root.Parent = widget
		ui.registerScaleRoot(root)
		Theme.addRoot(root)

		local scroll = Instance.new("ScrollingFrame")
		scroll.BackgroundTransparency = 1
		scroll.BorderSizePixel = 0
		scroll.Size = UDim2.fromScale(1, 1)
		scroll.CanvasSize = UDim2.new()
		scroll.AutomaticCanvasSize = Enum.AutomaticSize.Y
		scroll.ScrollBarThickness = 6
		scroll.ScrollingDirection = Enum.ScrollingDirection.Y
		ui.onTheme(scroll, function() scroll.ScrollBarImageColor3 = Theme.get().separator end)
		scroll.Parent = root
		ui.padding(scroll, 12, 12, 14, 16)
		ui.vlist(scroll, 10)

		local head = Instance.new("Frame")
		head.BackgroundTransparency = 1
		head.Size = UDim2.new(1, 0, 0, 24)
		head.LayoutOrder = 1
		head.Parent = scroll
		local title = ui.makeLabel("AI agents", head, { size = 16, weight = Enum.FontWeight.Bold, height = 24 })
		title.Size = UDim2.new(1, -170, 1, 0)
		refs.pill = ui.makePill(head)
		refs.pill.label.AnchorPoint = Vector2.new(1, 0.5)
		refs.pill.label.Position = UDim2.new(1, 0, 0.5, 0)

		local intro = label("Let Claude Code, Cursor, Codex or any MCP tool drive PixelForge: find your models, compare angles and effects, then save or upload whole sets. It all runs on this computer through the PixelForge Uploader, within the limits you choose below.", scroll, { size = 12, role = "subText" })
		intro.LayoutOrder = 2

		refs.toggle = ui.makeCheckbox(scroll, {
			label = "Let AI agents use PixelForge",
			default = deps.getEnabled(),
			onChange = function(on) deps.setEnabled(on) end,
		})
		refs.toggle.frame.LayoutOrder = 3

		refs.detail = label("", scroll, { size = 12, role = "subText" })
		refs.detail.LayoutOrder = 4

		refs.approvals = ui.makePanel(scroll, { title = "Waiting for your OK", order = 5 })
		refs.working = ui.makePanel(scroll, { title = "Working now", order = 6 })
		refs.workingLabel = label("", refs.working.content, { size = 12 })
		refs.workingLabel.LayoutOrder = 1
		local stop = ui.makeButton("Stop agent work", refs.working.content, { variant = "danger", height = 26, size = 12 })
		stop.LayoutOrder = 2
		stop.MouseButton1Click:Connect(function() bridge.studioAction({ action = "stop" }) end)

		refs.permissions = ui.makePanel(scroll, { title = "What agents may do", order = 7, gap = 4 })
		refs.grantNote = label("", scroll, { size = 11, role = "dimText" })
		refs.grantNote.LayoutOrder = 8

		refs.activity = ui.makePanel(scroll, { title = "Recent", order = 9, gap = 3 })

		local setup = ui.makePanel(scroll, { title = "Connect your AI tool", order = 10, collapsible = true, startCollapsed = deps.getEnabled() })
		refs.setup = setup
		local c = setup.content
		label("1. Start the PixelForge Uploader on this computer (it needs Node.js):", c, { size = 12 }).LayoutOrder = 1
		commandRow(deps.runCommand, c, 2)
		label("2. Connect your AI tools. Run this once in a terminal: it finds Claude Code, Cursor and Codex on this computer and adds PixelForge's tools and its icon-making skill to each. Then restart them:", c, { size = 12 }).LayoutOrder = 3
		commandRow(deps.runCommand .. " setup", c, 4)
		label("Another MCP tool? \"" .. deps.runCommand .. " setup --print\" shows the settings to add by hand.", c, { size = 12, role = "subText" }).LayoutOrder = 6
		label("3. Turn on \"Let AI agents use PixelForge\" above, then ask your agent, for example: \"Make shop icons for every pet in ReplicatedStorage/Pets, check them, and upload them.\"", c, { size = 12 }).LayoutOrder = 7

		paintAll()
	end

	function api.setStatus(status: string, detail: string?)
		current.status = status
		current.detail = detail
		paintStatus()
	end

	function api.setState(state)
		current.state = state
		local fresh = false
		for _, approval in state.approvals or {} do
			if not seenApprovals[approval.id] then
				seenApprovals[approval.id] = true
				fresh = true
			end
		end
		if fresh and deps.onNewApproval then pcall(deps.onNewApproval) end
		paintAll()
	end

	function api.setWorking(id: string, text: string?)
		working[id] = text
		paintWorking()
	end

	return api
end

return AgentUI
