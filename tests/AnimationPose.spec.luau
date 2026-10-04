-- Edit-mode posing regressions against a minimal fake rig.
-- Run with: luau tests/AnimationPose.spec.luau
--
-- The fake Animator models Studio edit mode faithfully on the point that
-- broke posing: a playing track writes joint transforms ONLY when
-- Animator:StepAnimations is called, and track.Length is 0 until the asset
-- has loaded.

local AnimationPose = require("../src/AnimationPose")

-- ---------------------------------------------------------------------
-- Fake instances

local IS_A = {
	Model = { Model = true, Instance = true },
	Folder = { Folder = true, Instance = true },
	Humanoid = { Humanoid = true, Instance = true },
	Animator = { Animator = true, Instance = true },
	Animation = { Animation = true, Instance = true },
	Motor6D = { Motor6D = true, JointInstance = true, Instance = true },
	Part = { Part = true, BasePart = true, Instance = true },
	LocalScript = { LocalScript = true, LuaSourceContainer = true, Instance = true },
	StringValue = { StringValue = true, Instance = true },
}

local Fake = {}

-- Parent assignment behaves like Studio: it moves the child between lists.
local function setParent(self, parent)
	local current = rawget(self, "_parent")
	if current then
		local list = current.children
		for i, child in list do
			if child == self then table.remove(list, i) break end
		end
	end
	rawset(self, "_parent", parent)
	if parent then table.insert(parent.children, self) end
end

Fake.__index = function(self, key)
	if key == "Parent" then return rawget(self, "_parent") end
	return Fake[key]
end
Fake.__newindex = function(self, key, value)
	if key == "Parent" then setParent(self, value) else rawset(self, key, value) end
end

local function new(className: string, name: string?, parent: any?)
	local self = setmetatable({
		ClassName = className,
		Name = name or className,
		Archivable = true,
		children = {},
		attributes = {},
	}, Fake)
	if parent then self.Parent = parent end
	return self
end

function Fake:IsA(className: string): boolean
	return IS_A[self.ClassName][className] == true
end

function Fake:GetDescendants()
	local out = {}
	local function walk(node)
		for _, child in node.children do
			table.insert(out, child)
			walk(child)
		end
	end
	walk(self)
	return out
end

function Fake:FindFirstChildOfClass(className: string)
	for _, child in self.children do
		if child.ClassName == className then return child end
	end
	return nil
end

function Fake:FindFirstChildWhichIsA(className: string, recursive: boolean?)
	local list = if recursive then self:GetDescendants() else self.children
	for _, child in list do
		if child:IsA(className) then return child end
	end
	return nil
end

function Fake:FindFirstAncestorWhichIsA(className: string)
	local node = self.Parent
	while node do
		if node:IsA(className) then return node end
		node = node.Parent
	end
	return nil
end

function Fake:GetFullName(): string
	local parts = {}
	local node = self
	while node do
		table.insert(parts, 1, node.Name)
		node = node.Parent
	end
	return table.concat(parts, ".")
end

function Fake:GetAttribute(key: string) return self.attributes[key] end
function Fake:SetAttribute(key: string, value: any) self.attributes[key] = value end
function Fake:Destroy() self.Parent = nil; self.destroyed = true end

-- Edit-mode Animator: tracks never advance or write on their own.
local loadDelayFrames = 3
local stepCalls = 0

local function makeTrack(animator, animation)
	local track = { TimePosition = 0, Length = 0, playing = false, speed = 1, framesLeft = loadDelayFrames }
	function track:Play(_fade, _weight, speed) self.playing = true; self.speed = speed or 1 end
	function track:AdjustSpeed(speed) self.speed = speed end
	function track:Stop() self.playing = false end
	function track:Destroy() self.destroyed = true end
	track.animation = animation
	table.insert(animator.tracks, track)
	return track
end

local function attachAnimatorBehaviour(animator)
	animator.tracks = {}
	function animator:LoadAnimation(animation) return makeTrack(self, animation) end
	function animator:StepAnimations(_dt)
		stepCalls += 1
		local rig = self.Parent.Parent
		for _, track in self.tracks do
			if track.playing and track.Length > 0 then
				for _, d in rig:GetDescendants() do
					if d.ClassName == "Motor6D" then
						d.Transform = string.format("%s@%.3f", track.animation.Name, track.TimePosition)
					end
				end
			end
		end
	end
	return animator
