@testable import Janus
import JanusKit
import XCTest

final class EngineTests: XCTestCase {
    private func makeEngine(_ change: (inout AppSettings) -> Void) throws -> (CaptureEngine, Library) {
        let suite = "engine-tests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let store = SettingsStore(defaults: defaults)
        var settings = AppSettings()
        settings.dual.dynamicRange = .sdr
        settings.single.dynamicRange = .sdr
        change(&settings)
        store.settings = settings
        let library = try Library(root: temporaryDirectory())
        let queue = DispatchQueue(label: "engine-tests")
        CapabilityCache.clear()
        let engine = CaptureEngine(
            source: SyntheticFrameSource(queue: queue),
            queue: queue,
            library: library,
            store: store
        )
        return (engine, library)
    }

    private func wait(
        _ engine: CaptureEngine,
        timeout: TimeInterval = 20,
        until condition: (EngineSnapshot) -> Bool
    ) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition(engine.snapshot) {
                return true
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        return false
    }

    func testDualModePicksTheBestRungTheSourceAllows() throws {
        let (engine, _) = try makeEngine { _ in }
        engine.start()
        XCTAssertTrue(wait(engine) { $0.isReady })
        let snapshot = engine.snapshot
        XCTAssertEqual(snapshot.mode, .dual)
        XCTAssertEqual(snapshot.active?.rung, Rung(.hd1080, 30))
        XCTAssertEqual(snapshot.canvas, Canvas(width: 1080, height: 1920))
        XCTAssertFalse(snapshot.table.isSupported(mode: .dual, range: .sdr, rung: Rung(.uhd4k, 60)))
        XCTAssertTrue(snapshot.table.isSupported(mode: .single, range: .sdr, rung: Rung(.uhd4k, 60)))
    }

    func testUnsupportedStoredSettingsFallBackToAuto() throws {
        let (engine, _) = try makeEngine { $0.dual.resolution = .uhd4k }
        engine.start()
        XCTAssertTrue(wait(engine) { $0.isReady })
        XCTAssertEqual(engine.snapshot.active?.rung, Rung(.hd1080, 30))
        XCTAssertTrue(engine.snapshot.fellBack)
    }

    func testSingleModeReachesFormatsDualCannot() throws {
        let (engine, _) = try makeEngine { $0.mode = .single }
        engine.start()
        XCTAssertTrue(wait(engine) { $0.isReady })
        XCTAssertEqual(engine.snapshot.active?.rung, Rung(.uhd4k, 60))
        XCTAssertTrue(engine.layout.isSingle)
    }

    private func record(_ engine: CaptureEngine, seconds: TimeInterval = 1.5) {
        engine.startRecording()
        XCTAssertTrue(wait(engine) { $0.isRecording })
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
        engine.stopRecording()
        XCTAssertTrue(wait(engine) { !$0.isRecording && $0.notice == .saved(inPhotos: false) })
    }

    func testCompositedRecordingLandsInTheLibrary() throws {
        try XCTSkipUnless(Encoders.hevc(), "no HEVC encoder on this simulator")
        let (engine, library) = try makeEngine { $0.dual.resolution = .hd720 }
        engine.start()
        XCTAssertTrue(wait(engine) { $0.isReady })
        record(engine)
        let item = try XCTUnwrap(library.items().first)
        XCTAssertEqual(item.files.map(\.lastPathComponent), ["REC_0001.mov"])
        XCTAssertFalse(item.isTwoFile)
    }

    func testTwoFileRecordingAndPhotosLandInTheLibrary() throws {
        try XCTSkipUnless(Encoders.hevc(), "no HEVC encoder on this simulator")
        let (engine, library) = try makeEngine {
            $0.dual.resolution = .hd720
            $0.saveMode = .twoFiles
        }
        engine.start()
        XCTAssertTrue(wait(engine) { $0.isReady })
        RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        record(engine)
        engine.capturePhoto()
        XCTAssertTrue(wait(engine) { $0.notice == .photoSaved(inPhotos: false) })
        let items = library.items()
        let video = try XCTUnwrap(items.first { $0.kind == .video })
        XCTAssertEqual(video.files.map(\.lastPathComponent), ["REC_0001_back.mov", "REC_0001_front.mov"])
        XCTAssertTrue(video.isTwoFile)
        let photo = try XCTUnwrap(items.first { $0.kind == .photo })
        XCTAssertEqual(photo.files.count, 2)
        XCTAssertNotNil(photo.sidecar)
    }

    func testTheSameCameraShownTwiceRecordsOneCompositedFile() throws {
        try XCTSkipUnless(Encoders.hevc(), "no HEVC encoder on this simulator")
        let (engine, library) = try makeEngine {
            $0.dual.resolution = .hd720
            $0.saveMode = .twoFiles
            $0.secondSource = .same
        }
        engine.start()
        XCTAssertTrue(wait(engine) { $0.isReady })
        XCTAssertEqual(engine.snapshot.mode, .dual)
        XCTAssertEqual(engine.snapshot.second, .same)
        XCTAssertEqual(engine.layout.panes.count, 2)
        XCTAssertEqual(engine.layout.panes.first { $0.camera == .front }?.cropZoom, 2)
        XCTAssertNil(engine.snapshot.active?.pair?.front)
        record(engine)
        let item = try XCTUnwrap(library.items().first)
        XCTAssertEqual(item.files.map(\.lastPathComponent), ["REC_0001.mov"])
        XCTAssertFalse(item.isTwoFile)
    }

