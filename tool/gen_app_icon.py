#!/usr/bin/env python3
"""Generate NeoLinker application icons and Chain-N brand PNG assets.

Outputs:
- apps/desktop_app/windows/runner/resources/app_icon.ico(16/24/32/48/64/256,
  Sizes at or below 24px use a continuous diagonal and accent node.)
- design/png/*.png (512px monochrome, accent, and tile; 256px tile)

The 0..96 geometry matches packages/neolinker_ui/lib/src/widgets/nl_logo.dart.
Requires Pillow (pip install pillow).
"""
from pathlib import Path

from PIL import Image, ImageDraw

ROOT = Path(__file__).resolve().parent.parent
ICO = ROOT / "apps/desktop_app/windows/runner/resources/app_icon.ico"
PNG = ROOT / "design/png"
APPICON = ROOT / "apps/desktop_app/macos/Runner/Assets.xcassets/AppIcon.appiconset"

SS = 8  # Supersampling factor for antialiasing.
INK = (22, 24, 29, 255)           # Elevated tile ink, #16181D.
MARK = (255, 255, 255, 255)       # Reversed tile mark.
NODE_DARK = (20, 187, 194, 255)   # Dark-surface accent, #14BBC2.
ACCENT_LIGHT = (0, 145, 155, 255) # Light-surface accent, #00919B.
INK_LIGHT = (22, 24, 29, 255)     # Light-surface monochrome ink.


def _capsule(d, p0, p1, w, color):
    d.line([p0, p1], fill=color, width=w)
    r = w / 2
    for p in (p0, p1):
        d.ellipse([p[0] - r, p[1] - r, p[0] + r, p[1] + r], fill=color)


def _draw_mark(d, s, ink, node, simple):
    """Draw Chain-N in 0..96 space; s is pixels per unit."""
    w = round((11 if simple else 9) * s)
    pt = lambda x, y: (x * s, y * s)  # noqa: E731
    _capsule(d, pt(24, 22), pt(24, 74), w, ink)
    _capsule(d, pt(72, 22), pt(72, 74), w, ink)
    if simple:
        _capsule(d, pt(24, 22), pt(72, 74), w, ink)
    else:
        _capsule(d, pt(26, 24), pt(40, 39), w, ink)
        _capsule(d, pt(56, 57), pt(70, 72), w, ink)
    cx, cy = pt(48, 48)
    r = 8 * s
    d.ellipse([cx - r, cy - r, cx + r, cy + r], fill=node)


def make_mark(px, ink, node, simple):
    """Render a transparent mark with supersampling and LANCZOS downscaling."""
    canvas = round(px * SS)
    img = Image.new("RGBA", (canvas, canvas), (0, 0, 0, 0))
    _draw_mark(ImageDraw.Draw(img), canvas / 96, ink, node, simple)
    return img.resize((round(px), round(px)), Image.LANCZOS)


def make_tile(px, simple):
    """Render a rounded ink tile with a centered 75% reversed mark."""
    canvas = round(px * SS)
    img = Image.new("RGBA", (canvas, canvas), (0, 0, 0, 0))
    ImageDraw.Draw(img).rounded_rectangle(
        [0, 0, canvas - 1, canvas - 1], radius=round(canvas * 0.22), fill=INK
    )
    img = img.resize((round(px), round(px)), Image.LANCZOS)
    mark = make_mark(px * 0.75, MARK, NODE_DARK, simple)
    off = round(px * 0.125)
    img.paste(mark, (off, off), mark)
    return img


def main():
    PNG.mkdir(parents=True, exist_ok=True)
    ICO.parent.mkdir(parents=True, exist_ok=True)

    sizes = [16, 24, 32, 48, 64, 256]
    frames = [make_tile(s, simple=s <= 24) for s in sizes]
    frames[-1].save(  # Use 256px as the base; bundle the remaining sizes.
        ICO, format="ICO", append_images=frames[:-1], sizes=[(s, s) for s in sizes]
    )

    make_mark(512, INK_LIGHT, INK_LIGHT, False).save(PNG / "neolink-logo-512.png")
    make_mark(512, INK_LIGHT, ACCENT_LIGHT, False).save(PNG / "neolink-logo-accent-512.png")
    make_tile(512, False).save(PNG / "neolink-logo-tile-512.png")
    make_tile(256, False).save(PNG / "neolink-logo-tile-256.png")

    # macOS AppIcon.appiconset filenames follow the Flutter runner template.
    APPICON.mkdir(parents=True, exist_ok=True)
    for s in (16, 32, 64, 128, 256, 512, 1024):
        make_tile(s, simple=s <= 24).save(APPICON / f"app_icon_{s}.png")

    got = Image.open(ICO).info.get("sizes")
    print(f"ico: {ICO.relative_to(ROOT)} sizes={sorted(got or [])}")
    for s in (16, 32, 64, 128, 256, 512, 1024):
        print(f"appicon: {APPICON.relative_to(ROOT)}/app_icon_{s}.png")
    for f in sorted(PNG.glob("*.png")):
        print(f"png: {f.relative_to(ROOT)} {f.stat().st_size // 1024}KB")


if __name__ == "__main__":
    main()
