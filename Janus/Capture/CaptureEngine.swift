@preconcurrency import AVFoundation
import CoreImage
import JanusKit
import QuartzCore

enum StopReason: Equatable {
    case thermal
    case interrupted
    case lowStorage
    case failed(String)
}

enum EngineNotice: Equatable {
    case thermalWarning
    case thermalStepDown
    case thermalShutdown
    case interrupted
    case lowStorage
    /// A recording was ended by something other than the user; what was recorded is kept.
    case stopped(StopReason)
    case failed(String)
    case saved(inPhotos: Bool)
    case photoSaved(inPhotos: Bool)
    case photoFailed
    case noFormat
}

struct EngineSnapshot {
    var isReady = false
    var mode = CaptureMode.dual
    var second = SecondSource.front
    var multiCamSupported = true
    var active: CapabilityEntry?
    /// The lighter rung the camera runs while nothing records; nil when it runs the format in `active`.
    var previewRung: Rung?
    var fellBack = false
    var table = CapabilityTable()
    var canvas = Canvas(width: 1080, height: 1920)
    var orientation = SourceOrientation()
    var isRecording = false
    /// A recording was asked for and the camera is switching to its format first.
    var isStarting = false
    var recordingStart: Date?
    var thermal = ThermalLevel.nominal
    var droppedFrames = 0
    var notice: EngineNotice?
    var noticeID = 0
}

/// Owns the pipeline: frames in, composited preview out, recorders in between. Everything except the few
/// lock-protected values (layout, preview layer, snapshot) is confined to `queue`.
final class CaptureEngine: FrameSink, @unchecked Sendable {
    let queue: DispatchQueue
    let source: FrameSource
    private let compositor: Compositor?
    private let library: Library
    private let store: SettingsStore
    private let lock = NSLock()
    private static let imageContext = CIContext()

    private var sharedLayout: LayoutState
    private var previewLayer: CAMetalLayer?
    private var sharedSnapshot = EngineSnapshot()
    private var listener: (@MainActor @Sendable (EngineSnapshot) -> Void)?

    private var settings: AppSettings
    private var table = CapabilityTable()
    private var active: CapabilityEntry?
    private var mode = CaptureMode.dual
    private var second = SecondSource.front
    private var canvas = Canvas(width: 1080, height: 1920)
    private var orientation = SourceOrientation()
    private var latest: [CameraPosition: CameraFrame] = [:]
    private var recorder: Recorder?
    private var thermal = ThermalLevel.nominal
    private var ceiling = ThermalCeiling.none
    private var appliedCeiling = ThermalCeiling.none
    private var isConfiguring = false
    private var needsConfigure = false
    /// The session runs the lighter preview format, not the one in `active`.
    private var runningPreview = false
    private var startPending = false
    private var deferredStart = false
    private var photoPending = false
    private var photoTicket = 0
    private var isSuspended = false
    private var stoppedForHeat = false
    private var restarts = 0
    private var storageCheck = Date.distantPast
    private var settingsObserver: NSObjectProtocol?

    init(
        source: FrameSource,
        queue: DispatchQueue,
        compositor: Compositor? = try? Compositor(),
        library: Library = .shared,
        store: SettingsStore = .shared
    ) {
        self.source = source
        self.queue = queue
        self.compositor = compositor
        self.library = library
        self.store = store
        settings = store.settings
        sharedLayout = .preset(store.settings.defaultLayout, frontZoom: store.settings.secondSource.cropZoom)
        source.sink = self
        settingsObserver = NotificationCenter.default.addObserver(
            forName: SettingsStore.didChange,
            object: store,
            queue: nil
        ) { [weak self] _ in
            self?.settingsChanged()
        }
        if compositor == nil {
            Diagnostics.shared.log("render", "no Metal compositor")
        }
    }

    deinit {
        if let settingsObserver {
            NotificationCenter.default.removeObserver(settingsObserver)
        }
    }

    // MARK: Shared with the main thread

    var layout: LayoutState {
        get { lock.withLock { sharedLayout } }
        set { lock.withLock { sharedLayout = newValue } }
    }

    var snapshot: EngineSnapshot {
        lock.withLock { sharedSnapshot }
    }

    func setPreview(_ layer: CAMetalLayer?) {
        lock.withLock { previewLayer = layer }
    }

