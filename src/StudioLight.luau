--!nocheck
-- StudioLight: an additive, capture-only light rig.
--
-- It never changes Lighting or any authored Light. The rig consists only of
-- invisible, non-archivable Parts and ordinary Roblox lights, and is recovered
-- by a private attribute if an interrupted plugin session leaves one alive.

local Workspace = game:GetService("Workspace")

local StudioLight = {}

local TEMP_ATTRIBUTE = "PixelForgeStudioLightTemp"
local KEY_NAME = "PixelForgeStudioKeyLight"
local FILL_NAME = "PixelForgeStudioFillLight"

local function recover()
	for _, child in Workspace:GetChildren() do
		if child:GetAttribute(TEMP_ATTRIBUTE) == true then
			pcall(function() child:Destroy() end)
		end
	end
end

StudioLight.recover = recover

local function finiteNumber(raw: any, fallback: number): number
	local n = tonumber(raw)
	if not n or n ~= n or n == math.huge or n == -math.huge then return fallback end
	return n
end

local function readConfig(opts: any): any
	opts = opts or {}
	local nested = if type(opts.studioLight) == "table" then opts.studioLight else {}
	local lightingMode = opts.lightingMode
	local enabled = nested.enabled == true
		or opts.studioLightEnabled == true
		or lightingMode == "Studio"
		or lightingMode == "Studio light"
		or lightingMode == "StudioLight"
	return {
		enabled = enabled,
		azimuth = math.clamp(finiteNumber(
			nested.azimuth or opts.studioLightAzimuth or opts.lightAzimuth,
			-35
		), -180, 180),
		elevation = math.clamp(finiteNumber(
			nested.elevation or opts.studioLightElevation or opts.lightElevation,
			35
		), -80, 80),
		strength = math.clamp(finiteNumber(
			nested.strength or opts.studioLightStrength or opts.lightStrength,
			2
		), 0, 8),
		fillStrength = math.clamp(finiteNumber(
			nested.fillStrength or opts.studioFillStrength or opts.fillStrength,
			0.35
		), 0, 4),
		shadows = if nested.shadows ~= nil then nested.shadows == true
			elseif opts.studioLightShadows ~= nil then opts.studioLightShadows == true
			else true,
	}
end

local function targetBounds(target: Instance): (Vector3, number)
	local center, size
	if target:IsA("Model") then
		local cf
		cf, size = target:GetBoundingBox()
		center = cf.Position
	else
		local part = target :: BasePart
		center, size = part.Position, part.Size
	end
	local radius = math.sqrt(size.X * size.X + size.Y * size.Y + size.Z * size.Z) / 2
	return center, math.max(radius, 0.05)
end

local function makeHost(name: string, position: Vector3, lookAt: Vector3, radius: number): BasePart
	local part = Instance.new("Part")
	part.Name = name
	part.Archivable = false
	part.Anchored = true
	part.CanCollide = false
	part.CanQuery = false
	part.CanTouch = false
	part.CastShadow = false
	part.Locked = true
	part.Transparency = 1
	local size = math.clamp(radius * 0.02, 0.05, 1)
	part.Size = Vector3.new(size, size, size)
	part.CFrame = CFrame.lookAt(position, lookAt)
	part:SetAttribute(TEMP_ATTRIBUTE, true)
	part.Parent = Workspace
	return part
end

-- Returns an idempotent cleanup closure, or nil when the additive rig is off.
function StudioLight.begin(target: Instance, opts: any?): (() -> ())?
	local config = readConfig(opts)
	if not config.enabled or (config.strength <= 0 and config.fillStrength <= 0) then
		return nil
	end

	recover()
	local created = {}
	local closed = false
	local function close()
		if closed then return end
		closed = true
		for i = #created, 1, -1 do
			pcall(function() created[i]:Destroy() end)
		end
		table.clear(created)
	end

	local ok, err = pcall(function()
		local center, radius = targetBounds(target)
		local yaw = math.rad(config.azimuth)
		local elevation = math.rad(math.clamp(config.elevation, -89, 89))
		local horizontal = math.cos(elevation)
		local keyDirection = Vector3.new(
			horizontal * math.sin(yaw),
			math.sin(elevation),
			horizontal * math.cos(yaw)
		)
		if keyDirection.Magnitude < 1e-4 then keyDirection = Vector3.new(0, 1, 0) end
		keyDirection = keyDirection.Unit

		-- Ordinary Roblox local lights are range-limited. Keep the source close
		-- enough to cover common icon subjects while scaling naturally by bounds.
		local keyDistance = math.clamp(radius * 2.5, 1, 36)
		local lightRange = math.clamp(keyDistance + radius * 2.25, 8, 60)

		if config.strength > 0 then
			local keyHost = makeHost(KEY_NAME, center + keyDirection * keyDistance, center, radius)
			table.insert(created, keyHost)
			local key = Instance.new("SpotLight")
			key.Archivable = false
			key.Face = Enum.NormalId.Front
			key.Angle = 120
			key.Range = lightRange
			key.Brightness = config.strength
			key.Color = Color3.new(1, 1, 1)
			key.Shadows = config.shadows
			key.Parent = keyHost
		end

		if config.fillStrength > 0 then
			local cam = Workspace.CurrentCamera
			local fillDirection = -keyDirection
			if cam then
				local towardCamera = cam.CFrame.Position - center
				if towardCamera.Magnitude > 1e-4 then fillDirection = towardCamera.Unit end
			end
			local fillDistance = math.clamp(radius * 1.75, 0.75, 28)
			local fillHost = makeHost(FILL_NAME, center + fillDirection * fillDistance, center, radius)
			table.insert(created, fillHost)
			local fill = Instance.new("PointLight")
			fill.Archivable = false
			fill.Range = math.clamp(fillDistance + radius * 2, 8, 60)
			fill.Brightness = config.fillStrength
			fill.Color = Color3.new(1, 1, 1)
			fill.Shadows = false
			fill.Parent = fillHost
		end
	end)

	if not ok then
		close()
		warn("[PixelForge] Studio light rig could not be created: " .. tostring(err))
		return nil
	end
	return close
end

recover()

return StudioLight
