--!nocheck
-- Single source of truth for the plugin version + per-version release notes.
-- Bumping VERSION (and adding a new entry at the top of ENTRIES) is enough to
-- trigger the changelog dialog on next plugin load for any user whose stored
-- LastSeenVersion is older. Entries are kept newest-first so the dialog reads
-- top-down from the freshest release.

local Changelog = {}

Changelog.VERSION = "2.7.3"

export type Entry = {
	version: string,
	date: string?,
	changes: { string },
}

Changelog.ENTRIES = {
	{
		version = "2.7.3",
		date = "2026-11-15",
		changes = {
			"Neon models: fixed the soft tinted ring around Neon parts, which also pushed the outline away from the model and made a black stroke look blue. The edge now follows the solid part.",
			"Fixed a white rim on the model when a Neon part sat somewhere behind it. Neon parts that are not part of your model are now hidden for the capture at any distance.",
			"Particles from other models no longer land in the icon: nearby emitters are now switched off and cleared for the capture, then restored.",
		},
	},
	{
		version = "2.7.2",
		date = "2026-11-12",
		changes = {
			"Fixed big captures (like 1024 px) coming out with the sky behind the model instead of a transparent background on some PCs. Since Roblox's new Device Simulator, PixelForge's high-resolution mode stopped drawing the background on some Windows graphics setups; PixelForge now notices, captures at screen resolution instead, and tells you. For the sharpest icons, make the capture frame bigger on screen.",
		},
	},
	{
		version = "2.7.1",
		date = "2026-10-06",
		changes = {
			"Sharper Batch Export and AI agent icons: every capture now waits for the model's textures, so a model you never viewed up close no longer comes out blurry on its first shot.",
			"Preview in my UI works on UI that is hidden until it opens, like a shop frame or a disabled ScreenGui: it is shown for the preview and hidden again when you stop.",
			"AI agents: camera angles past 180 wrap around (215 is -145) instead of stopping at the front view, and the agent playbook now knows how to make gold versions that keep a textured pet's face. Update the Uploader to 2.7.2 for the new playbook.",
		},
	},
	{
		version = "2.7.0",
		date = "2026-10-05",
		changes = {
			"AI agents can use PixelForge: Claude Code, Cursor, Codex or any MCP tool can find your models, compare camera angles and effects on contact sheets, capture a whole consistent set, fix the weak icons, save or upload them, and hand you the image ids to wire into your game. Open the new Agent button on the PixelForge toolbar to turn it on and to see what the agent is doing.",
			"Agents can do everything you can: run, preview and save Capture Workflows (or make color, material and visibility versions on the fly, like every pet with its face hidden), shoot Whole view scenes and thumbnails from saved views, orbit around a picked part, organize the Library, and work with your PixelForge Studio filmstrip both ways: they can pick up shots you captured, or hand theirs over for you to fine-tune by hand.",
			"You stay in control: choose per action whether agents may do it, must ask first, or are blocked (uploads, preset and workflow changes, and Library organizing ask by default). Approve in the Agent panel or the Uploader window, once or for the whole session, and stop agent work any time. Agents capture temporary copies, so your models are never moved or edited, and Studio is always handed back as you left it: your camera, your capture session and Batch Export.",
			"Connect your AI tool in one step: run npx @rippersgames/pixelforge-uploader setup, pick Claude Code, Cursor or Codex, and follow the short next steps it prints (or the AI agents view in the Uploader window). Other MCP tools: setup --print shows what to add by hand.",
			"The Uploader got a new look: Home, AI agents and Settings views where every row is a button you can point at and click, live agent approvals and activity, and agent permissions. Update it with npx @rippersgames/pixelforge-uploader@latest (2.7.1 or newer).",
		},
	},
	{
		version = "2.6.0",
		date = "2026-10-05",
		changes = {
			"Posing works: pick an animation for any rig and the model actually takes the pose in edit mode. A new pose strip sits right above the capture bar with an animation menu, step back / forward, Play / Pause and a frame scrubber. Auto Fit refits as you pose, and the rig always returns to its rest pose when you deselect it, start over or close the session.",
			"Every Style reads clearly the moment you pick it: Silhouette, Sketch, Cel shade, Pixel art, Halftone and Duotone each start from their own tuned look. Sizes are now a percent of the icon, so a style looks the same from 16 px to 4096 px, and presets saved in 2.5.0 keep their exact look.",
			"Big Sketch exports are much faster.",
			"Capture Workflows: selecting a part inside a model (like an avatar's torso) now targets the whole model, so changes apply to every model in the batch and names read \"Avatar_Red\" instead of \"UpperTorso_Red\". Batch Export's New now opens the ready-made example workflow the first time.",
			"Smaller fixes: Copy buttons name the right shortcut for your system (Cmd+C on macOS, Ctrl+C on Windows), Whole view size boxes follow the frame while you drag, Batch review recounts kept icons on every click and opens scrolled to the top, tooltips no longer linger after a window closes, and the capture status line no longer cuts off.",
		},
	},
	{
		version = "2.5.0",
		date = "2026-10-03",
		changes = {
			"Cleaner edges: transparent captures now use an exact geometric edge by default. This removes the grain some users saw across the background, the white halo around bright models, and outlines that traced Neon glow instead of the model. Want the glow? Turn on Keep glow & bloom in the capture bar's ⚙ menu (outline, glow and shadow still hug the solid model).",
			"Silhouette Fit: with Auto Fit on, every capture now centres and tightens on the model's real rendered shape at any roll or angle, and the viewport frame updates to match. Works on every model, including meshes you don't own.",
			"Preview in my UI: select a hotbar slot, shop card or whole grid in your game UI and see your icons in it, live in the viewport, before you export. Available in PixelForge Studio and in Batch Export review (icons fill the slots in order). Your UI is always restored.",
			"New Style picker: Silhouette, Sketch (ink lines), Cel shade, Pixel art, Halftone and Duotone, each with just the controls that matter. Styles are saved in presets and work in Batch Export.",
			"Keep effects inside the image: outline, glow, shadow and sketch lines no longer clip at the edge. The icon shrinks only as much as the effects need.",
			"Batch Export review: every icon can now have its own effects. Open an icon's ⚙ to see its live result, change its look, Apply to all icons, or reframe and recapture it.",
			"Faster, sturdier exports: Batch Export sends icons in bundles, so other plugins sharing Studio's connection no longer make items fail. The Uploader checks Roblox much more often, uploads three at a time, and shows how long each upload took.",
			"The Uploader has a new home: run npx @rippersgames/pixelforge-uploader (the old pixelforge-uploader package keeps working but no longer gets updates). Your saved API key and settings carry over automatically.",
			"Save PNG into a subfolder: set a save folder in PixelForge Studio (Name & save folder) to keep each project's icons apart.",
			"Help & quick fixes (⋯ menu): answers to the most common setup questions plus Run checks, which diagnoses the Uploader connection in one click.",
			"Editing gets the whole viewport: while PixelForge Studio is open the capture frame steps aside, so your game UI and scene are unobstructed. Click Capture (in the Studio header or the toolbar) or close the window to frame the next shot.",
			"Closing Batch Export no longer loses work: reopening it returns to your review (or your finished export and its ID table), and your game UI is restored as soon as the window closes.",
		},
	},
	{
		version = "2.2.1",
		date = "2026-09-02",
		changes = {
			"Transparent captures no longer keep the real sky or ground when the camera is exactly axis-aligned (Yaw 90 / Pitch 0, including migrated v1.8 side-view presets). The fog backstop now uses a real-size bounding box and sits off the look axis so Studio cannot cull it.",
		},
	},
	{
		version = "2.2.0",
		date = "2026-07-28",
		changes = {
			"Auto Fit is now exact and portable. PixelForge projects every corner of the complete target into the real capture rectangle, including its off-centre position, output aspect, viewport size, FOV, camera angle, roll, depth, and pivot. The limiting edges touch the frame without clipping, and the same preset adapts independently to differently-sized models in single capture, Batch Export, and Capture Workflows.",
			"Framing now has a clear opt-in Auto / Manual contract: an always-visible Auto Fit: ON / OFF button beside Model is the persistent toggle, while F, Frame Selection, view recipes, and Fit this icon fit once without changing that choice. Startup, Start over, and legacy or unmarked presets stay Manual; newly saved presets remember an explicit Auto choice. While Auto is on it stays fitted after frame, model, view, FOV, pivot, pose, or viewport changes, optional Fit padding adds deliberate breathing room, and a manual zoom or pan visibly switches Auto Fit off while keeping the user's exact composition.",
			"Interface size can be set to 100%, 125%, or 150% and persists independently of presets and Start over. The capture bar scales with that preference, Capture settings now grows and shrinks live with its visible controls and scrolls only when content exceeds the available viewport, and every capture handle has a much larger hit target.",
			"Particle capture is controllable per preset: keep authored particles, hide them, or make particle sprites face the camera with a stable world-up orientation. Particle travel and the source model are never rewritten.",
			"An optional key and fill light is previewed live and adds controllable angle, height, strength, fill, and shadows without changing the place's authored Lighting. The same temporary rig is recreated for capture, and every light and renderer change is restored even when capture fails.",
			"Fixed Humanoid name and health displays from other models appearing in icons, and tightened isolation so non-target effects nested under Attachments cannot leak into selected-model captures.",
			"Batch Export Review now returns to the same scroll position after previewing, reframing, or recapturing an icon, in both Simple and Capture Workflow batches.",
		},
	},
	{
		version = "2.1.0",
		date = "2026-07-15",
		changes = {
			"True-resolution capture now scales beyond the physical monitor: HD and 4K presets are built in, custom outputs support up to 4096 px per side, and PixelForge temporarily uses Studio's exact-resolution desktop emulation only when the requested crop needs more source pixels — then restores the user's previous emulator setup.",
			"The viewport action bar now scales gently with screen height while still fitting narrow Studio windows, so controls stay comfortable on small displays and readable on large or high-density monitors.",
			"Transparent edges now subtract a graded clean plate at every pixel and prefer reliable silhouette colors during alpha bleed, removing blue or tinted border artifacts while preserving the Atmosphere, Bloom, depth of field, blur, SunRays, color grading, exposure, and lighting seen in Studio.",
		},
	},
	{
		version = "2.0.1",
		date = "2026-07-15",
		changes = {
			"Capture internals rework: the fog backstop used during transparent captures is now sized and placed from the live view frustum — depth scales with the subject, coverage adapts to FOV and aspect — improving robustness for very large models and straight-on (Front/Top) camera angles.",
		},
	},
	{
		version = "2.0.0",
		date = "2026-07-13",
		changes = {
			"Batch Export now supports saved Capture Workflows: build multi-column variant matrices, filter targets and outputs with typed All/Any/Not conditions, mix presets and output names, dry-run the expanded plan, and review every generated or skipped icon before export.",
			"Workflow Dry Run is now a complete preflight workspace with search, status filters, target/group views, resolved property changes, explained skips and errors, Explorer navigation, direct group editing, memory estimates, and a safe handoff into Batch Export.",
			"Workflow authoring now includes workflow/group/variant duplication, reusable group templates, safe primitive-only JSON import/export, and spreadsheet TSV or simple CSV paste for variant matrices.",
			"Every workflow output carries an execution trace through conditions, mutations, sandbox preload, framing, capture, effects, and Review recapture. Skipped and failed Review cards expose Inspect with the source selected in Explorer.",
			"Workflow captures are non-destructive. Every output is replayed from a disposable clone of the original target, with typed visual-property changes, per-output dimensions and effects, bounded job/memory preflight, grouped Review, and deterministic reframe/retry.",
			"The viewport HUD opens independently, PixelForge Studio appears after the first capture, and its Studio button toggles the editor without ending the capture session.",
			"Animation posing is built in for selected rigs that contain animations, previewed efficiently on the real Workspace model.",
			"PixelForge Studio is a side-by-side workspace with the live result always visible, session history below it, clearer opt-in effects, and color adjustments disabled until requested.",
			"A full color picker is used throughout the plugin, with drag selection, numeric entry, recent colors, polished popup styling, and reliable dismissal while scrolling.",
			"Presets can be created or updated from capture and post-editing, and preserve the exact crop rectangle plus the complete effects setup.",
			"Selecting another model no longer moves the camera, F reliably fits it after plugin camera adjustments, and deselecting restores Studio navigation and the original FOV.",
			"Published session captures remember their own Roblox asset IDs. Selecting one shows its ID and Copy ID beside Upload; unpublished captures hide those controls.",
			"Complete frontend remake. Capturing now happens entirely in the viewport: a resizable capture frame with corner and edge handles, live output size and ratio readouts, and a floating action bar with mode, size, view angles, fine-tune camera, presets, and Capture.",
			"Direct-manipulation camera: drag inside the frame to orbit, hold Shift to pan, scroll to zoom, Ctrl/Cmd+scroll for FOV, or drag the rails along the frame edges. Clicking a model still selects it, and Studio's own camera moves keep flowing into your framing.",
			"New PixelForge Studio dock: every capture lands in a session filmstrip, so you can shoot several angles and pick the best. Each shot keeps its own name, effects, and published asset ID.",
			"The editor is a full workspace: a persistent preview with checker/dark/light backdrops and 128/64 px confidence views sits beside opt-in color grading, outline, inner shadow, glow, drop shadow, and chromatic aberration — with Save PNG and Upload always in reach.",
			"Whole-view mode gets a movable, resizable crop frame: position it anywhere over your scene and capture exactly that region.",
			"Presets are one system everywhere: apply or save capture presets from the viewport bar, then create or update presets from the Studio editor; they carry camera, crop, size, and the full effects stack.",
			"Final release polish keeps one capture frame across Model and Whole view, constrains every resize handle to the visible viewport, shows Simple Batch results in one icon grid, and restores visible Workflow Preview rows and diagnostics.",
			"Live Studio theme: the entire plugin now follows light/dark theme changes instantly, and every dialog was rebuilt to match Studio's native look.",
			"Batch Export and Library keep their proven flows in the new visual language.",
		},
	},
	{
		version = "1.9.0",
		date = "2026-07-11",
		changes = {
			"PixelForge has a new Studio-native frontend: Source Sans Pro, Studio theme colors, flat property groups, compact spacing, editable numeric fields, real dropdowns, visible checkboxes, and fixed action bars replace the old rounded-card form.",
			"The workflow is now Capture → Edit. Output size, background, and framing all live before Capture; Edit opens on a deliberate preview workspace with a stable output name, always-visible Uploader status, Retake, Save PNG, and Upload actions.",
			"A much stronger Effects editor adds chromatic aberration, outer glow, and soft drop shadows alongside color grading and outline. Clean, Sticker, Neon, and Dramatic looks are one-click starting points, every value remains editable, and presets plus Batch Export reproduce the complete effect stack. Silhouette effects appear for transparent model captures, where a real subject alpha boundary exists.",
			"Batch Export now starts from the current Explorer selection, shows a removable target queue, accepts loose Parts inside folders, uses the current main-window setup without requiring a saved preset, auto-fits models by default, and keeps Export above long review grids.",
			"The viewport guide explains its controls in place, becomes passive in Viewport mode, and disappears during Edit. Clicking PixelForge during a playtest now explains the editor-only limitation instead of silently doing nothing.",
			"Library now follows the same Studio-native visual system, exposes an explicit Move to menu, shows folder paths in global search results, and has accurate empty-folder guidance. Captured names also stay attached to their capture instead of changing when Explorer selection changes.",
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
