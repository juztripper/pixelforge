# PixelForge - Icon Tool

Roblox Studio plugin that captures 3D models as PNG icons with transparent (or solid-color) backgrounds. Generic — works on any Model. Intended for the Roblox Creator Store.

## Build & install

Lua plugin built with **Rojo** (managed by **Rokit**). `rokit.toml` pins `rojo-rbx/rojo@7.6.1`. Run `rokit install` once, then `./build.sh` (macOS/Linux) or `build.cmd` (Windows). Both build `PixelForge.rbxmx` AND copy it into Studio's plugins folder (`~/Documents/Roblox/Plugins/` on macOS, `%LOCALAPPDATA%\Roblox\Plugins\` on Windows), then prompt to restart Studio.

If you previously installed `IconForge.rbxmx` (the old name), delete it first — otherwise two plugins load.

## Architecture

Runs in Studio edit mode. Capture/edit are Studio-only; **upload goes through a small local app the user runs** (`helper/`, the "PixelForge Uploader"). Store-installed plugins can't call `CreateAssetAsync`, can't reach `apis.roblox.com` over `HttpService`, and get disabled for "Misusing Roblox Systems" if they route uploads through a *remote* proxy (v1.1.0–1.1.2 were all pulled for exactly this). A plugin CAN talk to `localhost`, though — that's how Rojo reaches `rojo serve` — so the plugin POSTs the finished PNG to the local app, which performs the Open Cloud upload from the user's own machine. **Keep `src/` free of any `apis.roblox.com` literal, Open Cloud path, or remote-proxy reference** — the shipped asset must only ever talk to localhost, or the scanner flags it.

The plugin stores a localhost **port** (default `34890`, baked into both `OpenCloud.luau` and `helper/src.js`). The Uploader app is published separately (a release binary); `HELPER_DOWNLOAD_URL` in `Dialogs.luau` points buyers at the download and must be set to the live URL before release.

Rojo maps `src/` as the plugin root (`default.project.json` → `"$path": "src"`). The folder becomes a Script "PixelForge" via `init.server.luau`; sibling `.luau` files are ModuleScript children. **State, plugin lifecycle, and orchestration stay in `init.server.luau`; all other modules are pure leaves wired in via factory functions** so the entry point has no hidden coupling. The split exists because the main chunk was bumping against Luau's 200-local register limit.

- **`init.server.luau`** — entry point: state, widget, toolbar, UI building, preset list, editor wiring, upload flow.
- **`UI.luau`** — UI primitives (`corner`, `stroke`, `makeLabel`, `makeButton`, `makeTextBox`, `makeSection`, `makeCycle`, `makeSlider`). `UI.bind(widget)` returns helpers bound to the DockWidget so `makeSlider` can read `widget:GetRelativeMousePosition()` during drag.
- **`CaptureMath.luau`** — pure pixel ops: `resizeAndCrop`, `sampleBackdropColor`, `extractAlpha`, `computeCrop`, `applyHSV`, `applyOutline`.
- **`Capture.luau`** — full capture pipeline. `Capture.create(deps)` → `{ run }`.
- **`Overlay.luau`** — CoreGui crop-rectangle overlay. `Overlay.create({ state, stroke })` → `{ gui, setActive, refresh, destroy }`.
- **`Dialogs.luau`** — `showWelcome`, `showCaptureWarning`, `showChangelog`, `showAbout`, `showUploadSettings`, `showHelperApp`. Each builds its own floating DockWidgetPluginGui. About is triggered by the ⓘ button next to the version label; Upload settings by the link under the Upload button (and the About panel); `showHelperApp` by the "Get the app" button inside Upload settings — it shows run steps plus a selectable `HELPER_DOWNLOAD_URL` (the Uploader app release). No worker source or Roblox-API text is embedded anywhere (that trips the Creator Store scanner).
- **`StudioSnapshot.luau`** — snapshot/restore for Camera + StarterGui state. `StudioSnapshot.create()` → `{ take, restore }`. Idempotent.
- **`Colors.luau`** — hex helpers + 8-color preset palette for swatches.
- **`Presets.luau`** — encode/decode for user-saved presets. Color3 serialized as `{R, G, B}` triples (plugin settings JSON-round-trip).
- **`Library.luau`** — uploaded-icon store. `Library.create(plugin, settingKey)` → CRUD + `subscribe`. Items: `{ id, assetId, name, folderId?, createdAt, decalId? }`. `assetId` is the user-facing Image id; `decalId` is a legacy field (older versions uploaded as a Decal) — new Image uploads leave it nil. All mutations auto-save and notify.
- **`LibraryUI.luau`** — Library dock widget. `LibraryUI.create({ widget, plugin, ui, library })`. Re-renders on store changes.
- **`OpenCloud.luau`**: upload module (talks to the local Uploader app, NOT Open Cloud directly — the name is historical). `OpenCloud.create(plugin, settingKey)` → `{ getConfig, setConfig, getEffectivePort, isConfigured, pingHelper, upload }`. Config is `{ apiKey, creatorType, creatorId, port }`. `upload(pngBytes, {name, description})` POSTs the raw PNG to `http://localhost:<port>/upload` with metadata in `x-pf-*` headers; returns `(true, imageId, nil)` on success (the helper does the `assetType="Image"` Open Cloud upload and returns the Image id) or `(false, error)`. `pingHelper()` GETs `/ping` to detect the app. `isConfigured()` checks apiKey + numeric creatorId (port always defaults). The third return value is kept nil for callers that destructure a decalId. **Contains zero `apis.roblox.com` / Open Cloud paths — only localhost.**
- **`png.luau`**: vendored `sircfenner/png-luau` v0.2.1 (MIT). Only `PNG.encode(rgbaBuffer, {width, height})` is used; converts the full-res EditableImage buffer into PNG bytes for Open Cloud upload.
- **`Changelog.luau`** — source of truth for `VERSION` + `ENTRIES` (newest-first) + `entriesSince(lastSeen)`. **To ship a new version: bump `VERSION` AND add a matching top entry to `ENTRIES`.** The status-bar version label and post-update dialog pick it up automatically.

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
12. Upload via the path described in "Upload pipeline" below: Open Cloud by default, falling back to `CreateAssetAsync` for local-dev installs.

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

