-- Pose-from-animation time application without a Studio Animator.
-- Run with: luau tests/AnimationPose.spec.luau

local AnimationPose = require("../src/AnimationPose")

do
	assert(AnimationPose.lengthIsReady(1.2) == true)
	assert(AnimationPose.lengthIsReady(0) == false, "Length 0 is the unloaded track")
	assert(AnimationPose.lengthIsReady(-1) == false)
	assert(AnimationPose.lengthIsReady(0 / 0) == false)
	assert(AnimationPose.lengthIsReady(nil) == false)
	assert(AnimationPose.lengthIsReady("1") == false)
end

-- First apply must not invent a TimePosition while Length is still 0.
do
	assert(AnimationPose.timePosition(0, 0) == nil, "unloaded track cannot be scrubbed")
	assert(AnimationPose.timePosition(0.5, 0) == nil)
end

do
	local t = AnimationPose.timePosition(0, 2)
	assert(t == 0, "start frame")
	t = AnimationPose.timePosition(1, 2)
	assert(t == 2, "end frame")
	t = AnimationPose.timePosition(0.25, 8)
	assert(t == 2, "quarter of 8s")
	t = AnimationPose.timePosition(1.5, 4)
	assert(t == 4, "normalized time clamps")
	t = AnimationPose.timePosition(-0.2, 4)
	assert(t == 0, "negative normalized time clamps")
end

print("Animation pose time helpers passed")
