--!nocheck
-- In-memory store for the capture session's shots (the dock filmstrip).
--
-- Ownership rules (agreed in the v2 design review — do not blur them):
--  * A shot owns its immutable full-res RGBA buffer, its name, its edit
--    params, and its own small thumbnail EditableImage. Shots NEVER own the
--    active editing surface: state.previewEditableImage/fullEditableImage are
--    rebuilt by Capture.run and by shot selection, and destroyed freely — a
--    shot's images must never be aliased there.
--  * Buffers may be shared by reference with state.originalBuffer because the
--    edit pipeline treats source buffers as read-only.
--  * state.displayBuffer/fullEditableImage are capped display-only surfaces;
--    exact high-resolution pixels remain in state.originalBuffer/the shot.
--  * The store never auto-evicts: when full, capture is blocked with an
--    actionable message. Removal is explicit (filmstrip ✕, with the caller
--    holding the shot for its undo window; destroyShot() finalizes).

local Session = {}

-- The complete per-shot edit parameter set. Shared with EditorUI/init so
-- copy-in/copy-out can never drift from the state fields.
Session.EDIT_KEYS = {
	"adjustmentsEnabled", "hueShift", "saturation", "brightness", "contrast",
	"outlineFollows", "effectSpace",
	"outlineEnabled", "outlineThickness", "outlineColor", "outlineOpacity",
	"chromaticEnabled", "chromaticAmount",
	"glowEnabled", "glowRadius", "glowColor", "glowOpacity",
	"shadowEnabled", "shadowOffsetX", "shadowOffsetY", "shadowBlur",
	"shadowColor", "shadowOpacity",
	"innerShadowEnabled", "innerShadowOffsetX", "innerShadowOffsetY", "innerShadowBlur",
	"innerShadowColor", "innerShadowOpacity",
}

local MAX_SHOTS = 12
local MAX_BYTES = 128 * 1024 * 1024
local THUMB = 64

