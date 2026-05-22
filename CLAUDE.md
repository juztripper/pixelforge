# PixelForge - Icon Tool

Roblox Studio plugin that captures 3D models as PNG icons with transparent (or solid-color) backgrounds. Built alongside [PixPets](https://github.com/) (an Adopt-Me-style pixel pet game) but is fully generic — works on any Model. Intended to be monetized on the Roblox Creator Store.

## Build & install

This is a Lua plugin built with **Rojo** (managed by **Rokit**). `rokit.toml` pins `rojo-rbx/rojo@7.6.1`.

If you don't have Rokit yet: <https://github.com/rojo-rbx/rokit>. Then `rokit install` in this folder downloads Rojo at the right version.

```bash
# macOS / Linux
./build.sh

# Windows
build.cmd
```

Both scripts build `PixelForge.rbxmx` AND copy it into Studio's plugins folder, then prompt you to restart Studio. Plugin folder per OS:
- **macOS**: `~/Documents/Roblox/Plugins/`
- **Windows**: `%LOCALAPPDATA%\Roblox\Plugins\`

If you previously installed `IconForge.rbxmx` (the old name), delete it from the plugins folder before installing PixelForge — otherwise you'll have two competing plugins loaded.

## Architecture

The plugin runs entirely in Studio edit mode. No companion app, no HttpService traffic, no Open Cloud — everything happens via Studio APIs.

Rojo maps the `src/` folder as the plugin root (`default.project.json` → `"$path": "src"`). The folder becomes a Script named "PixelForge" via `init.server.luau`; the other `.luau` files in `src/` become ModuleScript children, required from the entry point:

- **`src/init.server.luau`** — entry point and orchestration: state, persistence, widget, snapshot/restore, camera framing, capture flow, dialogs, upload, cleanup.
- **`src/UI.luau`** — UI primitives (`corner`, `stroke`, `makeLabel`, `makeButton`, `makeTextBox`, `makeSection`, `makeCycle`, `makeSlider`). `UI.bind(widget)` returns the helpers bound to the plugin's DockWidget so `makeSlider` can read `widget:GetRelativeMousePosition()` during drag.
- **`src/CaptureMath.luau`** — pure pixel-buffer ops (`resizeAndCrop`, `sampleBackdropColor`, `extractAlpha`, `computeCrop`). No plugin state; takes buffers + numbers, returns buffers + numbers.
- **`src/Colors.luau`** — hex parser/formatter + the 8-color preset palette used by swatch rows.
- **`src/Presets.luau`** — pure encode/decode for user-saved presets (`fromState`, `sanitize`, `color3FromRGB`). Color3 values are serialized as `{R, G, B}` triples so they survive plugin settings' JSON round-trip.

Modules are pure / leaf-level. State, plugin lifecycle, and orchestration stay in `init.server.luau`.

### Capture pipeline (Transparent mode = the interesting one)

Triggered when the user clicks **Capture** with the Transparent background mode selected:

1. **Hide overlay + clear Selection** so Studio chrome doesn't bleed into the screenshot.
2. **Neutralize a small set of Lighting effects** (see "Lighting policy" below).
3. **Hide blocking geometry** between camera and backdrop via `Workspace:GetPartBoundsInRadius` (a sphere covering camera + model + buffer). For each found Part: set `Transparency = 1`. For its child Decals/Textures: same. For its child ParticleEmitters/Beams/Trails/Fires: `Enabled = false`. Then a separate pass over `Workspace:GetDescendants()` disables every `SurfaceGui` / `BillboardGui` that isn't a descendant of the captured model (they render independently of part Transparency, and may be parented anywhere with `Adornee` set, so the spatial part query doesn't catch them). Original values are snapshotted and restored after capture. Also disables `Terrain.Decoration`. Terrain mesh itself can't be hidden (no Transparency property): caveat for users shooting models on terrain.
4. **Spawn backdrop** — a `SmoothPlastic` (NOT Neon — see below) Part placed `radius * 4` behind the model along the camera→model axis, sized `max(radius * 20, dist * 2)` square, perpendicular to view. First with color A (default magenta), capture via `CaptureService:CaptureScreenshot`. Then change `part.Color` to color B (default green), capture again.
5. **Sample chroma keys from corner pixels** of each capture. The backdrop's *actual rendered* color (including any Lighting/Atmosphere/ColorCorrection tinting) is what we need for clean math — not the literal `Part.Color`. We average four 10×10 patches at the corners of the source image (always outside the model's crop area).
6. **Two-pass alpha math**, for each pixel:
   - `D = sampledA - sampledB` (constant chroma direction in RGB)
   - `(1 - α) = (P_A - P_B) · D / (D · D)` — clamped to [0, 1]
   - This is the least-squares estimate of how much backdrop shows through each pixel.
7. **Matte tightening**: snap `α < 0.05 → 0`, `α > 0.85 → 1`, linearly remap the middle. Removes spurious partial transparency from sub-pixel light scatter while preserving genuine anti-aliased edges.
8. **Foreground unmix**: `F = (P_A - (1-α) * sampledA) / α`. For `α = 1` (opaque), `F = P_A`.
9. **Center-crop + bilinear resize** to the user's target icon size + aspect ratio.
10. **Restore everything** — geometry, Lighting effects, Selection, overlay, destroy the backdrop Part.
11. **Display preview** in the dock widget (ImageLabel with `ImageContent = Content.fromObject(editableImage)`, atop a tiled checker pattern background so transparency is visible).
12. **Upload** when user clicks the Upload button: `AssetService:CreateAssetAsync(wrapper, Enum.AssetType.Image, { Name, Description })`.

### Why SmoothPlastic for the backdrop, not Neon

Neon was our first choice (it ignores lighting, so `Part.Color` is what gets rendered, making the chroma key match literally). Problem: **Neon emits light onto the model**. Magenta light spills into the model's edges in pass A; green light spills in pass B. The math interprets the differential as partial transparency, leaving subtle colored halos on the icon's silhouette.

SmoothPlastic doesn't emit. The trade-off is the rendered backdrop color is no longer exactly `Part.Color` — Atmosphere haze, ColorCorrection tint, and Sun direction all affect it. We compensate by **sampling the rendered backdrop color from corner pixels** instead of using the part's authored Color3. Math works the same; halos are gone.

### Lighting policy

We touch as little of Lighting as possible. **The user's lighting is what makes the model's colors vibrant**, and overwriting it produced flat, washed-out icons (early bug).

We do NOT change:
- `Ambient`, `OutdoorAmbient` (changing to white floods scene → desaturates everything)
- `GlobalShadows`, `ExposureCompensation`, `ClockTime` (visual depth & exposure)
- Sky, Atmosphere (Sky gives indirect ambient; Atmosphere haze is approximately linear and applies to both captures equally)
- `ColorCorrectionEffect` (brightness/contrast/tint are linear; saturation is mildly non-linear but matte tightening absorbs the error)

We DO temporarily disable:
- `BloomEffect` — bright magenta/green backdrop blooms into model edges, *differently* between the two passes (magenta vs green halo), breaking the alpha math
- `DepthOfFieldEffect`, `BlurEffect` — uniform/depth blur smears backdrop into model
- `SunRaysEffect` — adds chroma light scatter

### Capture pipeline (Solid mode)

Simpler: one capture against a single SmoothPlastic backdrop of the user-chosen color. No alpha math, just crop + resize + force alpha = 255. Backdrop appears in the icon.

## Roblox API gotchas

A lot of pain in this project came from undocumented or recently-changed APIs. These are the things to know:

- **`CreateAssetAsync` is gated behind a Studio Beta** (as of 2026-05). User must enable it under *File → Beta Features → "Allow CreateAssetAsync to be used in Studio"* (or similar; the exact label changes) and restart Studio. Without the beta, the API returns `"CreateAssetAsync and CreateAssetVersionAsync are not available yet"` even with correct arguments. Document this clearly in any user-facing docs.
- **Signature**: `CreateAssetAsync(asset: Instance, assetType: Enum.AssetType, properties: Dictionary)` — the third argument is a Dictionary `{ Name = ..., Description = ... }`, NOT positional strings. Common error: passing a single table as arg 1 → "Argument 2 missing or nil".
- **The `asset` arg must be a specific wrapping Instance**: `ImageLabel` / `ImageButton` / `Texture` / direct `EditableImage` — Roblox accepts these for `AssetType.Image`. **Decal is rejected** with `"Class 'Decal' cannot be used to create image asset"` (counter-intuitive). The current upload code tries multiple wrappers in sequence until one succeeds.
- **`CaptureService:CaptureScreenshot` works in plugin context.** Returns a `rbxtempfile://` URI; load it into an EditableImage via `AssetService:CreateEditableImageAsync(Content.fromUri(contentId))`.
- **`ImageLabel.Image` vs `ImageLabel.ImageContent`**: `.Image` is the legacy `ContentId` (string). `.ImageContent` is the new `Content` type. Assigning a `Content.fromObject(editableImage)` to `.Image` runtime-errors with `"Unable to assign property Image. ContentId expected, got Content"`. Use `.ImageContent`.
- **`setclipboard` is unreliable in plugin context** — sometimes nil, sometimes works. We treat it as best-effort and fall back to focusing the TextBox with all text selected (so Ctrl+C still works). The two "Copy" buttons in the UI flash "Selected — Ctrl+C" if `setclipboard` was nil, "Copied ✓" if it worked.
- **`plugin:GetSetting` / `SetSetting` do NOT support Color3 directly** — they serialize via JSON internally. We store colors as `{R, G, B}` (3-element tables of floats 0–1).
- **`Players.LocalPlayer` is NON-NIL in plugin edit mode** — it represents the Studio user. This was a surprise: `PromptCreateAssetAsync(LocalPlayer, ...)` validates the player arg in plugin context too. The API itself is also gated currently though.
- **`{ ...prev, key: undefined }` in roblox-ts** does not clear `key` (Lua nil semantics). Not relevant here since we're in pure Luau, but documented in the PixPets CLAUDE.md.
- **`MouseButton2`/keyboard/scroll/Touch-during-drag**: for plugin UI gestures, mouse `MouseButton1` only via `UserInputService`, plus `TouchTap` for mobile (NOT `Touch` in `InputBegan` — fires on drag too).

## UI structure

DockWidgetPluginGui with a tab bar on top, two scrollable tab pages, and a persistent status bar pinned to the bottom (visible regardless of active tab). Each section inside a tab is a `makeSection` rounded card.

**Setup tab**:
1. **Presets** — saved snapshots of every user-tweakable field (size, aspect, FOV, orbit, pan, target mode, background mode + colors). One row per preset with `Apply` and `×` (delete) buttons; below the list, a name input + `Save` button captures the current state as a new preset. Apply reproduces the saved icon style on the currently-selected Model — the camera tweens to the preset's framing via `applyOrbitTweened`. Custom-target presets restore the mode but not the picked part (Instance refs aren't serializable), so the user re-picks a part on the new model.
2. **Selection** — shows currently-selected Model name
3. **Icon size** — preset buttons (64/128/256/512/1024), W × H inputs, aspect-ratio cycle (1:1, 4:3, 3:4, 16:9, 9:16, Free)
4. **Camera** (the busiest section)
   - **Target** cycle (`Model` / `PrimaryPart` / `Custom`) chooses what the camera centers on. `Custom` enables a "Pick selected" button that captures the currently-selected `BasePart` as the focus point.
   - **FOV** slider (5°–90°, live preview)
   - **Yaw / Pitch / Distance** orbit sliders around the framing target. Yaw/Pitch are angles in degrees, Distance is a multiplier of the FOV-aware auto-fit distance (1.00x = nicely framed).
   - **Pan X / Pan Y** sliders translate camera + target along the view's right/up axes by the same vector, so rotation is preserved. Range is in multiples of the model radius.
   - Each slider has ± buttons for precise nudging. Yaw/Pitch step is FOV-dependent (target ~4% of viewport per click) so precision feels consistent at any zoom level.
   - **Center camera on selection** button: preserves the user's current viewing angle (derives yaw/pitch from the camera's current position relative to the target via `atan2`) and resets distance to auto-fit + pan to zero. Tween ~0.45s.

