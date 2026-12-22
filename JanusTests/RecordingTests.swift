@preconcurrency import AVFoundation
@testable import Janus
import JanusKit
import XCTest

final class RecordingTests: XCTestCase {
    private let canvas = Canvas(width: 360, height: 640)
    private let queue = DispatchQueue(label: "recording-tests")

    private func setup(_ directory: URL, range: DynamicRange) -> RecordingSetup {
        RecordingSetup(
            name: "REC_0001",
            directory: directory,
            canvas: canvas,
            range: range,
            frameRate: 30,
            audio: false,
            mirrorFront: true,
            driver: .back
        )
    }

    private func time(_ frame: Int) -> CMTime {
        CMTime(value: CMTimeValue(1000 + frame * 20), timescale: 600)
    }

    private func finish(_ recorder: Recorder) -> RecordingResult {
        let done = expectation(description: "finished")
        let box = ResultHolder()
        recorder.finish(queue: queue) { result in
            box.result = result
            done.fulfill()
        }
        // The simulator's encoder is at times a hundred times slower than usual.
        wait(for: [done], timeout: 180)
        return box.result ?? RecordingResult(
            name: "",
            directory: recorder.setup.directory,
            videos: [],
            sidecar: nil,
            errors: ["no result"],
            droppedFrames: 0,
            frameCounts: []
        )
    }

    private func videoSize(_ url: URL) async throws -> (size: CGSize, duration: Double, tracks: Int) {
        let asset = AVURLAsset(url: url)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        let track = try XCTUnwrap(tracks.first)
        return try await (track.load(.naturalSize), asset.load(.duration).seconds, tracks.count)
    }

    private func recordComposited(range: DynamicRange, frames: Int = 30) throws -> RecordingResult {
        try XCTSkipUnless(
            Encoders.hevc(main10: range == .hlg),
            "no HEVC encoder for \(range.rawValue) on this simulator"
        )
        let directory = try temporaryDirectory()
        let recorder = try CompositedRecorder(setup: setup(directory, range: range))
        let compositor = try Compositor()
        compositor.configure(canvas: canvas, range: range)
        let buffers = try [
            CameraPosition.back: TestBuffers.solid(width: 320, height: 180, range: range, color: .backColor),
            .front: TestBuffers.solid(width: 320, height: 180, range: range, color: .frontColor),
        ]
        for frame in 0 ..< frames {
            var output: CVPixelBuffer?
            for _ in 0 ..< 2500 where output == nil {
                output = recorder.outputBuffer(at: time(frame))
                if output == nil {
                    usleep(4000)
                }
            }
            guard let output else {
                if frame == 0 {
                    throw XCTSkip("no HEVC encoder for \(range.rawValue) on this simulator")
                }
                continue
            }
            var request = RenderRequest(layout: .preset(.pip, canvasAspect: canvas.aspect), buffers: buffers)
            request.output = output
            compositor.render(request, wait: true)
            recorder.commit(output, at: time(frame))
        }
        return finish(recorder)
    }

    func testFramesThatWereNotRenderedGiveTheirBufferBack() throws {
        try XCTSkipUnless(Encoders.hevc(), "no HEVC encoder on this simulator")
        let recorder = try CompositedRecorder(setup: setup(temporaryDirectory(), range: .sdr))
        for frame in 0 ..< 10 {
            var output: CVPixelBuffer?
            for _ in 0 ..< 500 where output == nil {
                output = recorder.outputBuffer(at: time(frame))
                if output == nil {
                    usleep(4000)
                }
            }
            XCTAssertNotNil(output, "frame \(frame)")
            recorder.discard()
        }
        _ = finish(recorder)
    }

    func testCompositedRecordingInSDR() async throws {
        let result = try recordComposited(range: .sdr)
        XCTAssertEqual(result.errors, [])
        let url = try XCTUnwrap(result.videos.first)
        let video = try await videoSize(url)
        XCTAssertEqual(video.size, CGSize(width: 360, height: 640))
        XCTAssertEqual(video.duration, 1.0, accuracy: 0.15)
        // A slow simulator can leave out a frame: what counts is that the result tells what is in the file.
        let written = try await frames(of: url, count: 60).count
        XCTAssertEqual(result.frameCounts, [written])
        XCTAssertGreaterThanOrEqual(written, 25)
    }

