# PixelForge Uploader (local helper)

A tiny local program that uploads PixelForge icons to Roblox through Open Cloud.

## Why a separate program?

Roblox Studio plugins can't upload assets on their own: `CreateAssetAsync` is
blocked for Creator-Store installs, and `HttpService` can't reach
`apis.roblox.com`. A plugin that uploads through a *remote* proxy gets removed
for "Misusing Roblox Systems".

So instead, the plugin talks to this small app running on **your own machine**
(`localhost`), and the app does the upload from your own connection. Your API
key lives only here, never in the plugin.

## Run it

**Option A - prebuilt app (recommended):**

- **Windows:** download `PixelForgeUploader-win-x64.exe` and double-click it. If
  Windows shows a blue "protected your PC" box, click "More info" -> "Run anyway".
- **macOS:** download the `.zip` for your chip (Apple Silicon = arm64, Intel =
  x64), unzip it, and double-click **Start PixelForge Uploader**. The first time,
  macOS asks if you're sure you want to open it - click Open.

A window opens saying "PixelForge Uploader is running". On first launch it asks
for your Open Cloud API key and creator id. Leave the window open while you
upload; close it when you're done.

**Option B - from source (needs Node.js 18+):**

```
cd helper
node src.js              # first run prompts for API key + creator id
node src.js reconfigure  # change them later
```

## First-run setup

It asks for:

- **API key** - an Open Cloud key with the `asset:write` scope. Create one at
  https://create.roblox.com/dashboard/credentials (add the "asset" API, check
  `asset:write`, set IP Address to `0.0.0.0/0`).
- **Creator** - upload to your account (user) or a group, and the numeric id.

These are saved to `~/.pixelforge-uploader/config.json` (file permissions 600).
Delete that file, or run with `reconfigure`, to change them. You can also set
`PIXELFORGE_API_KEY`, `PIXELFORGE_CREATOR_TYPE`, `PIXELFORGE_CREATOR_ID` as
environment variables to skip the prompt.

## Use it

1. Start this app.
2. In Studio, capture an icon in PixelForge and hit Upload.

The plugin sends the raw pixels here; this app encodes the PNG, uploads it via
Open Cloud, and hands the Image id back to the plugin. The default port is
`34890` (override with `PIXELFORGE_PORT`).

## Build the release files

```
cd helper
npm install     # installs pkg (dev dependency only)
npm run dist    # builds the binaries AND zips the macOS launchers
```

`npm run dist` produces in `dist/`:

- `PixelForgeUploader-win-x64.exe` - ship as-is.
- `PixelForgeUploader-macOS-arm64.zip` / `-x64.zip` - each holds the binary plus
  a double-clickable "Start PixelForge Uploader.command" launcher (the launcher
  clears macOS's quarantine and runs the binary, so a bare download "just works").

The macOS x64 build needs Rosetta (`softwareupdate --install-rosetta`). Ship the
`.zip`s for macOS, not the bare binaries - macOS won't run an unsigned bare
executable on double-click.

No runtime dependencies - plain Node `http`/`https`/`zlib`. Your API key only
ever goes from this app directly to `apis.roblox.com`.
