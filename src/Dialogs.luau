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

-- First-run welcome that nudges the user to enable the Studio Beta required
-- by CreateAssetAsync. Caller is responsible for the "show only once" gating.
function Dialogs.showWelcome(plugin, ui)
	local corner = ui.corner
	local stroke = ui.stroke
	local makeButton = ui.makeButton

	-- Size pinned to content. DockWidgetPluginGui has no API to fully lock
	-- resize, but min == initial prevents the user from shrinking it.
	local W, H = 460, 260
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
	heading.Text = "Important: enable this Studio Beta"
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
	body.Text = "Open  File → Beta Features  and enable\n\"Allow CreateAssetAsync to be used in Studio\", then restart Studio.\n\nWithout this beta enabled, the Upload to Roblox button will not work."
	body.Size = UDim2.new(1, 0, 0, 0)
	body.AutomaticSize = Enum.AutomaticSize.Y
	body.Parent = card

	local btn = makeButton("Got it", bg)
	btn.LayoutOrder = 4
	btn.Size = UDim2.new(0, 140, 0, 36)
	btn.BackgroundColor3 = Color3.fromRGB(80, 140, 90)
	btn.MouseButton1Click:Connect(function()
		w:Destroy()
	end)
end

return Dialogs
