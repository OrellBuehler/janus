import AVFoundation
import CoreImage
@testable import Janus
import JanusKit
import XCTest

final class EngineTests: XCTestCase {
    /// When the running test started.
    private var began: Date {
        testRun?.startDate ?? .distantPast
    }

    private func makeStore() throws -> SettingsStore {
        let suite = "engine-tests-\(UUID().uuidString)"
        return try SettingsStore(defaults: XCTUnwrap(UserDefaults(suiteName: suite)))
    }

    private func makeEngine(
        source: ((DispatchQueue) -> FrameSource)? = nil,
        store: SettingsStore? = nil,
        location: LocationProvider? = nil,
        drainTimeout: TimeInterval = 1.5,
        keepsCache: Bool = false,
        pictures: Int = SyntheticFrameSource.testPictures,
        _ change: (inout AppSettings) -> Void
    ) throws -> (CaptureEngine, Library) {
        let store = try store ?? makeStore()
        var settings = AppSettings()
        settings.dual.dynamicRange = .sdr
        settings.single.dynamicRange = .sdr
        change(&settings)
        store.settings = settings
        let library = try Library(root: temporaryDirectory())
        let queue = DispatchQueue(label: "engine-tests")
        if !keepsCache {
            CapabilityCache.clear()
        }
        let made = source?(queue) ?? SyntheticFrameSource(queue: queue)
        // Whatever the format says: at more, the encoders of a simulator hold up the pipeline queue for seconds.
        made.syntheticCameras?.mostPictures = pictures
        let engine = CaptureEngine(
            source: made,
            queue: queue,
            library: library,
            store: store,
            location: location,
            drainTimeout: drainTimeout
        )
        // A stop that waits holds on to its engine for a minute: its cameras must not run on under the next tests.
        addTeardownBlock { engine.suspend() }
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
        let (engine, _) = try makeEngine {
            $0.mode = .single
            $0.single.frameRate = .fps60
        }
        engine.start()
        XCTAssertTrue(wait(engine) { $0.isReady })
        XCTAssertEqual(engine.snapshot.active?.rung, Rung(.uhd4k, 60))
        XCTAssertTrue(engine.layout.isSingle)
    }

    func testTheLastLayoutSurvivesARelaunchAndAModeChange() throws {
        let store = try makeStore()
        let stored = LayoutState.preset(.topBottom, primary: .front)
        store.layout = stored
        let (engine, _) = try makeEngine(store: store) { $0.defaultLayout = .sideBySide }
        engine.start()
        XCTAssertTrue(wait(engine) { $0.isReady })
        XCTAssertEqual(engine.layout, stored)
        store.update { $0.mode = .single }
        XCTAssertTrue(wait(engine) { $0.mode == .single && $0.isReady })
        XCTAssertTrue(engine.layout.isSingle)
        store.update { $0.mode = .dual }
        XCTAssertTrue(wait(engine) { $0.mode == .dual && $0.isReady })
        XCTAssertEqual(engine.layout, stored)
        store.update { $0.secondSource = .ultraWide }
        XCTAssertTrue(wait(engine) { $0.second == .ultraWide && $0.isReady })
        XCTAssertEqual(engine.layout, stored)
    }

    /// Waits for the recording that was stopped to be saved. Its log says why it was not.
    private func assertSaved(_ engine: CaptureEngine, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(
            wait(engine, timeout: 30) { !$0.isRecording && $0.notice == .saved(inPhotos: false) },
            "\(String(describing: engine.snapshot.notice))\n\(soundLog(since: began))",
            file: file,
            line: line
        )
    }

    private func record(_ engine: CaptureEngine, seconds: TimeInterval = 1.5) {
        engine.startRecording()
        XCTAssertTrue(wait(engine) { $0.isRecording }, soundLog(since: began))
        guard let cameras = engine.source.syntheticCameras else { return XCTFail("no synthetic cameras") }
        waitForPictures(engine, cameras, after: seconds, of: engine.snapshot.shownTwice ?? .back)
        engine.stopRecording()
        assertSaved(engine)
    }

