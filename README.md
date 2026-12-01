<div align="center">

<img src=".github/assets/pixelforge-logo.png" alt="PixelForge logo: a pixel-art blue cube inside a capture frame" width="240">

# PixelForge

**Turn any Roblox model into a clean, transparent PNG icon, right inside Studio.**

[![Creator Store](https://img.shields.io/badge/Roblox-Creator%20Store-0b5fff?logo=roblox&logoColor=white)](https://create.roblox.com/store/asset/103129928198990)
[![itch.io](https://img.shields.io/badge/itch.io-PixelForge-fa5c5c?logo=itchdotio&logoColor=white)](https://juztripper.itch.io/pixelforge)
[![npm](https://img.shields.io/npm/v/@rippersgames/pixelforge-uploader?label=uploader&logo=npm)](https://www.npmjs.com/package/@rippersgames/pixelforge-uploader)
[![License: AGPL-3.0](https://img.shields.io/badge/license-AGPL--3.0-blue)](LICENSE)
[![DevForum](https://img.shields.io/badge/DevForum-thread-00a2ff)](https://devforum.roblox.com/t/pixelforge-turn-any-model-into-a-transparent-png-icon-inside-studio/4650354)

[Get it](#get-pixelforge) · [Features](#features) · [How it works](#how-it-works) · [Build from source](#build-from-source) · [Contributing](#contributing) · [Credits](#credits--attribution)

</div>

---

Pets, swords, hats, avatars, whole scenes: frame it in the viewport, press **Capture**, and get a crisp icon with a real transparent background. It keeps your lighting, colour grading and glow. Then style it, export a whole folder of models in one go, and upload straight to Roblox.

## Get PixelForge

| | |
|---|---|
| 🛒 **[Roblox Creator Store](https://create.roblox.com/store/asset/103129928198990)** | The easiest install. Updates arrive automatically. |
| 🎮 **[itch.io](https://juztripper.itch.io/pixelforge)** | For buyers who can't pay on the Creator Store. Includes the **Direct upload** edition. |
| 🛠️ **Build it yourself** | Free, from this repo. See [Build from source](#build-from-source). |

Buying a copy is how PixelForge stays maintained. If it saves you time, it's the best way to support it. ❤️

## Features

**📸 Capture**
- **True transparency.** A white/black matte solves real per-pixel alpha, so soft edges, hair and glass come out clean instead of with a coloured halo.
- **Your look, kept.** Atmosphere, colour grading, Bloom, tonemapping and lights stay in the final colours, so the icon matches what you see.
- **Viewport-first framing.** A resizable capture frame, Auto Fit, orbit, pan and zoom gestures, and Front, ¾, Top and Tilt views. Output from 16 to 4096 px.
- **Model or Whole view.** Cut out a single model, or shoot the scene as it is for thumbnails.
- **Posing.** Pick an animation and scrub to the exact frame before you capture.

**🎨 Edit**
- A filmstrip of every shot in the session, with a live preview on checker, dark and light backgrounds.
- Effects: hue, saturation and contrast, outline, inner shadow, outer glow, drop shadow and chromatic aberration.
- Styles: Silhouette, Sketch, Cel shade, Pixel art, Halftone and Duotone. Sizes are relative, so a style looks the same at 16 px and at 4096 px.
- **Preview in my UI.** Drop the icon into your game's real ImageLabels before you upload.

**📦 Scale up**
- **Batch Export.** Queue a folder of models and get one consistent icon each. Review them, keep the good ones, then save and/or upload.
- **Capture Workflows.** Colour, material and visibility variants such as `Sword_Red`, `Sword_Gold` and `Sword_Blue` from a single setup, with plain-English steps.
- **Presets** for model and scene setups, plus a **Library** that tracks every icon you upload, with folders, search and copyable IDs.
- A ready-to-paste `return { ["Name"] = "rbxassetid://…" }` table after every batch upload.

**🤖 AI agents (MCP)**
- Claude Code, Cursor, Codex or any MCP client can find your models, compare angles on contact sheets, capture a consistent set, fix weak icons and hand you the IDs.
- You decide what an agent may do. Every action is **Allow**, **Ask** or **Block**, and Studio is always handed back exactly as you left it.

## How it works

```
 Roblox Studio                          your computer                     Roblox
┌──────────────────────┐  raw pixels   ┌─────────────────────────┐  Open Cloud  ┌──────────┐
│ PixelForge plugin    │ ────────────► │ PixelForge Uploader     │ ───────────► │ Image id │
│ capture · edit ·     │   localhost   │ (npx, zero dependencies)│  your API key└──────────┘
│ batch · library      │ ◄──────────── │ PNG encode · save · MCP │
└──────────────────────┘   results     └─────────────────────────┘
                                                   ▲
                                                   │ MCP / CLI
                                          Claude Code · Cursor · Codex
```

- **Capture.** PixelForge isolates the model and paints the background with fog placed just behind it, so the background never lights the subject. It then takes four screenshots: graded colour, a graded clean plate, and a linear black/white matte pair. Alpha comes from the matte pair ([triangulation matting](https://dl.acm.org/doi/10.1145/237170.237263), Smith & Blinn 1996), and colour comes from your real lighting. Everything it touches in your place is restored afterwards. If Studio crashes mid-capture, it heals itself on the next load.
- **Upload.** Creator Store plugins may not call Roblox web APIs or remote servers, so the plugin talks only to `localhost`. The **[Uploader](helper/)** runs on your machine, holds your Open Cloud key (the plugin never sees it), encodes the PNG and uploads it as an `Image` asset. Saving PNGs needs no key at all.

```bash
npx @rippersgames/pixelforge-uploader          # dashboard + local server
npx @rippersgames/pixelforge-uploader setup    # connect Claude Code / Cursor / Codex
```

## Repository layout

| Path | What's inside |
|---|---|
| [`src/`](src) | The Studio plugin (Luau). `init.server.luau` owns state and lifecycle; every other file is a module. |
| [`itch/`](itch) | Extra module for the itch.io edition (Direct upload through `CreateAssetAsync`). |
| [`helper/`](helper) | The PixelForge Uploader: dependency-free Node.js server, dashboard, MCP server and agent playbook. |
| [`tests/`](tests) | Luau specs for the pure modules (pixel maths, framing, presets, styles, posing, agent tools). |
| [`testlab/`](testlab) | Generator for a Studio test place, with one station per feature and the manual test plan. |
| [`proxy/`](proxy) | The retired Cloudflare Worker upload proxy, kept for history. |
| [`AGENTS.md`](AGENTS.md) | The full engineering notes: architecture, capture pipeline, Roblox API gotchas. Start here before changing anything. |

## Build from source

Requirements: [Rokit](https://github.com/rojo-rbx/rokit) (it installs the pinned [Rojo](https://rojo.space)), plus Node.js 18+ for the Uploader.

```bash
rokit install          # once
./build.sh             # macOS / Linux   (Windows: build.cmd)
./build.sh itch        # itch.io edition with Direct upload
```

The build produces `PixelForge.rbxmx` and copies it into your Studio plugins folder. Restart Studio and PixelForge appears in the **Plugins** tab.

**Tests**

```bash
cd helper && npm test          # Uploader: protocol, PNG, batch, agents, setup
luau tests/*.spec.luau         # plugin maths and logic (needs the Luau CLI)
```

For the things only eyes can check, build the Test Lab place: `node testlab/build-testlab.js && rojo build testlab/testlab.project.json -o PixelForge-TestLab.rbxlx`.

## Contributing

Issues and pull requests are welcome: bug reports with a screenshot, capture edge cases, new styles, Uploader improvements.

Before you open a PR, please read **[AGENTS.md](AGENTS.md)**, especially *"what the store scanner forbids."* The Creator Store disables a plugin that ships any of these, and PixelForge has lost versions to them before:

- runtime mesh building (`CreateMeshPartAsync`, `CreateEditableMesh`)
- remote code or assets (`loadstring`, `require(id)`, `InsertService:LoadAsset`, …) or any HTTP that isn't `localhost`
- minified or obfuscated source

`build.sh` refuses store builds that contain these, so run it before you push. Code style: tabs, short *why* comments, and modules as leaves with state kept in `init.server.luau`. It's fine to use AI coding agents here; `AGENTS.md` is written for them too.

## Support

- 💬 Discord DM: **@juztripper**
- 🧵 [DevForum thread](https://devforum.roblox.com/t/pixelforge-turn-any-model-into-a-transparent-png-icon-inside-studio/4650354)
- 🐛 [Open an issue](../../issues)

## Credits & attribution

- **Icons:** the interface glyphs in PixelForge (the IDs listed in [`src/Icons.luau`](src/Icons.luau)) are **icons by [Flaticon](https://www.flaticon.com)**, used under the Flaticon license with attribution. They are **not** covered by this repository's license. If you reuse them, follow [Flaticon's terms](https://www.flaticon.com/legal). The plugin also credits Flaticon in its About dialog; please keep that credit in forks.
- **Matting technique:** Alvy Ray Smith & James F. Blinn, *Blue Screen Matting*, SIGGRAPH 1996.
- **Tooling:** [Rojo](https://rojo.space) and [Rokit](https://github.com/rojo-rbx/rokit).
- The PixelForge name and logo belong to Ripper's Games. Roblox is a trademark of Roblox Corporation. PixelForge is an independent project and isn't affiliated with or endorsed by Roblox.

## License

- **Plugin and everything else** in this repository: [GNU AGPL-3.0](LICENSE). You may use, study, change and share it. If you distribute a modified version or run it as a service, you must publish your source under the same license.
- **Uploader** ([`helper/`](helper)): [MIT](helper/LICENSE), the same as the npm package has always been.
- **Flaticon icons:** the Flaticon license (see above).

<div align="center">

Made with 🧊 by <a href="https://rippersgames.com">Ripper's Games</a>

</div>
