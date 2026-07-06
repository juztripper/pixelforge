# PixelForge - Icon Tool

Roblox Studio plugin that captures 3D models as PNG icons with transparent (or solid-color) backgrounds. Generic: works on any Model, or a single BasePart (Part/MeshPart/etc.) when no Model is selected. Intended for the Roblox Creator Store.

## Critical constraint: what the store scanner forbids

The Creator Store publish scanner disables plugins for "Misusing Roblox Systems." What actually trips it, learned by losing versions and proven by which ones revert cleanly:

1. **Runtime mesh/asset creation.** `AssetService:CreateMeshPartAsync` and `AssetService:CreateEditableMesh` (building a MeshPart or mesh at runtime) trip the scanner. This disabled every version from 1.3.0 on (it was the old `ExportObj` "no Uploader" file export). Proven by reverting on Roblox: 1.2.0/1.2.1 restore to distribution every time, 1.3.0+ never do, and the ONLY new Roblox-system API across that line was this mesh-build pair. **`AssetService:CreateEditableImage`/`CreateEditableImageAsync` (the capture preview) are FINE** (shipped since 1.0.0, present in the clean versions): only the mesh builders trip it. Removed in 1.4.3.
2. **Remote asset loading / remote calls.** Never ship `loadstring`, `require(assetId)`, `InsertService:LoadAsset`, `AssetService:LoadAssetAsync`, `ModuleScript.LinkedSource`, `getfenv`/`setfenv`, a remote proxy, or any non-`localhost` HTTP. The shipped asset may only ever talk to `localhost`. (v1.1.0-1.1.2 were pulled for a remote upload proxy; v1.1.0 specifically for `InsertService:LoadAsset`.) (`"Open Cloud"` as a plain term is fine: it is the sanctioned upload method, performed by the local Uploader.)
3. **Obscured code.** Roblox forbids obfuscated/minified Source; ship `src/` raw and commented (see Build).

**Disproven theories, do NOT chase these again:** `CreateAssetAsync` in Source was blamed, but the still-distributable 1.2.1 contains a live `CreateAssetAsync` call, so it is NOT a scanner trigger (it errors at runtime for store plugins, so there is no point shipping it, but it does not disable distribution). The `darklua` comment-strip build was also blamed, but 1.2.1 shipped comment-stripped and passed. The 1.4.1/1.4.2 "fixes" removed `CreateAssetAsync` and `darklua` and did NOT help, because the real trigger (the mesh builders) stayed until 1.4.3.

**Proven-clean store versions** (restore to distribution on revert): 1.2.0 and 1.2.1.

## Build & install

Lua plugin built with **Rojo** (managed by **Rokit**). `rokit.toml` pins `rojo-rbx/rojo@7.6.1`. Run `rokit install` once, then `./build.sh` (macOS/Linux) or `build.cmd` (Windows). Both run `rojo build default.project.json` on `src/` with no processing (`default.project.json` maps `"$path": "src"`), producing `PixelForge.rbxmx`, copy it into Studio's plugins folder (`~/Documents/Roblox/Plugins/` on macOS, `%LOCALAPPDATA%\Roblox\Plugins\` on Windows), then prompt to restart Studio.

The build **ships `src/` directly, human-readable and fully commented** (see Critical constraint for why stripping comments backfired). The old comment-stripping path (`darklua`, `release.project.json`, `.darklua.json`) has been removed from the repo so a processed/obscured build can never ship by accident: the only build is raw `src/` via `default.project.json`.

If you previously installed `IconForge.rbxmx` (the old name), delete it first or two plugins load.

## Release & distribution

To cut a release: bump `Changelog.VERSION` and add a matching top `ENTRIES` item (see `Changelog.luau`), then `./build.sh` to regenerate `PixelForge.rbxmx`. Assemble the buyer artifact under `dist/releases/PixelForge-vX.Y.Z/` (= `PixelForge.rbxmx` + `INSTALL.txt`) and zip it to `dist/releases/PixelForge-vX.Y.Z.zip`. **`dist/` and `*.rbxmx` are gitignored**: release artifacts are local only, never committed. Keep `INSTALL.txt`'s feature names current (it says "Batch Export", not the old "Mass Export").

- **Git:** commit `src/` + `CLAUDE.md` on a feature branch, open a PR, merge to `main`. The repo does NOT use git tags or GitHub Releases.
- **itch.io (off-store sales):** the plugin is also sold at `juztripper.itch.io/pixelforge` for buyers who can't transact on the Creator Store. Publish a build with butler to the **`plugin`** channel: `butler push dist/releases/PixelForge-vX.Y.Z/ juztripper/pixelforge:plugin --userversion X.Y.Z` (auth via `BUTLER_API_KEY`, or `butler login`).
- **Creator Store:** a separate manual step (re-import `PixelForge.rbxmx` in Studio and re-publish the asset); not scriptable. Shipping a build that trips the scanner disables distribution (see Critical constraint).
- **Uploader (npm):** an independent release, only when `helper/` changes (`cd helper`, bump `package.json`, `npm publish`).

## Architecture

Runs in Studio edit mode. Capture/edit are Studio-only; **upload goes through a small local server the user runs** (`helper/`, the "PixelForge Uploader"). A store plugin can talk to `localhost` but not to `apis.roblox.com` (see Critical constraint), so it POSTs captured pixels to the local server, which encodes the PNG and performs the Open Cloud upload from the user's own machine.

**Capture is editor-only (not during a playtest).** `CaptureService:CaptureScreenshot` returns a temp texture that `AssetService:CreateEditableImageAsync` refuses to read at runtime (`"...cannot currently create editable image from temporary texture id"`), so capturing while playing is impossible (same constraint as competitor PhotoBooth). `run()` blocks when `RunService:IsRunning()` and shows `Dialogs.showPlaytestCapture` (capture in the editor; for runtime-only models, drag the template out of ReplicatedStorage/ServerStorage and capture it in edit). Both capture docks force-close during a playtest. Do NOT re-attempt runtime capture.

**The plugin stores nothing upload-related**: no API key, no creator id, no settings. All of that lives in the Uploader server (prompts on first run, saves to `~/.pixelforge-uploader/config.json`). The plugin's only upload knowledge is the hardcoded localhost port `34890`, in both `Uploader.luau` (`BASE_URL`) and `helper/src.js`.

The Uploader is published to npm and run with `npx pixelforge-uploader` (needs Node.js); `HELPER_RUN_COMMAND` in `Dialogs.luau` is the command shown to the user and must match the published package name. npm/`npx` is used instead of a prebuilt binary because unsigned macOS binaries are hard-blocked by Gatekeeper and code-signing needs a paid Apple Developer account, whereas Node is already signed/notarized so `npx` works on both OSes.

