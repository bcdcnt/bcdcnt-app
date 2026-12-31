#!/usr/bin/env python3
"""Banner Android TV cho Google Play (1280x720), cùng bố cục với
android/app/src/main/res/drawable-xhdpi/tv_banner.png (320x180) nhưng vẽ lại
ở 4x cho nét.   ~/.venvs/cadquery/bin/python store/make_tv_banner.py
"""
from pathlib import Path
from PIL import Image, ImageDraw, ImageFont

STORE = Path(__file__).resolve().parent
W, H, S = 1280, 720, 4
TOP, BOT = (138, 41, 39), (60, 15, 15)
FONT = "/System/Library/Fonts/Supplemental/Arial Bold.ttf"
FONT_R = "/System/Library/Fonts/Supplemental/Arial.ttf"

im = Image.new("RGB", (W, H))
d = ImageDraw.Draw(im)
for y in range(H):
    t = y / (H - 1)
    d.line([(0, y), (W, y)], fill=tuple(round(a + (b - a) * t) for a, b in zip(TOP, BOT)))

box = 92 * S
icon = Image.open(STORE / "assets/icon-512.png").convert("RGB").resize((box, box), Image.LANCZOS)
mask = Image.new("L", (box, box), 0)
ImageDraw.Draw(mask).rounded_rectangle([0, 0, box - 1, box - 1], radius=20 * S, fill=255)
im.paste(icon, (22 * S, 44 * S), mask)

x = 130 * S
d.text((x, 60 * S), "BCĐCNT", font=ImageFont.truetype(FONT, 27 * S), fill=(255, 255, 255))
sub = ImageFont.truetype(FONT_R, 15 * S)
d.text((x, 98 * S), "Bài ca đi cùng", font=sub, fill=(250, 235, 225))
d.text((x, 118 * S), "năm tháng", font=sub, fill=(250, 235, 225))

out = STORE / "assets/tv/banner-1280x720.png"
im.save(out)
print("✓", out, im.size)
