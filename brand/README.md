# Janus brand files

The mark is two letters J standing back to back, each with a lens for an eye: the two faces of Janus, the Roman god of doorways, looking opposite ways. The large face is the back camera, the small one in Ember the front camera.

Every file here and the app icon set are written by `python3 brand/build.py` (needs Pillow). Change the geometry or the colours in the script, run it, and commit the result; CI runs `brand/build.py --check`. Never edit the generated files by hand.

## Geometry

In a 256 unit box, both faces stand on the baseline y = 204 with 16 units between their stems. Back face: stem from x = 100 to 134, top at 52, stroke 34, inner hook radius 20, lens radius 19. Front face: stem from x = 150 to 174, top at 106, stroke 24, inner hook radius 12, lens radius 13. The front face is drawn slightly heavier than a plain reduction of the back face, so it holds at small sizes. In the 1024 px icons the mark is 600 px wide and centred.

## Colours

| Name | Hex | Use |
| --- | --- | --- |
| Paper | `#F4F1EA` | light ground, back face on dark |
| Ink | `#14161C` | back face on light |
| Night | `#0E1016` | dark ground |
| Ember | `#FF6B3D` | front face, accent colour of the app |

## Files

| File | Use |
| --- | --- |
| `mark.svg` | Bare mark, `currentColor`, one colour. |
| `icon-light.svg`, `icon-light-1024.png` | App icon, default slot. |
| `icon-dark.svg`, `icon-dark-1024.png` | App icon, dark slot. Opaque, so the ground is ours. |
| `icon-tinted.svg`, `icon-tinted-1024.png` | App icon, tinted slot: greyscale on black. |

The PNGs have no alpha channel (App Store Connect rejects icons with one).
