@preconcurrency import AVFoundation
import CoreImage
import ImageIO
@testable import Janus
import JanusKit
import XCTest

private let rightFace = LayoutRect(x: 0.6, y: 0.2, width: 0.2, height: 0.2)
private let leftFace = LayoutRect(x: 0.25, y: 0.2, width: 0.2, height: 0.2)

/// One face wherever the test puts it, found in any picture: the tests must not depend on Vision.
private final class FakeFaceDetector: FaceDetecting, @unchecked Sendable {
    private let lock = NSLock()
    private var searches = 0
    private var size = CGSize.zero
    private var place = rightFace

    var count: Int {
        lock.withLock { searches }
    }

    var pictureSize: CGSize {
        lock.withLock { size }
    }

    var face: LayoutRect {
        get { lock.withLock { place } }
        set { lock.withLock { place = newValue } }
    }

    func faces(in image: CIImage) throws -> [LayoutRect] {
        lock.withLock {
            searches += 1
            size = image.extent.size
            return [place]
        }
    }
}

/// Cameras driven by hand: frames arrive only when a test sends them. Their pictures are upright.
private final class ManualSource: FrameSource, @unchecked Sendable {
    weak var sink: FrameSink?
    let isMultiCamSupported = true
    let hasAudio = false
    let orientation = SourceOrientation()
    /// Once set, the source has photo outputs, which deliver these.
    var photos: [CameraPosition: Data]?
    /// The cameras the next format stabilizes, whose pictures the engine pairs.
    var stabilized: Set<CameraPosition> = []

    private let queue: DispatchQueue
    private let synthetic: SyntheticFrameSource

    init(queue: DispatchQueue) {
        self.queue = queue
        synthetic = SyntheticFrameSource(queue: queue)
    }

    var hasPhotoOutputs: Bool {
        photos != nil
    }

    func capturePhotos(
        of cameras: [CameraPosition],
        turns _: [CameraPosition: Int],
        position _: Position?,
        completion: @escaping @Sendable (PhotoOutcome) -> Void
    ) {
        queue.async {
            completion(.captured(cameras.compactMap { camera in
                self.photos?[camera].map { CapturedPhoto(camera: camera, data: $0) }
            }))
        }
    }

    func formats(for camera: CameraPosition) -> [FormatDescriptor] {
        synthetic.formats(for: camera)
    }

    func secondFormats(_ second: SecondSource) -> [FormatDescriptor] {
        synthetic.secondFormats(second)
    }

    func availability(of second: SecondSource) -> SecondAvailability {
        synthetic.availability(of: second)
    }

    func lensOptions(for slot: CameraPosition, mode: CaptureMode, second: SecondSource) -> [LensOption] {
        synthetic.lensOptions(for: slot, mode: mode, second: second)
    }

    func probe(second: SecondSource, completion: @escaping @Sendable ([CapabilityEntry]) -> Void) {
        synthetic.probe(second: second, completion: completion)
    }

    func apply(_ request: SourceRequest, completion: @escaping @Sendable (AppliedFormat?) -> Void) {
        queue.async {
            func entry(_ candidate: Candidate) -> CapabilityEntry {
                CapabilityEntry(
                    mode: request.mode,
                    range: candidate.pair.range,
                    rung: candidate.rung,
                    supported: true,
                    pair: candidate.pair,
                    hardwareCost: 0.8,
                    second: request.second
                )
            }
            guard let target = request.plan.first else {
                completion(nil)
                return
            }
            let running = request.previewPlan?(target).first ?? target
            completion(AppliedFormat(
                target: entry(target),
                running: entry(running),
                stabilized: self.stabilized,
                back: BackCamera(request.lens)
            ))
        }
    }

    func stop(completion: (@Sendable () -> Void)?) {
        queue.async { completion?() }
    }
}

/// An engine on cameras driven by hand: every frame has the time the test gives it, and the search it starts counts
/// before the next one.
private final class Rig {
    let engine: CaptureEngine
    let source: ManualSource
    let library: Library
    let detector: FakeFaceDetector
    private let pictures: [CameraPosition: CVPixelBuffer]
    private var frame = 0

    init(
        engine: CaptureEngine,
        source: ManualSource,
        library: Library,
        detector: FakeFaceDetector,
        pictures: [CameraPosition: CVPixelBuffer]
    ) {
        self.engine = engine
        self.source = source
        self.library = library
        self.detector = detector
        self.pictures = pictures
    }

    /// The time of the last frames sent.
    var time: CMTime {
        CMTime(value: CMTimeValue(6000 + frame * 20), timescale: 600)
    }

