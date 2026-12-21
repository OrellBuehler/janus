@preconcurrency import AVFoundation
import CoreImage
@testable import Janus
import JanusKit
import XCTest

private let face = LayoutRect(x: 0.6, y: 0.2, width: 0.2, height: 0.2)

/// One face that never moves, found in any picture: the tests must not depend on Vision.
private final class FakeFaceDetector: FaceDetecting, @unchecked Sendable {
    private let lock = NSLock()
    private var searches = 0
    private var size = CGSize.zero

    var count: Int {
        lock.withLock { searches }
    }

    var pictureSize: CGSize {
        lock.withLock { size }
    }

    func faces(in image: CIImage) throws -> [LayoutRect] {
        lock.withLock {
            searches += 1
            size = image.extent.size
        }
        return [face]
    }
}

private final class RecordingBox: @unchecked Sendable {
    var result: RecordingResult?
}

final class FaceTests: XCTestCase {
    private func makeEngine(
        detector: FakeFaceDetector,
        _ change: (inout AppSettings) -> Void
    ) throws -> (CaptureEngine, Library) {
        let suite = "face-tests-\(UUID().uuidString)"
        let store = try SettingsStore(defaults: XCTUnwrap(UserDefaults(suiteName: suite)))
        var settings = AppSettings()
        settings.dual.dynamicRange = .sdr
        change(&settings)
        store.settings = settings
        let library = try Library(root: temporaryDirectory())
        let queue = DispatchQueue(label: "face-tests")
        CapabilityCache.clear()
        let engine = CaptureEngine(
            source: SyntheticFrameSource(queue: queue),
            queue: queue,
            library: library,
            store: store,
            faceDetector: detector
        )
        return (engine, library)
    }

    private func pump(_ seconds: TimeInterval) {
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }

