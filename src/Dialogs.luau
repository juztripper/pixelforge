--!nocheck
-- Standalone modal dialogs (welcome, capture warning, playtest notice,
-- changelog, about, uploader setup). Each one builds its own floating
-- DockWidgetPluginGui, so they share no state with the main widget.
--
-- v2 restyle: every color comes from Theme roles / live tokens (no hardcoded
-- RGB), so dialogs follow Studio's dark AND light themes. `ui` is the v2 kit
-- (the UI module or a UI.bind result — dialogs only use unbound components).

local Theme = require(script.Parent.Theme)
local Uploader = require(script.Parent.Uploader)

local Dialogs = {}

-- Studio owns DockWidgetPluginGui placement outside plugin settings. Dialogs
-- use fresh v2 ids so any pre-redesign floating size or position cannot be
-- restored over the redesigned layout. Do not change this during v2 releases:
-- users' v2 arrangements should persist after this one-time migration.
local WIDGET_ID_SUFFIX = "V2"
local function widgetId(name: string): string
	return name .. WIDGET_ID_SUFFIX
end

-- A DockWidgetPluginGui id must be created ONCE per session. Calling
-- CreateDockWidgetPluginGui again for the same id is unreliable across Studio
-- versions (it can warn, or hand back a widget that refuses to re-show), which
-- made every dialog open only the FIRST time. So we create each id once, cache
-- it, and on every later open just reuse the cached widget. This mirrors how the
-- main / Library / Batch Export docks work (created once, reopened by toggling
-- Enabled), which open reliably every time.
--
-- On each open we also clear stale content and force Enabled = true: the user
-- may have closed the window with its X (which only sets Enabled = false and
-- leaves the previous content parented), so without this the reopened widget
-- would show nothing.
local guiCache: { [string]: DockWidgetPluginGui } = {}
local function openDialogGui(plugin, id: string, info): DockWidgetPluginGui
	local w = guiCache[id]
	if not w then
		w = plugin:CreateDockWidgetPluginGui(id, info)
		guiCache[id] = w
	end
	w:ClearAllChildren()
	w.Enabled = true
	return w
end

-- Terminal command that runs the PixelForge Uploader (published to npm;
-- needs Node.js). Shown in the helper dialog for the user to copy. Defined
-- once in Uploader.luau (RUN_COMMAND). The server's source is in helper/
local HELPER_RUN_COMMAND = Uploader.RUN_COMMAND

-- Shared dialog shell: floating widget pinned to content size (min == initial
-- is the closest thing to a resize lock the API offers), themed root frame
-- registered with Theme so a mid-open theme flip repaints the whole tree.
local function dialogShell(plugin, ui, id: string, title: string, w: number, h: number, gap: number?)
	local scale = ui.getUserScale()
	local scaledW = math.floor(w * scale + 0.5)
	local scaledH = math.floor(h * scale + 0.5)
	local info = DockWidgetPluginGuiInfo.new(
		Enum.InitialDockState.Float,
		true, true,
		scaledW, scaledH, scaledW, scaledH
	)
	local widget = openDialogGui(plugin, id, info)
	widget.Title = title
	widget.Name = id

	local bg = Instance.new("Frame")
	bg.BorderSizePixel = 0
	bg.Size = UDim2.fromScale(1, 1)
	Theme.mark(bg, "mainBg")
	bg.Parent = widget
	ui.registerScaleRoot(bg)
	Theme.addRoot(bg) -- weak-ref root; dropped when the next open clears children

	ui.padding(bg, 20, 16, 20, 16)
	local list = ui.vlist(bg, gap or 12)
	list.HorizontalAlignment = Enum.HorizontalAlignment.Center

	return widget, bg
end

-- Centered (or aligned) horizontal action row for dialog buttons.
local function buttonRow(ui, parent: Instance, order: number, align: Enum.HorizontalAlignment?): Frame
	local row = Instance.new("Frame")
	row.BackgroundTransparency = 1
	row.Size = UDim2.new(1, 0, 0, 32)
	row.LayoutOrder = order
	row.Parent = parent
	local l = ui.hlist(row, 10)
	l.HorizontalAlignment = align or Enum.HorizontalAlignment.Center
	return row
end

