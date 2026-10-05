# PixelForge Uploader

![npm version](https://img.shields.io/npm/v/@rippersgames/pixelforge-uploader.svg)
![node](https://img.shields.io/node/v/@rippersgames/pixelforge-uploader.svg)
![license](https://img.shields.io/npm/l/@rippersgames/pixelforge-uploader.svg)
![dependencies](https://img.shields.io/badge/dependencies-none-brightgreen.svg)

The companion uploader for the **PixelForge** Roblox Studio plugin. It takes the
icons you capture in Studio and either uploads them to Roblox (via Open Cloud)
or saves them as transparent PNG files on your computer. It also lets AI tools
(Claude Code, Cursor, Codex, any MCP client) use PixelForge for you.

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
- **It's a few readable files.** `src.js` plus a small `lib/` folder of
  commented plain JavaScript ship right inside this package. Open them and
  read them, it's all there.
- **Your API key stays yours.** It's saved locally at
  `~/.pixelforge-uploader/config.json` (file permissions `600`) and is only ever
  sent straight to Roblox's official Open Cloud endpoint (`apis.roblox.com`) to
  do your uploads. It is never sent anywhere else.
- **No analytics, no telemetry, no background service.** Nothing phones home.
  When you close the window, it stops.
- **AI agents only get what you allow.** They talk to it on `localhost` too,
  never see your API key, and every action category can be set to Allow, Ask
  or Block (see below).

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

In a terminal it shows a small app with three views: **Home**, **AI agents**
and **Settings**. Switch with ←→ or Tab (or click the view's name). In each
view, ↑↓ moves the highlighted bar and **Enter** picks it, or just click a
row (rows light up as you point at them, and the bottom line explains the
one under the mouse). When something needs a choice (an agent asking to upload, a permission,
setting up an AI tool) a box opens with the options listed. The line at the
bottom explains whatever is highlighted. `q` quits and leaves your terminal as
it was.

- **Home**: whether it's running, where icons upload and save, whether Studio
  is connected, what an AI agent is doing, Batch Export progress, and recent
  activity.
- **AI agents**: connected tools, what agents may do (below), and one row per
  AI tool to connect it (you see exactly what changes before confirming).
- **Settings**: your API key, creator (account or group), save folder (opens
  a folder picker), a key test, and whether mouse clicks are on (turn them off
  to select text with a plain drag).

Every upload in the activity list shows how long Roblox took (for example
`Uploaded Sword · 2.1s`), and the Session line shows the average. If those
numbers climb, the slowdown is on Roblox's side, not your machine.

During a Batch Export, Home shows a progress bar. Uploads run up to three at a
time and automatically slow down if Roblox rate-limits, so one failed icon
never stops the rest of the batch.

---

## AI agents

Let your AI tool find your models, compare angles and effects on contact
sheets, capture a consistent set, fix the weak icons, save or upload them, and
wire the image ids into your game.

1. **Connect your AI tool** (once):
   Run `npx @rippersgames/pixelforge-uploader setup`. It lists **Claude Code,
   Cursor and Codex** (and whether each is on your computer); type the numbers
   of the ones you want. For each, it adds PixelForge's MCP server and its
   icon-making skill (your other servers and settings are kept; running it
   again changes nothing), then prints exactly what to do next in that tool.
   The Uploader window's AI agents view does the same, one tool at a time.

   | Tool | Then, in the tool |
   | --- | --- |
   | Claude Code | Restart it, type `/mcp`: `pixelforge` should say connected. |
   | Cursor | Restart it, open Settings > Tools & MCP: `pixelforge` should have a green dot (switch it on if not). Use the Agent chat. |
   | Codex | Restart it (reload the window in the IDE extension), type `/mcp`: `pixelforge` should be listed. |

   Scripts can name the tools: `setup claude cursor`. Another MCP tool, or
   prefer doing it yourself? `setup --print` (or `setup --print cursor`) shows
   every step by hand, and `skill` prints the playbook.
2. **In Roblox Studio:** click **Agent** on the PixelForge toolbar and turn on
   *Let AI agents use PixelForge*.
3. Ask, for example: *"Make shop icons for every pet in ReplicatedStorage/Pets,
   check them, upload them and add the ids to my pets config."*

Agents can use everything you can: Capture Workflows (run, preview, save
them, or make color and material versions on the fly), Whole view scene shots
and saved views, posing, every effect and style, presets, Preview in my UI,
the Library, and your PixelForge Studio filmstrip (they can pick up shots you
captured, or hand theirs over for you to fine-tune by hand).

Your AI tool starts the Uploader by itself when it needs it (no window). If you
also want the dashboard, start it first with the usual command.

**What agents may do.** Each category is Allow, Ask or Block; change them in
the AI agents view here or in Studio's Agent panel (they stay in sync):

| Category | Default | Covers |
| --- | --- | --- |
| Look around | Allow | Explorer search, presets, Library, previews |
| Capture & edit icons | Allow | Camera, temporary copies, effects, UI preview |
| Save PNGs | Allow | Files in your save folder |
| Change presets & workflows | Ask | Saving or deleting presets, saved views and Capture Workflows |
| Organize the Library | Ask | Renaming, moving or removing Library entries (images stay on Roblox) |
| Upload to Roblox | Ask | Creating Image assets on your account |

"Ask" shows a prompt in Studio and here: **Allow once**, **Allow this
session** (until you close Studio, turn agents off, or close the Uploader), or
**Deny**. **Stop agent work** cancels whatever is queued or running. Agents
capture temporary copies of your models, so your models are never moved or
edited.

**For scripts and shell-based agents** the same tools are a CLI:

```
npx @rippersgames/pixelforge-uploader tools               # list them
npx @rippersgames/pixelforge-uploader call find '{"query":"pet"}'
npx @rippersgames/pixelforge-uploader call capture '{"targets":["ReplicatedStorage/Pets/Doggy"]}'
```

Results print as JSON; previews are written as PNG files and their paths
printed. `call` needs a running Uploader (`... serve` runs one without the
dashboard).

---

## Saving PNGs

"Save PNG" in the plugin writes a transparent PNG straight to a folder, with no
API key and no upload. Files go to `~/Pictures/PixelForge` by default; change
the folder from Settings. Batch Export drops each batch in its own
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
- `npx @rippersgames/pixelforge-uploader serve` runs without the dashboard
  (logs only); `help` lists every command.
- Environment variables (handy for scripts, these skip the dashboard):
  `PIXELFORGE_API_KEY`, `PIXELFORGE_CREATOR_TYPE` (`user` / `group`),
  `PIXELFORGE_CREATOR_ID`, `PIXELFORGE_SAVE_DIR`, `PIXELFORGE_PORT`
  (default `34890`), `PIXELFORGE_NO_MOUSE` (keyboard-only dashboard).

Contributors can run the dependency-free test suite with `npm test` from the
`helper` directory.

---

## Need help?

- **X / Twitter:** <https://x.com/juztripper>
- **Email:** juztripper@hotmail.com

Made for [PixelForge - Icon Tool](https://create.roblox.com).