function Session.create(deps)
	local CaptureMath = deps.CaptureMath
	local AssetService = deps.AssetService or game:GetService("AssetService")
	local detached = {}

	local shots = {} -- ordered oldest → newest
	local selectedId = nil
	local nextId = 1
	local subscribers = {}

	local function notify()
		for _, cb in subscribers do
			pcall(cb)
		end
	end

	local api = {}

	function api.subscribe(cb): () -> ()
		table.insert(subscribers, cb)
		return function()
			local i = table.find(subscribers, cb)
			if i then table.remove(subscribers, i) end
		end
	end

	function api.shots()
		return shots
	end

	function api.count(): number
		return #shots
	end

	function api.totalBytes(): number
		local total = 0
		for _, s in shots do
			total += buffer.len(s.buffer) + (if s.subjectMask then buffer.len(s.subjectMask) else 0)
		end
		for shot in detached do total += buffer.len(shot.buffer) + (if shot.subjectMask then buffer.len(shot.subjectMask) else 0) end
		return total
	end

	function api.isFull(additionalBytes: number?): boolean
		local incoming = math.max(0, tonumber(additionalBytes) or 0)
		local total = api.totalBytes()
		local retained = #shots
		for _ in detached do retained += 1 end
		return retained >= MAX_SHOTS or total >= MAX_BYTES or total + incoming > MAX_BYTES
	end

	function api.get(id)
		for _, s in shots do
			if s.id == id then return s end
		end
		return nil
	end

	function api.selectedId()
		return selectedId
	end

	function api.selected()
		return if selectedId then api.get(selectedId) else nil
	end

	function api.select(id)
		selectedId = id
		notify()
	end

	local function copyEdits(from, to)
		for _, k in Session.EDIT_KEYS do
			to[k] = from[k]
		end
		return to
	end

	-- Snapshot the just-captured state into a new shot. The buffer reference is
	-- shared with state.originalBuffer (read-only downstream); the thumb is the
	-- shot's own EditableImage built from the preview buffer.
	function api.pushFromState(state)
		local incomingBytes = if state.originalBuffer then buffer.len(state.originalBuffer) else 0
		incomingBytes += if state.subjectMask then buffer.len(state.subjectMask) else 0
		if api.isFull(incomingBytes) then
			return nil, "Session is full — remove shots from the filmstrip (or Start over) before capturing more."
		end
		if not state.originalBuffer then
			return nil, "No capture to store."
		end
		local shot = {
			id = nextId,
			name = state.capturedName or "Icon",
			buffer = state.originalBuffer,
			subjectMask = state.subjectMask,
			width = state.originalWidth,
			height = state.originalHeight,
			hasTransparency = state.capturedHasTransparency == true,
			edits = copyEdits(state, {}),
			uploadedId = nil,
			savedPath = nil,
			thumb = nil,
			thumbW = 0,
			thumbH = 0,
		}
		nextId += 1

		-- Thumbnail from the (already ≤128px) preview buffer.
		pcall(function()
			local pw, ph = state.previewWidth, state.previewHeight
			local src = state.previewBuffer
			if not src or pw <= 0 or ph <= 0 then return end
			local scale = THUMB / math.max(pw, ph)
			local tw = math.max(1, math.floor(pw * math.min(scale, 1) + 0.5))
			local th = math.max(1, math.floor(ph * math.min(scale, 1) + 0.5))
			local tbuf = if scale < 1
				then CaptureMath.resizeAndCrop(src, pw, ph, 0, 0, pw, ph, tw, th)
				else src
			shot.thumb = AssetService:CreateEditableImage({ Size = Vector2.new(tw, th) })
			shot.thumb:WritePixelsBuffer(Vector2.zero, Vector2.new(tw, th), tbuf)
			shot.thumbW, shot.thumbH = tw, th
		end)

		table.insert(shots, shot)
		selectedId = shot.id
		notify()
		return shot
	end

	-- Refresh a shot's thumbnail after its edits changed (cheap enough to run
	-- on the render settle, not per slider tick).
	function api.refreshThumb(id, rgbaBuf, w, h)
		local shot = api.get(id)
		if not shot or not rgbaBuf then return end
		pcall(function()
			local scale = THUMB / math.max(w, h)
			local tw = math.max(1, math.floor(w * math.min(scale, 1) + 0.5))
			local th = math.max(1, math.floor(h * math.min(scale, 1) + 0.5))
			local tbuf = if scale < 1
				then CaptureMath.resizeAndCrop(rgbaBuf, w, h, 0, 0, w, h, tw, th)
				else rgbaBuf
			if shot.thumb and shot.thumbW == tw and shot.thumbH == th then
				shot.thumb:WritePixelsBuffer(Vector2.zero, Vector2.new(tw, th), tbuf)
			else
				if shot.thumb then pcall(function() shot.thumb:Destroy() end) end
				shot.thumb = AssetService:CreateEditableImage({ Size = Vector2.new(tw, th) })
				shot.thumb:WritePixelsBuffer(Vector2.zero, Vector2.new(tw, th), tbuf)
				shot.thumbW, shot.thumbH = tw, th
			end
		end)
		notify()
	end

	function api.updateEdits(id, state)
		local shot = api.get(id)
		if not shot then return end
		copyEdits(state, shot.edits)
	end

	function api.setName(id, name)
		local shot = api.get(id)
		if shot and name ~= "" then
			shot.name = name
			notify()
		end
	end

	function api.markUploaded(id, assetId)
		local shot = api.get(id)
		if shot then
			shot.uploadedId = assetId
			notify()
		end
	end

	function api.markSaved(id, path)
		local shot = api.get(id)
		if shot then
			shot.savedPath = path
			notify()
		end
	end

	function api.isUnexported(shot): boolean
		return shot.uploadedId == nil and shot.savedPath == nil
	end

	-- Detach a shot WITHOUT destroying its thumb (the caller may restore it
	-- within the undo window). destroyShot() finalizes.
	function api.remove(id)
		for i, s in shots do
			if s.id == id then
				table.remove(shots, i)
				detached[s] = true
				if selectedId == id then
					local fallback = shots[math.min(i, #shots)]
					selectedId = if fallback then fallback.id else nil
				end
				notify()
				return s, i
			end
		end
		return nil
	end

	function api.restore(shot, index)
		if not detached[shot] or not shot.buffer then return end
		detached[shot] = nil
		table.insert(shots, math.clamp(index or #shots + 1, 1, #shots + 1), shot)
		selectedId = shot.id
		notify()
	end

	function api.destroyShot(shot)
		detached[shot] = nil
		if shot.thumb then
			pcall(function() shot.thumb:Destroy() end)
			shot.thumb = nil
		end
		shot.buffer = nil
		shot.subjectMask = nil
	end

	function api.clear()
		for _, s in shots do
			api.destroyShot(s)
		end
		for shot in detached do api.destroyShot(shot) end
		table.clear(shots)
		selectedId = nil
		notify()
	end

	return api
end

return Session
