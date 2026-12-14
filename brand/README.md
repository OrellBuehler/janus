# Janus brand files

The mark is two lenses: the back lens as a ring, and the smaller front lens that bites into it with a clear gap. It is the two faces of Janus and the picture-in-picture of the app at once.

Every file here and the app icon set are written by `python3 brand/build.py` (needs Pillow). Change the geometry or the colours in the script, run it, and commit the result; CI runs `brand/build.py --check`. Never edit the generated files by hand.

## Geometry

In a 256 unit box: back lens centred at (106, 106), outer radius 84, hole radius 44. Front lens centred at (184, 184), radius 44, hole radius 17. The clear space around the front lens is a circle of radius 58, so the gap is 14 units. In the 1024 px icons the mark is 600 px wide and centred.

## Colours

| Name | Hex | Use |
| --- | --- | --- |
| Paper | `#F4F1EA` | light ground, back lens on dark |
| Ink | `#14161C` | back lens on light |
| Night | `#0E1016` | dark ground |
| Ember | `#FF6B3D` | front lens, accent colour of the app |

## Files

| File | Use |
| --- | --- |
| `mark.svg` | Bare mark, `currentColor`, one colour. |
| `icon-light.svg`, `icon-light-1024.png` | App icon, default slot. |
| `icon-dark.svg`, `icon-dark-1024.png` | App icon, dark slot. Opaque, so the ground is ours. |
| `icon-tinted.svg`, `icon-tinted-1024.png` | App icon, tinted slot: greyscale on black. |

The PNGs have no alpha channel (App Store Connect rejects icons with one).