Two paths, decided at click-time by `openCloud.isConfigured()` (apiKey + creatorId set):

### Path 1: the local PixelForge Uploader app (required for store installs)

The plugin can't upload itself and can't make remote requests without being flagged, but it CAN talk to `localhost` (this is how the Rojo plugin reaches `rojo serve`). So the plugin hands the PNG to a small local app the user runs (`helper/` at the repo root), and that app does the Open Cloud upload from the user's own machine.

1. `editor.buildFullResBuffer()` → full-res RGBA buffer + dims.
2. `PNG.encode(buffer, {width, height})` (vendored `png-luau`) → PNG buffer. ~1 s on 1024². Status flips to "Encoding PNG…" first.
3. `buffer.tostring(pngBuf)` → binary string.
4. `OpenCloud.upload(pngBytes, { name, description })` POSTs to `http://localhost:<port>/upload` with the **raw PNG as the body** and metadata in headers (`x-pf-api-key`, `x-pf-creator-type`, `x-pf-creator-id`, `x-pf-name`/`x-pf-description` URL-encoded). The plugin deliberately never references a Roblox domain or Open Cloud path — it only talks to localhost. First call triggers the per-domain HTTP permission prompt for localhost; user approves once.
5. The helper builds the Open Cloud `multipart/form-data` (`assetType="Image"`), POSTs to `https://apis.roblox.com/assets/v1/assets` with `x-api-key`, polls `/operations/<id>`, and returns `{ imageId }` (200) or `{ error }`. Because the helper runs on the user's residential IP, the asset-delivery datacenter block is moot too.
6. `library.addItem(assetId, name)` records the upload.

### Path 2: `CreateAssetAsync` (fallback for local-installed plugins with the Studio Beta enabled)

Original wrapper-juggling code path (EditableImage / ImageLabel / ImageButton / Texture in sequence). Only runs when `openCloud.isConfigured()` is false. If the call fails with the store-plugin block (`"can not be used from store plugins yet"`), the status bar nudges the user toward Upload settings instead of just echoing the Roblox error.

### Upload settings dialog

`Dialogs.showUploadSettings` is the single source of truth for upload configuration. It collects `{ apiKey, creatorType ("user"|"group"), creatorId, port }` and writes them via `openCloud.setConfig`. Layout: live readiness banner at the top (green once apiKey + numeric creatorId are set, amber with the next concrete step otherwise), scrollable body with three cards (API key / Creator / Uploader app), fixed Save & close + Cancel at the bottom.