end

-- Heartbeat stand-in: Wait() advances asset loading by one frame.
local allTracks = {}
local heartbeatConns = {}
local RunService = {
	IsRunning = function() return false end,
	Heartbeat = {
		Wait = function()
			for _, track in allTracks do
				if track.framesLeft > 0 then
					track.framesLeft -= 1
					if track.framesLeft == 0 then track.Length = 2 end
				end
			end
			return 1 / 60
		end,
		Connect = function(_, fn)
			local conn = { fn = fn }
			function conn:Disconnect() heartbeatConns[self] = nil end
			heartbeatConns[conn] = true
			return conn
		end,
	},
}
local function tickHeartbeat(dt: number)
	for conn in heartbeatConns do conn.fn(dt) end
end

local function buildRig(opts)
	opts = opts or {}
	local rig = new("Model", "Avatar", new("Folder", "Workspace"))
	local humanoid = new("Humanoid", "Humanoid", rig)
	if not opts.noAnimator then
		attachAnimatorBehaviour(new("Animator", "Animator", humanoid))
	end
	local root = new("Part", "HumanoidRootPart", rig)
	root.Anchored = true
	local torso = new("Part", "UpperTorso", rig)
	torso.Anchored = opts.anchored == true
	torso.CFrame = "authored-torso"
	local motor = new("Motor6D", "Waist", torso)
	motor.Part0 = root
	motor.Part1 = torso
	motor.Transform = "rest"
	local emotes = new("Folder", "Emotes", rig)
	local wave = new("Animation", "Wave", emotes)
	wave.AnimationId = "rbxassetid://507770239"
	local cheer = new("Animation", "Cheer", emotes)
	cheer.AnimationId = "rbxassetid://507770677"
	-- Animate-script duplicate of Wave plus a generic dance child.
	local animate = new("LocalScript", "Animate", rig)
	local waveValue = new("StringValue", "wave", animate)
	local waveCopy = new("Animation", "WaveAnim", waveValue)
	waveCopy.AnimationId = "rbxassetid://507770239"
	local danceValue = new("StringValue", "dance", animate)
	local dance2 = new("Animation", "Animation2", danceValue)
	dance2.AnimationId = "rbxassetid://507776720"
	return rig, motor, torso, humanoid, { wave = wave, cheer = cheer }
end

local selected = nil
local fakeNow = 0
local function makePose()
	return AnimationPose.create({
		clock = function() return fakeNow end,
		getSelectedModel = function() return selected end,
		RunService = RunService,
		spawn = function(fn) fn() end,
		newInstance = function(className)
			local inst = new(className)
			attachAnimatorBehaviour(inst)
			return inst
		end,
	})
end

-- Track every created track so the fake Heartbeat can "load" them.
do
	local original = makeTrack
	makeTrack = function(animator, animation)
		local track = original(animator, animation)
		table.insert(allTracks, track)
		return track
	end
end

-- ---------------------------------------------------------------------
-- Tests

do -- options: authored folder wins over Animate duplicates; generic names read well
	local rig = buildRig()
	selected = rig
	local pose = makePose()
	assert(pose.available(), "rig with Humanoid + Animations is poseable")
	local labels = {}
	for _, option in pose.options() do table.insert(labels, option.label) end
	assert(table.concat(labels, ",") == "Cheer,dance 2,Wave", "labels: " .. table.concat(labels, ","))
end

do -- the reported bug: apply must step the Animator so the joints really pose
	local rig, motor, _, _, anims = buildRig()
	selected = rig
	local pose = makePose()
	stepCalls = 0
	local ok, err = pose.apply(anims.wave)
	assert(ok, "apply failed: " .. tostring(err))
	assert(stepCalls > 0, "edit mode needs Animator:StepAnimations")
	assert(motor.Transform == "Wave@1.000", "held mid-animation, got " .. tostring(motor.Transform))
	pose.setTime(0.25)
	assert(motor.Transform == "Wave@0.500", "scrub writes the joint, got " .. tostring(motor.Transform))
	pose.step(1)
	assert(motor.Transform == string.format("Wave@%.3f", 0.5 + 1 / 30), "step forward one frame")
	pose.setTime(1)
	assert(motor.Transform ~= "Wave@0.000", "end of the track must not wrap to frame 0")
	pose.clear()
	assert(motor.Transform == "rest", "clear restores the rest pose synchronously")
	assert(not pose.isActive())
