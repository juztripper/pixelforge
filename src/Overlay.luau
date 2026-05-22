--!nocheck
-- Crop-area overlay shown in the 3D viewport while the widget is open.
-- A ScreenGui parented to CoreGui draws a dim mask around the rectangle that
-- the icon will end up cropping to, plus a white outline on the rectangle
-- itself. Tracks viewport size every frame via RunService.RenderStepped, and
-- is disabled during capture so it doesn't bleed into the screenshot.
--
-- Extracted from init.server.luau to keep the main chunk under Luau's
-- 200-local register limit. Behaviour identical to the previous inline code.

local CoreGui = game:GetService("CoreGui")
local RunService = game:GetService("RunService")
local Workspace = game:GetService("Workspace")

local Overlay = {}

-- deps: state (for iconWidth/iconHeight), stroke (UI primitive)
function Overlay.create(deps)
	local state = deps.state
	local stroke = deps.stroke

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
	end

	local conn: RBXScriptConnection? = nil
	local function setActive(active: boolean)
		overlayGui.Enabled = active
		if conn then conn:Disconnect() end
		if active then
			refresh()
			conn = RunService.RenderStepped:Connect(refresh)
		else
			conn = nil
		end
	end

	local function destroy()
		if conn then
			conn:Disconnect()
			conn = nil
		end
		if overlayGui then overlayGui:Destroy() end
	end

	return {
		gui = overlayGui,
		setActive = setActive,
		refresh = refresh,
		destroy = destroy,
	}
end

return Overlay