-- plugin: the plugin handle for CreateDockWidgetPluginGui / SetSetting.
-- captureWarningSetting: settings key flipped to true when the user clicks
-- "Capture now" — keeps the dialog from showing again next time.
-- onProceed: invoked after the dialog is dismissed via "Capture now".
local function showCaptureWarning(plugin, ui, captureWarningSetting: string, onProceed: () -> ())
	local w, bg = dialogShell(plugin, ui, widgetId("PixelForgeCaptureWarning"), "Before you capture", 480, 280)

	local title = ui.makeLabel("Heads up: the viewport is the photo", bg, {
		size = 18, weight = Enum.FontWeight.Bold,
		wrap = true, autoHeight = true, xAlign = Enum.TextXAlignment.Center,
	})
	title.LayoutOrder = 1

	local card = ui.makePanel(bg, { pad = 12, order = 2 })
	local head = ui.makeLabel("Anything visible lands in the icon", card.content, {
		weight = Enum.FontWeight.SemiBold, role = "warningText",
		wrap = true, autoHeight = true,
	})
	head.LayoutOrder = 1
	local body = ui.makeLabel(
		"Anything visible in the viewport when you press Capture lands in the icon — other plugin widgets, gizmos from other tools, Studio overlays."
			.. "\n\nPixelForge hides its own capture frame, controls, and your selection highlight automatically, but it can't touch other plugins or Studio chrome. Move or hide those first if they overlap the frame."
			.. "\n\nThis notice won't show again after you continue.",
		card.content, { wrap = true, autoHeight = true }
	)
	body.TextYAlignment = Enum.TextYAlignment.Top
	body.LayoutOrder = 2

	local row = buttonRow(ui, bg, 3)
	local cancelBtn = ui.makeButton("Cancel", row, { width = 110, height = 32 })
	cancelBtn.LayoutOrder = 1
	cancelBtn.MouseButton1Click:Connect(function()
		w.Enabled = false
	end)
	local proceedBtn = ui.makeButton("Capture now", row, { variant = "primary", width = 140, height = 32 })
	proceedBtn.LayoutOrder = 2
	proceedBtn.MouseButton1Click:Connect(function()
		pcall(function() plugin:SetSetting(captureWarningSetting, true) end)
		w.Enabled = false
		onProceed()
	end)
end

-- Shown when capture is attempted during a playtest. Roblox blocks reading the
-- rendered screen at runtime, so capture is editor-only. Pure guidance: explain
-- the limit and the workaround for runtime-only models. Re-shows on each blocked
-- attempt.
local function showPlaytestCapture(plugin, ui)
	local w, bg = dialogShell(plugin, ui, widgetId("PixelForgePlaytestCapture"), "Capture is unavailable during playtests", 480, 320)

	local title = ui.makeLabel("Capture works in the editor, not while playtesting", bg, {
		size = 18, weight = Enum.FontWeight.Bold,
		wrap = true, autoHeight = true, xAlign = Enum.TextXAlignment.Center,
	})
	title.LayoutOrder = 1

	local card = ui.makePanel(bg, { pad = 12, order = 2 })
	local body = ui.makeLabel(
		"Roblox does not let any tool read the screen while a game is running, so PixelForge can only capture in the editor (when you are not playtesting)."
			.. "\n\nTo make an icon of something that only appears when you play (a pet, a tool, an effect):"
			.. "\n\n1. Stop the playtest."
			.. "\n2. Find that model in your game files (often in ReplicatedStorage or ServerStorage)."
			.. "\n3. Drag a copy into the Workspace."
			.. "\n4. Select it and capture as usual."
			.. "\n\nTip: do not put the PixelForge file inside your game. Keep it installed as a plugin and use it from the editor.",
		card.content, { wrap = true, autoHeight = true }
	)
	body.TextYAlignment = Enum.TextYAlignment.Top

	local row = buttonRow(ui, bg, 3)
	local okBtn = ui.makeButton("Got it", row, { variant = "primary", width = 140, height = 32 })
	okBtn.MouseButton1Click:Connect(function()
		w.Enabled = false
	end)
end