    func observe(_ listener: @escaping @MainActor @Sendable (EngineSnapshot) -> Void) {
        lock.withLock { self.listener = listener }
        let snapshot = snapshot
        Task { @MainActor in listener(snapshot) }
    }

    private func publish(notice: EngineNotice? = nil, _ change: (inout EngineSnapshot) -> Void = { _ in }) {
        let (snapshot, listener) = lock.withLock {
            change(&sharedSnapshot)
            if let notice {
                sharedSnapshot.notice = notice
                sharedSnapshot.noticeID += 1
            }
            return (sharedSnapshot, self.listener)
        }
        if let listener {
            Task { @MainActor in listener(snapshot) }
        }
    }

    // MARK: Lifecycle

    func start() {
        queue.async {
            self.isSuspended = false
            let multiCam = self.source.isMultiCamSupported
            self.publish { $0.multiCamSupported = multiCam }
            if let cached = CapabilityCache.load() {
                self.table = cached
            } else {
                guard self.recorder == nil else { return }
                self.table = CapabilityTable()
            }
            self.refreshLocalRows()
            self.tableReady()
            self.configure()
        }
    }

    /// The single-camera rows describe one camera and the rows of one camera shown twice need no probe: both
    /// come from the formats alone.
    private func refreshLocalRows() {
        table.replaceSingle(source.singleTable(camera: settings.singleCamera))
        table.replaceDual(source.sameTable(), second: .same)
    }

    /// The probe changes formats on the session: no frames and no recording until it is done. Every pair of
    /// cameras is measured the first time it is wanted.
    private func probe(_ second: SecondSource, then next: @escaping @Sendable () -> Void) {
        isConfiguring = true
        publish { $0.isReady = false }
        let started = Date()
        source.probe(second: second) { rows in
            self.isConfiguring = false
            Diagnostics.shared.log(
                "probe",
                String(format: "capability probe (%@) took %.2f s", second.rawValue, Date().timeIntervalSince(started))
            )
            self.table.replaceDual(rows, second: second)
            CapabilityCache.save(self.table)
            self.tableReady()
            next()
        }
    }

    private func tableReady() {
        Diagnostics.shared.set(
            table: table,
            back: source.formats(for: .back),
            front: source.formats(for: .front),
            multiCam: source.isMultiCamSupported
        )
        let table = table
        publish { $0.table = table }
    }

    /// `completion` runs once a running recording is finished and saved, so the caller can hold a background task.
    func suspend(completion: (@Sendable () -> Void)? = nil) {
        queue.async {
            self.isSuspended = true
            self.startPending = false
            self.deferredStart = false
            self.photoPending = false
            self.publish { $0.isStarting = false }
            self.finishRecording(reason: .interrupted, then: completion)
            self.source.stop(completion: nil)
        }
    }

    func resume() {
        queue.async {
            guard self.isSuspended, !self.stoppedForHeat else { return }
            self.isSuspended = false
            self.restarts = 0
            self.configure()
        }
    }

    private func settingsChanged() {
        queue.async {
            let old = self.settings
            self.settings = self.store.settings
            let new = self.settings
            let layoutChanged = new.defaultLayout != old.defaultLayout || new.secondSource != old.secondSource
            if layoutChanged, self.mode == .dual {
                self.layout = .preset(
                    new.defaultLayout,
                    primary: self.layout.primary,
                    canvasAspect: self.canvas.aspect,
                    frontZoom: new.secondSource.cropZoom
                )
            }
            let captureChanged = new.mode != old.mode || new.dual != old.dual || new.single != old.single
                || new.singleCamera != old.singleCamera || new.lowPowerPreview != old.lowPowerPreview
                || (self.mode == .dual && (new.saveMode != old.saveMode || layoutChanged))
            if new.singleCamera != old.singleCamera {
                // The single-camera rows of the table belong to one camera.
                self.refreshLocalRows()
                CapabilityCache.save(self.table)
                self.tableReady()
            }
            if captureChanged, self.recorder == nil, !self.isSuspended {
                self.configure()
            }
        }
    }

    // MARK: Configuration

    private var driver: CameraPosition {
        mode == .dual ? .back : settings.singleCamera
    }

