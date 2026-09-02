--!nocheck
-- The v2 capture experience: a CoreGui ScreenGui that turns the 3D viewport
-- into the photo studio. Owns the resizable capture frame,
-- the interior camera quasimode, and (via HudActionBar.luau) the floating
-- action bar + fine-tune flyout. Everything — including every popup menu —
-- lives under this ONE ScreenGui, which is passed to Capture.create as the
-- overlayGui dep so the whole HUD vanishes for the screenshot passes.
--
-- Coordinate discipline (do not break):
--  * IgnoreGuiInset = false so gui space == Camera.ViewportSize space.
--  * UserInputService:GetMouseLocation() includes the topbar inset; subtract
--    GuiService:GetGuiInset() before any hit test.
--  * The capture frame's truth is { cxFrac, cyFrac (viewport fractions),
--    wPx, hPx (pixels) } — pixel size survives viewport resizes without
--    aspect distortion. Every frame it is clamped, drawn, and mirrored to
--    state.cropRect as normalized fractions (the value captureTarget and
--    computeFitOrbit consume).
--
-- Interaction grammar (Model mode, target framed — camera is Scriptable so
-- native Studio nav is inert):
--  * corner handles / edge bars OUTSIDE the rect: mirror-resize about center
--    (Ctrl/Cmd = keep aspect, in addition to the bar's persistent lock)
--  * interior quasimode: LMB-drag >5px = orbit, Shift+drag = pan; a plain
--    click re-dispatches as Studio selection via raycast
--  * wheel over the rect = dolly; Ctrl/Cmd+wheel = FOV
-- Whole-view mode: rect is a passive crop guide — movable by its title band,
-- resizable by handles (non-mirrored). No camera gestures, no wheel (the
-- camera stays Custom; Studio navigation is the framing tool).

local CoreGui = game:GetService("CoreGui")
local RunService = game:GetService("RunService")
local Workspace = game:GetService("Workspace")
local UserInputService = game:GetService("UserInputService")
local GuiService = game:GetService("GuiService")
local ContextActionService = game:GetService("ContextActionService")

local Theme = require(script.Parent.Theme)
local HudActionBar = require(script.Parent.HudActionBar)
local FramingMath = require(script.Parent.FramingMath)

local CaptureHUD = {}

local ORBIT_DEG_PER_PIXEL = 0.35
local WHEEL_ZOOM_STEP = 0.95
local FOV_WHEEL_STEP = 2 -- degrees per wheel tick
local DRAG_THRESHOLD = 5 -- px before an interior press becomes an orbit drag
local HANDLE = 12        -- corner handle size
local EDGE_BAR_L = 26    -- edge resize bar length
local EDGE_BAR_T = 5     -- edge resize bar thickness
local HANDLE_HIT = 30    -- forgiving invisible hit target around a corner
local EDGE_HIT_L = 46
local EDGE_HIT_T = 28
local INTERIOR_INSET = EDGE_HIT_T / 2 + 2 -- keep orbit input clear of resize hit targets
local EDGE_MARGIN = 14   -- min gap between rect and viewport edges
local BAR_RESERVE = 60   -- bottom strip reserved for the action bar
local MIN_RECT = 140     -- min interactive rect (typed sizes may go below)
local HINT_INTRO_SECONDS = 5
local HINT_NOVICE_CAPTURES = 3

-- Keyboard modifier tracking. IsKeyDown only reflects reality while the game
-- view holds Studio's keyboard focus, so we also fold in key events received
-- by the HUD's own full-screen frame (GuiObjects get keyboard input while
-- hovered). Sources agree often enough that a simple union works.
local SHIFT_KEYS = { Enum.KeyCode.LeftShift, Enum.KeyCode.RightShift }
local LOCK_KEYS = { Enum.KeyCode.LeftControl, Enum.KeyCode.RightControl, Enum.KeyCode.LeftMeta, Enum.KeyCode.RightMeta }