The Uploader-app card explains the local helper, has a "Get the app" button (opens `Dialogs.showHelperApp`, which links to `HELPER_DOWNLOAD_URL`), a "Check connection" button that pings the app via `openCloud.pingHelper()` and reflects it in a live status line, and an advanced port field (blank = default `34890`, the value baked into both `OpenCloud.luau` and `helper/src.js`).

The "Use my Studio account" button auto-fills `creatorId` from `StudioService:GetUserId()` (not `Players.LocalPlayer.UserId`, which is nil in solo Studio). It's hidden in Group mode since Group ids don't map to the Studio user. The Upload settings dialog is triggered from the link under the Upload button, the About panel, and the first-run welcome dialog.

### The Uploader app (`helper/`)

A small zero-dependency Node program (`helper/src.js`) the user downloads and runs. Listens on `127.0.0.1:34890`; `GET /ping` for detection, `POST /upload` does the Open Cloud upload (hand-built multipart, `assetType="Image"`, polls the operation) and returns the Image id. Packaged into single-file Win/Mac binaries via `pkg` (`npm run build`). The API key only ever goes from this app straight to `apis.roblox.com`. **Why a separate app:** store plugins can't upload (no `CreateAssetAsync`, no `apis.roblox.com` over `HttpService`) and a *remote* proxy gets the plugin disabled for "Misusing Roblox Systems" (v1.1.0–1.1.2 were all pulled for it); `localhost` is allowed (Rojo precedent). `helper/README.md` is the user-facing setup. The old `proxy/worker.js` Cloudflare approach is abandoned (kept in the repo only as history; not used).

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
- **`HttpService` blocks Roblox domains from plugins.** Calls to `apis.roblox.com` (and other `*.roblox.com`) return `"HttpService is not allowed to access that Roblox resource"` regardless of plugin HTTP permissions (verified live in a plugin context: apis.roblox.com → that error; `example.com` → 200). The "Open Cloud via HttpService Without Proxies" feature applies ONLY to game/experience servers (routed via Roblox server IPs), not plugins. **A remote proxy works technically but gets the store plugin disabled for "Misusing Roblox Systems"** (v1.1.0–1.1.2). The path that stays on the store: the plugin talks to a **local app on `localhost`** (allowed — Rojo does it), and that app makes the apis.roblox.com call. Non-Roblox domains AND localhost work fine from plugins after the per-domain permission prompt.
- **`CaptureService:CaptureScreenshot` works in plugin context.** Returns `rbxtempfile://`; load via `AssetService:CreateEditableImageAsync(Content.fromUri(contentId))`.
- **`ImageLabel.Image` vs `.ImageContent`**: legacy `ContentId` (string) vs new `Content` type. Assigning `Content.fromObject(editableImage)` to `.Image` errors. Use `.ImageContent`.
- **`setclipboard` is unreliable in plugin context** — sometimes nil. Best-effort + fall back to focusing a TextBox with all text selected (Ctrl+C still works). Copy buttons flash "Selected — Ctrl+C" on fallback, "Copied ✓" on success.
- **`plugin:GetSetting`/`SetSetting` don't support Color3** (JSON internally). Store as `{R,G,B}` floats 0–1.
- **`Players.LocalPlayer` is nil in solo Studio**; it only exists in Team Create sessions. To get the logged-in Studio user from any plugin context, use `StudioService:GetUserId()` (returns a numeric user id). The Upload settings "Use my Studio account" button relies on this.
- **`UserInputService.InputChanged` does NOT fire over plugin GUIs** in a DockWidgetPluginGui (only over the 3D viewport). For mouse drags inside the dock, poll via `RunService.Heartbeat` + `widget:GetRelativeMousePosition()`. `InputEnded` does fire; we listen in multiple places (UIS + hit area + thumb) to cover edge cases. The slider AND the Library drag-and-drop both depend on this trick.

## UI structure

DockWidgetPluginGui with tab bar on top, two scrollable tab pages, persistent status bar at the bottom (always visible).

**Setup tab**: Presets (Apply/×, Save current state) | Selection (current Model name) | Icon size (preset buttons 64/128/256/512/1024, W×H, aspect cycle) | Camera (Target cycle Model/PrimaryPart/Custom, FOV, Yaw/Pitch/Distance orbit, Pan X/Y, ± nudge buttons with FOV-aware step, Center camera button that preserves angle via `atan2`).

