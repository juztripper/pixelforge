--[[
PIXELFORGE 2.7.0 · TEST LAB
===========================
Every station in Workspace has a sign. The lighting is deliberately "hostile"
(Future lighting + Bloom + SunRays + Atmosphere + ColorCorrection): it is what
caused the halo / grain / Neon reports, so if icons are clean here they are
clean everywhere.

SETUP (once)
  [ ] Plugins > Manage Plugins: disable the Creator Store copy of PixelForge.
  [ ] Start the Uploader from the repo: node helper/src.js
        (Windows without Node: $env:ELECTRON_RUN_AS_NODE=1; & "$env:LOCALAPPDATA\Programs\Microsoft VS Code\Code.exe" helper\src.js)
  [ ] Click the PixelForge Capture button. "What's new" should show once.

1 · BLOOM HALO  (1_WhiteBike_Bloom)
  [ ] Capture (Keep glow & bloom OFF, default): no white halo around the bike.
  [ ] ⚙ > Keep glow & bloom ON, capture: soft glow only right around the bike.
  [ ] Preview backdrop Dark / Light: edges clean on both.

2 · NEON OUTLINE  (2_NeonPet)
  [ ] Capture, Effects > Outline ON: outline hugs the dark body, not a glow cloud.
  [ ] With Keep glow ON: glow visible, outline still hugs the body.

3 · GRAIN  (3_CardboardBox)
  [ ] Capture, preview on Dark: background 100% clean (no speckles).

4 · SILHOUETTE FIT  (4_Rifle_SilhouetteFit)
  [ ] Auto Fit ON, ⚙ Roll 35: capture -> icon centred & tight, viewport snaps to match.
  [ ] Capture again unchanged: same framing, faster.
  [ ] Fit padding 10%: margin appears, still centred.
  [ ] Size 1024 with a small frame: one automatic re-shoot, result sharp.
  [ ] Auto Fit OFF: result exactly matches the frame (nothing moves).

5 · VFX  (5_Torch_VFX)
  [ ] Particles As authored / Hidden behave; Keep glow ON keeps fire glow soft.

STYLES  (any captured shot)
  [ ] Effects > Style: each style shows only its own controls; preview live.
  [ ] Picking each style looks clearly different at once: solid navy
      Silhouette, ink-on-paper Sketch, 3-band Cel shade, chunky Pixel art,
      visible Halftone dots, blue Duotone.
  [ ] Sketch: Detail / Line width; Keep model colors OFF = paper look.
  [ ] Pixel art: hard edges, Pixel size works. Halftone: Dot color only when
      Use model colors is OFF.
  [ ] Tune Pixel size, switch to Original and back: the tuned size stays.
      Switch to Halftone: dot size keeps it; Sketch line width does not.
  [ ] Sizes show as % of the icon: the same preset at 256 and 1024 looks the
      same, just sharper. A 2.5.0 style preset still looks as it did.
  [ ] Save PNG matches the preview. Save preset with a style, apply elsewhere.

KEEP EFFECTS INSIDE  (any shot framed edge to edge)
  [ ] Outline 12 + Glow 24 + Drop shadow: nothing clips; toggle OFF = clips.

PREVIEW IN MY UI  (StarterGui > GameHUD)
  [ ] Select Hotbar > Slot1 > Icon, Studio dock > Preview in my UI: icon in the
      hotbar; sliders update it live; switching filmstrip shots changes it.
  [ ] Select the whole Shop > Items frame: binds the 12 ItemIcons (NOT the faint
      CardBackground), in reading order.
  [ ] Stop / close capture / Start over: the PixelForge logo placeholder returns.
  [ ] Bind, save place, close & reopen Studio: placeholders restored.

6 · BATCH EXPORT  (select the 6_BatchQueue folder)
  [ ] Preset with Auto Fit + Outline, capture all 12.
  [ ] Review: thumbnails keep aspect + effects. Select Shop > Items, Preview in
      my UI: kept icons fill cards in order; skipping a card shifts them.
  [ ] An icon's ⚙: live result, change Style, Use preset effects, Apply to all
      icons, Back -> all thumbnails updated. Reframe + Recapture keeps effects.
  [ ] Export "Both": rows finish in groups of 3; Uploader shows "· 2.1s" timings;
      ID table + Library folder correct; PNGs in a subfolder named after export.
  [ ] Cancel mid-export: finished rows stay Complete.
  [ ] With an AI/MCP plugin enabled: export still succeeds.

7 · EDGE CASES  (select 7_EdgeCases)
  [ ] Batch both: the very long name exports (shortened), tiny gem stays sharp.

HELP / UPLOADER / SAVE FOLDER
  [ ] Studio dock ⋯ > Help & quick fixes > Run checks: 5/5 reachable; close the
      Uploader and re-run: "not reachable".
  [ ] Upload settings dialog > Trouble? opens Help; its Uploader setup button works.
  [ ] Name & save folder = "Weapons", Save PNG -> lands in <save folder>\Weapons;
      restart Studio, still remembered.

EDIT MODE  (new after first test round)
  [ ] Capture something: PixelForge Studio opens and the capture frame/dim
      disappears; the viewport and GameHUD are fully visible.
  [ ] Studio header "Capture" (or the toolbar button) -> dock closes, capture
      frame returns with the same framing. Closing the dock with X does the same.
  [ ] Pick UI elements in Explorer while editing, go back to capture: framing
      of the model is restored, no unwanted refit.

BATCH KEEPS ITS WORK  (new after first test round)
  [ ] In Batch review, Preview in my UI on the shop, then close Batch Export:
      shop placeholders come back immediately.
  [ ] Reopen Batch Export: same review, same keep/skip + per-icon effects.
  [ ] Close while an icon's ⚙ Adjust is open: reopen shows the review, no
      leftover clone/camera in the viewport.
  [ ] Close after exporting, reopen: the Done report + ID table are still there;
      "New export" starts fresh.

POSING  (any R15 rig with Animation objects inside, e.g. the demo Avatar
          with its Emotes folder; no rig here, add one with
          Players:CreateHumanoidModelFromDescription)
  [ ] Auto Fit ON, select the rig: a Pose strip appears above the bar
      (no ⚙ needed); select a plain model: it disappears.
  [ ] Pose > Wave: rig visibly holds mid-wave in the viewport, frame refits.
  [ ] Scrub / ‹ ▸ / Play then Pause: the rig follows; time reads "x / y s".
  [ ] Capture: the icon shows exactly the held frame (no ghosting), and the
      rig still holds it afterwards.
  [ ] Deselect, Start over, Pose strip ✕, closing capture: rest pose returns.
  [ ] Anchor the whole rig, pose, clear: parts end exactly where they were.
  [ ] Narrow the viewport: the strip's scrubber shortens, nothing overflows.

AI AGENTS  (Uploader 2.7+; AI tools set up with
           npx @rippersgames/pixelforge-uploader setup)
  [ ] setup lists Claude Code / Cursor / Codex with found status; pick one
      number: ONLY that tool changes, its next steps print, and following them
      shows "pixelforge" connected in the tool. Running it again says already
      connected. The Uploader window's AI agents view does the same per tool.
  [ ] Toolbar > Agent: the dock opens; turn on "Let AI agents use PixelForge"
      with the Uploader closed: pill "Uploader not running"; start it: the
      pill turns "Connected" and the dashboard's Studio line goes green.
  [ ] Ask the agent for icons of the 12-item batch queue models: it finds them,
      captures one model with variants, shows a contact sheet, then all 12.
      Viewport shows each staged copy; your models never move.
  [ ] While it captures: the toolbar Capture button and Batch Export's Capture
      refuse with the "AI agent is capturing" message; Stop in the Agent dock
      ends the run after the current icon.
  [ ] Upload (default "Ask"): the Agent dock opens with Allow once / Allow this
      session / Deny; the dashboard shows the same prompt (y / s / n). Deny:
      the agent reports it and does not retry. Allow this session: the next
      upload goes straight through.
  [ ] Block "Save PNGs" in the dock: the agent's save fails with the block
      message; the Uploader window's AI agents view shows Block too.
  [ ] Second Studio window with agents on: "Busy in another Studio".
  [ ] Agent preview_ui on the StarterGui shop grid: icons fill the slots;
      turning agent access off restores the original images.
  [ ] Workflows: ask the agent for "red, blue and gold versions of every pet":
      it shows a variants sheet (only the staged copies change color), then
      offers to save a workflow. After saving, Batch Export > Use a workflow
      lists it and the Capture Workflows window opens it with the same steps;
      "capture with workflow X" makes exactly Batch's names.
  [ ] Golden: "make a golden version" uses part "*" (Color + Material Foil):
      every part changes on the copy, your model stays untouched.
  [ ] Scene: "make a 1920x1080 thumbnail of the lobby" (capture_view): an
      opaque scene shot; your Studio camera is back where it was afterwards;
      saving it as a view shows up in the Whole view presets menu.
  [ ] Filmstrip: capture 2 icons by hand, ask the agent to review them: it
      imports them (same names/effects). Ask it to add an outline and send
      them back: PixelForge Studio opens on your shot with the outline, no
      duplicate. Agent icons sent over appear as new filmstrip shots.
  [ ] Library: "move the pet icons into a Pets folder" asks first (Organize
      the Library), then the Library dock shows the folder; remove keeps the
      images on Roblox.
  [ ] Pivot: "orbit around the pet's head" (centerPart) rotates around it.
  [ ] Hand-back: with your own Studio camera somewhere odd (and once with
      the capture session open, once with Batch Export open), let the agent
      capture: afterwards the camera is exactly where it was and moves
      normally (not stuck Scriptable), same FOV; the session or Batch dock
      is back as it was. Same after turning agent access off mid-run.
  [ ] Uploader window: ←→/Tab switch views; ↑↓ + Enter and clicking a row both
      work; nothing is cut off in a small window (rows wrap, the list scrolls,
      "more" markers show); an agent's upload request pops a box (Allow once /
      session / Deny); q restores the terminal.

REGRESSION SWEEP
  [ ] Whole view capture  [ ] 4K capture  [ ] Workflow batch (variants)
  [ ] Library drag & drop  [ ] Light theme  [ ] UI scale 125% / 150%

ITCH EDITION (Direct upload) — last
  [ ] File > Beta Features > "CreateAssetAsync Luau API" ON, close Studio.
  [ ] Copy dist\test\PixelForge-itch.rbxmx over Plugins\PixelForge.rbxmx.
  [ ] Uploader CLOSED: dock pill "Direct upload"; Upload returns a working Image
      ID; Batch "Upload to Roblox" ~1 icon/sec; Save PNG still asks for Uploader.
  [ ] Beta OFF: clear "turn on the beta" message.
]]

return nil
