#!/usr/bin/env python3
"""Render caption strips + title/end cards as PNGs for the ffmpeg overlay pass.
This build of ffmpeg has no drawtext, so text is baked here instead."""
import os
from PIL import Image, ImageDraw, ImageFont

DIR = os.path.dirname(os.path.abspath(__file__))
OUT = os.path.join(DIR, "png")
os.makedirs(OUT, exist_ok=True)

BOLD = "/System/Library/Fonts/Supplemental/Arial Bold.ttf"
BLACK = "/System/Library/Fonts/Supplemental/Arial Black.ttf"

WHITE = (255, 255, 255, 255)
GRAY = (207, 210, 218, 255)
ACCENT = (255, 159, 28, 255)   # forge orange
BG = (20, 22, 31, 255)         # studio dark


def font(path, size):
    return ImageFont.truetype(path, size)


def label(name, text, fnt, color, box=True, box_alpha=160, pad=(40, 22),
          radius=20, spacing=8):
    """Tight transparent PNG: optional rounded box behind centered text."""
    probe = ImageDraw.Draw(Image.new("RGBA", (4, 4)))
    bb = probe.multiline_textbbox((0, 0), text, font=fnt, spacing=spacing, align="center")
    tw, th = bb[2] - bb[0], bb[3] - bb[1]
    W, H = int(round(tw + pad[0] * 2)), int(round(th + pad[1] * 2))
    img = Image.new("RGBA", (W, H), (0, 0, 0, 0))
    d = ImageDraw.Draw(img)
    if box:
        d.rounded_rectangle([0, 0, W - 1, H - 1], radius=radius, fill=(0, 0, 0, box_alpha))
    d.multiline_text((pad[0] - bb[0], pad[1] - bb[1]), text, font=fnt, fill=color,
                     spacing=spacing, align="center")
    img.save(os.path.join(OUT, name))
    print(f"  {name}  {W}x{H}")


def centered(d, text, fnt, color, y, spacing=12):
    probe = d.multiline_textbbox((0, 0), text, font=fnt, spacing=spacing, align="center")
    tw = probe[2] - probe[0]
    d.multiline_text(((1920 - tw) / 2 - probe[0], y), text, font=fnt, fill=color,
                     spacing=spacing, align="center")


def card(name, rows):
    img = Image.new("RGBA", (1920, 1080), BG)
    d = ImageDraw.Draw(img)
    for text, fnt, color, y in rows:
        centered(d, text, fnt, color, y)
    img.save(os.path.join(OUT, name))
    print(f"  {name}  1920x1080")


print(">> rendering captions")
label("hook.png", "Game icons in seconds", font(BLACK, 78), WHITE)
cap_font = font(BLACK, 64)
label("c1.png", "Pick any model", cap_font, WHITE)
label("c2.png", "Frame it: orbit, zoom, FOV", cap_font, WHITE)
label("c3.png", "Line up the perfect shot", cap_font, WHITE)
label("c4.png", "Capture", cap_font, WHITE)
label("c5.png", "Clean transparent PNG, no fringe", font(BLACK, 58), ACCENT)
label("c6.png", "Upload to Roblox in one click", font(BLACK, 62), WHITE)
label("wm.png", "PixelForge", font(BOLD, 34), (255, 255, 255, 217),
      box_alpha=90, pad=(20, 12), radius=12)

print(">> rendering cards")
card("endcard.png", [
    ("PIXELFORGE", font(BLACK, 104), WHITE, 372),
    ("Capture, edit, and upload icons without leaving Studio", font(BOLD, 40), GRAY, 524),
    ("On the Roblox Creator Store", font(BOLD, 50), ACCENT, 600),
])

print(">> rendering teaser captions")
label("teaser_top.png", "3D model to transparent icon", font(BOLD, 54), WHITE, box=False)
label("teaser_bot.png", "PixelForge   |   Roblox Creator Store", font(BOLD, 38), ACCENT, box=False)

print("done")