**Capture tab**:
1. **Background** — Transparent / Solid toggle, plus three color rows (Key A, Key B, Solid). Each row: hex input + clickable swatch that cycles through 8 presets (magenta, green, cyan, yellow, red, blue, white, black). Palette lives in `Colors.PRESETS`.
2. **Capture** button (44px tall, fonte 16) runs the capture pipeline.
3. **Preview** (ImageLabel atop a tiled checker pattern so transparent pixels are visible).
4. **Upload to Roblox** button (calls `CreateAssetAsync`).
5. **Last upload** (shown after success): selectable read-only ID box + Select-ID / Select-rbxassetid:// buttons (with `setclipboard` fallback to manual Ctrl+C).

**Status bar**: a `TextLabel` inside a frame at the bottom of the dock, always visible. `setStatus(text, isError?)` updates it.

There's also a CoreGui ScreenGui overlay that dims everything outside the icon crop area and outlines the crop with a white rectangle. `IgnoreGuiInset = false` so the overlay's coordinate origin matches `Camera.ViewportSize` (otherwise the crop sits ~20px above the actual viewport). Tracks viewport size every frame. Disabled during capture so it doesn't appear in the screenshot.

### UI helpers (`src/UI.luau`)

- `makeSection(title, parent, layoutOrder)` — rounded card with header
- `makeSlider(parent, { label, min, max, default, suffix?, format?, step?, onChange? })` — horizontal slider with drag + click-to-set + numeric display. `step` may be a number or a function (evaluated per ± click) to make precision FOV-aware.
- `makeCycle(parent, { label, options, default, onChange? })` — `◀ value ▶` cycle picker
- `makeButton(text, parent, color?)`, `makeTextBox(default, parent, width?)`, `makeLabel(text, parent, opts?)` — primitives
- `corner(parent, radius?)`, `stroke(parent, color, thickness?)` — `UICorner` / `UIStroke` helpers
- `UI.bind(widget)` — returns the table above with `makeSlider` bound to the given DockWidgetPluginGui (so it can read mouse position via `GetRelativeMousePosition()`).