    /// Frames of both cameras, 1/30 s apart: the front one first, so that the back one draws both.
    func step(_ count: Int = 1) {
        for _ in 0 ..< count {
            advance()
            send(.front)
            send(.back)
        }
    }

    func advance() {
        frame += 1
    }

    func send(_ camera: CameraPosition) {
        guard let buffer = pictures[camera] else { return }
        let picture = CameraFrame(camera: camera, buffer: buffer, time: time)
        engine.queue.sync { engine.receive(picture) }
        engine.waitForFaceSearch()
    }
}

private final class RecordingBox: @unchecked Sendable {
    var result: RecordingResult?
}

final class FaceTests: XCTestCase {
    private func makeEngine(
        detector: FakeFaceDetector,
        source: (DispatchQueue) -> FrameSource = { SyntheticFrameSource(queue: $0) },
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
        let made = source(queue)
        made.syntheticCameras?.mostPictures = SyntheticFrameSource.testPictures
        let engine = CaptureEngine(
            source: made,
            queue: queue,
            library: library,
            store: store,
            faceDetector: detector
        )
        addTeardownBlock { engine.suspend() }
        return (engine, library)
    }

    /// Following a face on cameras driven by hand. The front picture is orange on the left and blue on the right.
    private func makeRig(_ change: (inout AppSettings) -> Void) throws -> Rig {
        let detector = FakeFaceDetector()
        var made: ManualSource?
        let (engine, library) = try makeEngine(detector: detector, source: { queue in
            let source = ManualSource(queue: queue)
            made = source
            return source
        }) {
            $0.followFace = true
            $0.mirrorFront = false
            $0.lowPowerPreview = false
            $0.dual.resolution = .hd720
            $0.dual.frameRate = .fps60
            change(&$0)
        }
        let back = try TestBuffers.solid(width: 640, height: 360, range: .sdr, color: .black)
        let front = try TestBuffers.halves(
            width: 640,
            height: 360,
            range: .sdr,
            left: .frontColor,
            right: .backColor
        )
        engine.start()
        XCTAssertTrue(wait { engine.snapshot.isReady })
        return try Rig(
            engine: engine,
            source: XCTUnwrap(made),
            library: library,
            detector: detector,
            pictures: [.back: back, .front: front]
        )
    }

