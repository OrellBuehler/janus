#!/usr/bin/env python3
"""Writes every Janus brand file from the geometry below.

  python3 brand/build.py           rewrite the SVGs, the 1024 px PNGs and the app icon set
  python3 brand/build.py --check   fail when a committed file differs from what this script writes

Needs Pillow. See brand/README.md for the geometry and the colours.
"""
import json, math, os, sys
from PIL import Image, ImageDraw

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BRAND = os.path.join(ROOT, "brand")
ICONSET = os.path.join(ROOT, "Janus", "Assets.xcassets", "AppIcon.appiconset")

# Mark in a 256 unit box: the back lens, bitten by the clear space around the front lens.
BACK, BACK_R, BACK_HOLE = (106.0, 106.0), 84.0, 44.0
FRONT, FRONT_R, FRONT_HOLE = (184.0, 184.0), 44.0, 17.0
GAP_R = 58.0
MARK_CENTRE, MARK_SIZE = 125.0, 206.0

PAPER, INK, NIGHT, EMBER = "#F4F1EA", "#14161C", "#0E1016", "#FF6B3D"
ICONS = {
    "light": (PAPER, INK, EMBER),
    "dark": (NIGHT, PAPER, EMBER),
    "tinted": ("#000000", "#FFFFFF", "#9C9C9C"),
}
ICON_SIZE, ICON_MARK = 1024, 600.0


def f(v):
    return ("%.2f" % v).rstrip("0").rstrip(".")


def circle(c, r):
    return f"M{f(c[0] - r)} {f(c[1])}a{f(r)} {f(r)} 0 1 0 {f(2 * r)} 0a{f(r)} {f(r)} 0 1 0 {f(-2 * r)} 0z"


def bitten(c, r, g, gr):
    d = math.dist(c, g)
    a = (r * r - gr * gr + d * d) / (2 * d)
    h = math.sqrt(r * r - a * a)
    ux, uy = (g[0] - c[0]) / d, (g[1] - c[1]) / d
    mx, my = c[0] + a * ux, c[1] + a * uy
    p1, p2 = (mx + h * uy, my - h * ux), (mx - h * uy, my + h * ux)
    return (
        f"M{f(p1[0])} {f(p1[1])}A{f(r)} {f(r)} 0 1 0 {f(p2[0])} {f(p2[1])}"
        f"A{f(gr)} {f(gr)} 0 0 1 {f(p1[0])} {f(p1[1])}z"
    )


def mark_svg():
    d = bitten(BACK, BACK_R, FRONT, GAP_R) + circle(BACK, BACK_HOLE) + circle(FRONT, FRONT_R) + circle(FRONT, FRONT_HOLE)
    return (
        '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 256 256"><title>Janus</title>'
        f'<path fill="currentColor" fill-rule="evenodd" d="{d}"/></svg>\n'
    )


def discs(ground, lens, accent):
    """The icon as plain discs, back to front, in icon pixels."""
    s = ICON_MARK / MARK_SIZE
    o = ICON_SIZE / 2 - MARK_CENTRE * s
    p = lambda c: (o + c[0] * s, o + c[1] * s)
    return [
        (p(BACK), BACK_R * s, lens),
        (p(BACK), BACK_HOLE * s, ground),
        (p(FRONT), GAP_R * s, ground),
        (p(FRONT), FRONT_R * s, accent),
        (p(FRONT), FRONT_HOLE * s, ground),
    ]


def icon_svg(ground, lens, accent):
    body = "".join(f'<circle cx="{f(c[0])}" cy="{f(c[1])}" r="{f(r)}" fill="{col}"/>' for c, r, col in discs(ground, lens, accent))
    return (
        f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {ICON_SIZE} {ICON_SIZE}"><title>Janus</title>'
        f'<path fill="{ground}" d="M0 0H{ICON_SIZE}V{ICON_SIZE}H0Z"/>{body}</svg>\n'
    )


def icon_png(ground, lens, accent):
    k = 4
    im = Image.new("RGB", (ICON_SIZE * k, ICON_SIZE * k), ground)
    draw = ImageDraw.Draw(im)
    for c, r, col in discs(ground, lens, accent):
        draw.ellipse([(c[0] - r) * k, (c[1] - r) * k, (c[0] + r) * k, (c[1] + r) * k], fill=col)
    return im.resize((ICON_SIZE, ICON_SIZE), Image.LANCZOS)


def contents_json():
    def image(name, appearance=None):
        entry = {"filename": name, "idiom": "universal", "platform": "ios", "size": "1024x1024"}
        if appearance:
            entry["appearances"] = [{"appearance": "luminosity", "value": appearance}]
        return entry

    data = {
        "images": [image("icon-light-1024.png"), image("icon-dark-1024.png", "dark"), image("icon-tinted-1024.png", "tinted")],
        "info": {"author": "xcode", "version": 1},
    }
    return json.dumps(data, indent=2) + "\n"


def main():
    check = "--check" in sys.argv
    texts = {os.path.join(BRAND, "mark.svg"): mark_svg(), os.path.join(ICONSET, "Contents.json"): contents_json()}
    pngs = {}
    for name, colours in ICONS.items():
        texts[os.path.join(BRAND, f"icon-{name}.svg")] = icon_svg(*colours)
        for folder in (BRAND, ICONSET):
            pngs[os.path.join(folder, f"icon-{name}-1024.png")] = colours

    if check:
        stale = []
        for path, text in texts.items():
            if not os.path.exists(path) or open(path, encoding="utf-8").read() != text:
                stale.append(path)
        for path in pngs:
            # Antialiasing differs between Pillow versions, so PNGs are checked for shape, not bytes.
            if not os.path.exists(path):
                stale.append(path)
                continue
            with Image.open(path) as im:
                if im.size != (ICON_SIZE, ICON_SIZE) or im.mode != "RGB":
                    stale.append(path)
        if stale:
            print("stale brand files, run python3 brand/build.py:\n  " + "\n  ".join(os.path.relpath(p, ROOT) for p in stale))
            sys.exit(1)
        print("brand files are up to date")
        return

    os.makedirs(ICONSET, exist_ok=True)
    for path, text in texts.items():
        with open(path, "w", encoding="utf-8") as out:
            out.write(text)
    for path, colours in pngs.items():
        icon_png(*colours).save(path, optimize=True)
    print(f"wrote {len(texts) + len(pngs)} files")


if __name__ == "__main__":
    main()
