# PixelForge Uploader

A tiny local program that uploads [PixelForge](https://create.roblox.com) icons
to Roblox through Open Cloud.

## Why a separate program?

Roblox Studio plugins can't upload assets on their own: `CreateAssetAsync` is
blocked for Creator-Store installs, and `HttpService` can't reach
`apis.roblox.com`. A plugin that uploads through a *remote* server gets removed
for "Misusing Roblox Systems".

So the plugin talks to this small program running on **your own machine**
(`localhost`), and it does the upload from your own connection. Your API key
lives only here, never in the plugin.

## Run it

Needs [Node.js](https://nodejs.org) 18+ (one-time install). Then, in a terminal:

```
npx pixelforge-uploader
```

The first time, it asks for your Open Cloud API key and creator id, then prints
"PixelForge Uploader is running". Leave it open while you upload; close the
window when you're done. Same command on Windows and macOS.

## First-run setup

It asks for:

- **API key** - an Open Cloud key with the `asset:write` scope. Create one at
  https://create.roblox.com/dashboard/credentials (add the "asset" API, check
  `asset:write`, set IP Address to `0.0.0.0/0`).
- **Creator** - upload to your account (user) or a group, and the numeric id.

These are saved to `~/.pixelforge-uploader/config.json` (permissions 600). To
change them later run `npx pixelforge-uploader reconfigure`, or set the env vars
`PIXELFORGE_API_KEY`, `PIXELFORGE_CREATOR_TYPE`, `PIXELFORGE_CREATOR_ID`.

## Use it

1. Start it (`npx pixelforge-uploader`).
2. In Studio, capture an icon in PixelForge and hit Upload.

The plugin sends the raw pixels here; this app encodes the PNG, uploads it via
Open Cloud, and hands the Image id back to the plugin. Default port `34890`
(override with `PIXELFORGE_PORT`).

No dependencies - plain Node `http`/`https`/`zlib`. Your API key only ever goes
from this app directly to `apis.roblox.com`.
