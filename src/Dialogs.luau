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
	local W, H = 480, 370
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
	heading.Text = "Optional, but highly recommended: the Uploader"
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
	body.Text = "Capturing and editing work right away. You don't need anything else to use PixelForge.\n\nFor the best experience we strongly recommend the free PixelForge Uploader: one click sends a finished icon straight to Roblox, or saves a clean PNG, with nothing left behind. It runs with one command (see Upload settings; needs Node.js) and asks for your Open Cloud key just once.\n\nNo Uploader? You can still save icons as files with a couple of manual steps."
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
	betaBody.Text = "Uploading is done by a small free tool you run on your computer with one command (see Upload settings; needs Node.js). It asks for your Open Cloud API key the first time, then uploads your icons for you. Capturing and editing don't need it."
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

-- Terminal command that runs the PixelForge Uploader (published to npm;
-- needs Node.js). Shown in the helper dialog for the user to copy. EDIT THIS
-- if you publish under a different npm name. The server's source is in helper/.
local HELPER_RUN_COMMAND = "npx pixelforge-uploader"

-- The single upload-setup dialog: explains the local Uploader, shows the
-- `npx` command to run, and a live "is it running?" check. All upload config
-- (API key, creator) lives in the Uploader itself, so there's nothing to fill
-- in here. `opts.isRunning` (optional) pings it for the status indicator.
function Dialogs.showHelperApp(plugin, ui, opts: { isRunning: (() -> boolean)? }?)
	local corner = ui.corner
	local makeButton = ui.makeButton
	opts = opts or {}

	local W, H = 560, 345
	local info = DockWidgetPluginGuiInfo.new(
		Enum.InitialDockState.Float,
		true, true,
		W, H, W, H
	)
	local w = plugin:CreateDockWidgetPluginGui("PixelForgeHelperApp", info)
	w.Title = "PixelForge - Uploader"
	w.Name = "PixelForgeHelperApp"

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
	title.Text = "Run the PixelForge Uploader"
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
	intro.Text = "Uploading to Roblox and saving icons as PNG files both use a small free tool you run on your own computer with one command. (Capturing and editing don't need it.)\n\n1. Install Node.js from nodejs.org (one-time).\n2. Open Terminal (Mac) or Command Prompt (Windows), paste the command below, and press Enter.\n3. The first time, it asks for your Open Cloud API key and your user or group id.\n4. Keep that window open, then capture and click Upload or Save PNG to disk.\n\nYour API key stays on your computer and is sent only to Roblox."
	intro.Size = UDim2.new(1, 0, 0, 0)
	intro.AutomaticSize = Enum.AutomaticSize.Y
	intro.LayoutOrder = 2
	intro.Parent = bg

	local linkLabel = Instance.new("TextLabel")
	linkLabel.BackgroundTransparency = 1
	linkLabel.Font = Enum.Font.Gotham
	linkLabel.TextSize = 12
	linkLabel.TextColor3 = Color3.fromRGB(150, 152, 165)
	linkLabel.TextXAlignment = Enum.TextXAlignment.Left
	linkLabel.Text = "Run this in a terminal:"
	linkLabel.Size = UDim2.new(1, 0, 0, 16)
	linkLabel.LayoutOrder = 3
	linkLabel.Parent = bg

	-- Selectable, read-only URL the user copies and opens in a browser.
	local urlBox = Instance.new("TextBox")
	urlBox.BackgroundColor3 = Color3.fromRGB(20, 22, 28)
	urlBox.BorderSizePixel = 0
	urlBox.TextColor3 = Color3.fromRGB(120, 170, 240)
	urlBox.Font = Enum.Font.Code
	urlBox.TextSize = 12
	urlBox.TextXAlignment = Enum.TextXAlignment.Left
	urlBox.Text = HELPER_RUN_COMMAND
	urlBox.ClearTextOnFocus = false
	urlBox.TextEditable = false
	urlBox.ClipsDescendants = true
	urlBox.Size = UDim2.new(1, 0, 0, 28)
	urlBox.LayoutOrder = 4
	local urlPad = Instance.new("UIPadding")
	urlPad.PaddingLeft = UDim.new(0, 8)
	urlPad.PaddingRight = UDim.new(0, 8)
	urlPad.Parent = urlBox
	corner(urlBox, 4)
	urlBox.Parent = bg

	-- Live status: pings the server and reflects whether it's running.
	local helperStatus = Instance.new("TextLabel")
	helperStatus.BackgroundTransparency = 1
	helperStatus.Font = Enum.Font.Gotham
	helperStatus.TextSize = 12
	helperStatus.TextColor3 = Color3.fromRGB(150, 152, 165)
	helperStatus.TextXAlignment = Enum.TextXAlignment.Left
	helperStatus.TextWrapped = true
	helperStatus.Text = "Checking…"
	helperStatus.Size = UDim2.new(1, 0, 0, 0)
	helperStatus.AutomaticSize = Enum.AutomaticSize.Y
	helperStatus.LayoutOrder = 5
	helperStatus.Parent = bg

	local function refreshStatus()
		local running = false
		if opts.isRunning then
			local ok, res = pcall(opts.isRunning)
			running = ok and res == true
		end
		if running then
			helperStatus.Text = "Uploader is running. You're good to upload or save PNGs."
			helperStatus.TextColor3 = Color3.fromRGB(120, 200, 130)
		else
			helperStatus.Text = "Not running yet. Run the command above, then click Check connection."
			helperStatus.TextColor3 = Color3.fromRGB(210, 170, 90)
		end
	end

	local actionRow = Instance.new("Frame")
	actionRow.BackgroundTransparency = 1
	actionRow.Size = UDim2.new(1, 0, 0, 36)
	actionRow.LayoutOrder = 6
	actionRow.Parent = bg

	local actionList = Instance.new("UIListLayout")
	actionList.FillDirection = Enum.FillDirection.Horizontal
	actionList.Padding = UDim.new(0, 10)
	actionList.HorizontalAlignment = Enum.HorizontalAlignment.Right
	actionList.SortOrder = Enum.SortOrder.LayoutOrder
	actionList.Parent = actionRow

	local checkBtn = makeButton("Check connection", actionRow)
	checkBtn.LayoutOrder = 1
	checkBtn.Size = UDim2.new(0, 160, 0, 32)
	checkBtn.TextSize = 12
	checkBtn.BackgroundColor3 = Color3.fromRGB(80, 84, 100)
	checkBtn.MouseButton1Click:Connect(function()
		helperStatus.Text = "Checking…"
		task.defer(refreshStatus)
	end)

	local copyBtn = makeButton("Copy command", actionRow)
	copyBtn.LayoutOrder = 2
	copyBtn.Size = UDim2.new(0, 150, 0, 32)
	copyBtn.TextSize = 12
	copyBtn.BackgroundColor3 = Color3.fromRGB(70, 100, 130)
	copyBtn.MouseButton1Click:Connect(function()
		-- setclipboard is unreliable in plugin context; fall back to focusing
		-- the box with the command selected so the user can Ctrl+C it.
		urlBox:CaptureFocus()
		urlBox.CursorPosition = #urlBox.Text + 1
		urlBox.SelectionStart = 1
		if setclipboard then
			pcall(setclipboard, HELPER_RUN_COMMAND)
		end
	end)

	local closeBtn = makeButton("Close", actionRow)
	closeBtn.LayoutOrder = 3
	closeBtn.Size = UDim2.new(0, 90, 0, 32)
	closeBtn.TextSize = 12
	closeBtn.BackgroundColor3 = Color3.fromRGB(80, 140, 90)
	closeBtn.MouseButton1Click:Connect(function()
		w:Destroy()
	end)

	-- Defer the first ping so the dialog appears instantly.
	task.defer(refreshStatus)