    private func configure(then completion: (@Sendable () -> Void)? = nil) {
        guard !isConfiguring else {
            needsConfigure = true
            return
        }
        let mode: CaptureMode = source.isMultiCamSupported ? settings.mode : .single
        let second: SecondSource = mode == .dual ? settings.secondSource : .front
        if mode == .dual, second.usesSecondCamera, !table.hasEntries(mode: .dual, second: second) {
            needsConfigure = false
            probe(second) { self.configure(then: completion) }
            return
        }
        isConfiguring = true
        needsConfigure = false
        let wanted = settings.capture(for: mode)
        // One camera shown twice is captured like single mode: the back camera alone.
        let captureMode: CaptureMode = second == .same ? .single : mode
        let camera: CameraPosition = second == .same ? .back : settings.singleCamera
        let back = source.formats(for: .back)
        let front = source.secondFormats(second)
        let ceiling = ceiling
        let frontLayout: LayoutPreset? = settings.effectiveSaveMode == .composited ? settings.defaultLayout : nil
        func plan(_ settings: CaptureSettings, _ ceiling: ThermalCeiling) -> [Candidate] {
            FormatSelector.plan(
                settings: settings,
                mode: captureMode,
                singleCamera: camera,
                back: back,
                front: front,
                ceiling: ceiling,
                frontLayout: frontLayout
            )
        }
        let fallback = CaptureSettings(dynamicRange: wanted.dynamicRange)
        let candidates = plan(wanted, ceiling) + plan(fallback, ceiling) + plan(fallback, .none)
        let previewPlan: (@Sendable (Candidate) -> [Candidate])? = if settings.lowPowerPreview, recorder == nil,
                                                                      !holdsFullFormat
        {
            CaptureEngine.lighterPlan(
                mode: captureMode,
                camera: camera,
                back: back,
                front: front,
                frontLayout: frontLayout
            )
        } else {
            nil
        }
        let request = SourceRequest(
            mode: captureMode,
            singleCamera: camera,
            second: second,
            plan: candidates,
            previewPlan: previewPlan
        )
        latest = [:]
        source.apply(request) { applied in
            let entry: CapabilityEntry? = applied.map { value in
                var copy = value.target
                copy.mode = mode
                copy.second = second
                return copy
            }
            let running = applied?.running
            self.isConfiguring = false
            self.mode = mode
            self.second = second
            self.active = entry
            self.runningPreview = running.map { $0.rung != entry?.rung } ?? false
            self.appliedCeiling = ceiling
            self.orientation = self.normalized(self.source.orientation)
            Diagnostics.shared.set(active: entry)
            if let entry {
                let cost = entry.hardwareCost.map { String(format: "%.2f", $0) } ?? "-"
                let preview = self.runningPreview ? " preview \(running?.rung.label ?? "-")" : ""
                Diagnostics.shared.log(
                    "format",
                    "\(mode.rawValue) \(entry.rung.label) \(entry.range.rawValue) cost \(cost)\(preview)"
                )
            } else {
                Diagnostics.shared.log("format", "no usable format for \(mode.rawValue)")
            }
            self.applyCanvas()
            if mode == .single {
                self.layout = .single(self.settings.singleCamera)
            } else if self.layout.isSingle {
                self.layout = .preset(
                    self.settings.defaultLayout,
                    canvasAspect: self.canvas.aspect,
                    frontZoom: second.cropZoom
                )
            }
            let offLadder = entry.map { !wanted.rungs().contains($0.rung) } ?? false
            let fellBack = offLadder || entry.map { $0.range != wanted.dynamicRange } ?? false
            if offLadder, ceiling == .none {
                // The stored combination does not work on this device any more: back to Auto.
                var reset = wanted
                reset.resolution = .auto
                reset.frameRate = .auto
                self.settings.setCapture(reset, for: mode)
                let settings = self.settings
                self.store.settings = settings
            }
            let snapshotCanvas = self.canvas
            let orientation = self.orientation
            let previewRung = self.runningPreview ? running?.rung : nil
            self.publish(notice: entry == nil ? .noFormat : nil) {
                $0.isReady = entry != nil
                $0.mode = mode
                $0.second = second
                $0.active = entry
                $0.previewRung = previewRung
                $0.fellBack = fellBack
                $0.canvas = snapshotCanvas
                $0.orientation = orientation
            }
            completion?()
            if self.deferredStart {
                self.deferredStart = false
                self.startNow()
            }
            let wantsFull = self.holdsFullFormat && self.runningPreview && !self.isConfiguring
            if self.needsConfigure || wantsFull, self.recorder == nil, !self.isSuspended {
                self.configure()
            }
        }
    }