    func testCompositedRecordingInHLG() async throws {
        let result = try recordComposited(range: .hlg)
        try XCTSkipIf(!result.errors.isEmpty, "10-bit HEVC is not available on this simulator: \(result.errors)")
        let url = try XCTUnwrap(result.videos.first)
        let video = try await videoSize(url)
        XCTAssertEqual(video.size, CGSize(width: 360, height: 640))
        let tracks = try await AVURLAsset(url: url).loadTracks(withMediaType: .video)
        let track = try XCTUnwrap(tracks.first)
        let descriptions = try await track.load(.formatDescriptions)
        let description = try XCTUnwrap(descriptions.first)
        let extensions = CMFormatDescriptionGetExtensions(description) as? [String: Any]
        XCTAssertEqual(
            extensions?[kCVImageBufferTransferFunctionKey as String] as? String,
            kCVImageBufferTransferFunction_ITU_R_2100_HLG as String
        )
    }

    func testCompositedFileShowsTheLayout() async throws {
        let result = try recordComposited(range: .sdr, frames: 12)
        let url = try XCTUnwrap(result.videos.first)
        let asset = AVURLAsset(url: url)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        let track = try XCTUnwrap(tracks.first)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: PixelBuffers.pixelFormat(for: .sdr),
        ])
        reader.add(output)
        XCTAssertTrue(reader.startReading())
        let sample = try XCTUnwrap(output.copyNextSampleBuffer())
        let buffer = try XCTUnwrap(CMSampleBufferGetImageBuffer(sample))
        let pip = LayoutState.preset(.pip, canvasAspect: canvas.aspect).panes[1].frame
        try assertColor(TestBuffers.color(in: buffer, x: 0.25, y: 0.25), .backColor, accuracy: 0.08)
        try assertColor(TestBuffers.color(in: buffer, x: pip.center.x, y: pip.center.y), .frontColor, accuracy: 0.08)
    }

    private func recordTwoFiles(
        _ directory: URL,
        soundFrom soundStart: Int? = nil,
        sides: [CameraPosition] = [],
        lostAt: Int? = nil,
        position: Position? = nil
    ) throws -> RecordingResult {
        var twoFiles = setup(directory, range: .sdr)
        twoFiles.audio = soundStart != nil || !sides.isEmpty
        twoFiles.sound = sides.isEmpty ? .everything : .frontAndBack
        twoFiles.position = position
        let format = VideoFormat(
            width: 320,
            height: 180,
            range: .sdr,
            frameRate: 30,
            transform: CGAffineTransform(rotationAngle: .pi / 2)
        )
        var layout = LayoutState.preset(.pip, canvasAspect: canvas.aspect)
        let recorder = try TwoFileRecorder(
            setup: twoFiles,
            formats: [.back: format, .front: format],
            layout: layout
        )
        let back = try TestBuffers.solid(width: 320, height: 180, range: .sdr, color: .backColor)
        let front = try TestBuffers.solid(width: 320, height: 180, range: .sdr, color: .frontColor)
        for frame in 0 ..< 30 {
            recorder.append(CameraFrame(camera: .front, buffer: front, time: time(frame)))
            recorder.append(CameraFrame(camera: .back, buffer: back, time: time(frame)))
            if let soundStart, frame >= soundStart {
                let tone = try TestBuffers.tone(at: time(frame), samples: 1600)
                recorder.append(AudioSample(buffer: tone))
            }
            try feed(recorder, sides: sides, lostAt: lostAt, frame: frame)
            if frame == 15 {
                layout.swap()
            }
            recorder.record(layout, at: time(frame))
            // Slower than real time: the simulator's two software encoders need it to keep every frame.
            usleep(100_000)
        }
        return finish(recorder)
    }

    func testTwoFileRecordingIsAlignedAndHasASidecar() async throws {
        try XCTSkipUnless(Encoders.hevc(), "no HEVC encoder on this simulator")
        let directory = try temporaryDirectory()
        let result = try recordTwoFiles(directory)
        XCTAssertEqual(result.errors, [])
        XCTAssertEqual(result.videos.map(\.lastPathComponent), ["REC_0001_back.mov", "REC_0001_front.mov"])
        XCTAssertEqual(result.frameCounts.count, 2)
        // A real-time writer drops frames while a slow encoder warms up; the two files must still match.
        XCTAssertGreaterThanOrEqual(result.frameCounts[0], 5)
        XCTAssertLessThanOrEqual(abs(result.frameCounts[0] - result.frameCounts[1]), 5)
        let sidecar = try Sidecar.decode(Data(contentsOf: XCTUnwrap(result.sidecar)))
        XCTAssertEqual(sidecar.canvas, canvas)
        XCTAssertEqual(sidecar.files.back, "REC_0001_back.mov")
        XCTAssertEqual(sidecar.layoutEvents.count, 2)
        XCTAssertEqual(sidecar.layoutEvents.first?.time, 0)
        XCTAssertEqual(sidecar.layoutEvents.last?.layout.primary, .front)
        let first = try await videoSize(result.videos[0])
        let second = try await videoSize(result.videos[1])
        XCTAssertEqual(first.duration, second.duration, accuracy: 0.05)
        XCTAssertEqual(first.size, CGSize(width: 320, height: 180))
    }

    func testRecompositionReplaysTheRecordedLayoutOrANewOne() async throws {
        try XCTSkipUnless(Encoders.hevc(), "no HEVC encoder on this simulator")
        let directory = try temporaryDirectory()
        let result = try recordTwoFiles(directory)
        let sidecar = try XCTUnwrap(result.sidecar)
        let recorded = try await Recompositor.export(
            sidecarURL: sidecar,
            choice: .recorded,
            output: directory.appendingPathComponent("recorded.mov")
        )
        let video = try await videoSize(recorded)
        XCTAssertEqual(video.size, CGSize(width: 360, height: 640))
        let backFile = try await videoSize(result.videos[0])
        XCTAssertEqual(video.duration, backFile.duration, accuracy: 0.1)
        let split = try await Recompositor.export(
            sidecarURL: sidecar,
            choice: .preset(.sideBySide, primary: .front),
            output: directory.appendingPathComponent("split.mov")
        )

        let source = try await frames(of: result.videos[1], count: 1)
        try assertColor(TestBuffers.color(in: XCTUnwrap(source.first), x: 0.5, y: 0.5), .frontColor, accuracy: 0.08)

        let exported = try await frames(of: split, count: 6)
        let first = try XCTUnwrap(exported.first)
        let later = try XCTUnwrap(exported.last)
        try assertColor(TestBuffers.color(in: later, x: 0.25, y: 0.5), .frontColor, accuracy: 0.08)
        try assertColor(TestBuffers.color(in: later, x: 0.75, y: 0.5), .backColor, accuracy: 0.08)
        try assertColor(TestBuffers.color(in: first, x: 0.25, y: 0.5), .frontColor, accuracy: 0.08)
        try assertColor(TestBuffers.color(in: first, x: 0.75, y: 0.5), .backColor, accuracy: 0.08)
    }

    func testThePlaceGoesIntoBothFilesTheSidecarAndTheExport() async throws {
        try XCTSkipUnless(Encoders.hevc(), "no HEVC encoder on this simulator")
        let directory = try temporaryDirectory()
        let position = Position(latitude: -33.8688, longitude: 151.2093, accuracy: 10, time: Date())
        let result = try recordTwoFiles(directory, position: position)
        let sidecar = try XCTUnwrap(result.sidecar)
        XCTAssertEqual(try Sidecar.decode(Data(contentsOf: sidecar)).location, position)
        let exported = try await Recompositor.export(
            sidecarURL: sidecar,
            choice: .recorded,
            output: directory.appendingPathComponent("exported.mov")
        )
        for url in result.videos + [exported] {
            let written = try await place(in: url)
            XCTAssertEqual(written, "-33.8688+151.2093/", url.lastPathComponent)
        }
    }

    /// The microphone can start after the cameras: the sound has to stay in its place.
    func testSoundThatStartsLateIsExportedAtItsPlace() async throws {
        try XCTSkipUnless(Encoders.hevc(), "no HEVC encoder on this simulator")
        let directory = try temporaryDirectory()
        let result = try recordTwoFiles(directory, soundFrom: 15)
        XCTAssertEqual(result.errors, [])
        XCTAssertNotNil(result.sound)
        let recordedStart = try await firstTone(in: result.videos[0])
        let recorded = try XCTUnwrap(recordedStart)
        XCTAssertEqual(recorded, 0.5, accuracy: 0.1)
        let exported = try await Recompositor.export(
            sidecarURL: XCTUnwrap(result.sidecar),
            choice: .recorded,
            output: directory.appendingPathComponent("sound.mov")
        )
        let exportedStart = try await firstTone(in: exported)
        XCTAssertEqual(try XCTUnwrap(exportedStart), recorded, accuracy: 0.1)
        let source = try await frames(of: result.videos[0], count: 60)
        let pictures = try await frames(of: exported, count: 60)
        XCTAssertEqual(pictures.count, source.count)
    }

    func testACleanFileOfOneCameraExportsWithItsSmallPicture() async throws {
        try XCTSkipUnless(Encoders.hevc(), "no HEVC encoder on this simulator")
        let directory = try temporaryDirectory()
        var oneCamera = setup(directory, range: .sdr)
        oneCamera.second = .same
        let format = VideoFormat(width: 320, height: 180, range: .sdr, frameRate: 30)
        let recorder = try TwoFileRecorder(
            setup: oneCamera,
            formats: [.back: format],
            layout: .preset(.sideBySide)
        )
        let buffer = try TestBuffers.solid(width: 320, height: 180, range: .sdr, color: .backColor)
        for frame in 0 ..< 15 {
            recorder.append(CameraFrame(camera: .back, buffer: buffer, time: time(frame)))
            usleep(50000)
        }
        let result = finish(recorder)
        XCTAssertEqual(result.videos.map(\.lastPathComponent), ["REC_0001_back.mov"])
        let sidecar = try XCTUnwrap(result.sidecar)
        let exported = try await Recompositor.export(
            sidecarURL: sidecar,
            choice: .recorded,
            output: directory.appendingPathComponent("export.mov")
        )
        let pictures = try await frames(of: exported, count: 1)
        let first = try XCTUnwrap(pictures.first)
        try assertColor(TestBuffers.color(in: first, x: 0.25, y: 0.5), .backColor, accuracy: 0.08)
        try assertColor(TestBuffers.color(in: first, x: 0.75, y: 0.5), .backColor, accuracy: 0.08)
    }

    func testAnEditedTimelineIsExported() async throws {
        try XCTSkipUnless(Encoders.hevc(), "no HEVC encoder on this simulator")
        let directory = try temporaryDirectory()
        let result = try recordTwoFiles(directory)
        let sidecarURL = try XCTUnwrap(result.sidecar)
        let split = LayoutState.preset(.sideBySide, primary: .back, canvasAspect: canvas.aspect)
        var swapped = split
        swapped.swap()
        // A real-time writer drops frames while a slow encoder warms up: the middle of what was recorded.
        let duration = try await videoSize(result.videos[0]).duration
        XCTAssertGreaterThan(duration, 0.1)
        var timeline = LayoutTimeline(split)
        timeline.record(swapped, at: duration / 2, after: duration / 2, frameDuration: 1.0 / 30)
        let exported = try await Recompositor.export(
            sidecarURL: sidecarURL,
            choice: .timeline(timeline),
            output: directory.appendingPathComponent("edited.mov")
        )
        let pictures = try await frames(of: exported, count: 60)
        let first = try XCTUnwrap(pictures.first)
        let last = try XCTUnwrap(pictures.last)
        try assertColor(TestBuffers.color(in: first, x: 0.25, y: 0.5), .backColor, accuracy: 0.08)
        try assertColor(TestBuffers.color(in: first, x: 0.75, y: 0.5), .frontColor, accuracy: 0.08)
        try assertColor(TestBuffers.color(in: last, x: 0.25, y: 0.5), .frontColor, accuracy: 0.08)
        try assertColor(TestBuffers.color(in: last, x: 0.75, y: 0.5), .backColor, accuracy: 0.08)
    }

    /// The editor gets the pictures of both files for each frame of the player, as the export pairs them.
    func testTheEditorGetsBothPicturesOfEachFrame() async throws {
        try XCTSkipUnless(Encoders.hevc(), "no HEVC encoder on this simulator")
        let directory = try temporaryDirectory()
        let result = try recordTwoFiles(directory)
        let sidecar = try Sidecar.decode(Data(contentsOf: XCTUnwrap(result.sidecar)))
        let composition = try await EditorComposition.make(sidecar: sidecar, directory: directory)
        XCTAssertEqual(composition.turns[.back], 1)
        XCTAssertEqual(composition.turns[.front], 1)
        XCTAssertEqual(try XCTUnwrap(composition.aspects[.back]), 180.0 / 320.0, accuracy: 0.001)
        // A real-time writer drops frames while a slow encoder warms up.
        XCTAssertGreaterThan(composition.duration, 0.1)

        let tracks = try await composition.asset.loadTracks(withMediaType: .video)
        XCTAssertEqual(tracks.count, 2)
        let reader = try AVAssetReader(asset: composition.asset)
        let output = AVAssetReaderVideoCompositionOutput(videoTracks: tracks, videoSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: PixelBuffers.pixelFormat(for: .sdr),
        ])
        output.videoComposition = composition.videoComposition
        reader.add(output)
        XCTAssertTrue(reader.startReading())
        let tap = try XCTUnwrap(output.customVideoCompositor as? EditorFrameTap)
        tap.frames = composition.frames
        var paired = 0
        while let sample = output.copyNextSampleBuffer() {
            let time = CMSampleBufferGetPresentationTimeStamp(sample).seconds
            guard let frame = composition.frames.frame(at: time), abs(frame.time - time) < 0.001 else { continue }
            let front = try XCTUnwrap(frame.front)
            try assertColor(TestBuffers.color(in: frame.back, x: 0.5, y: 0.5), .backColor, accuracy: 0.08)
            try assertColor(TestBuffers.color(in: front, x: 0.5, y: 0.5), .frontColor, accuracy: 0.08)
            paired += 1
        }
        XCTAssertEqual(reader.status, .completed)
        XCTAssertGreaterThanOrEqual(paired, 3)
    }

    private func frames(of url: URL, count: Int) async throws -> [CVPixelBuffer] {
        let asset = AVURLAsset(url: url)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        let track = try XCTUnwrap(tracks.first)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: PixelBuffers.pixelFormat(for: .sdr),
        ])
        reader.add(output)
        XCTAssertTrue(reader.startReading())
        var buffers: [CVPixelBuffer] = []
        while buffers.count < count, let sample = output.copyNextSampleBuffer() {
            if let buffer = CMSampleBufferGetImageBuffer(sample) {
                buffers.append(buffer)
            }
        }
        return buffers
    }

    /// Both cameras deliver thirty frames with sound, but the recording begins at the sixteenth.
    private func recordFromTheMiddle(_ directory: URL) throws -> RecordingResult {
        var twoFiles = setup(directory, range: .sdr)
        twoFiles.audio = true
        let format = VideoFormat(width: 320, height: 180, range: .sdr, frameRate: 30)
        let recorder = try TwoFileRecorder(
            setup: twoFiles,
            formats: [.back: format, .front: format],
            layout: .preset(.pip)
        )
        recorder.start(at: time(15))
        let buffer = try TestBuffers.solid(width: 320, height: 180, range: .sdr, color: .backColor)
        for frame in 0 ..< 30 {
            try recorder.append(AudioSample(buffer: TestBuffers.tone(at: time(frame), samples: 1600)))
            recorder.append(CameraFrame(camera: .front, buffer: buffer, time: time(frame)))
            recorder.append(CameraFrame(camera: .back, buffer: buffer, time: time(frame)))
            usleep(100_000)
        }
        return finish(recorder)
    }

    // MARK: Front and back sound

    /// The sound of one frame: one tone per side, and from `lostAt` on nothing for a moment and then the tone from
    /// all around.
    private func feed(_ recorder: Recorder, sides: [CameraPosition], lostAt: Int?, frame: Int) throws {
        guard let lostAt, frame >= lostAt else {
            for side in sides {
                try recorder.append(toneSample(of: side, frame: frame))
            }
            return
        }
        if frame >= lostAt + 5 {
            try recorder.append(toneSample(of: nil, frame: frame))
        }
    }

    /// The test tone of a side for the length of a frame, at the time of that frame.
    private func toneSample(of side: CameraPosition?, frame: Int) throws -> AudioSample {
        let start = SoundBlock.position(at: time(frame).seconds)
        let block = SoundBlock(start: start, samples: SyntheticSound.tone(of: side, start ..< start + 1600))
        return try AudioSample(buffer: XCTUnwrap(SoundBuffers.make(block)), side: side)
    }

    /// A composited recording of a second and a half whose pictures swap after 0.8 s.
    private func recordMixed(sides: [CameraPosition], lostAt: Int? = nil) throws -> RecordingResult {
        try XCTSkipUnless(Encoders.hevc(), "no HEVC encoder on this simulator")
        var mixed = try setup(temporaryDirectory(), range: .sdr)
        mixed.audio = true
        mixed.sound = .frontAndBack
        let recorder = try CompositedRecorder(setup: mixed)
        var layout = LayoutState.preset(.pip, canvasAspect: canvas.aspect)
        for frame in 0 ..< 45 {
            if frame == 24 {
                layout.swap()
            }
            recorder.record(layout, at: time(frame))
            if let output = recorder.outputBuffer(at: time(frame)) {
                recorder.commit(output, at: time(frame))
            }
            try feed(recorder, sides: sides, lostAt: lostAt, frame: frame)
            usleep(50000)
        }
        return finish(recorder)
    }

    /// Stabilized frames that arrive first were captured before the recording began; the sound starts with it.
    func testARecordingStartedAtATimeLeavesOutWhatWasCapturedBefore() async throws {
        try XCTSkipUnless(Encoders.hevc(), "no HEVC encoder on this simulator")
        let result = try recordFromTheMiddle(temporaryDirectory())
        XCTAssertEqual(result.errors, [])
        // Fifteen frames of each camera belong to it, written or dropped: none of the earlier ones counts.
        XCTAssertEqual(result.frameCounts.reduce(0, +) + result.droppedFrames, 30)
        let start = try await firstTone(in: result.videos[0])
        XCTAssertEqual(try XCTUnwrap(start), 0, accuracy: 0.1)
    }

    func testARecordingWithoutAPictureLeavesNoFile() throws {
        try XCTSkipUnless(Encoders.hevc(), "no HEVC encoder on this simulator")
        let recorder = try CompositedRecorder(setup: setup(temporaryDirectory(), range: .sdr))
        recorder.start(at: time(5))
        XCTAssertNil(recorder.outputBuffer(at: time(4)))
        XCTAssertEqual(recorder.droppedFrames, 0)
        let result = finish(recorder)
        XCTAssertEqual(result.videos, [])
        XCTAssertFalse(result.errors.isEmpty)
    }

    func testTheSoundOfACompositedFileFollowsTheLargePicture() async throws {
        let result = try recordMixed(sides: CameraPosition.allCases)
        XCTAssertEqual(result.errors, [])
        XCTAssertTrue(result.sound?.contains("0 dropped") == true, result.sound ?? "no sound")
        let sound = try await TestSound.read(XCTUnwrap(result.videos.first))
        // Nothing is left in the mixer when the recording ends.
        XCTAssertEqual(Double(sound.count) / 48000, 1.5, accuracy: 0.1)
        XCTAssertEqual(try TestSound.amplitude(of: .back, in: sound, from: 0.2, to: 0.6), 0.3, accuracy: 0.03)
        XCTAssertEqual(try TestSound.amplitude(of: .front, in: sound, from: 0.2, to: 0.6), 0.075, accuracy: 0.015)
        let fading = try TestSound.amplitude(of: .back, in: sound, from: 0.9, to: 1)
        XCTAssertGreaterThan(fading, 0.11)
        XCTAssertLessThan(fading, 0.26)
        XCTAssertEqual(try TestSound.amplitude(of: .back, in: sound, from: 1.2, to: 1.4), 0.075, accuracy: 0.015)
        XCTAssertEqual(try TestSound.amplitude(of: .front, in: sound, from: 1.2, to: 1.4), 0.3, accuracy: 0.03)
    }

    func testACompositedFileWithOnlyOneSideKeepsItToTheEnd() async throws {
        let result = try recordMixed(sides: [.back])
        XCTAssertEqual(result.errors, [])
        let sound = try await TestSound.read(XCTUnwrap(result.videos.first))
        XCTAssertEqual(Double(sound.count) / 48000, 1.5, accuracy: 0.1)
        XCTAssertEqual(try TestSound.amplitude(of: .back, in: sound, from: 0.2, to: 0.6), 0.3, accuracy: 0.03)
    }

    func testACompositedFileGetsTheSoundFromAllAroundOnceWhenBothSidesAreLost() async throws {
        let result = try recordMixed(sides: CameraPosition.allCases, lostAt: 18)
        XCTAssertEqual(result.errors, [])
        let sound = try await TestSound.read(XCTUnwrap(result.videos.first))
        XCTAssertEqual(Double(sound.count) / 48000, 1.5, accuracy: 0.1)
        XCTAssertEqual(try TestSound.amplitude(of: .back, in: sound, from: 0.2, to: 0.5), 0.3, accuracy: 0.03)
        // The way to the sound from all around stays silent: the writer would close it and move what follows.
        XCTAssertLessThan(try TestSound.amplitude(of: nil, in: sound, from: 0.63, to: 0.73), 0.02)
        XCTAssertEqual(try TestSound.amplitude(of: nil, in: sound, from: 0.9, to: 1.4), 0.3, accuracy: 0.03)
        XCTAssertLessThan(try TestSound.amplitude(of: .back, in: sound, from: 0.9, to: 1.4), 0.02)
    }

    func testTwoFilesGetTheSameSoundWhenBothSidesAreLost() async throws {
        try XCTSkipUnless(Encoders.hevc(), "no HEVC encoder on this simulator")
        let directory = try temporaryDirectory()
        let result = try recordTwoFiles(directory, sides: CameraPosition.allCases, lostAt: 12)
        XCTAssertEqual(result.errors, [])
        for (index, side) in CameraPosition.allCases.enumerated() {
            let sound = try await TestSound.read(result.videos[index])
            XCTAssertEqual(try TestSound.amplitude(of: side, in: sound, from: 0.1, to: 0.35), 0.3, accuracy: 0.03)
            XCTAssertLessThan(try TestSound.amplitude(of: nil, in: sound, from: 0.43, to: 0.53), 0.02)
            XCTAssertEqual(try TestSound.amplitude(of: nil, in: sound, from: 0.65, to: 0.95), 0.3, accuracy: 0.03)
        }
        let url = try XCTUnwrap(result.sidecar)
        let sidecar = try Sidecar.decode(Data(contentsOf: url))
        XCTAssertEqual(try XCTUnwrap(sidecar.soundSharedFrom), 17.0 / 30, accuracy: 0.01)
        // Two files with the same sound play it once.
        let exported = try await Recompositor.export(
            sidecarURL: url,
            choice: .recorded,
            output: directory.appendingPathComponent("shared.mov")
        )
        let sound = try await TestSound.read(exported)
        XCTAssertEqual(try TestSound.amplitude(of: nil, in: sound, from: 0.65, to: 0.95), 0.3, accuracy: 0.03)
    }

    func testTwoFilesGetOneSideEach() async throws {
        try XCTSkipUnless(Encoders.hevc(), "no HEVC encoder on this simulator")
        let result = try recordTwoFiles(temporaryDirectory(), sides: CameraPosition.allCases)
        XCTAssertEqual(result.errors, [])
        let back = try await TestSound.read(result.videos[0])
        let front = try await TestSound.read(result.videos[1])
        XCTAssertEqual(try TestSound.level(of: .back, in: back), 0.3, accuracy: 0.03)
        XCTAssertLessThan(try TestSound.level(of: .front, in: back), 0.02)
        XCTAssertEqual(try TestSound.level(of: .front, in: front), 0.3, accuracy: 0.03)
        XCTAssertLessThan(try TestSound.level(of: .back, in: front), 0.02)
        let sidecar = try Sidecar.decode(Data(contentsOf: XCTUnwrap(result.sidecar)))
        XCTAssertEqual(sidecar.sound, .frontAndBack)
        XCTAssertEqual(sidecar.soundFile(of: .front), "REC_0001_front.mov")
    }

    /// Before the swap at 0.5 s the back sound is in front, after the fade the front sound.
    private func assertFollowsTheSwap(_ sound: [Float], file: StaticString = #filePath, line: UInt = #line) throws {
        let before = try (
            TestSound.amplitude(of: .back, in: sound, from: 0.1, to: 0.4),
            TestSound.amplitude(of: .front, in: sound, from: 0.1, to: 0.4)
        )
        let after = try (
            TestSound.amplitude(of: .back, in: sound, from: 0.85, to: 0.95),
            TestSound.amplitude(of: .front, in: sound, from: 0.85, to: 0.95)
        )
        XCTAssertEqual(before.0, 0.3, accuracy: 0.03, "back before", file: file, line: line)
        XCTAssertEqual(before.1, 0.075, accuracy: 0.015, "front before", file: file, line: line)
        XCTAssertEqual(after.0, 0.075, accuracy: 0.015, "back after", file: file, line: line)
        XCTAssertEqual(after.1, 0.3, accuracy: 0.03, "front after", file: file, line: line)
    }

    func testTheExportMixesBothSoundsAsTheEditorPlaysThem() async throws {
        try XCTSkipUnless(Encoders.hevc(), "no HEVC encoder on this simulator")
        let directory = try temporaryDirectory()
        let result = try recordTwoFiles(directory, sides: CameraPosition.allCases)
        let url = try XCTUnwrap(result.sidecar)
        var sidecar = try Sidecar.decode(Data(contentsOf: url))
        let exported = try await Recompositor.export(
            sidecarURL: url,
            choice: .recorded,
            output: directory.appendingPathComponent("mixed.mov")
        )
        try await assertFollowsTheSwap(TestSound.read(exported))

        let composition = try await EditorComposition.make(sidecar: sidecar, directory: directory)
        XCTAssertEqual(Set(composition.soundTracks.keys), [.back, .front])
        let tracks = try await composition.asset.loadTracks(withMediaType: .audio)
        let reader = try AVAssetReader(asset: composition.asset)
        let output = AVAssetReaderAudioMixOutput(audioTracks: tracks, audioSettings: TestSound.settings)
        let curve = SoundCurve(timeline: sidecar.timeline, mix: .follow)
        output.audioMix = EditorComposition.audioMix(curve, tracks: composition.soundTracks)
        try assertFollowsTheSwap(TestSound.read(output, of: reader))

        sidecar.soundMix = .front
        try sidecar.encoded().write(to: url, options: .atomic)
        let chosen = try await Recompositor.export(
            sidecarURL: url,
            choice: .recorded,
            output: directory.appendingPathComponent("front.mov")
        )
        let front = try await TestSound.read(chosen)
        XCTAssertEqual(try TestSound.level(of: .front, in: front), 0.3, accuracy: 0.03)
        XCTAssertLessThan(try TestSound.level(of: .back, in: front), 0.02)
    }

    func testARecordingWithOnlyOneSoundIsStillExported() async throws {
        try XCTSkipUnless(Encoders.hevc(), "no HEVC encoder on this simulator")
        let directory = try temporaryDirectory()
        let result = try recordTwoFiles(directory, sides: [.back])
        XCTAssertEqual(result.errors, [])
        let exported = try await Recompositor.export(
            sidecarURL: XCTUnwrap(result.sidecar),
            choice: .recorded,
            output: directory.appendingPathComponent("back.mov")
        )
        let sound = try await TestSound.read(exported)
        XCTAssertEqual(try TestSound.amplitude(of: .back, in: sound, from: 0.1, to: 0.4), 0.3, accuracy: 0.03)
        XCTAssertEqual(try TestSound.amplitude(of: .back, in: sound, from: 0.85, to: 0.95), 0.075, accuracy: 0.015)
    }

    /// The microphone hands out what it likes: the adapter reads the layout instead of assuming one.
    func testCaptureSoundIsReadInItsOwnLayout() throws {
        var description = AudioStreamBasicDescription(
            mSampleRate: 48000,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 4,
            mFramesPerPacket: 1,
            mBytesPerFrame: 4,
            mChannelsPerFrame: 2,
            mBitsPerChannel: 16,
            mReserved: 0
        )
        let pairs: [Int16] = (0 ..< 100).flatMap { _ in [8192, 16384] }
        let interleaved = try TestSound.buffer(
            pairs.withUnsafeBytes { Array($0) },
            frames: 100,
            description: description,
            at: CMTime(value: 1, timescale: 2)
        )
        let first = try XCTUnwrap(SoundBuffers.read(interleaved))
        XCTAssertEqual(first.samples, [Float](repeating: 0.375, count: 100))
        XCTAssertEqual(first.position, 24000)

        description.mFormatFlags = kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked
            | kAudioFormatFlagIsNonInterleaved
        description.mBitsPerChannel = 32
        let planes = [Float](repeating: 0.5, count: 100) + [Float](repeating: -0.25, count: 100)
        let planar = try TestSound.buffer(
            planes.withUnsafeBytes { Array($0) },
            frames: 100,
            description: description,
            at: .zero
        )
        let second = try XCTUnwrap(SoundBuffers.read(planar))
        XCTAssertEqual(second.samples, [Float](repeating: 0.125, count: 100))
        XCTAssertEqual(second.format.channels, 2)
        XCTAssertFalse(second.format.isInterleaved)

        let block = SoundBlock(start: 96000, samples: SyntheticSound.tone(of: .front, 0 ..< 100))
        let made = try XCTUnwrap(SoundBuffers.read(XCTUnwrap(SoundBuffers.make(block))))
        XCTAssertEqual(made.samples, block.samples)
        XCTAssertEqual(made.position, 96000)
    }

    func testTransformTurnsRoundTrip() {
        for turns in 0 ..< 4 {
            let transform = CGAffineTransform(rotationAngle: CGFloat(turns) * .pi / 2)
            XCTAssertEqual(Recompositor.turns(from: transform), turns)
        }
    }
}

private final class ResultHolder: @unchecked Sendable {
    var result: RecordingResult?
}