-- First-run welcome teaching the v2 flow (select → frame in the viewport →
-- capture into the Studio dock). Caller passes `opts.onConfigureUpload` so the
-- optional Uploader button can open the settings dialog directly. The "show
-- only once" gating still lives in init.server.luau against PixelForge_WelcomeShown.
local function showWelcome(plugin, ui, opts: { onConfigureUpload: (() -> ())? }?)
	opts = opts or {}
	local w, bg = dialogShell(plugin, ui, widgetId("PixelForgeWelcome"), "Welcome to PixelForge", 490, 330)

	local title = ui.makeLabel("Create your first icon", bg, {
		size = 20, weight = Enum.FontWeight.Bold,
		wrap = true, autoHeight = true, xAlign = Enum.TextXAlignment.Center,
	})
	title.LayoutOrder = 1

	local subtitle = ui.makeLabel("Three steps, right in the viewport — no setup needed.", bg, {
		role = "subText", wrap = true, autoHeight = true, xAlign = Enum.TextXAlignment.Center,
	})
	subtitle.LayoutOrder = 2

	local card = ui.makePanel(bg, { pad = 12, gap = 10, order = 3 })
	local steps = {
		{
			"1 · Select a model",
			"Click any Model or Part in the 3D view or Explorer. A capture frame appears over the viewport, already framed on your selection.",
		},
		{
			"2 · Frame the shot",
			"Drag inside the frame to orbit, hold Shift while dragging to pan, scroll to zoom, and Ctrl/Cmd + scroll to change FOV. Drag the handles to resize the frame.",
		},
		{
			"3 · Capture",
			"Press Capture. The shot lands in the PixelForge Studio dock, where you edit effects and Save PNG or Upload to Roblox.",
		},
	}
	for i, step in steps do
		local sec = Instance.new("Frame")
		sec.BackgroundTransparency = 1
		sec.Size = UDim2.new(1, 0, 0, 0)
		sec.AutomaticSize = Enum.AutomaticSize.Y
		sec.LayoutOrder = i
		sec.Parent = card.content
		ui.vlist(sec, 2)

		local head = ui.makeLabel(step[1], sec, {
			weight = Enum.FontWeight.SemiBold, role = "linkText",
			wrap = true, autoHeight = true,
		})
		head.LayoutOrder = 1
		local body = ui.makeLabel(step[2], sec, { wrap = true, autoHeight = true })
		body.TextYAlignment = Enum.TextYAlignment.Top
		body.LayoutOrder = 2
	end

	local row = buttonRow(ui, bg, 4)
	local startBtn = ui.makeButton("Start creating", row, { variant = "primary", width = 150, height = 32 })
	startBtn.LayoutOrder = 1
	startBtn.MouseButton1Click:Connect(function()
		w.Enabled = false
	end)
	local setupBtn = ui.makeButton("Set up Uploader (optional)", row, { width = 210, height = 32 })
	setupBtn.LayoutOrder = 2
	setupBtn.MouseButton1Click:Connect(function()
		w.Enabled = false
		if opts.onConfigureUpload then
			opts.onConfigureUpload()
		end
	end)
end