    private func change(_ rig: Rig, _ edit: (inout LayoutState) -> Void) {
        var layout = rig.engine.layout
        edit(&layout)
        rig.engine.layout = layout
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

    private func isSaved(_ engine: CaptureEngine) -> Bool {
        !engine.snapshot.isRecording && engine.snapshot.notice == .saved(inPhotos: false)
    }

    private func setThermal(_ level: ThermalLevel, _ engine: CaptureEngine) {
        engine.queue.sync { engine.receive(SourceEvent.thermal(level)) }
        // A step down sets the cameras up again.
        engine.queue.sync {}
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
        let rig = try makeRig { $0.followFace = false }
        rig.step(30)
        XCTAssertEqual(rig.detector.count, 0)
        XCTAssertNil(rig.engine.faceAim)
        change(rig) { $0.setFollowsFace(true) }
        rig.step(30)
        XCTAssertEqual(rig.detector.count, 5)
        XCTAssertNotNil(rig.engine.faceAim)
        change(rig) { $0.setFollowsFace(false) }
        rig.step(30)
        XCTAssertEqual(rig.detector.count, 5)
        XCTAssertNil(rig.engine.faceAim)
    }

    func testHeatSlowsTheSearchForFacesAndThenStopsIt() throws {
        let rig = try makeRig { _ in }
        rig.step(90)
        XCTAssertEqual(rig.detector.count, 15)
        setThermal(.serious, rig.engine)
        rig.step(90)
        // Once a second instead of five times.
        XCTAssertEqual(rig.detector.count, 18)
        setThermal(.critical, rig.engine)
        rig.step(90)
        XCTAssertEqual(rig.detector.count, 18)
    }

    func testAnotherBackLensKeepsTheFaceOfTheFrontCamera() throws {
        let rig = try makeRig { _ in }
        rig.step(30)
        XCTAssertNotNil(rig.engine.faceAim)
        rig.engine.setZoom(0.5, of: .back, settles: true)
        XCTAssertTrue(wait { rig.engine.snapshot.zoom[.back]?.running == .ultraWide })
        // Known from before: no search of the new session has come back yet.
        rig.step()
        XCTAssertNotNil(rig.engine.faceAim)
    }

    func testAnotherLensOfTheFollowedCameraForgetsItsFace() throws {
        let rig = try makeRig { _ in }
        change(rig) { $0.swap() }
        rig.step(30)
        XCTAssertNotNil(rig.engine.faceAim)
        rig.engine.setZoom(0.5, of: .back, settles: true)
        XCTAssertTrue(wait { rig.engine.snapshot.zoom[.back]?.running == .ultraWide })
        // The picture of the lens before stands until the first new one, and its face with it.
        XCTAssertNotNil(rig.engine.faceAim)
        rig.step()
        XCTAssertNil(rig.engine.faceAim)
        rig.step(30)
        XCTAssertNotNil(rig.engine.faceAim)
    }

    func testAPauseInTheMiddleOfALensChangeForgetsTheFace() throws {
        let rig = try makeRig { _ in }
        change(rig) { $0.swap() }
        rig.step(30)
        rig.engine.setZoom(0.5, of: .back, settles: true)
        XCTAssertTrue(wait { rig.engine.snapshot.zoom[.back]?.running == .ultraWide })
        rig.engine.suspend()
        rig.engine.resume()
        // The resume asks for the format, the second turn has its answer.
        rig.engine.queue.sync {}
        rig.engine.queue.sync {}
        rig.step()
        XCTAssertNil(rig.engine.faceAim)
    }

    func testTheFrontCameraIsStillDrawnWhileTheBackOneChangesItsLens() throws {
        let rig = try makeRig { _ in }
        rig.step(30)
        let searched = rig.detector.count
        rig.engine.setZoom(0.5, of: .back, settles: true)
        XCTAssertTrue(wait { rig.engine.snapshot.zoom[.back]?.running == .ultraWide })
        rig.engine.queue.sync {}
        // Only the drawing of a picture searches it for a face.
        for _ in 0 ..< 30 {
            rig.advance()
            rig.send(.front)
        }
        XCTAssertGreaterThan(rig.detector.count, searched)
    }

    func testTheFirstPictureOfANewLensWaitsForItsPairWithoutTheOldOne() throws {
        let rig = try makeRig { _ in }
        rig.step(30)
        rig.engine.queue.sync { rig.source.stabilized = [.back, .front] }
        rig.engine.setZoom(0.5, of: .back, settles: true)
        XCTAssertTrue(wait { rig.engine.snapshot.zoom[.back]?.running == .ultraWide })
        rig.engine.queue.sync {}
        rig.advance()
        rig.send(.back)
        XCTAssertNil(rig.engine.queue.sync { rig.engine.latest[.back] })
        rig.send(.front)
        XCTAssertNotNil(rig.engine.queue.sync { rig.engine.latest[.back] })
    }

    /// The photo switches to the full format first, and the back camera can deliver before the front one does.
    func testAPhotoRightAfterTheSwitchOfTheFormatShowsTheFace() throws {
        try XCTSkipUnless(Encoders.hevc(), "no HEVC encoder on this simulator")
        let rig = try makeRig { $0.lowPowerPreview = true }
        rig.step(60)
        XCTAssertNotNil(rig.engine.snapshot.previewRung)
        rig.engine.capturePhoto()
        // The photo is asked for, then the format applied.
        rig.engine.queue.sync {}
        rig.engine.queue.sync {}
        XCTAssertNil(rig.engine.snapshot.previewRung)
        rig.advance()
        rig.send(.back)
        XCTAssertNotNil(rig.engine.faceAim)
        rig.send(.front)
        XCTAssertTrue(wait { rig.engine.snapshot.notice == .photoSaved(inPhotos: false) })
        let photo = try XCTUnwrap(rig.library.items().first?.primaryFile)
        let pane = rig.engine.layout.panes[1].frame
        let shown = try color(inPhoto: photo, x: pane.x + pane.width / 4, y: pane.center.y)
        // Without the face the middle of the front picture would show: orange on this side.
        assertColor(shown, .backColor, accuracy: 0.15)
    }

    private func recordComposited() throws -> (url: URL, pane: LayoutRect) {
        try XCTSkipUnless(Encoders.hevc(), "no HEVC encoder on this simulator")
        let rig = try makeRig { $0.saveMode = .composited }
        rig.step(60)
        rig.engine.startRecording()
        rig.engine.queue.sync {}
        XCTAssertTrue(rig.engine.snapshot.isRecording)
        for _ in 0 ..< 30 {
            rig.step()
            // About the pace of a camera, so that the GPU and the encoder keep up.
            usleep(30000)
        }
        rig.engine.stopRecording()
        XCTAssertTrue(wait { isSaved(rig.engine) })
        let url = try XCTUnwrap(rig.library.items().first?.files.first)
        return (url, rig.engine.layout.panes[1].frame)
    }

    func testACompositedRecordingShowsTheFace() async throws {
        let (url, pane) = try recordComposited()
        let picture = try await lastFrame(of: url)
        let shown = try TestBuffers.color(in: picture, x: pane.x + pane.width / 4, y: pane.center.y)
        assertColor(shown, .backColor, accuracy: 0.08)
    }

    func testATwoFilePhotoKeepsTheFollowedFace() throws {
        try XCTSkipUnless(Encoders.hevc(), "no HEVC encoder on this simulator")
        let rig = try makeRig { $0.photoSaveMode = .twoFiles }
        rig.step(60)
        rig.engine.capturePhoto()
        XCTAssertTrue(wait { rig.engine.snapshot.notice == .photoSaved(inPhotos: false) })
        let url = try XCTUnwrap(rig.library.items().first?.sidecar)
        let sidecar = try Sidecar.decode(Data(contentsOf: url))
        XCTAssertEqual(sidecar.faceTracks?.front, FaceTrack(samples: [FaceSample(time: 0, face: rightFace)]))
        XCTAssertNil(sidecar.faceTracks?.back)
    }

    /// A plain picture as a camera stores it, with its orientation tag.
    private func heic(width: Int, height: Int, orientation: Int) throws -> Data {
        let rect = CGRect(x: 0, y: 0, width: width, height: height)
        let picture = try XCTUnwrap(CIContext().createCGImage(CIImage(color: .gray).cropped(to: rect), from: rect))
        let data = NSMutableData()
        let type = AVFileType.heic.rawValue as CFString
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(data as CFMutableData, type, 1, nil))
        let properties = [kCGImagePropertyOrientation: orientation] as CFDictionary
        CGImageDestinationAddImage(destination, picture, properties)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return data as Data
    }