end

do -- switching animations is never undone by a late restore of the previous one
	local rig, motor, _, _, anims = buildRig()
	selected = rig
	local pose = makePose()
	assert(pose.apply(anims.wave))
	assert(pose.apply(anims.cheer))
	assert(motor.Transform == "Cheer@1.000", "second pose holds, got " .. tostring(motor.Transform))
	assert(pose.activeName() == "Cheer")
	pose.clear()
	assert(motor.Transform == "rest")
end

do -- playback advances through Heartbeat and pauses on the shown frame
	local rig, motor, _, _, anims = buildRig()
	selected = rig
	local pose = makePose()
	assert(pose.apply(anims.wave))
	pose.setPlaying(true)
	assert(pose.isPlaying())
	tickHeartbeat(0.5)
	assert(motor.Transform == "Wave@1.500", "playback stepped, got " .. tostring(motor.Transform))
	pose.setPlaying(false)
	tickHeartbeat(0.5)
	assert(motor.Transform == "Wave@1.500", "paused frame holds")
	pose.clear()
	assert(next(heartbeatConns) == nil, "playback connection released")
end

do -- deselect invalidates the pose
	local rig, _, _, _, anims = buildRig()
	selected = rig
	local pose = makePose()
	assert(pose.apply(anims.wave))
	assert(pose.targetStillValid())
	selected = nil
	assert(not pose.targetStillValid(), "deselect must clear the pose")
end

do -- rigs without an Animator get a temporary, non-archivable one
	local rig, motor, _, humanoid, anims = buildRig({ noAnimator = true })
	selected = rig
	local pose = makePose()
	assert(pose.available(), "Humanoid without Animator is still poseable")
	assert(pose.apply(anims.wave))
	local temp = humanoid:FindFirstChildOfClass("Animator")
	assert(temp and temp.Archivable == false, "temporary Animator is not saved with the place")
	assert(motor.Transform == "Wave@1.000")
	pose.clear()
	assert(humanoid:FindFirstChildOfClass("Animator") == nil, "temporary Animator removed")
	assert(motor.Transform == "rest")
end

do -- anchored joint parts are released while posing and restored exactly
	local rig, _, torso, _, anims = buildRig({ anchored = true })
	selected = rig
	local pose = makePose()
	assert(pose.apply(anims.wave))
	assert(torso.Anchored == false, "anchored Part1 cannot follow its joint")
	assert(torso:GetAttribute("PixelForgePoseAnchored") == true, "crash-safe marker written")
	torso.CFrame = "posed"
	pose.clear()
	assert(torso.Anchored == true and torso:GetAttribute("PixelForgePoseAnchored") == nil)
	assert(torso.CFrame == "authored-torso", "authored placement restored")

	-- recover() heals a marker left by a crash.
	torso.Anchored = false
	torso:SetAttribute("PixelForgePoseAnchored", true)
	AnimationPose.recover(rig)
	assert(torso.Anchored == true and torso:GetAttribute("PixelForgePoseAnchored") == nil)
end

do -- an asset that never loads fails loudly and leaves the rig at rest
	local rig, motor, _, _, anims = buildRig()
	selected = rig
	local pose = makePose()
	loadDelayFrames = math.huge
	-- Time out quickly: each Heartbeat wait jumps the fake clock forward.
	local originalWait = RunService.Heartbeat.Wait
	RunService.Heartbeat.Wait = function()
		fakeNow += 1
		return originalWait()
	end
	local ok, err = pose.apply(anims.cheer)
	RunService.Heartbeat.Wait = originalWait
	loadDelayFrames = 3
	assert(not ok and type(err) == "string", "timeout reported")
	assert(motor.Transform == "rest" and not pose.isActive())
end

print("AnimationPose.spec: all passed")
