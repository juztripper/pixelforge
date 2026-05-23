# PixelForge Uploader (local helper)

A tiny local program that uploads PixelForge icons to Roblox through Open Cloud.

## Why a separate program?

Roblox Studio plugins can't upload assets on their own: `CreateAssetAsync` is
blocked for Creator-Store installs, and `HttpService` can't reach
`apis.roblox.com`. A plugin that uploads through a *remote* proxy gets removed
for "Misusing Roblox Systems".

So PixelForge does what tools like Rojo do: the plugin talks to a small server
running on **your own machine** (`localhost`), and that server does the upload
from your own connection. Your API key lives only here, never in the plugin.

## Run it

**Option A - prebuilt app (recommended):** download the release for your OS and
run it. On first launch it asks for your Open Cloud API key and creator id, then
opens a window saying "PixelForge Uploader is running". Leave it open while you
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

## Build single-file binaries

```
cd helper
npm install      # installs pkg (dev dependency only)
npm run build    # outputs dist/ binaries: Windows x64 + macOS arm64
```

For an Intel-Mac (x64) binary you need Rosetta (`softwareupdate --install-rosetta`),
then `npm run build-mac-x64`. Intel-Mac users without a binary can just run
`node src.js`.

No runtime dependencies - plain Node `http`/`https`/`zlib`. Your API key only
ever goes from this app directly to `apis.roblox.com`.
