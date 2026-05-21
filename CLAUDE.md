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

Single-file Luau plugin: **`src/PixelForge.server.luau`** (~1700 LoC). Entry point: the file itself becomes a Studio Script when packaged by Rojo. `default.project.json` is the Rojo project, mapping this one file as the plugin root.

The plugin runs entirely in Studio edit mode. No companion app, no HttpService traffic, no Open Cloud — everything happens via Studio APIs.

### Capture pipeline (Transparent mode = the interesting one)

Triggered when the user clicks **Capture** with the Transparent background mode selected:

1. **Hide overlay + clear Selection** so Studio chrome doesn't bleed into the screenshot.
2. **Neutralize a small set of Lighting effects** (see "Lighting policy" below).
3. **Hide blocking geometry** between camera and backdrop via `Workspace:GetPartBoundsInRadius` (a sphere covering camera + model + buffer). For each found Part: set `Transparency = 1`. For its child Decals/Textures: same. For its child ParticleEmitters/Beams/Trails/Fires: `Enabled = false`. Original values are snapshotted and restored after capture. Also disables `Terrain.Decoration`. Terrain mesh itself can't be hidden (no Transparency property) — caveat for users shooting models on terrain.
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

DockWidgetPluginGui with vertical ScrollingFrame. Sections (each `makeSection` is a rounded card with a header):
1. **Selection** — shows currently-selected Model name
2. **Icon size** — preset buttons (64/128/256/512/1024), W × H inputs, aspect-ratio cycle (1:1, 4:3, 3:4, 16:9, 9:16, Free)
3. **Camera** — FOV slider (5°–90°, with live preview), hint text explaining low FOV = orthographic look
4. **Background** — Transparent / Solid toggle, plus three color rows (Key A, Key B, Solid): each row has a hex input + clickable swatch that cycles through 8 high-contrast presets (magenta, green, cyan, yellow, red, blue, white, black)
5. **Center camera** button (smooth Tween, ~0.45s, robust direction)
6. **Capture** button (runs the pipeline)
7. **Preview** (ImageLabel atop tiled checker pattern — so transparent pixels are visible)
8. **Upload to Roblox** button (calls `CreateAssetAsync`)
9. **Last upload** (shown after success): selectable read-only ID box + Select-ID / Select-rbxassetid:// buttons (with `setclipboard` fallback to manual Ctrl+C)
10. **Status** label

There's also a CoreGui ScreenGui overlay that dims everything outside the icon crop area and outlines the crop with a white rectangle. Tracks camera viewport size every frame. Disabled during capture so it doesn't appear in the screenshot.

### UI helpers (reusable)

- `makeSection(title, parent, layoutOrder)` — rounded card with header
- `makeSlider(parent, { label, min, max, default, suffix?, format?, onChange? })` — horizontal slider with drag + click-to-set + numeric display
- `makeCycle(parent, { label, options, default, onChange? })` — `◀ value ▶` cycle picker (used for aspect ratio)
- `makeButton(text, parent, color?)`, `makeTextBox(default, parent, width?)`, `makeLabel(text, parent, opts?)` — primitives
- `corner(parent, radius?)`, `stroke(parent, color, thickness?)` — `UICorner` / `UIStroke` helpers

## Persistence

All UI state survives between Studio sessions via `plugin:GetSetting` / `SetSetting` (prefix `PixelForge_`). Persisted: `iconWidth`, `iconHeight`, `fov`, `aspectRatio`, `backgroundMode`, `keyA`, `keyB`, `solidBg`. Saved on widget close + `plugin.Unloading`. Loaded once at plugin script start (before UI is built, so initial UI values reflect persisted state).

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
5. Click PixelForge in toolbar → dock opens
6. Click Center camera → camera tweens to model
7. Adjust FOV slider → camera FOV changes live
8. Click Capture → preview appears with checker pattern showing transparency
9. Click Upload to Roblox → if Beta enabled, succeeds; ID appears in Last upload section

The two-pass math is verified by visual inspection of the checker pattern showing through transparent areas (and not through the model body).

## Files

```
.
├── .gitignore                       # excludes built rbxmx artifacts
├── CLAUDE.md                        # this file
├── build.cmd                        # Windows build + install
├── build.sh                         # macOS/Linux build + install
├── default.project.json             # Rojo project (single-file plugin)
├── rokit.toml                       # pins Rojo 7.6.1
└── src/
    └── PixelForge.server.luau       # entire plugin source (~1700 lines)
```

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
- One file by design — kept simple so the whole plugin can be read top-to-bottom.
