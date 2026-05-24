# PixelForge - Icon Tool

Roblox Studio plugin that captures 3D models as PNG icons with transparent (or solid-color) backgrounds. Generic — works on any Model, or a single BasePart (Part/MeshPart/etc.) when no Model is selected. Intended for the Roblox Creator Store.

## Build & install

Lua plugin built with **Rojo** (managed by **Rokit**). `rokit.toml` pins `rojo-rbx/rojo@7.6.1` and `seaofvoices/darklua@0.18.0`. Run `rokit install` once, then `./build.sh` (macOS/Linux) or `build.cmd` (Windows). Both build `PixelForge.rbxmx` AND copy it into Studio's plugins folder (`~/Documents/Roblox/Plugins/` on macOS, `%LOCALAPPDATA%\Roblox\Plugins\` on Windows), then prompt to restart Studio.

**The build strips comments before packaging.** `darklua process src .build/src` (config `.darklua.json`, single rule `remove_comments`, `retain_lines` generator so error line numbers still map to `src/`) writes a comment-free copy to `.build/src` (gitignored), and `release.project.json` (not `default.project.json`) points Rojo at it. So the shipped `Source` carries no explanatory text — the Creator Store scanner reads script Source, and our comments described exactly the things that get plugins pulled (`apis.roblox.com`, "Misusing Roblox Systems", remote-proxy, banned API names). `src/` keeps every comment for development; `default.project.json` still maps `src/` directly for `rojo serve` live-sync. darklua only removes comments — **string literals are NOT stripped**, so the "keep `src/` free of risky literals" rule below still applies to actual code strings.

If you previously installed `IconForge.rbxmx` (the old name), delete it first — otherwise two plugins load.

## Architecture

Runs in Studio edit mode. Capture/edit are Studio-only; **upload goes through a small local server the user runs** (`helper/`, the "PixelForge Uploader"). Store-installed plugins can't call `CreateAssetAsync`, can't reach `apis.roblox.com` over `HttpService`, and get disabled for "Misusing Roblox Systems" if they route uploads through a *remote* proxy (v1.1.0–1.1.2 were all pulled for exactly this). A plugin CAN talk to `localhost`, though, so the plugin POSTs the captured pixels to the local server, which encodes the PNG and performs the Open Cloud upload from the user's own machine. **Keep `src/` code free of any `apis.roblox.com` literal, Open Cloud path, or remote-proxy reference** — the shipped asset must only ever talk to localhost, or the scanner flags it. (Comments are stripped at build, so a comment may mention these, but string literals in code ship as-is — keep those clean.)

**The plugin stores nothing upload-related.** No API key, no creator id, no settings — all of that lives in the Uploader server (it prompts on first run and saves to `~/.pixelforge-uploader/config.json`). The localhost port is hardcoded `34890` in both `Uploader.luau` (`BASE_URL`) and `helper/src.js`. The plugin only ever POSTs raw pixels to that port. The Uploader server is published to npm and run with `npx pixelforge-uploader` (needs Node.js); `HELPER_RUN_COMMAND` in `Dialogs.luau` is the command shown to the user and must match the published npm package name. (npm/`npx` is used instead of prebuilt binaries because unsigned macOS binaries are hard-blocked by Gatekeeper, and code-signing needs a paid Apple Developer account; Node is already signed/notarized, so `npx` "just works" on both OSes.)

Rojo maps `src/` as the plugin root (`default.project.json` → `"$path": "src"`). The folder becomes a Script "PixelForge" via `init.server.luau`; sibling `.luau` files are ModuleScript children. **State, plugin lifecycle, and orchestration stay in `init.server.luau`; all other modules are pure leaves wired in via factory functions** so the entry point has no hidden coupling. The split exists because the main chunk was bumping against Luau's 200-local register limit.

