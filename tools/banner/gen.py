"""Draws the Android TV launcher banner (320x180, res/drawable-xhdpi/banner.png).

Usage: python3 tools/banner/gen.py <Roboto-Regular.ttf>
Roboto is the variable font in any Android image: `adb pull /system/fonts/Roboto-Regular.ttf`.
The backdrop and play mark are the app icon's (apps/apple/AppIcon.icon/Assets).
"""
import sys
from pathlib import Path

from PIL import Image, ImageDraw, ImageFont

ROOT = Path(__file__).resolve().parents[2]
BACKDROP = ROOT / "apps/apple/AppIcon.icon/Assets/Background.png"
OUT = ROOT / "apps/android/app/src/main/res/drawable-xhdpi/banner.png"
W, H, K = 320, 180, 4  # drawn at 4x, then scaled down

font = ImageFont.truetype(sys.argv[1], 40 * K)
font.set_variation_by_axes([700, 100, 0])  # weight, width, italic: the app's headline weight

bg = Image.open(BACKDROP).convert("RGB")
side = bg.size[0]
bg = bg.crop((0, (side - side * 9 // 16) // 2, side, (side + side * 9 // 16) // 2)).resize((W * K, H * K), Image.LANCZOS)
d = ImageDraw.Draw(bg)

# The play mark: Play.svg's triangle in a 1024 box, stroked 71 wide with round joins.
size = 92 * K
sc = size / 1024
stroke = 71 * sc
tri = [(389, 343), (682, 512), (389, 681)]
mark_l, mark_r = 389 * sc - stroke / 2, 682 * sc + stroke / 2

text = "Couchjet"
l, t, r, b = d.textbbox((0, 0), text, font=font)
gap = 16 * K
ox = (W * K - (mark_r - mark_l + gap + r - l)) / 2 - mark_l
oy = (H * K - size) / 2

pts = [(ox + x * sc, oy + y * sc) for x, y in tri]
d.polygon(pts, fill="white")
d.line(pts + [pts[0]], fill="white", width=round(stroke), joint="curve")
for x, y in pts:
    d.ellipse((x - stroke / 2, y - stroke / 2, x + stroke / 2, y + stroke / 2), fill="white")
# Text centred on the mark's centre line.
d.text((ox + mark_r + gap - l, oy + size / 2 - (t + b) / 2), text, font=font, fill="white")

bg.resize((W, H), Image.LANCZOS).save(OUT, optimize=True)
print(OUT)