    /// The faces stored with a two-file photo whose pictures the photo outputs deliver as `picture`.
    private func facesOfAPhoto(_ picture: Data) throws -> FaceTracks? {
        let rig = try makeRig { $0.photoSaveMode = .twoFiles }
        rig.step(60)
        rig.source.photos = [.back: picture, .front: picture]
        rig.engine.capturePhoto()
        XCTAssertTrue(wait { rig.engine.snapshot.notice == .photoSaved(inPhotos: false) })
        let url = try XCTUnwrap(rig.library.items().first?.sidecar)
        return try Sidecar.decode(Data(contentsOf: url)).faceTracks
    }

    func testAPhotoOfThePhotoOutputsKeepsTheFaceOnlyInTheShapeOfTheVideo() throws {
        try XCTSkipUnless(Encoders.hevc(), "no HEVC encoder on this simulator")
        // Stored on their side with a tag, as cameras do. Upright the first has the 16:9 of the frames, the second
        // is 4:3.
        let same = try facesOfAPhoto(heic(width: 360, height: 640, orientation: 6))
        XCTAssertEqual(same?.front?.samples.first?.face, rightFace)
        XCTAssertNil(try facesOfAPhoto(heic(width: 480, height: 640, orientation: 6)))
    }

    /// The button off and on, a drag followed by the button and another layout in between: every frame of the
    /// recording shows in the file the section it had on the screen.
    func testWhatTheScreenFollowedIsWhatTheTwoFilesShow() throws {
        try XCTSkipUnless(Encoders.hevc(), "no HEVC encoder on this simulator")
        let rig = try makeRig { $0.saveMode = .twoFiles }
        let canvasAspect = 9.0 / 16.0
        let sourceAspect = 16.0 / 9.0
        var live: [(time: Double, center: LayoutPoint)] = []
        var start: Double?
        func film(_ count: Int, of face: LayoutRect) {
            rig.detector.face = face
            for _ in 0 ..< count {
                rig.step()
                let time = rig.time.seconds
                start = start ?? time
                let layout = rig.engine.layout
                guard layout.followsFace else { continue }
                let drawn = layout.following(
                    rig.engine.faceAim,
                    canvasAspect: canvasAspect,
                    sourceAspect: sourceAspect
                )
                live.append((time, drawn.panes[1].cropCenter))
            }
        }
        rig.detector.face = leftFace
        rig.step(90)
        rig.engine.startRecording()
        rig.engine.queue.sync {}
        XCTAssertTrue(rig.engine.snapshot.isRecording)
        film(30, of: leftFace)

        change(rig) { $0.setFollowsFace(false) }
        film(15, of: rightFace)
        change(rig) { $0.setFollowsFace(true) }
        film(30, of: rightFace)

        let shown = rig.engine.layout.following(
            rig.engine.faceAim,
            canvasAspect: canvasAspect,
            sourceAspect: sourceAspect
        )
        change(rig) {
            $0.takeSection(paneAt: 1, from: shown)
            $0.slideCrop(
                paneAt: 1,
                by: LayoutPoint(x: 0.05, y: 0),
                canvasAspect: canvasAspect,
                sourceAspect: sourceAspect,
                mirrored: false
            )
        }
        XCTAssertFalse(rig.engine.layout.followsFace)
        film(15, of: leftFace)
        change(rig) { $0.setFollowsFace(true) }
        film(30, of: leftFace)

        let pip = rig.engine.layout
        rig.engine.layout = .preset(.sideBySide, canvasAspect: canvasAspect)
        film(15, of: rightFace)
        rig.engine.layout = pip
        film(30, of: rightFace)

        rig.engine.stopRecording()
        XCTAssertTrue(wait { isSaved(rig.engine) })
        let url = try XCTUnwrap(rig.library.items().first?.sidecar)
        let sidecar = try Sidecar.decode(Data(contentsOf: url))
        let paths = FacePaths(sidecar)
        let began = try XCTUnwrap(start)
        // The picture went from one face to the other, so there is something to compare.
        let places = live.map(\.center.x)
        let leftmost = try XCTUnwrap(places.min())
        let rightmost = try XCTUnwrap(places.max())
        XCTAssertGreaterThan(rightmost - leftmost, 0.2)
        for frame in live {
            let time = frame.time - began
            let drawn = paths.resolve(
                sidecar.timeline.layout(at: time),
                at: time,
                canvasAspect: sidecar.canvas.aspect
            ) { _ in sourceAspect }
            XCTAssertEqual(drawn.panes[1].cropCenter.x, frame.center.x, accuracy: 0.01, "at \(time)")
            XCTAssertEqual(drawn.panes[1].cropCenter.y, frame.center.y, accuracy: 0.01, "at \(time)")
        }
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
        let searched = detector.count
        pump(1.5)
        // The searches run at a low priority: on a busy machine hardly one may end within that time.
        XCTAssertTrue(wait { detector.count > searched + 4 })
        engine.stopRecording()
        XCTAssertTrue(wait { isSaved(engine) })
        let url = try XCTUnwrap(library.items().first?.sidecar)
        return try Sidecar.decode(Data(contentsOf: url))
    }