    /// While nothing records the camera runs a lighter format; a recording or a photo needs the full one.
    private var holdsFullFormat: Bool {
        startPending || photoPending
    }

    private static func lighterPlan(
        mode: CaptureMode,
        camera: CameraPosition,
        back: [FormatDescriptor],
        front: [FormatDescriptor],
        frontLayout: LayoutPreset?
    ) -> @Sendable (Candidate) -> [Candidate] {
        { target in
            guard PreviewPolicy.needsSwitch(for: target.rung) else { return [] }
            let rung = PreviewPolicy.rung(for: target.rung)
            let settings = CaptureSettings(rung: rung, dynamicRange: target.pair.range)
            let candidates = FormatSelector.plan(
                settings: settings,
                mode: mode,
                singleCamera: camera,
                back: back,
                front: front,
                frontLayout: frontLayout
            )
            return candidates.filter { $0.rung == rung && $0.pair.range == target.pair.range }
        }
    }

    private var wantsPreviewRestored: Bool {
        guard settings.lowPowerPreview, !runningPreview, recorder == nil, !holdsFullFormat, !isSuspended,
              let rung = active?.rung
        else { return false }
        return PreviewPolicy.needsSwitch(for: rung)
    }

    private func restorePreview() {
        if wantsPreviewRestored {
            configure()
        }
    }

    /// Every second picture except the front camera comes from a back-facing sensor: it turns like the back camera.
    private func normalized(_ orientation: SourceOrientation) -> SourceOrientation {
        var orientation = orientation
        if second != .front {
            orientation.frontTurns = orientation.backTurns
        }
        return orientation
    }

    private func applyCanvas() {
        guard let active else { return }
        canvas = active.rung.resolution.canvas(portrait: orientation.portrait)
        compositor?.configure(canvas: canvas, range: active.range)
    }

    // MARK: FrameSink

    func receive(_ frame: CameraFrame) {
        guard !isConfiguring, active != nil else { return }
        latest[frame.camera] = frame
        if second == .same, frame.camera == .back {
            latest[.front] = CameraFrame(camera: .front, buffer: frame.buffer, time: frame.time)
        }
        if photoPending {
            takePhotoWhenReady()
            guard !isConfiguring else { return }
        }
        if let recorder, !(recorder is CompositedRecorder) {
            recorder.append(frame)
        }
        guard frame.camera == driver else { return }
        restarts = 0
        render(at: frame.time)
        if let failure = recorder?.failure {
            Diagnostics.shared.log("record", "writer failed: \(failure)")
            finishRecording(reason: .failed(failure))
        }
        checkStorage()
    }

    func receive(_ audio: AudioSample) {
        recorder?.append(audio)
    }

    func receive(_ event: SourceEvent) {
        switch event {
        case let .orientation(reported):
            let orientation = normalized(reported)
            guard recorder == nil, orientation != self.orientation else { return }
            self.orientation = orientation
            applyCanvas()
            let canvas = canvas
            publish {
                $0.orientation = orientation
                $0.canvas = canvas
            }
        case let .interrupted(reason):
            Diagnostics.shared.log("session", "interrupted: \(reason)")
            if recorder == nil {
                publish(notice: .interrupted)
            } else {
                finishRecording(reason: .interrupted)
            }
        case .resumed:
            Diagnostics.shared.log("session", "interruption ended")
        case let .failed(message):
            Diagnostics.shared.log("session", "runtime error: \(message)")
            if recorder == nil {
                publish(notice: .failed(message))
            } else {
                finishRecording(reason: .failed(message))
            }
            // A runtime error leaves the session stopped: bring it back, but not in a loop.
            if !isSuspended, restarts < 3 {
                restarts += 1
                configure()
            }
        case let .thermal(level):
            thermalChanged(level)
        }
    }

