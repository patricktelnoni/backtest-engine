"""Draw the app icon sources in assets/icon/ (the logo of the web and app header: a rising trend line on blue).

    python3 -m pip install pillow
    python3 tool/make_icon.py              # writes assets/icon/*.png
    dart run flutter_launcher_icons        # makes every Android/iOS size from them (config in pubspec.yaml)

Outputs (1024 px unless noted):
  icon.png               full-bleed square, no transparency: iOS (the system rounds the corners), legacy Android
  icon_foreground.png    transparent, symbol inside the adaptive-icon safe zone (Android 8+ masks it to any shape)
  icon_monochrome.png    white symbol on transparent: Android 13+ themed icons
  play_store_512.png     512 px full-bleed icon for the Play Console listing
"""
from __future__ import annotations

import os

from PIL import Image, ImageDraw

HERE = os.path.dirname(os.path.abspath(__file__))
OUT = os.path.join(HERE, "..", "assets", "icon")
SIZE = 1024
SS = 4  # supersampling for smooth edges

TOP, BOTTOM = (0x2F, 0x80, 0xE0), (0x1D, 0x57, 0xA3)  # around the accent #256ABF
# The logo on its 28-unit grid (lib/screens/login.dart, BrandMark): polyline + end dot.
LINE = [(5, 19), (10, 13), (14, 16), (22, 7)]
DOT, DOT_R, STROKE = (22, 7), 2.2, 2.2


def gradient(size: int) -> Image.Image:
    img = Image.new("RGB", (size, size))
    d = ImageDraw.Draw(img)
    for y in range(size):
        t = y / (size - 1)
        d.line([(0, y), (size, y)], fill=tuple(round(a + (b - a) * t) for a, b in zip(TOP, BOTTOM)))
    return img


def symbol(size: int, scale: float, color=(255, 255, 255, 255)) -> Image.Image:
    """The logo symbol, centred, `scale` = symbol width / canvas width."""
    img = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    d = ImageDraw.Draw(img)
    xs = [p[0] for p in LINE] + [DOT[0] + DOT_R]
    ys = [p[1] for p in LINE] + [DOT[1] - DOT_R]
    x0, x1 = min(xs) - STROKE / 2, max(xs)
    y0, y1 = min(ys), max(ys) + STROKE / 2
    k = size * scale / (x1 - x0)
    ox = (size - (x1 - x0) * k) / 2 - x0 * k
    oy = (size - (y1 - y0) * k) / 2 - y0 * k
    pt = lambda p: (ox + p[0] * k, oy + p[1] * k)
    w = STROKE * k
    pts = [pt(p) for p in LINE]
    d.line(pts, fill=color, width=round(w), joint="curve")
    for p in pts:  # round caps and joins
        d.ellipse([p[0] - w / 2, p[1] - w / 2, p[0] + w / 2, p[1] + w / 2], fill=color)
    c, r = pt(DOT), DOT_R * k
    d.ellipse([c[0] - r, c[1] - r, c[0] + r, c[1] + r], fill=color)
    return img


def shadow(sym: Image.Image, offset: int) -> Image.Image:
    """Soft dark copy of the symbol, a little lower: lifts it off the background."""
    from PIL import ImageFilter

    alpha = sym.getchannel("A").point(lambda a: a * 0.28)
    sh = Image.new("RGBA", sym.size, (8, 30, 70, 0))
    sh.putalpha(alpha)
    moved = Image.new("RGBA", sym.size, (0, 0, 0, 0))
    moved.paste(sh, (0, offset))
    return moved.filter(ImageFilter.GaussianBlur(offset))


def render(size: int, scale: float, background: bool, color=(255, 255, 255, 255), lift: bool = True) -> Image.Image:
    big = size * SS
    sym = symbol(big, scale, color)
    base = gradient(big).convert("RGBA") if background else Image.new("RGBA", (big, big), (0, 0, 0, 0))
    if lift:
        base = Image.alpha_composite(base, shadow(sym, big // 90))
    out = Image.alpha_composite(base, sym).resize((size, size), Image.LANCZOS)
    return out.convert("RGB") if background else out


def main() -> None:
    os.makedirs(OUT, exist_ok=True)
    # full-bleed: symbol ~ 62% wide, like the logo on its rounded square
    render(SIZE, 0.62, True).save(os.path.join(OUT, "icon.png"))
    render(512, 0.62, True).save(os.path.join(OUT, "play_store_512.png"))
    # adaptive: the safe zone is the centre 66% of the 108 dp canvas; keep the symbol well inside it
    render(SIZE, 0.42, False).save(os.path.join(OUT, "icon_foreground.png"))
    render(SIZE, 0.42, False, lift=False).save(os.path.join(OUT, "icon_monochrome.png"))
    gradient(SIZE).convert("RGB").save(os.path.join(OUT, "icon_background.png"))
    print("wrote", ", ".join(sorted(os.listdir(OUT))))


if __name__ == "__main__":
    main()
