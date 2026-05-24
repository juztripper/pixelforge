--!nocheck
-- Staging: temporarily relocate a model to a distant, empty spot so the batch
-- (Mass Export) flow can capture it against a clean background, then put it back
-- exactly where it was.
--
-- Models a user wants to batch-capture often live in ReplicatedStorage or
-- ServerStorage (a folder of pets, say) and aren't rendered at all, or sit in
-- Workspace surrounded by other geometry that would leak into the shot. Capture
-- is screenshot-based, so the target must be in Workspace AND alone in frame.
-- `stage` records the original parent + pivot, parents the model into Workspace
-- and pivots it far out where nothing else is; `restore` puts both back. Models
-- are captured one at a time, so a single clear anchor is enough -- no spacing
-- needed between subjects.
--
-- Edit-mode only (the plugin never runs in play mode): no physics, so an
-- unanchored model won't drift while it sits at the anchor for a capture.

local Workspace = game:GetService("Workspace")

local Staging = {}

-- High and far from any normal build. hideOtherGeometry + the spawned backdrop
-- still cover anything that happens to be out here, so this is belt-and-braces.
local ANCHOR = CFrame.new(0, 50000, 0)

export type Token = {
	target: Instance,
	parent: Instance?,
	pivot: CFrame?,
}

-- Move `target` (a Model or BasePart) to the capture anchor in Workspace.
-- Returns a token to pass back to `restore`. Best-effort: a failure to move
-- still yields a token so the caller can attempt to restore.
function Staging.stage(target: Instance): Token
	local token: Token = { target = target, parent = target.Parent }
	local okPivot, pivot = pcall(function()
		return (target :: any):GetPivot()
	end)
	token.pivot = if okPivot then pivot else nil

	pcall(function()
		if target.Parent ~= Workspace then
			target.Parent = Workspace
		end
		;(target :: any):PivotTo(ANCHOR)
	end)
	return token
end

-- Put the model back to its original parent + world pivot. Idempotent and fully
-- pcall-guarded so a partial failure can't leave the place in a broken state.
function Staging.restore(token: Token?)
	if not token or not token.target then return end
	local target = token.target
	if token.parent then
		pcall(function()
			if target.Parent ~= token.parent then
				target.Parent = token.parent
			end
		end)
	end
	if token.pivot then
		pcall(function()
			(target :: any):PivotTo(token.pivot)
		end)
	end
end

return Staging