    private func thermalChanged(_ level: ThermalLevel) {
        guard level != thermal else { return }
        thermal = level
        Diagnostics.shared.log("thermal", "system pressure \(level)")
        let action = ThermalGovernor.action(for: level)
        if stoppedForHeat, action != .finalizeAndStop {
            stoppedForHeat = false
            isSuspended = false
            configure()
        }
        if let rung = active?.rung {
            ceiling = ThermalGovernor.ceiling(for: level, active: rung)
        }
        switch action {
        case .none:
            ceiling = .none
            publish { $0.thermal = level }
        case .warn:
            publish(notice: .thermalWarning) { $0.thermal = level }
        case .stepDown:
            publish(notice: .thermalStepDown) { $0.thermal = level }
            if recorder == nil, ceiling != appliedCeiling {
                configure()
            }
        case .finalizeAndStop:
            let wasRecording = recorder != nil
            publish(notice: wasRecording ? nil : .thermalShutdown) {
                $0.thermal = level
                $0.isReady = false
            }
            finishRecording(reason: .thermal)
            source.stop(completion: nil)
            isSuspended = true
            stoppedForHeat = true
        }
    }

    // MARK: Rendering

    private func render(at time: CMTime) {
        guard let compositor else { return }
        let (layout, layer) = lock.withLock { (sharedLayout, previewLayer) }
        var request = RenderRequest(layout: layout, buffers: latest.mapValues(\.buffer))
        request.mirrorFront = settings.mirrorFront && second.isMirrored
        request.turns = [.back: orientation.backTurns, .front: orientation.frontTurns]
        if let layer {
            request.preview = PreviewTarget(layer: layer, quarterTurns: orientation.displayTurns)
        }
        recorder?.record(layout, at: time)
        if let composited = recorder as? CompositedRecorder, let output = composited.outputBuffer(at: time) {
            request.output = output
            let box = Unchecked(output)
            let queue = queue
            compositor.render(request) {
                queue.async { composited.commit(box.value, at: time) }
            }
        } else {
            compositor.render(request)
        }
    }

    // MARK: Recording

    func startRecording() {
        queue.async {
            guard self.recorder == nil, !self.startPending else { return }
            self.startPending = true
            if self.isConfiguring {
                // The camera is being set up (back to the preview format, say): start once that is done.
                self.deferredStart = true
                self.publish { $0.isStarting = true }
            } else {
                self.startNow()
            }
        }
    }

    private func startNow() {
        guard recorder == nil, !isSuspended, active != nil, !isConfiguring else {
            finishStart()
            return
        }
        if ceiling != appliedCeiling || runningPreview {
            publish { $0.isStarting = true }
            configure {
                if !self.isSuspended {
                    self.beginRecording()
                }
                self.finishStart()
            }
        } else {
            beginRecording()
            finishStart()
        }
    }

    private func finishStart() {
        startPending = false
        deferredStart = false
        publish { $0.isStarting = false }
        restorePreview()
    }

    func stopRecording() {
        queue.async { self.finishRecording(reason: nil) }
    }

    private func rawFormat(for camera: CameraPosition, pair: FormatPair) -> VideoFormat? {
        guard let descriptor = pair.format(for: camera) else { return nil }
        let turns = orientation.turns(for: camera)
        return VideoFormat(
            width: descriptor.width,
            height: descriptor.height,
            range: pair.range,
            frameRate: pair.frameRate,
            transform: CGAffineTransform(rotationAngle: CGFloat(turns) * .pi / 2)
        )
    }

    private func beginRecording() {
        guard recorder == nil, let active, let pair = active.pair else { return }
        let composited = mode == .dual && settings.effectiveSaveMode == .composited
        var formats: [CameraPosition: VideoFormat] = [:]
        if !composited {
            let cameras: [CameraPosition] = mode == .dual ? [.back, .front] : [settings.singleCamera]
            for camera in cameras {
                formats[camera] = rawFormat(for: camera, pair: pair)
            }
        }
        let bitrates = composited
            ? [StoragePolicy.bitrate(canvas: canvas, frameRate: pair.frameRate, range: pair.range)]
            : formats.values.map(\.bitrate)
        guard StoragePolicy.canStart(freeBytes: Library.freeBytes, bitrates: bitrates) else {
            Diagnostics.shared.log("storage", "not enough free space to start")
            publish(notice: .lowStorage)
            return
        }
        do {
            let folder = try library.newDirectory(kind: .video)
            let setup = RecordingSetup(
                name: folder.name,
                directory: folder.url,
                canvas: canvas,
                range: pair.range,
                frameRate: pair.frameRate,
                audio: source.hasAudio,
                mirrorFront: settings.mirrorFront && second.isMirrored,
                driver: driver
            )
            if setup.audio {
                source.setAudioEnabled(true)
            }
            if composited {
                recorder = try CompositedRecorder(setup: setup)
            } else {
                recorder = try TwoFileRecorder(setup: setup, formats: formats, layout: layout)
            }
            Diagnostics.shared.log(
                "record",
                "start \(setup.name) \(composited ? "composited" : "raw") \(active.rung.label)"
            )
            publish {
                $0.isRecording = true
                $0.recordingStart = Date()
                $0.droppedFrames = 0
            }
        } catch {
            source.setAudioEnabled(false)
            Diagnostics.shared.log("record", "cannot start: \(error)")
            publish(notice: .failed(String(describing: error)))
        }
    }