function CaptureHUD.create(deps)
	local ui = deps.ui
	local state = deps.state
	local rig = deps.rig

	local gui = Instance.new("ScreenGui")
	gui.Name = "PixelForgeHUD"
	gui.IgnoreGuiInset = false
	-- Explicit: the whole HUD assumes Sibling semantics (children paint above
	-- their parent; ZIndex only competes between siblings). Some Studio builds
	-- default CoreGui ScreenGuis to Global, which paints the action bar and
	-- badge OVER their own children — every control invisible.
	gui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
	gui.DisplayOrder = 100
	gui.ResetOnSpawn = false
	gui.Enabled = false
	gui.Parent = CoreGui

	local root = Instance.new("Frame")
	root.BackgroundTransparency = 1
	root.Size = UDim2.fromScale(1, 1)
	root.Parent = gui

	local bui = ui.bind(gui, root)

	-- Shared mutable context for the sub-builders (keeps each function's
	-- register count low and cross-wiring explicit).
	local ctx = {
		deps = deps,
		state = state,
		rig = rig,
		gui = gui,
		root = root,
		ui = bui,
		busy = false,
		active = false,
		batchMode = false,
		-- One rect truth shared across capture modes. Switching modes must not
		-- replace or resize the frame the user just composed.
		rect = { cxFrac = 0.5, cyFrac = 0.5, wPx = 0, hPx = 0, initialized = false },
		drag = nil,
		lastRectPx = nil, -- {x, y, w, h} as last drawn
		lastAutoFitSignature = nil,
		autoFitToken = 0,
		trackedKeys = {},
		hintForcedUntil = 0,
	}

	local function isScene(): boolean
		return state.captureSource == "Whole view"
	end
	ctx.isScene = isScene

	local function activeRect()
		return ctx.rect
	end
	ctx.activeRect = activeRect

	local function mouse(): Vector2
		local inset = GuiService:GetGuiInset()
		local m = UserInputService:GetMouseLocation()
		return Vector2.new(m.X - inset.X, m.Y - inset.Y)
	end
	ctx.mouse = mouse

	local function anyDown(keys): boolean
		for _, k in keys do
			if UserInputService:IsKeyDown(k) or ctx.trackedKeys[k] then
				return true
			end
		end
		return false
	end
	function ctx.shiftDown() return anyDown(SHIFT_KEYS) end
	function ctx.lockDown() return anyDown(LOCK_KEYS) end

	local function viewportSize(): Vector2
		local cam = Workspace.CurrentCamera
		return if cam then cam.ViewportSize else Vector2.new(0, 0)
	end
	ctx.viewportSize = viewportSize

	-- ------------------------------------------------------------------
	-- Rect model

	-- Clamp the rect truth to the viewport working area and mirror it into
	-- state.cropRect (normalized). Returns the pixel rect for drawing.
	function ctx.resolveRect(): (number, number, number, number)
		local vp = viewportSize()
		if vp.X <= 0 or vp.Y <= 0 then return 0, 0, 0, 0 end
		local r = activeRect()
		if not r.initialized then
			-- First open: centered, 60% of the working area, at the icon aspect.
			local availW = vp.X - 2 * EDGE_MARGIN
			local reserve = if ctx.batchMode then 0
				elseif ctx.bar then ctx.bar.reserveHeight()
				else BAR_RESERVE
			local availH = vp.Y - 2 * EDGE_MARGIN - reserve
			local ar = state.iconWidth / state.iconHeight
			local w = availW * 0.6
			local h = w / ar
			if h > availH * 0.8 then
				h = availH * 0.8
				w = h * ar
			end
			r.wPx, r.hPx = w, h
			r.cxFrac, r.cyFrac = 0.5, (EDGE_MARGIN + availH / 2) / vp.Y
			r.initialized = true
		end
		local maxW = math.max(32, vp.X - 2 * EDGE_MARGIN)
		local reserve = if ctx.batchMode then 0
			elseif ctx.bar then ctx.bar.reserveHeight()
			else BAR_RESERVE
		local maxH = math.max(32, vp.Y - 2 * EDGE_MARGIN - reserve)
		-- Keep the stored truth inside the current working area. An oversized
		-- hidden truth makes a handle seem stuck while its edge is offscreen.
		local drawW = math.max(r.wPx, 1)
		local drawH = math.max(r.hPx, 1)
		if not isScene() then
			-- Model mode: the frame's aspect IS the output aspect, so the
			-- working-area clamp must scale both axes by one factor.
			-- Independent per-axis clamps silently squashed the frame (e.g. a
			-- 512x512 badge over a wide rect on short viewports) and the
			-- capture then cropped that wrong aspect.
			local scale = math.min(1, maxW / drawW, maxH / drawH)
			drawW *= scale
			drawH *= scale
			local shortSide = math.min(drawW, drawH)
			if shortSide < 16 then
				local up = 16 / shortSide
				drawW *= up
				drawH *= up
			end
		else
			-- Whole view: the rect is free-form, so clamp each axis — but if
			-- the display is smaller, keep the stored crop unchanged.
			drawW = math.clamp(drawW, 16, maxW)
			drawH = math.clamp(drawH, 16, maxH)
		end
		r.wPx, r.hPx = drawW, drawH
		local drawCxFrac = r.cxFrac
		local drawCyFrac = r.cyFrac
		if FramingMath.shouldForceCenterCrop(isScene(), state.frameLocked == true) then
			-- Model mode unlocked: centered on the working area (camera pan
			-- moves the subject). Write back so locking starts from this center.
			drawCxFrac = 0.5
			drawCyFrac = (EDGE_MARGIN + maxH / 2) / vp.Y
			r.cxFrac, r.cyFrac = drawCxFrac, drawCyFrac
		else
			-- Locked or Whole view: keep the stored screen position.
			local cx = math.clamp(r.cxFrac * vp.X, EDGE_MARGIN + drawW / 2, EDGE_MARGIN + maxW - drawW / 2)
			local cy = math.clamp(r.cyFrac * vp.Y, EDGE_MARGIN + drawH / 2, EDGE_MARGIN + maxH - drawH / 2)
			drawCxFrac, drawCyFrac = cx / vp.X, cy / vp.Y
			r.cxFrac, r.cyFrac = drawCxFrac, drawCyFrac
		end
		-- Snap the drawn rect to whole pixels. The truth stays fractional (so
		-- aspect math never drifts), but everything positioned off these values
		-- (outline, dim mask quadrants, handles) must share the SAME integers:
		-- fractional offsets round independently at render time, leaving a
		-- 1px uncovered seam between the rect and the dim mask.
		local x = math.floor(drawCxFrac * vp.X - drawW / 2 + 0.5)
		local y = math.floor(drawCyFrac * vp.Y - drawH / 2 + 0.5)
		local w = math.floor(drawW + 0.5)
		local h = math.floor(drawH + 0.5)
		-- Mirror to state as normalized fractions — the capture contract.
		-- Derived from the snapped rect so the capture crops exactly what the
		-- frame shows.
		state.cropRect = {
			cx = (x + w / 2) / vp.X,
			cy = (y + h / 2) / vp.Y,
			w = w / vp.X,
			h = h / vp.Y,
		}
		return x, y, w, h
	end

	-- Re-aspect the rect after output size changes (typed W/H, size menu,
	-- preset apply). Keeps the long side, adjusts the short side.
	function ctx.reaspectRect()
		local r = activeRect()
		if not r.initialized then return end
		local ar = state.iconWidth / state.iconHeight
		if r.wPx >= r.hPx then
			r.hPx = r.wPx / ar
		else
			r.wPx = r.hPx * ar
		end
	end

	-- After a handle drag changes the rect aspect, pull the output W/H along:
	-- the chosen long-side resolution is kept, the short side follows the rect.
	function ctx.syncOutputFromRect()
		-- Batch items share the preset output dimensions. The borrowed handles
		-- adjust only the normalized crop, never the batch's W/H contract.
		if ctx.batchMode then return end
		local r = activeRect()
		if r.wPx <= 0 or r.hPx <= 0 then return end
		local longSide = math.max(state.iconWidth, state.iconHeight)
		local ar = r.wPx / r.hPx
		local w, h
		if ar >= 1 then
			w = longSide
			h = math.max(16, math.floor(longSide / ar + 0.5))
		else
			h = longSide
			w = math.max(16, math.floor(longSide * ar + 0.5))
		end
		state.iconWidth, state.iconHeight = w, h
		if ctx.bar then ctx.bar.syncSizeBoxes() end
	end

	-- ------------------------------------------------------------------
	-- Chrome: dim mask, outline, badge, hint

	local dimFrames = {}
	local outline, outlineStroke, badge, badgeLabel, badgeIcon, badgePad, hintLabel
	do
		for i = 1, 4 do
			local f = Instance.new("Frame")
			f.BackgroundColor3 = Color3.new(0, 0, 0)
			f.BackgroundTransparency = 0.55
			f.BorderSizePixel = 0
			f.Parent = root
			dimFrames[i] = f
		end

		outline = Instance.new("Frame")
		outline.BackgroundTransparency = 1
		outline.BorderSizePixel = 0
		outline.Parent = root
		outlineStroke = ui.stroke(outline, Theme.get().accent, 2)

		-- Badge: output size + ratio readout; the Whole-view move handle.
		badge = Instance.new("TextButton")
		badge.Text = ""
		badge.AutoButtonColor = false
		badge.BackgroundColor3 = Color3.fromRGB(20, 20, 20)
		badge.BackgroundTransparency = 0.15
		badge.BorderSizePixel = 0
		badge.AutomaticSize = Enum.AutomaticSize.X
		badge.Size = UDim2.fromOffset(0, 22)
		badge.ZIndex = 12
		badge.Parent = root
		ui.corner(badge, 3)
		badgeLabel = Instance.new("TextLabel")
		badgeLabel.BackgroundTransparency = 1
		badgeLabel.AutomaticSize = Enum.AutomaticSize.X
		badgeLabel.Size = UDim2.fromOffset(0, 22)
		badgeLabel.TextColor3 = Color3.fromRGB(240, 240, 240)
		badgeLabel.TextSize = 12
		ui.applyFont(badgeLabel, Enum.FontWeight.SemiBold)
		badgeLabel.Text = ""
		badgeLabel.Parent = badge
		badgePad = Instance.new("UIPadding")
		badgePad.PaddingLeft = UDim.new(0, 8)
		badgePad.PaddingRight = UDim.new(0, 8)
		badgePad.Parent = badgeLabel
		-- Whole-view move-handle affordance (the badge drags the crop there).
		-- Fixed light tint: the badge chrome is hardcoded dark in both themes.
		badgeIcon = ui.makeIcon("move", badge, { size = 12, role = false })
		badgeIcon.ImageColor3 = Color3.fromRGB(240, 240, 240)
		badgeIcon.AnchorPoint = Vector2.new(0, 0.5)
		badgeIcon.Position = UDim2.new(0, 7, 0.5, 0)
		badgeIcon.Visible = false

		-- Gesture hint under the badge; always shown while the HUD is idle so
		-- the viewport controls stay discoverable.
		hintLabel = Instance.new("TextLabel")
		hintLabel.BackgroundColor3 = Color3.fromRGB(20, 20, 20)
		hintLabel.BackgroundTransparency = 0.35
		hintLabel.BorderSizePixel = 0
		hintLabel.AutomaticSize = Enum.AutomaticSize.XY
		hintLabel.TextColor3 = Color3.fromRGB(200, 200, 200)
		hintLabel.TextSize = 11
		ui.applyFont(hintLabel)
		hintLabel.ZIndex = 12
		hintLabel.Parent = root
		ui.corner(hintLabel, 3)
		do
			local pad = Instance.new("UIPadding")
			pad.PaddingLeft = UDim.new(0, 6)
			pad.PaddingRight = UDim.new(0, 6)
			pad.PaddingTop = UDim.new(0, 3)
			pad.PaddingBottom = UDim.new(0, 3)
			pad.Parent = hintLabel
		end
	end

	-- ------------------------------------------------------------------
	-- Drag plumbing (shared by handles, interior, badge-move)

	local function beginDrag(kind, info)
		if ctx.busy then return end
		local r = activeRect()
		ctx.drag = {
			kind = kind,
			startMouse = mouse(),
			startW = r.wPx,
			startH = r.hPx,
			startCx = r.cxFrac,
			startCy = r.cyFrac,
			startYaw = state.orbitYaw,
			startPitch = state.orbitPitch,
			startPanX = state.panX,
			startPanY = state.panY,
			startDist = state.orbitDistance,
			shift = ctx.shiftDown(),
			lock = ctx.lockDown(),
			moved = false,
			info = info or {},
		}
		if kind == "interior" then
			rig.cancelTween()
		end
	end
	ctx.beginDrag = beginDrag

	-- Rebase a drag when a modifier flips mid-gesture so the rect/camera never
	-- jumps.
	local function rebaseDrag()
		local d = ctx.drag
		local r = activeRect()
		d.startMouse = mouse()
		d.startW, d.startH = r.wPx, r.hPx
		d.startCx, d.startCy = r.cxFrac, r.cyFrac
		d.startYaw, d.startPitch = state.orbitYaw, state.orbitPitch
		d.startPanX, d.startPanY = state.panX, state.panY
		d.startDist = state.orbitDistance
	end

	local function updateDrag()
		local d = ctx.drag
		if not d then return end
		local m = mouse()
		local dx = m.X - d.startMouse.X
		local dy = m.Y - d.startMouse.Y
		if not d.moved and (dx * dx + dy * dy) >= DRAG_THRESHOLD * DRAG_THRESHOLD then
			d.moved = true
		end

		local shiftNow = ctx.shiftDown()
		local lockNow = ctx.lockDown()

		if d.kind == "resize" then
			if lockNow ~= d.lock then
				d.lock = lockNow
				rebaseDrag()
				m = mouse(); dx, dy = 0, 0
			end
			local r = activeRect()
			local ax, ay = d.info.ax, d.info.ay -- -1/0/+1 per axis
			local locked = lockNow or (ctx.bar and ctx.bar.aspectLocked())
			if not isScene() then
				-- Mirror about center: outward drag along the handle's direction
				-- grows both sides.
				local newW = math.max(MIN_RECT, d.startW + 2 * dx * ax)
				local newH = math.max(MIN_RECT, d.startH + 2 * dy * ay)
				if ax == 0 then newW = d.startW end
				if ay == 0 then newH = d.startH end
				if locked then
					local ar = d.startW / d.startH
					if ax ~= 0 and (ay == 0 or math.abs(dx) >= math.abs(dy)) then
						newH = newW / ar
					else
						newW = newH * ar
					end
				end
				r.wPx, r.hPx = newW, newH
			else
				-- Whole view: the grabbed edge follows the mouse; the opposite
				-- edge stays.
				local vp = viewportSize()
				local left = d.startCx * vp.X - d.startW / 2
				local top = d.startCy * vp.Y - d.startH / 2
				local right = left + d.startW
				local bottom = top + d.startH
				if ax < 0 then left = math.min(left + dx, right - MIN_RECT) end
				if ax > 0 then right = math.max(right + dx, left + MIN_RECT) end
				if ay < 0 then top = math.min(top + dy, bottom - MIN_RECT) end
				if ay > 0 then bottom = math.max(bottom + dy, top + MIN_RECT) end
				if locked and ax ~= 0 and ay ~= 0 then
					local ar = d.startW / d.startH
					local w = right - left
					local h = bottom - top
					if math.abs(dx) >= math.abs(dy) then h = w / ar else w = h * ar end
					if ax < 0 then left = right - w else right = left + w end
					if ay < 0 then top = bottom - h else bottom = top + h end
				end
				r.wPx, r.hPx = right - left, bottom - top
				r.cxFrac = (left + (right - left) / 2) / vp.X
				r.cyFrac = (top + (bottom - top) / 2) / vp.Y
			end
			ctx.syncOutputFromRect()
		elseif d.kind == "move" then
			local vp = viewportSize()
			local r = activeRect()
			r.cxFrac = d.startCx + dx / vp.X
			r.cyFrac = d.startCy + dy / vp.Y
		elseif d.kind == "interior" then
			if not d.moved then return end
			if shiftNow ~= d.shift then
				d.shift = shiftNow
				rebaseDrag()
				return
			end
			if shiftNow then
				-- Pan: drag the model with the cursor (world units per pixel at
				-- the model plane, converted to radius-multiple pan units).
				local dist, radius = rig.getFrameInfo()
				if not dist or not radius or radius <= 0 then return end
				local vp = viewportSize()
				if vp.Y <= 0 then return end
				local worldPerPixel = (2 * dist * math.tan(math.rad(state.fov) / 2)) / vp.Y
				rig.gesturePan(
					d.startPanX - (worldPerPixel * dx) / radius,
					d.startPanY + (worldPerPixel * dy) / radius
				)
			else
				rig.gestureOrbit(d.startYaw - dx * ORBIT_DEG_PER_PIXEL, d.startPitch + dy * ORBIT_DEG_PER_PIXEL)
			end
		end
	end

	-- A plain interior click (never crossed the drag threshold) re-dispatches
	-- as Studio selection so the quasimode surface doesn't kill click-to-select.
	local function dispatchInteriorClick(atGui: Vector2)
		local cam = Workspace.CurrentCamera
		if not cam then return end
		local ray = cam:ViewportPointToRay(atGui.X, atGui.Y)
		local params = RaycastParams.new()
		params.FilterType = Enum.RaycastFilterType.Exclude
		params.FilterDescendantsInstances = {}
		local hit = Workspace:Raycast(ray.Origin, ray.Direction * 10000, params)
		local Selection = game:GetService("Selection")
		if hit and hit.Instance then
			-- Mimic Studio's first click: select the outermost Model under
			-- Workspace, falling back to the part itself.
			local target: Instance = hit.Instance
			local node: Instance? = hit.Instance
			while node and node ~= Workspace do
				if node:IsA("Model") then target = node end
				node = node.Parent
			end
			pcall(function() Selection:Set({ target }) end)
		else
			pcall(function() Selection:Set({}) end)
		end
	end

	local function endDrag()
		local d = ctx.drag
		ctx.drag = nil
		if not d then return end
		if d.kind == "interior" and not d.moved and not ctx.batchMode then
			dispatchInteriorClick(mouse())
		end
	end
	ctx.endDrag = endDrag

	-- ------------------------------------------------------------------
	-- Handles and interior surface

	local handles = {} -- {frame, ax, ay}
	local interior
	do
		local function makeHandle(ax, ay)
			local h = Instance.new("Frame")
			local isCorner = ax ~= 0 and ay ~= 0
			h.Size = if isCorner
				then UDim2.fromOffset(HANDLE_HIT, HANDLE_HIT)
				else (if ax == 0 then UDim2.fromOffset(EDGE_HIT_L, EDGE_HIT_T) else UDim2.fromOffset(EDGE_HIT_T, EDGE_HIT_L))
			h.AnchorPoint = Vector2.new(0.5, 0.5)
			h.BackgroundTransparency = 1
			h.BorderSizePixel = 0
			h.Active = true
			h.ZIndex = 11
			h.Parent = root

			local visual = Instance.new("Frame")
			visual.AnchorPoint = Vector2.new(0.5, 0.5)
			visual.Position = UDim2.fromScale(0.5, 0.5)
			visual.Size = if isCorner
				then UDim2.fromOffset(HANDLE, HANDLE)
				else (if ax == 0 then UDim2.fromOffset(EDGE_BAR_L, EDGE_BAR_T) else UDim2.fromOffset(EDGE_BAR_T, EDGE_BAR_L))
			visual.BackgroundColor3 = Color3.fromRGB(255, 255, 255)
			visual.BorderSizePixel = 0
			visual.Active = false
			visual.ZIndex = 11
			visual.Parent = h
			ui.corner(visual, 2)
			ui.stroke(visual, Color3.fromRGB(30, 30, 30), 1)
			h.MouseEnter:Connect(function()
				visual.BackgroundColor3 = Theme.get().accent
			end)
			h.MouseLeave:Connect(function()
				visual.BackgroundColor3 = Color3.fromRGB(255, 255, 255)
			end)
			h.InputBegan:Connect(function(input)
				if input.UserInputType == Enum.UserInputType.MouseButton1 then
					beginDrag("resize", { ax = ax, ay = ay })
				end
			end)
			table.insert(handles, { frame = h, visual = visual, ax = ax, ay = ay, isCorner = isCorner })
		end
		-- 4 corners + 4 edge bars
		makeHandle(-1, -1); makeHandle(1, -1); makeHandle(-1, 1); makeHandle(1, 1)
		makeHandle(0, -1); makeHandle(0, 1); makeHandle(-1, 0); makeHandle(1, 0)

		-- Interior quasimode surface (mounted visible=Active only when a target
		-- is framed in Model mode).
		interior = Instance.new("TextButton")
		interior.Text = ""
		interior.BackgroundTransparency = 1
		interior.AutoButtonColor = false
		interior.Active = true
		interior.ZIndex = 5
		interior.Visible = false
		interior.Parent = root
		interior.InputBegan:Connect(function(input)
			if input.UserInputType == Enum.UserInputType.MouseButton1 then
				beginDrag("interior", nil)
			end
		end)

		-- Whole-view move handle: the badge itself.
		badge.InputBegan:Connect(function(input)
			if input.UserInputType ~= Enum.UserInputType.MouseButton1 then return end
			if isScene() or state.frameLocked == true then
				beginDrag("move", nil)
			end
		end)
	end

	-- ------------------------------------------------------------------
	-- Wheel: dolly / FOV over the rect (Model mode with a framed target only)

	local function onWheel(input)
		if input.UserInputType ~= Enum.UserInputType.MouseWheel then return end
		if ctx.busy or isScene() then return end
		if UserInputService:GetFocusedTextBox() then return end
		if rig.getFrameInfo() == nil then return end
		local r = ctx.lastRectPx
		if not r then return end
		local m = mouse()
		if m.X < r.x or m.X > r.x + r.w or m.Y < r.y or m.Y > r.y + r.h then return end
		local up = input.Position.Z > 0
		if ctx.lockDown() then
			local fov = state.fov + (if up then -FOV_WHEEL_STEP else FOV_WHEEL_STEP)
			rig.gestureFov(fov)
		else
			local factor = if up then WHEEL_ZOOM_STEP else (1 / WHEEL_ZOOM_STEP)
			rig.gestureDistance(state.orbitDistance * factor)
		end
	end

	-- ------------------------------------------------------------------
	-- Per-frame layout

	local function scheduleAutoFit(x: number, y: number, w: number, h: number)
		if not ctx.active or ctx.busy or isScene() or state.framingMode ~= "Auto" then
			ctx.lastAutoFitSignature = nil
			return
		end
		local target = rig.getSelectedModel()
		if not target then
			ctx.lastAutoFitSignature = nil
			return
		end
		-- Frame-lock pins crop independently of orbit. Auto Fit still refits
		-- into that crop when the rectangle, FOV, or pivot changes.
		local signatureParts = {
			tostring(target), x, y, w, h,
			string.format("%.4f", state.fov or 0),
			tostring(state.centerMode),
			tostring(state.centerCustomPart),
			string.format("%.3f", state.fitPadding or 0),
		}
		if state.frameLocked ~= true then
			table.insert(signatureParts, string.format("%.4f", state.orbitYaw or 0))
			table.insert(signatureParts, string.format("%.4f", state.orbitPitch or 0))
			table.insert(signatureParts, string.format("%.4f", state.orbitRoll or 0))
		end
		local signature = table.concat(signatureParts, "|")
		if signature == ctx.lastAutoFitSignature then return end
		ctx.lastAutoFitSignature = signature
		ctx.autoFitToken += 1
		local token = ctx.autoFitToken
		-- Debounce resize/viewport churn. One exact solve runs when the handles
		-- settle, instead of walking every part corner on every drag frame.
		task.delay(0.06, function()
			if token ~= ctx.autoFitToken or not ctx.active or ctx.busy then return end
			if isScene() or state.framingMode ~= "Auto" or rig.getSelectedModel() ~= target then return end
			-- Preset application already solved the exact target before starting
			-- its camera tween; do not cancel that deliberate transition with a
			-- redundant post-layout snap.
			if rig.isTweening and rig.isTweening() then return end
			if deps.refitForFrameChange then deps.refitForFrameChange() end
		end)
	end

	local function layout()
		local vp = viewportSize()
		if vp.X <= 0 then return end
		-- Scale the bar before resolving the frame so its dynamic reserved strip
		-- takes effect in this same render step rather than one frame later.
		if ctx.bar then ctx.bar.layout(vp) end
		local x, y, w, h = ctx.resolveRect()
		if w <= 0 then return end
		ctx.lastRectPx = { x = x, y = y, w = w, h = h }
		scheduleAutoFit(x, y, w, h)

		local framed = (not isScene()) and rig.getFrameInfo() ~= nil
		local t = Theme.get()

		-- Dim mask: lighter when nothing is framed yet (less "broken" feel).
		local dimT = if isScene() then 0.6 elseif framed then 0.55 else 0.78
		dimFrames[1].Position = UDim2.fromOffset(0, 0)
		dimFrames[1].Size = UDim2.fromOffset(vp.X, y)
		dimFrames[2].Position = UDim2.fromOffset(0, y + h)
		dimFrames[2].Size = UDim2.fromOffset(vp.X, math.max(0, vp.Y - y - h))
		dimFrames[3].Position = UDim2.fromOffset(0, y)
		dimFrames[3].Size = UDim2.fromOffset(x, h)
		dimFrames[4].Position = UDim2.fromOffset(x + w, y)
		dimFrames[4].Size = UDim2.fromOffset(math.max(0, vp.X - x - w), h)
		for _, f in dimFrames do
			f.BackgroundTransparency = dimT
		end

		outline.Position = UDim2.fromOffset(x, y)
		outline.Size = UDim2.fromOffset(w, h)
		outlineStroke.Color = if framed or isScene() then t.accent else Color3.fromRGB(160, 160, 160)
		outlineStroke.Transparency = if framed or isScene() then 0 else 0.35

		-- Handles on corners/edges (outside look comes from centering on the line).
		local chromeScale = math.clamp(state.uiScale or 1, 1, 1.5)
		for _, hd in handles do
			local hx = x + (hd.ax + 1) / 2 * w
			local hy = y + (hd.ay + 1) / 2 * h
			hd.frame.Size = if hd.isCorner
				then UDim2.fromOffset(HANDLE_HIT * chromeScale, HANDLE_HIT * chromeScale)
				else (if hd.ax == 0
					then UDim2.fromOffset(EDGE_HIT_L * chromeScale, EDGE_HIT_T * chromeScale)
					else UDim2.fromOffset(EDGE_HIT_T * chromeScale, EDGE_HIT_L * chromeScale))
			hd.visual.Size = if hd.isCorner
				then UDim2.fromOffset(HANDLE * chromeScale, HANDLE * chromeScale)
				else (if hd.ax == 0
					then UDim2.fromOffset(EDGE_BAR_L * chromeScale, EDGE_BAR_T * chromeScale)
					else UDim2.fromOffset(EDGE_BAR_T * chromeScale, EDGE_BAR_L * chromeScale))
			hd.frame.Position = UDim2.fromOffset(hx, hy)
			hd.frame.Visible = not ctx.busy
		end

		-- Nearly the whole framed area supports orbit/pan. Leave a narrow inner
		-- gutter so the inward-facing half of every resize handle receives input
		-- reliably instead of the orbit surface underneath it.
		interior.Visible = framed and not ctx.busy
		local interiorInset = INTERIOR_INSET * chromeScale
		interior.Position = UDim2.fromOffset(x + interiorInset, y + interiorInset)
		interior.Size = UDim2.fromOffset(
			math.max(0, w - 2 * interiorInset),
			math.max(0, h - 2 * interiorInset)
		)

		-- Badge + hint
		badge.Position = UDim2.fromOffset(x + 6, y + 6)
		local ratioTxt = ctx.ratioText(state.iconWidth, state.iconHeight)
		local upscaled = ""
		local scaleOS = if deps.getScaleOS then deps.getScaleOS() else 1
		if math.max(w, h) * scaleOS < math.max(state.iconWidth, state.iconHeight) - 1 then
			upscaled = "  ·  upscaled"
		end
		local canMoveFrame = isScene() or state.frameLocked == true
		badgeIcon.Visible = canMoveFrame
		badgePad.PaddingLeft = UDim.new(0, if canMoveFrame then 24 else 8)
		badgeLabel.Text = string.format("%d × %d  ·  %s%s", state.iconWidth, state.iconHeight, ratioTxt, upscaled)

		-- Fixed at the viewport's top-left: riding the frame's corner put it
		-- over the subject and got in the way. Once its introductory grace period
		-- expires, hide it only while the capture rect intersects it.
		hintLabel.Position = UDim2.fromOffset(10, 8)
		if isScene() then
			hintLabel.Text = "Frame with Studio's camera · drag the size badge to move the crop · handles resize"
		elseif framed and state.frameLocked == true then
			hintLabel.Text = "Frame locked · drag the size badge to place it · orbit stays inside this crop"
		elseif framed then
			hintLabel.Text = "F = fit once · drag inside = orbit · Shift = pan · wheel = zoom · Ctrl+wheel = FOV · handles resize"
		else
			hintLabel.Text = "Click a model in the viewport to frame it"
		end
		local hintPos = hintLabel.AbsolutePosition - root.AbsolutePosition
		local hintSize = hintLabel.AbsoluteSize
		local overlapsHint = x < hintPos.X + hintSize.X
			and x + w > hintPos.X
			and y < hintPos.Y + hintSize.Y
			and y + h > hintPos.Y
		local forceIntro = os.clock() < ctx.hintForcedUntil
		hintLabel.Visible = not ctx.busy and (forceIntro or not overlapsHint)

	end

	function ctx.ratioText(w: number, h: number): string
		local function gcd(a, b)
			while b > 0 do a, b = b, a % b end
			return a
		end
		local g = gcd(w, h)
		local rw, rh = w / g, h / g
		if rw > 32 or rh > 32 then
			return string.format("%.2f:1", w / h)
		end
		return string.format("%d:%d", rw, rh)
	end

	-- ------------------------------------------------------------------
	-- Action bar + flyout (separate module for register discipline)

	ctx.bar = HudActionBar.build(ctx)

	-- ------------------------------------------------------------------
	-- Busy state (driven by init via the decoy capture-button adapter)

	function ctx.setBusy(busy: boolean)
		ctx.busy = busy
		if busy then
			ctx.drag = nil
			-- Commit-on-hide safety: no HUD TextBox may hold focus into a shot.
			local focused = UserInputService:GetFocusedTextBox()
			if focused and focused:IsDescendantOf(gui) then
				focused:ReleaseFocus(false)
			end
			ctx.ui.closeMenus()
		end
		ctx.bar.setBusy(busy)
	end

	-- ------------------------------------------------------------------
	-- Lifecycle

	local stepConn, endConn, wheelConn, keyDownConn, keyUpConn
	local FIT_ACTION = "PixelForgeFitSelection"
	local lastFitShortcut = 0
	local function requestFitShortcut()
		if ctx.busy or isScene() or UserInputService:GetFocusedTextBox() ~= nil then return end
		local now = os.clock()
		if now - lastFitShortcut < 0.12 then return end
		lastFitShortcut = now
		deps.fitToFrame()
	end
	local function setActive(active: boolean)
		if ctx.active == active then return end
		ctx.active = active
		gui.Enabled = active
		if stepConn then stepConn:Disconnect(); stepConn = nil end
		if endConn then endConn:Disconnect(); endConn = nil end
		if wheelConn then wheelConn:Disconnect(); wheelConn = nil end
		if keyDownConn then keyDownConn:Disconnect(); keyDownConn = nil end
		if keyUpConn then keyUpConn:Disconnect(); keyUpConn = nil end
		pcall(function() ContextActionService:UnbindAction(FIT_ACTION) end)
		ctx.drag = nil
		table.clear(ctx.trackedKeys)
		if active then
			pcall(function()
				ContextActionService:BindActionAtPriority(
					FIT_ACTION,
					function(_, inputState)
						if inputState == Enum.UserInputState.Begin then requestFitShortcut() end
						return Enum.ContextActionResult.Sink
					end,
					false,
					Enum.ContextActionPriority.High.Value,
					Enum.KeyCode.F
				)
			end)
			local hintCount = if deps.getHintCount then deps.getHintCount() else 0
			ctx.hintForcedUntil = if hintCount < HINT_NOVICE_CAPTURES
				then os.clock() + HINT_INTRO_SECONDS
				else 0
			ctx.bar.refreshAll()
			layout()
			stepConn = RunService.RenderStepped:Connect(function()
				if ctx.drag then updateDrag() end
				layout()
			end)
			endConn = UserInputService.InputEnded:Connect(function(input)
				if input.UserInputType == Enum.UserInputType.MouseButton1 then
					endDrag()
				elseif input.UserInputType == Enum.UserInputType.Keyboard then
					ctx.trackedKeys[input.KeyCode] = nil
				end
			end)
			wheelConn = UserInputService.InputChanged:Connect(onWheel)
			keyDownConn = UserInputService.InputBegan:Connect(function(input)
				if input.UserInputType == Enum.UserInputType.Keyboard then
					ctx.trackedKeys[input.KeyCode] = true
					if input.KeyCode == Enum.KeyCode.F then requestFitShortcut() end
				end
			end)
			-- Fold in key events the HUD frame receives while hovered (covers
			-- the game-view-not-focused case IsKeyDown misses).
			keyUpConn = root.InputBegan:Connect(function(input)
				if input.UserInputType == Enum.UserInputType.Keyboard then
					ctx.trackedKeys[input.KeyCode] = true
					if input.KeyCode == Enum.KeyCode.F then requestFitShortcut() end
				end
			end)
		end
	end

	local function destroy()
		setActive(false)
		gui:Destroy()
	end

	-- External state changed (preset apply, fit, camera fold, mode switch):
	-- re-aspect the rect and resync bar controls.
	local function refreshFromState()
		ctx.reaspectRect()
		ctx.bar.refreshAll()
	end

	-- Start over: the shared rect re-derives from defaults on the next layout.
	local function resetRects()
		ctx.rect.initialized = false
		ctx.lastAutoFitSignature = nil
		ctx.autoFitToken += 1
	end

	local function applyCropRect(saved)
		if type(saved) ~= "table" then return end
		local cx, cy, nw, nh = saved[1], saved[2], saved[3], saved[4]
		if type(cx) ~= "number" or type(cy) ~= "number" or type(nw) ~= "number" or type(nh) ~= "number" then return end
		local vp = viewportSize()
		if vp.X <= 0 or vp.Y <= 0 then return end
		local r = activeRect()
		r.cxFrac = math.clamp(cx, 0, 1)
		r.cyFrac = math.clamp(cy, 0, 1)
		r.wPx = math.max(16, math.clamp(nw, 0.005, 1) * vp.X)
		r.hPx = math.max(16, math.clamp(nh, 0.005, 1) * vp.Y)
		r.initialized = true
		-- Normalized W/H were recorded against a possibly different viewport.
		-- Reassert the output aspect in pixel space; otherwise restoring a 1:1
		-- frame after a viewport/layout change can become visibly portrait.
		if not isScene() then ctx.reaspectRect() end
		layout()
	end

	local function setBatchMode(active: boolean)
		ctx.batchMode = active
		ctx.bar.setVisible(not active)
		if ctx.active then layout() end
	end

	return {
		gui = gui,
		setActive = setActive,
		isActive = function() return ctx.active end,
		isBusy = function() return ctx.busy end,
		setBusy = ctx.setBusy,
		refreshFromState = refreshFromState,
		resetRects = resetRects,
		applyCropRect = applyCropRect,
		setBatchMode = setBatchMode,
		flashError = function(text) ctx.bar.flashError(text) end,
		setStatus = function(text, isError) ctx.bar.setStatus(text, isError) end,
		destroy = destroy,
	}
end

return CaptureHUD