    func testATwoFileRecordingKeepsTheFacesItFollowed() throws {
        let sidecar = try recordedSidecar { _ in }
        XCTAssertEqual(sidecar.layoutEvents.count, 1)
        XCTAssertEqual(sidecar.layoutEvents.first?.layout.followsFace, true)
        XCTAssertNil(sidecar.faceTracks?.back)
        let track = try XCTUnwrap(sidecar.faceTracks?.front)
        XCTAssertGreaterThan(track.samples.count, 3, "samples at \(track.samples.map(\.time))")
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

    private func frames(of url: URL) async throws -> (first: CVPixelBuffer, last: CVPixelBuffer) {
        let asset = AVURLAsset(url: url)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        let reader = try AVAssetReader(asset: asset)
        let output = try AVAssetReaderTrackOutput(track: XCTUnwrap(tracks.first), outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: PixelBuffers.pixelFormat(for: .sdr),
        ])
        reader.add(output)
        XCTAssertTrue(reader.startReading())
        let first = try XCTUnwrap(output.copyNextSampleBuffer().flatMap { CMSampleBufferGetImageBuffer($0) })
        var last = first
        while let sample = output.copyNextSampleBuffer() {
            last = CMSampleBufferGetImageBuffer(sample) ?? last
        }
        return (first, last)
    }

    private func firstFrame(of url: URL) async throws -> CVPixelBuffer {
        try await frames(of: url).first
    }

    private func lastFrame(of url: URL) async throws -> CVPixelBuffer {
        try await frames(of: url).last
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
        XCTAssertEqual(track.samples.first?.face, rightFace)
    }

    func testBuffersInSensorOrientationAreTurnedUpright() {
        let turns: [CGImagePropertyOrientation] = [.up, .right, .down, .left]
        XCTAssertEqual((0 ..< 4).map { CGImagePropertyOrientation(quarterTurns: $0) }, turns)
    }
}
