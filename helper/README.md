# PixelForge Uploader

![npm version](https://img.shields.io/npm/v/@rippersgames/pixelforge-uploader.svg)
![node](https://img.shields.io/node/v/@rippersgames/pixelforge-uploader.svg)
![license](https://img.shields.io/npm/l/@rippersgames/pixelforge-uploader.svg)
![dependencies](https://img.shields.io/badge/dependencies-none-brightgreen.svg)

The companion uploader for the **PixelForge** Roblox Studio plugin. It takes the
icons you capture in Studio and either uploads them to Roblox (via Open Cloud)
or saves them as transparent PNG files on your computer.

It runs on your own machine, with one command:

```
npx @rippersgames/pixelforge-uploader
```

> **Moved:** this package used to be published as `pixelforge-uploader`. That
> package still works but no longer receives updates. Switching is just the new
> command above: your saved API key, creator and save folder carry over.

That's it. No install, no account, no sign-up. Same command on Windows and macOS.

---

## Is it safe to run?

Short answer: yes. Here is exactly why, so you don't have to take my word for it.

- **It runs only on your computer.** It opens a tiny local web server on
  `localhost` (`127.0.0.1:34890`) that the Studio plugin talks to. It is not
  reachable from the internet.
- **Zero dependencies.** It's plain Node.js (`http` / `https` / `zlib`). There
  is no `node_modules` tree to vet, nothing else gets downloaded.
- **It's one readable runtime file.** The whole program is a single commented
  `src.js` shipped right inside this package. Open it and read it, it's all there.
- **Your API key stays yours.** It's saved locally at
  `~/.pixelforge-uploader/config.json` (file permissions `600`) and is only ever
  sent straight to Roblox's official Open Cloud endpoint (`apis.roblox.com`) to
  do your uploads. It is never sent anywhere else.
- **No analytics, no telemetry, no background service.** Nothing phones home.
  When you close the window, it stops.

---

## What it does

```
Studio (PixelForge plugin)  ──raw pixels over localhost──►  this uploader
                                                              │
                                          ┌───────────────────┴───────────────────┐
                                          ▼                                        ▼
                                  Upload to Roblox                          Save a PNG file
                              (Open Cloud, your key)                      (no key needed)
```

The plugin can't upload images by itself (Roblox blocks that for Studio
plugins), so it hands the finished pixels to this little helper, which encodes
the PNG and does the upload from your own connection. Your key lives here, never
in the plugin.

It also powers PixelForge's **Batch Export**, capturing a whole folder of models
and saving / uploading them in one go.

---

## Quick start

1. Install [Node.js](https://nodejs.org) 18 or newer (one time, free).
2. In a terminal, run `npx @rippersgames/pixelforge-uploader`.
3. Follow the short first-run setup (or skip it to just save PNGs).
4. Leave the window open, then capture and upload from PixelForge in Studio.

Just want to **save PNGs** and not upload? Answer "n" when it asks about
uploading. Saving needs no API key. You can turn on uploading later from the
menu.

---

## First-run setup

A guided wizard asks for two things:

- **An Open Cloud API key** with the `asset:write` scope. Create one (free) at
  <https://create.roblox.com/dashboard/credentials>: add the **Assets** API,
  tick `asset:write`, and set the IP address to `0.0.0.0/0`.
- **Where to upload**: your account, or a group, plus its numeric id.

These are saved locally to `~/.pixelforge-uploader/config.json`. You only do
this once.

---

## The dashboard

While it runs in a terminal, it shows a clean status screen: whether it's
running, where icons upload, where PNGs save, and your recent activity. A short
numbered menu lets you change things without restarting; press the number:

When uploading is set up:

| Key | Action |
| --- | --- |
| `1` | Change your API key |
| `2` | Switch between your account and a group |
| `3` | Change the folder where PNGs are saved (opens a folder picker) |
| `4` | Test your API key (a safe check, uploads nothing) |
| `o` | Open the current PNG save folder |
| `q` | Quit |

In save-only mode the menu is just `1` set up uploading, `2` change the save
folder, `o` open the save folder, and `q` quit.

Every upload in the recent-activity list shows how long Roblox took (for
example `Uploaded Sword · 2.1s`), and the Session line shows the average. If
those numbers climb, the slowdown is on Roblox's side, not your machine.

During a Batch Export the dashboard switches to a progress bar. Uploads run up
to three at a time and automatically slow down if Roblox rate-limits, so one
failed icon never stops the rest of the batch.

---

## Saving PNGs

"Save PNG" in the plugin writes a transparent PNG straight to a folder, with no
API key and no upload. Files go to `~/Pictures/PixelForge` by default; change
the folder from menu option `3`. Batch Export drops each batch in its own
subfolder. Saving does not open a new Explorer or Finder window, so it will not
interrupt your workflow when the destination folder is already open.

The Uploader accepts PixelForge's supported 1–4096 px image sizes and rejects
malformed or unexpectedly large requests instead of consuming unbounded memory.

---

## Keeping it current

PixelForge checks the Uploader protocol when it connects. If the installed
helper is incompatible, close it and run `npx @rippersgames/pixelforge-uploader@latest` once.
The dashboard shows both the package version and protocol version.

---

## Options for power users

- `npx @rippersgames/pixelforge-uploader reconfigure` re-runs the setup wizard.
- Environment variables (handy for scripts, these skip the dashboard):
  `PIXELFORGE_API_KEY`, `PIXELFORGE_CREATOR_TYPE` (`user` / `group`),
  `PIXELFORGE_CREATOR_ID`, `PIXELFORGE_SAVE_DIR`, `PIXELFORGE_PORT`
  (default `34890`).

Contributors can run the dependency-free test suite with `npm test` from the
`helper` directory.

---

## Need help?

- **X / Twitter:** <https://x.com/juztripper>
- **Email:** juztripper@hotmail.com

Made for [PixelForge - Icon Tool](https://create.roblox.com).
