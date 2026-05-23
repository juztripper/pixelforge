--!nocheck
-- Single source of truth for the plugin version + per-version release notes.
-- Bumping VERSION (and adding a new entry at the top of ENTRIES) is enough to
-- trigger the changelog dialog on next plugin load for any user whose stored
-- LastSeenVersion is older. Entries are kept newest-first so the dialog reads
-- top-down from the freshest release.

local Changelog = {}

Changelog.VERSION = "1.2.0"

export type Entry = {
	version: string,
	date: string?,
	changes: { string },
}

Changelog.ENTRIES = {
	{
		version = "1.2.0",
		date = "2026-05-23",
		changes = {
			"Upload to Roblox: capture an icon and send it straight to your account or group via Open Cloud. Uploads run through the free PixelForge Uploader app you run on your own computer (download link in Upload settings) - the same local-helper approach tools like Rojo use.",
			"Your Open Cloud API key now lives in the Uploader app (it asks once, on first launch) instead of in the plugin - so nothing sensitive is stored in Studio. Upload settings just links to the app and shows whether it's running.",
			"Uploaded icons go to the Library with the Image id you paste straight into ImageLabel.Image.",
			"Smaller, leaner plugin: PNG encoding moved into the app, so captures upload faster with no in-Studio freeze.",
			"Locally-installed copies with the CreateAssetAsync Studio Beta enabled can still upload without the app, as a fallback.",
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