### Studio state snapshot

The plugin treats Studio state as borrowed: anything it touches while the widget is open is reversed when the widget closes, the plugin is unloaded, or Studio is closing. Captured at widget enable: `Camera.CFrame`, `Camera.FieldOfView`, `Camera.CameraType`, `StarterGui.ShowDevelopmentGui`. Restored via the same paths on `widget.Enabled = false` and on `plugin.Unloading`. Each property restore is wrapped in `pcall` so a single failure (e.g. Camera replaced mid-session) doesn't block the rest. Capture-only modifications (Lighting effects, hidden geometry, Selection, `ShowDevelopmentGui` set to false for the screenshot) have their own snapshot/restore inside the capture function — the widget-level snapshot is a final safety net.

### Slider drag in plugin DockWidgets

`UserInputService.InputChanged` does NOT fire when the mouse is over the plugin's own GUI in a DockWidgetPluginGui — it only fires over the 3D viewport. `makeSlider` drags via a `RunService.Heartbeat` polling loop that reads `widget:GetRelativeMousePosition()` (widget-relative coords match `track.AbsolutePosition`). `InputEnded` for MouseButton1 fires reliably and is listened to in 3 places (UIS, the hit area, the thumb) to cover edge cases.

## Persistence

All UI state survives between Studio sessions via `plugin:GetSetting` / `SetSetting` (prefix `PixelForge_`). Persisted keys: `iconWidth`, `iconHeight`, `fov`, `aspectRatio`, `backgroundMode`, `keyA`, `keyB`, `solidBg`, `orbitYaw`, `orbitPitch`, `orbitDistance`, `panX`, `panY`, `centerMode` ("Model"/"PrimaryPart"/"Custom"). Saved on widget close + `plugin.Unloading`. Loaded once at plugin script start (before UI is built, so initial UI values reflect persisted state).

