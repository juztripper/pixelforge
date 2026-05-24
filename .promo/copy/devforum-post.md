<!-- ============================================================
  DevForum post for PixelForge. Category: Community Resources
  (if you can't create a topic there, use Help and Feedback >
  Creations Feedback).

  HOW TO USE
  - Paste the TITLE line below into the topic title field.
  - Paste everything under "=== BODY ===" into the post editor.
  - Where you see [[ ... ]] markers, drag the matching file in.
    Discourse turns each dropped image/video into its own upload.

  MAKING THE BUTTONS CLICKABLE (the [[ BUTTON ... ]] markers):
  - Drag the badge in. Discourse inserts something like:
        ![get_creator_store|215x65](upload://abc123.png)
  - Wrap that in a link by adding [ ] and the URL, like:
        [![get_creator_store|215x65](upload://abc123.png)](https://create.roblox.com/store/asset/103129928198990/PixelForge-Icon-Tool)
  - Put both badges on the SAME line so they sit side by side.

  Delete this whole comment block before posting.

  TITLE (pick one):
  PixelForge - turn any model into a transparent PNG icon, inside Studio
  [Plugin] PixelForge - one-click transparent game icons (no Photoshop)
============================================================ -->

=== BODY ===

[[ IMAGE: dist/banner_1920x540.png ]]

**PixelForge** turns any model into a clean transparent PNG icon, right inside Studio.

No camera rig, no screenshots, no cutting out the background by hand.

[[ BUTTON: badges/get_creator_store.png -> https://create.roblox.com/store/asset/103129928198990/PixelForge-Icon-Tool ]] [[ BUTTON: badges/get_itch.png -> https://juztripper.itch.io/pixelforge ]]

[[ VIDEO: drag your demo video here ]]

## See it in action

[[ IMAGE: dist/shot_full.png ]]

## A few icons made with it

Every one of these is a transparent PNG, shown on a checker so you can see the cutout.

[[ IMAGE 1: character / mascot ]]
[[ IMAGE 2: thin parts (hair, leaves, vegetation) ]]
[[ IMAGE 3: translucent (glass, ice, wings) ]]
[[ IMAGE 4: inventory item (sword, potion) ]]
[[ IMAGE 5: larger build or vehicle ]]
[[ IMAGE 6: same icon with an outline applied ]]

## What it does

- Point it at any Model and frame it with orbit / zoom / FOV controls, plus a one-click center-camera button
- Capture a **real per-pixel alpha** cutout with no green-screen fringe, or a solid-color background instead
- Adjust hue, saturation, brightness, contrast, and add an outline
- Upload straight to Roblox without leaving Studio
- Save **Presets** so every icon in your game shares the same framing and look
- A **Library** tab to organize your uploaded icons into folders

## How the transparency works

Most tools key out a single background color and leave a colored halo on the edges. PixelForge captures the model against *two* different backdrops and solves for the transparency of every pixel. Anti-aliased edges stay crisp, which is what keeps it clean on the hard cases like glass, hair, and particles.

## Good to know

- Works on any Model in Studio edit mode.
- Terrain mesh ground stays visible during capture, so shoot above or away from terrain.
- Uploading needs a free Open Cloud key, set up once. A small companion app handles the upload and walks you through setup on first run, so no key is ever stored in Studio.

[details="Changelog"]
**v1.2.1**
- Clearer upload errors: the status bar now tells you how to fix a failed upload instead of showing a raw message.

**v1.2.0**
- Upload to Roblox: capture an icon and send it straight to your account or group.
- Uploaded icons land in the Library with the Image id ready to paste into `ImageLabel.Image`.
- Leaner plugin and faster captures with no in-Studio freeze.

**v1.0.0**
- First release: transparent and solid capture, post-capture editor (hue / saturation / brightness / contrast / outline), camera framing with saved presets, and the Library.
[/details]

## Get it

[[ BUTTON: badges/get_creator_store.png -> https://create.roblox.com/store/asset/103129928198990/PixelForge-Icon-Tool ]] [[ BUTTON: badges/get_itch.png -> https://juztripper.itch.io/pixelforge ]]

Open to feedback and feature requests. Thanks for taking a look!