    private func wait(timeout: TimeInterval = 20, until condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() {
                return true
            }
            pump(0.05)
        }
        return false
    }

    private func setThermal(_ level: ThermalLevel, _ engine: CaptureEngine) {
        engine.queue.sync { engine.receive(SourceEvent.thermal(level)) }
    }

    func testTheEngineFollowsTheFaceAndLeavesTheLayoutAlone() throws {
        let detector = FakeFaceDetector()
        let (engine, _) = try makeEngine(detector: detector) { $0.followFace = true }
        let layout = engine.layout
        XCTAssertTrue(layout.followsFace)
        engine.start()
        XCTAssertTrue(wait { (engine.faceAim?.weight ?? 0) > 0.9 })
        let aim = try XCTUnwrap(engine.faceAim)
        XCTAssertEqual(aim.point.x, 0.7, accuracy: 0.001)
        XCTAssertEqual(aim.point.y, 0.28, accuracy: 0.001)
        XCTAssertEqual(engine.layout, layout)
        // The camera buffers lie on their side: the search gets the upright picture.
        XCTAssertGreaterThan(detector.pictureSize.height, detector.pictureSize.width)
    }

    func testFacesAreOnlySearchedWhileAPictureFollows() throws {
        let detector = FakeFaceDetector()
        let (engine, _) = try makeEngine(detector: detector) { _ in }
        engine.start()
        XCTAssertTrue(wait { engine.snapshot.isReady })
        pump(0.8)
        XCTAssertEqual(detector.count, 0)
        XCTAssertNil(engine.faceAim)
        var layout = engine.layout
        layout.setFollowsFace(true)
        engine.layout = layout
        XCTAssertTrue(wait { detector.count > 2 && engine.faceAim != nil })
        layout.setFollowsFace(false)
        engine.layout = layout
        pump(0.5)
        let stopped = detector.count
        pump(1)
        XCTAssertEqual(detector.count, stopped)
        XCTAssertNil(engine.faceAim)
    }

    func testHeatSlowsTheSearchForFacesAndThenStopsIt() throws {
        let detector = FakeFaceDetector()
        let (engine, _) = try makeEngine(detector: detector) { $0.followFace = true }
        engine.start()
        XCTAssertTrue(wait { detector.count > 2 })
        setThermal(.serious, engine)
        pump(0.3)
        let warm = detector.count
        pump(2.2)
        // Once a second instead of five times.
        XCTAssertGreaterThan(detector.count, warm)
        XCTAssertLessThanOrEqual(detector.count, warm + 4)
        setThermal(.critical, engine)
        pump(0.5)
        let hot = detector.count
        pump(1.5)
        XCTAssertEqual(detector.count, hot)
    }

    private func recordedSidecar(_ change: (inout AppSettings) -> Void) throws -> Sidecar {
        try XCTSkipUnless(Encoders.hevc(), "no HEVC encoder on this simulator")
        let detector = FakeFaceDetector()
        let (engine, library) = try makeEngine(detector: detector) {
            $0.followFace = true
            $0.saveMode = .twoFiles
            $0.dual.resolution = .hd720
            $0.dual.frameRate = .fps60
            change(&$0)
        }
        engine.start()
        XCTAssertTrue(wait { engine.snapshot.isReady && detector.count > 2 })
        engine.startRecording()
        XCTAssertTrue(wait { engine.snapshot.isRecording })
        pump(1.5)
        engine.stopRecording()
        XCTAssertTrue(wait { !engine.snapshot.isRecording && engine.snapshot.notice == .saved(inPhotos: false) })
        let url = try XCTUnwrap(library.items().first?.sidecar)
        return try Sidecar.decode(Data(contentsOf: url))
    }

    func testATwoFileRecordingKeepsTheFacesItFollowed() throws {
        let sidecar = try recordedSidecar { _ in }
        XCTAssertEqual(sidecar.layoutEvents.count, 1)
        XCTAssertEqual(sidecar.layoutEvents.first?.layout.followsFace, true)
        XCTAssertNil(sidecar.faceTracks?.back)
        let track = try XCTUnwrap(sidecar.faceTracks?.front)
        XCTAssertGreaterThan(track.samples.count, 3)
        XCTAssertTrue(track.hasFaces)
        // The samples from before the start: the recording begins where the preview was.
        XCTAssertLessThan(try XCTUnwrap(track.samples.first).time, 0.3)
        XCTAssertTrue(sidecar.missingFaces(in: sidecar.timeline, duration: 1).isEmpty)
    }

    func testOneCameraShownTwiceKeepsOneTrack() throws {
        let sidecar = try recordedSidecar { $0.secondSource = .same }
        XCTAssertTrue(sidecar.files.isOneFile)
        XCTAssertNil(sidecar.faceTracks?.front)
        XCTAssertEqual(sidecar.faceTracks?.back?.hasFaces, true)
    }

    /// Two landscape files, the second one red on the left and blue on the right, with a face on the right in its
    /// sidecar.
    private func recordHalves(_ directory: URL) throws -> RecordingResult {
        try XCTSkipUnless(Encoders.hevc(), "no HEVC encoder on this simulator")
        let canvas = Canvas(width: 360, height: 640)
        let setup = RecordingSetup(
            name: "REC_0001",
            directory: directory,
            canvas: canvas,
            range: .sdr,
            frameRate: 30,
            audio: false,
            mirrorFront: true,
            driver: .back
        )
        let format = VideoFormat(width: 320, height: 180, range: .sdr, frameRate: 30)
        var layout = LayoutState.preset(.pip, canvasAspect: canvas.aspect)
        layout.setFollowsFace(true)
        let recorder = try TwoFileRecorder(setup: setup, formats: [.back: format, .front: format], layout: layout)
        let back = try TestBuffers.solid(width: 320, height: 180, range: .sdr, color: .black)
        let front = try TestBuffers.halves(
            width: 320,
            height: 180,
            range: .sdr,
            left: .frontColor,
            right: .backColor
        )
        for frame in 0 ..< 30 {
            let time = CMTime(value: CMTimeValue(1000 + frame * 20), timescale: 600)
            recorder.append(CameraFrame(camera: .front, buffer: front, time: time))
            recorder.append(CameraFrame(camera: .back, buffer: back, time: time))
            recorder.record(layout, at: time)
            if frame % 6 == 0 {
                let right = LayoutRect(x: 0.7, y: 0.3, width: 0.1, height: 0.2)
                recorder.record(FaceSample(time: time.seconds, face: right), of: .front)
            }
            usleep(100_000)
        }
        let done = expectation(description: "finished")
        let box = RecordingBox()
        recorder.finish(queue: DispatchQueue(label: "face-tests-recording")) { result in
            box.result = result
            done.fulfill()
        }
        wait(for: [done], timeout: 180)
        return try XCTUnwrap(box.result)
    }

    private func firstFrame(of url: URL) async throws -> CVPixelBuffer {
        let asset = AVURLAsset(url: url)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        let reader = try AVAssetReader(asset: asset)
        let output = try AVAssetReaderTrackOutput(track: XCTUnwrap(tracks.first), outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: PixelBuffers.pixelFormat(for: .sdr),
        ])
        reader.add(output)
        XCTAssertTrue(reader.startReading())
        return try XCTUnwrap(output.copyNextSampleBuffer().flatMap { CMSampleBufferGetImageBuffer($0) })
    }

    func testTheExportShowsTheSectionWithTheFace() async throws {
        let directory = try temporaryDirectory()
        let result = try recordHalves(directory)
        let sidecarURL = try XCTUnwrap(result.sidecar)
        let sidecar = try Sidecar.decode(Data(contentsOf: sidecarURL))
        XCTAssertEqual(try XCTUnwrap(sidecar.faceTracks?.front?.samples.first).time, 0, accuracy: 0.001)
        let exported = try await Recompositor.export(
            sidecarURL: sidecarURL,
            choice: .recorded,
            output: directory.appendingPathComponent("follow.mov")
        )
        let picture = try await firstFrame(of: exported)
        let pane = try XCTUnwrap(sidecar.layoutEvents.first).layout.panes[1].frame
        // Without the face the middle of the file would show, mirrored: its left half on this side.
        let color = try TestBuffers.color(in: picture, x: pane.x + pane.width * 3 / 4, y: pane.center.y)
        assertColor(color, .backColor, accuracy: 0.08)
    }

    func testLookingThroughAFileFindsItsFaceFromStartToEnd() async throws {
        let result = try recordHalves(temporaryDirectory())
        let url = try XCTUnwrap(result.videos.last)
        let duration = try await AVURLAsset(url: url).load(.duration).seconds
        let detector = FakeFaceDetector()
        let track = try await FaceAnalysis.video(url, detector: detector)
        XCTAssertEqual(track.samples.count, detector.count)
        XCTAssertGreaterThanOrEqual(track.samples.count, 1)
        XCTAssertTrue(track.covers(0 ... duration))
        XCTAssertEqual(track.samples.first?.face, face)
    }

    func testBuffersInSensorOrientationAreTurnedUpright() {
        let turns: [CGImagePropertyOrientation] = [.up, .right, .down, .left]
        XCTAssertEqual((0 ..< 4).map { CGImagePropertyOrientation(quarterTurns: $0) }, turns)
    }
}
