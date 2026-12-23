# Janus

Native iOS dual-camera app: front and back camera at once, composited live with Metal. Swift 6 language mode, UIKit, iOS 26, iPhone only, no third-party dependencies. The README has the overview, CI and the release process.

## Commands

```bash
cd JanusKit && ~/.local/share/swift-6.4/usr/bin/swift test   # pure logic, runs on Linux
swiftformat .                                                # fix formatting; CI runs it with --lint
python3 brand/build.py                                       # after changing the icon; CI runs --check
```

## The app is compile-gated by CI

There is no Mac. Only `JanusKit` compiles locally. Push, then read the checks of `ios.yml`: `lint` and `core-tests` first, then `ios-tests`, the one macOS job (build with the tests for the simulator, build for the device SDK, unit tests, UI tests). Failed tests upload `ios-test-results` (xcresult bundles). `ios-tests` is skipped when nothing that changed can touch the app (`scripts/ios/needs-mac.sh`; on `main`, changed since the last green push run): a folder that a build or a test starts to read has to leave that list.

- Put every rule that needs no Apple framework into `JanusKit` and test it there. The app targets should only adapt AVFoundation, Metal and UIKit to it.
- The pipeline classes (`CaptureEngine`, `Compositor`, recorders, frame sources) are `@unchecked Sendable` and confined to one serial queue. Do not add locks around queue-confined state; do not touch it from the main thread. What the main thread shares with the engine (layout, exposure, preview layer, snapshot) is behind the engine's lock.
- `CVPixelBuffer` and `CMSampleBuffer` are not `Sendable`: wrap them (`CameraFrame`, `AudioSample`, `Unchecked`) before they cross a closure.
- Split expressions the compiler cannot type-check in time; that failure shows up only in CI.

## The camera only exists on a device

The simulator has no camera, so `AppEnvironment.makeSource` gives the app `SyntheticFrameSource` there: two test patterns behind the same `FrameSource` protocol as `MultiCamFrameSource`. Everything after the source is tested in CI. What only a device can show (real formats, hardware cost, HDR in dual mode, rotation angles, thermal behaviour, interruptions) is checked by the user through a TestFlight build and the Diagnostics export. Say so when a change touches those parts.

## Rules of the pipeline

