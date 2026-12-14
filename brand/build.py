#!/usr/bin/env python3
"""Writes every Janus brand file from the geometry below.

  python3 brand/build.py           rewrite the SVGs, the 1024 px PNGs and the app icon set
  python3 brand/build.py --check   fail when a committed file differs from what this script writes

Needs Pillow. See brand/README.md for the geometry and the colours.
"""
import json, os, sys
from PIL import Image, ImageDraw

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BRAND = os.path.join(ROOT, "brand")
ICONSET = os.path.join(ROOT, "Janus", "Assets.xcassets", "AppIcon.appiconset")

# Mark in a 256 unit box: two letters J back to back, each with a lens for an eye.
# A face is (hook direction, back edge of the stem, top, stroke, inner radius, lens radius);
# both stand on the same baseline.
BASELINE = 204.0
BACK_FACE = (-1, 134.0, 52.0, 34.0, 20.0, 19.0)
FRONT_FACE = (1, 150.0, 106.0, 24.0, 12.0, 13.0)
MARK_CENTRE, MARK_SIZE = (123.5, 128.0), 199.0

PAPER, INK, NIGHT, EMBER = "#F4F1EA", "#14161C", "#0E1016", "#FF6B3D"
ICONS = {
    "light": (PAPER, INK, EMBER),
    "dark": (NIGHT, PAPER, EMBER),
    "tinted": ("#000000", "#FFFFFF", "#9C9C9C"),
}
ICON_SIZE, ICON_MARK = 1024, 600.0


def f(v):
    return ("%.2f" % v).rstrip("0").rstrip(".")


def parts(face):
    """Stem box, centre and radii of the hook, and the lens of one face."""
    d, back, top, w, r, lens = face
    outer = r + w
    cy = BASELINE - outer
    cx = back + d * outer
    stem = (min(back, back + d * w), top, max(back, back + d * w), cy)
    eye = ((back + d * (2 * outer - w / 2), cy - 1.3 * outer), lens)
    return stem, (cx, cy), outer, r, eye


def face_path(face):
    d, back, top, w, r, lens = face
    stem, (cx, cy), outer, inner, (eye, eye_r) = parts(face)
    sweep_out, sweep_in = (1, 0) if d < 0 else (0, 1)
    return (
        f"M{f(back + d * w)} {f(top)}H{f(back)}V{f(cy)}"
        f"A{f(outer)} {f(outer)} 0 0 {sweep_out} {f(back + d * 2 * outer)} {f(cy)}"
        f"H{f(back + d * (2 * outer - w))}"
        f"A{f(inner)} {f(inner)} 0 0 {sweep_in} {f(back + d * w)} {f(cy)}z"
        f"M{f(eye[0] - eye_r)} {f(eye[1])}a{f(eye_r)} {f(eye_r)} 0 1 0 {f(2 * eye_r)} 0a{f(eye_r)} {f(eye_r)} 0 1 0 {f(-2 * eye_r)} 0z"
    )


def mark_svg():
    return (
        '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 256 256"><title>Janus</title>'
        f'<path fill="currentColor" d="{face_path(BACK_FACE)}{face_path(FRONT_FACE)}"/></svg>\n'
    )


def placement():
    s = ICON_MARK / MARK_SIZE
    return s, ICON_SIZE / 2 - MARK_CENTRE[0] * s, ICON_SIZE / 2 - MARK_CENTRE[1] * s


def icon_svg(ground, lens, accent):
    s, ox, oy = placement()
    body = "".join(
        f'<path fill="{col}" d="{face_path(face)}"/>' for face, col in ((BACK_FACE, lens), (FRONT_FACE, accent))
    )
    return (
        f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {ICON_SIZE} {ICON_SIZE}"><title>Janus</title>'
        f'<path fill="{ground}" d="M0 0H{ICON_SIZE}V{ICON_SIZE}H0Z"/>'
        f'<g transform="translate({f(ox)} {f(oy)}) scale({"%.5f" % s})">{body}</g></svg>\n'
    )


def icon_png(ground, lens, accent):
    k = 4
    s, ox, oy = placement()
    px = lambda x: (ox + x * s) * k
    py = lambda y: (oy + y * s) * k
    im = Image.new("RGB", (ICON_SIZE * k, ICON_SIZE * k), ground)
    draw = ImageDraw.Draw(im)
    for face, col in ((BACK_FACE, lens), (FRONT_FACE, accent)):
        stem, (cx, cy), outer, inner, (eye, eye_r) = parts(face)
        draw.pieslice([px(cx - outer), py(cy - outer), px(cx + outer), py(cy + outer)], 0, 180, fill=col)
        draw.pieslice([px(cx - inner), py(cy - inner), px(cx + inner), py(cy + inner)], 0, 180, fill=ground)
        draw.rectangle([px(stem[0]), py(stem[1]), px(stem[2]), py(stem[3])], fill=col)
        draw.ellipse([px(eye[0] - eye_r), py(eye[1] - eye_r), px(eye[0] + eye_r), py(eye[1] + eye_r)], fill=col)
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