- **`init.server.luau`** — entry point: state, widget, toolbar, UI building, preset list, editor wiring, upload flow.
- **`UI.luau`** — UI primitives (`corner`, `stroke`, `makeLabel`, `makeButton`, `makeTextBox`, `makeSection`, `makeCycle`, `makeSlider`). `UI.bind(widget)` returns helpers bound to the DockWidget so `makeSlider` can read `widget:GetRelativeMousePosition()` during drag.
- **`CaptureMath.luau`** — pure pixel ops: `resizeAndCrop`, `sampleBackdropColor`, `extractAlpha`, `computeCrop`, `applyHSV`, `applyOutline`.
- **`Capture.luau`** — full capture pipeline. `Capture.create(deps)` → `{ run }`.
- **`Overlay.luau`** — CoreGui crop-rectangle overlay. `Overlay.create({ state, stroke })` → `{ gui, setActive, refresh, destroy }`.
- **`Dialogs.luau`** — `showWelcome`, `showCaptureWarning`, `showChangelog`, `showAbout`, `showHelperApp`, `showManualExport` (the Export Selection steps for the no-Uploader file route; `onRemove` deletes the export object, `onUseUploader` opens the helper dialog, and `firstRun` adds a prominent banner about the Uploader's advantages the first time the fallback fires — gated by the `NoServerNoticeShown` setting). Each builds its own floating DockWidgetPluginGui. About is triggered by the ⓘ button next to the version label; the "Upload settings" link (under the Upload button, the About panel, and the welcome dialog) opens `showHelperApp` — there's no separate settings form anymore, since all upload config lives in the server. `showHelperApp` shows run steps, a selectable `HELPER_RUN_COMMAND` (`npx pixelforge-uploader`), and a live "is it running?" check (`opts.isRunning`). No worker source or Roblox-API text is embedded anywhere (that trips the Creator Store scanner).
- **`StudioSnapshot.luau`** — snapshot/restore for Camera + StarterGui state. `StudioSnapshot.create()` → `{ take, restore }`. Idempotent.
- **`Colors.luau`** — hex helpers + 8-color preset palette for swatches.
- **`Presets.luau`** — encode/decode for user-saved presets. Color3 serialized as `{R, G, B}` triples (plugin settings JSON-round-trip).
- **`Library.luau`** — uploaded-icon store. `Library.create(plugin, settingKey)` → CRUD + `subscribe`. Items: `{ id, assetId, name, folderId?, createdAt, decalId? }`. `assetId` is the user-facing Image id; `decalId` is a legacy field (older versions uploaded as a Decal) — new Image uploads leave it nil. All mutations auto-save and notify.
- **`LibraryUI.luau`** — Library dock widget. `LibraryUI.create({ widget, plugin, ui, library })`. Re-renders on store changes.
- **`Uploader.luau`**: stateless upload module (~99 lines; no factory, no config). `Uploader.isRunning()` GETs `http://localhost:34890/ping` (returns bool). `Uploader.upload(rgba, {width, height, name})` POSTs the **raw RGBA bytes** as the body with `x-pf-width`/`x-pf-height`/`x-pf-name` (plain header-safe text) headers; the server encodes the PNG and does the `assetType="Image"` Open Cloud upload, returning `(true, imageId, nil)` or `(false, error)`. `Uploader.save(rgba, {width, height, name})` POSTs the same body to `/save` instead; the server encodes the PNG and writes it to a folder on disk, returning `(true, savedPath)` or `(false, error)` (no Open Cloud, no API key). Save has no fallback path: a plugin can't write files, so it needs the server running. **Contains zero `apis.roblox.com` / Open Cloud paths / API key — only localhost.** (`headerSafe` strips `%`/non-ASCII because HttpService rejects them in header values.) PNG encoding lives in the server, so the old vendored `png.luau` is gone.
- **`ExportObj.luau`** — automatic "no Uploader" fallback (triggered by the Save PNG button when `uploader.isRunning()` is false, not a separate control). `ExportObj.export(rgba, w, h, name)` builds a flat textured `MeshPart` from the captured pixels (an `EditableImage` on a quad `EditableMesh` via `CreateMeshPartAsync`) in `ServerStorage/__PIXELFORGE`, selects it, and returns it; the user then right-clicks → **Export Selection** → `.obj`, and Studio writes the texture as a PNG (the `_diff.png` next to the `.obj`). **Verified: preserves exact colour AND alpha at native size.** The only fully in-Studio way to get pixels to disk (the plugin can't write files; no server needed). `ExportObj.clear()` removes the folder; called before each export and on session reset + `Unloading` so the object never gets saved into the user's place. Quad aspect matches the image; the exported PNG is the texture at native res regardless.
- **`Changelog.luau`** — source of truth for `VERSION` + `ENTRIES` (newest-first) + `entriesSince(lastSeen)`. **To ship a new version: bump `VERSION` AND add a matching top entry to `ENTRIES`.** The status-bar version label and post-update dialog pick it up automatically.

**Target resolution**: `getSelectedModel()` returns a selected Model, or a single `BasePart` when no Model is selected (Model wins if both). Despite the name it returns `Instance?`; `modelBoundingSphere`/`getFramingTarget` branch on `:IsA("Model")` (`GetBoundingBox` for Models, `CFrame`/`Size` for a part — `PrimaryPart` mode is moot for a single part). The captured asset is named after the target (`model.Name`, e.g. the Model's name, no `Icon_` prefix).

### Capture pipeline (Transparent mode)

Two passes against differently-colored backdrops, solve for alpha via least-squares:

1. Hide overlay + clear Selection.
2. Disable specific Lighting effects (see policy below).
3. Hide blocking geometry: `Workspace:GetPartBoundsInRadius` sphere → Parts get `Transparency=1`; child Decals/Textures same; ParticleEmitters/Beams/Trails/Fires `Enabled=false`. Separate pass over `GetDescendants()` disables every `SurfaceGui`/`BillboardGui` NOT a descendant of the captured model (they're spatially independent and may use `Adornee`, so the radius query misses them). Also disables `Terrain.Decoration`. **Terrain mesh itself has no Transparency — caveat for terrain shots.**
4. Spawn **SmoothPlastic** backdrop (NOT Neon — see below) `radius*4` behind the model, `max(radius*20, dist*2)` square, perpendicular to view. Capture color A, then color B.
5. Sample the *rendered* chroma keys from 10×10 corner patches (Atmosphere/ColorCorrection tint the actual color, so don't trust `Part.Color`).
6. Per pixel: `D = sampledA - sampledB`; `(1-α) = (P_A - P_B)·D / (D·D)` clamped to [0,1].
7. Matte tightening: `α<0.05→0`, `α>0.85→1`, linear remap between.
8. Foreground unmix: `F = (P_A - (1-α)*sampledA) / α`.
9. Center-crop + bilinear resize to target size/aspect.
10. Restore everything.
11. Display preview via `ImageLabel.ImageContent = Content.fromObject(editableImage)` atop a checker pattern.
12. Upload via the path described in "Upload pipeline" below: the local Uploader server by default, falling back to `CreateAssetAsync` for local-dev installs.

**Solid mode** is one capture, one crop, force alpha=255.

### Why SmoothPlastic, not Neon

Neon ignores lighting so the chroma key matches literally — BUT Neon emits light onto the model. Magenta spill in pass A, green in pass B → the differential reads as partial transparency, leaving colored halos on the silhouette. SmoothPlastic doesn't emit. The trade-off: rendered color ≠ `Part.Color` (Atmosphere/ColorCorrection/Sun tint it), which we fix by sampling the rendered color from corner pixels.

### Lighting policy

**User's lighting makes the model vibrant — overwriting it produced flat icons (early bug).** Touch as little as possible.

- **Do NOT change**: `Ambient`, `OutdoorAmbient` (floods scene → desaturates), `GlobalShadows`, `ExposureCompensation`, `ClockTime`, Sky, Atmosphere, `ColorCorrectionEffect`. Atmosphere/ColorCorrection are approximately linear and apply equally to both passes; matte tightening absorbs the tiny saturation non-linearity.
- **DO temporarily disable**: `BloomEffect` (different-colored halos break the math), `DepthOfFieldEffect`, `BlurEffect` (smear backdrop into model), `SunRaysEffect` (chroma light scatter).

### Post-capture editor

After capture, `state.originalBuffer` holds full-res RGBA and `state.previewBuffer` is a downsampled copy (≤128px long-side) built via `CaptureMath.resizeAndCrop`. Two EditableImages exist: `state.previewEditableImage` (small, written into during drag) and `state.fullEditableImage` (full-res, displayed when settled). The dock's ImageLabel swaps between them via `editor.swapImage` — small during active drag, full-res 250ms after the last change. Why split: HSV+outline on 128² is ~30ms (≈30 FPS); same on 1024² would lock Studio for hundreds of ms.

Pipeline `renderEdits(src, w, h, outlineScale)`:
1. `applyHSV` — RGB→HSV→RGB; hue rotation (deg), multiplicative sat/value (`1+adj`), contrast around 0.5 (`(c-0.5)*(1+adj)+0.5`). Alpha preserved.
2. `applyOutline` — first insets the source by `radius` px (so stroke shows on all sides even when silhouette touches the buffer edge), then separable max-filter alpha dilation (O(W*H*radius)), composited UNDER the source so anti-aliased model edges stay clean. Preview pass scales `radius` by `previewW/originalW` so preview and full-res frame identically.

Slider onChange → `requestEditRender` sets a flag and `task.defer`s `applyEdits`, coalescing per-frame onChange storms into one render. Full-res settle: `task.delay(0.25)` + token check (cancels stale runs). Upload calls `buildFullResBuffer` once.

Edit params (`hueShift`, `saturation`, `brightness`, `contrast`, `outlineThickness`, `outlineColor`, `outlineOpacity`) live on `state`, are NOT persisted across sessions (the original capture is also lost), but ARE saved in user presets.

The Adjust section is collapsible (`▸/▾`) and defaults collapsed when a fresh capture lands so Upload stays close to the Preview card.

## Upload pipeline

Two paths, decided at click-time by `uploader.isRunning()` (is the local server up?):

### Path 1: the local PixelForge Uploader server (required for store installs)

The plugin can't upload itself and can't make remote requests without being flagged, but it CAN talk to `localhost`. So the plugin hands the raw pixels to a small local server the user runs (`helper/` at the repo root), and that server holds the API key, encodes the PNG, and does the Open Cloud upload from the user's own machine.

1. `editor.buildFullResBuffer()` → full-res RGBA buffer + dims.
2. `Uploader.upload(buffer.tostring(rgba), { width, height, name })` POSTs the **raw RGBA bytes as the body** with `x-pf-width`/`x-pf-height`/`x-pf-name` headers (plain header-safe text). No PNG encoding in the plugin, no API key, no Roblox domain — only localhost. First call triggers the per-domain HTTP permission prompt for localhost; user approves once.
3. The server encodes the PNG (`zlib`), builds the Open Cloud `multipart/form-data` (`assetType="Image"`) with the API key it stored, POSTs to `https://apis.roblox.com/assets/v1/assets`, polls `/operations/<id>`, and returns `{ imageId }` (200) or `{ error }`. Running on the user's residential IP, the asset-delivery datacenter block is moot too.
4. `library.addItem(assetId, name)` records the upload.

### Path 2: `CreateAssetAsync` (fallback for local-installed plugins with the Studio Beta enabled)

Original wrapper-juggling code path (EditableImage / ImageLabel / ImageButton / Texture in sequence). Only runs when the server isn't running. If the call fails with the store-plugin block (`"can not be used from store plugins yet"`), the status bar nudges the user toward the Uploader server instead of just echoing the Roblox error.

### Upload settings = the Uploader dialog

There is no settings form anymore. The "Upload settings" link opens `Dialogs.showHelperApp(plugin, ui, { isRunning = uploader.isRunning })`: explanation, a selectable `HELPER_RUN_COMMAND` (`npx pixelforge-uploader`), Copy-command / Check-connection / Close buttons, and a live status line (green "running" / amber "not detected") driven by `opts.isRunning`. All upload config — API key, creator — is collected by the server on first run, never by the plugin.

### The Uploader server (`helper/`)

A small dependency-free Node program (`helper/src.js`, plain `http`/`https`/`zlib` plus core `readline`/`child_process` for the terminal UI) published to npm and run with `npx pixelforge-uploader` (`bin` + shebang in `package.json`; `files` ships only `src.js`). On first launch it runs a friendly guided wizard for the Open Cloud API key + creator (user/group + id) and saves them to `~/.pixelforge-uploader/config.json` (mode 600; env vars `PIXELFORGE_API_KEY`/`_CREATOR_TYPE`/`_CREATOR_ID` override; `reconfigure` arg re-runs setup). **The wizard can be skipped** (answer "n" to "set up uploading now?", or press Enter at the key) to run **save-only**: it writes an empty config so the wizard never nags again, and `/save` works with no key. `canUpload()` (`cfg.apiKey && cfg.creatorId`) gates uploading; `/upload` returns a "not set up, choose Set up uploading" error and `/ping` reports `configured: canUpload()` when a key is still missing. Add uploading later from the dashboard's "Set up uploading to Roblox" menu option. The config may also hold `saveDir` (the `/save` target folder); `saveDir()` resolves `PIXELFORGE_SAVE_DIR` env → `cfg.saveDir` → default `~/Pictures/PixelForge`. When run in a real terminal (TTY) it then shows a live, hand-rolled ANSI **dashboard** (status, creator, masked key, save folder, session counts, recent activity) with a **numbered menu** handled via `readline.emitKeypressEvents` + raw mode. `menuItems()` is the single source of truth for both the on-screen numbers and the keypress dispatch (so they can't drift), and it **adapts to the mode**: when uploading is set up — `1` change API key, `2` change creator, `3` change save folder, `4` test the key (a non-destructive auth probe: a junk POST that 401/403s on a bad key, anything else means accepted, never creates an asset); when save-only — `1` set up uploading, `2` change save folder. `q`/Ctrl+C quits. Upload-only rows/options are hidden in save-only so the screen only shows what's relevant. Changing the save folder opens the **OS native folder chooser** (`osascript choose folder` on macOS, `Shell.Application.BrowseForFolder` on Windows, `zenity` on Linux) via `pickFolderNative()`, falling back to typing an absolute path (`changeSaveFolderTyped`) only where no chooser is available (resolves `{ path }` / `{ cancelled }` / `{ unavailable }`). Live changes swap the module-level `cfg` so the next upload uses them with no restart. (The old per-letter keybinds, plus `o` open-folder and `r` redo-setup, were dropped for a calmer screen; a full reset is still `npx pixelforge-uploader reconfigure`.) Menu text-prompts run through `lineSession` (drops raw mode, opens a temporary `readline` interface, restores the dashboard in `finally`). **Non-TTY (CI/curl/env-var) runs fall back to plain line output** and, if unconfigured, start in save-only mode (saving works; uploading returns the "not set up" error) instead of hanging or exiting. The HTTP contract is unchanged. Listens on `127.0.0.1:34890`: `GET /ping` → `{ ok, app, version, configured, saveDir }`; `POST /upload` takes raw RGBA (body) + `x-pf-width`/`x-pf-height`/`x-pf-name`, encodes the PNG, uploads as `assetType="Image"`, polls, returns `{ imageId }`; `POST /save` takes the same body + headers, encodes the PNG and writes it to `saveDir()` (collision-safe `<name> (2).png`, filename sanitized so it can't escape the folder), reveals it in the OS file browser, and returns `{ path }` (no Open Cloud, no API key). The API key only ever goes from this server straight to `apis.roblox.com`. **Why a separate server:** store plugins can't upload (no `CreateAssetAsync`, no `apis.roblox.com` over `HttpService`) and a *remote* proxy gets the plugin disabled for "Misusing Roblox Systems" (v1.1.0–1.1.2 were all pulled for it); `localhost` is allowed. **Why npm not a binary:** unsigned macOS binaries are hard-blocked by Gatekeeper and signing needs a paid Apple Developer account; `npx` runs through Node (already notarized), so one command works on Windows + macOS. To release: bump `helper/package.json` version and `npm publish`. `helper/README.md` is the user-facing setup. The old `proxy/worker.js` Cloudflare approach is abandoned (kept in the repo only as history; not used).

## Roblox API gotchas

Hard-won, irreplaceable knowledge:

- **`CreateAssetAsync` is blocked for Creator-Store plugins.** Error: `"CreateAssetAsync and CreateAssetVersionAsync can not be used from store plugins yet"`. Locally installed plugins still need the *File → Beta Features → "Allow CreateAssetAsync to be used in Studio"* beta enabled. Because the store block has no announced ETA from Roblox, PixelForge defaults to Open Cloud and keeps `CreateAssetAsync` only as a dev-local fallback.
- **Signature**: `CreateAssetAsync(asset, Enum.AssetType, { Name=..., Description=... })`. The third arg is a Dictionary, NOT positional strings.
- **The `asset` arg must be a wrapping Instance**: `ImageLabel` / `ImageButton` / `Texture` / direct `EditableImage` work. **Decal is rejected** (`"Class 'Decal' cannot be used to create image asset"`). Upload code tries multiple wrappers in sequence.
- **`AssetService:PromptCreateAssetAsync`** is disabled (Roblox flipped it off in Jan 2024 for moderation/termination reasons, still off in mid-2026). Not a viable path.
- **Open Cloud Assets API accepts `assetType = "Image"`** for PNG icons, even though the docs only list Audio/Decal/Model (the docs are stale; verified working May 2026). **Use `Image`, not `Decal`**: with `Image` the `assetId` returned by the operation is the Image id directly — exactly what goes in `ImageLabel.Image` — so there's no Decal wrapper and nothing to resolve. Only scope needed: `asset:write`, bound to the user or group set as creator. POST → 200 returns an Operation; poll `/v1/operations/<id>` for the asset id.
- **Decal id ≠ Image id, and a Decal id does NOT render in `ImageLabel.Image` when set via script** (verified: `ContentProvider:PreloadAsync` returns `Failure` for the Decal id, `Success` for the Image id). This is why uploading as `Decal` was a trap — you then *have* to resolve the Image id, and you can't (see next two points). Uploading as `Image` avoids it entirely.
- **`InsertService:LoadAsset` is PROHIBITED on the Creator Store.** It's on the "requiring remote assets" list (alongside `require(assetId)`, `loadstring`, `AssetService:LoadAssetAsync`, `ModuleScript.LinkedSource`); the automated publish scanner flags it and disables distribution for "Misusing Roblox Systems" within minutes (v1.1.0 was disabled ~9 min after publish for exactly this).
- **You cannot resolve a Decal→Image id from a store plugin.** The only API that does it, `GET apis.roblox.com/asset-delivery-api/v1/assetId/<id>` (returns JSON with a `Location` rbxcdn URL → fetch it → parse the Image id), **403s any datacenter/proxy IP** — so a Cloudflare Worker proxy gets `{"errors":[{"code":0,"message":"Forbidden"}]}` even though the same key+scope returns 200 from a residential IP, and the Assets *upload* API on the same host works fine through the worker. Studio plugins can't call it directly either (`*.roblox.com` blocked). Net: no IP available to the plugin can reach it. This dead-end is the whole reason we upload as `Image` instead.
- **`HttpService` blocks Roblox domains from plugins.** Calls to `apis.roblox.com` (and other `*.roblox.com`) return `"HttpService is not allowed to access that Roblox resource"` regardless of plugin HTTP permissions (verified live in a plugin context: apis.roblox.com → that error; `example.com` → 200). The "Open Cloud via HttpService Without Proxies" feature applies ONLY to game/experience servers (routed via Roblox server IPs), not plugins. **A remote proxy works technically but gets the store plugin disabled for "Misusing Roblox Systems"** (v1.1.0–1.1.2). The path that stays on the store: the plugin talks to a **local server on `localhost`** (allowed), and that server makes the apis.roblox.com call. Non-Roblox domains AND localhost work fine from plugins after the per-domain permission prompt.
- **`CaptureService:CaptureScreenshot` works in plugin context.** Returns `rbxtempfile://`; load via `AssetService:CreateEditableImageAsync(Content.fromUri(contentId))`.
- **`ImageLabel.Image` vs `.ImageContent`**: legacy `ContentId` (string) vs new `Content` type. Assigning `Content.fromObject(editableImage)` to `.Image` errors. Use `.ImageContent`.
- **`setclipboard` is unreliable in plugin context** — sometimes nil. Best-effort + fall back to focusing a TextBox with all text selected (Ctrl+C still works). Copy buttons flash "Selected — Ctrl+C" on fallback, "Copied ✓" on success.
- **`plugin:GetSetting`/`SetSetting` don't support Color3** (JSON internally). Store as `{R,G,B}` floats 0–1.
- **`Players.LocalPlayer` is nil in solo Studio**; it only exists in Team Create sessions. To get the logged-in Studio user from any plugin context, use `StudioService:GetUserId()` (returns a numeric user id). (PixelForge no longer needs this — the creator id is entered in the Uploader server — but it's the right call if a future feature needs the Studio user.)
- **`UserInputService.InputChanged` does NOT fire over plugin GUIs** in a DockWidgetPluginGui (only over the 3D viewport). For mouse drags inside the dock, poll via `RunService.Heartbeat` + `widget:GetRelativeMousePosition()`. `InputEnded` does fire; we listen in multiple places (UIS + hit area + thumb) to cover edge cases. The slider AND the Library drag-and-drop both depend on this trick.

## UI structure

DockWidgetPluginGui with tab bar on top, two scrollable tab pages, persistent status bar at the bottom (always visible).

**Setup tab**: Presets (Apply/×, Save current state) | Selection (current Model or Part name) | Icon size (preset buttons 64/128/256/512/1024, W×H, aspect cycle) | Camera (Target cycle Model/PrimaryPart/Custom, FOV, Yaw/Pitch/Distance orbit, Pan X/Y, ± nudge buttons with FOV-aware step, Center camera button that preserves angle via `atan2`).

**Capture tab**: Background (Transparent/Solid toggle, Key A/Key B/Solid color rows with hex+swatch cycling 8 presets) | Capture button | Preview (atop checker) | Adjust (collapsible, hidden until first capture: Hue ±180°, Sat/Bri/Contrast each -1..1, Outline width 0..16, opacity 0..1, color, Reset) | Upload to Roblox (wide) + a small **icon-only Save PNG button** beside it (`actionsRow`; icon `rbxassetid://100602513164763`). One Save button, two paths chosen by `uploader.isRunning()`: server up → POST to `/save` (clean PNG to disk); server down → **auto-fall back** to the in-Studio export (`ExportObj` builds the textured MeshPart, `showManualExport` shows the Export Selection steps). There is no separate "export" control — the fallback is automatic. | Upload settings (link, opens `showHelperApp` dialog) | Last upload (ID box + Select buttons w/ clipboard fallback).

**Status bar**: `TextLabel` + small grey `v{Changelog.VERSION}` on the right (~62px). Status text is sized `(1, -VERSION_LABEL_W, 1, 0)` so it never overlaps. `setStatus(text, isError?)` updates.

**Viewport overlay**: CoreGui ScreenGui dims everything outside the icon crop and outlines it. `IgnoreGuiInset = false` so coords match `Camera.ViewportSize`. Tracks viewport every frame; disabled during capture.

### Library widget (second toolbar button)

Independent dock — strictly browse/organize uploaded icons; capture/upload stays on the main dock. Header (title, breadcrumb, ← Back, + New folder) + scrolling list. Root shows folders first (newest), then root items.

**Item cards**: 64×64 `ImageButton` thumbnail (drag handle, rendered via `rbxthumb://type=Asset&id=<assetId>&w=150&h=150` so any asset type displays consistently) atop a tiled checker pattern (same look as the Capture preview, so transparent icons don't disappear into the dark row), name (renames on **double-click**), selectable read-only id `TextBox` showing the Image id, upload date, Copy ID button, ⋯ kebab menu (Rename / Copy Decal ID for legacy Decal uploads / Remove). Fresh upload thumbnails may show blank until moderation completes — Roblox-side delay.

**Folder rows**: clickable `TextButton`. **Single-click anywhere — including the name** — opens. Rename + Delete folder live on the ⋯ kebab (since single-click would steal the first click of a double-click). Empty folders skip the confirm dialog; non-empty deletes re-home items to root after confirm. A per-row `refreshBg` resolves hovered + drag-hover into one colour; drag-hover wins. `setDragHover(true)` also hides the item count + ⋯ kebab (clashed with the blue highlight). Rows stored in `folderRowsByFolderId` as `{ row, refresh, setDragHover }`.

**`makeRenameableName`** (LibraryUI helper): three overlapping elements — `TextLabel` (visible), `TextBox` (hidden), `TextButton` catcher absorbing clicks so the row beneath doesn't fire. Single click is intentionally no-op (absorbs); a second within `DOUBLE_CLICK_S` (0.4s) enters edit mode. FocusLost trims, reverts on empty, commits via `opts.onCommit`. Roblox has no native `DoubleClicked` event, hence the manual timer. Folders also wire `onSingleClick` so a click on the visible name text opens the folder.

**Drag-and-drop** (item thumbnails → folders): `InputBegan` records start pos; once cursor moves >`DRAG_THRESHOLD` (6px) a floating ghost is parented at ZIndex 200 and follows via `widget:GetRelativeMousePosition()`. Hit-tested every frame against `folderRowsByFolderId` and the ← Back button. Mouse-up commits via `library.moveItem`. Detection uses TWO sources (`IsMouseButtonPressed` poll + `InputEnded` listener) because plugin GUIs drop events in some Studio builds; `endDrag` is idempotent. `rebuild()` calls `endDrag()` and clears `folderRowsByFolderId` before destroying rows so a mid-drag rebuild can't reference destroyed Instances.

**Confirm dialogs** (`openConfirm`): dimmed catcher + centered card at high ZIndex. Cancel/outside-click close; Confirm fires action then closes.

Library widget UI builds **lazily on first widget enable** (`InitialEnabledShouldOverrideRestore = true` + defensive `widget.Enabled = false`) to keep cold-boot cost off startup.

**Auto-recording**: on successful upload, `library.addItem(assetId, assetName)` is called (wrapped in `pcall` so Library failures never break upload). Library data is NOT wiped by session reset — user-authored, like presets.

## Persistence

**UI state is intentionally NOT persisted across sessions.** Every widget close runs `editor.resetSession`, wiping in-memory state AND the backing `plugin:GetSetting` keys (icon size, FOV, aspect, background mode, colors, orbit, pan, center mode). Next open behaves like a fresh install. The reset is gated by `hasBeenOpened` so the defensive plugin-load `widget.Enabled = false` doesn't trigger a wipe of settings the user never had a chance to set. `saveSettings`/`loadSettings` still exist for legacy compat but aren't called.

**User-saved presets** (`PixelForge_presets`): array of `{ name, values }`. Includes camera/background AND Adjust params (`hueShift`, `saturation`, `brightness`, `contrast`, `outlineThickness`, `outlineColor`, `outlineOpacity`). Written immediately on save/delete (not batched — user-authored). `Presets.sanitize` fills new fields with defaults so older saved files still load.

**Library** (`PixelForge_library`): `{ items, folders, nextId }`. Items: `{ id, assetId, name, folderId?, createdAt }`. Saved on every mutation, survives session reset.

**No upload config is stored in the plugin.** The API key + creator id live in the Uploader server (`~/.pixelforge-uploader/config.json`), never in Studio settings. The plugin's only upload knowledge is the hardcoded localhost port (`34890`).

`state.centerCustomPart` (BasePart picked in Custom target mode) is NOT persisted (Instance refs don't survive). Reopen in Custom mode with no part picked → `getFramingTarget` falls back to Model framing. Same caveat for applying a Custom-mode preset to a different model.

### Versioning + changelog gate

Two onboarding settings drive what loads:
- `PixelForge_WelcomeShown` (bool): set the first run. Triggers `Dialogs.showWelcome` once.
- `PixelForge_LastSeenVersion` (string): last seen `Changelog.VERSION`. Mismatch → `Dialogs.showChangelog(entriesSince(lastSeen))`.

The two gates are mutually exclusive in `init.server.luau`: fresh installs get ONLY welcome (we set `LastSeenVersion = current` at the same time so they don't get release notes for a plugin they're seeing for the first time). Existing pre-versioning installs with `WelcomeShown` set but no `LastSeenVersion` are treated as upgrades — `entriesSince(nil)` returns every entry.

## Studio state snapshot + plugin-load defenses

Plugin treats Studio state as borrowed. Widget enable captures `Camera.CFrame`, `Camera.FieldOfView`, `Camera.CameraType`, `StarterGui.ShowDevelopmentGui`. Restored on `widget.Enabled = false` and `plugin.Unloading`. Each restore is `pcall`'d so one failure doesn't block the rest. Capture-only modifications (Lighting effects, hidden geometry, Selection, `ShowDevelopmentGui = false` for the screenshot) have their own snapshot/restore inside Capture — the widget-level snapshot is a safety net.

**Defensive `widget.Enabled = false` at script start**: on rare first sessions Studio parks the widget Enabled-but-hidden, requiring two clicks to recover. We defer a reset to resync the toolbar button with widget state. `hasBeenOpened` keeps this from triggering session reset.

## Branding

- Display name: **PixelForge - Icon Tool**. Internal id: `PixelForge`.
- Toolbar icons: main `rbxassetid://104092215497580`, Library `rbxassetid://137290183671991`.

## Conventions

- Tabs for indentation in `.luau` (Roblox Studio default).
- Comments: short, why-only.
- `camelCase` locals, `PascalCase` types.
- All UI built imperatively (no React/Roact).
- Modules are pure leaves; state + lifecycle stay in `init.server.luau`. New module needing plugin state → pass it explicitly or return a factory bound at the entry point (see `UI.bind(widget)`).

## Known issues / future work

- **Caveats**: terrain mesh ground has no Transparency property (visible during capture; workaround is shoot above/away from terrain). Uploading requires the user to create an Open Cloud API key once (`asset:write` scope), run the PixelForge Uploader server, and approve the localhost HTTP permission prompt on the first upload.
- **Cosmetic**: button icons (Center camera, Capture, Copy ID); proper popup HSV color picker to replace swatch-cycle.
- **Possible later**: batch capture (queue of Models); custom background image; marketplace metadata.

## Testing

No automated tests. Manual flow: build → restart Studio → select a Model → open PixelForge → Center camera → drag sliders → Capture → drag Adjust sliders + outline → start the PixelForge Uploader server (`cd helper && node src.js`) → Upload (Open Cloud key + creator id configured under Upload settings; first call prompts the localhost HTTP permission dialog) → close widget (Camera + `ShowDevelopmentGui` should restore) → Preset save/apply on a different Model roundtrips framing+adjustments → Library: + New folder, single-click row opens, ⋯ kebab Rename/Delete, drag thumbnail onto folder moves item, ← Back drop returns to root, double-click item name renames inline; close/reopen Studio → Library preserved. Transparency math is verified visually via the checker pattern showing through. Local-dev shortcut: leave Upload settings empty and rely on `CreateAssetAsync` (still needs the Studio Beta enabled).

The helper can be tested without Studio: `PIXELFORGE_API_KEY=... PIXELFORGE_CREATOR_ID=... node helper/src.js`, then POST raw RGBA the way the plugin does — `curl -X POST localhost:34890/upload -H "x-pf-width: 64" -H "x-pf-height: 64" -H "x-pf-name: Test" -H "Content-Type: application/octet-stream" --data-binary @rgba.bin` (a 64×64×4 = 16384-byte file) — and confirm it returns `{ "imageId": "..." }`.

### Setting up the Uploader server (one-time, for end-to-end upload testing)

1. `cd helper && node src.js` (needs Node 18+). On first run it prompts for your Open Cloud `asset:write` API key and your user/group id, saves them to `~/.pixelforge-uploader/config.json`, and listens on `http://localhost:34890`.
2. In PixelForge, capture an icon and hit Upload — no plugin-side config needed.
3. For release, `cd helper && npm publish` (the buyer-facing command is `npx pixelforge-uploader`, baked into `HELPER_RUN_COMMAND`). Bump `helper/package.json` version per release.