- Formats are never hard-coded. `FormatSelector.plan` orders candidates, the source applies the first whose `hardwareCost` is at most 1.
- Camera buffers stay in sensor orientation. Rotation is a per-camera quarter-turn count applied in the shader (and as the track transform of a raw file), never `videoRotationAngle` on a data output.
- While nothing records, the session runs the lighter format of `PreviewPolicy` (at most 1080p 30, same range). A recording switches to the full format first and the engine returns to the preview format afterwards; `EngineSnapshot.active` always is the format a recording uses. Photos come from one `AVCapturePhotoOutput` per camera and need no switch; without photo outputs (simulator, or a format whose cost they would break) a photo is a grab of the video frame and switches like a recording. A photo asked for while the session is being set up waits for it, and right after a start of the session also for exposure, white balance and focus.
- Formats that were tried are remembered (`KnownFormats`, stored per device and iOS version by `CapabilityCache`). A known format is applied in one configuration block without stopping the session; a new one goes through the slow trial in `firstUsable`. Another back camera is exchanged in that block (only its input and what hangs on it: front camera, its photo output, microphone and running session stay, and a camera that already runs the format is not set again), and what is new for it is tried on the running session first. The engine keeps the pictures for it and the front camera draws the screen. Raise `CapabilityCache.scheme` when the way of measuring changes.
- `suspend`/`resume` follow the app, `hold`/`release` a screen that covers the cameras; held cameras stay off when the app comes back.
- A photo that is not there yet when the app is left is saved from the video picture of the press, smaller but of the same moment. Nothing is rendered or encoded in the background: `sceneWillResignActive` (`prepareToLeave`) makes that fallback for every photo that is not written yet, `sceneDidEnterBackground` waits for it (bounded, iOS allows the GPU until that method returns), and `suspend` only writes it.
- Front and back sound needs the built-in microphone and the front camera as second picture (`SoundPlan`), and `Sidecar.sound` says that a recording has it: with two files each file holds its own side. Live mix, export (`SoundMixer`) and the editor's `AVAudioMix` take their gains from one `SoundCurve`. Holes in a side are filled with silence before the writer sees them, or the two sides drift apart. A recording that loses them (`SoundWatch`: another microphone, or both sides silent) gets the sound from all around for the rest of it, the one time the session is rewired while recording: those samples carry no side, both files take them (`Sidecar.soundSharedFrom`) and the composited mix takes them once (`SoundMixer.takeOver`).
- Zoom is the cameras' `videoZoomFactor`, decided by `ZoomPolicy`; only one camera shown twice crops the large picture instead, so a large pane carries no crop zoom otherwise. The main back picture runs a `BackCamera`: a virtual camera of the phone where the system allows it beside the second camera and gives up nothing any of its lenses could be asked for: format, stabilization, size of photos and a lighter preview format (`CameraPick`), else the single lens. What the wide lens cannot have is not asked of the others, and the choice is the same whichever lens is wanted. Which ones exist is asked of the phone, never assumed. Within a virtual camera a lens change is only a zoom (also while recording, and with the lens switching restricted to zoom changes); another camera has to be exchanged in the session, never while recording and only when a gesture, a recording or a pause of the app ends. A virtual camera that cannot be wired or set is left out while the app runs, unless nothing at all runs or the formats are forgotten. `FormatKey` and `UnpairableCameras` carry the camera; the capability table describes the wide lens. An exchange is one zoom movement: the running camera glides towards the target, the new one starts where that ends (`ZoomHandover`) and glides on. Sources are given the zoom as it is shown, relative to the wide lens.
- Automatic cuts only change which picture is large (`LayoutTimeline.showingLarge`), so position, size and shape stay. `Sidecar.autoCut.before` brings the pictures back. While there is a record, "Everywhere" and a move recorded during playback keep which picture is large (`setEverywhere(_:keeping:)`, `recordKeepingLarge`); only "Original" drops it. `SpeakerDetector` compares the levels of the two sides, never a level alone; tune it against the simulated conversations of its tests.
- The editor's two analyses, faces and sound, can run at once: Export and the screen lock wait for both (`isAnalysing`), and what an action came to stays in the status line next to what still runs.
- A hot recording is never reconfigured: from `.serious` the engine only caps the frame rate live (`FrameSource.capFrameRate`), and the normal rate returns when nothing records and the heat is gone.
- `ExposureControl` (behind the engine's lock) is the dial for all cameras plus one tapped place (`spot`, in sensor coordinates) with its own bias. The place ends with a scene change (not when it is locked), other cameras or a pause of the cameras; the dial stays until the app ends. The source applies it on the running session and again after each format change. A locked camera runs on shutter and ISO set by hand (`LockedExposure` works them out for the limits of each format), because the bias has no effect there and a locked mode does not carry over to another format. A virtual camera takes no shutter and ISO: it is locked as it is, where the bias works, and after a format change it measures again and its bias takes back the difference (`LockedExposure.correction`). While it holds such a lock the engine keeps the full format and takes a new heat ceiling at once, so that no other format comes with a recording.
- The torch belongs to the back camera, not to the session. `TorchControl` (JanusKit) is the rule of both sources: a light only with that camera in a running session, and one that went out does not come back by itself. The source asks again after each format change; `stop` and a session that stays dead put it out.
- Every shot goes through `CaptureViewController.press` (shutter, photo button, hardware buttons), so the self-timer holds for all of them. `Countdown` never lets a wait stop a recording. A wait is at most a minute (`SelfTimer.longest`) and keeps the screen awake. A new screen or sheet over the cameras must reach `takesCaptureButtons` (`cover`, `setChoosingLayout`), or the volume buttons are swallowed under it.
- iOS mutes haptics while the microphone is live: the capture screen allows them only outside a recording, so that none ends up in the sound.
- One `LayoutState` (normalised 0 to 1) drives preview, composited recording, the sidecar and recomposition.
- A small picture that follows a face only has the flag in its layout (`Pane.followsFace`). The section is resolved where it is drawn with `LayoutState.following`: live from `FaceTracking`, for files from the sidecar's `faceTracks` through `FacePaths`. Never write the resolved section into the shared layout or the event log on each frame, and search for faces off the pipeline queue. A replay has to move as the screen did: the tracker keeps what it knows while the flag is off and forgets it only when cameras or their turns change, and at the start of a recording for a camera that is not followed.
- `.back` and `.front` in a layout are the first and second picture, not always the two cameras. With `SecondSource.same` one camera (`AppSettings.sameCamera`, `shownTwice` in the engine) fills both, and its clean recording is one file that the sidecar names twice.
- Layouts are stored for an upright canvas (`LayoutState.upright`); when the canvas turns, the engine turns the small picture with it.
- The compositor works on biplanar video-range YCbCr in and out (`420v` for SDR, `x420` for HLG) and composes in the signal's own encoding: a recorded frame is drawn straight into the luma and chroma planes of the output, the preview into a small RGB texture. `ColorCoding` in JanusKit and `Shaders.metal` must agree.
- A recording always ends as a playable file: every path that stops capture goes through `CaptureEngine.finishRecording`.
- Stabilized frames arrive later than the sound with the same timestamps, and the preview format stabilizes the same cameras as the recording format so the picture does not jump. While a camera is stabilized a recording begins at the tap (`Recorder.start(at:)`), waits at the stop for the frames from before it (`StopDrain`, bounded) and pairs the two cameras by time of capture (`FramePairing`). The pairing only holds a few frames back: when `ArrivalDelays` shows the two cameras more frames of the recording format apart than that (`FramePairing.bridges`), both of them run without stabilization when used together, for that back camera and recording formats of that frame rate and higher (`UnpairableCameras`). `CapabilityCache` remembers this like the formats. A composited recording then mixes front and back sound only up to its latest picture (`SoundMixer.limit`), so that a change of the layout is heard where it is seen. What the pairing releases at once after a stall is all recorded (`PictureLine` lets more than the usual three be on their way), and only the newest is previewed.
- A capture takes the last position only through `PositionPolicy` and never waits for a better one. Coordinates never go into Diagnostics.
- The export's writer works offline and takes the sound seconds ahead of the pictures: never wait for one input alone or feed the sound only up to the last picture, `TrackFeed.step` says what it gets next. The simulator exports in real-time mode, so a stall there shows up only on a device (or in a small macOS program, whose `AVAssetWriter` stalls the same way).
- A writer closes a gap inside the recorded sound, so everything after it moves forward; only a late start keeps its place. The `record` log line shows gaps and dropped samples.
- The sidecar is a file format: new fields are optional when decoding, and a breaking change bumps `Sidecar.currentVersion`.

## Strings

English and German (`Janus/en.lproj`, `Janus/de.lproj`), always both, read through `L10n`. German uses Swiss spelling (ss, no eszett). No hardcoded UI text.

## UI tests

Launched with `-uitest` (default settings, empty library, no Photos access). They find elements by `accessibilityIdentifier`; `capture.preview` carries the layout as its accessibility value. Update the tests when an identifier changes.

`StoreScreenshots` is skipped there: the workflow `store-screenshots.yml` runs it with the photos of `store/demo` in front of the cameras (`-demo`, `-keepLibrary`) and makes the App Store images from it. A change of a screen, its identifiers or a feature named in `store/captions.py` needs a new run; see `store/README.md`.

## Privacy manifest

A new use of a required reason API (user defaults, file timestamps, boot time, disk space, active keyboards), also in `JanusKit`, needs its entry and reason in `Janus/PrivacyInfo.xcprivacy`. File dates and the amount of free space do not go into the diagnostics log, which can be exported.

## Git

Lowercase imperative commit messages, no attribution lines. Stage files by path. Signing material is gitignored and must never be committed.
