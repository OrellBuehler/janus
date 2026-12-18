#!/usr/bin/env python3
"""Draws the header and the search results image of the App Store product page, in English and German.

  python3 store/artwork.py <screenshots dir> <output dir>

Writes header.png (3840 x 1646) and search.png (3840 x 2560) into the folder of each language. Needs Pillow.
See store/README.md.
"""
import os, sys
from PIL import Image, ImageChops, ImageDraw, ImageFilter
from captions import EMBER, PAPER, SLIDES, fitted, font, phone

STORE = os.path.dirname(os.path.abspath(__file__))
INK = "#14161C"
HEADLINE = "01-picture-in-picture"

# Canvas, the safe area that every device shows (left, top, right, bottom) and the phones: screenshot, centre,
# top, screen width and tilt in degrees. The first phone is the large one; the text stands left of it.
ARTWORK = {
    "header": ((3840, 1646), (1097, 493, 2743, 1154), (
        ("02-side-by-side", 2330, 300, 700, 0),
        ("01-picture-in-picture", 560, 420, 600, 6),
        ("03-recording", 3280, 420, 600, -6),
    )),
    "search": ((3840, 2560), (836, 765, 3004, 1795), (
        ("02-side-by-side", 2470, 440, 1000, 0),
        ("01-picture-in-picture", 150, 560, 860, 6),
        ("03-recording", 3640, 560, 860, -6),
    )),
}


def mark(height):
    """The mark from the light app icon, whose ground is Paper like ours."""
    icon = Image.open(os.path.join(os.path.dirname(STORE), "brand", "icon-light-1024.png")).convert("RGB")
    box = ImageChops.difference(icon, Image.new("RGB", icon.size, PAPER)).getbbox()
    return icon.resize((round(height * (box[2] - box[0]) / (box[3] - box[1])), height), Image.LANCZOS, box=box)


def place(image, shot, centre, top, width, tilt):
    body, mask = phone(shot, width)
    body.putalpha(mask)
    turned = body.rotate(tilt, Image.BICUBIC, expand=True)
    x, y = round(centre - turned.width / 2), round(top + body.height / 2 - turned.height / 2)
    shadow = Image.new("L", image.size, 0)
    shadow.paste(turned.getchannel("A").point(lambda v: v * 3 // 10), (x, y + round(width * 0.03)))
    image.paste(Image.new("RGB", image.size, "#000000"), (0, 0), shadow.filter(ImageFilter.GaussianBlur(width * 0.04)))
    image.paste(turned, (x, y), turned)
    return x


def text(image, safe, right, headline):
    """Mark and name, the headline with its second line in Ember, and a bar in the colours of the mark."""
    left, top, _, bottom = safe
    h = bottom - top
    big = fitted(headline, round(h * 0.2), 800, right - left)
    line = round(big.size * 1.12)
    mark_height, gap = round(h * 0.16), round(h * 0.1)
    y = top + (h - (mark_height + gap + 2 * line + gap + round(h * 0.03))) // 2
    logo = mark(mark_height)
    image.paste(logo, (left, y))
    draw = ImageDraw.Draw(image)
    draw.text((left + logo.width + round(mark_height * 0.3), y + mark_height / 2), "Janus",
              font=font(round(mark_height * 0.92), 700), fill=INK, anchor="lm")
    y += mark_height + gap
    for words, colour in zip(headline.split("\n"), (INK, EMBER)):
        draw.text((left, y), words, font=big, fill=colour, anchor="la")
        y += line
    y += gap
    bar = round(h * 0.03)
    draw.rounded_rectangle((left, y, left + round(h * 0.4), y + bar), bar / 2, fill=INK)
    x = left + round(h * 0.43)
    draw.rounded_rectangle((x, y, x + round(h * 0.2), y + bar), bar / 2, fill=EMBER)


def artwork(size, safe, phones, shots, headline):
    image = Image.new("RGB", size, PAPER)
    main, *sides = phones
    for name, *where in sides:
        place(image, shots[name], *where)
    x = place(image, shots[main[0]], *main[1:])
    text(image, safe, x - round((safe[3] - safe[1]) * 0.1), headline)
    return image


def main(shots, output):
    names = {name for _, _, phones in ARTWORK.values() for name, *_ in phones}
    for language in ("en", "de"):
        paths = {name: os.path.join(shots, language, name + ".png") for name in names}
        missing = [path for path in paths.values() if not os.path.exists(path)]
        if missing:
            sys.exit("missing screenshots: " + ", ".join(missing))
        screens = {name: Image.open(path).convert("RGB") for name, path in paths.items()}
        headline = SLIDES[HEADLINE][1][language][0]
        os.makedirs(os.path.join(output, language), exist_ok=True)
        for name, (size, safe, phones) in ARTWORK.items():
            # App Store Connect takes these only as PNG without alpha.
            image = artwork(size, safe, phones, screens, headline)
            image.save(os.path.join(output, language, name + ".png"), optimize=True)


if __name__ == "__main__":
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    main(*sys.argv[1:])