Rojo turns `src/` into a Script "PixelForge" via `init.server.luau`; sibling `.luau` files are ModuleScript children. **State, plugin lifecycle, and orchestration stay in `init.server.luau`; all other modules are pure leaves** so the entry point has no hidden coupling. Stateful leaves are wired in via a `.create(deps)` factory (`Capture`, `Overlay`, `StudioSnapshot`, `Library`, `LibraryUI`, plus `UI.bind`); stateless ones are plain tables of pure functions (`CaptureMath`, `Colors`, `Presets`, `Uploader`, `Changelog`). The main chunk is **AT Luau's 200-local register limit**: the editor, Library, Batch Export, and Presets-UI subsystems are wrapped in `do ... end` blocks so their locals do not count against the budget. **Add any new entry-point locals inside a `do` block**, or it overflows (`Out of local registers ... exceeded limit 200`). Verify with `/tmp/luau-compile src/init.server.luau` (exit 0 = OK; `require`s are runtime so they do not block the compile-check), CLI from `github.com/luau-lang/luau/releases/latest/download/luau-macos.zip`.

There are **12 module files** in `src/` plus `init.server.luau`. The Batch Export dock and the model-staging helper are **inline in `init.server.luau`** (in `do` blocks), not separate modules:

- **`init.server.luau`** : entry point: state, widget, toolbar, UI building, preset list, editor wiring, upload flow, the inline Batch Export dock, and inline staging (`stageModel`/`restoreModel`, reparent into Workspace + pivot to `STAGE_Y = Vector3.new(0, 2048, 0)`).
- **`UI.luau`** : UI primitives (`corner`, `stroke`, `makeLabel`, `makeButton`, `makeTextBox`, `makeSection`, `makeCycle`, `addLeftIcon`). `UI.bind(widget)` returns helpers bound to the DockWidget (adds `makeSlider`) so it can read `widget:GetRelativeMousePosition()` during drag.
- **`CaptureMath.luau`** : pure pixel ops: `resizeAndCrop`, `reverseBlend` (white/black alpha extraction + background-subtracting unmix), `bleedAlpha`, `applyHSV`, `applyOutline`, `computeCrop`.
- **`Capture.luau`** : full capture pipeline. `Capture.create(deps)` returns `{ run, captureTarget }`. `captureTarget(target, opts)` is the headless core (lighting/fog-background/white-black-matte/crop/VFX-freeze, no UI writes, no shared-state mutation); it assumes the camera is already framed and returns `(buffer?, errorMsg?)`. Module-level helpers: `spawnFogBackground` (fog-driven background), `applyRetroLighting` (linear tonemapper for the matte pair; **parks** the user's Atmosphere/ColorCorrection/ColorGrading in a stash rather than orphaning them), `recoverStashedLighting` (crash-safety: restores parked instances + clears strays, run on load and per-capture). `run()` is the single-capture wrapper that frames via live state, calls `captureTarget`, and updates the preview/editor. Batch Export calls `captureTarget` directly.
- **`Overlay.luau`** : CoreGui crop-rectangle overlay + drag-to-frame grips. `Overlay.create(deps)` returns `{ gui, setActive, refresh, destroy, bindFraming }`. `bindFraming` wires the 4 corner zoom grips + 4 edge orbit grips (drag → yaw/pitch around the model, via the `setOrbit` hook) + centre pan grip + crop-gated scroll-zoom.
- **`Dialogs.luau`** : `showWelcome`, `showCaptureWarning`, `showPlaytestCapture`, `showChangelog`, `showAbout`, `showHelperApp`. Each builds its own floating DockWidgetPluginGui. About is triggered by the info button in the status bar; the "Upload settings" link (under the Upload button, the About panel, and the welcome dialog) opens `showHelperApp`, which shows run steps, a selectable `HELPER_RUN_COMMAND`, and a live "is it running?" check (`opts.isRunning`). No worker source or Roblox-API text is embedded anywhere.
- **`StudioSnapshot.luau`** : snapshot/restore for Camera + StarterGui state. `StudioSnapshot.create()` returns `{ take, restore }`. Captures `Camera.CFrame`/`FieldOfView`/`CameraType`/`Archivable` + `StarterGui.ShowDevelopmentGui`. Idempotent, each restore `pcall`'d.
- **`Colors.luau`** : hex helpers (`parseHex`, `toHex`) + 8-color preset palette (`PRESETS`) for swatches.
- **`Presets.luau`** : encode/decode for user-saved presets. `fromState`/`sanitize` (model presets) + `sceneFromState`/`sanitizeScene`/`cframeFromComponents` (Whole-view scene presets) + `color3FromRGB`. Color3 serialized as `{R, G, B}` triples (plugin settings JSON-round-trip).
- **`Library.luau`** : uploaded-icon store. `Library.create(plugin, settingKey)` returns CRUD (`addItem`, `moveItem`, …) + `subscribe`. Items: `{ id, assetId, name, folderId?, createdAt, decalId? }`; folders: `{ id, name, createdAt }`. `assetId` is the user-facing Image id; `decalId` is a legacy field (older versions uploaded as a Decal), nil for new Image uploads. All mutations auto-save and notify.
- **`LibraryUI.luau`** : Library dock widget. `LibraryUI.create({ widget, plugin, ui, library })`. Re-renders on store changes.
- **`Uploader.luau`** : stateless upload module (~138 lines; no factory, no config). `getStatus()` GETs `localhost:34890/ping` and returns `{ running, configured, saveDir?, version?, error? }` (offline vs save-only vs ready). `upload(rgba, {width, height, name})` POSTs the **raw RGBA bytes** as body with `x-pf-width`/`x-pf-height`/`x-pf-name` headers; server encodes the PNG and does the `assetType="Image"` Open Cloud upload, returning `(true, imageId, nil)` or `(false, error)`. `save(rgba, {width, height, name, subdir?})` POSTs the same body to `/save`; server encodes the PNG and writes it to disk, returning `(true, savedPath)` or `(false, error)` (no Open Cloud, no API key). `subdir` (`x-pf-subdir`) nests the PNG in a named subfolder, Batch Export uses it to group an export. Save has no fallback: a plugin cannot write files, so the server must be running. **Contains only localhost.** (`headerSafe` strips `%`/non-ASCII because HttpService rejects them in header values.)
- **`Changelog.luau`** : source of truth for `VERSION` (currently `1.7.0`) + `ENTRIES` (newest-first) + `entriesSince(lastSeen)` + `compareVersions`. **To ship a new version: bump `VERSION` AND add a matching top entry to `ENTRIES`.** The status-bar version label and post-update dialog pick it up automatically.

**Target resolution**: `getSelectedModel()` returns a selected Model, or a single `BasePart` when no Model is selected (Model wins if both). Despite the name it returns `Instance?`; `modelBoundingSphere`/`getFramingTarget` branch on `:IsA("Model")` (`GetBoundingBox` for Models, `CFrame`/`Size` for a part; `PrimaryPart` mode is moot for a single part). The captured asset is named after the target (`model.Name`, no `Icon_` prefix).

**Capture source modes** (`state.captureSource`, a two-button segmented control in the Selection section): `"Selected model"` (the above; frames + mattes the selected target) or `"Whole view"` (a.k.a. scene mode). Whole view hides the camera-framing + background sections and captures the live Studio viewport as-is (single screenshot, opaque, `opts.sceneMode` in `Capture.luau`) so the user can shoot a full scene/diorama with no single subject. Selecting a model in Selected-model mode is **fit-or-adopt** (`editor.fitOrAdopt`, deduped via `state.lastFitTarget`): if the model's centre is already on screen the user's current camera is ADOPTED into orbit state (`editor.syncStateFromCamera`, the exact inverse of `orbitTargetCFrame` — never moves the camera); only an off-screen selection auto-fits (`frameCameraOnSelection(true)`). A throttled RenderStepped watcher also folds manual Studio-camera moves into state (paused during our own tweens via `activeCameraTween`), and dock reopen syncs state from the live camera instead of re-applying stale orbit values — state mirrors the live camera, so capture/overlay/presets stay WYSIWYG. VFX freeze + alpha-bleed (`CaptureMath.bleedAlpha`, alpha-weighted `resizeAndCrop`) keep effects crisp and edges halo-free.

### Capture pipeline (Transparent mode)

**White/black "reverse blend" matting** against a **fog-painted background** (the PhotoBooth technique; replaced the old magenta/green SmoothPlastic two-pass in v1.7.0 — see below for why). Three screenshots, all from the same already-framed camera:

1. Hide overlay + clear Selection; `StarterGui.ShowDevelopmentGui = false`.
2. Disable smear/glow Lighting effects (`neutralizeLighting`: bloom/DOF/blur/sun-rays) for the whole capture. **Atmosphere is KEPT for the colour pass** (it makes colours vivid — stripping it desaturated icons) and removed only for the matte pair (see step 6 + policy below).
3. Hide blocking geometry: `Workspace:GetPartBoundsInRadius` sphere, Parts get `Transparency=1`; child Decals/Textures same; ParticleEmitters/Beams/Trails/Fires/Smoke/Sparkles `Enabled=false`. A separate single pass over `GetDescendants()` then handles non-part things the radius query misses: disables every `SurfaceGui`/`BillboardGui` NOT a descendant of the captured model (spatially independent, may use `Adornee`); and hides every `Attachment`/`Bone` whose `Visible=true` (Studio draws those as RGB axis-cross gizmos that the screenshot captures, the same way Selection adornments do, which is why we also clear Selection). Also disables `Terrain.Decoration`. **Terrain mesh itself has no Transparency: caveat for terrain shots.** **`Light` instances are deliberately left alone** (lighting policy).
4. Spawn the **fog background** (`spawnFogBackground(cutoff)`): set `Lighting.FogStart=FogEnd=cutoff` where `cutoff = camDist + radius + margin` is **just behind the subject**, so the background COLOR is painted by **fog** (a screen-space effect that never lights the subject) and EVERYTHING past the subject — in-scene props, terrain, the skybox — becomes that flat colour (legacy fog tints the sky at infinity), while the subject stays crisp. This does the occlusion job the old near backdrop did, without the GI bounce. Swappable black/white via `setColor`. A huge `SmoothPlastic` Brick-mesh plane is still parked ~90k studs down the view axis as a fog-catching backstop; at that distance its light-bounce onto the subject is negligible.
5. **Graded colour pass** (`gradedBuf`): fog black, the user's real lighting — **Atmosphere, ColorCorrection, their tonemapper, exposure all kept** (only bloom/DOF off). This is what makes the icon match the viewport colours/shadows; it is the source of the final RGB.
6. **Linear matte pair**: `applyRetroLighting` forces the **Retro (legacy, linear) tonemapper** via a temporary `ColorGradingEffect`, zeros `ExposureCompensation`, and strips `ColorCorrection`/`ColorGrading`/**`Atmosphere`**/`Clouds` (restored right after). Then shoot fog **black** (`blackBuf`) and fog **white** (`whiteBuf`). These decide ALPHA only; colour comes from step 5.
7. `CaptureMath.reverseBlend(whiteBuf, blackBuf, gradedBuf)`: per pixel `α = max_c (1 − (white_c − black_c)/255)`, gentle snap (`α≤0.02→0`, `α≥0.98→1`), foreground via **background-subtracting unmix** `F = (gradedBuf − (1−α)·bg) / α` where `bg` is the colour pass's background pedestal sampled from the frame corners. Subtracting `bg` is essential: the graded pass runs under the user's tonemapper+exposure, which lift "black" to a dark-grey pedestal (~20); a plain `gradedBuf/α` would explode that pedestal to **white at low-α edges** (the white-halo bug, fixed by this subtraction). Hue-agnostic: a model's own colour can never be mistaken for the key.
8. Center-crop + alpha-weighted resize to target size/aspect (`resizeAndCrop`).
9. `bleedAlpha`: flood transparent RGB with nearest-opaque colour (kills the render-time mip halo).
10. Restore everything (retro+atmosphere → fog → geometry → VFX → lighting, reverse order).
11. Display preview via `ImageLabel.ImageContent = Content.fromObject(editableImage)` atop a checker pattern.
12. Upload via the localhost Uploader (see Upload pipeline).

**Solid mode** is one capture against a fog background of the chosen colour (no bounce), force alpha=255. **Whole-view (scene) mode** captures the live viewport as-is, opaque — no fog, no lighting changes, no model isolation.

**VFX freeze** (`freezeVFX`/`restoreVFX`, snapshot `vfxSnap`): before the screenshots, on-screen effects on the captured model are held still so they render crisp and line up across the matte passes, per class: `ParticleEmitter`/`Fire`/`Smoke`/`Sparkles` get `TimeScale = 0`; `Beam` gets `TextureSpeed = 0`; `Trail` is left alone; `Terrain.WaterWaveSpeed = 0`. Skipped in Whole-view mode.

### Why fog + white/black, not a coloured Part (the v1.7.0 fix)

The old approach span a **near coloured Part** (magenta key A / green key B) behind the model and solved alpha from the colour differential. It had two fatal flaws, both surfaced by a matte opaque test model (a SpawnLocation) that came out with a magenta-contaminated lower half and a 17%-of-image partial-alpha band:
- **Colored GI bounce.** Even though SmoothPlastic does not *emit*, Roblox's lighting **bounces** the big bright backdrop's diffuse colour onto matte faces angled toward it — magenta in pass A, green in pass B. That real colour change reads as false partial transparency and smears the key colour into the foreground.
- **Hue collision.** A model whose colour resembles a key is indistinguishable from the background.

The fog background fixes the first (fog colours distance without lighting the subject), and white/black + the linear Retro tonemapper fix the second and make the over-composite exact (`P = α·F + (1−α)·B` only holds under linear tone mapping). Final colour still comes from the user's real (graded) lighting — including Atmosphere — so icons match the viewport. (Stripping Atmosphere from the colour pass was the v1.7.0 bug that desaturated icons: a magenta SpawnLocation face came out lavender, G lifted 30→163. Atmosphere is now removed for the matte pair only.)

### Lighting policy

**User's lighting makes the model vibrant; overwriting it produced flat icons (early bug).** The *final colour* comes from the graded pass under the user's own lighting, so we still touch as little as possible — but the matte pair is deliberately linearised.

- **Do NOT change (graded colour pass keeps these → icon matches viewport)**: `Ambient`, `OutdoorAmbient`, `GlobalShadows`, `ClockTime`, the Sky/skybox, **`Atmosphere`**, `ColorCorrection`/`ColorGrading`, the user's tonemapper + `ExposureCompensation`. The colour pass is the source of the icon's RGB, so it must look like what the user sees.
- **Temporarily disable for the whole capture**: `BloomEffect`/`DepthOfFieldEffect`/`BlurEffect`/`SunRaysEffect` (smear/glow that breaks edges — `neutralizeLighting`). Restored after.
- **Temporarily change for the matte pair only** (`applyRetroLighting`, restored before the next frame the user sees): force the **Retro/linear tonemapper**, `ExposureCompensation = 0`, and **park** `ColorCorrection`/`ColorGrading`/`Atmosphere`. The matte must be linear and untinted to be exact; the colour pass already captured the pretty colour beforehand, so nothing here touches the final RGB. (Clouds are NOT touched — the close fog cutoff already paints over them.)
- Fog covers the sky, so the **sun/moon discs and their glare are erased automatically** — no separate `CelestialBodiesShown` toggle needed (that was the interim v1.6.1-era approach, now subsumed by the fog background).

**Lighting safety (never lose the user's work).** The matte pair removes the user's `Atmosphere`/`ColorCorrection`/`ColorGrading` from `Lighting`. An earlier version reparented them to `nil`, holding only a Lua reference — if a capture errored or Studio closed mid-capture, the reference was lost and the instance **GC'd, permanently deleting the user's lighting** (the bug that wrecked a tester's scene). They are now **parked** in a hidden `ServerStorage/PixelForgeLightingStash` folder (kept alive, never orphaned) and reparented home in the restore closure. `recoverStashedLighting()` runs at every plugin load **and** at the start of each capture: it moves any parked instances back to `Lighting` and destroys stray `PixelForgeRetroGrading`/`PixelForgeFogBackground`, so even a crash/force-close self-heals on next open. Our own temp instances (retro grading, fog plane) are `Archivable=false` so a save mid-capture never persists them. (Fog/exposure are plain property snapshot/restore — recoverable by reopening the place if ever left changed; only instance LOSS was catastrophic, and that is the part now impossible.)

Scene **`Light` instances** (Point/Spot/Surface) are left ALONE: with no coloured backdrop to bounce, they no longer corrupt the matte, and disabling them would flatten models that rely on them. If a shot shows light-glow/ray artifacts, move/disable that light in the scene. (Whole-view mode shoots the scene as-is regardless.)

### Post-capture editor

After capture, `state.originalBuffer` holds full-res RGBA and `state.previewBuffer` is a downsampled copy (≤128px long-side) via `CaptureMath.resizeAndCrop`. Two EditableImages: `state.previewEditableImage` (small, written into during drag) and `state.fullEditableImage` (full-res, displayed when settled). The dock's ImageLabel swaps between them via `editor.swapImage`: small during active drag, full-res 250ms after the last change. Why split: HSV+outline on 128² is ~30ms (≈30 FPS); same on 1024² would lock Studio for hundreds of ms.

Pipeline `renderEdits(src, w, h, outlineScale)`:
1. `applyHSV` : RGB to HSV to RGB; hue rotation (deg), multiplicative sat/value (`1+adj`), contrast around 0.5 (`(c-0.5)*(1+adj)+0.5`). Alpha preserved.
2. `applyOutline` : first insets the source by `radius` px (so stroke shows on all sides even when the silhouette touches the buffer edge), then separable max-filter alpha dilation (O(W*H*radius)), composited UNDER the source so anti-aliased model edges stay clean. Preview pass scales `radius` by `previewW/originalW` so preview and full-res frame identically. **`applyOutline` zeroes fully-transparent pixels back to black**, undoing the capture-time alpha bleed, so `renderEdits` (and Batch Export's `applyGrade`) re-run `bleedAlpha` right after it.

**Alpha-bleed invariant (no edge halo):** every buffer handed to `/upload` or `/save` must have its transparent pixels' RGB flooded with the nearest opaque color, or Roblox's render-time mipmap downscale (which averages RGB *unweighted by alpha*) rings the silhouette with a grey/black halo. `CaptureMath.bleedAlpha` floods the WHOLE transparent region (two-sweep dead-reckoning nearest-opaque fill, O(W*H); a thin border is not enough because a deep mip samples far past it). It runs (a) once at capture (`Capture.luau`, Transparent branch only; Solid/scene are fully opaque so it is a no-op), and (b) again after any `applyOutline`. HSV preserves the bled colors, so the no-outline path needs no re-bleed. The helper's `encodePng` writes RGBA straight through (no premultiply / no RGB strip), so the bled colors reach Roblox intact.

Slider onChange calls `requestEditRender` (sets a flag, `task.defer`s `applyEdits`), coalescing per-frame onChange storms into one render. Full-res settle: `task.delay(0.25)` + token check (cancels stale runs). Upload calls `buildFullResBuffer` once.

Edit params (`hueShift`, `saturation`, `brightness`, `contrast`, `outlineThickness`, `outlineColor`, `outlineOpacity`) live on `state`, are NOT persisted across sessions (the original capture is also lost), but ARE saved in user presets. The Adjust section is collapsible (`▸/▾`) and defaults collapsed on a fresh capture so Upload stays close to the Preview card.

## Upload pipeline

The plugin can't upload itself and can't make remote requests without being flagged, but it CAN talk to `localhost`. So the plugin hands raw pixels to the local Uploader server (`helper/`), which holds the API key, encodes the PNG, and does the Open Cloud upload from the user's own machine.

1. `editor.buildFullResBuffer()` returns full-res RGBA buffer + dims.
2. `Uploader.upload(buffer.tostring(rgba), { width, height, name })` POSTs the **raw RGBA bytes as the body** with `x-pf-width`/`x-pf-height`/`x-pf-name` headers. No PNG encoding in the plugin, no API key, no Roblox domain, only localhost. First call triggers the per-domain HTTP permission prompt; user approves once.
3. The server encodes the PNG (`zlib`), builds the Open Cloud `multipart/form-data` (`assetType="Image"`) with its stored API key, POSTs to the Open Cloud assets endpoint, polls the operation, and returns `{ imageId }` (200) or `{ error }`. Running on the user's residential IP, the asset-delivery datacenter block is moot.
4. `library.addItem(assetId, name, folderId?, decalId?)` records the upload (wrapped in `pcall` so a Library failure never breaks upload; new Image uploads pass `decalId = nil`).

There is **no `CreateAssetAsync` fallback** (it was removed in 1.4.1 after v9 was disabled, see Critical constraint). When the server is not running, the upload button just tells the user to start it.

### Uploader readiness + settings

There is no settings form. The Capture tab shows Uploader readiness inline: green ready, blue save-only, or amber offline. The link opens `Dialogs.showHelperApp(plugin, ui, { getStatus = uploader.getStatus })`: explanation, a selectable `HELPER_RUN_COMMAND` (`npx pixelforge-uploader`), Copy-command / Check-connection / Close buttons, and the same three-state status. All upload config is collected by the server on first run, never by the plugin.

### The Uploader server (`helper/`)

A dependency-free Node program (`helper/src.js`, plain `http`/`https`/`zlib` + `readline`/`child_process` for the terminal UI) published to npm, run with `npx pixelforge-uploader` (`bin` + shebang in `package.json`; `files` ships only `src.js`). Listens on `127.0.0.1:34890`.

**Config + modes.** First launch runs a guided wizard for the Open Cloud API key + creator (user/group + id), saved to `~/.pixelforge-uploader/config.json` (mode 600; env vars `PIXELFORGE_API_KEY`/`_CREATOR_TYPE`/`_CREATOR_ID` override; `reconfigure` arg re-runs setup). **The wizard can be skipped** (answer "n", or press Enter at the key) to run **save-only**: it writes an empty config so the wizard never nags again, and `/save` works with no key. `canUpload()` (`cfg.apiKey && cfg.creatorId`) gates uploading; `/upload` returns a "not set up" error and `/ping` reports `configured: canUpload()` while a key is missing. Add uploading later from the dashboard. The config may also hold `saveDir`; `saveDir()` resolves `PIXELFORGE_SAVE_DIR` env, then `cfg.saveDir`, then default `~/Pictures/PixelForge`.

**Dashboard (TTY).** In a real terminal it shows a live hand-rolled ANSI dashboard (status, creator, masked key, save folder, session counts, recent activity) with a **numbered menu** via `readline.emitKeypressEvents` + raw mode. `menuItems()` is the single source of truth for both the on-screen numbers and keypress dispatch (so they cannot drift) and **adapts to the mode**: when set up to upload, `1` change API key, `2` change creator, `3` change save folder, `4` test the key (a non-destructive auth probe: a junk POST that 401/403s on a bad key, anything else means accepted, never creates an asset); when save-only, `1` set up uploading, `2` change save folder. `q`/Ctrl+C quits. Upload-only rows are hidden in save-only. Changing the save folder opens the **OS native folder chooser** via `pickFolderNative()` (`osascript choose folder` macOS, `Shell.Application.BrowseForFolder` Windows, `zenity` Linux), falling back to a typed absolute path (`changeSaveFolderTyped`) where none exists (resolves `{ path }` / `{ cancelled }` / `{ unavailable }`). Live changes swap the module-level `cfg` so the next upload uses them with no restart. Menu text-prompts run through `lineSession` (drops raw mode, opens a temporary `readline`, restores the dashboard in `finally`). **Non-TTY runs** (CI/curl/env-var) fall back to plain line output and, if unconfigured, start in save-only mode.

**HTTP contract.** The plugin (`Uploader.luau`) only ever calls `/ping`, `/upload`, and single-image `/save`; the batch routes below are hit directly by the inline Batch Export flow (`/batch-start`, `/batch-end`) or exist server-side but are currently unused by the shipped plugin (`/batch`, the multi-image form of `/save`).
- `GET /ping` returns `{ ok, app, version, configured, saveDir }`. **`version` is a hardcoded protocol/build string (`"5"`), NOT the npm package version** (`helper/package.json` is on its own version, `2.4.0` at time of writing).
- `POST /upload`: raw RGBA body + `x-pf-width`/`x-pf-height`/`x-pf-name`, encodes the PNG, uploads as `assetType="Image"`, polls, returns `{ imageId }`.
- `POST /save`: same body + headers (plus optional `x-pf-subdir` for a named subfolder under `saveDir()`), encodes the PNG and writes it (collision-safe `<name> (2).png`, filename + subdir sanitized so they cannot escape the folder), returns `{ path }`. Reveals the file in the OS file browser **only when no subdir** is given; subdir saves reveal the containing directory instead. (A multi-image form exists, parsing `x-pf-name` as `"mode:Name1,Name2,…"` and slicing the body into `w*h*4` chunks, returning `{ path, results, count }`, but the plugin does not use it.)
- `POST /batch-start` / `POST /batch-end`: bracket a Batch Export run so the dashboard shows a progress bar (and brings the terminal window to the foreground); `/batch-start` reads `x-pf-total`/`x-pf-name`.
- `POST /batch` (server-side, plugin does not call it): manifest-driven (`x-pf-manifest` = JSON `{w,h,name}[]`, `x-pf-mode` = `save`/`upload`/`both`, `x-pf-subdir`), concatenated RGBA body sliced per entry, returns `{ results }`.

**Batch-friendly:** the Open Cloud POST goes through `robloxRequestRetry`, which retries on 429/5xx with `Retry-After` (or exponential backoff + jitter), so a Batch Export run does not hammer Roblox. **Release:** bump `helper/package.json` version and `npm publish`. `helper/README.md` is the user-facing setup. (The old `proxy/worker.js` Cloudflare approach is abandoned, kept only as history; the file is still in the repo.)

## Roblox API gotchas

Hard-won, irreplaceable knowledge:

- **`CreateAssetAsync` is blocked for store plugins** (runtime: `"CreateAssetAsync and CreateAssetVersionAsync can not be used from store plugins yet"`) AND its presence in Source disables the plugin (see Critical constraint). For reference only, never ship: signature is `CreateAssetAsync(asset, Enum.AssetType, { Name=..., Description=... })` (third arg a Dictionary), and `asset` must be a wrapping `ImageLabel`/`ImageButton`/`Texture`/`EditableImage`, not a `Decal` (`"Class 'Decal' cannot be used to create image asset"`).
- **`AssetService:PromptCreateAssetAsync`** is disabled (Roblox flipped it off Jan 2024, still off mid-2026). Not viable.
- **Open Cloud Assets API accepts `assetType = "Image"`** for PNG icons, even though the docs only list Audio/Decal/Model (stale docs; verified May 2026). **Use `Image`, not `Decal`**: with `Image` the operation returns the Image id directly, exactly what goes in `ImageLabel.Image`, so there is no Decal wrapper to resolve. Only scope needed: `asset:write`, bound to the creator. POST 200 returns an Operation; poll the operation for the asset id.
- **Decal id is not Image id, and a Decal id does NOT render in `ImageLabel.Image` when set via script** (verified: `ContentProvider:PreloadAsync` returns `Failure` for the Decal id, `Success` for the Image id). This is why uploading as `Decal` was a trap, and why we upload as `Image`.
- **You cannot resolve a Decal to Image id from a store plugin.** The only API that does it (the asset-delivery endpoint) 403s any datacenter/proxy IP, so a Cloudflare Worker proxy gets `Forbidden` even though the same key returns 200 from a residential IP. Studio plugins cannot call it directly either (`*.roblox.com` blocked). No IP available to the plugin can reach it. This dead-end is the whole reason we upload as `Image`.
- **`InsertService:LoadAsset` is PROHIBITED on the Creator Store** (on the "requiring remote assets" list with `require(assetId)`, `loadstring`, `AssetService:LoadAssetAsync`, `ModuleScript.LinkedSource`); the scanner disables distribution within minutes (v1.1.0 was disabled ~9 min after publish for it).
- **`HttpService` blocks Roblox domains from plugins.** `apis.roblox.com` and other `*.roblox.com` return `"HttpService is not allowed to access that Roblox resource"` regardless of HTTP permissions (verified: that host errors, `example.com` returns 200). "Open Cloud via HttpService Without Proxies" applies only to game/experience servers, not plugins. A remote proxy works technically but gets the store plugin disabled (v1.1.0–1.1.2). The path that stays on the store: plugin talks to a local server on `localhost` (allowed), and that server makes the call. Non-Roblox domains AND localhost work fine after the per-domain permission prompt.
- **`CaptureService:CaptureScreenshot` works in plugin context.** Returns `rbxtempfile://`; load via `AssetService:CreateEditableImageAsync(Content.fromUri(contentId))`.
- **`ImageLabel.Image` vs `.ImageContent`**: legacy `ContentId` (string) vs new `Content` type. Assigning `Content.fromObject(editableImage)` to `.Image` errors. Use `.ImageContent`.
- **`setclipboard` is unreliable in plugin context** (sometimes nil). Best-effort + fall back to focusing a TextBox with all text selected (Ctrl+C still works). Copy buttons flash "Selected, Ctrl+C" on fallback, "Copied ✓" on success.
- **`plugin:GetSetting`/`SetSetting` don't support Color3** (JSON internally). Store as `{R,G,B}` floats 0–1.
- **`Players.LocalPlayer` is nil in solo Studio** (only exists in Team Create). For the logged-in Studio user from any plugin context, use `StudioService:GetUserId()`. (PixelForge no longer needs this, but it is the right call for a future feature.)
- **`UserInputService.InputChanged` does NOT fire over plugin GUIs** in a DockWidgetPluginGui (only over the 3D viewport). For mouse drags inside the dock, poll via `RunService.Heartbeat` + `widget:GetRelativeMousePosition()`. `InputEnded` does fire; we listen in multiple places (UIS + hit area + thumb) for edge cases. The slider AND the Library drag-and-drop both depend on this.

## UI structure

DockWidgetPluginGui with a tab bar on top, three scrollable tab pages, and a persistent status bar at the bottom. Tab pages + buttons live in `tabPages`/`tabBtns` tables (not per-tab locals) so adding a tab costs ~no main-chunk registers; `setActiveTab(name)` toggles visibility + highlight.

**Frame tab** (internal page key remains `Setup`): Selection (Capture source segmented control: `Selected model` / `Whole view`, plus readiness copy; in Whole view Camera and Background are hidden) | Icon size | Camera (FOV + Center + Front/3/4/Top/Tilt recipes visible; Target, Yaw/Pitch/Roll/Distance, and Pan live under collapsed **Advanced camera**) | a prominent **Capture selected / Capture whole view** fast-path button. Selecting a model auto-fits it; the manual Center action keeps the chosen yaw/pitch/roll/FOV and solves distance + pan with `computeFitOrbit`.

**Finish tab** (internal page key remains `Capture`): pinned Preview with Checker/Dark/Light and Fit/128px/64px confidence views | Background | Capture/Retake | collapsible Adjust | labeled Save PNG + Upload to Roblox actions | inline three-state Uploader readiness | Retake + explicit Start over | Last upload result. Save and Upload enable independently: save-only mode permits PNG saving while explaining that Roblox upload setup is missing.

**Presets tab**: the Presets section (moved here from Setup, since presets carry the Adjust grade which lives on the Capture tab). Each row: name + **Apply** + **Update** (overwrite the preset's values with the current setup) + **x**. Save-current row + a hint that presets include camera/size/background/Adjust. A separate **Whole view presets** section sits below it; `editor.refreshPresetVisibility(mode)` shows only the list matching `state.captureSource` (model presets in Selected-model mode, scene presets in Whole view).

**Status bar**: `TextLabel` + a `ⓘ` info button (opens `showAbout`) + small grey `v{Changelog.VERSION}` on the right. Status text reserves `RIGHT_RESERVED = VERSION_LABEL_W + INFO_BTN_W + 6` so it never overlaps the button or label. `setStatus(text, isError?)` updates.

**Viewport overlay**: CoreGui ScreenGui dims everything outside the icon crop and outlines it. `IgnoreGuiInset = false` so coords match `Camera.ViewportSize`. Tracks viewport every frame; disabled during capture. It also hosts the **drag-to-frame** controls (`overlay.bindFraming`): 4 corner grips zoom (orbit distance), 4 round edge-midpoint grips **orbit** the camera around the model (drag X → yaw, Y → pitch, `ORBIT_DEG_PER_PIXEL`, clamped to the slider range via the `setOrbit` hook), a centre grip pans, and scroll-wheel over the crop zooms — all writing back to the orbit/pan state so the sliders, preview, capture, and presets stay in sync. The grips are small so click-selection in the viewport still passes through.

### Library widget (second toolbar button)

Independent dock, strictly browse/organize uploaded icons; capture/upload stays on the main dock. Header (title, breadcrumb, Back, + New folder) + scrolling list. Root shows folders first (newest), then root items.

**Item cards**: 64x64 `ImageButton` thumbnail (drag handle, rendered via `rbxthumb://type=Asset&id=<assetId>&w=150&h=150` so any asset type displays consistently) atop a tiled checker pattern, name (renames on **double-click**), selectable read-only id `TextBox` (Image id), upload date, Copy ID button, kebab menu (Rename / Copy Decal ID for legacy Decal uploads / Remove). Fresh upload thumbnails may show blank until moderation completes.

**Folder rows**: clickable `TextButton`. **Single-click anywhere, including the name, opens.** Rename + Delete live on the kebab (since single-click would steal the first click of a double-click). Empty folders skip the confirm dialog; non-empty deletes prompt, then delete the folder AND the icon entries inside it (only the Library records; the uploaded Roblox assets are untouched). A per-row `refreshBg` resolves hovered + drag-hover into one colour (drag-hover wins). `setDragHover(true)` also hides the item count + kebab. Rows stored in `folderRowsByFolderId` as `{ row, refresh, setDragHover }`.

**`makeRenameableName`** (LibraryUI helper): three overlapping elements, `TextLabel` (visible), `TextBox` (hidden), `TextButton` catcher absorbing clicks so the row beneath does not fire. Single click is a no-op (absorbs); a second within `DOUBLE_CLICK_S` (0.4s) enters edit mode. FocusLost trims, reverts on empty, commits via `opts.onCommit`. Roblox has no native `DoubleClicked` event, hence the manual timer. Folders also wire `onSingleClick` so a click on the visible name opens the folder.

**Drag-and-drop** (item thumbnails to folders): `InputBegan` records start pos; past `DRAG_THRESHOLD` (6px) a floating ghost is parented at ZIndex 200 and follows via `widget:GetRelativeMousePosition()`. Hit-tested every frame against `folderRowsByFolderId` and the Back button. Mouse-up commits via `library.moveItem`. Detection uses TWO sources (`IsMouseButtonPressed` poll + `InputEnded` listener) because plugin GUIs drop events in some Studio builds; `endDrag` is idempotent. `rebuild()` calls `endDrag()` and clears `folderRowsByFolderId` before destroying rows so a mid-drag rebuild cannot reference destroyed Instances.

**Confirm dialogs** (`openConfirm`): dimmed catcher + centered card at high ZIndex. Cancel/outside-click close; Confirm fires action then closes.

The Library UI builds **lazily on first widget enable** (`InitialEnabledShouldOverrideRestore = true` + defensive `widget.Enabled = false`) to keep cold-boot cost off startup. Library data is NOT wiped by session reset, user-authored like presets.

### Batch Export widget (third toolbar button)

Independent dock (lazy-built like Library). The whole subsystem is **inline in `init.server.luau`** in a `do…end` block (there is no `MassExportUI.luau`) so its locals stay off the main chunk's register budget. Internal Name `PixelForgeBatchExport`, title "PixelForge - Batch Export"; the UI/state locals are named `batch*`. Batch-captures many models with a saved preset, then saves and/or uploads. **Requires the Uploader running** (the plugin cannot write files or upload itself); the setup stage shows a banner + "How to start it" (opens `showHelperApp`) when it is not.

Flow (build functions `buildSetup`, `runBatch` (capture loop), `buildReview`, `buildDone` (renders both the Publishing pass and the Done report)):
- **setup** (`buildSetup`): renders immediately, then checks `/ping` asynchronously so an offline Uploader cannot stall the dock; the banner resolves to ready (hidden), save-only, or offline guidance. Below it: "Use Explorer selection" + `gatherTargets` (a Folder's top-level Models, or directly-selected Models/Parts); Export name; **Icon naming** (mode cycle `Model name` / `Parent name` / `Custom` + a custom-format box defaulting `{name}` + a live preview); required Preset cycle (with an opt-in, default-off "Auto-fit each model to the frame" toggle that, per model, keeps the preset's angle/fov/size but recomputes distance + pan via `computeFitOrbit` so every model fills the icon regardless of size); Output cycle `Save locally` / `Upload to Roblox` / `Both` (cycle label "Save / upload"), plus a "Show name = image id table" toggle (default on; only produces output when uploading).
- **capturing** (`runBatch`): per model, `stageModel` (reparent into Workspace, pivot to `STAGE_Y = (0, 2048, 0)`), `frameTarget(model, presetValues)`, `captureTarget`, apply the preset's Adjust grade (`applyGrade`), thumbnail; camera + staging snapshotted/restored.
- **review** (`buildReview`): grid of thumbnails on a checker bg; click toggles keep; capture-failures shown disabled; Keep all/none.
- **publishing** (inside `buildDone`): kept items go to `/save` (with `subdir`) and/or `/upload`, recorded into one Library folder named after the export; per-step `savedOk`/`uploadedOk` flags make retries idempotent; ~0.15s spacing; bracketed by `/batch-start` + `/batch-end` signals so the server shows a progress bar.
- **done** (inside `buildDone`): buckets: published / "didn't look good" / "failed to publish"; per-row Select-in-Explorer; Retry failed; Re-capture the rejects; New export.

When uploading with the toggle on, a copyable Luau table is shown in the done report (read-only TextBox), formatted `return { ["Name"] = "rbxassetid://12345", … }`, for the user to paste into their own ModuleScript; the plugin deliberately does NOT create or open a script (`ModuleScript.Source`/`OpenScript` reads as code generation to the scanner). **Why staging:** capture is screenshot-based, so a model must be in Workspace and alone in frame.

## Persistence

**Closing the dock preserves the live session.** Closing restores Studio's camera; reopening reapplies selected-model framing or the remembered whole-view camera. Capture buffers, edits, results, and framing remain in memory. Only explicit **Start over** runs `editor.resetSession`, which clears the session and legacy backing keys while preserving presets and onboarding flags. `saveSettings`/`loadSettings` remain for legacy compatibility but are not called.

- **Presets** (`PixelForge_presets`): array of `{ name, values }`, includes camera/background AND Adjust params. Written immediately on save/delete (user-authored). `Presets.sanitize` fills new fields with defaults so older saved files still load.
- **Whole-view (scene) presets** (`PixelForge_scenePresets`): a SEPARATE list/key so they never mix with model presets. Each stores the ABSOLUTE Studio camera placement (`cam` = `CFrame:GetComponents()`) + fov + size + Adjust grade (`Presets.sceneFromState`/`sanitizeScene`/`cframeFromComponents`). The Presets tab shows only the list matching `state.captureSource` (via `editor.refreshPresetVisibility`). Applying one switches capture mode and tweens the camera to the saved shot.
- **Library** (`PixelForge_library`): `{ items, folders, nextId }`. Items: `{ id, assetId, name, folderId?, createdAt }`. Saved on every mutation, survives session reset.
- **No upload config in the plugin** (API key + creator id live in the Uploader server). The plugin's only upload knowledge is the hardcoded port `34890`.
- `state.centerCustomPart` (BasePart picked in Custom target mode) is NOT persisted (Instance refs don't survive). Reopen in Custom mode with no part picked, `getFramingTarget` falls back to Model framing. Same caveat for applying a Custom-mode preset to a different model.

### Versioning + changelog gate

Two onboarding settings drive what loads, mutually exclusive in `init.server.luau`:
- `PixelForge_WelcomeShown` (bool): set the first run. Triggers `Dialogs.showWelcome` once.
- `PixelForge_LastSeenVersion` (string): last seen `Changelog.VERSION`. Mismatch triggers `Dialogs.showChangelog(entriesSince(lastSeen))`.

Fresh installs get ONLY welcome (we set `LastSeenVersion = current` at the same time so they do not get release notes for a plugin they are seeing for the first time). Existing pre-versioning installs with `WelcomeShown` set but no `LastSeenVersion` are treated as upgrades (`entriesSince(nil)` returns every entry).

## Studio state snapshot + plugin-load defenses

Plugin treats Studio state as borrowed. Widget enable captures `Camera.CFrame`, `Camera.FieldOfView`, `Camera.CameraType`, `Camera.Archivable`, and `StarterGui.ShowDevelopmentGui` (via `StudioSnapshot`). Restored on `widget.Enabled = false` and `plugin.Unloading`. Each restore is `pcall`'d so one failure does not block the rest. Capture-only modifications (Lighting effects, hidden geometry, frozen VFX, Selection, `ShowDevelopmentGui = false`) have their own snapshot/restore inside Capture; the widget-level snapshot is a safety net.

**Defensive `widget.Enabled = false` at script start**: on rare first sessions Studio parks the widget Enabled-but-hidden, requiring two clicks to recover. We defer a reset to resync the toolbar button with widget state. `hasBeenOpened` keeps this from triggering session reset.

**`userReady` (main) / `batchUserReady` (Batch Export) first-click guard**: Studio restores saved dock layout asynchronously and sometimes re-enables a widget *after* the deferred disable above, desyncing the toolbar button. Each dock ignores every `Enabled = true` until the user's first real toolbar click (plus a `priming`/`batchPriming` pane-prime flag). For Batch Export this guard is the *first* `Enabled` handler so the later build + main-dock-exclusion handlers never act on a spurious enable.

**Main dock and Batch Export are mutually exclusive** (both drive the camera): opening Batch Export closes the main dock, and while Batch Export is open the main toolbar button is inert (`massExportActive()` guard, which returns `batchWidget.Enabled`) and flashes a prominent amber banner over the Batch Export title bar (`batchHandle.flashNotice`) so the ignored click reads as a deliberate guard, not a bug.

## Branding

- Display name: **PixelForge - Icon Tool**. Internal id: `PixelForge`.
- Toolbar icons: main `rbxassetid://104092215497580`, Library `rbxassetid://137290183671991`, Batch Export `rbxassetid://135005198461733` (pixel-art stacked-layers + down arrow glyph; source art `.promo/assets/mass_export_icon.png`).

## Conventions

- Tabs for indentation in `.luau` (Roblox Studio default).
- Comments: short, why-only.
- `camelCase` locals, `PascalCase` types.
- All UI built imperatively (no React/Roact).
- Modules are pure leaves; state + lifecycle stay in `init.server.luau`. New module needing plugin state, pass it explicitly or return a factory bound at the entry point (see `UI.bind(widget)`).

## Known issues / future work

- **Caveats**: terrain mesh ground has no Transparency property (visible during capture; shoot above/away from terrain). **Studio's View Selector** (the round camera-orientation gizmo in the viewport's top corner) is captured by `CaptureScreenshot` and can land in the icon when the centered crop keeps that corner; it has **no scriptable toggle** (`settings().Studio` exposes camera/navigation-label settings but not the selector), so the user must turn it off via **View > View Selector**. Uploading requires the user to create an Open Cloud API key once (`asset:write` scope), run the Uploader server, and approve the localhost HTTP permission prompt on the first upload.
- **Atmosphere + edge colour (transparent mode)**: when an `Atmosphere` object is present, Roblox **ignores the legacy `Lighting.Fog*` properties** the colour pass uses for its black background, so the colour pass renders over the live sky instead of black. Interior/opaque pixels are unaffected (their colour is background-independent), but anti-aliased silhouette pixels can pick up faint sky tint. The matte pair removes Atmosphere (via `applyRetroLighting`) so alpha is unaffected. Not worth special-casing unless a real shot shows edge fringing; the fix would be to black out the sky (temporary black `Sky`) during the colour pass rather than removing Atmosphere (which desaturates — that was the v1.7.0 colour bug).
- **Cosmetic**: button icons (Center camera, Capture, Copy ID); proper popup HSV color picker to replace swatch-cycle.
- **Possible later**: custom background image; marketplace metadata.

## Testing

No automated tests. Manual flow: build, restart Studio, select a Model, open PixelForge, Center camera, drag sliders, Capture, drag Adjust sliders + outline, start the Uploader (`npx pixelforge-uploader`; for dev against local changes, `node helper/src.js`), Upload (key + creator configured in the server; first call prompts the localhost HTTP permission dialog), close widget (Camera + `ShowDevelopmentGui` should restore), Preset save/apply on a different Model roundtrips framing+adjustments. Library: + New folder, single-click row opens, kebab Rename/Delete, drag thumbnail onto folder moves item, Back drop returns to root, double-click item name renames inline; close/reopen Studio, Library preserved. Transparency math is verified visually via the checker pattern showing through.

The helper can be tested without Studio: `PIXELFORGE_API_KEY=... PIXELFORGE_CREATOR_ID=... node helper/src.js`, then POST raw RGBA the way the plugin does, `curl -X POST localhost:34890/upload -H "x-pf-width: 64" -H "x-pf-height: 64" -H "x-pf-name: Test" -H "Content-Type: application/octet-stream" --data-binary @rgba.bin` (a 64x64x4 = 16384-byte file), and confirm it returns `{ "imageId": "..." }`.
