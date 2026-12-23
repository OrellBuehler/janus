<p align="center"><img src="brand/icon-dark-1024.png" width="128" alt="Janus icon"></p>

# Janus

A native iOS camera app that records the front and the back camera at the same time: as picture in picture, side by side or stacked, in one composited file or as two files that can be recomposited later. Swift, UIKit, AVFoundation and Metal; no third-party code.

Free on the App Store as [Janus: Dual Camera](https://apps.apple.com/app/id6847312414). iPhone 15 Pro and newer, iOS 26.

## What it does

- Dual capture with `AVCaptureMultiCamSession`. The app asks the device which formats it can run on both cameras at once (resolution, frame rate, SDR or 10-bit HLG) and never assumes a table.
- Three layouts, each movable and resizable, also while recording. The small picture can be tall, square or wide, a square or wide one up to the full width, and stays where it is dropped; near an edge it attaches to the margin.
- Zoom with the buttons above the shutter (0.5, 1, 2 and the telephoto factor of the phone) or with a pinch on the large picture. The back camera switches to its ultra-wide or telephoto lens for it. Where the phone runs several of these lenses as one camera, also beside the second one, the zoom goes from one to the next without a gap, during a recording too. Otherwise a recording keeps its lens and zooms it digitally. Each camera keeps its own zoom through a swap. With one camera shown twice the large picture is cropped instead.
- A tap on the small picture chooses which part of its camera it shows: drag and pinch inside it, or jump to the top, the center or the bottom (left and right when the phone is held sideways).
- The small picture can follow the face in it: it keeps the face near its middle, moves calmly, and drifts back when the face is gone. Settings > Small picture > Follow the face switches it on; the face button where the section is chosen switches it for the layout on screen, also afterwards in the editor, which then looks for the face in the file. Dragging the section by hand ends it.
- Exposure like in the system camera: a tap on a picture focuses and measures the light there, and a drag up or down makes it brighter or darker until the scene changes. Touch and hold locks focus and exposure there, also through the start of a recording, until the next tap. The EV button opens a dial from -2 to +2 that holds for both cameras, also while recording.
- The second picture comes from the front camera, an ultra-wide or telephoto back lens (when the phone can run it together with the main camera), or the same camera, back or front, shown twice.
- Two save modes: one composited HEVC file, or one file per camera plus a JSON sidecar with every layout change. A two-file recording can be exported later with the recorded layout or a new one; the export screen previews the result and lets the small picture be placed. With one camera shown twice the second mode saves one clean file and the sidecar; the export adds the small picture.
- Front and back sound if you want it (Settings > Sound > Microphone): the microphone records one sound facing each way. A composited file follows the large picture and keeps the other side low (both alike side by side), two files get one side each, and the editor can play the front, the back or both. With another back lens, one camera shown twice, single mode or an external microphone the sound comes from all around, as before. It also takes over for the rest of a recording if front and back drop out.
- Automatic cuts: for a two-file recording with front and back sound, one tap in the editor makes the picture of whoever is speaking the large one, calm, normal or lively. It goes by loudness alone, so a gust or someone turning away can mislead it, and the paces differ mainly when turns are short. The cuts are ordinary layout marks on the timeline and can be changed or removed.
- The default format is 4K at 30 frames in SDR. 60 frames and 10-bit HLG are choices in Settings.
- Video quality in five steps, from about 15 to 50 Mbit/s for 4K 30 in SDR.
- Video stabilization, off by default, for steadier videos with a slightly narrower picture. A camera or a format that cannot take it runs without.
- Save location, off by default: photos and videos keep where they were taken, in the files, the copy in Photos and later exports. Anyone who gets such a file can see the place.
- Heat and battery: a lighter preview format while nothing records (a recording switches to the selected format first), cameras that pause after two minutes without a touch and while the library is open, and a hot recording that lowers its frame rate instead of stopping.
- Single-camera mode for formats that dual capture cannot reach.
- A torch button for the light beside the back camera, also during a recording, and a self-timer before videos and photos: 3, 5 or 10 seconds, or any number of seconds up to a minute.
- The volume buttons and Camera Control start and stop a recording or take a photo. A grid of thirds and a level can be switched on over the preview; neither shows in what is recorded.
- The small picture has a resize handle on its corner, shape shortcuts (vertical, square, horizontal), and a configurable look: corner rounding from a rectangle to a circle and a soft, fading edge.
- Dual photos from one photo output per camera, composed in the layout on screen or saved as two files, independent of the video save mode, in a selectable size (largest, up to 12, 8 or 2 MP).
- A photo that is not there yet when the app is left is saved from the video picture of the press: smaller, but of the same moment.

## Layout

| Path | Content |
| --- | --- |
| `JanusKit/` | Swift package without Apple frameworks: layout model and gestures, format selection, capability table, sidecar, thermal policy. Builds and tests on Linux. |
| `Janus/` | The app. `Capture/` cameras and the engine, `Render/` Metal compositor and preview, `Record/` writers, `Recompose/` export, `UI/` screens, `Support/` settings, library, diagnostics. |
| `JanusTests/`, `JanusUITests/` | Simulator tests. The simulator has no camera, so the app runs on a synthetic frame source there. |
| `docs/` | The website: <https://orellbuehler.github.io/janus/>. |
| `brand/` | Icon masters and their generator, see `brand/README.md`. |
| `store/` | App Store images: demo photos and captions, see `store/README.md`. |
| `project.yml` | XcodeGen project. `Janus.xcodeproj` is generated and not committed. |
| `.github/` | CI and release workflows, the Xcode runner setup action, Dependabot. |

## Build

```bash
brew install xcodegen
xcodegen generate
open Janus.xcodeproj
```

The pure logic needs no Mac:

```bash
cd JanusKit && swift test
```

## CI

| Workflow | Runs on | Does |
| --- | --- | --- |
| `ios.yml` | pull requests, pushes to `main`, manual run | SwiftFormat lint and brand file check and JanusKit tests on Linux, then one macOS job, `ios-tests`: simulator and device builds, unit and UI tests on a simulator. A change of only `docs/`, `brand/`, `store/` or Markdown files in the root runs no macOS job in this workflow (a push to `main` is compared with the last green push run). `ios-gate` is the always-reporting required check. |
| `release.yml` | published GitHub release, manual run | Signed build to TestFlight, see below. |
| `codeql-swift.yml` | pushes to `main`, weekly | CodeQL for Swift. |
| `security.yml` | pull requests, pushes to `main`, weekly | Gitleaks and Trivy. |
| `store-screenshots.yml` | manual run, pull requests that change it | App Store images in English and German, see [store/README.md](store/README.md). |
| `pages.yml` | pushes to `main` that change `docs/` | Publishes the website in `docs/` to GitHub Pages. |

Actions are pinned to commit SHAs with a version comment.

## Release

Publishing a GitHub release (tag such as `v1.0.1`) builds that version and uploads it to TestFlight. Starting the workflow by hand with a `version` builds the chosen branch, which is how test builds reach a phone. Once a version is released, Apple only accepts uploads with a higher one. The build number is the workflow run number.

The job archives with App Store Connect API key cloud signing, revokes the development certificates that created, exports with manual signing (Apple Distribution certificate and the stored profile), verifies the signature and uploads with `altool`.

| Secret | Content |
| --- | --- |
| `APP_STORE_CONNECT_API_KEY_BASE64` | The `.p8` API key: `openssl base64 -A -in AuthKey_XXXXXXXXXX.p8 \| gh secret set APP_STORE_CONNECT_API_KEY_BASE64` |
| `APP_STORE_CONNECT_KEY_ID` | Key ID of that key |
| `APP_STORE_CONNECT_ISSUER_ID` | Issuer ID of the App Store Connect team |
| `APPLE_TEAM_ID` | Apple Developer team ID |
| `IOS_DIST_CERT_P12_BASE64` | Apple Distribution certificate with private key: `openssl base64 -A -in dist.p12 \| gh secret set IOS_DIST_CERT_P12_BASE64` |
| `IOS_DIST_CERT_PASSWORD` | Password of the `.p12` |
| `IOS_PROFILE_APP_BASE64` | App Store provisioning profile for `ch.orellbuehler.janus`, named exactly `Janus App Store`: `openssl base64 -A -in Janus_App_Store.mobileprovision \| gh secret set IOS_PROFILE_APP_BASE64` |

One-time setup: register the App ID `ch.orellbuehler.janus`, create the app in App Store Connect and create the profile `Janus App Store` with the Apple Distribution certificate. The app needs no capabilities.

## Diagnostics

Settings → Diagnostics shows what the device reported: the capability tables for SDR and HDR, the active format with its hardware cost, dropped frames and the session log. The log also records what each camera runs, the session cost with and without photo outputs, how long each format switch and the start of a recording took, which cameras the phone runs together, how long each change of the back camera took and for how long the front picture stood still, why the system reported heat, and battery, heat and brightness once a minute. The share button exports it as JSON through the share sheet; it holds the last 500 events of the running app.

## License

[MIT](LICENSE)
