---
name: pixelforge-icons
description: Make game icons from Roblox models with PixelForge in Roblox Studio. Find the models, compare camera angles and effects on contact sheets, capture a consistent set, review and fix weak icons, save or upload them to Roblox, then wire the image ids into the game. Use when the user wants icons, thumbnails or images of their Roblox models, pets, items, tools or characters.
---

# Making icons with PixelForge

PixelForge is a Roblox Studio plugin that captures models as transparent PNG
icons. Its MCP tools (`status`, `find`, `capture`, `edit`, `view`, `shots`,
`presets`, `publish`, `library`, `preview_ui`, `select`, `wait`) run inside the
user's open Studio place. Shell-only agents can call the same tools with
`npx @rippersgames/pixelforge-uploader call <tool> '<json>'` (images come back
as PNG file paths to open).

You can see every capture: results come back as labelled contact sheets. Use
your eyes. The point is icons a UI artist would sign off on, not just files.

## Before you start

1. Call `status`. If Studio is not connected, tell the user exactly this: open
   the place in Roblox Studio, click **Agent** on the PixelForge toolbar, turn
   on **Let AI agents use PixelForge**, and keep the PixelForge Uploader running
   (`npx @rippersgames/pixelforge-uploader`, or let this AI tool start it).
2. Note what `status` says needs approval. Uploads and preset changes usually
   wait for the user to click Allow in Studio or the Uploader window. Say what
   you are waiting for; never retry a denied call, ask instead.

## The loop

1. **Find the models.** `find` with a name fragment ("pet", "sword"), or
   `under` a folder the user named. `containers` shows which folders hold
   them. If several folders could be "the pets", or nothing matches, ask the
   user. Confirm the set when it is large ("24 models in
   ReplicatedStorage/Pets, all of them?"). `select` shows the user what you mean.
2. **Explore on one model.** Pick a typical one (plus an outlier later: the
   tallest, flattest or oddest). `capture` it once with 6-9 `variants` and
   compare the sheet. A good first grid:
   - yaw 145 / 180 / 215 (three-quarter left, front, three-quarter right)
   - pitch 10 and 25, fov 30-40, fitPadding 4-8, size 512x512
   - try `studioLightEnabled` for flat-lit scenes, `pose` for rigs (`find`
     lists each rig's poses).
3. **Refine the look without recapturing.** `edit` the best shots with
   effects (outline, drop shadow, glow, a style like Cel shade), compare again.
   `view` with `background: "dark"` or `"light"` shows how an icon reads on the
   game's UI. Check small sizes with `view {size: 64}`.
4. **Lock it in.** Offer to save the winner with `presets save` (`fromShot`),
   named for the set ("Pet icons"), so the user can reuse it in Studio and
   Batch Export. Ask before overwriting an existing preset.
5. **Capture everything** with that preset (at most 60 shots per call; split
   bigger sets). Long calls answer `{pending, job}`: call `wait` with the job.
6. **Review every sheet like an art director** (checklist below). Fix weak
   icons individually: capture just those targets again with adjusted
   settings (a pet facing away needs a different yaw; one touching the edges
   needs more fitPadding), or `edit` them. `shots discard` the rejects.
7. **Show them in context** (optional): if the game has a shop or inventory
   UI, `preview_ui` with its ImageLabels or grid fills it with the icons so the
   user can judge them in Studio. Call `preview_ui {stop: true}` afterwards.
8. **Publish.** If the user did not say, ask whether to save PNGs, upload to
   Roblox, or both. `publish` with a `folder` named for the set. Names come
   from the models (rename with `names` if the game uses different keys).
9. **Wire the ids into the game.** `publish` returns `ids` and a Luau table.
   Find where the game defines these items (a config ModuleScript in the
   user's Rojo/git project, attributes, a pets table) and add the image ids
   there, matching names exactly. Prefer editing the project's source files;
   in a Studio-only project use Roblox Studio's own MCP tools if available,
   otherwise give the user the table and say where it goes. Never invent ids.
   New images can look blank for a few minutes while Roblox moderates them.

## What a good icon set looks like

- The same angle, light, padding and effects across the whole set.
- The silhouette reads at 64 px; the subject fills about 80-90% of the frame.
- Nothing clipped at the edges; no stray scenery, ground or other models.
- Faces the viewer (three-quarter front usually beats dead-on front or top-down,
  unless items lie flat, like cards or plates).
- Contrasts with the UI behind it: an outline or soft drop shadow helps on busy
  backgrounds; a style (Cel shade, Pixel art) only if it matches the game.
- Consistent naming: one icon per item, named like the game names the item.

## Settings cheat sheet

Capture (needs a capture): `iconWidth`, `iconHeight` (16-4096),
`framingMode` ("Auto" recommended), `fitPadding` (0-20), `orbitYaw`,
`orbitPitch`, `orbitRoll`, `fov` (5-90), `particleMode`, `keepGlow`,
`studioLight*`, `pose {animation, at}`.

Effects (`edit`, instant): `outline*`, `shadow*`, `innerShadow*`, `glow*`,
`chromatic*`, `adjustmentsEnabled` + `hueShift`/`saturation`/`brightness`/
`contrast`, `styleMode` (Original, Silhouette, Sketch, Cel shade, Pixel art,
Halftone, Duotone) + `style*`. Colors are `[r, g, b]` 0-1 or `"#rrggbb"`.

## Good manners

- The user's models are never touched: PixelForge captures temporary copies.
  Presets, uploads and the Library are the user's data; change them only when
  the user wants that.
- Only upload what the user asked for. Upload once, then reuse ids
  (`library` finds earlier uploads).
- Shots stay in Studio's memory: discard big batches once published.
- If a call says Batch Export is running or Studio is playtesting, tell the
  user and wait for them; do not loop.