    private func finishRecording(reason: StopReason?, then completion: (@Sendable () -> Void)? = nil) {
        guard let recorder else {
            completion?()
            return
        }
        self.recorder = nil
        source.setAudioEnabled(false)
        let library = library
        recorder.finish(queue: queue) { result in
            Diagnostics.shared.count("droppedFrames", by: result.droppedFrames)
            Diagnostics.shared.log(
                "record",
                "finished \(result.name): \(result.videos.count) file(s), frames \(result.frameCounts), "
                    + "dropped \(result.droppedFrames), errors \(result.errors)"
            )
            self.orientation = self.normalized(self.source.orientation)
            self.applyCanvas()
            let canvas = self.canvas
            let orientation = self.orientation
            // One notice per recording: why it stopped if the user did not stop it, else where it went.
            let stopped = reason ?? result.errors.first.map { StopReason.failed($0) }
            let nothing = result.videos.isEmpty
            let early: EngineNotice? = nothing
                ? .failed(result.errors.first ?? "nothing recorded")
                : stopped.map { .stopped($0) }
            self.publish(notice: early) {
                $0.isRecording = false
                $0.recordingStart = nil
                $0.droppedFrames = result.droppedFrames
                $0.canvas = canvas
                $0.orientation = orientation
            }
            if nothing {
                library.removeIfEmpty(result.directory)
                completion?()
                self.afterRecording()
                return
            }
            library.notify()
            Library.saveToPhotos(result.videos, kind: .video) { saved in
                if stopped == nil {
                    self.publish(notice: .saved(inPhotos: saved))
                }
                completion?()
            }
            self.afterRecording()
        }
    }

    /// Back to the preview format, or to a new format if the heat asked for one.
    private func afterRecording() {
        guard !isSuspended else { return }
        if ceiling != appliedCeiling {
            configure()
        } else {
            restorePreview()
        }
    }

