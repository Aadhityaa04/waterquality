"""Draws the app's water-drop logo and writes every launcher icon and splash image.

    python tool/make_icons.py          (run from mobile_app/)

Outputs
  Android: mipmap-*/ic_launcher.png (legacy), mipmap-*/ic_launcher_foreground.png +
           mipmap-anydpi-v26/ic_launcher.xml (adaptive), drawable-*/splash_logo.png
           (pre-Android-12 launch screen), drawable-*/splash_icon.png (Android 12+ splash).
  iOS:     every size in AppIcon.appiconset, and LaunchImage.imageset.
"""
import json
import math
from pathlib import Path

from PIL import Image, ImageDraw

ROOT = Path(__file__).resolve().parent.parent
RES = ROOT / "android/app/src/main/res"
IOS = ROOT / "ios/Runner/Assets.xcassets"

TEAL_LIGHT = (93, 175, 203)    # #5DAFCB  (header gradient end)
TEAL = (42, 159, 196)          # #2A9FC4  (primary)
TEAL_DEEP = (28, 126, 158)     # #1C7E9E  (tealStrong)
WHITE = (255, 255, 255)
SS = 4                          # supersampling factor for smooth edges

DENSITIES = {"mdpi": 1, "hdpi": 1.5, "xhdpi": 2, "xxhdpi": 3, "xxxhdpi": 4}


def drop_polygon(cx, cy, h):
    """A water drop of height h centred on (cx, cy): a circle with a pointed top."""
    r = h * 0.36
    ccy = cy + h / 2 - r                     # circle centre
    tip = (cx, cy - h / 2)
    d = ccy - tip[1]
    a = math.acos(r / d)                     # angle from the up-vector to each tangent point
    up = -math.pi / 2
    pts = [tip]
    start, end = up + a, up - a + 2 * math.pi
    for i in range(121):
        t = start + (end - start) * i / 120
        pts.append((cx + r * math.cos(t), ccy + r * math.sin(t)))
    return pts, (cx, ccy, r)


def draw_drop(img, cx, cy, h, color, highlight):
    d = ImageDraw.Draw(img)
    pts, (ccx, ccy, r) = drop_polygon(cx, cy, h)
    d.polygon(pts, fill=color)
    if highlight:
        # a soft crescent on the lower left, like light on water
        w = max(2, int(r * 0.16))
        box = [ccx - r * 0.62, ccy - r * 0.62, ccx + r * 0.62, ccy + r * 0.62]
        d.arc(box, 110, 170, fill=highlight, width=w)


def gradient(size, c1, c2):
    """Diagonal gradient, top-left c1 to bottom-right c2."""
    g = Image.new("RGB", (size, size))
    px = g.load()
    for y in range(size):
        for x in range(size):
            t = (x + y) / (2 * (size - 1))
            px[x, y] = tuple(round(a + (b - a) * t) for a, b in zip(c1, c2))
    return g


def logo_tile(size, radius_frac=0.23, full_bleed=False):
    """Teal gradient tile with a white drop. full_bleed: square (iOS masks it itself)."""
    big = size * SS
    base = gradient(256, TEAL_LIGHT, TEAL_DEEP).resize((big, big), Image.BICUBIC).convert("RGBA")
    if not full_bleed:
        mask = Image.new("L", (big, big), 0)
        ImageDraw.Draw(mask).rounded_rectangle([0, 0, big - 1, big - 1], radius=int(big * radius_frac), fill=255)
        base.putalpha(mask)
    draw_drop(base, big / 2, big / 2 + big * 0.01, big * 0.56, WHITE, (*TEAL_LIGHT, 255))
    return base.resize((size, size), Image.LANCZOS)


def drop_only(size, drop_frac, color, highlight=None, circle=None):
    """Transparent canvas with a drop, optionally on a filled circle."""
    big = size * SS
    img = Image.new("RGBA", (big, big), (0, 0, 0, 0))
    if circle:
        c = big * circle[0] / 2
        grad = gradient(256, TEAL_LIGHT, TEAL_DEEP).resize((big, big), Image.BICUBIC).convert("RGBA")
        m = Image.new("L", (big, big), 0)
        ImageDraw.Draw(m).ellipse([big / 2 - c, big / 2 - c, big / 2 + c, big / 2 + c], fill=255)
        img.paste(grad, (0, 0), m)
    draw_drop(img, big / 2, big / 2 + big * 0.01, big * drop_frac, color, highlight)
    return img.resize((size, size), Image.LANCZOS)


def save(img, path):
    path.parent.mkdir(parents=True, exist_ok=True)
    img.save(path, optimize=True)


def android():
    for name, k in DENSITIES.items():
        # Legacy icon (48dp), rounded tile with a little margin like other launcher icons.
        s = round(48 * k)
        tile = Image.new("RGBA", (s, s), (0, 0, 0, 0))
        inner = round(s * 0.9)
        tile.paste(logo_tile(inner), ((s - inner) // 2, (s - inner) // 2))
        save(tile, RES / f"mipmap-{name}/ic_launcher.png")
        # Adaptive foreground (108dp canvas, art inside the 66dp safe zone).
        save(drop_only(round(108 * k), 0.40, WHITE, (*TEAL_LIGHT, 255)), RES / f"mipmap-{name}/ic_launcher_foreground.png")
        # Android 12+ splash icon: 288dp canvas, must fit a 192dp circle -> drop on a teal disc.
        save(drop_only(round(288 * k), 0.30, WHITE, (*TEAL_LIGHT, 255), circle=(0.62,)), RES / f"drawable-{name}/splash_icon.png")
        # Pre-12 launch screen logo (120dp).
        save(logo_tile(round(120 * k)), RES / f"drawable-{name}/splash_logo.png")


def ios():
    icon_dir = IOS / "AppIcon.appiconset"
    for img in json.loads((icon_dir / "Contents.json").read_text())["images"]:
        pts = float(img["size"].split("x")[0])
        scale = int(img["scale"].rstrip("x"))
        px = round(pts * scale)
        save(logo_tile(px, full_bleed=True).convert("RGB"), icon_dir / img["filename"])
    launch = IOS / "LaunchImage.imageset"
    for suffix, scale in (("", 1), ("@2x", 2), ("@3x", 3)):
        save(logo_tile(120 * scale), launch / f"LaunchImage{suffix}.png")


if __name__ == "__main__":
    android()
    ios()
    print("Icons and splash images written.")
