--!nocheck
-- Single source of truth for the plugin version + per-version release notes.
-- Bumping VERSION (and adding a new entry at the top of ENTRIES) is enough to
-- trigger the changelog dialog on next plugin load for any user whose stored
-- LastSeenVersion is older. Entries are kept newest-first so the dialog reads
-- top-down from the freshest release.

local Changelog = {}

Changelog.VERSION = "1.1.2"

export type Entry = {
	version: string,
	date: string?,
	changes: { string },
}

Changelog.ENTRIES = {
	{
		version = "1.1.2",
		date = "2026-05-23",
		changes = {
			"Upload integration cleanup. The optional self-host proxy script now lives at a link (opened from Upload settings) instead of being bundled inside the plugin. Nothing changes for default-proxy users; how you capture, edit, and upload is identical.",
		},
	},
	{
		version = "1.1.1",
		date = "2026-05-23",
		changes = {
			"Compliance fix for the Creator Store: removed the prohibited InsertService:LoadAsset call that got the plugin disabled (\"Misusing Roblox Systems\").",
			"Uploads now create an Image asset directly instead of a Decal, so the id PixelForge gives you is already the Image id you paste into ImageLabel.Image -- no more Decal-vs-Image mismatch and no resolution step. Nothing changes for your setup: asset:write is still the only API key scope required, and the proxy is unchanged.",
		},
	},
	{
		version = "1.1.0",
		date = "2026-05-23",
		changes = {
			"Upload to Roblox now works on Creator-Store installs. PixelForge encodes your icon as PNG and sends it to the Open Cloud Assets API through a small Cloudflare Worker proxy.",
			"Default upload uses the PixelForge-hosted proxy: you only need to paste an asset:write API key and confirm your user or group id. The new Upload settings dialog walks you through getting the key and shows a live readiness banner.",
			"Library now shows the underlying Image asset id (what you actually paste into ImageLabel.Image) instead of the Decal wrapper id. The Decal id is still accessible via Copy Decal ID in the row's ⋯ menu for the rare case you need the wrapper. Thumbnails render via rbxthumb:// so they work consistently across both old and new uploads.",
			"Security-conscious users can switch the proxy to a self-hosted Cloudflare Worker from the same dialog, with a link to the worker script.",
			"Welcome dialog points new installs at the one-step setup instead of the old Studio Beta toggle.",
			"Local-installed plugins with the CreateAssetAsync Studio Beta enabled still work without any Open Cloud configuration as a dev-only fallback.",
		},
	},
	{
		version = "1.0.0",
		date = "2026-05-22",
		changes = {
			"First public release of PixelForge - Icon Tool.",
			"Transparent and solid background capture pipelines.",
			"Post-capture editor: hue, saturation, brightness, contrast, outline.",
			"Camera framing controls (FOV, orbit, pan) and saved user presets.",
			"Library widget for browsing and organising uploaded icons into folders.",
		},
	},
} :: { Entry }

-- Compare two semantic-ish version strings. Returns -1/0/1 like memcmp.
-- Accepts "1", "1.0", "1.0.0", "1.2.3-beta", etc; non-numeric segments fall
-- back to plain string compare so unknown formats still sort consistently.
function Changelog.compareVersions(a: string, b: string): number
	if a == b then return 0 end
	local function parts(v: string): { string }
		local out = {}
		for s in string.gmatch(v, "[^%.]+") do
			table.insert(out, s)
		end
		return out
	end
	local pa, pb = parts(a), parts(b)
	local n = math.max(#pa, #pb)
	for i = 1, n do
		local ai, bi = pa[i] or "0", pb[i] or "0"
		local na, nb = tonumber(ai), tonumber(bi)
		if na and nb then
			if na ~= nb then return if na < nb then -1 else 1 end
		else
			if ai ~= bi then return if ai < bi then -1 else 1 end
		end
	end
	return 0
end

-- Returns only the entries newer than `since`. If `since` is nil (e.g. user
-- is on a pre-versioning install) every entry is returned — caller decides
-- whether to actually display them.
function Changelog.entriesSince(since: string?): { Entry }
	if not since then return Changelog.ENTRIES end
	local out: { Entry } = {}
	for _, entry in Changelog.ENTRIES do
		if Changelog.compareVersions(entry.version, since) > 0 then
			table.insert(out, entry)
		end
	end
	return out
end

return Changelog