    func testCompositedRecordingLandsInTheLibrary() throws {
        try XCTSkipUnless(Encoders.hevc(), "no HEVC encoder on this simulator")
        let (engine, library) = try makeEngine {
            $0.dual.resolution = .hd720
            $0.dual.frameRate = .fps60
        }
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
            $0.dual.frameRate = .fps60
            $0.saveMode = .twoFiles
            $0.photoSaveMode = .twoFiles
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

    private func readSound(_ url: URL, _ context: String = "") throws -> [Float] {
        let box = SoundBox()
        let done = expectation(description: "read")
        Task.detached {
            box.sound = try? await TestSound.read(url)
            done.fulfill()
        }
        // The first sound a simulator decodes can take a minute, while it loads its audio system.
        wait(for: [done], timeout: 240)
        return try XCTUnwrap(box.sound, context)
    }

    private func makeSoundEngine(_ change: (inout AppSettings) -> Void) throws -> (CaptureEngine, Library) {
        try makeEngine(source: { SyntheticFrameSource(queue: $0, audio: true) }) {
            $0.dual.resolution = .hd720
            $0.dual.frameRate = .fps60
            change(&$0)
        }
    }

    /// The "sound", "record" and "photo" lines of the diagnostics since `start`, with when each was written.
    private func soundLog(since start: Date) -> String {
        let categories: Set = ["sound", "record", "photo"]
        let events = Diagnostics.shared.events.filter { $0.time >= start && categories.contains($0.category) }
        let lines = events.map { event -> String in
            let seconds = String(format: "+%.2f s", event.time.timeIntervalSince(start))
            return "\(seconds) [\(event.category)] \(event.message)"
        }
        return lines.joined(separator: "\n")
    }

    /// Waits for the engine to log all of `parts`. A slow simulator gets to each step late, but it gets there.
    private func waitForLog(since start: Date, _ parts: String...) -> Bool {
        let deadline = Date().addingTimeInterval(30)
        while Date() < deadline {
            let log = soundLog(since: start)
            if parts.allSatisfy({ log.contains($0) }) {
                return true
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        return false
    }

    /// Records with front and back sound, loses the two once both arrive, or has neither from the start, and goes
    /// on for a moment after the engine has told it. The log of the recording belongs into every failure message.
    private func recordLosingSides(
        _ saveMode: SaveMode,
        fromTheStart: Bool = false,
        lose: (SyntheticFrameSource) -> Void
    ) throws -> (video: Janus.LibraryItem, log: String) {
        var made: SyntheticFrameSource?
        let (engine, library) = try makeEngine(source: { queue in
            let source = SyntheticFrameSource(queue: queue, audio: true)
            made = source
            return source
        }) {
            $0.dual.resolution = .hd720
            $0.dual.frameRate = .fps60
            $0.saveMode = saveMode
            $0.sound = .frontAndBack
        }
        engine.start()
        XCTAssertTrue(wait(engine) { $0.isReady })
        if fromTheStart {
            try lose(XCTUnwrap(made))
        }
        let start = Date()
        engine.startRecording()
        XCTAssertTrue(wait(engine, timeout: 30) { $0.isRecording }, soundLog(since: start))
        if !fromTheStart {
            XCTAssertTrue(waitForLog(since: start, "back buffers", "front buffers"), soundLog(since: start))
            try waitForPictures(engine, XCTUnwrap(made), after: 1)
            try lose(XCTUnwrap(made))
        }
        XCTAssertTrue(waitForLog(since: start, "front and back lost"), soundLog(since: start))
        try waitForPictures(engine, XCTUnwrap(made), after: 2)
        engine.stopRecording()
        XCTAssertTrue(
            wait(engine, timeout: 30) { !$0.isRecording && $0.notice == .saved(inPhotos: false) },
            soundLog(since: start)
        )
        let log = soundLog(since: start)
        return try (XCTUnwrap(library.items().first, log), log)
    }

    /// The tone from all around at the end of a file, and no more of the two sides.
    private func assertEndsAllAround(
        _ url: URL,
        _ log: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws {
        let sound = try readSound(url, log)
        let end = Double(sound.count) / SoundBlock.sampleRate
        guard end > 1 else {
            XCTFail("only \(end) s of sound in \(url.lastPathComponent)\n\(log)", file: file, line: line)
            return
        }
        let message = "\(url.lastPathComponent): \(end) s of sound\n\(log)"
        let around = try TestSound.amplitude(of: nil, in: sound, from: end - 0.8, to: end - 0.3)
        XCTAssertEqual(around, 0.3, accuracy: 0.05, message, file: file, line: line)
        for side in CameraPosition.allCases {
            let left = try TestSound.amplitude(of: side, in: sound, from: end - 0.8, to: end - 0.3)
            XCTAssertLessThan(left, 0.02, message, file: file, line: line)
        }
    }

    private func assertBothFilesEndAllAround(
        _ video: Janus.LibraryItem,
        _ log: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws {
        XCTAssertEqual(video.files.count, 2, log, file: file, line: line)
        for url in video.files {
            try assertEndsAllAround(url, log, file: file, line: line)
        }
        let sidecar = try Sidecar.decode(Data(contentsOf: XCTUnwrap(video.sidecar, log)))
        XCTAssertTrue(sidecar.hasSideSounds, log, file: file, line: line)
        XCTAssertNotNil(sidecar.soundSharedFrom, log, file: file, line: line)
    }

    func testSidesThatFallSilentAreReplacedByTheSoundFromAllAround() throws {
        try XCTSkipUnless(Encoders.hevc(), "no HEVC encoder on this simulator")
        let (video, log) = try recordLosingSides(.composited) { $0.silenceSides() }
        try assertEndsAllAround(XCTUnwrap(video.files.first, log), log)
    }

    func testSidesThatFallSilentAreReplacedInBothFiles() throws {
        try XCTSkipUnless(Encoders.hevc(), "no HEVC encoder on this simulator")
        let (video, log) = try recordLosingSides(.twoFiles) { $0.silenceSides() }
        try assertBothFilesEndAllAround(video, log)
    }

    func testSidesThatNeverDeliverAreReplacedByTheSoundFromAllAround() throws {
        try XCTSkipUnless(Encoders.hevc(), "no HEVC encoder on this simulator")
        let (video, log) = try recordLosingSides(.composited, fromTheStart: true) { $0.silenceSides() }
        try assertEndsAllAround(XCTUnwrap(video.files.first, log), log)
    }

    func testAnotherMicrophoneDuringARecordingEndsTheMixWithTheSoundFromAllAround() throws {
        try XCTSkipUnless(Encoders.hevc(), "no HEVC encoder on this simulator")
        let (video, log) = try recordLosingSides(.composited) { $0.connectMicrophone() }
        try assertEndsAllAround(XCTUnwrap(video.files.first, log), log)
    }

    func testAnotherMicrophoneDuringARecordingPutsTheSameSoundIntoBothFiles() throws {
        try XCTSkipUnless(Encoders.hevc(), "no HEVC encoder on this simulator")
        let (video, log) = try recordLosingSides(.twoFiles) { $0.connectMicrophone() }
        try assertBothFilesEndAllAround(video, log)
    }

    func testFrontAndBackSoundGoIntoTheirOwnFiles() throws {
        try XCTSkipUnless(Encoders.hevc(), "no HEVC encoder on this simulator")
        let (engine, library) = try makeSoundEngine {
            $0.saveMode = .twoFiles
            $0.sound = .frontAndBack
        }
        engine.start()
        XCTAssertTrue(wait(engine) { $0.isReady })
        record(engine)
        let video = try XCTUnwrap(library.items().first)
        let back = try readSound(video.files[0])
        let front = try readSound(video.files[1])
        XCTAssertGreaterThan(try TestSound.level(of: .back, in: back), 0.2)
        XCTAssertLessThan(try TestSound.level(of: .front, in: back), 0.02)
        XCTAssertGreaterThan(try TestSound.level(of: .front, in: front), 0.2)
        XCTAssertLessThan(try TestSound.level(of: .back, in: front), 0.02)
        let sidecar = try Sidecar.decode(Data(contentsOf: XCTUnwrap(video.sidecar)))
        XCTAssertTrue(sidecar.hasSideSounds)
    }

    func testACompositedFileMixesTheSoundOfTheLargePictureInFront() throws {
        try XCTSkipUnless(Encoders.hevc(), "no HEVC encoder on this simulator")
        let (engine, library) = try makeSoundEngine { $0.sound = .frontAndBack }
        engine.start()
        XCTAssertTrue(wait(engine) { $0.isReady })
        record(engine)
        let video = try XCTUnwrap(library.items().first)
        let sound = try readSound(video.files[0])
        let back = try TestSound.level(of: .back, in: sound)
        let front = try TestSound.level(of: .front, in: sound)
        XCTAssertGreaterThan(back, 0.2)
        XCTAssertGreaterThan(front, 0.04)
        XCTAssertLessThan(front, 0.12)
        XCTAssertLessThan(try TestSound.level(of: nil, in: sound), 0.02)
    }

    func testTheSoundFromAllAroundStaysTheDefault() throws {
        try XCTSkipUnless(Encoders.hevc(), "no HEVC encoder on this simulator")
        let (engine, library) = try makeSoundEngine { _ in }
        engine.start()
        XCTAssertTrue(wait(engine) { $0.isReady })
        record(engine)
        let video = try XCTUnwrap(library.items().first)
        let sound = try readSound(video.files[0])
        XCTAssertGreaterThan(try TestSound.level(of: nil, in: sound), 0.2)
        XCTAssertLessThan(try TestSound.level(of: .front, in: sound), 0.02)
    }

    func testASecondBackLensKeepsTheSoundFromAllAround() throws {
        try XCTSkipUnless(Encoders.hevc(), "no HEVC encoder on this simulator")
        let (engine, library) = try makeSoundEngine {
            $0.saveMode = .twoFiles
            $0.secondSource = .ultraWide
            $0.sound = .frontAndBack
        }
        engine.start()
        XCTAssertTrue(wait(engine) { $0.isReady })
        record(engine)
        let video = try XCTUnwrap(library.items().first)
        let sidecar = try Sidecar.decode(Data(contentsOf: XCTUnwrap(video.sidecar)))
        XCTAssertNil(sidecar.sound)
        let sound = try readSound(video.files[0])
        XCTAssertGreaterThan(try TestSound.level(of: nil, in: sound), 0.2)
    }

    func testTheSameCameraShownTwiceRecordsOneCompositedFile() throws {
        try XCTSkipUnless(Encoders.hevc(), "no HEVC encoder on this simulator")
        let (engine, library) = try makeEngine {
            $0.dual.resolution = .hd720
            $0.dual.frameRate = .fps60
            $0.secondSource = .same
        }
        engine.start()
        XCTAssertTrue(wait(engine) { $0.isReady })
        XCTAssertEqual(engine.snapshot.mode, .dual)
        XCTAssertEqual(engine.snapshot.second, .same)
        XCTAssertEqual(engine.snapshot.shownTwice, .back)
        XCTAssertEqual(engine.layout.panes.count, 2)
        XCTAssertEqual(engine.layout.panes.first { $0.camera == .front }?.cropZoom, 1)
        XCTAssertNil(engine.snapshot.active?.pair?.front)
        record(engine)
        let item = try XCTUnwrap(library.items().first)
        XCTAssertEqual(item.files.map(\.lastPathComponent), ["REC_0001.mov"])
        XCTAssertFalse(item.isTwoFile)
    }

    func testTheFrontCameraShownTwiceSavesOneCleanFile() throws {
        try XCTSkipUnless(Encoders.hevc(), "no HEVC encoder on this simulator")
        let (engine, library) = try makeEngine {
            $0.dual.resolution = .hd720
            $0.dual.frameRate = .fps60
            $0.saveMode = .twoFiles
            $0.photoSaveMode = .twoFiles
            $0.secondSource = .same
            $0.sameCamera = .front
        }
        engine.start()
        XCTAssertTrue(wait(engine) { $0.isReady })
        XCTAssertEqual(engine.snapshot.shownTwice, .front)
        XCTAssertNil(engine.snapshot.active?.pair?.back)
        record(engine)
        let item = try XCTUnwrap(library.items().first)
        XCTAssertEqual(item.files.map(\.lastPathComponent), ["REC_0001_front.mov"])
        XCTAssertTrue(item.isCleanFile)
        let url = try XCTUnwrap(item.sidecar)
        let sidecar = try Sidecar.decode(Data(contentsOf: url))
        XCTAssertTrue(sidecar.files.isOneFile)
        XCTAssertTrue(sidecar.mirrorFront)
        XCTAssertEqual(sidecar.mirrorBack, true)

        engine.capturePhoto()
        XCTAssertTrue(wait(engine) { $0.notice == .photoSaved(inPhotos: false) })
        let photo = try XCTUnwrap(library.items().first { $0.kind == .photo })
        XCTAssertEqual(photo.files.count, 1)
        XCTAssertNil(photo.sidecar)
    }

    func testTurningThePhoneTurnsAWideSmallPicture() throws {
        let queue = DispatchQueue(label: "engine-tests-turn")
        let source = SyntheticFrameSource(queue: queue)
        let store = try makeStore()
        var layout = LayoutState.preset(.pip)
        layout.setPiPAspect(LayoutLimits.pipHorizontalAspect, canvasAspect: 9.0 / 16.0)
        layout.resizePiP(scale: 10)
        store.layout = layout
        let engine = try CaptureEngine(
            source: source,
            queue: queue,
            library: Library(root: temporaryDirectory()),
            store: store
        )
        engine.start()
        XCTAssertTrue(wait(engine) { $0.isReady })
        source.setPortrait(false)
        XCTAssertTrue(wait(engine) { !$0.canvas.isPortrait })
        let turned = try XCTUnwrap(engine.layout.panes.last).frame
        XCTAssertEqual(turned.height, 1, accuracy: 0.001)
        XCTAssertLessThan(turned.width, 0.4)
        source.setPortrait(true)
        XCTAssertTrue(wait(engine) { $0.canvas.isPortrait })
        XCTAssertEqual(try XCTUnwrap(engine.layout.panes.last).frame.width, 1, accuracy: 0.001)
    }

    func testTheSameCameraReachesFormatsDualCannot() throws {
        let (engine, _) = try makeEngine {
            $0.secondSource = .same
            $0.dual.frameRate = .fps60
            $0.single.frameRate = .fps60
        }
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
            $0.dual.frameRate = .fps60
            $0.saveMode = .twoFiles
            $0.photoSaveMode = .twoFiles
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
        let (engine, _) = try makeEngine {
            $0.dual.resolution = .hd720
            $0.dual.frameRate = .fps60
        }
        engine.start()
        XCTAssertTrue(wait(engine) { $0.isReady })
        XCTAssertEqual(engine.snapshot.active?.rung, Rung(.hd720, 60))
        XCTAssertEqual(engine.snapshot.previewRung, Rung(.hd720, 30))
        engine.startRecording()
        XCTAssertTrue(wait(engine) { $0.isRecording })
        XCTAssertNil(engine.snapshot.previewRung)
        XCTAssertEqual(engine.snapshot.active?.rung, Rung(.hd720, 60))
        try waitForPictures(engine, XCTUnwrap(engine.source.syntheticCameras), after: 1)
        engine.stopRecording()
        assertSaved(engine)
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
            $0.single.frameRate = .fps60
            $0.lowPowerPreview = false
        }
        off.start()
        XCTAssertTrue(wait(off) { $0.isReady })
        XCTAssertEqual(off.snapshot.active?.rung, Rung(.uhd4k, 60))
        XCTAssertNil(off.snapshot.previewRung)

        let (on, _) = try makeEngine {
            $0.mode = .single
            $0.single.frameRate = .fps60
        }
        on.start()
        XCTAssertTrue(wait(on) { $0.isReady })
        XCTAssertEqual(on.snapshot.active?.rung, Rung(.uhd4k, 60))
        XCTAssertEqual(on.snapshot.previewRung, Rung(.hd1080, 30))
    }

    func testAPhotoComesFromTheFullFormatAndThePreviewReturns() throws {
        try XCTSkipUnless(Encoders.hevc(), "no HEVC encoder on this simulator")
        let (engine, library) = try makeEngine {
            $0.dual.resolution = .hd720
            $0.dual.frameRate = .fps60
        }
        engine.start()
        XCTAssertTrue(wait(engine) { $0.isReady && $0.previewRung != nil })
        engine.capturePhoto()
        XCTAssertTrue(wait(engine) { $0.notice == .photoSaved(inPhotos: false) })
        XCTAssertTrue(wait(engine) { $0.previewRung == Rung(.hd720, 30) })
        XCTAssertEqual(library.items().count(where: { $0.kind == .photo }), 1)
    }

    func testCriticalPressureStepsTheFormatDown() throws {
        let (engine, _) = try makeEngine {
            $0.mode = .single
            $0.single.frameRate = .fps60
        }
        engine.start()
        XCTAssertTrue(wait(engine) { $0.isReady })
        engine.queue.async { engine.receive(.thermal(.critical)) }
        XCTAssertTrue(wait(engine) { $0.active?.rung == Rung(.uhd4k, 30) })
        XCTAssertEqual(engine.snapshot.thermal, .critical)
    }

    func testGoingHotAgainDoesNotLoseAnotherStep() throws {
        let (engine, _) = try makeEngine {
            $0.mode = .single
            $0.single.frameRate = .fps60
        }
        engine.start()
        XCTAssertTrue(wait(engine) { $0.isReady })
        engine.queue.async { engine.receive(.thermal(.critical)) }
        XCTAssertTrue(wait(engine) { $0.active?.rung == Rung(.uhd4k, 30) })
        engine.queue.async { engine.receive(.thermal(.serious)) }
        XCTAssertTrue(wait(engine) { $0.thermal == .serious })
        engine.queue.async { engine.receive(.thermal(.critical)) }
        XCTAssertTrue(wait(engine) { $0.thermal == .critical })
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        XCTAssertEqual(engine.snapshot.active?.rung, Rung(.uhd4k, 30))
    }

    func testHeldCamerasStayOffUntilReleased() throws {
        let (engine, _) = try makeEngine { _ in }
        engine.start()
        XCTAssertTrue(wait(engine) { $0.isReady })
        let source = try XCTUnwrap(engine.source as? SyntheticFrameSource)
        func isRunning() -> Bool {
            engine.queue.sync { source.isRunning }
        }
        XCTAssertTrue(isRunning())
        engine.hold()
        XCTAssertTrue(wait(engine) { _ in !isRunning() })
        // The app goes to the background and comes back with the library still open.
        engine.suspend()
        engine.resume()
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        XCTAssertFalse(isRunning())
        engine.release()
        XCTAssertTrue(wait(engine) { _ in isRunning() })
    }

    func testTheTorchBelongsToTheBackCameraAndGoesOffWithEveryPause() throws {
        let store = try makeStore()
        let (engine, _) = try makeEngine(store: store) { $0.dual.resolution = .hd1080 }
        engine.start()
        XCTAssertTrue(wait(engine) { $0.isReady && $0.torch == .off })
        engine.setTorch(true)
        XCTAssertTrue(wait(engine) { $0.torch == .on })
        store.update { $0.dual.resolution = .hd720 }
        XCTAssertTrue(wait(engine) { $0.isReady && $0.active?.rung.resolution == .hd720 })
        XCTAssertEqual(engine.snapshot.torch, .on)

        engine.hold()
        XCTAssertTrue(wait(engine) { $0.torch == .off })
        engine.release()
        engine.setTorch(true)
        XCTAssertTrue(wait(engine) { $0.torch == .on })
        engine.suspend()
        XCTAssertTrue(wait(engine) { $0.torch == .off })
        engine.resume()

        store.update {
            $0.mode = .single
            $0.singleCamera = .front
        }
        XCTAssertTrue(wait(engine) { $0.torch == .absent })
        engine.setTorch(true)
        engine.queue.sync {}
        RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        XCTAssertEqual(engine.snapshot.torch, .absent)
    }

    func testASessionThatStaysDeadTakesTheTorchAway() throws {
        let (engine, _) = try makeEngine { _ in }
        engine.start()
        XCTAssertTrue(wait(engine) { $0.isReady })
        engine.setTorch(true)
        XCTAssertTrue(wait(engine) { $0.torch == .on })
        // More errors in a row than are answered with a restart.
        for _ in 0 ... RestartBudget.limit {
            engine.queue.async { engine.receive(.failed("test")) }
        }
        XCTAssertTrue(wait(engine) { $0.torch == .off })
    }

    func testAHotPhoneTakesTheTorchAway() throws {
        let (engine, _) = try makeEngine { _ in }
        engine.start()
        XCTAssertTrue(wait(engine) { $0.isReady })
        let source = try XCTUnwrap(engine.source as? SyntheticFrameSource)
        engine.setTorch(true)
        XCTAssertTrue(wait(engine) { $0.torch == .on })
        source.setTorchAvailable(false)
        XCTAssertTrue(wait(engine) { $0.torch == .unavailable })
        source.setTorchAvailable(true)
        XCTAssertTrue(wait(engine) { $0.torch == .off })
    }

    func testTheTorchStaysThroughTheFormatSwitchesOfARecording() throws {
        try XCTSkipUnless(Encoders.hevc(), "no HEVC encoder on this simulator")
        let (engine, _) = try makeEngine {
            $0.dual.resolution = .hd720
            $0.dual.frameRate = .fps60
        }
        engine.start()
        XCTAssertTrue(wait(engine) { $0.isReady })
        engine.setTorch(true)
        XCTAssertTrue(wait(engine) { $0.torch == .on })
        record(engine)
        XCTAssertTrue(wait(engine) { $0.previewRung == Rung(.hd720, 30) })
        XCTAssertEqual(engine.snapshot.torch, .on)
    }

    func testAPreparedRecordingRunsTheFullFormatAheadAndGivesItBack() throws {
        let box = SourceBox()
        let (engine, _) = try makeEngine(source: box.make) {
            $0.dual.resolution = .hd720
            $0.dual.frameRate = .fps60
        }
        engine.start()
        XCTAssertTrue(wait(engine) { $0.isReady && $0.previewRung == Rung(.hd720, 30) })
        engine.prepareRecording()
        XCTAssertTrue(wait(engine) { $0.previewRung == nil })
        XCTAssertFalse(engine.snapshot.isStarting)
        XCTAssertFalse(engine.snapshot.isRecording)
        engine.cancelPreparedRecording()
        XCTAssertTrue(wait(engine) { $0.previewRung == Rung(.hd720, 30) })

        // Taken back before the switch is done: it runs to its end, then the lighter format follows.
        let before = engine.queue.sync { box.source?.lighterAsked.count ?? 0 }
        // Asked from the queue itself, so that both are there before the source answers.
        engine.queue.sync {
            engine.prepareRecording()
            engine.cancelPreparedRecording()
        }
        XCTAssertTrue(wait(engine) { snapshot in
            let asked = engine.queue.sync { Array(box.source?.lighterAsked.dropFirst(before) ?? []) }
            return asked == [false, true] && snapshot.previewRung == Rung(.hd720, 30)
        })
    }

    private func photoSize(_ url: URL) throws -> CGSize {
        let image = try XCTUnwrap(CIImage(contentsOf: url, options: [.applyOrientationProperty: true]))
        return image.extent.size
    }

    func testPhotoOutputsTakeAComposedPhotoWithoutLeavingThePreviewFormat() throws {
        try XCTSkipUnless(Encoders.hevc(), "no HEVC encoder on this simulator")
        let box = SourceBox()
        let (engine, library) = try makeEngine(source: box.make) {
            $0.dual.resolution = .hd720
            $0.dual.frameRate = .fps60
        }
        engine.start()
        XCTAssertTrue(wait(engine) { $0.isReady && $0.previewRung != nil })
        engine.capturePhoto()
        XCTAssertTrue(wait(engine) { $0.notice == .photoSaved(inPhotos: false) })
        XCTAssertEqual(engine.snapshot.previewRung, Rung(.hd720, 30))
        XCTAssertEqual(engine.queue.sync { box.source?.photoRequests }, 1)
        let photo = try XCTUnwrap(library.items().first { $0.kind == .photo })
        XCTAssertEqual(photo.files.count, 1)
        let size = try photoSize(XCTUnwrap(photo.primaryFile))
        XCTAssertEqual(size.width / size.height, 1080.0 / 1920.0, accuracy: 0.01)
    }

    func testPhotoOutputsWriteTwoFilesAsDelivered() throws {
        try XCTSkipUnless(Encoders.hevc(), "no HEVC encoder on this simulator")
        let box = SourceBox()
        let (engine, library) = try makeEngine(source: box.make) {
            $0.dual.resolution = .hd720
            $0.dual.frameRate = .fps60
            $0.saveMode = .twoFiles
            $0.photoSaveMode = .twoFiles
        }
        engine.start()
        XCTAssertTrue(wait(engine) { $0.isReady })
        engine.capturePhoto()
        XCTAssertTrue(wait(engine) { $0.notice == .photoSaved(inPhotos: false) })
        let photo = try XCTUnwrap(library.items().first { $0.kind == .photo })
        XCTAssertEqual(photo.files.map(\.lastPathComponent), ["IMG_0001_back.heic", "IMG_0001_front.heic"])
        XCTAssertNotNil(photo.sidecar)
        let delivered = engine.queue.sync { box.source?.delivered ?? [:] }
        XCTAssertEqual(try Data(contentsOf: photo.files[0]), delivered[.back])
        XCTAssertEqual(try Data(contentsOf: photo.files[1]), delivered[.front])
    }

    private func stabilized(_ engine: CaptureEngine) throws -> Set<CameraPosition> {
        let source = try XCTUnwrap(engine.source as? SyntheticFrameSource)
        return engine.queue.sync { source.stabilized }
    }

    private func synthetic(
        _ change: @escaping (SyntheticFrameSource) -> Void
    ) -> (DispatchQueue) -> FrameSource {
        { queue in
            let source = SyntheticFrameSource(queue: queue)
            change(source)
            return source
        }
    }

    func testStabilizationHoldsThroughEveryFormatTheCameraRuns() throws {
        let store = try makeStore()
        let (engine, _) = try makeEngine(store: store) {
            $0.dual.resolution = .hd720
            $0.dual.frameRate = .fps60
            $0.stabilization = true
        }
        engine.start()
        XCTAssertTrue(wait(engine) { $0.isReady && $0.previewRung == Rung(.hd720, 30) })
        XCTAssertEqual(try stabilized(engine), [.back, .front])
        engine.prepareRecording()
        XCTAssertTrue(wait(engine) { $0.previewRung == nil })
        XCTAssertEqual(try stabilized(engine), [.back, .front])
        engine.cancelPreparedRecording()
        XCTAssertTrue(wait(engine) { $0.previewRung == Rung(.hd720, 30) })
        XCTAssertEqual(try stabilized(engine), [.back, .front])
        store.update { $0.stabilization = false }
        engine.queue.sync {}
        XCTAssertTrue(wait(engine) { $0.isReady })
        XCTAssertTrue(wait(engine) { _ in (try? stabilized(engine))?.isEmpty == true })
    }

    func testOnlyCamerasThatCanAreStabilized() throws {
        let source = synthetic { $0.stabilizationSupport = [.back] }
        let (engine, _) = try makeEngine(source: source) { $0.stabilization = true }
        engine.start()
        XCTAssertTrue(wait(engine) { $0.isReady })
        XCTAssertEqual(try stabilized(engine), [.back])
        XCTAssertFalse(engine.snapshot.stabilizationUnavailable)
    }

    func testAFormatThatDoesNotFitWithStabilizationRunsWithoutIt() throws {
        let source = synthetic { $0.stabilizationSurcharge = 0.5 }
        let (engine, _) = try makeEngine(source: source) { $0.stabilization = true }
        engine.start()
        XCTAssertTrue(wait(engine) { $0.isReady })
        XCTAssertEqual(engine.snapshot.active?.rung, Rung(.hd1080, 30))
        XCTAssertFalse(engine.snapshot.fellBack)
        XCTAssertEqual(try stabilized(engine), [])
        XCTAssertTrue(engine.snapshot.stabilizationUnavailable)
    }

    func testOneStabilizedCameraRecordsWithTheOtherOne() throws {
        try XCTSkipUnless(Encoders.hevc(), "no HEVC encoder on this simulator")
        let source = synthetic { $0.stabilizationSupport = [.back] }
        let (engine, library) = try makeEngine(source: source) {
            $0.dual.resolution = .hd720
            $0.stabilization = true
        }
        engine.start()
        XCTAssertTrue(wait(engine) { $0.isReady })
        // The back camera is late, yet the two pictures shown are of the same instant.
        XCTAssertTrue(wait(engine) { _ in shownTimes(engine).count == 2 })
        for _ in 0 ..< 10 {
            let times = shownTimes(engine)
            XCTAssertNotNil(times[.back])
            XCTAssertEqual(times[.back], times[.front])
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        record(engine)
        engine.capturePhoto()
        XCTAssertTrue(wait(engine) { $0.notice == .photoSaved(inPhotos: false) })
        XCTAssertEqual(library.items().count, 2)
        XCTAssertEqual(try stabilized(engine), [.back])
    }

    /// When the pictures on screen were captured; the synthetic cameras capture both at the same time.
    private func shownTimes(_ engine: CaptureEngine) -> [CameraPosition: Double] {
        engine.queue.sync { engine.latest.mapValues(\.time.seconds) }
    }

    func testCamerasTooFarApartRunWithoutStabilizationAlsoAfterARestart() throws {
        let store = try makeStore()
        let source = synthetic {
            $0.stabilizationSupport = [.back]
            $0.stabilizationDelay = 12
        }
        let (engine, _) = try makeEngine(source: source, store: store, pictures: .max) { $0.stabilization = true }
        engine.start()
        XCTAssertTrue(wait(engine) { $0.isReady })
        XCTAssertTrue(wait(engine) { _ in (try? stabilized(engine))?.isEmpty == true })
        XCTAssertTrue(engine.snapshot.stabilizationUnavailable)
        // A new format asks again, and gets none.
        store.update { $0.dual.resolution = .hd720 }
        XCTAssertTrue(wait(engine) { $0.isReady && $0.active?.rung.resolution == .hd720 })
        XCTAssertEqual(try stabilized(engine), [])
        engine.suspend()

        let (restarted, _) = try makeEngine(source: source, keepsCache: true, pictures: .max) {
            $0.stabilization = true
        }
        restarted.start()
        XCTAssertTrue(wait(restarted) { $0.isReady })
        XCTAssertEqual(try stabilized(restarted), [])
        XCTAssertTrue(restarted.snapshot.stabilizationUnavailable)
    }

    func testADelayOnlyTheRecordingFormatCannotBridgeIsSeenBeforeARecording() throws {
        let store = try makeStore()
        let source = synthetic {
            $0.stabilizationSupport = [.back]
            $0.stabilizationDelay = 5
        }
        let (engine, _) = try makeEngine(source: source, store: store, pictures: .max) {
            $0.dual.resolution = .hd720
            $0.dual.frameRate = .fps60
            $0.stabilization = true
        }
        engine.start()
        XCTAssertTrue(wait(engine) { $0.isReady })
        XCTAssertEqual(engine.snapshot.previewRung, Rung(.hd720, 30))
        // Five frames of the preview would still meet; the same time is ten frames of a recording at 60.
        let measured: () -> [Double?] = {
            engine.queue.sync { CameraPosition.allCases.map { engine.delays.delay(of: $0) } }
        }
        XCTAssertTrue(wait(engine) { $0.stabilizationUnavailable }, "arrival delays \(measured())")
        XCTAssertTrue(wait(engine) { _ in (try? stabilized(engine))?.isEmpty == true })
        // At 30 the same cameras still meet.
        store.update { $0.dual.frameRate = .fps30 }
        XCTAssertTrue(wait(engine) { $0.isReady && $0.active?.rung.frameRate == 30 })
        XCTAssertEqual(try stabilized(engine), [.back])
        XCTAssertFalse(engine.snapshot.stabilizationUnavailable)
    }

    func testARecordingKeepsItsSessionWhenTheCamerasTurnOutTooFarApart() throws {
        try XCTSkipUnless(Encoders.hevc(), "no HEVC encoder on this simulator")
        let source = synthetic {
            $0.stabilizationSupport = [.back]
            $0.stabilizationDelay = 12
            // No frames yet: the delays are measured once the recording runs.
            $0.setSilent([.back, .front])
        }
        let (engine, library) = try makeEngine(source: source, drainTimeout: 60) {
            $0.dual.resolution = .hd720
            $0.stabilization = true
        }
        let cameras = try XCTUnwrap(engine.source as? SyntheticFrameSource)
        engine.start()
        XCTAssertTrue(wait(engine) { $0.isReady })
        engine.startRecording()
        XCTAssertTrue(wait(engine) { $0.isRecording })
        cameras.setSilent([])
        XCTAssertTrue(wait(engine, timeout: 60) { $0.stabilizationUnavailable })
        waitForPictures(engine, cameras, after: 0.5)
        XCTAssertTrue(engine.snapshot.isRecording)
        XCTAssertEqual(try stabilized(engine), [.back])
        engine.stopRecording()
        assertSaved(engine)
        XCTAssertEqual(library.items().count, 1)
        XCTAssertTrue(wait(engine) { _ in (try? stabilized(engine))?.isEmpty == true })
    }

    func testTheEndOfARecordingChangesLensAndStabilizationAtOnce() throws {
        try XCTSkipUnless(Encoders.hevc(), "no HEVC encoder on this simulator")
        let box = SourceBox()
        let (engine, _) = try makeEngine(source: box.make) {
            $0.dual.resolution = .hd720
            $0.dual.frameRate = .fps60
            $0.stabilization = true
        }
        let source = try XCTUnwrap(box.source)
        source.inner.stabilizationSupport = [.back]
        source.inner.stabilizationDelay = 12
        // No frames before the recording: its delays are the first to be measured.
        source.inner.setSilent([.back, .front])
        engine.start()
        XCTAssertTrue(wait(engine) { $0.isReady })
        engine.startRecording()
        XCTAssertTrue(wait(engine) { $0.isRecording })
        source.inner.setSilent([])
        // The telephoto lens takes this over once the recording has ended.
        engine.setZoom(5, of: .back, settles: true)
        XCTAssertTrue(wait(engine, timeout: 60) { $0.stabilizationUnavailable })
        // Its frames come in time.
        engine.queue.sync { source.inner.stabilizationDelay = 1 }
        let before = engine.queue.sync { source.lighterAsked.count }
        engine.stopRecording()
        // What was found for the wide lens says nothing about this one.
        XCTAssertTrue(wait(engine) {
            !$0.isRecording && $0.isReady && $0.zoom[.back]?.running == .telephoto && !$0.stabilizationUnavailable
        })
        waitForPictures(engine, source.inner, after: 0.5)
        XCTAssertEqual(engine.queue.sync { source.lighterAsked.count }, before + 1)
        XCTAssertEqual(engine.queue.sync { source.inner.stabilized }, [.back])
    }

    func testDelaysAreMeasuredAnewWheneverTheHeatCapChanges() throws {
        try XCTSkipUnless(Encoders.hevc(), "no HEVC encoder on this simulator")
        let (engine, _) = try makeEngine {
            $0.dual.resolution = .hd720
            $0.dual.frameRate = .fps60
            $0.lowPowerPreview = false
            $0.stabilization = true
        }
        let source = try XCTUnwrap(engine.source as? SyntheticFrameSource)
        func isMeasured() -> Bool {
            engine.queue.sync { engine.delays.delay(of: .back) != nil }
        }
        engine.start()
        XCTAssertTrue(wait(engine) { $0.isReady })
        engine.startRecording()
        XCTAssertTrue(wait(engine) { $0.isRecording })
        waitForPictures(engine, source, after: 0.5)
        engine.queue.sync {
            XCTAssertNotNil(engine.delays.delay(of: .back))
            engine.receive(.thermal(.serious))
            XCTAssertNil(engine.delays.delay(of: .back))
        }
        XCTAssertTrue(wait(engine) { _ in isMeasured() })
        // Without frames nothing is measured after the cap is lifted, which the end of the recording does.
        source.setSilent([.back, .front])
        engine.queue.async { engine.receive(.thermal(.fair)) }
        engine.stopRecording()
        assertSaved(engine)
        XCTAssertTrue(wait(engine) { _ in engine.queue.sync { source.currentFrameRate } == 60 })
        XCTAssertFalse(isMeasured())
    }

    /// Waits until frames captured this long from now have reached the engine: a recording has that much of pictures
    /// and sound then, however long the simulator takes for it.
    private func waitForPictures(
        _ engine: CaptureEngine,
        _ source: SyntheticFrameSource,
        after seconds: Double,
        of camera: CameraPosition = .back
    ) {
        // The cameras' own clock: a test can stop the one the engine reads.
        let target = source.now.seconds + seconds
        XCTAssertTrue(
            wait(engine, timeout: 60) { _ in engine.queue.sync { source.delivered[camera]?.seconds ?? 0 } > target },
            soundLog(since: began)
        )
    }

    /// A stabilized recording with pictures in it, stopped while the cameras stall: the last frames from before
    /// the stop cannot come, so it stays open.
    private func stalledStop(
        drainTimeout: TimeInterval = 60
    ) throws -> (CaptureEngine, Library, SyntheticFrameSource) {
        try XCTSkipUnless(Encoders.hevc(), "no HEVC encoder on this simulator")
        let (engine, library) = try makeEngine(drainTimeout: drainTimeout) {
            $0.dual.resolution = .hd720
            $0.stabilization = true
        }
        let source = try XCTUnwrap(engine.source as? SyntheticFrameSource)
        engine.start()
        XCTAssertTrue(wait(engine) { $0.isReady })
        engine.startRecording()
        XCTAssertTrue(wait(engine) { $0.isRecording })
        waitForPictures(engine, source, after: 0.5)
        source.setSilent([.back, .front])
        engine.stopRecording()
        engine.queue.sync {}
        XCTAssertTrue(engine.snapshot.isRecording)
        return (engine, library, source)
    }

    func testSidesThatFallSilentWhileAStopWaitsBringNoFallback() throws {
        try XCTSkipUnless(Encoders.hevc(), "no HEVC encoder on this simulator")
        let (engine, _) = try makeEngine(source: { SyntheticFrameSource(queue: $0, audio: true) }, drainTimeout: 60) {
            $0.dual.resolution = .hd720
            $0.sound = .frontAndBack
            $0.stabilization = true
        }
        let source = try XCTUnwrap(engine.source as? SyntheticFrameSource)
        engine.start()
        XCTAssertTrue(wait(engine) { $0.isReady })
        engine.startRecording()
        XCTAssertTrue(wait(engine) { $0.isRecording })
        waitForPictures(engine, source, after: 0.5)
        // The front camera stalls: the stop stays open while the back one delivers, and the sides are gone.
        source.setSilent([.front])
        engine.stopRecording()
        engine.queue.sync {}
        source.silenceSides()
        waitForPictures(engine, source, after: 2.5)
        XCTAssertTrue(engine.snapshot.isRecording)
        XCTAssertEqual(engine.queue.sync { source.sound }, .frontAndBack)
        source.setSilent([])
        assertSaved(engine)
    }

    func testAStopEndsTheRecordingWhenTheLastFramesNeverCome() throws {
        let (engine, library, _) = try stalledStop(drainTimeout: 1.5)
        assertSaved(engine)
        XCTAssertEqual(library.items().count, 1)
    }

    func testLeavingTheAppEndsAStopThatStillWaits() throws {
        let (engine, library, _) = try stalledStop()
        let saved = expectation(description: "saved")
        engine.suspend { saved.fulfill() }
        wait(for: [saved], timeout: 20)
        // The user had stopped: it was not the interruption that ended the recording.
        XCTAssertEqual(engine.snapshot.notice, .saved(inPhotos: false))
        XCTAssertFalse(engine.snapshot.isRecording)
        XCTAssertEqual(library.items().count, 1)
    }

    func testLeavingTheAppWaitsForARecordingThatWasJustStopped() throws {
        try XCTSkipUnless(Encoders.hevc(), "no HEVC encoder on this simulator")
        let (engine, _) = try makeEngine {
            $0.dual.resolution = .hd720
            $0.dual.frameRate = .fps60
        }
        engine.start()
        XCTAssertTrue(wait(engine) { $0.isReady })
        engine.startRecording()
        XCTAssertTrue(wait(engine) { $0.isRecording })
        try waitForPictures(engine, XCTUnwrap(engine.source.syntheticCameras), after: 1)
        let saved = expectation(description: "saved")
        engine.stopRecording()
        engine.suspend {
            XCTAssertFalse(engine.snapshot.isRecording)
            XCTAssertEqual(engine.snapshot.notice, .saved(inPhotos: false))
            saved.fulfill()
        }
        wait(for: [saved], timeout: 20)
    }

    func testLeavingTheAppWaitsForAPhotoThatWasJustTaken() throws {
        try XCTSkipUnless(Encoders.hevc(), "no HEVC encoder on this simulator")
        let (engine, _) = try makeEngine {
            $0.dual.resolution = .hd720
            // No lighter preview format: the picture is grabbed right at the press.
            $0.dual.frameRate = .fps30
        }
        let source = try XCTUnwrap(engine.source as? SyntheticFrameSource)
        engine.start()
        XCTAssertTrue(wait(engine) { $0.isReady })
        waitForPictures(engine, source, after: 0.3)
        let saved = expectation(description: "saved")
        engine.capturePhoto()
        engine.suspend {
            XCTAssertEqual(engine.snapshot.notice, .photoSaved(inPhotos: false))
            saved.fulfill()
        }
        wait(for: [saved], timeout: 20)
    }

    /// The sizes tell a photo of the outputs from one made of video pictures, composed at the size of the canvas.
    private let outputPhoto = CGSize(width: 450, height: 800)
    private let videoPhoto = CGSize(width: 1080, height: 1920)

    private func photoSizes(_ library: Library) throws -> [CGSize] {
        try library.items().filter { $0.kind == .photo }.map { try photoSize(XCTUnwrap($0.primaryFile)) }
    }

    private func isRunning(_ engine: CaptureEngine, _ source: PhotoOutputSource) -> Bool {
        // A stop that was asked for on the queue has run by the second turn.
        engine.queue.sync {}
        return engine.queue.sync { source.inner.isRunning }
    }

    /// A photo the outputs were asked for and have not answered yet.
    private func photoUnderWay(
        location: LocationProvider? = nil,
        _ change: (inout AppSettings) -> Void = { _ in }
    ) throws -> (CaptureEngine, Library, PhotoOutputSource) {
        try XCTSkipUnless(Encoders.hevc(), "no HEVC encoder on this simulator")
        let box = SourceBox()
        let (engine, library) = try makeEngine(source: box.make, location: location, change)
        engine.start()
        XCTAssertTrue(wait(engine) { $0.isReady })
        let source = try XCTUnwrap(box.source)
        // The video has both pictures, for a photo that has to be made of them.
        XCTAssertTrue(wait(engine) { _ in engine.queue.sync { engine.latest.count == 2 } })
        engine.queue.sync { source.holdsPhotos = true }
        engine.capturePhoto()
        XCTAssertTrue(wait(engine) { _ in engine.queue.sync { source.photoRequests } == 1 })
        return (engine, library, source)
    }

    /// As the scene delegate leaves the app: done once what was taken is saved.
    private func leave(_ engine: CaptureEngine) -> XCTestExpectation {
        let done = expectation(description: "left")
        engine.prepareToLeave()
        engine.suspend {
            XCTAssertEqual(engine.snapshot.notice, .photoSaved(inPhotos: false))
            done.fulfill()
        }
        return done
    }

    /// Returns once everything that was to be written is.
    private func waitForWriting(_ engine: CaptureEngine) {
        let done = expectation(description: "written")
        engine.suspend { done.fulfill() }
        wait(for: [done], timeout: 20)
    }

    func testAPhotoThatDoesNotArriveIsSavedFromTheVideo() throws {
        let (engine, library, source) = try photoUnderWay(location: FixedLocation()) { $0.location = true }
        let left = leave(engine)
        XCTAssertFalse(isRunning(engine, source))
        wait(for: [left], timeout: 20)
        XCTAssertEqual(try photoSizes(library), [videoPhoto])
        let file = try XCTUnwrap(library.items().first?.primaryFile)
        try assertPlace(of: file)
        let middle = try color(inPhoto: file, x: 0.5, y: 0.25)
        XCTAssertGreaterThan(middle.blue, middle.red)
        let small = engine.layout.panes[1].frame
        let front = try color(inPhoto: file, x: small.x + small.width / 2, y: small.y + small.height / 2)
        XCTAssertGreaterThan(front.red, front.blue)
        // An answer that comes after all changes nothing.
        engine.queue.sync { source.answer() }
        waitForWriting(engine)
        XCTAssertEqual(library.items().count, 1)
    }

    /// The grab of the video that replaces it needs the full format first, which does not come in time either.
    func testAPhotoThatFailsAsTheAppIsLeftIsSavedFromTheVideo() throws {
        let (engine, library, source) = try photoUnderWay {
            $0.dual.resolution = .hd720
            $0.dual.frameRate = .fps60
        }
        XCTAssertTrue(wait(engine) { $0.previewRung != nil })
        let canvas = engine.snapshot.canvas
        engine.prepareToLeave()
        engine.queue.sync {
            source.photoFailure = "cut off"
            source.answer()
            source.holdsFormats = true
        }
        wait(for: [leave(engine)], timeout: 20)
        XCTAssertEqual(try photoSizes(library), [CGSize(width: canvas.width, height: canvas.height)])
    }

    func testAPhotoThatArrivesAsTheAppIsLeftIsSavedInFull() throws {
        let (engine, library, source) = try photoUnderWay()
        engine.prepareToLeave()
        engine.queue.sync { source.answer() }
        wait(for: [leave(engine)], timeout: 20)
        XCTAssertEqual(try photoSizes(library), [outputPhoto])
    }

    func testAPhotoThatCannotBeComposedIsSavedFromTheVideo() throws {
        let (engine, library, source) = try photoUnderWay()
        engine.prepareToLeave()
        engine.queue.sync {
            source.garblesPhotos = true
            source.answer()
        }
        wait(for: [leave(engine)], timeout: 20)
        XCTAssertEqual(try photoSizes(library), [videoPhoto])
    }

    func testAPhotoThatCannotBeComposedInFrontIsSavedFromTheVideoToo() throws {
        let (engine, library, source) = try photoUnderWay()
        engine.queue.sync {
            source.garblesPhotos = true
            source.answer()
        }
        XCTAssertTrue(wait(engine) { $0.notice == .photoSaved(inPhotos: false) })
        XCTAssertEqual(try photoSizes(library), [videoPhoto])
    }

    func testLeavingCanWaitForTheFallback() throws {
        let (engine, library, _) = try photoUnderWay()
        XCTAssertEqual(engine.prepareToLeave().wait(timeout: .now() + 20), .success)
        // Nothing is left to render or encode: the file is there as soon as the app has left.
        let left = expectation(description: "left")
        engine.suspend { left.fulfill() }
        wait(for: [left], timeout: 20)
        XCTAssertEqual(try photoSizes(library), [videoPhoto])
    }

    func testBeingInactiveAloneSavesTheFullPhotoAndNoSecondOne() throws {
        let (engine, library, source) = try photoUnderWay()
        engine.prepareToLeave()
        engine.queue.sync { source.answer() }
        XCTAssertTrue(wait(engine) { $0.notice == .photoSaved(inPhotos: false) })
        XCTAssertTrue(isRunning(engine, source))
        // Leaving later finds nothing to make up for.
        waitForWriting(engine)
        XCTAssertEqual(try photoSizes(library), [outputPhoto])
    }

    func testTwoFilesSavedFromTheVideoKeepTheirSidecar() throws {
        let (engine, library, _) = try photoUnderWay {
            $0.saveMode = .twoFiles
            $0.photoSaveMode = .twoFiles
        }
        wait(for: [leave(engine)], timeout: 20)
        let photo = try XCTUnwrap(library.items().first)
        let size = CGSize(width: 360, height: 640)
        XCTAssertEqual(try photo.files.map { try photoSize($0) }, [size, size])
        let sidecar = try Sidecar.decode(Data(contentsOf: XCTUnwrap(photo.sidecar)))
        XCTAssertEqual([sidecar.files.back, sidecar.files.front], photo.files.map(\.lastPathComponent))
    }

    func testAPhotoFromBeforeTheAppWasLeftIsSavedOnceAndTheShutterWorksAtOnce() throws {
        let (engine, library, source) = try photoUnderWay()
        let left = leave(engine)
        engine.resume()
        engine.queue.sync { source.holdsPhotos = false }
        engine.capturePhoto()
        XCTAssertTrue(wait(engine) { _ in library.items().count == 2 })
        wait(for: [left], timeout: 20)
        engine.queue.sync { source.answer() }
        waitForWriting(engine)
        XCTAssertEqual(library.items().count, 2)
        XCTAssertEqual(try Set(photoSizes(library).map(\.width)), [videoPhoto.width, outputPhoto.width])
    }

    func testAHotPhoneTakesThePhotoUnderWayFromTheVideo() throws {
        let (engine, library, source) = try photoUnderWay()
        engine.queue.async { engine.receive(.thermal(.shutdown)) }
        XCTAssertTrue(wait(engine) { $0.notice == .photoSaved(inPhotos: false) })
        XCTAssertEqual(try photoSizes(library), [videoPhoto])
        XCTAssertFalse(isRunning(engine, source))
    }

    func testLeavingTheAppWithoutAPhotoUnderWayStopsTheCamerasAndMakesNothing() throws {
        let box = SourceBox()
        let (engine, library) = try makeEngine(source: box.make) { _ in }
        engine.start()
        XCTAssertTrue(wait(engine) { $0.isReady })
        let source = try XCTUnwrap(box.source)
        engine.prepareToLeave()
        waitForWriting(engine)
        XCTAssertFalse(isRunning(engine, source))
        XCTAssertTrue(library.items().isEmpty)
        XCTAssertNil(engine.snapshot.notice)
    }

    /// Without photo outputs a photo switches to the full format first: left before that is done, it is made from
    /// the preview.
    func testAPhotoStillSwitchingFormatsIsSavedFromThePreview() throws {
        try XCTSkipUnless(Encoders.hevc(), "no HEVC encoder on this simulator")
        let (engine, library) = try makeEngine {
            $0.dual.resolution = .hd720
            $0.dual.frameRate = .fps60
        }
        engine.start()
        XCTAssertTrue(wait(engine) { $0.isReady && $0.previewRung != nil })
        XCTAssertTrue(wait(engine) { _ in engine.queue.sync { engine.latest.count == 2 } })
        let canvas = engine.snapshot.canvas
        // Asked from the queue itself, so that all of it is there before the source answers.
        let left = engine.queue.sync {
            engine.capturePhoto()
            return leave(engine)
        }
        wait(for: [left], timeout: 20)
        XCTAssertEqual(try photoSizes(library), [CGSize(width: canvas.width, height: canvas.height)])
    }

    func testAPhotoWithoutPicturesYetFailsWithANotice() throws {
        let box = SourceBox()
        let (engine, library) = try makeEngine(source: box.make) { _ in }
        engine.start()
        XCTAssertTrue(wait(engine) { $0.isReady })
        let source = try XCTUnwrap(box.source)
        engine.queue.sync { source.holdsFormats = true }
        engine.setZoom(0.5, of: .back, settles: true)
        engine.capturePhoto()
        engine.prepareToLeave()
        let left = expectation(description: "left")
        engine.suspend {
            XCTAssertEqual(engine.snapshot.notice, .photoFailed)
            left.fulfill()
        }
        wait(for: [left], timeout: 20)
        XCTAssertEqual(engine.queue.sync { source.photoRequests }, 0)
        XCTAssertTrue(library.items().isEmpty)
    }

    func testAnInterruptionEndsAStopThatStillWaits() throws {
        let (engine, library, _) = try stalledStop()
        engine.queue.async { engine.receive(.interrupted("a call")) }
        assertSaved(engine)
        XCTAssertEqual(library.items().count, 1)
    }

    func testASecondTapWhileAStopStillWaitsChangesNothing() throws {
        let (engine, library, source) = try stalledStop()
        engine.stopRecording()
        engine.startRecording()
        engine.queue.sync {}
        XCTAssertTrue(engine.snapshot.isRecording)
        source.setSilent([])
        assertSaved(engine)
        engine.queue.sync {}
        XCTAssertFalse(engine.snapshot.isStarting)
        XCTAssertFalse(engine.snapshot.isRecording)
        XCTAssertEqual(library.items().count, 1)
    }

    private struct StabilizedTake {
        let engine: CaptureEngine
        let library: Library
        /// The time of the stop in seconds of the file, none too early.
        let stop: Double
        /// How many pictures the cameras took for it at least.
        let pictures: Int
        /// How long before the stop the last of them was taken.
        let stall: Double
    }

    /// The encoder of a simulator takes five pictures and then none for about two seconds, also when nothing is
    /// stabilized. What is measured in a file has to come after that.
    private static let encoderStart = 5.0

    /// Pictures that arrive half a second late: the recording waits for those from before the stop.
    private func recordStabilized() throws -> StabilizedTake {
        let (engine, library) = try makeEngine(source: { queue in
            let source = MicrophoneSource(queue: queue)
            source.cameras.stabilizationDelay = 8
            return source
        }, drainTimeout: 60) {
            $0.dual.resolution = .hd720
            $0.stabilization = true
        }
        let microphone = try XCTUnwrap(engine.source as? MicrophoneSource)
        let source = microphone.cameras
        engine.start()
        XCTAssertTrue(wait(engine) { $0.isReady }, soundLog(since: began))
        engine.startRecording()
        XCTAssertTrue(wait(engine) { $0.isRecording }, soundLog(since: began))
        let recording = engine.queue.sync { engine.source.now.seconds }
        waitForPictures(engine, source, after: EngineTests.encoderStart)
        // The cameras stall around the stop: what was captured before it is still to come.
        source.setSilent([.back, .front])
        engine.stopRecording()
        // Read after the engine took the stop: none too early.
        let stopped = engine.queue.sync { engine.source.now.seconds }
        XCTAssertTrue(engine.snapshot.isRecording, soundLog(since: began))
        source.setSilent([])
        assertSaved(engine)
        // Also those a stop that does not wait would leave out.
        waitForPictures(engine, source, after: 0)
        let (asked, times) = engine.queue.sync { (microphone.soundStart.seconds, microphone.pictureTimes) }
        let taken = times.filter { $0 > recording && $0 <= stopped }
        return StabilizedTake(
            engine: engine,
            library: library,
            // The file starts a moment after its sound was asked for.
            stop: stopped - asked,
            pictures: taken.count,
            stall: stopped - (taken.last ?? recording)
        )
    }

    func testAStabilizedRecordingKeepsItsSoundAtBothEnds() async throws {
        try XCTSkipUnless(Encoders.hevc(), "no HEVC encoder on this simulator")
        let take = try recordStabilized()
        let url = try XCTUnwrap(take.library.items().first?.files.first, soundLog(since: began))
        let tracks = try await AVURLAsset(url: url).loadTracks(withMediaType: .audio)
        let sound = try await XCTUnwrap(tracks.first, soundLog(since: began)).load(.timeRange).end.seconds
        let times = try await pictures(in: url).map(\.time)
        let last = try XCTUnwrap(times.last, soundLog(since: began))
        let start = try await firstTone(in: url)
        let dropped = take.engine.snapshot.droppedFrames
        let summary = "first tone at \(start ?? -1) s, sound to \(sound) s, last picture at \(last) s, stop asked for at "
            + "\(take.stop) s; \(times.count) pictures, \(take.pictures) or more taken, \(dropped) dropped\n"
            + soundLog(since: began)
        // All of this holds whatever the encoder dropped.
        XCTAssertLessThan(try XCTUnwrap(start, summary), 0.25, summary)
        XCTAssertGreaterThan(sound, EngineTests.encoderStart - 0.1, summary)
        XCTAssertLessThan(sound, take.stop + 0.1, summary)
        XCTAssertGreaterThanOrEqual(times.count + dropped, take.pictures, summary)
        try XCTSkipIf(take.stall > 0.2, "no picture taken in the last \(take.stall) s before the stop\n\(summary)")
        // With the pictures right before the stop dropped, where the two end says nothing.
        try XCTSkipIf(
            dropped > 0 && sound - last > 0.25,
            "\(sound - last) s of sound after the last picture\n\(summary)"
        )
        XCTAssertEqual(last, sound, accuracy: 0.25, summary)
    }

    func testAStabilizedRecordingMixesFrontAndBackSoundFromItsStart() throws {
        try XCTSkipUnless(Encoders.hevc(), "no HEVC encoder on this simulator")
        let (engine, library) = try makeSoundEngine {
            $0.sound = .frontAndBack
            $0.stabilization = true
        }
        engine.start()
        XCTAssertTrue(wait(engine) { $0.isReady })
        XCTAssertEqual(try stabilized(engine), [.back, .front])
        // The front picture large: its sound is in front from the first moment on.
        var layout = engine.layout
        layout.swap()
        engine.layout = layout
        record(engine)
        let log = soundLog(since: began)
        let sound = try readSound(XCTUnwrap(library.items().first?.files.first, log), log)
        let first = try TestSound.amplitude(of: .front, in: sound, from: 0.05, to: 0.2)
        XCTAssertEqual(first, 0.3, accuracy: 0.03, log)
        XCTAssertEqual(try TestSound.level(of: .front, in: sound), 0.3, accuracy: 0.03, log)
        XCTAssertEqual(try TestSound.level(of: .back, in: sound), 0.075, accuracy: 0.02, log)
    }

    func testAStabilizedRecordingInTwoFilesKeepsOneSideInEach() throws {
        try XCTSkipUnless(Encoders.hevc(), "no HEVC encoder on this simulator")
        let (engine, library) = try makeSoundEngine {
            $0.saveMode = .twoFiles
            $0.sound = .frontAndBack
            $0.stabilization = true
        }
        engine.start()
        XCTAssertTrue(wait(engine) { $0.isReady })
        XCTAssertEqual(try stabilized(engine), [.back, .front])
        record(engine)
        let log = soundLog(since: began)
        let video = try XCTUnwrap(library.items().first, log)
        XCTAssertEqual(video.files.count, 2, log)
        let back = try readSound(XCTUnwrap(video.files.first, log), log)
        let front = try readSound(XCTUnwrap(video.files.last, log), log)
        XCTAssertEqual(try TestSound.level(of: .back, in: back), 0.3, accuracy: 0.03, log)
        XCTAssertLessThan(try TestSound.level(of: .front, in: back), 0.02, log)
        XCTAssertEqual(try TestSound.level(of: .front, in: front), 0.3, accuracy: 0.03, log)
        XCTAssertLessThan(try TestSound.level(of: .back, in: front), 0.02, log)
        let sidecar = try Sidecar.decode(Data(contentsOf: XCTUnwrap(video.sidecar, log)))
        XCTAssertTrue(sidecar.hasSideSounds, log)
    }

    /// Front and back sound with a swap in the middle, from pictures that arrive a third of a second late.
    private func recordASwapWithLatePictures() throws -> (url: URL, dropped: Int) {
        try XCTSkipUnless(Encoders.hevc(), "no HEVC encoder on this simulator")
        let (engine, library) = try makeSoundEngine {
            $0.dual.frameRate = .fps30
            $0.sound = .frontAndBack
            $0.stabilization = true
        }
        let source = try XCTUnwrap(engine.source as? SyntheticFrameSource)
        source.stabilizationDelay = 5
        engine.start()
        XCTAssertTrue(wait(engine) { $0.isReady }, soundLog(since: began))
        engine.startRecording()
        XCTAssertTrue(wait(engine) { $0.isRecording }, soundLog(since: began))
        waitForPictures(engine, source, after: EngineTests.encoderStart)
        var layout = engine.layout
        layout.swap()
        engine.layout = layout
        waitForPictures(engine, source, after: 1)
        engine.stopRecording()
        assertSaved(engine)
        let url = try XCTUnwrap(library.items().first?.files.first, soundLog(since: began))
        return (url, engine.snapshot.droppedFrames)
    }

    func testASwapIsHeardWhereItIsSeenAlthoughThePicturesComeLate() async throws {
        let take = try recordASwapWithLatePictures()
        let shown = try await pictures(in: take.url)
        let front = try XCTUnwrap(
            shown.firstIndex(where: \.isFront),
            "no front picture among \(shown.count), \(take.dropped) dropped\n\(soundLog(since: began))"
        )
        let seen = shown[front].time
        let before = shown[max(front - 1, 0)].time
        let sound = try await TestSound.read(take.url)
        func level(_ side: CameraPosition, at time: Double) throws -> Double {
            try TestSound.amplitude(of: side, in: sound, from: time, to: time + 0.02)
        }
        let times = stride(from: 0.1, to: Double(sound.count) / SoundBlock.sampleRate - 0.02, by: 0.01)
        let heard = try times.first {
            let front = try level(.front, at: $0)
            let back = try level(.back, at: $0)
            return front > 0.1 && front > back
        }
        let summary = "front seen at \(seen) s, the picture before at \(before) s, front heard from \(heard ?? -1) s; "
            + "\(shown.count) pictures, \(take.dropped) dropped\n" + soundLog(since: began)
        // The first picture of a file is stamped with its start, whenever it was taken.
        try XCTSkipIf(front == 0 && take.dropped > 0, "no picture from before the swap\n\(summary)")
        // The swap lies between the two pictures, however many are missing; half a fade later both are as loud.
        let swapped = try XCTUnwrap(heard, summary) - SoundCurve.fade / 2
        XCTAssertGreaterThan(swapped, before - 0.15, summary)
        XCTAssertLessThan(swapped, seen + 0.15, summary)
        // Further apart, they no longer tell sound that follows the pictures from sound that follows the tap.
        try XCTSkipIf(seen - before > 0.18, "\(seen - before) s between the pictures around the swap\n\(summary)")
    }

    /// A composited recording in which the front camera is silent for a while: what the back camera takes meanwhile
    /// waits for its partner and comes all at once when it is back.
    private func recordAStalledCamera() throws -> (url: URL, stalled: [Double], dropped: Int) {
        try XCTSkipUnless(Encoders.hevc(), "no HEVC encoder on this simulator")
        let (engine, library) = try makeEngine(source: { MicrophoneSource(queue: $0) }) {
            $0.dual.resolution = .hd720
            $0.stabilization = true
        }
        let microphone = try XCTUnwrap(engine.source as? MicrophoneSource)
        let source = microphone.cameras
        engine.start()
        XCTAssertTrue(wait(engine) { $0.isReady }, soundLog(since: began))
        engine.startRecording()
        XCTAssertTrue(wait(engine) { $0.isRecording }, soundLog(since: began))
        waitForPictures(engine, source, after: EngineTests.encoderStart)
        source.setSilent([.front])
        let silenced = engine.queue.sync { engine.source.now.seconds }
        waitForPictures(engine, source, after: 0.3)
        let resumed = engine.queue.sync { engine.source.now.seconds }
        source.setSilent([])
        // What the stabilized front camera still held comes first, then its first picture since the stall.
        waitForPictures(engine, source, after: 0.5, of: .front)
        let (start, taken) = engine.queue.sync {
            ((engine.recorder as? CompositedRecorder)?.startTime?.seconds, microphone.pictureTimes)
        }
        engine.stopRecording()
        assertSaved(engine)
        let zero = try XCTUnwrap(start, soundLog(since: began))
        let url = try XCTUnwrap(library.items().first?.files.first, soundLog(since: began))
        let stalled = taken.filter { $0 > silenced && $0 < resumed }.map { $0 - zero }
        return (url, stalled, engine.snapshot.droppedFrames)
    }

    func testEveryPictureOfAStalledCameraIsRecorded() async throws {
        let take = try recordAStalledCamera()
        let times = try await pictures(in: take.url).map(\.time)
        let missing = take.stalled.filter { stalled in !times.contains { abs($0 - stalled) < 0.01 } }
        let summary = "\(missing.count) of \(take.stalled.count) pictures of the stall missing, at \(missing) s; "
            + "\(times.count) pictures, \(take.dropped) dropped\n" + soundLog(since: began)
        XCTAssertTrue(soundLog(since: began).contains("pictures at once"), summary)
        // More than are rendered at a time otherwise.
        XCTAssertGreaterThan(take.stalled.count, 3, summary)
        XCTAssertEqual(missing, [], summary)
    }

    /// Every picture of a file: when it shows, and whether its middle shows the front camera, whose pattern is the
    /// reddish one.
    private func pictures(in url: URL) async throws -> [(time: Double, isFront: Bool)] {
        let asset = AVURLAsset(url: url)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        let reader = try AVAssetReader(asset: asset)
        let track = try XCTUnwrap(tracks.first, soundLog(since: began))
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: PixelBuffers.pixelFormat(for: .sdr),
        ])
        reader.add(output)
        XCTAssertTrue(reader.startReading(), "\(String(describing: reader.error))\n\(soundLog(since: began))")
        var pictures: [(time: Double, isFront: Bool)] = []
        while let sample = output.copyNextSampleBuffer() {
            guard let buffer = CMSampleBufferGetImageBuffer(sample) else { continue }
            let color = try TestBuffers.color(in: buffer, x: 0.5, y: 0.5)
            pictures.append((CMSampleBufferGetPresentationTimeStamp(sample).seconds, color.red > color.blue))
        }
        XCTAssertEqual(
            reader.status,
            .completed,
            "\(String(describing: reader.error)) after \(pictures.count) pictures\n\(soundLog(since: began))"
        )
        return pictures
    }

    private func exposures(_ engine: CaptureEngine) throws -> [CameraPosition: CameraExposure] {
        let source = try XCTUnwrap(engine.source as? SyntheticFrameSource)
        return engine.queue.sync { source.exposures }
    }

    func testTheDialReachesBothCamerasAndATapOnlyItsOwnUntilTheSceneChanges() throws {
        let (engine, _) = try makeEngine { _ in }
        engine.start()
        XCTAssertTrue(wait(engine) { $0.isReady })
        engine.updateExposure { $0.setBias(1) }
        let dial = CameraExposure(bias: 1)
        XCTAssertTrue(wait(engine) { _ in (try? exposures(engine)) == [.back: dial, .front: dial] })

        let place = LayoutPoint(x: 0.3, y: 0.6)
        engine.updateExposure {
            $0.tap(.back, at: place)
            $0.adjustSpot(by: -0.5)
        }
        XCTAssertTrue(wait(engine) { _ in (try? exposures(engine)[.back]?.point) == place })
        XCTAssertEqual(try exposures(engine)[.back]?.bias, 0.5)
        XCTAssertEqual(try exposures(engine)[.front], dial)

        // The change of the brightness itself is no new scene.
        engine.queue.async { engine.receive(.sceneChanged) }
        engine.queue.sync {}
        XCTAssertNotNil(engine.exposure.spot)
        RunLoop.current.run(until: Date().addingTimeInterval(1.2))
        engine.queue.async { engine.receive(.sceneChanged) }
        XCTAssertTrue(wait(engine) { _ in engine.exposure.spot == nil })
        XCTAssertTrue(wait(engine) { _ in (try? exposures(engine)) == [.back: dial, .front: dial] })
    }

    func testALockedPlaceOutlivesTheSceneAndANewFormatButNotAPause() throws {
        let store = try makeStore()
        let (engine, _) = try makeEngine(store: store) { $0.dual.resolution = .hd1080 }
        engine.start()
        XCTAssertTrue(wait(engine) { $0.isReady })
        engine.updateExposure { $0.tap(.back, at: .center, locks: true) }
        XCTAssertTrue(wait(engine) { _ in (try? exposures(engine)[.back]?.isLocked) == true })
        XCTAssertEqual(try exposures(engine)[.front]?.isLocked, false)

        RunLoop.current.run(until: Date().addingTimeInterval(1.2))
        engine.queue.async { engine.receive(.sceneChanged) }
        engine.queue.sync {}
        XCTAssertEqual(engine.exposure.spot?.isLocked, true)

        store.update { $0.dual.resolution = .hd720 }
        XCTAssertTrue(wait(engine) { $0.isReady && $0.active?.rung.resolution == .hd720 })
        XCTAssertEqual(try exposures(engine)[.back]?.isLocked, true)

        engine.hold()
        engine.release()
        XCTAssertTrue(wait(engine) { _ in engine.exposure.spot == nil })
    }

    func testATappedPlaceSurvivesANewFormatButNotOtherCameras() throws {
        let store = try makeStore()
        let (engine, _) = try makeEngine(store: store) { $0.dual.resolution = .hd1080 }
        engine.start()
        XCTAssertTrue(wait(engine) { $0.isReady })
        engine.updateExposure {
            $0.setBias(-1)
            $0.tap(.front, at: .center)
        }
        store.update { $0.dual.resolution = .hd720 }
        XCTAssertTrue(wait(engine) { $0.isReady && $0.active?.rung.resolution == .hd720 })
        XCTAssertEqual(engine.exposure.spot?.camera, .front)
        XCTAssertEqual(try exposures(engine)[.front]?.point, .center)
        store.update { $0.mode = .single }
        XCTAssertTrue(wait(engine) { $0.isReady && $0.mode == .single })
        XCTAssertNil(engine.exposure.spot)
        XCTAssertEqual(engine.exposure.bias, -1)
    }

    func testAHotRecordingLowersTheFrameRateAndKeepsItLow() throws {
        try XCTSkipUnless(Encoders.hevc(), "no HEVC encoder on this simulator")
        let (engine, _) = try makeEngine {
            $0.dual.resolution = .hd720
            $0.dual.frameRate = .fps60
            $0.lowPowerPreview = false
        }
        engine.start()
        XCTAssertTrue(wait(engine) { $0.isReady })
        let source = try XCTUnwrap(engine.source as? SyntheticFrameSource)
        func rate() -> Int {
            engine.queue.sync { source.currentFrameRate }
        }
        XCTAssertEqual(rate(), 60)
        engine.startRecording()
        XCTAssertTrue(wait(engine) { $0.isRecording })
        engine.queue.async { engine.receive(.thermal(.serious)) }
        XCTAssertTrue(wait(engine) { $0.notice == .thermalFrameRateLowered })
        XCTAssertEqual(rate(), 30)
        engine.queue.async { engine.receive(.thermal(.fair)) }
        waitForPictures(engine, source, after: 0.5)
        XCTAssertEqual(rate(), 30)
        engine.stopRecording()
        assertSaved(engine)
        XCTAssertTrue(wait(engine) { _ in rate() == 60 })
    }

    private func savedPhoto(
        source: ((DispatchQueue) -> FrameSource)? = nil,
        location: LocationProvider,
        _ change: (inout AppSettings) -> Void
    ) throws -> Janus.LibraryItem {
        try XCTSkipUnless(Encoders.hevc(), "no HEVC encoder on this simulator")
        let (engine, library) = try makeEngine(source: source, location: location, change)
        engine.start()
        XCTAssertTrue(wait(engine) { $0.isReady })
        engine.capturePhoto()
        XCTAssertTrue(wait(engine) { $0.notice == .photoSaved(inPhotos: false) })
        return try XCTUnwrap(library.items().first { $0.kind == .photo })
    }

    private func assertPlace(of url: URL, file: StaticString = #filePath, line: UInt = #line) throws {
        let block = try XCTUnwrap(gps(in: url), "no place", file: file, line: line)
        let latitude = block[kCGImagePropertyGPSLatitude] as? Double
        let longitude = block[kCGImagePropertyGPSLongitude] as? Double
        XCTAssertEqual(latitude ?? 0, 47.3769, accuracy: 0.0001, file: file, line: line)
        XCTAssertEqual(longitude ?? 0, 8.5417, accuracy: 0.0001, file: file, line: line)
        XCTAssertEqual(block[kCGImagePropertyGPSLatitudeRef] as? String, "N", file: file, line: line)
        XCTAssertEqual(block[kCGImagePropertyGPSLongitudeRef] as? String, "E", file: file, line: line)
    }

    func testAPhotoCarriesWhereItWasTaken() throws {
        let photo = try savedPhoto(location: FixedLocation()) { $0.location = true }
        try assertPlace(of: XCTUnwrap(photo.primaryFile))
    }

    func testAPhotoInTwoFilesKeepsThePlaceInBothAndInItsSidecar() throws {
        let photo = try savedPhoto(location: FixedLocation()) {
            $0.location = true
            $0.photoSaveMode = .twoFiles
        }
        XCTAssertEqual(photo.files.count, 2)
        for file in photo.files {
            try assertPlace(of: file)
        }
        let sidecar = try Sidecar.decode(Data(contentsOf: XCTUnwrap(photo.sidecar)))
        XCTAssertEqual(sidecar.location?.latitude, 47.3769)
    }

    func testNoPlaceIsSavedUnlessAskedForAndRecent() throws {
        let notAsked = try savedPhoto(location: FixedLocation()) { _ in }
        XCTAssertNil(try gps(in: XCTUnwrap(notAsked.primaryFile)))
        let stale = try savedPhoto(location: FixedLocation(age: 3600)) { $0.location = true }
        XCTAssertNil(try gps(in: XCTUnwrap(stale.primaryFile)))
    }

    func testPhotoOutputsAreToldThePlaceAndTheComposedPhotoKeepsIt() throws {
        let box = SourceBox()
        let photo = try savedPhoto(source: box.make, location: FixedLocation()) { $0.location = true }
        XCTAssertEqual(box.source?.requestedPosition?.latitude, 47.3769)
        try assertPlace(of: XCTUnwrap(photo.primaryFile))
    }

    func testAPhotoThatWaitsForALensKeepsThePlaceOfThePress() throws {
        try XCTSkipUnless(Encoders.hevc(), "no HEVC encoder on this simulator")
        let box = SourceBox()
        let location = MovingLocation()
        let (engine, _) = try makeEngine(source: box.make, location: location) { $0.location = true }
        engine.start()
        XCTAssertTrue(wait(engine) { $0.isReady })
        let source = try XCTUnwrap(box.source)
        engine.queue.sync { source.holdsFormats = true }
        engine.setZoom(0.5, of: .back, settles: true)
        engine.capturePhoto()
        engine.queue.sync {
            location.latitude = 10
            source.answer()
        }
        XCTAssertTrue(wait(engine) { $0.notice == .photoSaved(inPhotos: false) })
        XCTAssertEqual(engine.queue.sync { source.requestedPosition?.latitude }, 47)
    }

    private func recordWithPlace() throws -> (CaptureEngine, Library) {
        try XCTSkipUnless(Encoders.hevc(), "no HEVC encoder on this simulator")
        let (engine, library) = try makeEngine(location: FixedLocation()) {
            $0.location = true
            $0.dual.resolution = .hd720
        }
        engine.start()
        XCTAssertTrue(wait(engine) { $0.isReady })
        record(engine)
        return (engine, library)
    }

    func testARecordingCarriesWhereItStarted() async throws {
        let (_, library) = try recordWithPlace()
        let video = try XCTUnwrap(library.items().first?.primaryFile)
        let written = try await place(in: video)
        XCTAssertEqual(written, "+47.3769+008.5417+408.000/")
    }

    private func deviceZoom(_ engine: CaptureEngine) -> [CameraPosition: Double] {
        let source = engine.source as? SyntheticFrameSource
        return engine.queue.sync { source?.zoom ?? [:] }
    }

    private func mainLens(_ engine: CaptureEngine) -> Lens? {
        let source = engine.source.syntheticCameras
        return engine.queue.sync { source?.lens }
    }

    func testZoomReachesTheCamerasAndStaysThroughAFormatSwitch() throws {
        let store = try makeStore()
        let (engine, _) = try makeEngine(store: store) { $0.dual.resolution = .hd1080 }
        engine.start()
        XCTAssertTrue(wait(engine) { $0.isReady })
        XCTAssertEqual(engine.snapshot.zoom[.back]?.lenses.map(\.lens), [.ultraWide, .wide, .telephoto])
        XCTAssertEqual(engine.snapshot.zoom[.front]?.lenses.map(\.lens), [.wide])

        engine.setZoom(3, of: .back, settles: true)
        engine.setZoom(2, of: .front, settles: true)
        XCTAssertTrue(wait(engine) { _ in deviceZoom(engine) == [.back: 3, .front: 2] })
        XCTAssertEqual(mainLens(engine), .wide)

        store.update { $0.dual.resolution = .hd720 }
        XCTAssertTrue(wait(engine) { $0.isReady && $0.active?.rung.resolution == .hd720 })
        XCTAssertTrue(wait(engine) { _ in deviceZoom(engine) == [.back: 3, .front: 2] })
    }

    func testTheBackCameraChangesItsLensOnlyOnceTheZoomSettles() throws {
        let (engine, _) = try makeEngine { _ in }
        engine.start()
        XCTAssertTrue(wait(engine) { $0.isReady })

        engine.setZoom(0.5, of: .back, settles: false)
        engine.queue.sync {}
        XCTAssertEqual(mainLens(engine), .wide)
        XCTAssertEqual(deviceZoom(engine)[.back], 1)

        engine.setZoom(0.5, of: .back, settles: true)
        XCTAssertTrue(wait(engine) { $0.isReady && $0.zoom[.back]?.running == .ultraWide })
        XCTAssertEqual(mainLens(engine), .ultraWide)
        XCTAssertTrue(wait(engine) { _ in deviceZoom(engine)[.back] == 1 })

        engine.setZoom(7, of: .back, settles: true)
        XCTAssertTrue(wait(engine) { $0.isReady && $0.zoom[.back]?.running == .telephoto })
        XCTAssertTrue(wait(engine) { _ in deviceZoom(engine)[.back] == 1.4 })

        let source = try XCTUnwrap(engine.source as? SyntheticFrameSource)
        engine.suspend()
        engine.resume()
        engine.hold()
        engine.release()
        XCTAssertTrue(wait(engine) { _ in engine.queue.sync { source.isRunning } })
        XCTAssertEqual(mainLens(engine), .telephoto)
        XCTAssertTrue(wait(engine) { _ in deviceZoom(engine)[.back] == 1.4 })
    }

    func testTheFrontCameraGoesOnWhileTheBackOneChangesItsLens() throws {
        let box = SourceBox()
        let (engine, _) = try makeEngine(source: box.make) { _ in }
        engine.start()
        XCTAssertTrue(wait(engine) { $0.isReady })
        let source = try XCTUnwrap(box.source)
        waitForPictures(engine, source.inner, after: 0.2)
        // The back camera is away for as long as the test holds the answer.
        engine.queue.sync {
            source.holdsFormats = true
            source.inner.setSilent([.back])
        }
        engine.queue.sync {}
        engine.setZoom(0.5, of: .back, settles: true)
        let still = try XCTUnwrap(engine.queue.sync { engine.latest[.back]?.time })
        waitForPictures(engine, source.inner, after: 0.3, of: .front)
        XCTAssertEqual(engine.queue.sync { engine.latest[.back]?.time }, still)
        XCTAssertGreaterThan(engine.queue.sync { engine.latest[.front]?.time.seconds ?? 0 }, still.seconds + 0.2)

        engine.queue.sync {
            source.answer()
            source.inner.setSilent([])
        }
        XCTAssertTrue(wait(engine) { $0.isReady && $0.zoom[.back]?.running == .ultraWide })
        waitForPictures(engine, source.inner, after: 0.2)
        XCTAssertGreaterThan(engine.queue.sync { engine.latest[.back]?.time.seconds ?? 0 }, still.seconds)
    }

    func testNoPhotoAndNoRecordingGetsThePictureThatStandsDuringALensChange() throws {
        try XCTSkipUnless(Encoders.hevc(), "no HEVC encoder on this simulator")
        // No lighter preview format: a photo would switch to the full one, which ends the change.
        let (engine, _) = try makeEngine { $0.dual.resolution = .hd720 }
        engine.start()
        XCTAssertTrue(wait(engine) { $0.isReady })
        let source = try XCTUnwrap(engine.source.syntheticCameras)
        waitForPictures(engine, source, after: 0.2)
        // The back camera comes back from the change only when the test lets it.
        source.setSilent([.back])
        engine.queue.sync {}
        engine.setZoom(0.5, of: .back, settles: true)
        XCTAssertTrue(wait(engine) { $0.isReady && $0.zoom[.back]?.running == .ultraWide })
        XCTAssertNotNil(engine.queue.sync { engine.drawnZoom })
        engine.capturePhoto()
        XCTAssertTrue(engine.queue.sync { engine.photoPending && engine.latest[.back] != nil })
        engine.startRecording()
        XCTAssertTrue(wait(engine) { $0.isRecording })
        XCTAssertTrue(engine.queue.sync { engine.photoPending && engine.latest[.back] == nil })
        XCTAssertTrue(engine.queue.sync { engine.drawnZoom == nil && !engine.isDrawing })

        source.setSilent([])
        // Composing the photo in software takes a while on a busy machine.
        XCTAssertTrue(wait(engine, timeout: 60) { $0.notice == .photoSaved(inPhotos: false) })
        waitForPictures(engine, source, after: 0.2)
        engine.stopRecording()
        assertSaved(engine)
    }

    func testAZoomMadeWhileTheLensChangesIsKept() throws {
        let box = SourceBox()
        let (engine, _) = try makeEngine(source: box.make) { _ in }
        engine.start()
        XCTAssertTrue(wait(engine) { $0.isReady })
        let source = try XCTUnwrap(box.source)
        engine.queue.sync { source.holdsFormats = true }
        engine.setZoom(0.5, of: .back, settles: true)
        engine.setZoom(0.7, of: .back, settles: false)
        engine.queue.sync {}
        engine.queue.sync { source.answer() }
        XCTAssertTrue(wait(engine) { _ in
            engine.queue.sync { source.inner.lens == .ultraWide && source.zoom[.back] == 1.4 }
        })
    }

    /// An engine whose back camera delivers nothing, so that a change of its lens stays on its way, with what is drawn
    /// over it, until the test lets pictures through. `still` is the time of the back picture that stands.
    private func makeWaitingEngine() throws -> (engine: CaptureEngine, source: PhotoOutputSource, still: Double) {
        let box = SourceBox()
        let (engine, _) = try makeEngine(source: box.make) { _ in }
        engine.start()
        XCTAssertTrue(wait(engine) { $0.isReady })
        let source = try XCTUnwrap(box.source)
        waitForPictures(engine, source.inner, after: 0.2)
        engine.queue.sync { source.inner.setSilent([.back]) }
        engine.queue.sync {}
        return (engine, source, backTime(engine))
    }

    /// The capture time of the back picture the engine shows.
    private func backTime(_ engine: CaptureEngine) -> Double {
        engine.queue.sync { engine.latest[.back]?.time.seconds ?? 0 }
    }

    private func drawnZoom(_ engine: CaptureEngine) -> Double {
        engine.queue.sync { engine.drawnZoom ?? 0 }
    }

    private func waitForDrawnZoom(_ engine: CaptureEngine, _ target: Double) -> Bool {
        wait(engine) { _ in abs(drawnZoom(engine) - target) < 0.01 }
    }

    private func waitForTheEndOfTheDrawing(_ engine: CaptureEngine) -> Bool {
        wait(engine) { _ in engine.queue.sync { engine.drawnZoom == nil && !engine.isDrawing } }
    }

    /// Where the drawing over a change of the lens started, once it has.
    private func waitForLeave(_ engine: CaptureEngine) throws -> LensLeave {
        XCTAssertTrue(wait(engine) { _ in engine.queue.sync { engine.drawnLeave != nil } })
        return try XCTUnwrap(engine.queue.sync { engine.drawnLeave })
    }

    /// A change to the telephoto whose first picture is there while the clock of the drawing stands at `arrival`: it
    /// has faded in only as far as the test moves the clock.
    private func makeFadingEngine() throws
        -> (engine: CaptureEngine, source: PhotoOutputSource, still: Double, arrival: Double)
    {
        let (engine, source, still) = try makeWaitingEngine()
        engine.setZoom(5, of: .back, settles: true)
        XCTAssertTrue(wait(engine) { _ in mainLens(engine) == .telephoto })
        let arrival = try waitForLeave(engine).began + 1
        engine.queue.sync {
            source.stoppedClock = arrival
            source.inner.setSilent([])
        }
        XCTAssertTrue(wait(engine) { _ in backTime(engine) > still })
        return (engine, source, still, arrival)
    }

    func testTheZoomIsDrawnOnWhileTheBackCameraIsExchanged() throws {
        let (engine, source, still) = try makeWaitingEngine()
        engine.setZoom(5, of: .back, settles: true)
        XCTAssertTrue(waitForDrawnZoom(engine, 5))
        // The drawing got there on the picture that stands.
        XCTAssertEqual(backTime(engine), still)
        engine.queue.sync { source.inner.setSilent([]) }
        XCTAssertTrue(waitForTheEndOfTheDrawing(engine))
        XCTAssertEqual(mainLens(engine), .telephoto)
    }

    func testZoomingOutWaitsForTheNewCameraAndGoesOnWithItsPictures() throws {
        let (engine, source, still) = try makeWaitingEngine()
        engine.setZoom(0.5, of: .back, settles: true)
        XCTAssertTrue(wait(engine) { _ in mainLens(engine) == .ultraWide })
        let arrival = try waitForLeave(engine).began + 2
        engine.queue.sync { source.stoppedClock = arrival }
        // The wide lens shows no more than this.
        XCTAssertEqual(drawnZoom(engine), 1, accuracy: 0.001)
        engine.queue.sync { source.inner.setSilent([]) }
        XCTAssertTrue(wait(engine) { _ in backTime(engine) > still })
        XCTAssertEqual(drawnZoom(engine), 1, accuracy: 0.001)

        engine.queue.sync { source.stoppedClock = arrival + LensGlide.widenTime / 2 }
        XCTAssertEqual(drawnZoom(engine), 0.5.squareRoot(), accuracy: 0.01)
        engine.queue.sync { source.stoppedClock = nil }
        XCTAssertTrue(waitForTheEndOfTheDrawing(engine))
    }

    func testAnotherTapGoesOnFromTheZoomThatIsDrawn() throws {
        let (engine, source, _) = try makeWaitingEngine()
        engine.setZoom(5, of: .back, settles: true)
        let leave = try waitForLeave(engine)
        // The clock of the drawing stands part of the way: a slow machine reads what a fast one does.
        let midway = leave.began + leave.duration + 0.25
        engine.queue.sync { source.stoppedClock = midway }
        let before = drawnZoom(engine)
        XCTAssertGreaterThan(before, leave.to + 0.1)
        XCTAssertLessThan(before, 4.9)

        engine.setZoom(0.5, of: .back, settles: true)
        XCTAssertEqual(drawnZoom(engine), before, accuracy: 0.001)
        engine.queue.sync { source.stoppedClock = midway + LensGlide.turnTime / 2 }
        XCTAssertLessThan(drawnZoom(engine), before - 0.1)
        XCTAssertGreaterThan(drawnZoom(engine), leave.to)

        engine.queue.sync {
            source.stoppedClock = nil
            source.inner.setSilent([])
        }
        XCTAssertTrue(waitForTheEndOfTheDrawing(engine))
        XCTAssertEqual(mainLens(engine), .ultraWide)
    }

    func testAnotherTapDuringAnExchangeShowsNoPictureOfTheCameraInBetween() throws {
        let (engine, source, still) = try makeWaitingEngine()
        engine.queue.sync { source.holdsCompletions = true }
        engine.setZoom(5, of: .back, settles: true)
        // The telephoto is wired, the engine has not heard of it yet.
        XCTAssertTrue(wait(engine) { _ in mainLens(engine) == .telephoto })
        engine.setZoom(0.5, of: .back, settles: true)
        engine.queue.sync {
            // The camera after it is held back: the telephoto delivers meanwhile.
            source.holdsFormats = true
            source.inner.setSilent([])
            source.finish()
        }
        waitForPictures(engine, source.inner, after: 0.3)
        XCTAssertEqual(backTime(engine), still)
        XCTAssertTrue(try waitForDrawnZoom(engine, waitForLeave(engine).to))

        engine.queue.sync { source.answer() }
        XCTAssertTrue(waitForTheEndOfTheDrawing(engine))
        XCTAssertEqual(mainLens(engine), .ultraWide)
        XCTAssertGreaterThan(backTime(engine), still)
    }

    func testATapAsTheNewCameraStartsToFadeInGoesOnOverThePictureThatStood() throws {
        let (engine, source, still, _) = try makeFadingEngine()
        engine.queue.sync { source.holdsFormats = true }
        engine.setZoom(0.5, of: .back, settles: true)
        XCTAssertEqual(backTime(engine), still)
        XCTAssertEqual(drawnZoom(engine), 5, accuracy: 0.001)
        // The telephoto goes on delivering until the next camera is there, and none of it shows.
        waitForPictures(engine, source.inner, after: 0.3)
        XCTAssertEqual(backTime(engine), still)

        engine.queue.sync {
            source.stoppedClock = nil
            source.answer()
        }
        XCTAssertTrue(waitForTheEndOfTheDrawing(engine))
        XCTAssertEqual(mainLens(engine), .ultraWide)
    }

    func testATapAsTheNewCameraHasAlmostFadedInKeepsItsPicture() throws {
        let (engine, source, still, arrival) = try makeFadingEngine()
        engine.queue.sync {
            source.stoppedClock = arrival + LensGlide.fadeTime * 0.75
            source.holdsFormats = true
        }
        engine.setZoom(0.5, of: .back, settles: true)
        XCTAssertEqual(drawnZoom(engine), 5, accuracy: 0.001)
        let shown = backTime(engine)
        XCTAssertGreaterThan(shown, still)
        // Its pictures go on showing until the next camera is there.
        XCTAssertTrue(wait(engine) { _ in backTime(engine) > shown + 0.2 })

        engine.queue.sync {
            source.stoppedClock = nil
            source.answer()
        }
        XCTAssertTrue(waitForTheEndOfTheDrawing(engine))
        XCTAssertEqual(mainLens(engine), .ultraWide)
    }

    func testALensRefusedWhileTheZoomIsDrawnLeadsToTheWideOne() throws {
        let (engine, source, still) = try makeWaitingEngine()
        engine.queue.sync {
            source.refusedLens = .ultraWide
            source.holdsCompletions = true
        }
        engine.setZoom(5, of: .back, settles: true)
        XCTAssertTrue(wait(engine) { _ in mainLens(engine) == .telephoto })
        engine.setZoom(0.5, of: .back, settles: true)
        engine.queue.sync { source.finish() }
        // The refusal ends nothing: the drawing turns back as far as the picture that stands lets it.
        XCTAssertTrue(try waitForDrawnZoom(engine, waitForLeave(engine).to))
        XCTAssertEqual(backTime(engine), still)

        engine.queue.sync { source.inner.setSilent([]) }
        XCTAssertTrue(waitForTheEndOfTheDrawing(engine))
        XCTAssertEqual(mainLens(engine), .wide)
        XCTAssertEqual(engine.snapshot.zoom[.back]?.lenses.map(\.lens), [.wide, .telephoto])
        XCTAssertGreaterThan(backTime(engine), still)
    }

    func testLeavingTheAppDuringALensChangeEndsTheDrawing() throws {
        let (engine, _, _) = try makeWaitingEngine()
        engine.setZoom(5, of: .back, settles: true)
        _ = try waitForLeave(engine)
        engine.suspend()
        XCTAssertTrue(engine.queue.sync { engine.drawnZoom == nil && !engine.isDrawing })
    }

    func testARecordingKeepsItsLensAndZoomsIt() throws {
        try XCTSkipUnless(Encoders.hevc(), "no HEVC encoder on this simulator")
        let (engine, _) = try makeEngine {
            $0.dual.resolution = .hd720
            $0.dual.frameRate = .fps60
        }
        engine.start()
        XCTAssertTrue(wait(engine) { $0.isReady })
        engine.setZoom(3, of: .back, settles: true)
        engine.startRecording()
        XCTAssertTrue(wait(engine) { $0.isRecording })
        XCTAssertTrue(wait(engine) { _ in deviceZoom(engine)[.back] == 3 })

        engine.setZoom(7, of: .back, settles: true)
        XCTAssertTrue(wait(engine) { _ in deviceZoom(engine)[.back] == 7 })
        engine.setZoom(0.5, of: .back, settles: true)
        XCTAssertTrue(wait(engine) { _ in deviceZoom(engine)[.back] == 1 })
        XCTAssertEqual(mainLens(engine), .wide)

        // Without a picture nothing would be saved.
        try waitForPictures(engine, XCTUnwrap(engine.source.syntheticCameras), after: 0.2)
        engine.stopRecording()
        assertSaved(engine)
        engine.setZoom(0.5, of: .back, settles: true)
        XCTAssertTrue(wait(engine) { $0.isReady && $0.zoom[.back]?.running == .ultraWide })
    }

    private static let ultraWideAndWide = BackCamera(virtual: [.ultraWide, .wide])

    /// A phone whose ultra-wide and wide lens run as one virtual camera, which costs `surcharge` on top.
    private func makeVirtualEngine(surcharge: Double = 0) throws -> (CaptureEngine, PhotoOutputSource) {
        let box = SourceBox()
        let (engine, _) = try makeEngine(source: box.make) { $0.dual.resolution = .hd720 }
        let source = try XCTUnwrap(box.source)
        source.inner.virtualDevices = [Self.ultraWideAndWide]
        source.inner.virtualSurcharge = surcharge
        engine.start()
        XCTAssertTrue(wait(engine) { $0.isReady })
        return (engine, source)
    }

    func testAVirtualCameraChangesItsLensWithoutANewFormat() throws {
        let (engine, source) = try makeVirtualEngine()
        XCTAssertEqual(engine.queue.sync { source.inner.back }, Self.ultraWideAndWide)
        // Its own zoom counts from the ultra-wide lens.
        XCTAssertTrue(wait(engine) { _ in engine.queue.sync { source.zoom[.back] == 2 } })
        let applied = engine.queue.sync { source.lighterAsked.count }

        engine.setZoom(0.5, of: .back, settles: true)
        XCTAssertTrue(wait(engine) { _ in engine.queue.sync { source.zoom[.back] == 1 } })
        engine.setZoom(2, of: .back, settles: true)
        XCTAssertTrue(wait(engine) { _ in engine.queue.sync { source.zoom[.back] == 4 } })
        XCTAssertEqual(engine.queue.sync { source.lighterAsked.count }, applied)
    }

    func testOnlyALensTheVirtualCameraLacksChangesTheCamera() throws {
        let (engine, source) = try makeVirtualEngine()
        engine.setZoom(5, of: .back, settles: true)
        XCTAssertTrue(wait(engine) { $0.isReady && $0.zoom[.back]?.running == .telephoto })
        XCTAssertEqual(engine.queue.sync { source.inner.back }, BackCamera(.telephoto))
        XCTAssertNil(engine.snapshot.zoom[.back]?.virtual)

        engine.setZoom(1, of: .back, settles: true)
        XCTAssertTrue(wait(engine) { $0.isReady && $0.zoom[.back]?.virtual?.lenses == [.ultraWide, .wide] })
        XCTAssertEqual(engine.queue.sync { source.inner.back }, Self.ultraWideAndWide)
        XCTAssertTrue(wait(engine) { _ in engine.queue.sync { source.zoom[.back] == 2 } })
    }

    func testBackAtOneTheUltraWideLensIsReadyForARecording() throws {
        try XCTSkipUnless(Encoders.hevc(), "no HEVC encoder on this simulator")
        let box = SourceBox()
        let (engine, _) = try makeEngine(source: box.make) { $0.dual.resolution = .hd720 }
        let source = try XCTUnwrap(box.source)
        let wideAndTele = BackCamera(virtual: [.wide, .telephoto])
        source.inner.virtualDevices = [Self.ultraWideAndWide, wideAndTele]
        engine.start()
        XCTAssertTrue(wait(engine) { $0.isReady })
        XCTAssertEqual(engine.queue.sync { source.inner.back }, Self.ultraWideAndWide)

        engine.setZoom(5, of: .back, settles: true)
        XCTAssertTrue(wait(engine) { $0.isReady && $0.zoom[.back]?.virtual?.lenses == [.wide, .telephoto] })
        // The running camera reaches this by its zoom alone.
        engine.setZoom(2, of: .back, settles: true)
        XCTAssertTrue(wait(engine) { _ in engine.queue.sync { source.zoom[.back] == 2 } })
        XCTAssertEqual(engine.queue.sync { source.inner.back }, wideAndTele)

        engine.setZoom(1, of: .back, settles: true)
        XCTAssertTrue(wait(engine) { $0.isReady && $0.zoom[.back]?.virtual?.lenses == [.ultraWide, .wide] })
        engine.startRecording()
        XCTAssertTrue(wait(engine) { $0.isRecording })
        let info = try XCTUnwrap(engine.snapshot.zoom[.back])
        let items = engine.zoomControl.zoom(for: info, maySwitch: false).items
        XCTAssertEqual(items.filter { $0.state == .unavailable }.map(\.factor), [5])
        waitForPictures(engine, source.inner, after: 0.2)
        engine.stopRecording()
        assertSaved(engine)
    }

    func testARecordingThatZoomedBackToOneKeepsItsCameraUntilItEnds() throws {
        try XCTSkipUnless(Encoders.hevc(), "no HEVC encoder on this simulator")
        let box = SourceBox()
        let (engine, _) = try makeEngine(source: box.make) { $0.dual.resolution = .hd720 }
        let source = try XCTUnwrap(box.source)
        let wideAndTele = BackCamera(virtual: [.wide, .telephoto])
        source.inner.virtualDevices = [Self.ultraWideAndWide, wideAndTele]
        engine.start()
        XCTAssertTrue(wait(engine) { $0.isReady })
        engine.setZoom(5, of: .back, settles: true)
        XCTAssertTrue(wait(engine) { $0.isReady && $0.zoom[.back]?.virtual?.lenses == [.wide, .telephoto] })
        engine.startRecording()
        XCTAssertTrue(wait(engine) { $0.isRecording })
        engine.setZoom(1, of: .back, settles: true)
        XCTAssertTrue(wait(engine) { _ in engine.queue.sync { source.zoom[.back] == 1 } })
        waitForPictures(engine, source.inner, after: 0.2)
        XCTAssertEqual(engine.queue.sync { source.inner.back }, wideAndTele)
        engine.stopRecording()
        assertSaved(engine)
        XCTAssertTrue(wait(engine) { $0.isReady && $0.zoom[.back]?.virtual?.lenses == [.ultraWide, .wide] })
    }

    func testARecordingZoomsThroughTheLensesOfAVirtualCamera() throws {
        try XCTSkipUnless(Encoders.hevc(), "no HEVC encoder on this simulator")
        let (engine, source) = try makeVirtualEngine()
        engine.startRecording()
        XCTAssertTrue(wait(engine) { $0.isRecording })
        engine.setZoom(0.5, of: .back, settles: true)
        XCTAssertTrue(wait(engine) { _ in engine.queue.sync { source.zoom[.back] == 1 } })
        let info = try XCTUnwrap(engine.snapshot.zoom[.back])
        let items = engine.zoomControl.zoom(for: info, maySwitch: false).items
        XCTAssertEqual(items.filter { $0.state == .unavailable }.map(\.factor), [5])
        waitForPictures(engine, source.inner, after: 0.2)
        engine.stopRecording()
        assertSaved(engine)
    }

    func testTheVirtualCameraStaysChosenWhicheverOfItsLensesIsWanted() throws {
        try XCTSkipUnless(Encoders.hevc(), "no HEVC encoder on this simulator")
        let box = SourceBox()
        let (engine, _) = try makeEngine(source: box.make) {
            $0.dual.resolution = .hd720
            $0.dual.frameRate = .fps60
        }
        let source = try XCTUnwrap(box.source)
        let triple = BackCamera(virtual: [.ultraWide, .wide, .telephoto])
        source.inner.virtualDevices = [triple]
        // The wide lens gets a part of its large photos only, so no more than that is asked of the virtual camera.
        source.inner.photoSizes = [
            .wide: (48, 12),
            BackCamera(.ultraWide): (12, 12),
            BackCamera(.telephoto): (12, 12),
            triple: (48, 12),
        ]
        engine.start()
        XCTAssertTrue(wait(engine) { $0.isReady && $0.previewRung != nil })
        XCTAssertEqual(engine.queue.sync { source.inner.back }, triple)

        // The start of a recording changes the format, which chooses the camera anew for the lens in use.
        engine.setZoom(5, of: .back, settles: true)
        engine.startRecording()
        XCTAssertTrue(wait(engine) { $0.isRecording })
        XCTAssertEqual(engine.queue.sync { source.inner.back }, triple)
        waitForPictures(engine, source.inner, after: 0.2)
        engine.stopRecording()
        assertSaved(engine)
    }

    func testAVirtualCameraThatDoesNotFitLeavesTheSingleLens() throws {
        let (engine, source) = try makeVirtualEngine(surcharge: 0.5)
        XCTAssertEqual(engine.queue.sync { source.inner.back }, .wide)
        XCTAssertNil(engine.snapshot.zoom[.back]?.virtual)
        engine.setZoom(0.5, of: .back, settles: true)
        XCTAssertTrue(wait(engine) { $0.isReady && $0.zoom[.back]?.running == .ultraWide })
        XCTAssertEqual(engine.queue.sync { source.inner.back }, BackCamera(.ultraWide))
    }

    func testALockOnAVirtualCameraHoldsTheFullFormat() throws {
        try XCTSkipUnless(Encoders.hevc(), "no HEVC encoder on this simulator")
        let box = SourceBox()
        let (engine, _) = try makeEngine(source: box.make) {
            $0.dual.resolution = .hd720
            $0.dual.frameRate = .fps60
        }
        let source = try XCTUnwrap(box.source)
        source.inner.virtualDevices = [Self.ultraWideAndWide]
        engine.start()
        XCTAssertTrue(wait(engine) { $0.isReady && $0.previewRung != nil })
        func applied() -> Int {
            engine.queue.sync { source.lighterAsked.count }
        }

        // The front camera is set by hand: its lock changes no format.
        let before = applied()
        engine.updateExposure { $0.tap(.front, at: .center, locks: true) }
        XCTAssertEqual(applied(), before)
        engine.updateExposure { $0.tap(.back, at: .center, locks: true) }
        XCTAssertTrue(wait(engine) { $0.isReady && $0.previewRung == nil })

        // Nothing changes under the lock: not another lens of the camera, the timer, a recording or its end.
        let locked = applied()
        engine.setZoom(0.5, of: .back, settles: true)
        engine.prepareRecording()
        engine.cancelPreparedRecording()
        engine.startRecording()
        XCTAssertTrue(wait(engine) { $0.isRecording })
        waitForPictures(engine, source.inner, after: 0.2)
        engine.stopRecording()
        assertSaved(engine)
        XCTAssertEqual(applied(), locked)
        XCTAssertNil(engine.snapshot.previewRung)

        engine.updateExposure { $0.tap(.back, at: .center) }
        XCTAssertTrue(wait(engine) { $0.isReady && $0.previewRung != nil })

        // A lock ends with its camera, and the next one has the lighter format right away.
        engine.updateExposure { $0.tap(.back, at: .center, locks: true) }
        XCTAssertTrue(wait(engine) { $0.isReady && $0.previewRung == nil })
        let virtual = applied()
        engine.setZoom(5, of: .back, settles: true)
        XCTAssertTrue(wait(engine) { $0.isReady && $0.zoom[.back]?.running == .telephoto })
        XCTAssertNotNil(engine.snapshot.previewRung)
        XCTAssertEqual(applied(), virtual + 1)

        // A single lens is set by hand as well.
        engine.updateExposure { $0.tap(.back, at: .center, locks: true) }
        XCTAssertEqual(applied(), virtual + 1)
    }

    func testARefusedLensLeavesTheVirtualCameraRunning() throws {
        let (engine, source) = try makeVirtualEngine()
        engine.queue.sync { source.refusedLens = .telephoto }
        engine.setZoom(5, of: .back, settles: true)
        XCTAssertTrue(wait(engine) { $0.isReady && $0.zoom[.back]?.lenses.map(\.lens) == [.ultraWide, .wide] })
        XCTAssertEqual(engine.snapshot.zoom[.back]?.running, .wide)
        XCTAssertEqual(engine.snapshot.zoom[.back]?.virtual?.lenses, [.ultraWide, .wide])
        XCTAssertEqual(engine.queue.sync { source.inner.back }, Self.ultraWideAndWide)
        // The zoom that was asked for stays, cropped by the camera that counts from the ultra-wide lens.
        XCTAssertTrue(wait(engine) { _ in engine.queue.sync { source.zoom[.back] == 10 } })
        waitForPictures(engine, source.inner, after: 0.2)
    }

    func testASingleBackCameraZoomsThroughAVirtualCamera() throws {
        let box = SourceBox()
        let (engine, _) = try makeEngine(source: box.make) {
            $0.mode = .single
            $0.single.resolution = .hd720
        }
        let source = try XCTUnwrap(box.source)
        source.inner.virtualDevices = [Self.ultraWideAndWide]
        engine.start()
        XCTAssertTrue(wait(engine) { $0.isReady })
        XCTAssertEqual(engine.queue.sync { source.inner.back }, Self.ultraWideAndWide)
        let applied = engine.queue.sync { source.lighterAsked.count }
        engine.setZoom(0.5, of: .back, settles: true)
        XCTAssertTrue(wait(engine) { _ in engine.queue.sync { source.zoom[.back] == 1 } })
        XCTAssertEqual(engine.queue.sync { source.lighterAsked.count }, applied)

        engine.setZoom(5, of: .back, settles: true)
        XCTAssertTrue(wait(engine) { $0.isReady && $0.zoom[.back]?.running == .telephoto })
        XCTAssertEqual(engine.queue.sync { source.inner.back }, BackCamera(.telephoto))
        engine.setZoom(1, of: .back, settles: true)
        XCTAssertTrue(wait(engine) { $0.isReady && $0.zoom[.back]?.virtual?.lenses == [.ultraWide, .wide] })
        XCTAssertTrue(wait(engine) { _ in engine.queue.sync { source.zoom[.back] == 2 } })
        waitForPictures(engine, source.inner, after: 0.2)
        XCTAssertNotNil(engine.queue.sync { engine.latest[.back] })
    }

    func testALensTappedWhileTheVirtualCameraIsGivenUpIsStillReached() throws {
        let box = SourceBox()
        let store = try makeStore()
        let (engine, _) = try makeEngine(source: box.make, store: store) { $0.dual.resolution = .hd720 }
        let source = try XCTUnwrap(box.source)
        source.inner.virtualDevices = [Self.ultraWideAndWide]
        engine.start()
        XCTAssertTrue(wait(engine) { $0.isReady })
        let applied = engine.queue.sync { source.lighterAsked.count }
        // The next format is too much for the virtual camera, and the answer waits.
        engine.queue.sync {
            source.holdsFormats = true
            source.inner.virtualSurcharge = 0.5
        }
        store.update { $0.dual.frameRate = .fps60 }
        XCTAssertTrue(wait(engine) { _ in engine.queue.sync { source.lighterAsked.count } > applied })
        // The virtual camera still covers this lens: nothing but the wish for it is kept.
        engine.setZoom(0.5, of: .back, settles: true)
        engine.queue.sync {}
        engine.queue.sync { source.answer() }
        XCTAssertTrue(wait(engine) { $0.isReady && $0.zoom[.back]?.running == .ultraWide })
        XCTAssertEqual(engine.queue.sync { source.inner.back }, BackCamera(.ultraWide))
    }

    func testHeatChangesTheFormatUnderALockBeforeARecordingDoes() throws {
        try XCTSkipUnless(Encoders.hevc(), "no HEVC encoder on this simulator")
        let box = SourceBox()
        let (engine, _) = try makeEngine(source: box.make) {
            $0.dual.resolution = .hd720
            $0.dual.frameRate = .fps60
        }
        let source = try XCTUnwrap(box.source)
        source.inner.virtualDevices = [Self.ultraWideAndWide]
        engine.start()
        XCTAssertTrue(wait(engine) { $0.isReady })
        engine.updateExposure { $0.tap(.back, at: .center, locks: true) }
        XCTAssertTrue(wait(engine) { $0.isReady && $0.previewRung == nil })
        let locked = engine.queue.sync { source.lighterAsked.count }

        engine.queue.sync { engine.receive(SourceEvent.thermal(.serious)) }
        XCTAssertTrue(wait(engine) { $0.isReady && $0.active?.rung.frameRate == 30 })
        XCTAssertEqual(engine.queue.sync { source.lighterAsked.count }, locked + 1)
        engine.startRecording()
        XCTAssertTrue(wait(engine) { $0.isRecording })
        waitForPictures(engine, source.inner, after: 0.2)
        // Nor is a hot recording set up again when the heat goes.
        engine.queue.sync { engine.receive(SourceEvent.thermal(.nominal)) }
        XCTAssertEqual(engine.queue.sync { source.lighterAsked.count }, locked + 1)
        engine.stopRecording()
        assertSaved(engine)
        XCTAssertTrue(wait(engine) { $0.isReady && $0.active?.rung.frameRate == 60 })
    }

    func testTheSecondPictureTakingTheLensInUseBringsTheWideOneBack() throws {
        let store = try makeStore()
        let (engine, _) = try makeEngine(store: store) { _ in }
        engine.start()
        XCTAssertTrue(wait(engine) { $0.isReady })
        engine.setZoom(0.5, of: .back, settles: true)
        XCTAssertTrue(wait(engine) { $0.isReady && $0.zoom[.back]?.running == .ultraWide })

        store.update { $0.secondSource = .ultraWide }
        XCTAssertTrue(wait(engine) { $0.isReady && $0.second == .ultraWide })
        XCTAssertEqual(mainLens(engine), .wide)
        XCTAssertEqual(engine.snapshot.zoom[.back]?.lenses.map(\.lens), [.wide, .telephoto])
        XCTAssertEqual(engine.snapshot.zoom[.front]?.lenses.map(\.lens), [.ultraWide])
        XCTAssertEqual(engine.zoomControl.factors[.back], 1)
    }

    func testOneCameraShownTwiceIsNotZoomedByItsDevice() throws {
        let (engine, _) = try makeEngine { $0.secondSource = .same }
        engine.start()
        XCTAssertTrue(wait(engine) { $0.isReady })
        XCTAssertEqual(engine.snapshot.zoom[.back]?.isShownTwice, true)
        engine.setZoom(3, of: .back, settles: true)
        engine.queue.sync {}
        XCTAssertTrue(wait(engine) { _ in deviceZoom(engine) == [.back: 1, .front: 1] })
    }

    func testACropZoomStoredForALargePictureIsCleared() throws {
        let store = try makeStore()
        var stored = LayoutState.preset(.pip)
        stored.panes[0].cropZoom = 3
        stored.panes[1].cropZoom = 2
        stored.setFollowsFace(true)
        store.layout = stored
        let (engine, _) = try makeEngine(store: store) { _ in }
        engine.start()
        XCTAssertTrue(wait(engine) { $0.isReady })
        XCTAssertEqual(engine.layout.panes.map(\.cropZoom), [1, 2])
        XCTAssertEqual(store.layout?.panes.map(\.cropZoom), [1, 2])
        XCTAssertTrue(engine.layout.followsFace)
    }

    func testAZoomEndsATappedPlaceAndMovesALockedOne() throws {
        let (engine, _) = try makeEngine { _ in }
        engine.start()
        XCTAssertTrue(wait(engine) { $0.isReady })
        engine.updateExposure { $0.tap(.back, at: .center) }
        engine.setZoom(2, of: .back, settles: true)
        XCTAssertNil(engine.exposure.spot)

        engine.updateExposure { $0.tap(.back, at: LayoutPoint(x: 0.6, y: 0.5), locks: true) }
        engine.setZoom(4, of: .back, settles: true)
        XCTAssertEqual(engine.exposure.spot?.shownPoint.x ?? 0, 0.7, accuracy: 0.001)

        // Another back lens leaves a place locked with the front camera.
        engine.updateExposure { $0.tap(.front, at: .center, locks: true) }
        engine.setZoom(0.5, of: .back, settles: true)
        XCTAssertTrue(wait(engine) { $0.isReady && $0.zoom[.back]?.running == .ultraWide })
        XCTAssertEqual(engine.exposure.spot?.camera, .front)
    }

    func testAPhotoAskedForDuringALensSwitchWaitsForThePhotoOutputs() throws {
        try XCTSkipUnless(Encoders.hevc(), "no HEVC encoder on this simulator")
        let box = SourceBox()
        let (engine, _) = try makeEngine(source: box.make) {
            $0.dual.resolution = .hd720
            $0.dual.frameRate = .fps60
        }
        engine.start()
        XCTAssertTrue(wait(engine) { $0.isReady && $0.previewRung != nil })
        let source = try XCTUnwrap(box.source)
        engine.queue.sync { source.holdsFormats = true }
        let before = engine.queue.sync { source.lighterAsked.count }
        engine.setZoom(0.5, of: .back, settles: true)
        engine.capturePhoto()
        XCTAssertEqual(engine.queue.sync { source.photoRequests }, 0)

        engine.queue.sync { source.answer() }
        XCTAssertTrue(wait(engine) { $0.notice == .photoSaved(inPhotos: false) })
        XCTAssertEqual(engine.queue.sync { source.photoRequests }, 1)
        // The switch of the lens alone: the photo asked for no full format.
        XCTAssertEqual(engine.queue.sync { Array(source.lighterAsked.dropFirst(before)) }, [true])
        XCTAssertEqual(engine.snapshot.previewRung, Rung(.hd720, 30))
    }

    func testAPhotoWithoutPhotoOutputsIsGrabbedOnceTheLensSwitchIsDone() throws {
        try XCTSkipUnless(Encoders.hevc(), "no HEVC encoder on this simulator")
        let (engine, library) = try makeEngine {
            $0.dual.resolution = .hd720
            $0.dual.frameRate = .fps60
        }
        engine.start()
        XCTAssertTrue(wait(engine) { $0.isReady && $0.previewRung != nil })
        // Asked from the queue itself, so that both are there before the source answers.
        engine.queue.sync {
            engine.setZoom(0.5, of: .back, settles: true)
            engine.capturePhoto()
        }
        XCTAssertTrue(wait(engine) { $0.notice == .photoSaved(inPhotos: false) && $0.previewRung != nil })
        XCTAssertEqual(engine.snapshot.zoom[.back]?.running, .ultraWide)
        XCTAssertTrue(library.items().contains { $0.kind == .photo })
    }

    func testALensSwitchWaitsForAPhotoThatIsBeingTaken() throws {
        try XCTSkipUnless(Encoders.hevc(), "no HEVC encoder on this simulator")
        let box = SourceBox()
        let (engine, _) = try makeEngine(source: box.make) { _ in }
        engine.start()
        XCTAssertTrue(wait(engine) { $0.isReady })
        let source = try XCTUnwrap(box.source)
        engine.queue.sync { source.holdsPhotos = true }
        engine.capturePhoto()
        XCTAssertTrue(wait(engine) { _ in engine.queue.sync { source.photoRequests } == 1 })
        let before = engine.queue.sync { source.lighterAsked.count }
        engine.setZoom(0.5, of: .back, settles: true)
        XCTAssertEqual(engine.queue.sync { source.lighterAsked.count }, before)

        engine.queue.sync { source.answer() }
        XCTAssertTrue(wait(engine) { $0.zoom[.back]?.running == .ultraWide })
        XCTAssertTrue(wait(engine) { $0.notice == .photoSaved(inPhotos: false) })
    }

    func testAPreparedRecordingKeepsTheLens() throws {
        let (engine, _) = try makeEngine { _ in }
        engine.start()
        XCTAssertTrue(wait(engine) { $0.isReady })
        engine.prepareRecording()
        engine.setZoom(0.5, of: .back, settles: true)
        engine.queue.sync {}
        XCTAssertEqual(engine.zoomControl.factors[.back], 1)
        XCTAssertEqual(mainLens(engine), .wide)

        engine.cancelPreparedRecording()
        engine.setZoom(0.5, of: .back, settles: true)
        XCTAssertTrue(wait(engine) { $0.isReady && $0.zoom[.back]?.running == .ultraWide })
    }

    func testALensWithoutAFormatGivesTheWideOneAndLosesItsItem() throws {
        try XCTSkipUnless(Encoders.hevc(), "no HEVC encoder on this simulator")
        let box = SourceBox()
        let (engine, _) = try makeEngine(source: box.make) { _ in }
        engine.start()
        XCTAssertTrue(wait(engine) { $0.isReady })
        let source = try XCTUnwrap(box.source)
        engine.queue.sync { source.refusedLens = .ultraWide }
        // A recording asked for during the switch.
        engine.queue.sync {
            engine.setZoom(0.5, of: .back, settles: true)
            engine.startRecording()
        }
        XCTAssertTrue(wait(engine) { $0.isRecording })
        XCTAssertEqual(engine.snapshot.zoom[.back]?.running, .wide)
        XCTAssertEqual(engine.snapshot.zoom[.back]?.lenses.map(\.lens), [.wide, .telephoto])
        engine.stopRecording()
        XCTAssertTrue(wait(engine) { !$0.isRecording })
        // Measuring anew, as the diagnostics offer it, asks for the lens again.
        engine.queue.sync { source.refusedLens = nil }
        CapabilityCache.clear()
        engine.start()
        XCTAssertTrue(wait(engine) { $0.zoom[.back]?.lenses.map(\.lens) == [.ultraWide, .wide, .telephoto] })
    }

    func testAfterARecordingTheLensFollowsTheZoom() throws {
        try XCTSkipUnless(Encoders.hevc(), "no HEVC encoder on this simulator")
        let box = SourceBox()
        let (engine, _) = try makeEngine(source: box.make) { _ in }
        engine.start()
        XCTAssertTrue(wait(engine) { $0.isReady })
        let source = try XCTUnwrap(box.source)
        engine.setZoom(0.5, of: .back, settles: true)
        XCTAssertTrue(wait(engine) { $0.isReady && $0.zoom[.back]?.running == .ultraWide })
        engine.startRecording()
        XCTAssertTrue(wait(engine) { $0.isRecording })
        engine.setZoom(2, of: .back, settles: true)
        XCTAssertTrue(wait(engine) { _ in engine.queue.sync { source.zoom[.back] } == 4 })

        engine.queue.sync { source.holdsFormats = true }
        engine.stopRecording()
        XCTAssertTrue(wait(engine) { !$0.isRecording })
        // A recording and a photo asked for right away wait for the lens.
        engine.startRecording()
        engine.capturePhoto()
        engine.queue.sync {}
        XCTAssertTrue(engine.snapshot.isStarting)
        XCTAssertFalse(engine.snapshot.isRecording)

        engine.queue.sync { source.answer() }
        XCTAssertTrue(wait(engine) { $0.isRecording && $0.zoom[.back]?.running == .wide })
        XCTAssertTrue(wait(engine) { _ in engine.queue.sync { source.zoom[.back] } == 2 })
        // Composing the photo in software takes a while on a busy machine.
        XCTAssertTrue(
            wait(engine, timeout: 60) { $0.notice == .photoSaved(inPhotos: false) },
            "\(String(describing: engine.snapshot.notice))\n\(soundLog(since: began))"
        )
        engine.stopRecording()
        XCTAssertTrue(wait(engine) { !$0.isRecording })
    }

    func testARecordingThatThePauseEndedGivesItsLensBack() throws {
        try XCTSkipUnless(Encoders.hevc(), "no HEVC encoder on this simulator")
        let (engine, _) = try makeEngine { _ in }
        engine.start()
        XCTAssertTrue(wait(engine) { $0.isReady })
        engine.setZoom(0.5, of: .back, settles: true)
        XCTAssertTrue(wait(engine) { $0.isReady && $0.zoom[.back]?.running == .ultraWide })
        engine.startRecording()
        XCTAssertTrue(wait(engine) { $0.isRecording })
        engine.setZoom(2, of: .back, settles: true)
        engine.suspend()
        XCTAssertTrue(wait(engine) { !$0.isRecording })
        engine.resume()
        XCTAssertTrue(wait(engine) { $0.zoom[.back]?.running == .wide })
    }

    func testAnotherLensIsWiredForTheSoundOfTheSettings() throws {
        let box = SourceBox()
        let (engine, _) = try makeEngine(source: box.make) { $0.sound = .frontAndBack }
        engine.start()
        XCTAssertTrue(wait(engine) { $0.isReady })
        let source = try XCTUnwrap(box.source)
        engine.setZoom(0.5, of: .back, settles: true)
        XCTAssertTrue(wait(engine) { $0.isReady && $0.zoom[.back]?.running == .ultraWide })
        XCTAssertEqual(engine.queue.sync { source.soundsAsked.last }, .frontAndBack)
    }

    func testARecordingAskedForDuringALensSwitchHasFrontAndBackSound() throws {
        try XCTSkipUnless(Encoders.hevc(), "no HEVC encoder on this simulator")
        let (engine, library) = try makeSoundEngine {
            $0.saveMode = .twoFiles
            $0.sound = .frontAndBack
        }
        engine.start()
        XCTAssertTrue(wait(engine) { $0.isReady })
        // Asked from the queue itself, so that the switch is under way when the recording is asked for.
        engine.queue.sync {
            engine.setZoom(0.5, of: .back, settles: true)
            engine.startRecording()
        }
        XCTAssertTrue(wait(engine) { $0.isRecording })
        XCTAssertEqual(engine.snapshot.zoom[.back]?.running, .ultraWide)
        try waitForPictures(engine, XCTUnwrap(engine.source.syntheticCameras), after: 1.5)
        engine.stopRecording()
        assertSaved(engine)
        let video = try XCTUnwrap(library.items().first)
        let back = try readSound(video.files[0])
        let front = try readSound(video.files[1])
        XCTAssertGreaterThan(try TestSound.level(of: .back, in: back), 0.2)
        XCTAssertGreaterThan(try TestSound.level(of: .front, in: front), 0.2)
        XCTAssertLessThan(try TestSound.level(of: nil, in: back), 0.02)
        let sidecar = try Sidecar.decode(Data(contentsOf: XCTUnwrap(video.sidecar)))
        XCTAssertTrue(sidecar.hasSideSounds)
    }

    func testTheSyntheticCameraShowsItsZoom() throws {
        let buffer = try XCTUnwrap(PixelBuffers.make(width: 640, height: 360, range: .sdr))
        // The moving bar is far from the place that is read.
        SyntheticPattern.fill(buffer, camera: .back, frame: 100)
        let wide = try TestBuffers.color(in: buffer, x: 0.1, y: 0.5)
        SyntheticPattern.fill(buffer, camera: .back, frame: 100, zoom: 2)
        let closer = try TestBuffers.color(in: buffer, x: 0.1, y: 0.5)
        XCTAssertGreaterThan(closer.blue, wide.blue + 0.05)
    }
}

/// A place that changes when the test says so.
private final class MovingLocation: LocationProvider, @unchecked Sendable {
    var latitude = 47.0

    var lastPosition: Position? {
        Position(latitude: latitude, longitude: 8.5, accuracy: 5, time: Date())
    }

    @MainActor var isDenied: Bool {
        false
    }

    @MainActor func requestAccess() async -> Bool {
        true
    }

    @MainActor func setRunning(_: Bool) {}
}

private final class SourceBox: @unchecked Sendable {
    private(set) var source: PhotoOutputSource?

    func make(_ queue: DispatchQueue) -> FrameSource {
        let made = PhotoOutputSource(queue: queue)
        source = made
        return made
    }
}

private final class SoundBox: @unchecked Sendable {
    var sound: [Float]?
}