-- Changelog dialog shown after a version bump (gated by the caller against the
-- plugin's LastSeenVersion setting — see init.server.luau). Entries are the
-- newest-first list returned by `Changelog.entriesSince(lastSeen)`; each one
-- has a version string, an optional date, and a list of human-readable bullets.
local function showChangelog(plugin, ui, entries, currentVersion: string)
	local w, bg = dialogShell(plugin, ui, widgetId("PixelForgeChangelog"), "What's new in PixelForge", 500, 325)

	local title = ui.makeLabel("What's new in PixelForge", bg, {
		size = 20, weight = Enum.FontWeight.Bold,
		wrap = true, autoHeight = true, xAlign = Enum.TextXAlignment.Center,
	})
	title.LayoutOrder = 1

	local subtitle = ui.makeLabel("Now on version " .. currentVersion, bg, {
		size = 12, role = "subText", wrap = true, autoHeight = true, xAlign = Enum.TextXAlignment.Center,
	})
	subtitle.LayoutOrder = 2

	-- Scrolling content area: long changelogs across multiple versions still
	-- fit, and very short ones don't pad awkwardly because the canvas grows to
	-- match its children.
	local scroller = Instance.new("ScrollingFrame")
	scroller.BorderSizePixel = 0
	-- Fill the space between the fixed header and footer. The 106px reserve is
	-- exactly title + subtitle + button + the list gaps; outer shell padding
	-- therefore remains balanced at 16px above and below.
	scroller.Size = UDim2.new(1, 0, 1, -106)
	scroller.CanvasSize = UDim2.new()
	scroller.AutomaticCanvasSize = Enum.AutomaticSize.Y
	scroller.ScrollBarThickness = 6
	scroller.LayoutOrder = 3
	Theme.mark(scroller, "sunkenBg")
	ui.onTheme(scroller, function()
		scroller.ScrollBarImageColor3 = Theme.get().dimText
	end)
	ui.corner(scroller, 3)
	ui.themedStroke(scroller, "border")
	scroller.Parent = bg
	ui.padding(scroller, 14, 12)
	ui.vlist(scroller, 14)

	for idx, entry in entries do
		local section = Instance.new("Frame")
		section.BackgroundTransparency = 1
		section.Size = UDim2.new(1, 0, 0, 0)
		section.AutomaticSize = Enum.AutomaticSize.Y
		section.LayoutOrder = idx
		section.Parent = scroller
		ui.vlist(section, 4)

		local headingText = "v" .. entry.version
		if entry.date and entry.date ~= "" then
			headingText = headingText .. "  —  " .. entry.date
		end
		local heading = ui.makeLabel(headingText, section, {
			size = 14, weight = Enum.FontWeight.Bold, role = "linkText",
			wrap = true, autoHeight = true,
		})
		heading.LayoutOrder = 1

		for ci, change in entry.changes do
			local line = ui.makeLabel("•  " .. change, section, { wrap = true, autoHeight = true })
			line.TextYAlignment = Enum.TextYAlignment.Top
			line.LayoutOrder = 1 + ci
		end
	end

	local closeBtn = ui.makeButton("Got it", bg, { variant = "primary", width = 140, height = 32 })
	closeBtn.LayoutOrder = 4
	closeBtn.MouseButton1Click:Connect(function()
		w.Enabled = false
	end)
end

-- About dialog opened from the status-bar ⓘ button. Shows version, author,
-- support contact, an upload-setup note, and third-party icon attribution.
-- `opts.onViewChangelog` is invoked when the user clicks the "View changelog"
-- button — the caller wires this back to Dialogs.showChangelog so changelog
-- state lives in one place (Changelog.luau via init.server.luau).
local function showAbout(plugin, ui, opts: { version: string, onViewChangelog: (() -> ())?, onConfigureUpload: (() -> ())? })
	local w, bg = dialogShell(plugin, ui, widgetId("PixelForgeAbout"), "About PixelForge", 460, 390, 10)

	local title = ui.makeLabel("PixelForge - Icon Tool", bg, {
		size = 20, weight = Enum.FontWeight.Bold,
		wrap = true, autoHeight = true, xAlign = Enum.TextXAlignment.Center,
	})
	title.LayoutOrder = 1

	local subtitle = ui.makeLabel("Version " .. opts.version .. "  ·  Made by Ripper", bg, {
		role = "subText", wrap = true, autoHeight = true, xAlign = Enum.TextXAlignment.Center,
	})
	subtitle.LayoutOrder = 2

	-- Upload explainer card.
	local uploadCard = ui.makePanel(bg, { pad = 12, gap = 6, order = 3 })
	local uploadHead = ui.makeLabel("Upload uses Open Cloud", uploadCard.content, {
		size = 12, weight = Enum.FontWeight.SemiBold, role = "warningText",
		wrap = true, autoHeight = true,
	})
	uploadHead.LayoutOrder = 1
	local uploadBody = ui.makeLabel(
		"Uploading is done by a small free tool you run on your computer with one command (see Upload settings; needs Node.js). It asks for your Open Cloud API key the first time, then uploads your icons for you. Capturing and editing don't need it.",
		uploadCard.content, { size = 12, wrap = true, autoHeight = true }
	)
	uploadBody.TextYAlignment = Enum.TextYAlignment.Top
	uploadBody.LayoutOrder = 2
	local uploadBtn = ui.makeButton("Open upload settings", uploadCard.content, { size = 12, width = 190, height = 28 })
	uploadBtn.LayoutOrder = 3
	uploadBtn.MouseButton1Click:Connect(function()
		w.Enabled = false
		if opts.onConfigureUpload then
			opts.onConfigureUpload()
		end
	end)

	-- Support / contact card.
	local supportCard = ui.makePanel(bg, { pad = 12, gap = 4, order = 4 })
	local supportHead = ui.makeLabel("Support", supportCard.content, {
		size = 12, weight = Enum.FontWeight.SemiBold, role = "subText", autoHeight = true,
	})
	supportHead.LayoutOrder = 1
	local supportBody = ui.makeLabel("Discord DM: @juztripper", supportCard.content, {
		size = 12, wrap = true, autoHeight = true,
	})
	supportBody.LayoutOrder = 2

	-- Credits / attribution card. Flaticon's free license requires visible
	-- attribution back to flaticon.com; this card is the one place it lives.
	local creditsCard = ui.makePanel(bg, { pad = 12, gap = 4, order = 5 })
	local creditsHead = ui.makeLabel("Credits", creditsCard.content, {
		size = 12, weight = Enum.FontWeight.SemiBold, role = "subText", autoHeight = true,
	})
	creditsHead.LayoutOrder = 1

	-- A TextBox (read-only) instead of a TextLabel so the URL is selectable
	-- for Ctrl+C — plugin GUIs don't auto-link http(s) text.
	local creditsBody = Instance.new("TextBox")
	creditsBody.BackgroundTransparency = 1
	ui.applyFont(creditsBody)
	creditsBody.TextSize = 12
	creditsBody.TextXAlignment = Enum.TextXAlignment.Left
	creditsBody.TextYAlignment = Enum.TextYAlignment.Top
	creditsBody.TextWrapped = true
	creditsBody.ClearTextOnFocus = false
	creditsBody.TextEditable = false
	creditsBody.MultiLine = true
	creditsBody.Text = "Icons by Flaticon — https://www.flaticon.com"
	creditsBody.Size = UDim2.new(1, 0, 0, 0)
	creditsBody.AutomaticSize = Enum.AutomaticSize.Y
	creditsBody.LayoutOrder = 2
	Theme.mark(creditsBody, "text")
	creditsBody.Parent = creditsCard.content

	local row = buttonRow(ui, bg, 6)
	local changelogBtn = ui.makeButton("View changelog", row, { width = 150, height = 32 })
	changelogBtn.LayoutOrder = 1
	changelogBtn.MouseButton1Click:Connect(function()
		w.Enabled = false
		if opts.onViewChangelog then
			opts.onViewChangelog()
		end
	end)
	local closeBtn = ui.makeButton("Close", row, { variant = "primary", width = 110, height = 32 })
	closeBtn.LayoutOrder = 2
	closeBtn.MouseButton1Click:Connect(function()
		w.Enabled = false
	end)
end

-- The single upload-setup dialog: explains the local Uploader, shows the
-- `npx` command to run, and a live "is it running?" check. All upload config
-- (API key, creator) lives in the Uploader itself, so there's nothing to fill
-- in here. `opts.getStatus` (optional) returns running/configured/saveDir so
-- save-only mode is represented accurately rather than looking half-broken.
local function showHelperApp(plugin, ui, opts: { getStatus: (() -> any)?, onStatus: ((any) -> ())? }?)
	opts = opts or {}
	local w, bg = dialogShell(plugin, ui, widgetId("PixelForgeHelperApp"), "PixelForge - Uploader", 560, 325, 10)

	local title = ui.makeLabel("Run the PixelForge Uploader", bg, {
		size = 16, weight = Enum.FontWeight.Bold, wrap = true, autoHeight = true,
	})
	title.LayoutOrder = 1

	local intro = ui.makeLabel(
		"Uploading to Roblox and saving icons as PNG files both use a small free tool you run on your own computer with one command. (Capturing and editing don't need it.)"
			.. "\n\n1. Install Node.js (LTS) from nodejs.org (one-time), then reopen your terminal."
			.. "\n2. Open Terminal (Mac) or Command Prompt (Windows), paste the command below, and press Enter."
			.. "\n3. Choose upload setup, or skip it for Save-only mode with no API key."
			.. "\n4. Keep that window open, then use Save PNG or Upload to Roblox."
			.. "\n\nYour API key stays on your computer and is sent only to Roblox.",
		bg, { size = 12, wrap = true, autoHeight = true }
	)
	intro.TextYAlignment = Enum.TextYAlignment.Top
	intro.LayoutOrder = 2

	local cmdLabel = ui.makeLabel("Run this in a terminal:", bg, { size = 12, role = "subText", height = 16 })
	cmdLabel.LayoutOrder = 3

	-- Selectable, read-only command box the user copies into a terminal.
	local cmdBox = ui.makeTextBox(HELPER_RUN_COMMAND, bg, { fullWidth = true, height = 28, textSize = 12 })
	cmdBox.TextEditable = false
	cmdBox.LayoutOrder = 4
	-- Registered after the kit's own text painter, so this link tint wins on
	-- theme flips (listeners run in insertion order).
	ui.onTheme(cmdBox, function()
		cmdBox.TextColor3 = Theme.get().link
	end)

	-- Live status: pings the server and reflects whether it's running. Colors
	-- come from tokens (success / link / warning), re-asserted on theme flips.
	local statusLabel = ui.makeLabel("Checking…", bg, { size = 12, wrap = true, autoHeight = true })
	statusLabel.LayoutOrder = 5
	local statusKind = "dim"
	local function paintStatus()
		local t = Theme.get()
		local map = { success = t.success, info = t.link, warning = t.warning, dim = t.dimText }
		statusLabel.TextColor3 = map[statusKind] or t.dimText
	end
	ui.onTheme(statusLabel, paintStatus)
	local function setStatus(kind: string, text: string)
		statusKind = kind
		statusLabel.Text = text
		paintStatus()
	end

	local function refreshStatus()
		local status = { running = false, configured = false }
		if opts.getStatus then
			local ok, res = pcall(opts.getStatus)
			if ok and type(res) == "table" then status = res end
		end
		if status.running and status.configured then
			setStatus("success", "Uploader ready: saving and Roblox uploading are available.")
		elseif status.running then
			setStatus("info", "Uploader running in Save-only mode. PNGs can be saved" .. (if status.saveDir then " to " .. status.saveDir else "") .. ". Set up uploading from its terminal menu whenever you want.")
		elseif status.compatible == false and status.error then
			setStatus("warning", status.error)
		else
			setStatus("warning", "Not running yet. Run the command above, then click Check connection.")
		end
		if opts.onStatus then opts.onStatus(status) end
	end

	local row = buttonRow(ui, bg, 6, Enum.HorizontalAlignment.Right)
	local checkBtn = ui.makeButton("Check connection", row, { size = 12, width = 150, height = 32 })
	checkBtn.LayoutOrder = 1
	checkBtn.MouseButton1Click:Connect(function()
		setStatus("dim", "Checking…")
		task.defer(refreshStatus)
	end)
	local copyBtn = ui.makeButton("Copy command", row, { size = 12, width = 140, height = 32 })
	copyBtn.LayoutOrder = 2
	local copyToken = 0
	copyBtn.MouseButton1Click:Connect(function()
		-- setclipboard is unreliable in plugin context; fall back to focusing
		-- the box with the command selected so the user can copy it by hand.
		-- The button says which happened, like the Copy ID buttons.
		cmdBox:CaptureFocus()
		cmdBox.CursorPosition = #cmdBox.Text + 1
		cmdBox.SelectionStart = 1
		local copied = setclipboard ~= nil and pcall(setclipboard, HELPER_RUN_COMMAND)
		copyBtn.Text = if copied then "Copied ✓" else "Selected, press " .. ui.shortcut("C")
		copyToken += 1
		local token = copyToken
		task.delay(1.5, function()
			if token == copyToken then copyBtn.Text = "Copy command" end
		end)
	end)
	local closeBtn = ui.makeButton("Close", row, { variant = "primary", size = 12, width = 90, height = 32 })
	closeBtn.LayoutOrder = 3
	closeBtn.MouseButton1Click:Connect(function()
		w.Enabled = false
	end)
	local helpBtn = ui.makeButton("Trouble?", row, { size = 12, width = 90, height = 32 })
	helpBtn.LayoutOrder = 0
	helpBtn.MouseButton1Click:Connect(function()
		Dialogs.showHelp(plugin, ui, {
			getStatus = opts.getStatus,
			onConfigureUpload = function() showHelperApp(plugin, ui, opts) end,
		})
	end)

	-- Defer the first ping so the dialog appears instantly.
	task.defer(refreshStatus)
end

-- Help & quick fixes: the answers to every support question that has the same
-- fix each time, plus "Run checks", which diagnoses the Uploader connection
-- (the most common real problem: other plugins starving Studio's shared HTTP
-- budget). Plain words, symptom first, so users can find their case quickly.
local QUICK_FIXES = {
	{
		"\"npx is not recognized\" (Windows) or \"command not found: npx\" (Mac)",
		"Node.js isn't installed yet. Install the LTS version from nodejs.org, then CLOSE and reopen Command Prompt / Terminal and run the command again. Type node -v to confirm it's installed.",
	},
	{
		"The Uploader says it's running, but PixelForge can't reach it, or Batch Export is slow / items fail",
		"Studio shares one HTTP connection budget between ALL your plugins. AI/MCP bridge plugins and other tools that talk to the internet can use it up. Disable them while you export (Plugins > Manage Plugins), start the Uploader first, then Studio. Use Run checks below to confirm.",
	},
	{
		"\"Studio refused the request\"",
		"Studio asks once whether PixelForge may talk to localhost. If you clicked Deny, open Plugins > Manage Plugins > PixelForge and allow HTTP access to localhost, then try again.",
	},
	{
		"\"API key rejected\" (401/403)",
		"Your Open Cloud key needs the asset:write permission for the SAME creator you chose (your user or your group), and its IP restriction must allow your IP (0.0.0.0/0 allows any). Fix the key on create.roblox.com, then change it from the Uploader window menu.",
	},
	{
		"My AI tool says PixelForge in Studio isn't connected",
		"Click Agent on the PixelForge toolbar and turn on \"Let AI agents use PixelForge\". The Uploader must be running on this computer (your AI tool starts it automatically when it uses PixelForge). Only one Studio window can be connected at a time.",
	},
	{
		"\"PixelForge and the Uploader versions don't match\"",
		"Close the Uploader window and run: " .. Uploader.UPDATE_COMMAND,
	},
	{
		"A round camera widget appears in the corner of my icon",
		"That's Studio's View Selector. Turn it off in the View tab > View Selector. (Plugins can't hide it.)",
	},
	{
		"Ground or terrain shows up in my icon",
		"Terrain can't be made invisible by any tool. Move the model above or away from the terrain, or frame it so terrain isn't behind it.",
	},
	{
		"A white glow/halo or grain around my icon",
		"Fixed in 2.5: captures now use a clean edge by default. If you WANT Neon/Bloom glow kept, turn on Keep glow & bloom in the capture bar's ⚙ menu.",
	},
	{
		"Outline, glow or shadow is cut off at the edge",
		"Turn on Keep effects inside the image (Effects). PixelForge then shrinks the icon just enough for the effect to fade out.",
	},
	{
		"Capture doesn't work while I'm playtesting",
		"Roblox blocks screen reading during play. Stop the playtest, drag a copy of the model into Workspace, and capture in the editor.",
	},
	{
		"Where are my saved PNGs?",
		"In the Uploader's save folder (shown in the Uploader window; press o there to open it). Set a subfolder per project in PixelForge Studio > Name & save folder.",
	},
	{
		"A new upload shows blank in the Library",
		"Roblox is still moderating it. It appears after a few minutes; the asset ID already works.",
	},
}

local function showHelp(plugin, ui, opts: { getStatus: (() -> any)?, onConfigureUpload: (() -> ())? }?)
	opts = opts or {}
	local w, bg = dialogShell(plugin, ui, widgetId("PixelForgeHelp"), "PixelForge - Help & quick fixes", 560, 560, 10)

	local title = ui.makeLabel("Help & quick fixes", bg, { size = 16, weight = Enum.FontWeight.Bold, autoHeight = true })
	title.LayoutOrder = 1

	-- Diagnostics card.
	local checkCard = ui.makePanel(bg, { pad = 12, gap = 6, order = 2 })
	local checkIntro = ui.makeLabel(
		"Run checks tests the Uploader connection five times and checks your Studio settings.",
		checkCard.content, { size = 12, role = "subText", wrap = true, autoHeight = true }
	)
	checkIntro.LayoutOrder = 1
	local results = ui.makeLabel("", checkCard.content, { size = 12, wrap = true, autoHeight = true })
	results.LayoutOrder = 3
	results.TextYAlignment = Enum.TextYAlignment.Top
	local checkRow = Instance.new("Frame")
	checkRow.BackgroundTransparency = 1
	checkRow.Size = UDim2.new(1, 0, 0, 28)
	checkRow.LayoutOrder = 2
	checkRow.Parent = checkCard.content
	local runBtn = ui.makeButton("Run checks", checkRow, { variant = "primary", size = 12, width = 130, height = 28 })
	local uploaderBtn = ui.makeButton("Uploader setup", checkRow, { size = 12, width = 130, height = 28 })
	uploaderBtn.Position = UDim2.new(0, 138, 0, 0)
	uploaderBtn.MouseButton1Click:Connect(function()
		if opts.onConfigureUpload then opts.onConfigureUpload() end
	end)

	local running = false
	runBtn.MouseButton1Click:Connect(function()
		if running or not opts.getStatus then return end
		running = true
		results.Text = "Checking…"
		task.spawn(function()
			local lines = {}
			local okCount, worst, last = 0, 0, nil
			for _ = 1, 5 do
				local okCall, status = pcall(opts.getStatus)
				if okCall and type(status) == "table" then
					last = status
					if status.running then
						okCount += 1
						worst = math.max(worst, tonumber(status.latencyMs) or 0)
					end
				end
				task.wait(0.15)
			end
			if okCount == 5 then
				table.insert(lines, string.format("✓ Uploader reachable 5/5 (slowest reply %d ms).", worst))
				if worst > 750 then
					table.insert(lines, "! Replies are slow. Another plugin is probably busy with HTTP; disable it while exporting.")
				end
			elseif okCount > 0 then
				table.insert(lines, string.format("! Uploader reachable only %d/5 times. Another plugin is likely using Studio's HTTP budget: disable AI/MCP or other HTTP plugins while exporting.", okCount))
			else
				table.insert(lines, "✗ Uploader not reachable. " .. tostring(last and last.error or ("Start it with " .. HELPER_RUN_COMMAND .. ", then run checks again.")))
			end
			if last and last.running then
				table.insert(lines, if last.configured
					then "✓ Uploading to Roblox is set up."
					else "• Save-only mode (no API key). Saving PNGs works; set up uploading from the Uploader menu.")
				if not (last.features and last.features["batch-v2"]) then
					table.insert(lines, "• You are running the old Uploader package. Close it and run " .. Uploader.UPDATE_COMMAND .. " for faster, more reliable uploads and Batch Export.")
				end
			end
			if game:GetService("RunService"):IsRunning() then
				table.insert(lines, "! A playtest is running. Stop it to capture.")
			end
			local okGui, showDev = pcall(function() return game:GetService("StarterGui").ShowDevelopmentGui end)
			if okGui and showDev == false then
				table.insert(lines, "• StarterGui.ShowDevelopmentGui is off, so Preview in my UI won't be visible.")
			end
			results.Text = table.concat(lines, "\n")
			running = false
		end)
	end)

	-- Scrolling quick-fix list.
	local list = Instance.new("ScrollingFrame")
	list.BackgroundTransparency = 1
	list.BorderSizePixel = 0
	list.Size = UDim2.new(1, 0, 1, -230)
	list.AutomaticCanvasSize = Enum.AutomaticSize.Y
	list.CanvasSize = UDim2.new()
	list.ScrollBarThickness = 6
	list.LayoutOrder = 3
	list.Parent = bg
	ui.vlist(list, 8)
	for index, fix in QUICK_FIXES do
		local card = ui.makePanel(list, { pad = 10, gap = 3, order = index })
		local head = ui.makeLabel(fix[1], card.content, {
			size = 12, weight = Enum.FontWeight.SemiBold, wrap = true, autoHeight = true,
		})
		head.LayoutOrder = 1
		local body = ui.makeLabel(fix[2], card.content, { size = 12, role = "subText", wrap = true, autoHeight = true })
		body.LayoutOrder = 2
	end

	local footer = ui.makeLabel("Still stuck? Discord DM @juztripper with a screenshot of the Run checks result.", bg, {
		size = 11, role = "dimText", wrap = true, autoHeight = true,
	})
	footer.LayoutOrder = 4
	local row = buttonRow(ui, bg, 5, Enum.HorizontalAlignment.Right)
	local closeBtn = ui.makeButton("Close", row, { variant = "primary", size = 12, width = 90, height = 32 })
	closeBtn.MouseButton1Click:Connect(function()
		w.Enabled = false
	end)
end

Dialogs.showHelp = showHelp
Dialogs.showCaptureWarning = showCaptureWarning
Dialogs.showPlaytestCapture = showPlaytestCapture
Dialogs.showWelcome = showWelcome
Dialogs.showChangelog = showChangelog
Dialogs.showAbout = showAbout
Dialogs.showHelperApp = showHelperApp

return Dialogs
