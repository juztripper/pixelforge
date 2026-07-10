--!nocheck
-- Crop-area overlay shown in the 3D viewport while the widget is open.
-- A ScreenGui parented to CoreGui draws a dim mask around the rectangle that
-- the icon will end up cropping to, plus a white outline on the rectangle
-- itself. Tracks viewport size every frame via RunService.RenderStepped, and
-- is disabled during capture so it doesn't bleed into the screenshot.
--
-- It also carries direct-manipulation framing grips: four corner grips that
-- zoom (orbit distance) and a centre grip that pans, so the user can frame the
-- model by dragging in the viewport instead of (or alongside) the sliders. The
-- grips write through hooks injected by bindFraming(); they go through the same
-- state + sliders the camera section uses, so capture/presets are unchanged.
-- Input works here with ordinary GuiObject events because this lives on CoreGui
-- over the 3D viewport, not in a dock widget (where InputChanged is dropped).
--
-- Extracted from init.server.luau to keep the main chunk under Luau's
-- 200-local register limit.

local CoreGui = game:GetService("CoreGui")
local RunService = game:GetService("RunService")
local Workspace = game:GetService("Workspace")
local UserInputService = game:GetService("UserInputService")
local GuiService = game:GetService("GuiService")

-- Four-way "move" arrows shown on the centre pan grip. White glyph on
-- transparent so it can be tinted via ImageColor3.
local MOVE_ICON = "rbxassetid://96794806759676"

local Overlay = {}

-- How far (px) the user drags a corner outward for the orbit distance to change
-- by one e-fold. Smaller = snappier zoom.
local ZOOM_PIXELS_PER_EFOLD = 300
-- Per-wheel-tick orbit distance multiplier (closer to 1 = finer zoom).
local WHEEL_ZOOM_STEP = 0.95
-- Degrees of yaw/pitch per screen pixel when dragging an orbit (edge) grip.
local ORBIT_DEG_PER_PIXEL = 0.35
local GRIP = 14       -- corner grip square size (px)
local ORBIT_GRIP = 16 -- edge orbit grip diameter (px)
local MOVE_GRIP = 30  -- centre pan grip diameter (px)

