--!nocheck
-- Single source of truth for the plugin version + per-version release notes.
-- Bumping VERSION (and adding a new entry at the top of ENTRIES) is enough to
-- trigger the changelog dialog on next plugin load for any user whose stored
-- LastSeenVersion is older. Entries are kept newest-first so the dialog reads
-- top-down from the freshest release.

local Changelog = {}

Changelog.VERSION = "2.0.0"

export type Entry = {
	version: string,
	date: string?,
	changes: { string },
}

Changelog.ENTRIES = {
	{
		version = "2.0.0",
		date = "2026-07-10",
		changes = {
			"PixelForge now looks and feels like part of Studio. Every panel, button, and label follows your Studio theme (light or dark, switching live), uses Studio's own fonts, and option pickers are real dropdowns that show every choice at once instead of arrow-cycling blind.",
			"Solid backgrounds now always come out the exact color you picked, in every scene. Previously an Atmosphere in your Lighting could silently replace the solid color with the sky.",
			"New layered effects in the editor: outer glow (any color), drop shadow, and a background fill (solid or vertical gradient) — all live-previewed, non-destructive, saved in presets, and applied by Batch Export.",
			"A proper color picker. Click any color swatch to open an HSV picker with a hue bar, hex entry, and quick swatches — no more cycling through 8 fixed colors.",
			"Capture history: your last five captures are kept as clickable thumbnails on the Result tab. Retake never destroys work anymore — bring any recent shot back with one click and compare versions freely.",
			"Frame and shoot without touching the dock: the viewport crop now carries a mini action bar with exact pixel width/height entry and a Capture button. Slider values can also be typed exactly.",
			"The dock is now a results gallery: a big pinned preview, Capture/Upload/Save, and your recent shots — nothing else in the way. ALL capture setup (mode, size, background, camera, presets) lives in a clean Capture settings panel one click away, and the Uploader banner only appears when something actually needs fixing.",
			"Aim where you're looking: the viewport crop now carries the camera controls too — Front / 3/4 / Top / Tilt / Fit buttons under the size boxes and Capture, plus the drag handles to orbit, pan, and zoom. Numeric camera controls remain in settings under Advanced.",
			"Batch Export flows better: the setup mirrors your Explorer selection live (no more 'Use Explorer selection' button), and re-running an export with the same name merges into the same Library folder instead of creating a duplicate.",
			"Faster and safer: the pixel pipeline is natively compiled (several times faster at full resolution), a crash mid-capture can no longer leave your scene invisible or your lighting missing (both self-heal on next open), double-clicking Upload or Save can't create duplicates anymore, and Batch Export retries never re-save files or duplicate Library folders.",
			"Batch Export ID tables that are too big for Studio's text box are now saved as a .txt next to your exported PNGs, so no ID is ever silently lost.",
		},
	},
	{
		version = "1.8.0",
		date = "2026-07-06",
		changes = {
			"Snappier buttons and status: Upload, Save PNG, and Batch Export now check the Uploader in the background with immediate feedback instead of appearing frozen when it is offline, the readiness label resolves as soon as you open the Finish tab, Library search no longer rebuilds on every keystroke, and Whole view hands the camera back to Studio after reopening the dock.",
			"Your framing is never thrown away anymore. Selecting a model that is already on screen keeps your exact camera setup (it only auto-fits when the selection is off screen), and reopening the dock no longer snaps the camera back to old slider values.",
			"What you see is what you capture. Moving the camera with Studio's own controls (scroll, right-drag) now flows into PixelForge's framing sliders live, so captures, presets, and the crop overlay always match the viewport.",
			"A faster first-icon workflow: the Frame tab now shows when your selection is ready and has a one-click Capture selected button that takes you straight to the finished preview.",
			"Closing PixelForge no longer throws away your work. Reopen it to resume the same capture, adjustments, framing, and whole-view camera; use the new Start over action when you actually want a clean slate.",
			"Uploader readiness is visible before you click. PixelForge now distinguishes Ready, Save-only, and Offline, enables Save PNG and Upload independently, and gives the exact next step when setup is incomplete.",
			"Camera framing is friendlier: new Front, 3/4, Top, and Tilt recipes cover common icon angles, Roll adds precise frame tilt, and the detailed numeric controls now sit under a tidy Advanced camera section.",
			"Preview transparent edges with confidence against checker, dark, or light backgrounds, and inspect the icon fitted or at 128 px and 64 px without changing the exported image.",
			"Save PNG is now a clearly labeled action, capture errors catch models outside Workspace or without Parts, and the first-run guide focuses on making an icon before optional Uploader setup.",
			"Library search finds icons, folders, and asset IDs, including icons inside folders. PixelForge also exposes bindable Studio actions for Capture, Frame selection, and Save last PNG.",
			"Batch Export now opens immediately when the Uploader is offline. Its setup renders first while localhost is checked in the background, then shows the appropriate ready, save-only, or start-it guidance.",
		},
	},
	{
		version = "1.7.0",
		date = "2026-06-23",
		changes = {
			"Much cleaner background removal. Transparent captures now use a new matting method that no longer picks up colored tints, fringes, or a washed-out look on plain solid models. Surfaces facing away no longer come out stained, and edges are crisp.",
			"No more sun/moon glow bleeding into your icons, even in an empty world. The sky (including the sun and moon) is fully removed during a transparent capture, so nothing from the background leaks into the thumbnail. Your model's own lighting and colors are kept.",
			"Fixed a faint white/grey outline that could form around icons. Edge pixels now resolve to the model's real color instead of being washed toward white, so icons stay clean when Roblox shrinks them for thumbnails.",
			"Your scene's lighting is now protected during capture. The plugin briefly borrows your Atmosphere and color-correction to take the shot; it now keeps them safe and always puts them back, and repairs them automatically on the next open if Studio ever closes or errors mid-capture.",
			"Nearby props no longer sneak into a capture. Only the model you selected is shown now — a sign, lollipop, or other object sitting next to it is hidden along with the rest of the scene, instead of sometimes appearing in the icon.",
			"Spin the camera around your model right in the viewport. Grab one of the round blue handles on the edges of the crop box and drag — left/right turns the model, up/down tilts it — always orbiting around the selected model. The Yaw/Pitch sliders update as you go.",
		},
	},
	{
		version = "1.6.1",
		date = "2026-06-01",
		changes = {
			"Cleaner icon edges: uploaded icons no longer get a faint grey or black outline when Roblox shrinks them down for thumbnails and buttons. The fix now covers the whole edge, and also holds when you add a colored outline.",
			"Cleaner captures: the little colored axis markers some models show on their attachments no longer leak into the icon.",
			"Fixed: the info panel and the Upload settings window now open every time you click, not just the first time.",
		},
	},
	{
		version = "1.6.0",
		date = "2026-05-28",
		changes = {
			"Center camera now fits the model to the frame: it keeps your current angle but moves in or out so the model fills the icon, with no wasted space.",
			"Selecting a model now glides the camera to frame it automatically, keeping the angle you were already looking from.",
			"Frame your model right in the viewport: drag the round grip in the middle to move it, drag any corner to zoom, or scroll the wheel over the crop to zoom. The sliders still work too.",
			"New Whole view mode: capture whatever the Studio camera is showing (a full scene or build), not just a selected model. A switch at the top picks Selected model or Whole view.",
			"Whole view presets: save a camera position and reuse it later. These are kept separate from your model presets.",
			"Sharper effects: particles, beams, fire and glow are held still while capturing, so they come out crisp instead of smeared, with no dark edges when the icon is shrunk down.",
			"Cleaner Adjust panel: the preview stays pinned on screen while you drag the sliders, so you see changes live without scrolling.",
			"Batch Export has a new \"Auto-fit each model to the frame\" option. Turn it on and every model is sized to fill the icon on its own, so a mix of big and small models all come out framed the same.",
			"Simpler background controls, plus a clearer, easier-to-copy result after you upload.",
		},
	},
	{
		version = "1.5.0",
		date = "2026-05-25",
		changes = {
			"Batch Export: select multiple models in Explorer, pick a saved preset, and export them all at once. Save as PNGs, upload to Roblox, or both.",
			"Review before exporting: every model is captured first, then you get a list to uncheck the ones that didn't turn out right. Only the keepers are saved or uploaded.",
			"Preset Adjust settings (hue, saturation, brightness, contrast, outline) are applied to every icon in the batch, matching exactly what you see in the main window.",
		},
	},
	{
		version = "1.4.3",
		date = "2026-05-24",
		changes = {
			"Save PNG now always goes through the PixelForge Uploader. If it isn't running, the plugin shows you how to start it.",
		},
	},
	{
		version = "1.4.2",
		date = "2026-05-24",
		changes = {
			"Packaging and compatibility improvements for the Creator Store.",
		},
	},
	{
		version = "1.4.1",
		date = "2026-05-24",
		changes = {
			"Uploading now always goes through the PixelForge Uploader. If it isn't running, the plugin shows you how to start it (Upload settings).",
		},
	},
	{
		version = "1.4.0",
		date = "2026-05-24",
		changes = {
			"Batch Export: a new toolbar button captures a whole folder of models at once. Pick a saved preset, name the export, and choose to save the PNGs, upload them, or both. Needs the PixelForge Uploader running.",
			"Review before publishing: every model is captured first, then you get a grid to uncheck the ones that didn't turn out. Only the keepers are saved or uploaded.",
			"Tidy results: local PNGs go into a folder named after your export, and uploads land in a matching Library folder. Big batches are spaced out and retried gently if Roblox rate-limits, and uploads can still be held by moderation.",
			"Name your icons your way: use the model name, the parent's name, or a custom format with {name} {parent} {index} {date}, with a live preview. Names are automatically cleaned so they always save as files. A progress estimate shows how long a big batch has left.",
			"Optional id table: tick a box and Batch Export shows a copyable table of model name to image id at the end, ready to paste into your own ModuleScript so you can reference icons by name in code.",
			"Fix the stragglers: at the end you see which icons failed or were set aside, with one-click retry or re-capture, or jump to the model in Explorer to do it by hand.",
			"Presets get their own tab, with an Update button to overwrite a preset with your current setup. Presets include the Adjust settings too.",
			"Deleting a Library folder now also removes the icons inside it (it asks first). Your uploaded images on Roblox are not affected.",
		},
	},
	{
		version = "1.3.0",
		date = "2026-05-24",
		changes = {
			"Save your icon as a PNG: a new button next to Upload saves the captured icon as a transparent PNG. With the free PixelForge Uploader running it lands straight in a folder on your computer (Pictures/PixelForge by default) and opens it for you; saving needs no Open Cloud key.",
			"No Uploader? Save still works: if the Uploader isn't running, the same button automatically exports your icon through Studio itself, so you still get a transparent PNG with no extra tools. The Uploader stays the recommended one-click way, with nothing left behind.",
			"Capture a single part: point PixelForge at one Part or MeshPart, not just a Model, and it frames and captures it the same way.",
			"Cleaner names: uploaded and saved icons are now named after your Model (or part) directly, without the old \"Icon_\" prefix.",
		},
	},
	{
		version = "1.2.1",
		date = "2026-05-24",
		changes = {
			"Clearer upload errors: if a direct upload can't run, the status bar now tells you how to fix it (turn on the Studio Beta setting, or start the PixelForge Uploader) instead of showing a raw error message.",
		},
	},
	{
		version = "1.2.0",
		date = "2026-05-23",
		changes = {
			"Upload to Roblox: capture an icon and send it straight to your account or group via Open Cloud. Uploads run through the free PixelForge Uploader, a tiny tool you start with one command (needs Node.js; Upload settings has the command and a setup guide).",
			"Your Open Cloud API key now lives in the Uploader (it asks once, the first time you run it) instead of in the plugin - so nothing sensitive is stored in Studio. Upload settings shows the command and whether it's running.",
			"Uploaded icons go to the Library with the Image id you paste straight into ImageLabel.Image.",
			"Smaller, leaner plugin: PNG encoding moved into the Uploader, so captures upload faster with no in-Studio freeze.",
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
