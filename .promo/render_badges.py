#!/usr/bin/env python3
"""Render two store buttons (Creator Store + itch.io) as transparent PNGs.
PixelForge brand styling with the official platform logos tinted to fit.
Rendered at 3x for crisp downscaling."""
import os
from PIL import Image, ImageDraw, ImageFont

DIR = os.path.dirname(os.path.abspath(__file__))
OUT = os.path.join(DIR, "badges")
os.makedirs(OUT, exist_ok=True)

BOLD = "/System/Library/Fonts/Supplemental/Arial Bold.ttf"

DARK = (20, 22, 31, 255)        # studio dark
ORANGE = (255, 159, 28, 255)    # forge orange
GRAY = (207, 210, 218, 255)
ITCH = (250, 92, 92, 255)       # itch.io red

# Official platform logos (alpha-only), recolored at render time.
ROBLOX_LOGO = os.path.join(DIR, "assets", "logo_roblox.png")
ITCH_LOGO = os.path.join(DIR, "assets", "logo_itch.png")

S = 3  # supersample factor


def tint(path, color, target_h):
    """Recolor a logo to a flat color via its alpha, trim, scale to target_h."""
    im = Image.open(path).convert("RGBA")
    alpha = im.getchannel("A")
    bbox = alpha.getbbox()
    alpha = alpha.crop(bbox)
    solid = Image.new("RGBA", alpha.size, color)
    solid.putalpha(alpha)
    w = max(1, round(solid.width * target_h / solid.height))
    return solid.resize((w, target_h), Image.LANCZOS)


def button(filename, top, bottom, fill, border, logo_path, logo_color,
           text_top, text_bottom):
    pad_x, pad_y = 30 * S, 16 * S
    gap_lines = 9 * S
    gap_logo = 18 * S
    f_top = ImageFont.truetype(BOLD, 15 * S)
    f_bot = ImageFont.truetype(BOLD, 23 * S)
    probe = ImageDraw.Draw(Image.new("RGBA", (4, 4)))
    tb = probe.textbbox((0, 0), top, font=f_top)
    bb = probe.textbbox((0, 0), bottom, font=f_bot)
    text_w = max(tb[2] - tb[0], bb[2] - bb[0])
    text_h = (tb[3] - tb[1]) + gap_lines + (bb[3] - bb[1])

    logo = tint(logo_path, logo_color, int(text_h))
    content_h = text_h
    W = int(pad_x * 2 + logo.width + gap_logo + text_w)
    H = int(content_h + pad_y * 2)

    img = Image.new("RGBA", (W, H), (0, 0, 0, 0))
    d = ImageDraw.Draw(img)
    d.rounded_rectangle([0, 0, W - 1, H - 1], radius=16 * S, fill=fill,
                        outline=border, width=2 * S)

    img.alpha_composite(logo, (pad_x, (H - logo.height) // 2))

    tx = pad_x + logo.width + gap_logo
    y = pad_y - tb[1]
    d.text((tx, y), top, font=f_top, fill=text_top, anchor="la")
    y += (tb[3] - tb[1]) + gap_lines - bb[1]
    d.text((tx, y), bottom, font=f_bot, fill=text_bottom, anchor="la")

    img = img.resize((W // S, H // S), Image.LANCZOS)
    path = os.path.join(OUT, filename)
    img.save(path)
    print(f"{filename}  {img.width}x{img.height}")


# Primary: orange fill, dark Roblox logo + dark text
button("get_creator_store.png", "GET IT ON THE", "Creator Store",
       fill=ORANGE, border=ORANGE, logo_path=ROBLOX_LOGO, logo_color=DARK,
       text_top=DARK, text_bottom=DARK)

# Secondary: dark fill, itch-red mascot + accent
button("get_itch.png", "GET IT ON", "itch.io",
       fill=DARK, border=ITCH, logo_path=ITCH_LOGO, logo_color=ITCH,
       text_top=GRAY, text_bottom=ITCH)