    func testTheSameCameraReachesFormatsDualCannot() throws {
        let (engine, _) = try makeEngine { $0.secondSource = .same }
        engine.start()
        XCTAssertTrue(wait(engine) { $0.isReady })
        XCTAssertEqual(engine.snapshot.active?.rung, Rung(.uhd4k, 60))
        XCTAssertTrue(engine.snapshot.table.isSupported(
            mode: .dual,
            range: .sdr,
            rung: Rung(.uhd4k, 60),
            second: .same
        ))
    }

    func testASecondBackLensIsProbedAndConfigured() throws {
        let (engine, _) = try makeEngine { $0.secondSource = .telephoto }
        engine.start()
        XCTAssertTrue(wait(engine) { $0.isReady })
        let snapshot = engine.snapshot
        XCTAssertEqual(snapshot.second, .telephoto)
        XCTAssertEqual(snapshot.active?.second, .telephoto)
        XCTAssertNotNil(snapshot.active?.pair?.front)
        XCTAssertTrue(snapshot.table.hasEntries(mode: .dual, second: .telephoto))
        XCTAssertFalse(snapshot.table.hasEntries(mode: .dual, second: .front))
        XCTAssertEqual(engine.layout.panes.first { $0.camera == .front }?.cropZoom, 1)
    }

    func testASecondBackLensRecordsTwoFilesWithoutMirroring() throws {
        try XCTSkipUnless(Encoders.hevc(), "no HEVC encoder on this simulator")
        let (engine, library) = try makeEngine {
            $0.dual.resolution = .hd720
            $0.saveMode = .twoFiles
            $0.secondSource = .ultraWide
        }
        engine.start()
        XCTAssertTrue(wait(engine) { $0.isReady })
        RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        record(engine)
        let video = try XCTUnwrap(library.items().first { $0.kind == .video })
        XCTAssertEqual(video.files.map(\.lastPathComponent), ["REC_0001_back.mov", "REC_0001_front.mov"])
        let sidecarURL = try XCTUnwrap(video.sidecar)
        let sidecar = try Sidecar.decode(Data(contentsOf: sidecarURL))
        XCTAssertEqual(sidecar.secondSource, .ultraWide)
        XCTAssertFalse(sidecar.mirrorFront)
    }

    func testTheCameraRunsALighterFormatUntilARecordingStarts() throws {
        try XCTSkipUnless(Encoders.hevc(), "no HEVC encoder on this simulator")
        let (engine, _) = try makeEngine { $0.dual.resolution = .hd720 }
        engine.start()
        XCTAssertTrue(wait(engine) { $0.isReady })
        XCTAssertEqual(engine.snapshot.active?.rung, Rung(.hd720, 60))
        XCTAssertEqual(engine.snapshot.previewRung, Rung(.hd720, 30))
        engine.startRecording()
        XCTAssertTrue(wait(engine) { $0.isRecording })
        XCTAssertNil(engine.snapshot.previewRung)
        XCTAssertEqual(engine.snapshot.active?.rung, Rung(.hd720, 60))
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        engine.stopRecording()
        XCTAssertTrue(wait(engine) { !$0.isRecording && $0.notice == .saved(inPhotos: false) })
        XCTAssertTrue(wait(engine) { $0.previewRung == Rung(.hd720, 30) })
        XCTAssertFalse(engine.snapshot.isStarting)
    }

    func testNothingSwitchesWhenTheFormatIsAtOrBelowTheCapOrTheSettingIsOff() throws {
        let (atCap, _) = try makeEngine {
            $0.dual.resolution = .hd1080
            $0.dual.frameRate = .fps30
        }
        atCap.start()
        XCTAssertTrue(wait(atCap) { $0.isReady })
        XCTAssertEqual(atCap.snapshot.active?.rung, Rung(.hd1080, 30))
        XCTAssertNil(atCap.snapshot.previewRung)

        let (off, _) = try makeEngine {
            $0.mode = .single
            $0.lowPowerPreview = false
        }
        off.start()
        XCTAssertTrue(wait(off) { $0.isReady })
        XCTAssertEqual(off.snapshot.active?.rung, Rung(.uhd4k, 60))
        XCTAssertNil(off.snapshot.previewRung)

        let (on, _) = try makeEngine { $0.mode = .single }
        on.start()
        XCTAssertTrue(wait(on) { $0.isReady })
        XCTAssertEqual(on.snapshot.active?.rung, Rung(.uhd4k, 60))
        XCTAssertEqual(on.snapshot.previewRung, Rung(.hd1080, 30))
    }

    func testAPhotoComesFromTheFullFormatAndThePreviewReturns() throws {
        try XCTSkipUnless(Encoders.hevc(), "no HEVC encoder on this simulator")
        let (engine, library) = try makeEngine { $0.dual.resolution = .hd720 }
        engine.start()
        XCTAssertTrue(wait(engine) { $0.isReady && $0.previewRung != nil })
        engine.capturePhoto()
        XCTAssertTrue(wait(engine) { $0.notice == .photoSaved(inPhotos: false) })
        XCTAssertTrue(wait(engine) { $0.previewRung == Rung(.hd720, 30) })
        XCTAssertEqual(library.items().count(where: { $0.kind == .photo }), 1)
    }

    func testCriticalPressureStepsTheFormatDown() throws {
        let (engine, _) = try makeEngine { $0.mode = .single }
        engine.start()
        XCTAssertTrue(wait(engine) { $0.isReady })
        engine.queue.async { engine.receive(.thermal(.critical)) }
        XCTAssertTrue(wait(engine) { $0.active?.rung == Rung(.uhd4k, 30) })
        XCTAssertEqual(engine.snapshot.thermal, .critical)
    }
}