end


-- Steps for the in-Studio "Export Selection" fallback (no Uploader needed). The
-- export object has already been created + selected by the caller. `opts`:
--   onRemove()      -- delete the export object from ServerStorage
--   onUseUploader() -- open the Uploader dialog (the easier, one-click path)
function Dialogs.showManualExport(plugin, ui, opts: { onRemove: (() -> ())?, onUseUploader: (() -> ())?, firstRun: boolean? }?)
	local corner = ui.corner
	local stroke = ui.stroke
	local makeButton = ui.makeButton
	opts = opts or {}
	local firstRun = opts.firstRun == true

	-- The first-run banner adds height; give it room.
	local W, H = 560, firstRun and 340 or 280
	local info = DockWidgetPluginGuiInfo.new(Enum.InitialDockState.Float, true, true, W, H, W, H)
	local w = plugin:CreateDockWidgetPluginGui("PixelForgeManualExport", info)
	w.Title = "PixelForge - Save as a file"
	w.Name = "PixelForgeManualExport"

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
	title.Text = "Save as a file (no Uploader needed)"
	title.Size = UDim2.new(1, 0, 0, 0)
	title.AutomaticSize = Enum.AutomaticSize.Y
	title.LayoutOrder = 1
	title.Parent = bg

	-- First time only: explain why running the Uploader is the better path.
	if firstRun then
		local banner = Instance.new("Frame")
		banner.BackgroundColor3 = Color3.fromRGB(40, 38, 32)
		banner.BorderSizePixel = 0
		banner.Size = UDim2.new(1, 0, 0, 0)
		banner.AutomaticSize = Enum.AutomaticSize.Y
		banner.LayoutOrder = 2
		corner(banner, 6)
		stroke(banner, Color3.fromRGB(200, 160, 70), 1)
		banner.Parent = bg

		local bpad = Instance.new("UIPadding")
		bpad.PaddingTop = UDim.new(0, 10); bpad.PaddingBottom = UDim.new(0, 10)
		bpad.PaddingLeft = UDim.new(0, 12); bpad.PaddingRight = UDim.new(0, 12)
		bpad.Parent = banner

		local blist = Instance.new("UIListLayout")
		blist.Padding = UDim.new(0, 4)
		blist.SortOrder = Enum.SortOrder.LayoutOrder
		blist.Parent = banner

		local bhead = Instance.new("TextLabel")
		bhead.BackgroundTransparency = 1
		bhead.Font = Enum.Font.GothamBold
		bhead.TextSize = 13
		bhead.TextColor3 = Color3.fromRGB(220, 180, 100)
		bhead.TextXAlignment = Enum.TextXAlignment.Left
		bhead.TextWrapped = true
		bhead.Text = "The PixelForge Uploader isn't running"
		bhead.Size = UDim2.new(1, 0, 0, 0)
		bhead.AutomaticSize = Enum.AutomaticSize.Y
		bhead.LayoutOrder = 1
		bhead.Parent = banner

		local bbody = Instance.new("TextLabel")
		bbody.BackgroundTransparency = 1
		bbody.Font = Enum.Font.Gotham
		bbody.TextSize = 12
		bbody.TextColor3 = Color3.fromRGB(220, 220, 230)
		bbody.TextXAlignment = Enum.TextXAlignment.Left
		bbody.TextYAlignment = Enum.TextYAlignment.Top
		bbody.TextWrapped = true
		bbody.Text = "It's the recommended way to get icons out: one click saves a clean PNG (or uploads straight to Roblox) with no extra files and nothing left in your place. Set it up under Upload settings; it's a one-time, one-command setup.\n\nYou don't have it running now, so the steps below export the icon using Studio alone."
		bbody.Size = UDim2.new(1, 0, 0, 0)
		bbody.AutomaticSize = Enum.AutomaticSize.Y
		bbody.LayoutOrder = 2
		bbody.Parent = banner
	end

	local steps = Instance.new("TextLabel")
	steps.BackgroundTransparency = 1
	steps.Font = Enum.Font.Gotham
	steps.TextSize = 12
	steps.TextColor3 = Color3.fromRGB(220, 220, 230)
	steps.TextXAlignment = Enum.TextXAlignment.Left
	steps.TextYAlignment = Enum.TextYAlignment.Top
	steps.TextWrapped = true
	steps.Text = "Your icon is ready in the Explorer, under ServerStorage → __PIXELFORGE, and it's already selected.\n\nTo save it as a PNG:\n1. In the Explorer, right-click the selected object.\n2. Choose \"Export Selection\" and save it as a .obj file, wherever you like.\n3. Your transparent PNG is the file ending in _diff.png, in that same folder. (You can ignore the .obj and .mtl files.)\n\nClick \"Remove object\" below when you're done, so it doesn't get saved into your place."
	steps.Size = UDim2.new(1, 0, 0, 0)
	steps.AutomaticSize = Enum.AutomaticSize.Y
	steps.LayoutOrder = 3
	steps.Parent = bg

	local note = Instance.new("TextLabel")
	note.BackgroundTransparency = 1
	note.Font = Enum.Font.GothamMedium
	note.TextSize = 12
	note.TextColor3 = Color3.fromRGB(150, 200, 160)
	note.TextXAlignment = Enum.TextXAlignment.Left
	note.TextYAlignment = Enum.TextYAlignment.Top
	note.TextWrapped = true
	note.Text = "Tip: the PixelForge Uploader saves a clean PNG in one click, with no extra files and nothing left in your place. This file route is only here for when you'd rather not run it."
	note.Size = UDim2.new(1, 0, 0, 0)
	note.AutomaticSize = Enum.AutomaticSize.Y
	note.LayoutOrder = 4
	-- On first run the banner already makes the case for the Uploader, so skip
	-- the smaller tip to avoid repeating it.
	if not firstRun then
		note.Parent = bg
	end

	local actionRow = Instance.new("Frame")
	actionRow.BackgroundTransparency = 1
	actionRow.Size = UDim2.new(1, 0, 0, 36)
	actionRow.LayoutOrder = 5
	actionRow.Parent = bg

	local actionList = Instance.new("UIListLayout")
	actionList.FillDirection = Enum.FillDirection.Horizontal
	actionList.Padding = UDim.new(0, 10)
	actionList.HorizontalAlignment = Enum.HorizontalAlignment.Right
	actionList.SortOrder = Enum.SortOrder.LayoutOrder
	actionList.Parent = actionRow

	local uploaderBtn = makeButton("Upload settings", actionRow)
	uploaderBtn.LayoutOrder = 1
	uploaderBtn.Size = UDim2.new(0, 140, 0, 32)
	uploaderBtn.TextSize = 12
	uploaderBtn.BackgroundColor3 = Color3.fromRGB(80, 84, 100)
	uploaderBtn.MouseButton1Click:Connect(function()
		w:Destroy()
		if opts.onUseUploader then opts.onUseUploader() end
	end)

	local removeBtn = makeButton("Remove object", actionRow)
	removeBtn.LayoutOrder = 2
	removeBtn.Size = UDim2.new(0, 150, 0, 32)
	removeBtn.TextSize = 12
	removeBtn.BackgroundColor3 = Color3.fromRGB(150, 90, 80)
	removeBtn.MouseButton1Click:Connect(function()
		if opts.onRemove then opts.onRemove() end
		w:Destroy()
	end)

	local closeBtn = makeButton("Close", actionRow)
	closeBtn.LayoutOrder = 3
	closeBtn.Size = UDim2.new(0, 90, 0, 32)
	closeBtn.TextSize = 12
	closeBtn.BackgroundColor3 = Color3.fromRGB(80, 140, 90)
	closeBtn.MouseButton1Click:Connect(function()
		w:Destroy()
	end)
end


return Dialogs