**Capture tab**: Background (Transparent/Solid toggle, Key A/Key B/Solid color rows with hex+swatch cycling 8 presets) | Capture button | Preview (atop checker) | Adjust (collapsible, hidden until first capture: Hue ±180°, Sat/Bri/Contrast each -1..1, Outline width 0..16, opacity 0..1, color, Reset) | Upload to Roblox | Upload settings (link, opens `showUploadSettings` dialog) | Last upload (ID box + Select buttons w/ clipboard fallback).

**Status bar**: `TextLabel` + small grey `v{Changelog.VERSION}` on the right (~62px). Status text is sized `(1, -VERSION_LABEL_W, 1, 0)` so it never overlaps. `setStatus(text, isError?)` updates.

**Viewport overlay**: CoreGui ScreenGui dims everything outside the icon crop and outlines it. `IgnoreGuiInset = false` so coords match `Camera.ViewportSize`. Tracks viewport every frame; disabled during capture.

### Library widget (second toolbar button)

Independent dock — strictly browse/organize uploaded icons; capture/upload stays on the main dock. Header (title, breadcrumb, ← Back, + New folder) + scrolling list. Root shows folders first (newest), then root items.

**Item cards**: 64×64 `ImageButton` thumbnail (drag handle, rendered via `rbxthumb://type=Asset&id=<assetId>&w=150&h=150` so any asset type displays consistently) atop a tiled checker pattern (same look as the Capture preview, so transparent icons don't disappear into the dark row), name (renames on **double-click**), selectable read-only id `TextBox` showing the Image id, upload date, Copy ID button, ⋯ kebab menu (Rename / Copy Decal ID for Open Cloud uploads / Remove). Fresh upload thumbnails may show blank until moderation completes — Roblox-side delay.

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

**Open Cloud config** (`PixelForge_openCloud`): `{ apiKey, creatorType, creatorId, port }`. User-authored via Upload settings dialog; survives session reset. Stored as a normal Studio setting (plain text on disk); the key is scoped to `asset:write` for a single user or group, so blast radius if leaked is limited to that creator. `port` is the localhost port of the Uploader app (digits only; blank = default `34890`).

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

- **Caveats**: terrain mesh ground has no Transparency property (visible during capture; workaround is shoot above/away from terrain). Uploading requires the user to create an Open Cloud API key once (`asset:write` scope), run the PixelForge Uploader app, and approve the localhost HTTP permission prompt on the first upload.
- **Cosmetic**: button icons (Center camera, Capture, Copy ID); proper popup HSV color picker to replace swatch-cycle; better progress indication during the 1-2 s PNG encode on 1024² captures.
- **Possible later**: batch capture (queue of Models); custom background image; marketplace metadata.

## Testing

No automated tests. Manual flow: build → restart Studio → select a Model → open PixelForge → Center camera → drag sliders → Capture → drag Adjust sliders + outline → start the PixelForge Uploader app (`cd helper && node src.js`) → Upload (Open Cloud key + creator id configured under Upload settings; first call prompts the localhost HTTP permission dialog) → close widget (Camera + `ShowDevelopmentGui` should restore) → Preset save/apply on a different Model roundtrips framing+adjustments → Library: + New folder, single-click row opens, ⋯ kebab Rename/Delete, drag thumbnail onto folder moves item, ← Back drop returns to root, double-click item name renames inline; close/reopen Studio → Library preserved. Transparency math is verified visually via the checker pattern showing through. Local-dev shortcut: leave Upload settings empty and rely on `CreateAssetAsync` (still needs the Studio Beta enabled).

The helper itself can be tested without Studio: `cd helper && node src.js`, then POST a PNG the way the plugin does — `curl -X POST localhost:34890/upload -H "x-pf-api-key: KEY" -H "x-pf-creator-type: user" -H "x-pf-creator-id: ID" -H "Content-Type: image/png" --data-binary @icon.png` — and confirm it returns `{ "imageId": "..." }`.

### Setting up the Uploader app (one-time, for end-to-end upload testing)

1. `cd helper && node src.js` (needs Node 18+). It listens on `http://localhost:34890`.
2. In PixelForge → Upload settings, paste your Open Cloud `asset:write` API key and your user/group id. Leave the port blank (defaults to 34890).
3. Capture, then Upload. For release, build binaries with `npm run build` and host them at `HELPER_DOWNLOAD_URL`.
