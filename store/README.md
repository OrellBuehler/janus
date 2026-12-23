# App Store images

The images for the 6.9 inch slot of the App Store (1320 x 2868) in English and German. App Store Connect scales them down for the smaller iPhones.

Run the workflow **Store Screenshots** and download its artifacts:

```bash
gh workflow run store-screenshots.yml
gh run download <run id> -n store-images -D store-images              # with captions, for App Store Connect
gh run download <run id> -n store-screenshots -D store-screenshots    # the bare screens
```

`JanusUITests/StoreScreenshots.swift` fills a library and takes the screenshots on a Pro Max simulator. The simulator has no camera: the app shows the photos of `demo/` instead (`-demo <folder>`, `DemoPictures`). `captions.py` puts the screenshots into a phone below a headline. It runs anywhere with Pillow, so a caption can be changed without a new run of the simulator:

```bash
python3 store/captions.py store-screenshots store-images
```

## Header and search results

The product page has two more images, under **Header and Search Results** in App Store Connect: the header (3840 x 1646) and the search results image (3840 x 2560). `artwork.py` draws both for each language from the same screenshots: mark and name, the headline of the first screenshot and three phones on Paper. The workflow puts them into `store-images` next to the screenshots, as `<language>/header.png` and `search.png`; without a simulator:

```bash
python3 store/artwork.py store-screenshots store-images
```

Every device crops them differently. What matters stays in the safe area that all of them show: 1646 x 661 in the middle of the header, 2168 x 1030 in the middle of the search results image. The text stands in it, and so does the top half of the large phone.

## Demo photos

Each folder in `demo/` is a scene: `back.jpg` is what the back camera sees, `front.jpg` what the front camera sees, both upright in 1080 x 1920. To show other pictures, replace the files. Side by side and stacked layouts show only the middle, so the subject belongs there.

Every picture in a screenshot needs its rights cleared for the App Store. A recognisable person has to agree, whatever the licence of the photo says. That is why the front camera sees a dog.

The face search finds people, not dogs: `05-follow-face` shows the buttons with "Follow the face" switched on, and the small picture keeps its own section. A photo of someone who agrees to it as `front.jpg` of that scene would show it following.

All photos come from Wikimedia Commons and are dedicated to the public domain ([CC0 1.0](https://creativecommons.org/publicdomain/zero/1.0/)). They were cropped and scaled.

| File | Source | Photographer |
| --- | --- | --- |
| `lake/back.jpg` | [Lady Lake](https://commons.wikimedia.org/wiki/File:Lady_Lake_(Unsplash).jpg) | Holly Mandarich |
| `lake/front.jpg` | [Boxer dog 02](https://commons.wikimedia.org/wiki/File:Boxer_dog_temperature_regulation,_Iran,_Mostafa_Meraji_02.jpg) | Mostafa Meraji |
| `shore/back.jpg` | [The Wind off the mountain](https://commons.wikimedia.org/wiki/File:The_Wind_off_the_mountain_(Unsplash).jpg) | Ezra Jeffrey |
| `shore/front.jpg` | [Boxer dog 01](https://commons.wikimedia.org/wiki/File:Boxer_dog_temperature_regulation,_Iran,_Mostafa_Meraji_01.jpg) | Mostafa Meraji |
| `road/back.jpg` | [Flight Over Sea Cliff Bridge](https://commons.wikimedia.org/wiki/File:Flight_Over_Sea_Cliff_Bridge_(Unsplash).jpg) | Benjamin Punzalan |
| `road/front.jpg` | [A female boxer dog 08](https://commons.wikimedia.org/wiki/File:A_female_boxer_dog_in_Iran_%D9%80_Mostafa_Meraji_Canon_Photography_08.jpg) | Mostafa Meraji |
| `snow/back.jpg` | [Snowy mountains in sunlight](https://commons.wikimedia.org/wiki/File:Snowy_mountains_in_sunlight_(Unsplash).jpg) | Michelle Spencer |
| `snow/front.jpg` | [Boxer dog in Iran](https://commons.wikimedia.org/wiki/File:Boxer_dog_in_iran.jpg) | Mostafa Meraji |

The captions are set in [Inter](https://github.com/rsms/inter) (SIL Open Font License, `fonts/OFL.txt`).