User-saved presets live under the single setting `PixelForge_presets` as an array of `{ name, values }` entries (see `src/Presets.luau` for the shape). They're written immediately on save/delete rather than batched with the rest of the state, since they're user-authored data and shouldn't be lost if Studio crashes between settings flushes. `Presets.sanitize` runs on each entry at load so newer fields fall back to sensible defaults if an older plugin version wrote the file.

`state.centerCustomPart` (the BasePart picked in "Custom" target mode) is NOT persisted — Instance references can't survive across sessions. Reopening the plugin in Custom mode with no part picked falls back to Model framing inside `getFramingTarget`. Same caveat applies when applying a preset saved in Custom mode to a different model: the mode comes back but the user re-picks the part.

## Known issues / future work

**Ronda 2 (planned, cosmetic):**
- Replace toolbar button placeholder icon (currently `rbxassetid://127445541434435` — user-supplied) with whatever final version
- Add icons inside buttons (Center camera, Capture, Copy ID) — user will supply assetIds
- Replace "click swatch to cycle" color picker with a proper popup HSV picker. Current cycle is 95% sufficient but a full picker is more discoverable.
- "About" panel: version, author, link to plugin page

**Possible later:**
- Batch capture (queue of Models → loop, naming each by Model.Name)
- Custom background image (not just solid color)
- Open Cloud API upload fallback for users without the CreateAssetAsync beta enabled (would require user to provide an API key + introduces HttpService dependency)
- Plugin marketplace metadata (description, screenshots, version notes)

