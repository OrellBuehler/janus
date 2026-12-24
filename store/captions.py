#!/usr/bin/env python3
"""Puts the screenshots into captioned App Store images (6.9 inch, 1320 x 2868).

  python3 store/captions.py <screenshots dir> <output dir>

Both folders hold one folder per language. Needs Pillow. See store/README.md.
"""
import os, sys
from PIL import Image, ImageDraw, ImageEnhance, ImageFilter, ImageFont, ImageOps

STORE = os.path.dirname(os.path.abspath(__file__))
SIZE = (1320, 2868)
PAPER, MUTED, NIGHT, EMBER = "#F4F1EA", "#C9CBD2", "#0E1016", "#FF6B3D"
MARGIN, HEADLINE, SUBLINE = 80, 112, 54
SCREEN_WIDTH, SCREEN_TOP, BEZEL = 950, 640, 22
SCREEN_RADIUS = 140

# Screenshot: scene behind it, then headline and subline for each language. The second line of a headline is in Ember.
SLIDES = {
    "01-picture-in-picture": ("lake", {
        "en": ("Both cameras.\nOne take.", "You and what you see, at the same moment"),
        "de": ("Beide Kameras.\nEine Aufnahme.", "Du und was du siehst, im selben Moment"),
    }),
    "02-side-by-side": ("shore", {
        "en": ("Side by side,\nor your way", "Picture in picture, side by side or stacked"),
        "de": ("Nebeneinander\noder wie du willst", "Bild im Bild, nebeneinander oder übereinander"),
    }),
    "03-recording": ("road", {
        "en": ("Rearrange it\nwhile you film", "Swap, drag and resize during a recording"),
        "de": ("Umstellen,\nwährend du filmst", "Tauschen, ziehen und vergrössern beim Filmen"),
    }),
    "04-automatic-cuts": ("snow", {
        "en": ("Cuts to whoever\nis speaking", "Automatic cuts: calm, normal or lively"),
        "de": ("Gross im Bild\nist, wer spricht", "Automatische Schnitte: ruhig, normal, lebhaft"),
    }),
    "05-follow-face": ("shore", {
        "en": ("Your face stays\nin the picture", "The small picture can follow it as you move"),
        "de": ("Dein Gesicht\nbleibt im Bild", "Das kleine Bild kann ihm folgen"),
    }),
    "06-front-and-back-sound": ("road", {
        "en": ("Sound from\nfront and back", "It follows the large picture, or you choose"),
        "de": ("Ton von vorne\nund hinten", "Er folgt dem grossen Bild, oder du wählst"),
    }),
    "07-editor": ("lake", {
        "en": ("Same take,\nnew frame", "Keep both videos, change the layout later"),
        "de": ("Gleiche Aufnahme,\nneues Bild", "Beide Videos behalten, Layout später ändern"),
    }),
    "08-exposure-lock": ("snow", {
        "en": ("Focus and light,\nlocked in place", "Touch and hold, then drag for the brightness"),
        "de": ("Fokus und Licht,\nfest eingestellt", "Finger halten, dann ziehen für die Helligkeit"),
    }),
    "09-library": ("road", {
        "en": ("Every take,\nready to share", "Photos and videos, as one file or as two"),
        "de": ("Jede Aufnahme,\nbereit zum Teilen", "Fotos und Videos, als eine Datei oder zwei"),
    }),
    "10-settings": ("shore", {
        "en": ("4K, HDR,\nyour call", "Janus measures what your iPhone can do"),
        "de": ("4K, HDR,\ndu entscheidest", "Janus misst, was dein iPhone kann"),
    }),
}


def font(size, weight):
    f = ImageFont.truetype(os.path.join(STORE, "fonts", "InterVariable.ttf"), size)
    f.set_variation_by_axes([weight])
    return f


def fitted(text, size, weight, width):
    """The largest font up to `size` in which every line of `text` fits."""
    while True:
        f = font(size, weight)
        if max(f.getlength(line) for line in text.split("\n")) <= width:
            return f
        size -= 2


def rounded(size, radius):
    k = 4
    mask = Image.new("L", (size[0] * k, size[1] * k), 0)
    ImageDraw.Draw(mask).rounded_rectangle((0, 0, size[0] * k - 1, size[1] * k - 1), radius * k, fill=255)
    return mask.resize(size, Image.LANCZOS)


def background(scene):
    """The scene far out of focus and upside down: a bright sky belongs below the phone, not behind the text."""
    photo = Image.open(os.path.join(STORE, "demo", scene, "back.jpg")).convert("RGB")
    small = ImageOps.flip(ImageOps.fit(photo, (SIZE[0] // 8, SIZE[1] // 8))).filter(ImageFilter.GaussianBlur(14))
    vivid = ImageEnhance.Color(small).enhance(1.4)
    return Image.blend(vivid.resize(SIZE, Image.BICUBIC), Image.new("RGB", SIZE, NIGHT), 0.6)


def phone(shot, width=SCREEN_WIDTH):
    k = width / SCREEN_WIDTH
    bezel, radius, rim = round(BEZEL * k), round(SCREEN_RADIUS * k), max(2, round(3 * k))
    height = round(width * shot.height / shot.width)
    body = Image.new("RGB", (width + 2 * bezel, height + 2 * bezel), "#3A3F4A")
    inner = (body.width - 2 * rim, body.height - 2 * rim)
    body.paste(Image.new("RGB", inner, "#050608"), (rim, rim), rounded(inner, radius + bezel - rim))
    body.paste(shot.resize((width, height), Image.LANCZOS), (bezel, bezel), rounded((width, height), radius))
    island = (round(width * 0.285), round(width * 0.084))
    x, y = (body.width - island[0]) // 2, bezel + round(width * 0.032)
    ImageDraw.Draw(body).rounded_rectangle((x, y, x + island[0], y + island[1]), island[1] / 2, fill="#000000")
    return body, rounded(body.size, radius + bezel)


def slide(shot, scene, headline, subline):
    image = background(scene)
    draw = ImageDraw.Draw(image)
    width = SIZE[0] - 2 * MARGIN
    big = fitted(headline, HEADLINE, 800, width)
    y = 150
    for line, color in zip(headline.split("\n"), (PAPER, EMBER)):
        draw.text((SIZE[0] / 2, y), line, font=big, fill=color, anchor="ma")
        y += round(HEADLINE * 1.16)
    draw.text((SIZE[0] / 2, y + 34), subline, font=fitted(subline, SUBLINE, 500, width), fill=MUTED, anchor="ma")
    body, mask = phone(shot)
    x = (SIZE[0] - body.width) // 2
    shadow = Image.new("L", SIZE, 0)
    shadow.paste(mask.point(lambda v: v * 6 // 10), (x, SCREEN_TOP + 24))
    image.paste(Image.new("RGB", SIZE, "#000000"), (0, 0), shadow.filter(ImageFilter.GaussianBlur(40)))
    image.paste(body, (x, SCREEN_TOP), mask)
    return image


def main(shots, output):
    missing = []
    for name, (scene, texts) in SLIDES.items():
        for language, (headline, subline) in texts.items():
            path = os.path.join(shots, language, name + ".png")
            if not os.path.exists(path):
                missing.append(path)
                continue
            os.makedirs(os.path.join(output, language), exist_ok=True)
            # App Store Connect takes no alpha channel.
            image = slide(Image.open(path).convert("RGB"), scene, headline, subline)
            image.save(os.path.join(output, language, name + ".jpg"), quality=93, subsampling=0)
    if missing:
        sys.exit("missing screenshots: " + ", ".join(missing))


if __name__ == "__main__":
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    main(*sys.argv[1:])
