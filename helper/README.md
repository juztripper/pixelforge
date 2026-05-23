# PixelForge Uploader (local helper)

A tiny local program that uploads PixelForge icons to Roblox through Open Cloud.

## Why a separate program?

Roblox Studio plugins can't upload assets on their own: `CreateAssetAsync` is
blocked for Creator-Store installs, and `HttpService` can't reach
`apis.roblox.com`. A plugin that uploads through a *remote* proxy gets removed
for "Misusing Roblox Systems".

So PixelForge does what tools like Rojo do: the plugin talks to a small server
running on **your own machine** (`localhost`), and that server does the upload
from your own connection. Nothing is sent to anyone else's server.

## Run it

**Option A - download the prebuilt app (recommended):** grab the release for
your OS, then double-click it. A window opens that says "PixelForge Uploader is
running". Leave it open while you upload, then close it when you're done.

**Option B - run from source (needs Node.js 18+):**

```
cd helper
node src.js
```

You should see:

```
PixelForge Uploader is running.
Listening on http://localhost:34890
```

## Use it

1. Start this app (it listens on `localhost:34890`).
2. In Studio, open PixelForge -> Upload settings, paste your Open Cloud API key
   (scope `asset:write`) and your user/group id, and capture + Upload as usual.
3. The plugin sends the finished PNG here; this app uploads it and hands the
   Image id back to the plugin.

The default port is `34890`. To change it, set `PIXELFORGE_PORT` (or pass it as
the first argument) and set the same port in the plugin's Upload settings:

```
PIXELFORGE_PORT=40000 node src.js
```

## Build single-file binaries

```
cd helper
npm install      # installs pkg (dev dependency only)
npm run build    # outputs dist/ binaries: Windows x64 + macOS arm64
```

For an Intel-Mac (x64) binary you need Rosetta (`softwareupdate --install-rosetta`),
then `npm run build-mac-x64`. Intel-Mac users without a binary can just run
`node src.js`.

The app has **no runtime dependencies** - it's plain Node `http`/`https`. Your
API key is only ever sent from this app directly to `apis.roblox.com`.