**Caveat to document for end users:**
- Terrain mesh ground is visible during capture (no Transparency property). Workaround: shoot models above any terrain, or move the model to a non-terrain area before capturing.
- `CreateAssetAsync` requires the user enable the Studio Beta. If upload says "not available yet", that's the cause.

## Testing

No automated tests. Manual verification flow:
1. Open Studio with any place
2. `./build.sh` (or `build.cmd` on Windows)
3. Restart Studio
4. Select a Model in Explorer
5. Click PixelForge in toolbar → dock opens (defaults to **Setup** tab)
6. Click Center camera → camera tweens, framed on selection
7. Drag FOV / Yaw / Pitch / Distance / Pan sliders → camera updates live; ± buttons nudge precisely
8. Switch to **Capture** tab → click Capture → preview appears with checker pattern showing transparency
9. Click Upload to Roblox → if Beta enabled, succeeds; ID appears in Last upload section
10. Close the widget → camera and `StarterGui.ShowDevelopmentGui` should return to whatever Studio had before step 5 (snapshot/restore safety net)
11. Preset roundtrip: type a name in **Presets** → Save → select a different Model → Apply → camera tweens to the saved framing and size/aspect/background match. Close + reopen Studio → preset still listed.

The two-pass math is verified by visual inspection of the checker pattern showing through transparent areas (and not through the model body).

## Files

```
.
├── .gitignore                       # excludes built rbxmx artifacts
├── CLAUDE.md                        # this file
├── build.cmd                        # Windows build + install
├── build.sh                         # macOS/Linux build + install
├── default.project.json             # Rojo project ($path: "src" → folder root)
├── rokit.toml                       # pins Rojo 7.6.1
└── src/
    ├── init.server.luau             # entry point (Script "PixelForge"); orchestration
    ├── UI.luau                      # UI primitives (ModuleScript)
    ├── CaptureMath.luau             # pure pixel-buffer ops (ModuleScript)
    ├── Colors.luau                  # hex helpers + preset palette (ModuleScript)
    └── Presets.luau                 # user-preset serialize/sanitize (ModuleScript)
```

Rojo turns the `src/` folder into a Script via `init.server.luau`; siblings of `init` become ModuleScript children of that Script, requested via `require(script:WaitForChild("UI"))` etc. The resulting `.rbxmx` is 1 Script + 4 ModuleScripts.

## Branding

- Plugin display name: **PixelForge - Icon Tool**
- Internal id: `PixelForge`
- Toolbar icon: `rbxassetid://127445541434435`
- Tagline ideas: "Capture model icons in seconds" / "Generate transparent icons from any model" / "From scene to icon, one click"

## Conventions

- Tabs for indentation in `.luau` (matches Roblox Studio default)
- Comments: short, why-only. Avoid commenting what the code does.
- Function naming: `camelCase` for locals, `PascalCase` for types
- All UI built imperatively (no React/Roact). Plugin is self-contained, easy to audit.
- Modules are pure leaves with no hidden state — UI primitives, capture math, color helpers. State + plugin lifecycle stay in `init.server.luau`. If a new module needs plugin state, prefer passing it as an argument or returning a factory bound at the entry point (see `UI.bind(widget)`).