-- deps: state (for iconWidth/iconHeight + live framing values), stroke (UI primitive)
function Overlay.create(deps)
	local state = deps.state
	local stroke = deps.stroke

	-- Framing hooks, bound after the camera functions exist (see bindFraming).
	-- { getFrameInfo() -> (distance, radius)?, setPan(x, y), setDistance(d) }
	local hooks = nil

	local overlayGui = Instance.new("ScreenGui")
	overlayGui.Name = "PixelForgeOverlay"
	-- IgnoreGuiInset must be false so the overlay's coordinate origin matches
	-- Camera.ViewportSize (below the topbar). Otherwise the crop rectangle and
	-- dim regions get shifted up by the topbar inset.
	overlayGui.IgnoreGuiInset = false
	overlayGui.DisplayOrder = 5
	overlayGui.ResetOnSpawn = false
	overlayGui.Enabled = false
	overlayGui.Parent = CoreGui

	local overlayFrame = Instance.new("Frame")
	overlayFrame.BackgroundTransparency = 1
	overlayFrame.Size = UDim2.fromScale(1, 1)
	overlayFrame.Parent = overlayGui

	local function makeDim()
		local f = Instance.new("Frame")
		f.BackgroundColor3 = Color3.new(0, 0, 0)
		f.BackgroundTransparency = 0.55
		f.BorderSizePixel = 0
		f.Parent = overlayFrame
		return f
	end
	local dimTop = makeDim()
	local dimBottom = makeDim()
	local dimLeft = makeDim()
	local dimRight = makeDim()

	local cropOutline = Instance.new("Frame")
	cropOutline.BackgroundTransparency = 1
	cropOutline.BorderSizePixel = 0
	cropOutline.Parent = overlayFrame
	stroke(cropOutline, Color3.fromRGB(255, 255, 255), 2)

	-- --- Framing grips -------------------------------------------------------
	-- Drag state: { kind = "pan"|"zoom", startMouse, startPanX, startPanY,
	--               startOrbit, cornerDir }. nil when not dragging.
	local drag = nil
	-- Last drawn crop rectangle (viewport coords), used to gate scroll-zoom to
	-- the crop area so it doesn't hijack scrolling elsewhere in Studio.
	local lastCrop = nil

	local function beginDrag(kind, cornerDir)
		if not hooks then return end
		local dist = hooks.getFrameInfo()
		if not dist then return end
		drag = {
			kind = kind,
			startMouse = UserInputService:GetMouseLocation(),
			startPanX = state.panX,
			startPanY = state.panY,
			startOrbit = state.orbitDistance,
			startYaw = state.orbitYaw,
			startPitch = state.orbitPitch,
			cornerDir = cornerDir,
		}
	end

	-- Hover feedback shared by every grip: slight grow + full opacity so the
	-- handles telegraph that they are draggable (they used to sit inert until
	-- you happened to click one).
	local function addGripHover(g: Frame, baseSize: number, baseTransparency: number)
		g.MouseEnter:Connect(function()
			g.Size = UDim2.fromOffset(baseSize + 4, baseSize + 4)
			g.BackgroundTransparency = 0
		end)
		g.MouseLeave:Connect(function()
			g.Size = UDim2.fromOffset(baseSize, baseSize)
			g.BackgroundTransparency = baseTransparency
		end)
	end

	local function makeCornerGrip(cornerDir)
		local g = Instance.new("Frame")
		g.Size = UDim2.fromOffset(GRIP, GRIP)
		g.AnchorPoint = Vector2.new(0.5, 0.5)
		g.BackgroundColor3 = Color3.fromRGB(255, 255, 255)
		g.BorderSizePixel = 0
		g.Active = true
		g.Visible = false
		g.ZIndex = 10
		g.Parent = overlayFrame
		local c = Instance.new("UICorner")
		c.CornerRadius = UDim.new(0, 3)
		c.Parent = g
		stroke(g, Color3.fromRGB(40, 40, 40), 1)
		addGripHover(g, GRIP, 0)
		g.InputBegan:Connect(function(input)
			if input.UserInputType == Enum.UserInputType.MouseButton1 then
				beginDrag("zoom", cornerDir)
			end
		end)
		return g
	end

	local r2 = 1 / math.sqrt(2)
	local gripTL = makeCornerGrip(Vector2.new(-r2, -r2))
	local gripTR = makeCornerGrip(Vector2.new(r2, -r2))
	local gripBL = makeCornerGrip(Vector2.new(-r2, r2))
	local gripBR = makeCornerGrip(Vector2.new(r2, r2))

	-- Edge-midpoint grips that ORBIT the camera around the model: drag left/right
	-- to turn (yaw), up/down to orbit vertically (pitch). Round and tinted so they read as
	-- distinct from the square corner zoom grips. All four behave the same (dx →
	-- yaw, dy → pitch); four of them just makes the gesture reachable from any
	-- edge. Selection still works because they are small, like the other grips.
	local function makeOrbitGrip()
		local g = Instance.new("Frame")
		g.Size = UDim2.fromOffset(ORBIT_GRIP, ORBIT_GRIP)
		g.AnchorPoint = Vector2.new(0.5, 0.5)
		g.BackgroundColor3 = Color3.fromRGB(150, 200, 255)
		g.BackgroundTransparency = 0.1
		g.BorderSizePixel = 0
		g.Active = true
		g.Visible = false
		g.ZIndex = 10
		g.Parent = overlayFrame
		local c = Instance.new("UICorner")
		c.CornerRadius = UDim.new(1, 0)
		c.Parent = g
		stroke(g, Color3.fromRGB(40, 40, 40), 1)
		addGripHover(g, ORBIT_GRIP, 0.1)
		g.InputBegan:Connect(function(input)
			if input.UserInputType == Enum.UserInputType.MouseButton1 then
				beginDrag("orbit", nil)
			end
		end)
		return g
	end
	local gripT = makeOrbitGrip()
	local gripB = makeOrbitGrip()
	local gripL = makeOrbitGrip()
	local gripR = makeOrbitGrip()

	local moveGrip = Instance.new("Frame")
	moveGrip.Size = UDim2.fromOffset(MOVE_GRIP, MOVE_GRIP)
	moveGrip.AnchorPoint = Vector2.new(0.5, 0.5)
	moveGrip.BackgroundColor3 = Color3.fromRGB(255, 255, 255)
	moveGrip.BackgroundTransparency = 0.45
	moveGrip.BorderSizePixel = 0
	moveGrip.Active = true
	moveGrip.Visible = false
	moveGrip.ZIndex = 10
	moveGrip.Parent = overlayFrame
	do
		local c = Instance.new("UICorner")
		c.CornerRadius = UDim.new(1, 0)
		c.Parent = moveGrip
		stroke(moveGrip, Color3.fromRGB(40, 40, 40), 1)
		local glyph = Instance.new("ImageLabel")
		glyph.BackgroundTransparency = 1
		glyph.AnchorPoint = Vector2.new(0.5, 0.5)
		glyph.Position = UDim2.fromScale(0.5, 0.5)
		glyph.Size = UDim2.fromOffset(18, 18)
		glyph.Image = MOVE_ICON
		glyph.ImageColor3 = Color3.fromRGB(40, 40, 40)
		glyph.ScaleType = Enum.ScaleType.Fit
		glyph.ZIndex = 11
		glyph.Parent = moveGrip
	end
	addGripHover(moveGrip, MOVE_GRIP, 0.45)
	moveGrip.InputBegan:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.MouseButton1 then
			beginDrag("pan", nil)
		end
	end)

	local function updateDrag()
		if not drag or not hooks then return end
		local dist, radius = hooks.getFrameInfo()
		if not dist or not radius or radius <= 0 then return end
		local cam = Workspace.CurrentCamera
		if not cam then return end
		local vp = cam.ViewportSize
		if vp.Y <= 0 then return end
		local m = UserInputService:GetMouseLocation()
		local dx = m.X - drag.startMouse.X
		local dy = m.Y - drag.startMouse.Y
		if drag.kind == "pan" then
			-- World units per screen pixel at the model plane (FieldOfView is
			-- the vertical FOV). Then convert to pan units (a radius multiple).
			local worldPerPixel = (2 * dist * math.tan(math.rad(state.fov) / 2)) / vp.Y
			-- Drag the model to follow the cursor: panning the camera +right
			-- pushes the model left on screen, hence the inverted X sign.
			local panX = drag.startPanX - (worldPerPixel * dx) / radius
			local panY = drag.startPanY + (worldPerPixel * dy) / radius
			hooks.setPan(panX, panY)
		elseif drag.kind == "zoom" and drag.cornerDir then
			-- Outward drag along the corner's diagonal zooms in (closer camera =
			-- smaller orbit distance), like dragging a selection box larger.
			local outward = dx * drag.cornerDir.X + dy * drag.cornerDir.Y
			hooks.setDistance(drag.startOrbit * math.exp(-outward / ZOOM_PIXELS_PER_EFOLD))
		elseif drag.kind == "orbit" and hooks.setOrbit then
			-- Match Studio viewport orbit direction: the camera moves opposite the
			-- pointer around the model on both axes. Drag right -> camera left;
			-- drag up -> camera down. Orbit stays centred on the model.
			local yaw = drag.startYaw - dx * ORBIT_DEG_PER_PIXEL
			local pitch = drag.startPitch + dy * ORBIT_DEG_PER_PIXEL
			hooks.setOrbit(yaw, pitch)
		end
	end

	-- --- In-viewport action bar ----------------------------------------------
	-- Lives under the crop rectangle: exact pixel size (typed W × H) and the
	-- capture trigger, so a shot can be framed AND taken without touching the
	-- dock (the PhotoBooth-style flow). Deliberately theme-stable dark chrome:
	-- it draws over the 3D viewport, not over Studio panels.
	local actionBar = Instance.new("Frame")
	actionBar.BackgroundColor3 = Color3.fromRGB(25, 27, 32)
	actionBar.BackgroundTransparency = 0.08
	actionBar.BorderSizePixel = 0
	actionBar.AnchorPoint = Vector2.new(0.5, 0)
	actionBar.Size = UDim2.fromOffset(240, 28)
	actionBar.Visible = false
	do
		local c = Instance.new("UICorner")
		c.CornerRadius = UDim.new(0, 5)
		c.Parent = actionBar
	end
	actionBar.Parent = overlayFrame

	-- Second row: view recipes + Fit, shown only in Selected-model mode. The
	-- camera is aimed while LOOKING AT the viewport, so the angle controls
	-- live here rather than in a dock section.
	local viewRow = Instance.new("Frame")
	viewRow.BackgroundColor3 = Color3.fromRGB(25, 27, 32)
	viewRow.BackgroundTransparency = 0.08
	viewRow.BorderSizePixel = 0
	viewRow.AnchorPoint = Vector2.new(0.5, 0)
	viewRow.Size = UDim2.fromOffset(240, 24)
	viewRow.Visible = false
	do
		local c = Instance.new("UICorner")
		c.CornerRadius = UDim.new(0, 5)
		c.Parent = viewRow
		local l = Instance.new("UIListLayout")
		l.FillDirection = Enum.FillDirection.Horizontal
		l.HorizontalAlignment = Enum.HorizontalAlignment.Center
		l.VerticalAlignment = Enum.VerticalAlignment.Center
		l.Padding = UDim.new(0, 4)
		l.SortOrder = Enum.SortOrder.LayoutOrder
		l.Parent = viewRow
	end
	viewRow.Parent = overlayFrame
	local function viewBtn(order: number, text: string, onClick: () -> ())
		local b = Instance.new("TextButton")
		b.BackgroundColor3 = Color3.fromRGB(45, 47, 54)
		b.BorderSizePixel = 0
		b.TextColor3 = Color3.fromRGB(225, 226, 232)
		b.Font = Enum.Font.SourceSans
		b.TextSize = 12
		b.Text = text
		b.Size = UDim2.fromOffset(42, 18)
		b.LayoutOrder = order
		local c = Instance.new("UICorner")
		c.CornerRadius = UDim.new(0, 3)
		c.Parent = b
		b.Parent = viewRow
		b.MouseButton1Click:Connect(onClick)
		return b
	end
	for i, name in { "Front", "3/4", "Top", "Tilt" } do
		viewBtn(i, name, function()
			if hooks and hooks.applyView then hooks.applyView(name) end
		end)
	end
	viewBtn(5, "Fit", function()
		if hooks and hooks.requestFit then hooks.requestFit() end
	end)

	local function sizeBox(x: number): TextBox
		local tb = Instance.new("TextBox")
		tb.BackgroundColor3 = Color3.fromRGB(45, 47, 54)
		tb.BorderSizePixel = 0
		tb.TextColor3 = Color3.fromRGB(235, 235, 240)
		tb.Font = Enum.Font.Code
		tb.TextSize = 12
		tb.ClearTextOnFocus = false
		tb.Size = UDim2.fromOffset(44, 20)
		tb.Position = UDim2.fromOffset(x, 4)
		local c = Instance.new("UICorner")
		c.CornerRadius = UDim.new(0, 3)
		c.Parent = tb
		tb.Parent = actionBar
		return tb
	end
	local wBox = sizeBox(6)
	local xLabel = Instance.new("TextLabel")
	xLabel.BackgroundTransparency = 1
	xLabel.TextColor3 = Color3.fromRGB(160, 162, 170)
	xLabel.Font = Enum.Font.Code
	xLabel.TextSize = 12
	xLabel.Text = "×"
	xLabel.Size = UDim2.fromOffset(12, 20)
	xLabel.Position = UDim2.fromOffset(50, 4)
	xLabel.Parent = actionBar
	local hBox = sizeBox(62)

	local shootBtn = Instance.new("TextButton")
	shootBtn.BackgroundColor3 = Color3.fromRGB(70, 130, 90)
	shootBtn.BorderSizePixel = 0
	shootBtn.TextColor3 = Color3.fromRGB(245, 248, 250)
	shootBtn.Font = Enum.Font.SourceSansSemibold
	shootBtn.TextSize = 13
	shootBtn.Text = "Capture"
	shootBtn.Size = UDim2.fromOffset(72, 20)
	shootBtn.Position = UDim2.new(1, -78, 0, 4)
	do
		local c = Instance.new("UICorner")
		c.CornerRadius = UDim.new(0, 3)
		c.Parent = shootBtn
	end
	shootBtn.Parent = actionBar

	local function commitTypedSize()
		if not hooks or not hooks.setIconSize then return end
		local w = tonumber(string.match(wBox.Text, "%d+"))
		local h = tonumber(string.match(hBox.Text, "%d+"))
		if w or h then
			hooks.setIconSize(w or state.iconWidth, h or state.iconHeight)
		end
		wBox.Text = tostring(state.iconWidth)
		hBox.Text = tostring(state.iconHeight)
	end
	wBox.FocusLost:Connect(commitTypedSize)
	hBox.FocusLost:Connect(commitTypedSize)
	shootBtn.MouseButton1Click:Connect(function()
		if hooks and hooks.requestCapture then hooks.requestCapture() end
	end)

	local function refresh()
		local cam = Workspace.CurrentCamera
		if not cam then return end
		local vp = cam.ViewportSize
		if vp.X <= 0 or vp.Y <= 0 then return end
		local iconAR = state.iconWidth / state.iconHeight
		local vpAR = vp.X / vp.Y
		local cropW, cropH
		if iconAR > vpAR then
			cropW = vp.X
			cropH = vp.X / iconAR
		else
			cropH = vp.Y
			cropW = vp.Y * iconAR
		end
		local cropX = (vp.X - cropW) / 2
		local cropY = (vp.Y - cropH) / 2
		lastCrop = { x = cropX, y = cropY, w = cropW, h = cropH }

		cropOutline.Position = UDim2.fromOffset(cropX, cropY)
		cropOutline.Size = UDim2.fromOffset(cropW, cropH)

		dimTop.Position = UDim2.fromOffset(0, 0)
		dimTop.Size = UDim2.fromOffset(vp.X, cropY)
		dimBottom.Position = UDim2.fromOffset(0, cropY + cropH)
		dimBottom.Size = UDim2.fromOffset(vp.X, vp.Y - (cropY + cropH))
		dimLeft.Position = UDim2.fromOffset(0, cropY)
		dimLeft.Size = UDim2.fromOffset(cropX, cropH)
		dimRight.Position = UDim2.fromOffset(cropX + cropW, cropY)
		dimRight.Size = UDim2.fromOffset(vp.X - (cropX + cropW), cropH)

		-- Grips only make sense (and only do anything) when a model is framed.
		local showGrips = hooks ~= nil and hooks.getFrameInfo() ~= nil
		gripTL.Visible = showGrips
		gripTR.Visible = showGrips
		gripBL.Visible = showGrips
		gripBR.Visible = showGrips
		moveGrip.Visible = showGrips
		-- Orbit grips need the setOrbit hook (older bindings may not provide it).
		local showOrbit = showGrips and hooks.setOrbit ~= nil
		gripT.Visible = showOrbit
		gripB.Visible = showOrbit
		gripL.Visible = showOrbit
		gripR.Visible = showOrbit
		if showGrips then
			gripTL.Position = UDim2.fromOffset(cropX, cropY)
			gripTR.Position = UDim2.fromOffset(cropX + cropW, cropY)
			gripBL.Position = UDim2.fromOffset(cropX, cropY + cropH)
			gripBR.Position = UDim2.fromOffset(cropX + cropW, cropY + cropH)
			moveGrip.Position = UDim2.fromOffset(cropX + cropW / 2, cropY + cropH / 2)
			gripT.Position = UDim2.fromOffset(cropX + cropW / 2, cropY)
			gripB.Position = UDim2.fromOffset(cropX + cropW / 2, cropY + cropH)
			gripL.Position = UDim2.fromOffset(cropX, cropY + cropH / 2)
			gripR.Position = UDim2.fromOffset(cropX + cropW, cropY + cropH / 2)
		end

		-- Action bar: centred under the crop rect, tucked inside it when the
		-- crop touches the viewport bottom. Works in every capture mode (it
		-- needs no framing info, just the capture + size hooks). The size boxes
		-- mirror live state except while the user is typing in them. The view
		-- row (recipes + Fit) rides directly beneath it in Selected-model mode.
		local showBar = hooks ~= nil and hooks.requestCapture ~= nil
		local showViews = showBar and showGrips and hooks.applyView ~= nil
		actionBar.Visible = showBar
		viewRow.Visible = showViews
		if showBar then
			local stackH = if showViews then 60 else 32
			local barY = cropY + cropH + 8
			if barY + stackH > vp.Y then
				barY = cropY + cropH - stackH - 4
			end
			actionBar.Position = UDim2.fromOffset(cropX + cropW / 2, barY)
			viewRow.Position = UDim2.fromOffset(cropX + cropW / 2, barY + 32)
			if not wBox:IsFocused() then wBox.Text = tostring(state.iconWidth) end
			if not hBox:IsFocused() then hBox.Text = tostring(state.iconHeight) end
		end
	end

	-- Scroll-wheel zoom, gated to when the cursor is over the crop rectangle so
	-- it never hijacks scrolling elsewhere while the plugin is open.
	local function onScroll(input)
		if input.UserInputType ~= Enum.UserInputType.MouseWheel then return end
		if not hooks or not lastCrop then return end
		if hooks.getFrameInfo() == nil then return end
		-- GetMouseLocation includes the topbar inset; crop coords don't, so
		-- shift the mouse into viewport space before the hit-test.
		local topInset = GuiService:GetGuiInset()
		local mp = UserInputService:GetMouseLocation() - topInset
		if mp.X < lastCrop.x or mp.X > lastCrop.x + lastCrop.w
			or mp.Y < lastCrop.y or mp.Y > lastCrop.y + lastCrop.h then
			return
		end
		-- Wheel up (Z > 0) zooms in (closer = smaller orbit distance). Gentle
		-- multiplicative step so it stays controllable on tight, close shots.
		local factor = input.Position.Z > 0 and WHEEL_ZOOM_STEP or (1 / WHEEL_ZOOM_STEP)
		hooks.setDistance(state.orbitDistance * factor)
	end

	local function step()
		if drag then updateDrag() end
		refresh()
	end

	local conn: RBXScriptConnection? = nil
	local endConn: RBXScriptConnection? = nil
	local scrollConn: RBXScriptConnection? = nil
	local function setActive(active: boolean)
		overlayGui.Enabled = active
		if conn then conn:Disconnect() end
		if endConn then endConn:Disconnect() end
		if scrollConn then scrollConn:Disconnect() end
		drag = nil
		if active then
			refresh()
			conn = RunService.RenderStepped:Connect(step)
			endConn = UserInputService.InputEnded:Connect(function(input)
				if input.UserInputType == Enum.UserInputType.MouseButton1 then
					drag = nil
				end
			end)
			scrollConn = UserInputService.InputChanged:Connect(onScroll)
		else
			conn = nil
			endConn = nil
			scrollConn = nil
		end
	end

	local function destroy()
		if conn then conn:Disconnect(); conn = nil end
		if endConn then endConn:Disconnect(); endConn = nil end
		if scrollConn then scrollConn:Disconnect(); scrollConn = nil end
		if overlayGui then overlayGui:Destroy() end
	end

	return {
		gui = overlayGui,
		setActive = setActive,
		refresh = refresh,
		destroy = destroy,
		bindFraming = function(h) hooks = h end,
	}
end

return Overlay
