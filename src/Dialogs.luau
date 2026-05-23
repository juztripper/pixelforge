--!nocheck
-- Standalone modal dialogs (welcome on first plugin install, capture warning
-- before the first screenshot). Each one builds its own floating
-- DockWidgetPluginGui, so they share no state with the main widget.
--
-- Extracted from init.server.luau to keep the main chunk under Luau's
-- 200-local register limit. Behaviour identical to the previous inline code.

local Dialogs = {}

-- plugin: the plugin handle for CreateDockWidgetPluginGui / SetSetting.
-- ui: table with `corner`, `stroke`, `makeButton` primitives (UI.bind result
-- works fine here since these primitives don't need a widget reference).
-- captureWarningSetting: settings key flipped to true when the user clicks
-- "Capture now" — keeps the dialog from showing again next time.
-- onProceed: invoked after the dialog is dismissed via "Capture now".
function Dialogs.showCaptureWarning(plugin, ui, captureWarningSetting: string, onProceed: () -> ())
	local corner = ui.corner
	local stroke = ui.stroke
	local makeButton = ui.makeButton

	local W, H = 480, 290
	local info = DockWidgetPluginGuiInfo.new(
		Enum.InitialDockState.Float,
		true, true,
		W, H, W, H
	)
	local w = plugin:CreateDockWidgetPluginGui("PixelForgeCaptureWarning", info)
	w.Title = "Before you capture"
	w.Name = "PixelForgeCaptureWarning"

	local bg = Instance.new("Frame")
	bg.BackgroundColor3 = Color3.fromRGB(28, 30, 36)
	bg.BorderSizePixel = 0
	bg.Size = UDim2.fromScale(1, 1)
	bg.Parent = w

	local pad = Instance.new("UIPadding")
	pad.PaddingTop = UDim.new(0, 20)
	pad.PaddingBottom = UDim.new(0, 20)
	pad.PaddingLeft = UDim.new(0, 20)
	pad.PaddingRight = UDim.new(0, 20)
	pad.Parent = bg

	local list = Instance.new("UIListLayout")
	list.Padding = UDim.new(0, 12)
	list.SortOrder = Enum.SortOrder.LayoutOrder
	list.HorizontalAlignment = Enum.HorizontalAlignment.Center
	list.Parent = bg

	local title = Instance.new("TextLabel")
	title.BackgroundTransparency = 1
	title.Font = Enum.Font.GothamBold
	title.TextSize = 18
	title.TextColor3 = Color3.fromRGB(240, 240, 240)
	title.TextXAlignment = Enum.TextXAlignment.Center
	title.TextWrapped = true
	title.Text = "Heads up: viewport overlays will appear in the icon"
	title.Size = UDim2.new(1, 0, 0, 0)
	title.AutomaticSize = Enum.AutomaticSize.Y
	title.LayoutOrder = 1
	title.Parent = bg

	local card = Instance.new("Frame")
	card.BackgroundColor3 = Color3.fromRGB(38, 40, 48)
	card.BorderSizePixel = 0
	card.Size = UDim2.new(1, 0, 0, 0)
	card.AutomaticSize = Enum.AutomaticSize.Y
	card.LayoutOrder = 2
	corner(card, 6)
	stroke(card, Color3.fromRGB(180, 140, 60), 1)
	card.Parent = bg

	local cardPad = Instance.new("UIPadding")
	cardPad.PaddingTop = UDim.new(0, 12)
	cardPad.PaddingBottom = UDim.new(0, 12)
	cardPad.PaddingLeft = UDim.new(0, 14)
	cardPad.PaddingRight = UDim.new(0, 14)
	cardPad.Parent = card

	local body = Instance.new("TextLabel")
	body.BackgroundTransparency = 1
	body.Font = Enum.Font.Gotham
	body.TextSize = 13
	body.TextColor3 = Color3.fromRGB(220, 220, 230)
	body.TextXAlignment = Enum.TextXAlignment.Left
	body.TextYAlignment = Enum.TextYAlignment.Top
	body.TextWrapped = true
	body.Text = "Anything visible in the viewport when you press Capture ends up in the icon: other plugin widgets, gizmos from non-PixelForge tools, Studio overlays, etc.\n\nPixelForge already hides your model's selection box and its own crop overlay during capture, but it can't touch other plugins or Studio chrome. Move or hide them first if needed.\n\nThis notice won't show again after you continue."
	body.Size = UDim2.new(1, 0, 0, 0)
	body.AutomaticSize = Enum.AutomaticSize.Y
	body.Parent = card

	local row = Instance.new("Frame")
	row.BackgroundTransparency = 1
	row.Size = UDim2.new(1, 0, 0, 36)
	row.LayoutOrder = 3
	row.Parent = bg

	local rowList = Instance.new("UIListLayout")
	rowList.FillDirection = Enum.FillDirection.Horizontal
	rowList.Padding = UDim.new(0, 10)
	rowList.HorizontalAlignment = Enum.HorizontalAlignment.Center
	rowList.SortOrder = Enum.SortOrder.LayoutOrder
	rowList.Parent = row

	local cancelBtn = makeButton("Cancel", row)
	cancelBtn.LayoutOrder = 1
	cancelBtn.Size = UDim2.new(0, 110, 0, 36)
	cancelBtn.MouseButton1Click:Connect(function()
		w:Destroy()
	end)

	local proceedBtn = makeButton("Capture now", row)
	proceedBtn.LayoutOrder = 2
	proceedBtn.Size = UDim2.new(0, 140, 0, 36)
	proceedBtn.BackgroundColor3 = Color3.fromRGB(80, 140, 90)
	proceedBtn.MouseButton1Click:Connect(function()
		pcall(function() plugin:SetSetting(captureWarningSetting, true) end)
		w:Destroy()
		onProceed()
	end)
end

-- First-run welcome that points the user at the Open Cloud setup the upload
-- flow now depends on. Caller passes `opts.onConfigureUpload` so clicking the
-- primary button can open the settings dialog directly. The "show only once"
-- gating still lives in init.server.luau against PixelForge_WelcomeShown.
function Dialogs.showWelcome(plugin, ui, opts: { onConfigureUpload: (() -> ())? }?)
	opts = opts or {}
	local corner = ui.corner
	local stroke = ui.stroke
	local makeButton = ui.makeButton

	-- Size pinned to content. DockWidgetPluginGui has no API to fully lock
	-- resize, but min == initial prevents the user from shrinking it.
	local W, H = 480, 330
	local info = DockWidgetPluginGuiInfo.new(
		Enum.InitialDockState.Float,
		true, true,
		W, H, W, H
	)
	local w = plugin:CreateDockWidgetPluginGui("PixelForgeWelcome", info)
	w.Title = "Welcome to PixelForge"
	w.Name = "PixelForgeWelcome"

	local bg = Instance.new("Frame")
	bg.BackgroundColor3 = Color3.fromRGB(28, 30, 36)
	bg.BorderSizePixel = 0
	bg.Size = UDim2.fromScale(1, 1)
	bg.Parent = w

	local pad = Instance.new("UIPadding")
	pad.PaddingTop = UDim.new(0, 20)
	pad.PaddingBottom = UDim.new(0, 20)
	pad.PaddingLeft = UDim.new(0, 20)
	pad.PaddingRight = UDim.new(0, 20)
	pad.Parent = bg

	local list = Instance.new("UIListLayout")
	list.Padding = UDim.new(0, 12)
	list.SortOrder = Enum.SortOrder.LayoutOrder
	list.HorizontalAlignment = Enum.HorizontalAlignment.Center
	list.Parent = bg

	local title = Instance.new("TextLabel")
	title.BackgroundTransparency = 1
	title.Font = Enum.Font.GothamBold
	title.TextSize = 20
	title.TextColor3 = Color3.fromRGB(240, 240, 240)
	title.TextXAlignment = Enum.TextXAlignment.Center
	title.TextWrapped = true
	title.Text = "Thank you for purchasing PixelForge!"
	title.Size = UDim2.new(1, 0, 0, 0)
	title.AutomaticSize = Enum.AutomaticSize.Y
	title.LayoutOrder = 1
	title.Parent = bg

	local subtitle = Instance.new("TextLabel")
	subtitle.BackgroundTransparency = 1
	subtitle.Font = Enum.Font.Gotham
	subtitle.TextSize = 13
	subtitle.TextColor3 = Color3.fromRGB(180, 180, 200)
	subtitle.TextXAlignment = Enum.TextXAlignment.Center
	subtitle.TextWrapped = true
	subtitle.Text = "We hope you enjoy creating icons with it."
	subtitle.Size = UDim2.new(1, 0, 0, 0)
	subtitle.AutomaticSize = Enum.AutomaticSize.Y
	subtitle.LayoutOrder = 2
	subtitle.Parent = bg

	local card = Instance.new("Frame")
	card.BackgroundColor3 = Color3.fromRGB(38, 40, 48)
	card.BorderSizePixel = 0
	card.Size = UDim2.new(1, 0, 0, 0)
	card.AutomaticSize = Enum.AutomaticSize.Y
	card.LayoutOrder = 3
	corner(card, 6)
	stroke(card, Color3.fromRGB(180, 140, 60), 1)
	card.Parent = bg

	local cardPad = Instance.new("UIPadding")
	cardPad.PaddingTop = UDim.new(0, 12)
	cardPad.PaddingBottom = UDim.new(0, 12)
	cardPad.PaddingLeft = UDim.new(0, 14)
	cardPad.PaddingRight = UDim.new(0, 14)
	cardPad.Parent = card

	local cardList = Instance.new("UIListLayout")
	cardList.Padding = UDim.new(0, 6)
	cardList.SortOrder = Enum.SortOrder.LayoutOrder
	cardList.Parent = card

	local heading = Instance.new("TextLabel")
	heading.BackgroundTransparency = 1
	heading.Font = Enum.Font.GothamBold
	heading.TextSize = 13
	heading.TextColor3 = Color3.fromRGB(220, 180, 100)
	heading.TextXAlignment = Enum.TextXAlignment.Left
	heading.TextWrapped = true
	heading.Text = "One-time setup: connect Open Cloud"
	heading.Size = UDim2.new(1, 0, 0, 0)
	heading.AutomaticSize = Enum.AutomaticSize.Y
	heading.Parent = card

	local body = Instance.new("TextLabel")
	body.BackgroundTransparency = 1
	body.Font = Enum.Font.Gotham
	body.TextSize = 13
	body.TextColor3 = Color3.fromRGB(220, 220, 230)
	body.TextXAlignment = Enum.TextXAlignment.Left
	body.TextYAlignment = Enum.TextYAlignment.Top
	body.TextWrapped = true
	body.Text = "To upload icons, paste a Roblox Open Cloud API key (asset:write permission for your user or group) into Upload settings. That's the only required step: PixelForge routes the upload through our free hosted proxy.\n\nSecurity-conscious users can switch the proxy to a self-hosted Cloudflare Worker from the same dialog (the script is provided)."
	body.Size = UDim2.new(1, 0, 0, 0)
	body.AutomaticSize = Enum.AutomaticSize.Y
	body.Parent = card

	local row = Instance.new("Frame")
	row.BackgroundTransparency = 1
	row.Size = UDim2.new(1, 0, 0, 36)
	row.LayoutOrder = 4
	row.Parent = bg

	local rowList = Instance.new("UIListLayout")
	rowList.FillDirection = Enum.FillDirection.Horizontal
	rowList.Padding = UDim.new(0, 10)
	rowList.HorizontalAlignment = Enum.HorizontalAlignment.Center
	rowList.SortOrder = Enum.SortOrder.LayoutOrder
	rowList.Parent = row

	local laterBtn = makeButton("Maybe later", row)
	laterBtn.LayoutOrder = 1
	laterBtn.Size = UDim2.new(0, 120, 0, 36)
	laterBtn.MouseButton1Click:Connect(function()
		w:Destroy()
	end)

	local setupBtn = makeButton("Open upload settings", row)
	setupBtn.LayoutOrder = 2
	setupBtn.Size = UDim2.new(0, 200, 0, 36)
	setupBtn.BackgroundColor3 = Color3.fromRGB(80, 140, 90)
	setupBtn.MouseButton1Click:Connect(function()
		w:Destroy()
		if opts.onConfigureUpload then
			opts.onConfigureUpload()
		end
	end)
end

-- Changelog dialog shown after a version bump (gated by the caller against the
-- plugin's LastSeenVersion setting — see init.server.luau). Entries are the
-- newest-first list returned by `Changelog.entriesSince(lastSeen)`; each one
-- has a version string, an optional date, and a list of human-readable bullets.
function Dialogs.showChangelog(plugin, ui, entries, currentVersion: string)
	local corner = ui.corner
	local stroke = ui.stroke
	local makeButton = ui.makeButton

	-- Height is sized for a typical one-entry changelog. The scroller's
	-- AutomaticCanvasSize means longer changelogs (more versions accumulated)
	-- just scroll — bump H here if multi-entry releases become the norm.
	local W, H = 500, 340
	local info = DockWidgetPluginGuiInfo.new(
		Enum.InitialDockState.Float,
		true, true,
		W, H, W, H
	)
	local w = plugin:CreateDockWidgetPluginGui("PixelForgeChangelog", info)
	w.Title = "What's new in PixelForge"
	w.Name = "PixelForgeChangelog"

	local bg = Instance.new("Frame")
	bg.BackgroundColor3 = Color3.fromRGB(28, 30, 36)
	bg.BorderSizePixel = 0
	bg.Size = UDim2.fromScale(1, 1)
	bg.Parent = w

	local pad = Instance.new("UIPadding")
	pad.PaddingTop = UDim.new(0, 20)
	pad.PaddingBottom = UDim.new(0, 20)
	pad.PaddingLeft = UDim.new(0, 20)
	pad.PaddingRight = UDim.new(0, 20)
	pad.Parent = bg

	local list = Instance.new("UIListLayout")
	list.Padding = UDim.new(0, 10)
	list.SortOrder = Enum.SortOrder.LayoutOrder
	list.HorizontalAlignment = Enum.HorizontalAlignment.Center
	list.Parent = bg

	local title = Instance.new("TextLabel")
	title.BackgroundTransparency = 1
	title.Font = Enum.Font.GothamBold
	title.TextSize = 20
	title.TextColor3 = Color3.fromRGB(240, 240, 240)
	title.TextXAlignment = Enum.TextXAlignment.Center
	title.TextWrapped = true
	title.Text = "What's new in PixelForge"
	title.Size = UDim2.new(1, 0, 0, 0)
	title.AutomaticSize = Enum.AutomaticSize.Y
	title.LayoutOrder = 1
	title.Parent = bg

	local subtitle = Instance.new("TextLabel")
	subtitle.BackgroundTransparency = 1
	subtitle.Font = Enum.Font.Gotham
	subtitle.TextSize = 12
	subtitle.TextColor3 = Color3.fromRGB(150, 152, 165)
	subtitle.TextXAlignment = Enum.TextXAlignment.Center
	subtitle.TextWrapped = true
	subtitle.Text = "Now on version " .. currentVersion
	subtitle.Size = UDim2.new(1, 0, 0, 0)
	subtitle.AutomaticSize = Enum.AutomaticSize.Y
	subtitle.LayoutOrder = 2
	subtitle.Parent = bg

	-- Scrolling content area: long changelogs across multiple versions still
	-- fit, and very short ones don't pad awkwardly because the canvas grows to
	-- match its children.
	local scroller = Instance.new("ScrollingFrame")
	scroller.BackgroundColor3 = Color3.fromRGB(38, 40, 48)
	scroller.BorderSizePixel = 0
	scroller.Size = UDim2.new(1, 0, 1, -140)
	scroller.CanvasSize = UDim2.new()
	scroller.AutomaticCanvasSize = Enum.AutomaticSize.Y
	scroller.ScrollBarThickness = 6
	scroller.ScrollBarImageColor3 = Color3.fromRGB(80, 80, 90)
	scroller.LayoutOrder = 3
	corner(scroller, 6)
	stroke(scroller, Color3.fromRGB(60, 62, 75), 1)
	scroller.Parent = bg

	local scrollerPad = Instance.new("UIPadding")
	scrollerPad.PaddingTop = UDim.new(0, 12)
	scrollerPad.PaddingBottom = UDim.new(0, 12)
	scrollerPad.PaddingLeft = UDim.new(0, 14)
	scrollerPad.PaddingRight = UDim.new(0, 14)
	scrollerPad.Parent = scroller

	local scrollList = Instance.new("UIListLayout")
	scrollList.Padding = UDim.new(0, 14)
	scrollList.SortOrder = Enum.SortOrder.LayoutOrder
	scrollList.Parent = scroller

	for idx, entry in entries do
		local section = Instance.new("Frame")
		section.BackgroundTransparency = 1
		section.Size = UDim2.new(1, 0, 0, 0)
		section.AutomaticSize = Enum.AutomaticSize.Y
		section.LayoutOrder = idx
		section.Parent = scroller

		local sectionList = Instance.new("UIListLayout")
		sectionList.Padding = UDim.new(0, 4)
		sectionList.SortOrder = Enum.SortOrder.LayoutOrder
		sectionList.Parent = section

		local heading = Instance.new("TextLabel")
		heading.BackgroundTransparency = 1
		heading.Font = Enum.Font.GothamBold
		heading.TextSize = 14
		heading.TextColor3 = Color3.fromRGB(220, 180, 100)
		heading.TextXAlignment = Enum.TextXAlignment.Left
		heading.TextWrapped = true
		local headingText = "v" .. entry.version
		if entry.date and entry.date ~= "" then
			headingText = headingText .. "  —  " .. entry.date
		end
		heading.Text = headingText
		heading.Size = UDim2.new(1, 0, 0, 0)
		heading.AutomaticSize = Enum.AutomaticSize.Y
		heading.LayoutOrder = 1
		heading.Parent = section

		for ci, change in entry.changes do
			local line = Instance.new("TextLabel")
			line.BackgroundTransparency = 1
			line.Font = Enum.Font.Gotham
			line.TextSize = 13
			line.TextColor3 = Color3.fromRGB(220, 220, 230)
			line.TextXAlignment = Enum.TextXAlignment.Left
			line.TextYAlignment = Enum.TextYAlignment.Top
			line.TextWrapped = true
			line.Text = "•  " .. change
			line.Size = UDim2.new(1, 0, 0, 0)
			line.AutomaticSize = Enum.AutomaticSize.Y
			line.LayoutOrder = 1 + ci
			line.Parent = section
		end
	end

	local closeBtn = makeButton("Got it", bg)
	closeBtn.LayoutOrder = 4
	closeBtn.Size = UDim2.new(0, 140, 0, 36)
	closeBtn.BackgroundColor3 = Color3.fromRGB(80, 140, 90)
	closeBtn.MouseButton1Click:Connect(function()
		w:Destroy()
	end)
end

-- About dialog opened from the status-bar ⓘ button. Shows version, author,
-- support contact, the CreateAssetAsync beta reminder, and third-party icon
-- attribution. `opts.onViewChangelog` is invoked when the user clicks the
-- "View changelog" button — the caller wires this back to Dialogs.showChangelog
-- so changelog state lives in one place (Changelog.luau via init.server.luau).
function Dialogs.showAbout(plugin, ui, opts: { version: string, onViewChangelog: (() -> ())?, onConfigureUpload: (() -> ())? })
	local corner = ui.corner
	local stroke = ui.stroke
	local makeButton = ui.makeButton

	local W, H = 460, 440
	local info = DockWidgetPluginGuiInfo.new(
		Enum.InitialDockState.Float,
		true, true,
		W, H, W, H
	)
	local w = plugin:CreateDockWidgetPluginGui("PixelForgeAbout", info)
	w.Title = "About PixelForge"
	w.Name = "PixelForgeAbout"

	local bg = Instance.new("Frame")
	bg.BackgroundColor3 = Color3.fromRGB(28, 30, 36)
	bg.BorderSizePixel = 0
	bg.Size = UDim2.fromScale(1, 1)
	bg.Parent = w

	local pad = Instance.new("UIPadding")
	pad.PaddingTop = UDim.new(0, 20)
	pad.PaddingBottom = UDim.new(0, 20)
	pad.PaddingLeft = UDim.new(0, 20)
	pad.PaddingRight = UDim.new(0, 20)
	pad.Parent = bg

	local list = Instance.new("UIListLayout")
	list.Padding = UDim.new(0, 10)
	list.SortOrder = Enum.SortOrder.LayoutOrder
	list.HorizontalAlignment = Enum.HorizontalAlignment.Center
	list.Parent = bg

	local title = Instance.new("TextLabel")
	title.BackgroundTransparency = 1
	title.Font = Enum.Font.GothamBold
	title.TextSize = 20
	title.TextColor3 = Color3.fromRGB(240, 240, 240)
	title.TextXAlignment = Enum.TextXAlignment.Center
	title.TextWrapped = true
	title.Text = "PixelForge - Icon Tool"
	title.Size = UDim2.new(1, 0, 0, 0)
	title.AutomaticSize = Enum.AutomaticSize.Y
	title.LayoutOrder = 1
	title.Parent = bg

	local subtitle = Instance.new("TextLabel")
	subtitle.BackgroundTransparency = 1
	subtitle.Font = Enum.Font.Gotham
	subtitle.TextSize = 13
	subtitle.TextColor3 = Color3.fromRGB(150, 152, 165)
	subtitle.TextXAlignment = Enum.TextXAlignment.Center
	subtitle.TextWrapped = true
	subtitle.Text = "Version " .. opts.version .. "  ·  Made by Ripper"
	subtitle.Size = UDim2.new(1, 0, 0, 0)
	subtitle.AutomaticSize = Enum.AutomaticSize.Y
	subtitle.LayoutOrder = 2
	subtitle.Parent = bg

	-- Beta reminder card (matches the welcome dialog's amber style).
	local betaCard = Instance.new("Frame")
	betaCard.BackgroundColor3 = Color3.fromRGB(38, 40, 48)
	betaCard.BorderSizePixel = 0
	betaCard.Size = UDim2.new(1, 0, 0, 0)
	betaCard.AutomaticSize = Enum.AutomaticSize.Y
	betaCard.LayoutOrder = 3
	corner(betaCard, 6)
	stroke(betaCard, Color3.fromRGB(180, 140, 60), 1)
	betaCard.Parent = bg

	local betaPad = Instance.new("UIPadding")
	betaPad.PaddingTop = UDim.new(0, 10)
	betaPad.PaddingBottom = UDim.new(0, 10)
	betaPad.PaddingLeft = UDim.new(0, 12)
	betaPad.PaddingRight = UDim.new(0, 12)
	betaPad.Parent = betaCard

	local betaList = Instance.new("UIListLayout")
	betaList.Padding = UDim.new(0, 4)
	betaList.SortOrder = Enum.SortOrder.LayoutOrder
	betaList.Parent = betaCard

	local betaHead = Instance.new("TextLabel")
	betaHead.BackgroundTransparency = 1
	betaHead.Font = Enum.Font.GothamBold
	betaHead.TextSize = 12
	betaHead.TextColor3 = Color3.fromRGB(220, 180, 100)
	betaHead.TextXAlignment = Enum.TextXAlignment.Left
	betaHead.TextWrapped = true
	betaHead.Text = "Upload uses Open Cloud"
	betaHead.Size = UDim2.new(1, 0, 0, 0)
	betaHead.AutomaticSize = Enum.AutomaticSize.Y
	betaHead.LayoutOrder = 1
	betaHead.Parent = betaCard

	local betaBody = Instance.new("TextLabel")
	betaBody.BackgroundTransparency = 1
	betaBody.Font = Enum.Font.Gotham
	betaBody.TextSize = 12
	betaBody.TextColor3 = Color3.fromRGB(220, 220, 230)
	betaBody.TextXAlignment = Enum.TextXAlignment.Left
	betaBody.TextYAlignment = Enum.TextYAlignment.Top
	betaBody.TextWrapped = true
	betaBody.Text = "Roblox blocks direct asset uploads from store plugins, so PixelForge sends icons via Open Cloud through our hosted Cloudflare Worker proxy. Just paste your asset:write API key in Upload settings; self-hosting the proxy is optional."
	betaBody.Size = UDim2.new(1, 0, 0, 0)
	betaBody.AutomaticSize = Enum.AutomaticSize.Y
	betaBody.LayoutOrder = 2
	betaBody.Parent = betaCard

	local betaBtn = makeButton("Open upload settings", betaCard)
	betaBtn.LayoutOrder = 3
	betaBtn.Size = UDim2.new(0, 200, 0, 30)
	betaBtn.TextSize = 12
	betaBtn.BackgroundColor3 = Color3.fromRGB(70, 100, 130)
	betaBtn.MouseButton1Click:Connect(function()
		w:Destroy()
		if opts.onConfigureUpload then
			opts.onConfigureUpload()
		end
	end)

	-- Support / contact card.
	local supportCard = Instance.new("Frame")
	supportCard.BackgroundColor3 = Color3.fromRGB(38, 40, 48)
	supportCard.BorderSizePixel = 0
	supportCard.Size = UDim2.new(1, 0, 0, 0)
	supportCard.AutomaticSize = Enum.AutomaticSize.Y
	supportCard.LayoutOrder = 4
	corner(supportCard, 6)
	stroke(supportCard, Color3.fromRGB(60, 62, 75), 1)
	supportCard.Parent = bg

	local supportPad = Instance.new("UIPadding")
	supportPad.PaddingTop = UDim.new(0, 10)
	supportPad.PaddingBottom = UDim.new(0, 10)
	supportPad.PaddingLeft = UDim.new(0, 12)
	supportPad.PaddingRight = UDim.new(0, 12)
	supportPad.Parent = supportCard

	local supportList = Instance.new("UIListLayout")
	supportList.Padding = UDim.new(0, 4)
	supportList.SortOrder = Enum.SortOrder.LayoutOrder
	supportList.Parent = supportCard

	local supportHead = Instance.new("TextLabel")
	supportHead.BackgroundTransparency = 1
	supportHead.Font = Enum.Font.GothamBold
	supportHead.TextSize = 12
	supportHead.TextColor3 = Color3.fromRGB(170, 180, 200)
	supportHead.TextXAlignment = Enum.TextXAlignment.Left
	supportHead.Text = "Support"
	supportHead.Size = UDim2.new(1, 0, 0, 0)
	supportHead.AutomaticSize = Enum.AutomaticSize.Y
	supportHead.LayoutOrder = 1
	supportHead.Parent = supportCard

	local supportBody = Instance.new("TextLabel")
	supportBody.BackgroundTransparency = 1
	supportBody.Font = Enum.Font.Gotham
	supportBody.TextSize = 12
	supportBody.TextColor3 = Color3.fromRGB(220, 220, 230)
	supportBody.TextXAlignment = Enum.TextXAlignment.Left
	supportBody.TextYAlignment = Enum.TextYAlignment.Top
	supportBody.TextWrapped = true
	supportBody.Text = "Discord DM: @juztripper"
	supportBody.Size = UDim2.new(1, 0, 0, 0)
	supportBody.AutomaticSize = Enum.AutomaticSize.Y
	supportBody.LayoutOrder = 2
	supportBody.Parent = supportCard

	-- Credits / attribution card. Flaticon's free license requires visible
	-- attribution back to flaticon.com; this card is the one place it lives.
	local creditsCard = Instance.new("Frame")
	creditsCard.BackgroundColor3 = Color3.fromRGB(38, 40, 48)
	creditsCard.BorderSizePixel = 0
	creditsCard.Size = UDim2.new(1, 0, 0, 0)
	creditsCard.AutomaticSize = Enum.AutomaticSize.Y
	creditsCard.LayoutOrder = 5
	corner(creditsCard, 6)
	stroke(creditsCard, Color3.fromRGB(60, 62, 75), 1)
	creditsCard.Parent = bg

	local creditsPad = Instance.new("UIPadding")
	creditsPad.PaddingTop = UDim.new(0, 10)
	creditsPad.PaddingBottom = UDim.new(0, 10)
	creditsPad.PaddingLeft = UDim.new(0, 12)
	creditsPad.PaddingRight = UDim.new(0, 12)
	creditsPad.Parent = creditsCard

	local creditsList = Instance.new("UIListLayout")
	creditsList.Padding = UDim.new(0, 4)
	creditsList.SortOrder = Enum.SortOrder.LayoutOrder
	creditsList.Parent = creditsCard

	local creditsHead = Instance.new("TextLabel")
	creditsHead.BackgroundTransparency = 1
	creditsHead.Font = Enum.Font.GothamBold
	creditsHead.TextSize = 12
	creditsHead.TextColor3 = Color3.fromRGB(170, 180, 200)
	creditsHead.TextXAlignment = Enum.TextXAlignment.Left
	creditsHead.Text = "Credits"
	creditsHead.Size = UDim2.new(1, 0, 0, 0)
	creditsHead.AutomaticSize = Enum.AutomaticSize.Y
	creditsHead.LayoutOrder = 1
	creditsHead.Parent = creditsCard

	-- A TextBox (read-only) instead of a TextLabel so the URL is selectable
	-- for Ctrl+C — plugin GUIs don't auto-link http(s) text.
	local creditsBody = Instance.new("TextBox")
	creditsBody.BackgroundTransparency = 1
	creditsBody.Font = Enum.Font.Gotham
	creditsBody.TextSize = 12
	creditsBody.TextColor3 = Color3.fromRGB(220, 220, 230)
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
	creditsBody.Parent = creditsCard

	-- Action row.
	local row = Instance.new("Frame")
	row.BackgroundTransparency = 1
	row.Size = UDim2.new(1, 0, 0, 36)
	row.LayoutOrder = 6
	row.Parent = bg

	local rowList = Instance.new("UIListLayout")
	rowList.FillDirection = Enum.FillDirection.Horizontal
	rowList.Padding = UDim.new(0, 10)
	rowList.HorizontalAlignment = Enum.HorizontalAlignment.Center
	rowList.SortOrder = Enum.SortOrder.LayoutOrder
	rowList.Parent = row

	local changelogBtn = makeButton("View changelog", row)
	changelogBtn.LayoutOrder = 1
	changelogBtn.Size = UDim2.new(0, 150, 0, 36)
	changelogBtn.BackgroundColor3 = Color3.fromRGB(60, 100, 130)
	changelogBtn.MouseButton1Click:Connect(function()
		w:Destroy()
		if opts.onViewChangelog then
			opts.onViewChangelog()
		end
	end)

	local closeBtn = makeButton("Close", row)
	closeBtn.LayoutOrder = 2
	closeBtn.Size = UDim2.new(0, 110, 0, 36)
	closeBtn.BackgroundColor3 = Color3.fromRGB(80, 140, 90)
	closeBtn.MouseButton1Click:Connect(function()
		w:Destroy()
	end)
end

-- The Cloudflare Worker script that PixelForge upload settings tells the user
-- to deploy. KEEP IN SYNC WITH `proxy/worker.js` at the repo root: the file
-- there is what's checked in for reference; this string is what the user
-- actually sees and copies inside Studio. They should be identical.
local PROXY_WORKER_JS = [[// PixelForge upload proxy. Forwards apis.roblox.com traffic so the Studio
// plugin can reach the Open Cloud Assets API (plugins can't call Roblox
// domains directly via HttpService; the proxy is the only path).
//
// Deploy on Cloudflare Workers (free tier covers this comfortably):
//
//   1. Sign in / sign up at https://dash.cloudflare.com (free).
//   2. Workers & Pages -> Create Application -> Create Worker.
//   3. Give it a name (e.g. "pixelforge-proxy") and Deploy.
//   4. Click "Edit code", replace the placeholder with the contents of THIS
//      file, then Save and Deploy.
//   5. Copy the worker URL shown at the top of the editor
//      (e.g. https://pixelforge-proxy.<your-subdomain>.workers.dev) into
//      PixelForge's Upload settings dialog ("Proxy URL" field).

const TARGET_ORIGIN = "https://apis.roblox.com";

const STRIP_HEADERS = new Set([
	"host",
	"cf-connecting-ip",
	"cf-ipcountry",
	"cf-ray",
	"cf-visitor",
	"cf-worker",
	"cf-warp-tag-id",
	"x-forwarded-for",
	"x-forwarded-proto",
	"x-real-ip",
	"x-roblox-edge",
	"x-roblox-region",
	"report-to",
]);

export default {
	async fetch(request) {
		const inUrl = new URL(request.url);
		const targetUrl = TARGET_ORIGIN + inUrl.pathname + inUrl.search;

		const fwdHeaders = new Headers();
		for (const [name, value] of request.headers) {
			if (STRIP_HEADERS.has(name.toLowerCase())) continue;
			fwdHeaders.set(name, value);
		}

		const init = {
			method: request.method,
			headers: fwdHeaders,
			redirect: "follow",
		};
		if (request.method !== "GET" && request.method !== "HEAD") {
			init.body = request.body;
		}

		return fetch(targetUrl, init);
	},
};
]]

-- Sub-dialog shown from Upload settings: walks the user through deploying
-- the Cloudflare Worker and gives them a read-only TextBox they can select
-- and Ctrl+C the script from.
function Dialogs.showProxyScript(plugin, ui)
	local corner = ui.corner
	local stroke = ui.stroke
	local makeButton = ui.makeButton

	local W, H = 620, 600
	local info = DockWidgetPluginGuiInfo.new(
		Enum.InitialDockState.Float,
		true, true,
		W, H, W, H
	)
	local w = plugin:CreateDockWidgetPluginGui("PixelForgeProxyScript", info)
	w.Title = "PixelForge - Proxy script (Cloudflare Worker)"
	w.Name = "PixelForgeProxyScript"

	local bg = Instance.new("Frame")
	bg.BackgroundColor3 = Color3.fromRGB(28, 30, 36)
	bg.BorderSizePixel = 0
	bg.Size = UDim2.fromScale(1, 1)
	bg.Parent = w

	local pad = Instance.new("UIPadding")
	pad.PaddingTop = UDim.new(0, 16)
	pad.PaddingBottom = UDim.new(0, 16)
	pad.PaddingLeft = UDim.new(0, 18)
	pad.PaddingRight = UDim.new(0, 18)
	pad.Parent = bg

	local list = Instance.new("UIListLayout")
	list.Padding = UDim.new(0, 10)
	list.SortOrder = Enum.SortOrder.LayoutOrder
	list.Parent = bg

	local title = Instance.new("TextLabel")
	title.BackgroundTransparency = 1
	title.Font = Enum.Font.GothamBold
	title.TextSize = 16
	title.TextColor3 = Color3.fromRGB(240, 240, 240)
	title.TextXAlignment = Enum.TextXAlignment.Left
	title.TextWrapped = true
	title.Text = "Deploy a Cloudflare Worker to forward uploads"
	title.Size = UDim2.new(1, 0, 0, 0)
	title.AutomaticSize = Enum.AutomaticSize.Y
	title.LayoutOrder = 1
	title.Parent = bg

	local intro = Instance.new("TextLabel")
	intro.BackgroundTransparency = 1
	intro.Font = Enum.Font.Gotham
	intro.TextSize = 12
	intro.TextColor3 = Color3.fromRGB(220, 220, 230)
	intro.TextXAlignment = Enum.TextXAlignment.Left
	intro.TextYAlignment = Enum.TextYAlignment.Top
	intro.TextWrapped = true
	intro.Text = "Roblox blocks Studio plugins from calling apis.roblox.com directly. The fix is a small worker on Cloudflare's free tier that just forwards your traffic. Steps:\n\n1. Sign in / sign up at https://dash.cloudflare.com (free).\n2. Workers & Pages -> Create Application -> Create Worker.\n3. Name it (e.g. pixelforge-proxy) and Deploy.\n4. Click \"Edit code\", select all in the editor, paste the script below, then Save and Deploy.\n5. Copy the worker URL (top of the editor) and paste it into the \"Proxy URL\" field on the previous screen."
	intro.Size = UDim2.new(1, 0, 0, 0)
	intro.AutomaticSize = Enum.AutomaticSize.Y
	intro.LayoutOrder = 2
	intro.Parent = bg

	-- Read-only multi-line script box. Multi-line TextBox in plugin context
	-- still supports Ctrl+A / Ctrl+C even with TextEditable = false, which
	-- is what we want: user copies, doesn't modify.
	local scriptScroll = Instance.new("ScrollingFrame")
	scriptScroll.BackgroundColor3 = Color3.fromRGB(20, 22, 28)
	scriptScroll.BorderSizePixel = 0
	scriptScroll.Size = UDim2.new(1, 0, 1, -200)
	scriptScroll.CanvasSize = UDim2.new()
	scriptScroll.AutomaticCanvasSize = Enum.AutomaticSize.Y
	scriptScroll.ScrollBarThickness = 6
	scriptScroll.ScrollBarImageColor3 = Color3.fromRGB(80, 80, 90)
	scriptScroll.LayoutOrder = 3
	corner(scriptScroll, 4)
	stroke(scriptScroll, Color3.fromRGB(60, 62, 75), 1)
	scriptScroll.Parent = bg

	local scriptPad = Instance.new("UIPadding")
	scriptPad.PaddingTop = UDim.new(0, 10)
	scriptPad.PaddingBottom = UDim.new(0, 10)
	scriptPad.PaddingLeft = UDim.new(0, 12)
	scriptPad.PaddingRight = UDim.new(0, 12)
	scriptPad.Parent = scriptScroll

	local scriptBox = Instance.new("TextBox")
	scriptBox.BackgroundTransparency = 1
	scriptBox.BorderSizePixel = 0
	scriptBox.TextColor3 = Color3.fromRGB(220, 220, 230)
	scriptBox.Font = Enum.Font.Code
	scriptBox.TextSize = 11
	scriptBox.TextXAlignment = Enum.TextXAlignment.Left
	scriptBox.TextYAlignment = Enum.TextYAlignment.Top
	scriptBox.TextWrapped = false
	scriptBox.MultiLine = true
	scriptBox.ClearTextOnFocus = false
	scriptBox.TextEditable = false
	scriptBox.Text = PROXY_WORKER_JS
	scriptBox.Size = UDim2.new(1, 0, 0, 0)
	scriptBox.AutomaticSize = Enum.AutomaticSize.Y
	scriptBox.Parent = scriptScroll

	local actionRow = Instance.new("Frame")
	actionRow.BackgroundTransparency = 1
	actionRow.Size = UDim2.new(1, 0, 0, 36)
	actionRow.LayoutOrder = 4
	actionRow.Parent = bg

	local actionList = Instance.new("UIListLayout")
	actionList.FillDirection = Enum.FillDirection.Horizontal
	actionList.Padding = UDim.new(0, 10)
	actionList.HorizontalAlignment = Enum.HorizontalAlignment.Right
	actionList.SortOrder = Enum.SortOrder.LayoutOrder
	actionList.Parent = actionRow

	local copyBtn = makeButton("Select all", actionRow)
	copyBtn.LayoutOrder = 1
	copyBtn.Size = UDim2.new(0, 130, 0, 32)
	copyBtn.TextSize = 12
	copyBtn.BackgroundColor3 = Color3.fromRGB(70, 100, 130)
	copyBtn.MouseButton1Click:Connect(function()
		-- setclipboard is unreliable in plugin context; the reliable path is
		-- to focus the box with the full text selected so the user can hit
		-- Ctrl+C themselves. Same pattern as the Library copy buttons.
		scriptBox:CaptureFocus()
		scriptBox.CursorPosition = #scriptBox.Text + 1
		scriptBox.SelectionStart = 1
		if setclipboard then
			pcall(setclipboard, PROXY_WORKER_JS)
		end
	end)

	local closeBtn = makeButton("Close", actionRow)
	closeBtn.LayoutOrder = 2
	closeBtn.Size = UDim2.new(0, 100, 0, 32)
	closeBtn.TextSize = 12
	closeBtn.BackgroundColor3 = Color3.fromRGB(80, 140, 90)
	closeBtn.MouseButton1Click:Connect(function()
		w:Destroy()
	end)
end

-- Upload settings dialog. Three cards (API key, Creator, Proxy mode) inside
-- a scrolling body, with a live status banner up top and a fixed action row
-- at the bottom. The banner is the user's at-a-glance readiness check: it
-- shows missing-X amber while fields are empty/invalid and flips to a green
-- "Ready" once everything required is set. Proxy mode is a hybrid: the
-- bundled DEFAULT_PROXY_URL covers most buyers; switching the cycle to
-- "Custom" reveals a Worker URL field plus a "Show proxy script" sub-dialog
-- for buyers who want to self-host.
--
-- `opts.initial` seeds the form (current config from OpenCloud.getConfig).
-- `opts.onSave` is called with the new config dict and is responsible for
-- persisting + acknowledging in the status bar (init.server.luau wires this).
-- `opts.getStudioUserId` returns the Studio user's UserId (via
-- StudioService:GetUserId() in init.server.luau) so "Use my Studio account"
-- can auto-fill the field for the common case.
function Dialogs.showUploadSettings(plugin, ui, opts: {
	initial: { apiKey: string, creatorType: string, creatorId: string, proxyUrl: string },
	onSave: ({ apiKey: string, creatorType: string, creatorId: string, proxyUrl: string }) -> (),
	getStudioUserId: (() -> number?)?,
})
	local corner = ui.corner
	local stroke = ui.stroke
	local makeButton = ui.makeButton
	local makeTextBox = ui.makeTextBox
	local makeCycle = ui.makeCycle

	local W, H = 580, 660
	local info = DockWidgetPluginGuiInfo.new(
		Enum.InitialDockState.Float,
		true, true,
		W, H, W, H
	)
	local w = plugin:CreateDockWidgetPluginGui("PixelForgeUploadSettings", info)
	w.Title = "PixelForge - Upload settings"
	w.Name = "PixelForgeUploadSettings"

	-- Palette pulled out as locals so banner/state transitions stay readable.
	local CARD_BG = Color3.fromRGB(38, 40, 48)
	local CARD_BORDER = Color3.fromRGB(60, 62, 75)
	local LABEL_MUTED = Color3.fromRGB(170, 180, 200)
	local LABEL_BRIGHT = Color3.fromRGB(220, 220, 230)
	local LABEL_DIM = Color3.fromRGB(150, 152, 165)
	local CODE_LINK = Color3.fromRGB(150, 200, 240)
	local OK_BG = Color3.fromRGB(60, 110, 75)
	local OK_BORDER = Color3.fromRGB(110, 180, 130)
	local WARN_BG = Color3.fromRGB(120, 85, 40)
	local WARN_BORDER = Color3.fromRGB(220, 170, 90)

	local bg = Instance.new("Frame")
	bg.BackgroundColor3 = Color3.fromRGB(28, 30, 36)
	bg.BorderSizePixel = 0
	bg.Size = UDim2.fromScale(1, 1)
	bg.Parent = w

	local outerPad = Instance.new("UIPadding")
	outerPad.PaddingTop = UDim.new(0, 16)
	outerPad.PaddingBottom = UDim.new(0, 16)
	outerPad.PaddingLeft = UDim.new(0, 20)
	outerPad.PaddingRight = UDim.new(0, 20)
	outerPad.Parent = bg

	-- ===== Top-level layout =====
	-- The body is a ScrollingFrame sized to fill the space between the banner
	-- (top, fixed) and the action row (bottom, fixed). Cards grow as needed
	-- (Custom proxy mode is taller than Default); if the dialog is squashed
	-- the user can still scroll to reach Save.

	local banner = Instance.new("Frame")
	banner.BackgroundColor3 = WARN_BG
	banner.BorderSizePixel = 0
	banner.Size = UDim2.new(1, 0, 0, 42)
	banner.AnchorPoint = Vector2.new(0, 0)
	banner.Position = UDim2.new(0, 0, 0, 0)
	corner(banner, 6)
	local bannerStroke = stroke(banner, WARN_BORDER, 1)
	banner.Parent = bg

	local bannerIcon = Instance.new("TextLabel")
	bannerIcon.BackgroundTransparency = 1
	bannerIcon.Font = Enum.Font.GothamBold
	bannerIcon.TextSize = 16
	bannerIcon.TextColor3 = Color3.fromRGB(240, 240, 240)
	bannerIcon.Text = "!"
	bannerIcon.Size = UDim2.new(0, 28, 1, 0)
	bannerIcon.Position = UDim2.new(0, 8, 0, 0)
	bannerIcon.Parent = banner

	local bannerLabel = Instance.new("TextLabel")
	bannerLabel.BackgroundTransparency = 1
	bannerLabel.Font = Enum.Font.GothamMedium
	bannerLabel.TextSize = 13
	bannerLabel.TextColor3 = Color3.fromRGB(240, 240, 240)
	bannerLabel.TextXAlignment = Enum.TextXAlignment.Left
	bannerLabel.TextYAlignment = Enum.TextYAlignment.Center
	bannerLabel.Text = ""
	bannerLabel.Size = UDim2.new(1, -44, 1, 0)
	bannerLabel.Position = UDim2.new(0, 40, 0, 0)
	bannerLabel.Parent = banner

	local actionRow = Instance.new("Frame")
	actionRow.BackgroundTransparency = 1
	actionRow.AnchorPoint = Vector2.new(0, 1)
	actionRow.Position = UDim2.new(0, 0, 1, 0)
	actionRow.Size = UDim2.new(1, 0, 0, 40)
	actionRow.Parent = bg

	local actionList = Instance.new("UIListLayout")
	actionList.FillDirection = Enum.FillDirection.Horizontal
	actionList.Padding = UDim.new(0, 10)
	actionList.HorizontalAlignment = Enum.HorizontalAlignment.Right
	actionList.VerticalAlignment = Enum.VerticalAlignment.Center
	actionList.SortOrder = Enum.SortOrder.LayoutOrder
	actionList.Parent = actionRow

	-- Scrolling body. Top inset = banner.Size.Y + gap; bottom inset = action.Size.Y + gap.
	-- Keeping the gap explicit (vs UIListLayout) avoids ScrollingFrame's quirks
	-- with sibling Frames inside a layout.
	local BODY_TOP = 42 + 12
	local BODY_BOTTOM = 40 + 12
	local body = Instance.new("ScrollingFrame")
	body.BackgroundTransparency = 1
	body.BorderSizePixel = 0
	body.Position = UDim2.new(0, 0, 0, BODY_TOP)
	body.Size = UDim2.new(1, 0, 1, -BODY_TOP - BODY_BOTTOM)
	body.CanvasSize = UDim2.new()
	body.AutomaticCanvasSize = Enum.AutomaticSize.Y
	body.ScrollBarThickness = 6
	body.ScrollBarImageColor3 = Color3.fromRGB(80, 80, 90)
	body.Parent = bg

	local bodyList = Instance.new("UIListLayout")
	bodyList.Padding = UDim.new(0, 12)
	bodyList.SortOrder = Enum.SortOrder.LayoutOrder
	bodyList.Parent = body

	-- ===== Card helper: titled card with auto-sized content =====
	-- All three sections share the same outer chrome; pulling it out keeps the
	-- per-section code focused on its actual fields. Returns the inner content
	-- container, which already has its own UIListLayout.
	local function makeCardInline(headerText: string, order: number)
		local card = Instance.new("Frame")
		card.BackgroundColor3 = CARD_BG
		card.BorderSizePixel = 0
		card.Size = UDim2.new(1, 0, 0, 0)
		card.AutomaticSize = Enum.AutomaticSize.Y
		card.LayoutOrder = order
		corner(card, 6)
		stroke(card, CARD_BORDER, 1)
		card.Parent = body
		local p = Instance.new("UIPadding")
		p.PaddingTop = UDim.new(0, 12)
		p.PaddingBottom = UDim.new(0, 12)
		p.PaddingLeft = UDim.new(0, 14)
		p.PaddingRight = UDim.new(0, 14)
		p.Parent = card
		local l = Instance.new("UIListLayout")
		l.Padding = UDim.new(0, 8)
		l.SortOrder = Enum.SortOrder.LayoutOrder
		l.Parent = card
		local h = Instance.new("TextLabel")
		h.BackgroundTransparency = 1
		h.Font = Enum.Font.GothamBold
		h.TextSize = 12
		h.TextColor3 = LABEL_MUTED
		h.TextXAlignment = Enum.TextXAlignment.Left
		h.Text = headerText
		h.Size = UDim2.new(1, 0, 0, 16)
		h.LayoutOrder = -1
		h.Parent = card
		return card
	end

	local function makeWrappedText(parent: Instance, text: string, color: Color3, order: number, sizePt: number?)
		local t = Instance.new("TextLabel")
		t.BackgroundTransparency = 1
		t.Font = Enum.Font.Gotham
		t.TextSize = sizePt or 12
		t.TextColor3 = color
		t.TextXAlignment = Enum.TextXAlignment.Left
		t.TextYAlignment = Enum.TextYAlignment.Top
		t.TextWrapped = true
		t.Text = text
		t.Size = UDim2.new(1, 0, 0, 0)
		t.AutomaticSize = Enum.AutomaticSize.Y
		t.LayoutOrder = order
		t.Parent = parent
		return t
	end

	local function padTextBox(tb: TextBox)
		tb.ClipsDescendants = true
		tb.TextXAlignment = Enum.TextXAlignment.Left
		local p = Instance.new("UIPadding")
		p.PaddingLeft = UDim.new(0, 8)
		p.PaddingRight = UDim.new(0, 8)
		p.Parent = tb
	end

	-- ===== Card 1: API key =====
	local apiCard = makeCardInline("API KEY", 1)

	makeWrappedText(apiCard, "Your Roblox Open Cloud key, scoped to asset:write for your user or group.", LABEL_BRIGHT, 1)

	local keyBox = makeTextBox(opts.initial.apiKey, apiCard, 100)
	keyBox.Size = UDim2.new(1, 0, 0, 28)
	keyBox.LayoutOrder = 2
	keyBox.PlaceholderText = "Paste your asset:write API key here"
	keyBox.PlaceholderColor3 = Color3.fromRGB(120, 122, 135)
	keyBox.TextSize = 12
	padTextBox(keyBox)

	makeWrappedText(apiCard, "Where to get one:", LABEL_MUTED, 3, 11)

	local apiUrlBox = Instance.new("TextBox")
	apiUrlBox.BackgroundColor3 = Color3.fromRGB(28, 30, 36)
	apiUrlBox.BorderSizePixel = 0
	apiUrlBox.TextColor3 = CODE_LINK
	apiUrlBox.Font = Enum.Font.Code
	apiUrlBox.TextSize = 12
	apiUrlBox.TextXAlignment = Enum.TextXAlignment.Left
	apiUrlBox.Text = "https://create.roblox.com/dashboard/credentials"
	apiUrlBox.ClearTextOnFocus = false
	apiUrlBox.TextEditable = false
	apiUrlBox.ClipsDescendants = true
	apiUrlBox.Size = UDim2.new(1, 0, 0, 24)
	apiUrlBox.LayoutOrder = 4
	local apiUrlPad = Instance.new("UIPadding")
	apiUrlPad.PaddingLeft = UDim.new(0, 8)
	apiUrlPad.PaddingRight = UDim.new(0, 8)
	apiUrlPad.Parent = apiUrlBox
	corner(apiUrlBox, 4)
	apiUrlBox.Parent = apiCard

	makeWrappedText(apiCard, "Create a key, add the \"asset\" API and check \"asset:write\", pick your User or Group as the creator, set IP Address to 0.0.0.0/0, then Save & Generate and copy the key.", LABEL_DIM, 5, 11)

	-- Forward declarations: cycles need onChange callbacks at construction
	-- time, but those callbacks call the refresh helpers, which need the
	-- card widgets to already exist. Declaring them up here keeps the
	-- factories below in natural top-to-bottom order without a chicken-
	-- and-egg between "widget references" and "behaviour over widgets".
	local refreshIdLabel: () -> ()
	local refreshProxyMode: () -> ()
	local refreshBanner: () -> ()

	-- ===== Card 2: Creator =====
	local creatorCard = makeCardInline("CREATOR", 2)

	makeWrappedText(creatorCard, "Whose account the uploaded icons belong to. Must match the user or group your API key is scoped for.", LABEL_BRIGHT, 1)

	local cycle = makeCycle(creatorCard, {
		label = "Upload as",
		options = { "User", "Group" },
		default = (opts.initial.creatorType == "group") and "Group" or "User",
		onChange = function()
			refreshIdLabel()
			refreshBanner()
		end,
	})
	cycle.frame.LayoutOrder = 2

	local idLabel = Instance.new("TextLabel")
	idLabel.BackgroundTransparency = 1
	idLabel.Font = Enum.Font.Gotham
	idLabel.TextSize = 12
	idLabel.TextColor3 = LABEL_MUTED
	idLabel.TextXAlignment = Enum.TextXAlignment.Left
	idLabel.Text = "User ID"
	idLabel.Size = UDim2.new(1, 0, 0, 16)
	idLabel.LayoutOrder = 3
	idLabel.Parent = creatorCard

	local idRow = Instance.new("Frame")
	idRow.BackgroundTransparency = 1
	idRow.Size = UDim2.new(1, 0, 0, 30)
	idRow.LayoutOrder = 4
	idRow.Parent = creatorCard

	local idBox = makeTextBox(opts.initial.creatorId, idRow, 0)
	idBox.Size = UDim2.new(1, -170, 0, 28)
	idBox.PlaceholderText = "Numeric id"
	idBox.PlaceholderColor3 = Color3.fromRGB(120, 122, 135)
	padTextBox(idBox)

	local useMineBtn = makeButton("Use my Studio account", idRow)
	useMineBtn.AnchorPoint = Vector2.new(1, 0)
	useMineBtn.Position = UDim2.new(1, 0, 0, 0)
	useMineBtn.Size = UDim2.new(0, 160, 0, 28)
	useMineBtn.TextSize = 12
	useMineBtn.BackgroundColor3 = Color3.fromRGB(70, 100, 130)

	-- ===== Card 3: Proxy mode (advanced) =====
	local proxyCard = makeCardInline("UPLOAD PROXY  (advanced)", 3)

	makeWrappedText(proxyCard, "Roblox blocks plugins from calling apis.roblox.com directly, so PixelForge routes uploads through a small Cloudflare Worker. Most buyers can leave this on \"PixelForge default\" and ignore it.", LABEL_BRIGHT, 1)

	local initialProxyIsCustom = (opts.initial.proxyUrl ~= "")
	local proxyCycle = makeCycle(proxyCard, {
		label = "Mode",
		options = { "PixelForge default", "Custom" },
		default = if initialProxyIsCustom then "Custom" else "PixelForge default",
		onChange = function()
			refreshProxyMode()
			refreshBanner()
		end,
	})
	proxyCycle.frame.LayoutOrder = 2

	-- Status line under the cycle, sized to wrap. Its content swaps depending
	-- on mode: friendly note when default, hint to paste a URL when custom.
	local proxyModeNote = makeWrappedText(proxyCard, "", LABEL_DIM, 3, 11)

	local customRow = Instance.new("Frame")
	customRow.BackgroundTransparency = 1
	customRow.Size = UDim2.new(1, 0, 0, 0)
	customRow.AutomaticSize = Enum.AutomaticSize.Y
	customRow.LayoutOrder = 4
	customRow.Parent = proxyCard

	local customList = Instance.new("UIListLayout")
	customList.Padding = UDim.new(0, 6)
	customList.SortOrder = Enum.SortOrder.LayoutOrder
	customList.Parent = customRow

	local customUrlLabel = Instance.new("TextLabel")
	customUrlLabel.BackgroundTransparency = 1
	customUrlLabel.Font = Enum.Font.Gotham
	customUrlLabel.TextSize = 12
	customUrlLabel.TextColor3 = LABEL_MUTED
	customUrlLabel.TextXAlignment = Enum.TextXAlignment.Left
	customUrlLabel.Text = "Worker URL"
	customUrlLabel.Size = UDim2.new(1, 0, 0, 16)
	customUrlLabel.LayoutOrder = 1
	customUrlLabel.Parent = customRow

	local proxyBox = makeTextBox(opts.initial.proxyUrl, customRow, 100)
	proxyBox.Size = UDim2.new(1, 0, 0, 28)
	proxyBox.LayoutOrder = 2
	proxyBox.PlaceholderText = "https://your-worker.<your-subdomain>.workers.dev"
	proxyBox.PlaceholderColor3 = Color3.fromRGB(120, 122, 135)
	proxyBox.TextSize = 12
	padTextBox(proxyBox)

	local showScriptBtn = makeButton("Show proxy script", customRow)
	showScriptBtn.Size = UDim2.new(0, 200, 0, 28)
	showScriptBtn.LayoutOrder = 3
	showScriptBtn.TextSize = 12
	showScriptBtn.BackgroundColor3 = Color3.fromRGB(70, 100, 130)
	showScriptBtn.MouseButton1Click:Connect(function()
		Dialogs.showProxyScript(plugin, ui)
	end)

	-- ===== Status banner logic =====
	-- Re-evaluated whenever any input changes. Walks the fields in order so
	-- the user gets one concrete next step rather than a soup of complaints.

	local function setBanner(ok: boolean, text: string)
		if ok then
			banner.BackgroundColor3 = OK_BG
			bannerStroke.Color = OK_BORDER
			bannerIcon.Text = "✓"
		else
			banner.BackgroundColor3 = WARN_BG
			bannerStroke.Color = WARN_BORDER
			bannerIcon.Text = "!"
		end
		bannerLabel.Text = text
	end

	refreshBanner = function()
		local key = keyBox.Text:gsub("^%s+", ""):gsub("%s+$", "")
		local id = idBox.Text:gsub("^%s+", ""):gsub("%s+$", "")
		local mode = proxyCycle.getValue()
		local proxy = proxyBox.Text:gsub("^%s+", ""):gsub("%s+$", "")
		if key == "" then
			setBanner(false, "Paste your Roblox Open Cloud API key.")
			return
		end
		if id == "" then
			setBanner(false, "Enter your numeric " .. (cycle.getValue() == "Group" and "group" or "user") .. " ID.")
			return
		end
		if not tonumber(id) then
			setBanner(false, "Creator ID must be numeric.")
			return
		end
		if mode == "Custom" and proxy == "" then
			setBanner(false, "Paste your worker URL or switch the proxy back to PixelForge default.")
			return
		end
		local via = if mode == "Custom" then "your custom Cloudflare Worker" else "the PixelForge hosted proxy"
		setBanner(true, "Ready. Uploads will go through " .. via .. ".")
	end

	refreshIdLabel = function()
		local userMode = cycle.getValue() ~= "Group"
		idLabel.Text = if userMode then "User ID" else "Group ID"
		-- "Use my account" only makes sense for User mode (Group ids aren't a
		-- 1:1 with the Studio user). Hide and reclaim the space for the box.
		useMineBtn.Visible = userMode
		idBox.Size = if userMode then UDim2.new(1, -170, 0, 28) else UDim2.new(1, 0, 0, 28)
	end

	refreshProxyMode = function()
		local custom = proxyCycle.getValue() == "Custom"
		customRow.Visible = custom
		proxyModeNote.Text = if custom
			then "Paste your worker URL below. Click \"Show proxy script\" to see the script you need to deploy."
			else "Using the PixelForge-hosted Cloudflare Worker. No setup needed; works out of the box."
	end

	keyBox.FocusLost:Connect(refreshBanner)
	idBox.FocusLost:Connect(refreshBanner)
	proxyBox.FocusLost:Connect(refreshBanner)

	useMineBtn.MouseButton1Click:Connect(function()
		local fn = opts.getStudioUserId
		local uid: number? = if fn then fn() else nil
		if uid and uid > 0 then
			idBox.Text = tostring(uid)
			-- fireChange=true so the cycle's onChange runs the refreshes for us.
			cycle.setValue("User", true)
		end
	end)

	-- Initial paint.
	refreshIdLabel()
	refreshProxyMode()
	refreshBanner()

	-- ===== Action row =====

	local cancelBtn = makeButton("Cancel", actionRow)
	cancelBtn.LayoutOrder = 1
	cancelBtn.Size = UDim2.new(0, 110, 0, 36)
	cancelBtn.MouseButton1Click:Connect(function()
		w:Destroy()
	end)

	local saveBtn = makeButton("Save & close", actionRow)
	saveBtn.LayoutOrder = 2
	saveBtn.Size = UDim2.new(0, 160, 0, 36)
	saveBtn.BackgroundColor3 = Color3.fromRGB(80, 140, 90)
	saveBtn.MouseButton1Click:Connect(function()
		-- Default proxy mode persists as proxyUrl = "" (the convention in
		-- OpenCloud.luau for "use the bundled default"). Custom mode persists
		-- whatever the user pasted.
		local effectiveProxy = if proxyCycle.getValue() == "Custom"
			then (proxyBox.Text:gsub("^%s+", ""):gsub("%s+$", ""))
			else ""
		local cfg = {
			apiKey = (keyBox.Text:gsub("^%s+", ""):gsub("%s+$", "")),
			creatorType = if cycle.getValue() == "Group" then "group" else "user",
			creatorId = (idBox.Text:gsub("^%s+", ""):gsub("%s+$", "")),
			proxyUrl = effectiveProxy,
		}
		opts.onSave(cfg)
		w:Destroy()
	end)
end

return Dialogs