    private func checkStorage() {
        guard recorder != nil, Date().timeIntervalSince(storageCheck) > 2 else { return }
        storageCheck = Date()
        // Asking for free space can take long enough to cost a frame: not on the capture queue.
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let free = Library.freeBytes
            guard let self else { return }
            queue.async {
                guard self.recorder != nil, StoragePolicy.mustStop(freeBytes: free) else { return }
                Diagnostics.shared.log("storage", "low storage, stopping")
                self.finishRecording(reason: .lowStorage)
            }
        }
    }

    // MARK: Photos

    func capturePhoto() {
        queue.async {
            guard !self.photoPending else { return }
            self.photoPending = true
            self.photoTicket += 1
            let ticket = self.photoTicket
            if self.recorder == nil, !self.isConfiguring, self.runningPreview {
                self.configure()
            }
            self.queue.asyncAfter(deadline: .now() + 6) { self.photoTimedOut(ticket) }
            self.takePhotoWhenReady()
        }
    }

    /// The photo is taken from the first frame at the full format; the lighter preview format comes back after.
    private func takePhotoWhenReady() {
        guard photoPending, !isConfiguring, active != nil else { return }
        if recorder == nil, runningPreview { return }
        let ready = mode == .dual ? latest[.back] != nil && latest[.front] != nil : latest[driver] != nil
        guard ready else { return }
        photoPending = false
        takePhoto()
        restorePreview()
    }

    private func photoTimedOut(_ ticket: Int) {
        guard photoPending, ticket == photoTicket else { return }
        photoPending = false
        publish(notice: .photoFailed)
        restorePreview()
    }

    private func imageOrientation(for camera: CameraPosition) -> CGImagePropertyOrientation {
        switch orientation.turns(for: camera) {
        case 1: .right
        case 2: .down
        case 3: .left
        default: .up
        }
    }

    private func heic(_ image: CIImage) -> Data? {
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return CaptureEngine.imageContext.heifRepresentation(
            of: image,
            format: .RGBA8,
            colorSpace: colorSpace,
            options: [:]
        )
    }

    /// The queue only picks what to save; encoding and writing happen on a background queue, and the notice comes
    /// once the files exist. Callable from any queue.
    private func savePhoto(_ images: [PhotoImage], folder: (name: String, url: URL), sidecar: Data?) {
        let library = library
        DispatchQueue.global(qos: .userInitiated).async {
            var written: [URL] = []
            for image in images {
                let url = folder.url.appendingPathComponent("\(folder.name)\(image.suffix).heic")
                let ciImage = CIImage(cvPixelBuffer: image.buffer).oriented(image.orientation)
                if let data = self.heic(ciImage), (try? data.write(to: url, options: .atomic)) != nil {
                    written.append(url)
                }
            }
            if let sidecar {
                try? sidecar.write(to: folder.url.appendingPathComponent("\(folder.name).json"), options: .atomic)
            }
            guard !written.isEmpty else {
                library.removeIfEmpty(folder.url)
                self.publish(notice: .photoFailed)
                return
            }
            Diagnostics.shared.log("photo", "saved \(folder.name): \(written.count) file(s)")
            library.notify()
            Library.saveToPhotos(written, kind: .photo) { saved in
                self.publish(notice: .photoSaved(inPhotos: saved))
            }
        }
    }

    private func takePhoto() {
        guard let active, latest[driver] != nil, let folder = try? library.newDirectory(kind: .photo) else {
            publish(notice: .photoFailed)
            return
        }
        let layout = layout
        if mode == .dual, settings.effectiveSaveMode == .twoFiles {
            guard let back = latest[.back], let front = latest[.front] else {
                library.removeIfEmpty(folder.url)
                publish(notice: .photoFailed)
                return
            }
            let sidecar = Sidecar(
                canvas: canvas,
                dynamicRange: .sdr,
                frameRate: nil,
                mirrorFront: settings.mirrorFront && second.isMirrored,
                secondSource: second,
                files: SidecarFiles(back: "\(folder.name)_back.heic", front: "\(folder.name)_front.heic"),
                layoutEvents: [LayoutEvent(time: 0, layout: layout)]
            )
            let images = [
                PhotoImage(buffer: back.buffer, orientation: imageOrientation(for: .back), suffix: "_back"),
                PhotoImage(buffer: front.buffer, orientation: imageOrientation(for: .front), suffix: "_front"),
            ]
            savePhoto(images, folder: folder, sidecar: try? sidecar.encoded())
        } else if mode == .dual, let compositor, let output = PixelBuffers.make(
            width: canvas.width,
            height: canvas.height,
            range: active.range
        ) {
            var request = RenderRequest(layout: layout, buffers: latest.mapValues(\.buffer))
            request.mirrorFront = settings.mirrorFront && second.isMirrored
            request.turns = [.back: orientation.backTurns, .front: orientation.frontTurns]
            request.output = output
            let image = PhotoImage(buffer: output, orientation: .up, suffix: "")
            let rendered = compositor.render(request) {
                self.savePhoto([image], folder: folder, sidecar: nil)
            }
            if !rendered {
                library.removeIfEmpty(folder.url)
                publish(notice: .photoFailed)
            }
        } else if let frame = latest[driver] {
            let image = PhotoImage(buffer: frame.buffer, orientation: imageOrientation(for: frame.camera), suffix: "")
            savePhoto([image], folder: folder, sidecar: nil)
        } else {
            library.removeIfEmpty(folder.url)
            publish(notice: .photoFailed)
        }
    }
}

private struct PhotoImage: @unchecked Sendable {
    let buffer: CVPixelBuffer
    let orientation: CGImagePropertyOrientation
    let suffix: String
}

enum CapabilityCache {
    private static var key: String {
        let info = Bundle.main.infoDictionary
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "capabilities.\(Diagnostics.deviceModel).\(ProcessInfo.processInfo.operatingSystemVersionString).\(build)"
    }

    static func load() -> CapabilityTable? {
        guard let data = UserDefaults.standard.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(CapabilityTable.self, from: data)
    }

    static func save(_ table: CapabilityTable) {
        if let data = try? JSONEncoder().encode(table) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }

    static func clear() {
        UserDefaults.standard.removeObject(forKey: key)
    }
}
