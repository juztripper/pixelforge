# PixelForge Uploader

A tiny local program that uploads [PixelForge](https://create.roblox.com) icons
to Roblox through Open Cloud, or saves them as PNG files on your computer.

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

The first time, it walks you through a short setup (your API key and where to
upload), then shows a small status screen. Leave it open while you upload; close
the window when you're done. Same command on Windows and macOS.

If you only want to **save PNGs** and not upload, answer "n" when it asks to set
up uploading. Saving works with no API key; you can add uploading later by
pressing `k` in the window.

## First-run setup

A guided wizard asks for:

- **API key** - an Open Cloud key with the `asset:write` scope. Create one at
  https://create.roblox.com/dashboard/credentials (add the "asset" API, check
  `asset:write`, set IP Address to `0.0.0.0/0`).
- **Creator** - upload to your account (user) or a group, and the numeric id.

These are saved to `~/.pixelforge-uploader/config.json` (permissions 600).

## The status screen

While it's running it shows whether it's connected, where icons upload, where
PNGs are saved, and your recent activity. There's a short numbered menu: press
the number to do that thing, no restart needed. When uploading is set up:

- `1` - change your API key
- `2` - switch between your account and a group
- `3` - change the folder where "Save PNG" writes files (opens a folder chooser)
- `4` - test your API key (a quick check that doesn't upload anything)
- `q` - quit

If you skipped uploading (save-only), the menu is just `1` set up uploading,
`2` change the save folder, and `q` quit.

You can also re-run setup with `npx pixelforge-uploader reconfigure`, or set the
env vars `PIXELFORGE_API_KEY`, `PIXELFORGE_CREATOR_TYPE`, `PIXELFORGE_CREATOR_ID`
(handy for scripts; this skips the status screen).

## Use it

1. Start it (`npx pixelforge-uploader`).
2. In Studio, capture an icon in PixelForge and hit Upload, or Save PNG to disk.

The plugin sends the raw pixels here; this server encodes the PNG, uploads it via
Open Cloud, and hands the Image id back to the plugin. Default port `34890`
(override with `PIXELFORGE_PORT`).

**Save PNG to disk** writes the encoded PNG to a folder instead of uploading
(no API key needed for this part). Files go to `~/Pictures/PixelForge` by
default; press `f` to change the folder, or set `PIXELFORGE_SAVE_DIR`.

No dependencies - plain Node `http`/`https`/`zlib`. Your API key only ever goes
from this server directly to `apis.roblox.com`.
