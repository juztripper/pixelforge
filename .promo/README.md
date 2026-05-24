# PixelForge promo & assets

Everything marketing-related lives in two folders at the repo root:

- **`.promo/`** : working files for promotion (video, badges, copy, example icons, source art, scripts).
- **`dist/`** : what ships to buyers and stores (the plugin zip, install notes, store listing copy + images).

## Where is...?

| I want... | It's in |
|---|---|
| The DevForum post text | `.promo/copy/devforum-post.md` |
| Launch plan + X/Discord copy | `.promo/copy/launch-copy.md` |
| The store buttons used in the post | `.promo/badges/get_creator_store.png`, `get_itch.png` |
| The 6 gallery example icons | `.promo/examples/` |
| Candidate screenshots/thumbnails | `.promo/thumbnails/` |
| The promo video (16:9) | `.promo/remotion/out/PixelForge_promo_main.mp4` |
| Plugin icon + brand logos | `.promo/assets/` |
| The shippable plugin zip | `dist/PixelForge-v1.2.1.zip` |
| itch.io listing copy | `dist/itch-listing.md` |
| Store/social banner + cover images | `dist/storefront/` |

## `.promo/` layout

```
copy/          devforum-post.md, launch-copy.md  (all post/social text)
badges/        store buttons:
                 get_creator_store.png / get_itch.png  <- BRAND style, in use
                 official_roblox.png / official_itch.png <- official badges, backup
examples/      the 6 transparent gallery icons (names = the feature each shows)
thumbnails/    4 candidate screenshots (768x399). Move to dist/storefront if used for the store.
assets/        source art: plugin_icon*.png, roblox_logo_*.png, logo_roblox/itch.png (badge logos)
remotion/      the video project (npm). public/ = source footage, out/ = rendered mp4
render_badges.py   regenerates badges/  (reads logos from assets/)
render_text.py     text cards for the video overlay pass
venv/          python env for the render scripts (PIL)
```

## `dist/` layout

```
PixelForge-v1.2.1.zip   the plugin, ready to install
INSTALL.txt             install steps for buyers
itch-listing.md         the itch.io store listing copy
storefront/             listing + social images:
                          banner_1920x540.png, cover_630x500.png, x_header_1500x500.png
                          (+ _preview/_thumb variants), shot_full.png (the source screenshot)
scripts/                make_banner.py, make_cover.py, make_x_header.py
                          (regenerate the storefront images from shot_full.png)
```

## Regenerating things

Run from the repo root, using the promo venv's python.

```sh
# Store buttons -> .promo/badges/
.promo/venv/bin/python .promo/render_badges.py

# Storefront images -> dist/storefront/  (reads dist/storefront/shot_full.png)
.promo/venv/bin/python dist/scripts/make_banner.py
.promo/venv/bin/python dist/scripts/make_cover.py
.promo/venv/bin/python dist/scripts/make_x_header.py

# Promo video -> .promo/remotion/out/   (see remotion/package.json scripts)
cd .promo/remotion && npm run render   # or npx remotion render
```

## Live links

- Creator Store: https://create.roblox.com/store/asset/103129928198990/PixelForge-Icon-Tool
- itch.io: https://juztripper.itch.io/pixelforge
- DevForum post: https://devforum.roblox.com/t/pixelforge-turn-any-model-into-a-transparent-png-icon-inside-studio/4650354
