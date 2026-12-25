@preconcurrency import AVFoundation
import CoreImage
import ImageIO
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
    /// A hot recording went on at a lower frame rate.
    case thermalFrameRateLowered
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
    /// The one camera behind both pictures; nil with two cameras or a single picture.
    var shownTwice: CameraPosition?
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
    var torch = TorchState.absent
    /// What the picture of each slot can zoom with the cameras that run.
    var zoom: [CameraPosition: ZoomInfo] = [:]
    /// Stabilization was wanted and the cameras run without it.
    var stabilizationUnavailable = false
    var droppedFrames = 0
    var notice: EngineNotice?
    var noticeID = 0
}

/// The cameras behind the pictures: a tapped place belongs to one of them.
private struct CameraSet: Equatable {
    var mode: CaptureMode
    var second: SecondSource
    var shownTwice: CameraPosition?
    var single: CameraPosition?
}

/// The picture that stood for the camera that left, and its section if that followed a face.
private struct LeftPicture {
    let frame: CameraFrame
    let section: Pane?
}

/// Owns the pipeline: frames in, composited preview out, recorders in between. Everything except the few
/// lock-protected values (layout, exposure, preview layer, snapshot) is confined to `queue`.
final class CaptureEngine: FrameSink, @unchecked Sendable {
    /// Posted on the main thread when `stabilizationUnavailable` changes: the settings screen says so.
    static let stabilizationDidChange = Notification.Name("ch.orellbuehler.janus.stabilizationDidChange")

    let queue: DispatchQueue
    let source: FrameSource
    /// Where captures were made; the camera screen runs it.
    let location: LocationProvider?
    private let compositor: Compositor?
    private let library: Library
    private let store: SettingsStore
    private let lock = NSLock()
    private static let imageContext = CIContext()

    private var sharedLayout: LayoutState
    /// Where the face followed by the small picture was in the frame drawn last.
    private var sharedFaceAim: FaceAim?
    private var sharedExposure = ExposureControl()
    private var sharedZoom = ZoomControl()
    private var previewLayer: CAMetalLayer?
    private var sharedSnapshot = EngineSnapshot()
    private var listener: (@MainActor @Sendable (EngineSnapshot) -> Void)?

    private var settings: AppSettings
    private var table = CapabilityTable()
    private var active: CapabilityEntry?
    private var mode = CaptureMode.dual
    private var second = SecondSource.front
    private var shownTwice: CameraPosition?
    private var canvas = Canvas(width: 1080, height: 1920)
    private var orientation = SourceOrientation()
    /// Tests read it through the queue.
    private(set) var latest: [CameraPosition: CameraFrame] = [:]
    /// Tests read it through the queue.
    private(set) var recorder: Recorder?
    /// Entered while a recording that has ended or a photo is written and saved.
    private let writing = DispatchGroup()
    /// Set while a recording with front and back sound can still lose them.
    private var soundWatch: SoundWatch?
    /// The cameras whose frames arrive stabilized, and with that later than they were captured.
    private var stabilized: Set<CameraPosition> = []
    /// Brings the two cameras together by the time of capture while one of them is stabilized.
    private var pairing = FramePairing<CameraFrame>(tolerance: 1.0 / 60)
    /// How late the frames of each camera arrive while one of two cameras is stabilized. Tests read it through the
    /// queue.
    private(set) var delays = ArrivalDelays()
    /// Second cameras that are too many frames apart from the back camera to run stabilized with it.
    private var unpairable = UnpairableCameras()
    /// The frame rate of the format the session runs, without the cap of a hot phone.
    private var runningRate = 30
    /// Pictures of the running recording whose two halves are not of the same instant.
    private var picturesApart = 0
    private var reportsArrival = false
    /// A recording that was stopped and waits for the frames from before the stop.
    private var stopping: PendingStop?
    private var stopTicket = 0
    /// The longest a stop waits for its last frames.
    private let drainTimeout: TimeInterval
    private var thermal = ThermalLevel.nominal
    private var ceiling = ThermalCeiling.none
    private var appliedCeiling = ThermalCeiling.none
    private var isConfiguring = false
    private var needsConfigure = false
    /// Only the back camera is being exchanged: the pictures stay, and the front camera keeps them moving.
    private var isChangingLens = false
    /// When the last picture of the driving camera came during such a change.
    private var driverSeen: CFTimeInterval = 0
    /// What the preview draws over such a change; none where the source said nothing of it.
    private var glide: LensGlide?
    /// Redraws the preview while that moves and no camera delivers.
    private var glideTimer: DispatchSourceTimer?
    /// The last picture of the camera that left, under the new one while that fades in.
    private var leftPicture: LeftPicture?
    private var newCameraDue = false
    /// How long the pictures stopped for the last exchange: the next movement is as long.
    private var exchangePause = LensGlide.usualPause
    /// Another exchange follows the running one: the pictures in between are passed over.
    private var passesOver = false
    /// How long after their capture the pictures of the leaving camera arrived, as far as the drawing waits for them.
    private var backLatency = 0.0
    /// The source was stopped, or has yet to run: what it showed before is old.
    private var camerasStopped = true
    /// The session runs the lighter preview format, not the one in `active`.
    private var runningPreview = false
    /// The last configuration counted a lock that a virtual camera would run the full format for.
    private var holdsForLock = false
    private var startPending = false
    private var deferredStart = false
    /// A recording is coming: the full format runs ahead of it.
    private var startPrepared = false
    /// The photo that is still to be taken.
    private var pendingPhoto: UnsavedPhoto?
    /// Every photo whose files are not written yet.
    private var unsaved: [UnsavedPhoto] = []
    /// Entered while the fallback of a photo is rendered and encoded.
    private let makingFallbacks = DispatchGroup()
    var photoPending: Bool {
        pendingPhoto != nil
    }

    private var photoTicket = 0
    /// The photo was asked of the photo outputs and has not come back yet.
    private var photoViaOutputs = false
    /// The photo was asked for while the cameras were being set up: it is taken once they run.
    private var photoWaits = false
    /// The rate a hot recording was capped at; nil while the format's own rate runs.
    private var cappedRate: Int?
    private var cameraSet: CameraSet?
    /// The back lens the zoom asks for in the main picture, and the one of the last request: the wide one where the
    /// other cannot be had.
    private var wantedLens = Lens.wide
    private var runningLens = Lens.wide
    /// The device behind the main back picture, as the source applied it last.
    private var backCamera = BackCamera.wide
    /// Lenses without a usable format: not asked for again while the app runs.
    private var refusedLenses: Set<Lens> = []
    /// Asked for at 1x, see `BackCamera.home`, and not what the source took.
    private var refusedHome: BackCamera?
    private var zoomInfos: [CameraPosition: ZoomInfo] = [:]
    /// A change of the exposure or of the format looks like a new scene to the camera: until then it is none.
    private var sceneHoldsUntil: CFTimeInterval = 0
    private var isSuspended = false
    /// A screen that does not show the cameras is open: they stay off, also when the app comes back.
    private var isHeld = false
    private var stoppedForHeat = false
    private var restarts = RestartBudget()
    private var storageCheck = Date.distantPast
    /// Asked for ahead of time: the system can take long to answer, which must not delay a recording.
    private var freeBytes: Int64?
    private var startAsked: CFTimeInterval?
    private var settingsObserver: NSObjectProtocol?
    private let faces: FaceTracking
    private var isFollowingFace = false

    init(
        source: FrameSource,
        queue: DispatchQueue,
        compositor: Compositor? = try? Compositor(),
        library: Library = .shared,
        store: SettingsStore = .shared,
        faceDetector: FaceDetecting = VisionFaceDetector(),
        location: LocationProvider? = nil,
        drainTimeout: TimeInterval = 1.5
    ) {
        self.source = source
        self.location = location
        self.drainTimeout = drainTimeout
        self.queue = queue
        self.compositor = compositor
        self.library = library
        self.store = store
        faces = FaceTracking(detector: faceDetector, queue: queue)
        settings = store.settings
        var initial = store.layout ?? .preset(store.settings.defaultLayout)
        if store.layout == nil {
            initial.setFollowsFace(store.settings.followFace)
        }
        initial.setPiPStyle(store.settings.pipStyle)
        sharedLayout = initial
        source.sink = self
        faces.onSample = { [weak self] sample, camera in
            // While a stop waits for its last frames the preview is still searched: that is no part of the files.
            guard let self, stopping?.drain.includes(sample.time) != false else { return }
            recorder?.record(sample, of: camera)
        }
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
        glideTimer?.cancel()
        if let settingsObserver {
            NotificationCenter.default.removeObserver(settingsObserver)
        }
    }

    // MARK: Shared with the main thread

    var layout: LayoutState {
        get { lock.withLock { sharedLayout } }
        set { lock.withLock { sharedLayout = newValue } }
    }

    /// With `LayoutState.following` it gives the section of a picture that follows a face as it is on the screen.
    var faceAim: FaceAim? {
        lock.withLock { sharedFaceAim }
    }

    var exposure: ExposureControl {
        lock.withLock { sharedExposure }
    }

    func updateExposure(_ change: (inout ExposureControl) -> Void) {
        let changed = lock.withLock {
            let old = sharedExposure
            change(&sharedExposure)
            return sharedExposure != old
        }
        if changed {
            queue.async {
                self.applyExposure()
                self.followLock()
            }
        }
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
            self.unpairable = CapabilityCache.loadUnpairable()
            if let cached = CapabilityCache.load() {
                self.table = cached
            } else {
                guard self.recorder == nil else { return }
                self.table = CapabilityTable()
                // A lens that had no format is asked again.
                self.refusedLenses = []
                self.refusedHome = nil
                self.source.forgetFormats()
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
        table.replaceDual(source.sameTable(camera: settings.sameCamera), second: .same)
    }

    /// The probe changes formats on the session: no frames and no recording until it is done. Every pair of
    /// cameras is measured the first time it is wanted.
    private func probe(_ second: SecondSource, then next: @escaping @Sendable () -> Void) {
        isConfiguring = true
        endLensChange()
        camerasStopped = true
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

    /// `completion` runs once a running recording and a photo that was taken are finished and saved, so the caller
    /// can hold a background task.
    func suspend(completion: (@Sendable () -> Void)? = nil) {
        queue.async {
            self.isSuspended = true
            self.startPending = false
            self.deferredStart = false
            self.startPrepared = false
            // A photo that is not there by now is not coming. Before `completion` is registered, which waits for it.
            if let photo = self.takePending() {
                self.writeFallback(of: photo, why: "the app was left before the photo was there")
            }
            self.publish { $0.isStarting = false }
            self.finishRecording(reason: .interrupted, then: completion)
            self.stopCameras()
        }
    }

    /// The app may be left. Nothing can be rendered once it is, so every photo that is not saved yet gets a fallback
    /// now, made of the video pictures of its press. Changes nothing else. The group is empty once all are made.
    @discardableResult
    func prepareToLeave() -> DispatchGroup {
        makingFallbacks.enter()
        queue.async {
            for photo in self.unsaved where !photo.hasFallback {
                self.makeFallback(of: photo)
            }
            self.makingFallbacks.leave()
        }
        return makingFallbacks
    }

    func resume() {
        queue.async { self.resumeNow() }
    }

    private func resumeNow() {
        guard isSuspended, !isHeld, !stoppedForHeat else { return }
        isSuspended = false
        updateExposure { $0.clearSpot() }
        restarts = RestartBudget()
        if let info = zoomInfos[.back], !info.isShownTwice {
            // A recording that the pause ended left its lens behind: the zoom picks one again.
            wantedLens = zoomControl.zoom(for: info, maySwitch: true).lens
        }
        configure()
    }

    /// Switches the cameras off while a screen covers them. Not during a recording.
    func hold() {
        queue.async {
            guard !self.isHeld, self.recorder == nil, !self.startPending else { return }
            self.isHeld = true
            self.stopForHold()
        }
    }

    /// A photo that is still being taken comes first.
    private func stopForHold() {
        guard isHeld else { return }
        if photoPending {
            queue.asyncAfter(deadline: .now() + 0.3) { self.stopForHold() }
            return
        }
        isSuspended = true
        startPrepared = false
        stopCameras()
    }

    private func stopCameras() {
        camerasStopped = true
        endLensChange()
        source.stop(completion: nil)
    }

    func release() {
        queue.async {
            guard self.isHeld else { return }
            self.isHeld = false
            self.resumeNow()
        }
    }

    private func settingsChanged() {
        queue.async {
            let old = self.settings
            self.settings = self.store.settings
            let new = self.settings
            let layoutChanged = new.defaultLayout != old.defaultLayout || new.secondSource != old.secondSource
            let followChanged = new.followFace != old.followFace
            if layoutChanged || followChanged || new.pipStyle != old.pipStyle, self.mode == .dual {
                var layout = self.layout
                if new.defaultLayout != old.defaultLayout {
                    layout.apply(new.defaultLayout, canvasAspect: self.canvas.aspect)
                }
                if followChanged || new.defaultLayout != old.defaultLayout {
                    layout.setFollowsFace(new.followFace)
                }
                if new.secondSource != old.secondSource {
                    // A section chosen for one camera means nothing on another one.
                    layout.resetCrops()
                }
                layout.setPiPStyle(new.pipStyle)
                self.layout = layout
                self.store.layout = layout.upright(self.canvas)
            }
            let captureChanged = new.mode != old.mode || new.dual != old.dual || new.single != old.single
                || new.singleCamera != old.singleCamera || new.lowPowerPreview != old.lowPowerPreview
                || new.photoResolution != old.photoResolution || new.sound != old.sound
                || new.stabilization != old.stabilization
                || (new.showsOneCameraTwice && new.sameCamera != old.sameCamera)
                || (self.mode == .dual && (new.saveMode != old.saveMode || layoutChanged))
            if new.singleCamera != old.singleCamera || new.sameCamera != old.sameCamera {
                // The rows of a single camera, shown once or twice, belong to that camera.
                self.refreshLocalRows()
                CapabilityCache.save(self.table)
                self.tableReady()
            }
            if captureChanged {
                // Another format can suit it.
                self.refusedHome = nil
            }
            if captureChanged, self.recorder == nil, !self.isSuspended {
                self.configure()
            }
        }
    }

    // MARK: Torch

    func setTorch(_ isOn: Bool) {
        queue.async {
            guard !self.isSuspended else { return }
            self.source.setTorch(isOn)
        }
    }

    // MARK: Zoom

    var zoomControl: ZoomControl {
        lock.withLock { sharedZoom }
    }

    /// Zooms the picture of a slot as far as its camera goes. `settles` lets the back camera change its lens for it:
    /// with a tap and when a pinch ends, never with each movement of the fingers.
    func setZoom(_ factor: Double, of slot: CameraPosition, settles: Bool, ramps: Bool = false) {
        let snapshot = snapshot
        guard let info = snapshot.zoom[slot], !info.isShownTwice else { return }
        let maySwitch = !snapshot.isRecording && !snapshot.isStarting
        let ratio = lock.withLock {
            let before = sharedZoom.zoom(for: info, maySwitch: false).deviceFactor
            sharedZoom.set(factor, info: info, maySwitch: maySwitch)
            return sharedZoom.zoom(for: info, maySwitch: false).deviceFactor / before
        }
        // A tapped place moves with the picture around it.
        updateExposure { $0.zoomed(slot, by: ratio) }
        queue.async {
            // The drawn zoom turns to the new factor at once, also while no camera delivers.
            if self.glide != nil {
                self.redraw()
            }
            if settles, slot == .back, self.settleLens() { return }
            self.applyZoom(ramps: ramps)
        }
    }

    /// Changes to the camera the zoom of the back picture asks for, unless a recording runs or is about to. True when
    /// the session changes for it.
    private func settleLens() -> Bool {
        guard let info = zoomInfos[.back], !info.isShownTwice else { return false }
        let zoom = zoomControl.zoom(for: info, maySwitch: true)
        let lens = zoom.lens
        guard zoom.switches || homeCamera(for: lens, mode: mode, second: second) != nil else {
            // The camera that runs reaches it: what is configured next is to be chosen for this lens.
            wantedLens = lens
            return false
        }
        guard recorder == nil, !startPending, !startPrepared, !isSuspended else {
            normalizeZoom()
            publish()
            return false
        }
        if photoViaOutputs {
            // The outputs that take the photo must not be torn down under it.
            queue.asyncAfter(deadline: .now() + 0.3) {
                if !self.settleLens() {
                    self.applyZoom()
                    self.leaveFullFormat()
                }
            }
            return true
        }
        wantedLens = lens
        configure()
        return true
    }

    /// The back camera to exchange the running one for although that reaches `lens`, see `BackCamera.home`. Not while
    /// something is captured, nor under a tapped place or a lock, which would end with the camera.
    private func homeCamera(for lens: Lens, mode: CaptureMode, second: SecondSource) -> BackCamera? {
        guard lens == .wide, recorder == nil, !shotNeedsFullFormat, !camerasStopped,
              exposure.spot?.camera != .back, !exposure.isLocked(.back),
              let info = zoomInfos[.back], !info.isShownTwice
        else { return nil }
        let home = BackCamera.home(
            source.virtualCameras(mode: mode, second: second),
            at: zoomControl.zoom(for: info, maySwitch: true).factor,
            without: mode == .dual ? second.lens : nil,
            running: backCamera
        )
        guard let home, home != refusedHome, refusedLenses.isDisjoint(with: home.lenses) else { return nil }
        return home
    }

    /// What a camera is set to never says more than what it can show on the lens that runs.
    private func normalizeZoom() {
        lock.withLock {
            for info in zoomInfos.values where !info.isShownTwice {
                sharedZoom.set(sharedZoom.zoom(for: info, maySwitch: false).factor, info: info, maySwitch: false)
            }
        }
    }

    private func applyZoom(ramps: Bool = false) {
        source.setZoom(shownZoom(), ramps: ramps)
    }

    /// What each picture shows relative to the wide lens. One camera shown twice is not zoomed, its picture is cropped.
    private func shownZoom() -> [CameraPosition: Double] {
        let control = zoomControl
        return zoomInfos.mapValues { $0.isShownTwice ? 1 : control.zoom(for: $0, maySwitch: false).factor }
    }

    private func lensOptions(for slot: CameraPosition, mode: CaptureMode, second: SecondSource) -> [LensOption] {
        let options = source.lensOptions(for: slot, mode: mode, second: second)
        return slot == .back ? options.filter { !refusedLenses.contains($0.lens) } : options
    }

    private func zoomInfo(
        for slot: CameraPosition,
        mode: CaptureMode,
        second: SecondSource,
        shownTwice: CameraPosition?,
        lens: Lens
    ) -> ZoomInfo {
        if let shownTwice {
            // A zoom of the one camera would change both pictures: the large one is cropped instead.
            return ZoomInfo(
                camera: ZoomedCamera(slot: shownTwice, second: .same),
                lenses: [LensOption(lens: .wide, zoom: 1 ... LayoutLimits.maxCropZoom)],
                isShownTwice: true
            )
        }
        let other = mode == .dual ? second : .front
        return ZoomInfo(
            camera: ZoomedCamera(slot: slot, second: other),
            lenses: lensOptions(for: slot, mode: mode, second: second),
            running: slot == .back ? lens : other.lens ?? .wide,
            isFront: slot == .front && other == .front
        )
    }

    // MARK: Exposure

    private func applyExposure() {
        sceneHoldsUntil = CACurrentMediaTime() + 1
        source.setExposures(exposure.cameras(shownTwice: shownTwice != nil))
    }

    private var locksVirtualCamera: Bool {
        backCamera.isVirtual && exposure.isLocked(.back)
    }

    /// Switches to the full format when a lock on a virtual camera starts and back when it ends, see `configure`.
    private func followLock() {
        // Not under the outputs that take a photo.
        guard !isConfiguring, !photoViaOutputs else { return }
        if locksVirtualCamera {
            holdsForLock = true
            if runningPreview {
                configure()
            }
        } else if holdsForLock {
            holdsForLock = false
            restorePreview()
        }
    }

    /// Like the system camera: a tapped place holds until the scene changes, a locked one and the dial stay.
    private func sceneChanged() {
        guard exposure.spot?.isLocked == false, !isConfiguring, CACurrentMediaTime() > sceneHoldsUntil
        else { return }
        Diagnostics.shared.log("exposure", "the scene changed")
        updateExposure { $0.sceneChanged() }
        publish()
    }

    // MARK: Configuration

    private var driver: CameraPosition {
        shownTwice ?? (mode == .dual ? .back : settings.singleCamera)
    }

    private var hasTwoCameras: Bool {
        mode == .dual && shownTwice == nil
    }

    /// The front camera is mirrored when the settings ask for it: as the second picture, or as both.
    private var mirrorFront: Bool {
        settings.mirrorFront && (second.isMirrored || shownTwice == .front)
    }

    private var mirrorBack: Bool {
        settings.mirrorFront && shownTwice == .front
    }

    private func configure(then completion: (@Sendable () -> Void)? = nil) {
        guard !isSuspended else {
            completion?()
            return
        }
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
        // One camera shown twice is captured like single mode: that camera alone.
        let shownTwice: CameraPosition? = second == .same ? settings.sameCamera : nil
        let captureMode: CaptureMode = shownTwice == nil ? mode : .single
        let camera: CameraPosition = shownTwice ?? settings.singleCamera
        let hasMainBack = shownTwice == nil && (mode == .dual || camera == .back)
        let canRunWanted = hasMainBack
            && lensOptions(for: .back, mode: mode, second: second).contains { $0.lens == wantedLens }
        let lens = canRunWanted ? wantedLens : .wide
        if hasMainBack {
            wantedLens = lens
        }
        let front = shownTwice == nil ? source.secondFormats(second) : source.formats(for: .front)
        let ceiling = ceiling
        let frontLayout: LayoutPreset? = settings.saveMode == .composited ? settings.defaultLayout : nil
        let fallback = CaptureSettings(dynamicRange: wanted.dynamicRange)
        let cameras = CameraSet(
            mode: mode,
            second: second,
            shownTwice: shownTwice,
            single: mode == .single ? camera : nil
        )
        // The outputs that take a photo must not be torn down under it.
        let home = hasMainBack && cameras == cameraSet && !photoViaOutputs
            ? homeCamera(for: lens, mode: mode, second: second)
            : nil
        // Another back camera has to run for a lens the one in the session does not reach.
        let needsOtherBack = hasMainBack && (!backCamera.lenses.contains(lens) || home != nil)
        // A tapped place of the back camera ends with that camera: only a lock that stays counts.
        holdsForLock = cameras == cameraSet && !needsOtherBack && exposure.isLocked(.back)
        let lighter = settings.lowPowerPreview && recorder == nil && !shotNeedsFullFormat
        func candidates(of device: BackCamera) -> CameraCandidates {
            let back = source.formats(of: device)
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
            let full = plan(wanted, ceiling) + plan(fallback, ceiling) + plan(fallback, .none)
            let idlePlan: (@Sendable (Candidate) -> [Candidate])? = if settings.lowPowerPreview {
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
            // A virtual camera cannot take a lock along to another format: it runs the full one while the lock holds.
            let runsIdlePlan = lighter && !(device.isVirtual && holdsForLock)
            return CameraCandidates(
                camera: device,
                plan: full,
                previewPlan: runsIdlePlan ? idlePlan : nil,
                idlePlan: idlePlan
            )
        }
        let single = candidates(of: BackCamera(lens))
        let virtual = hasMainBack
            ? BackCamera.offered(
                source.virtualCameras(mode: captureMode, second: second),
                for: lens,
                without: mode == .dual ? second.lens : nil,
                running: home ?? backCamera
            ).map(candidates)
            : []
        let lenses = Set(virtual.flatMap(\.camera.lenses)).map { ($0, candidates(of: BackCamera($0))) }
        var request = SourceRequest(
            mode: captureMode,
            singleCamera: camera,
            second: second,
            plan: single.plan,
            previewPlan: single.previewPlan,
            idlePlan: single.idlePlan,
            photoPixelLimit: settings.photoResolution.pixelLimit,
            sound: SoundPlan(setting: settings.sound, mode: mode, second: second, hasSidePorts: true).source,
            lens: lens,
            virtual: virtual,
            lenses: Dictionary(uniqueKeysWithValues: lenses),
            stabilization: settings.stabilization,
            unpairable: unpairable
        )
        let slots: [CameraPosition] = mode == .dual ? [.back, .front] : [camera]
        let runningVirtual = cameras == cameraSet && !needsOtherBack ? zoomInfos[.back]?.virtual : nil
        zoomInfos = Dictionary(uniqueKeysWithValues: slots.map { slot in
            (slot, zoomInfo(for: slot, mode: mode, second: second, shownTwice: shownTwice, lens: lens))
        })
        zoomInfos[.back]?.virtual = runningVirtual
        var changesLens = false
        if cameras != cameraSet {
            // The tapped place and the faces belong to the cameras before: the new ones must not start with them.
            cameraSet = cameras
            faces.reset()
            lock.withLock { sharedFaceAim = nil }
            updateExposure { $0.clearSpot() }
            source.setExposures(exposure.cameras(shownTwice: shownTwice != nil))
            normalizeZoom()
        } else if needsOtherBack {
            // Another back camera leaves the front one as it was.
            changesLens = !camerasStopped && active != nil
            if changesLens {
                passOverNewCamera()
            } else {
                forgetBackFaces()
            }
            updateExposure { control in
                if control.spot?.camera == .back {
                    control.clearSpot()
                }
            }
            source.setExposures(exposure.cameras(shownTwice: shownTwice != nil))
            normalizeZoom()
        } else if isChangingLens {
            // The new camera of a change on its way has yet to deliver: the change goes on.
            changesLens = !camerasStopped && active != nil
        }
        request.zoom = shownZoom()
        // With another lens the source zooms from one camera to the other, which `request` tells it where to.
        if !changesLens {
            applyZoom()
        }
        let previousCamera = backCamera
        runningLens = lens
        if !changesLens {
            endLensChange()
        }
        isChangingLens = changesLens
        if !changesLens {
            latest = [:]
        }
        let began = CACurrentMediaTime()
        source.apply(request) { applied in
            if applied == nil, lens != .wide {
                // The lens has no format for these settings: the wide one instead.
                Diagnostics.shared.log("zoom", "no usable format for \(lens.rawValue)")
                self.refusedLenses.insert(lens)
                self.wantedLens = .wide
                self.isConfiguring = false
                self.configure(then: completion)
                return
            }
            let entry: CapabilityEntry? = applied.map { value in
                var copy = value.target
                copy.mode = mode
                copy.second = second
                return copy
            }
            let running = applied?.running
            self.isConfiguring = false
            self.camerasStopped = applied == nil || self.isSuspended
            if applied == nil {
                self.endLensChange()
            }
            self.backCamera = applied?.back ?? .wide
            if let home, self.backCamera != home {
                self.refusedHome = home
            }
            self.mode = mode
            self.second = second
            self.shownTwice = shownTwice
            self.active = entry
            self.runningPreview = running.map { $0.rung != entry?.rung } ?? false
            self.cappedRate = nil
            self.appliedCeiling = ceiling
            self.stabilized = applied?.stabilized ?? []
            self.runningRate = running?.rung.frameRate ?? 30
            self.pairing = FramePairing(tolerance: 0.5 / Double(self.runningRate))
            self.delays = ArrivalDelays()
            Diagnostics.shared.set(stabilized: self.settings.stabilization ? self.stabilized : nil)
            self.applyExposure()
            if let applied, hasMainBack {
                self.zoomInfos[.back]?.virtual = applied.back.isVirtual
                    ? applied.zoomLimits[.back].map {
                        VirtualZoom(lenses: applied.back.lenses, factor: applied.backFactor, zoom: $0)
                    }
                    : nil
            }
            for (slot, limits) in applied?.zoomLimits ?? [:] {
                guard let info = self.zoomInfos[slot], !info.isShownTwice, slot != .back || info.virtual == nil,
                      let index = info.lenses.firstIndex(where: { $0.lens == info.running })
                else { continue }
                self.zoomInfos[slot]?.lenses[index].zoom = limits
            }
            self.applyZoom()
            self.orientation = self.normalized(self.source.orientation)
            Diagnostics.shared.set(active: entry)
            // A change of the camera that was known has its line from the source.
            let saidAlready = self.backCamera != previousCamera && applied?.wasKnown == true
            if entry == nil {
                Diagnostics.shared.log("format", "no usable format for \(mode.rawValue)")
            } else if let entry, !saidAlready {
                let cost = entry.hardwareCost.map { String(format: "%.2f", $0) } ?? "-"
                let preview = self.runningPreview ? " preview \(running?.rung.label ?? "-")" : ""
                let way = applied?.wasKnown == true ? "known" : "measured"
                let took = CaptureEngine.seconds(since: began)
                Diagnostics.shared.log(
                    "format",
                    "\(mode.rawValue) \(entry.rung.label) \(entry.range.rawValue) cost \(cost)\(preview) "
                        + "\(way) in \(took)"
                )
            }
            self.applyCanvas()
            self.refreshFreeBytes()
            if mode == .single {
                self.layout = .single(self.settings.singleCamera)
            } else if self.layout.isSingle {
                var restored = self.store.layout?.upright(self.canvas) ?? .preset(
                    self.settings.defaultLayout,
                    canvasAspect: self.canvas.aspect
                )
                if self.store.layout == nil {
                    restored.setFollowsFace(self.settings.followFace)
                }
                restored.setPiPStyle(self.settings.pipStyle)
                self.layout = restored
            }
            if mode == .dual, shownTwice == nil {
                // The cameras zoom the large pictures: a crop zoom stored for one must not stay on top.
                var cleared = self.layout
                cleared.resetLargeCropZooms()
                if cleared != self.layout {
                    self.layout = cleared
                    self.store.layout = cleared.upright(self.canvas)
                }
            }
            let offLadder = entry.map { !wanted.rungs().contains($0.rung) } ?? false
            let fellBack = offLadder || entry.map { $0.range != wanted.dynamicRange } ?? false
            if offLadder, ceiling == .none, lens == .wide {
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
            let zoomInfos = self.zoomInfos
            let unavailable = self.settings.stabilization && entry != nil && self.stabilized.isEmpty
            let availabilityChanged = unavailable != self.snapshot.stabilizationUnavailable
            self.publish(notice: entry == nil ? .noFormat : nil) {
                $0.isReady = entry != nil
                $0.zoom = zoomInfos
                $0.mode = mode
                $0.second = second
                $0.shownTwice = shownTwice
                $0.active = entry
                $0.previewRung = previewRung
                $0.fellBack = fellBack
                $0.canvas = snapshotCanvas
                $0.orientation = orientation
                $0.stabilizationUnavailable = unavailable
            }
            if availabilityChanged {
                self.announceStabilization()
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
            self.followLock()
            // A lens tapped while this went on may have counted on a virtual camera that does not run any more.
            if let info = self.zoomInfos[.back], !info.covered.contains(self.wantedLens) {
                _ = self.settleLens()
            }
            self.takeWaitingPhoto()
        }
    }

    /// What was found in the picture of one back lens says nothing about another.
    private func forgetBackFaces() {
        faces.reset(.back)
        if faceCamera(of: layout) == .back {
            lock.withLock { sharedFaceAim = nil }
        }
    }

    /// Ends a change of the lens, also one that got no picture, and what is drawn over it.
    private func endLensChange() {
        endGlide()
        guard isChangingLens else { return }
        lensChanged()
    }

    /// The back picture that stood in for the new lens, and its face, are from the one before. The new picture can
    /// still be held back for its pair.
    private func lensChanged() {
        isChangingLens = false
        passesOver = false
        latest[driver] = nil
        forgetBackFaces()
    }

    /// While nothing records the camera runs a lighter format; a recording, a photo or a lock on a virtual camera
    /// needs the full one.
    private var holdsFullFormat: Bool {
        shotNeedsFullFormat || locksVirtualCamera
    }

    private var shotNeedsFullFormat: Bool {
        startPending || startPrepared || (photoPending && !photoViaOutputs && !photoWaits)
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
        let goesHome = !photoViaOutputs && homeCamera(for: wantedLens, mode: mode, second: second) != nil
        if wantsPreviewRestored || goesHome {
            configure()
        }
    }

    /// One camera shown twice turns both pictures alike. Every other second picture except the front camera comes
    /// from a back-facing sensor: it turns like the back camera.
    private func normalized(_ orientation: SourceOrientation) -> SourceOrientation {
        var orientation = orientation
        if let shownTwice {
            let turns = orientation.turns(for: shownTwice)
            orientation.backTurns = turns
            orientation.frontTurns = turns
        } else if second != .front {
            orientation.frontTurns = orientation.backTurns
        }
        return orientation
    }

    private func applyCanvas() {
        guard let active else { return }
        let wasPortrait = canvas.isPortrait
        canvas = active.rung.resolution.canvas(portrait: orientation.portrait)
        if canvas.isPortrait != wasPortrait {
            // A wide picture on the upright phone becomes a tall one on the turned phone.
            lock.withLock { sharedLayout = sharedLayout.turned }
        }
        compositor?.configure(canvas: canvas, range: active.range)
    }

    // MARK: FrameSink

    func receive(_ frame: CameraFrame) {
        if isChangingLens {
            // The first back picture after the change ends it; what is drawn goes on until it has faded in.
            guard !isConfiguring, frame.camera == driver else {
                keepMoving(frame)
                return
            }
            keepLeftPicture()
            lensChanged()
        }
        guard !isConfiguring, active != nil else { return }
        let time = frame.time.seconds
        if reportsArrival {
            reportsArrival = false
            // Far off zero or negative: the frames are stamped by another clock than `source.now`.
            let age = String(format: "%.3f", source.now.seconds - time)
            Diagnostics.shared.log("record", "first frame arrived \(age) s after its capture")
        }
        if let recorder, !(recorder is CompositedRecorder), stopping?.drain.includes(time) != false {
            recorder.append(frame)
        }
        if frame.camera == driver, let loss = soundWatch?.see(at: time) {
            shareSound(loss)
        }
        // A stabilized camera delivers later than the other one: a picture shows both at the same instant.
        if hasTwoCameras, !stabilized.isEmpty {
            delays.add(frame.camera, captured: time, arrived: source.now.seconds)
            let pairs = pairing.add(frame, isMain: frame.camera == driver, at: time)
            // After a camera stalls, what waited for it comes all at once.
            if pairs.count > 2, recorder is CompositedRecorder {
                Diagnostics.shared.log("record", "\(pairs.count) pictures at once")
            }
            for (index, pair) in pairs.enumerated() {
                if recorder != nil, pair.isApart, stopping?.drain.includes(pair.main.time.seconds) != false {
                    picturesApart += 1
                }
                let frames = [pair.main, pair.other].compactMap(\.self)
                show(frames, together: pairs.count > 1, isNewest: index == pairs.count - 1)
            }
        } else {
            show([frame])
        }
        if stopping?.drain.add(frame.camera, at: time) == true {
            finishRecording(reason: stopping?.reason)
        }
        dropUnpairedStabilization()
    }

    /// While the back camera is exchanged its last picture stays, and the front camera draws the screen once the back
    /// one is quiet.
    private func keepMoving(_ frame: CameraFrame) {
        guard !isSuspended, active != nil else { return }
        let now = CACurrentMediaTime()
        if frame.camera == driver {
            if passesOver { return }
            if newCameraDue {
                keepLeftPicture()
            } else if leftPicture == nil {
                // No more than this: the drawn zoom would wait as long before it moves. A picture that takes longer is
                // only enlarged more.
                backLatency = min(max(source.now.seconds - frame.time.seconds, 0), 0.05)
            }
            driverSeen = now
        }
        latest[frame.camera] = frame
        if frame.camera != driver, now - driverSeen < 2.5 / Double(cappedRate ?? runningRate) { return }
        guard latest[driver] != nil else { return }
        render(at: frame.time, together: false, isNewest: true)
    }

    /// The pairing bridges a few frames only. Cameras further apart run without stabilization, which is remembered
    /// like the formats. A recording keeps what it has: the session changes once nothing records.
    private func dropUnpairedStabilization() {
        guard hasTwoCameras, !stabilized.isEmpty, !isConfiguring, let active else { return }
        // The preview is judged for the format a recording uses, which can have twice the frames in the same time.
        let running = cappedRate ?? runningRate
        let recording = cappedRate ?? active.rung.frameRate
        guard let frames = delays.framesApart(running: running, recording: recording), !pairing.bridges(frames)
        else { return }
        if unpairable.insert(second, camera: backCamera, at: recording) {
            CapabilityCache.save(unpairable: unpairable)
            publish { $0.stabilizationUnavailable = true }
            announceStabilization()
            Diagnostics.shared.log(
                "stabilization",
                "off with \(backCamera.name) and \(second.rawValue) from \(recording) fps, "
                    + "\(frames) frames apart, arrival delay \(arrivalDelays)"
            )
        }
        // Not while the last recording is still being written: the session changes once after it, together with a
        // lens the zoom asks for by then.
        if recorder == nil, !photoPending, !snapshot.isRecording {
            configure()
        }
    }

    private func announceStabilization() {
        Task { @MainActor in
            NotificationCenter.default.post(name: CaptureEngine.stabilizationDidChange, object: nil)
        }
    }

    private var arrivalDelays: String {
        CameraPosition.allCases.map { camera in
            let delay = delays.delay(of: camera).map { String(format: "%.0f ms", $0 * 1000) } ?? "-"
            return "\(camera.rawValue) \(delay)"
        }.joined(separator: ", ")
    }

    /// The frames of one instant. The preview and the composited file follow the driver. `together` for one of
    /// several instants that come at once: all are recorded, only the newest is worth a preview.
    private func show(_ frames: [CameraFrame], together: Bool = false, isNewest: Bool = true) {
        guard !isConfiguring, active != nil else { return }
        for frame in frames {
            latest[frame.camera] = frame
            if shownTwice == frame.camera {
                let other = frame.camera.other
                latest[other] = CameraFrame(camera: other, buffer: frame.buffer, time: frame.time)
            }
        }
        if photoPending {
            takePhotoWhenReady()
            guard !isConfiguring else { return }
        }
        guard let main = frames.first(where: { $0.camera == driver }) else { return }
        render(at: main.time, together: together, isNewest: isNewest)
        if let failure = recorder?.failure {
            Diagnostics.shared.log("record", "writer failed: \(failure)")
            finishRecording(reason: .failed(failure))
        }
        checkStorage()
    }

    func receive(_ audio: AudioSample) {
        if audio.side != nil {
            soundWatch?.hear()
        }
        let time = CMSampleBufferGetPresentationTimeStamp(audio.buffer).seconds
        guard stopping?.drain.includes(time) != false else { return }
        recorder?.append(audio)
    }

    /// The rest of the recording gets the sound from all around: both files the same, a composited one once.
    private func shareSound(_ loss: SoundWatch.Loss) {
        Diagnostics.shared.log("sound", "front and back lost, \(loss.rawValue): all around from here on")
        source.setAudio(.everything)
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
            source.setTorch(false)
            if recorder == nil {
                publish(notice: .interrupted)
            } else {
                finishRecording(reason: .interrupted)
            }
        case .resumed:
            Diagnostics.shared.log("session", "interruption ended")
        case let .failed(message):
            Diagnostics.shared.log("session", "runtime error: \(message)")
            camerasStopped = true
            endLensChange()
            // A runtime error leaves the session stopped: bring it back, but not in a loop. A restart that
            // works needs no message.
            let restarting = !isSuspended && restarts.take(at: CACurrentMediaTime())
            if recorder != nil {
                finishRecording(reason: .failed(message))
            } else if !restarting {
                publish(notice: .failed(message))
            }
            if restarting {
                configure()
            } else {
                // No light behind a dead picture.
                source.setTorch(false)
            }
        case let .thermal(level):
            thermalChanged(level)
        case .sceneChanged:
            sceneChanged()
        case let .torch(state):
            publish { $0.torch = state }
        case .externalMicrophone:
            if let loss = soundWatch?.meetExternalMicrophone() {
                shareSound(loss)
            }
        case let .lensLeaving(leaving):
            lensLeaving(leaving)
        case let .lensSeen(zoom, time):
            // One the camera before would have sent belongs to no movement.
            if let leaving = glide?.leaving, time >= leaving.began, leftPicture == nil {
                glide?.saw(zoom, at: time)
            }
        case .lensArrived:
            newCameraDue = true
        }
    }

    private func thermalChanged(_ level: ThermalLevel) {
        guard level != thermal else { return }
        thermal = level
        Diagnostics.shared.log("thermal", "system pressure \(level)")
        let action = ThermalGovernor.action(for: level)
        if stoppedForHeat, action != .finalizeAndStop {
            stoppedForHeat = false
            resumeNow()
        }
        // Measured from the format the settings ask for, not from the already lowered one: a phone that goes
        // hot, warm and hot again must not lose another step each time.
        let wanted = table.resolve(settings.capture(for: mode), mode: mode, second: second)?.entry.rung
        if let rung = wanted ?? active?.rung {
            ceiling = ThermalGovernor.ceiling(for: level, active: rung)
        }
        let lowered = action != .finalizeAndStop && adjustFrameRate(for: level)
        switch action {
        case .none:
            ceiling = .none
            publish { $0.thermal = level }
        case .warn:
            publish(notice: lowered ? .thermalFrameRateLowered : .thermalWarning) { $0.thermal = level }
        case .stepDown:
            publish(notice: lowered ? .thermalFrameRateLowered : .thermalStepDown) { $0.thermal = level }
        case .finalizeAndStop:
            let wasRecording = recorder != nil
            publish(notice: wasRecording ? nil : .thermalShutdown) {
                $0.thermal = level
                $0.isReady = false
            }
            finishRecording(reason: .thermal)
            // The app is in front: a photo that is still to be taken is taken now.
            if let photo = takePending() {
                takePhoto(photo, from: pictures(of: photo))
            }
            stopCameras()
            isSuspended = true
            stoppedForHeat = true
        }
        // A lock on a virtual camera does not get through another format: that one is not to wait for a recording.
        let changesNow = action == .stepDown || locksVirtualCamera && !startPending
        if changesNow, recorder == nil, ceiling != appliedCeiling {
            configure()
        }
    }

    /// A hot recording sheds load by lowering the frame rate on the running session; the writers follow the
    /// timestamps of the frames, so nothing else changes. The normal rate returns when nothing records and the
    /// heat is gone. True when the rate was lowered now.
    @discardableResult
    private func adjustFrameRate(for level: ThermalLevel) -> Bool {
        guard let pair = active?.pair else { return false }
        if recorder != nil {
            let formats = [pair.back, pair.front].compactMap(\.self)
            let rate = ThermalGovernor
                .recordingFrameRate(for: level, current: cappedRate ?? pair.frameRate) { candidate in
                    formats.allSatisfy { $0.supports(frameRate: candidate) }
                }
            guard let rate else { return false }
            capFrameRate(rate)
            Diagnostics.shared.log("thermal", "recording frame rate lowered to \(rate) at \(level)")
            return true
        }
        if cappedRate != nil, ThermalGovernor.mayRestoreFrameRate(isRecording: false, level: level) {
            capFrameRate(nil)
            Diagnostics.shared.log("thermal", "frame rate back to \(pair.frameRate)")
        }
        return false
    }

    private func capFrameRate(_ rate: Int?) {
        cappedRate = rate
        source.capFrameRate(rate)
        // Delays measured at one rate say nothing about another.
        delays = ArrivalDelays()
    }

    // MARK: Lens glide

    /// The zoom drawn over the preview during a change of the lens, as shown. Tests read it and the two below through
    /// the queue.
    var drawnZoom: Double? {
        guard let glide else { return nil }
        let time = glideTime
        guard !glide.hasArrived,
              let standing = leftPicture?.frame ?? latest[driver]
        else { return glide.zoom(at: time) }
        return glide.zoom(at: time, ofPictureAt: standing.time.seconds)
    }

    var isDrawing: Bool {
        glideTimer != nil
    }

    var drawnLeave: LensLeave? {
        glide?.leaving
    }

    /// Now on the clock of the pictures, less what the back ones took to arrive.
    private var glideTime: Double {
        source.now.seconds - backLatency
    }

    /// What the back picture is to show once all changes of its lens are through.
    private var wantedBackZoom: Double? {
        zoomInfos[.back].map { zoomControl.zoom(for: $0, maySwitch: recorder == nil).factor }
    }

    private func lensLeaving(_ leaving: LensLeave) {
        newCameraDue = false
        // A camera that has shown no picture yet leaves: the drawn zoom goes on as it is.
        guard isChangingLens, glide == nil || leftPicture != nil, let target = wantedBackZoom else { return }
        leftPicture = nil
        glide = LensGlide(
            leaving: leaving,
            to: target,
            enlarged: glide?.newScale(at: glideTime) ?? 1,
            pause: exchangePause
        )
        startDrawing()
    }

    /// The standing picture of the camera that left goes under the new one's, which fades in over it.
    private func keepLeftPicture() {
        newCameraDue = false
        guard glide != nil, leftPicture == nil else { return }
        // Nothing fades while something records.
        guard recorder == nil, let standing = latest[driver] else {
            endGlide()
            return
        }
        let section = resolved(layout).panes.first { $0.camera == driver && $0.followsFace == true }
        leftPicture = LeftPicture(frame: standing, section: section)
    }

    /// Another exchange starts before the camera of the running one has shown much: the drawn zoom goes on over the
    /// picture that stands.
    private func passOverNewCamera() {
        guard var glide else { return }
        if let leftPicture {
            let time = glideTime
            guard glide.opacity(at: time) < 0.5 else { return }
            latest[driver] = leftPicture.frame
            self.leftPicture = nil
            glide.awaitAnother(at: time)
            self.glide = glide
        }
        passesOver = true
    }

    /// What the preview draws of the back camera while that is exchanged; also moves the glide on.
    private func drawnPictures() -> [CameraPosition: DrawnPicture] {
        guard var glide else { return [:] }
        let time = glideTime
        if let target = wantedBackZoom {
            glide.turn(to: target, at: time)
        }
        var picture = DrawnPicture()
        if let leftPicture {
            let captured = leftPicture.frame.time.seconds
            if latest[driver] != nil, !glide.hasArrived {
                glide.arrive(at: time, over: captured)
                exchangePause = glide.pause ?? exchangePause
            }
            picture.zoom = glide.newScale(at: time)
            picture.opacity = glide.opacity(at: time)
            picture.under = DrawnPicture.Under(
                buffer: leftPicture.frame.buffer,
                zoom: glide.scale(at: time, ofPictureAt: captured),
                section: leftPicture.section
            )
        } else if let standing = latest[driver] {
            picture.zoom = glide.scale(at: time, ofPictureAt: standing.time.seconds)
        }
        if glide.isOver(at: time) {
            endGlide()
            return [:]
        }
        self.glide = glide
        if glide.isMoving(at: time) {
            startDrawing()
        }
        return [driver: picture]
    }

    private func startDrawing() {
        guard glideTimer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 1.0 / 60, repeating: 1.0 / 60, leeway: .milliseconds(2))
        timer.setEventHandler { [weak self] in self?.drawGlide() }
        timer.resume()
        glideTimer = timer
    }

    private func stopDrawing() {
        glideTimer?.cancel()
        glideTimer = nil
    }

    private func endGlide() {
        stopDrawing()
        glide = nil
        leftPicture = nil
        newCameraDue = false
        passesOver = false
    }

    /// One step of the movement between the pictures of the cameras. The timer ends once nothing moves by itself.
    private func drawGlide() {
        redraw()
        if glide?.isMoving(at: glideTime) != true {
            stopDrawing()
        }
    }

    /// The preview alone, of the pictures there are.
    private func redraw() {
        guard let compositor, !isSuspended, active != nil else { return }
        // A new picture that has shown and waits for its pair again leaves the screen as it is.
        if latest[driver] == nil, leftPicture == nil || glide?.hasArrived == true { return }
        let (layout, layer) = lock.withLock { (sharedLayout, previewLayer) }
        var request = renderRequest(layout)
        guard let layer else { return }
        request.preview = PreviewTarget(layer: layer, quarterTurns: orientation.displayTurns)
        compositor.render(request)
    }

    // MARK: Rendering

    private func renderRequest(_ layout: LayoutState) -> RenderRequest {
        var request = RenderRequest(layout: resolved(layout), buffers: latest.mapValues(\.buffer))
        request.mirrorFront = mirrorFront
        request.mirrorBack = mirrorBack
        request.turns = [.back: orientation.backTurns, .front: orientation.frontTurns]
        request.drawn = drawnPictures()
        return request
    }

    private func render(at time: CMTime, together: Bool, isNewest: Bool) {
        guard let compositor else { return }
        let (layout, layer) = lock.withLock { (sharedLayout, previewLayer) }
        follow(layout, at: time.seconds)
        var request = renderRequest(layout)
        if let layer, isNewest {
            request.preview = PreviewTarget(layer: layer, quarterTurns: orientation.displayTurns)
        }
        // After a stop only the preview goes on.
        let recording = stopping?.drain.includes(time.seconds) == false ? nil : recorder
        recording?.record(layout, at: time)
        if let composited = recording as? CompositedRecorder,
           let output = composited.outputBuffer(at: time, together: together)
        {
            request.output = output
            let box = Unchecked(output)
            let queue = queue
            let rendered = compositor.render(request) { succeeded in
                queue.async {
                    if succeeded {
                        composited.commit(box.value, at: time)
                    } else {
                        composited.discard()
                    }
                }
            }
            if !rendered {
                composited.discard()
            }
        } else {
            compositor.render(request)
        }
    }

    // MARK: Face

    /// Searches the picture the small one follows and moves its aim on. The layout itself only keeps the flag, so
    /// that following a face writes no layouts. What was found is kept while the flag is off: switched on again, the
    /// picture moves on as the replay of the recording will.
    private func follow(_ layout: LayoutState, at time: Double) {
        faces.advance(to: time)
        var aim: FaceAim?
        if let index = layout.followingPane, let key = faceCamera(of: layout) {
            let camera = layout.panes[index].camera
            // Right after a format switch the other camera can be first: the aim holds until this one's frame.
            if let frame = latest[camera] {
                faces.look(at: frame, as: key, turns: orientation.turns(for: camera), thermal: thermal)
            }
            aim = faces.aim(of: key, at: time)
        } else if isFollowingFace, !layout.followsFace {
            reportFaces()
        }
        isFollowingFace = layout.followsFace
        lock.withLock { sharedFaceAim = aim }
    }

    /// The camera whose faces the small picture follows; one camera shown twice counts as the first.
    private func faceCamera(of layout: LayoutState) -> CameraPosition? {
        layout.followingPane.map { shownTwice == nil ? layout.panes[$0].camera : .back }
    }

    /// The followed face as the only sample of a photo kept as two files, so that the editor takes the same one.
    private func faceTracks(forPhotoWith layout: LayoutState) -> FaceTracks? {
        guard let camera = faceCamera(of: layout), let face = faces.face(of: camera) else { return nil }
        return FaceTracks([camera: [FaceSample(time: 0, face: face)]], since: 0)
    }

    /// The same for photos from the photo outputs, which can show more than the video the face was found in. The
    /// place only counts for a photo of the same shape; otherwise the editor looks through the photo itself.
    private func faceTracks(forPhotoWith layout: LayoutState, from photos: [CameraPosition: Data]) -> FaceTracks? {
        guard let camera = faceCamera(of: layout), let tracks = faceTracks(forPhotoWith: layout) else { return nil }
        let photo = photos[camera].flatMap(PhotoComposer.uprightSize(of:))
        let video = uprightSize(of: camera)
        guard let photo, let video, FaceFollow.isSameShape(photo, video) else {
            let text = { (size: Canvas) -> String in "\(size.width)x\(size.height)" }
            let sizes = (photo.map(text) ?? "?", video.map(text) ?? "?")
            Diagnostics.shared.log("faces", "not stored with the photo: it is \(sizes.0), the video \(sizes.1)")
            return nil
        }
        return tracks
    }

    /// The size of the upright picture of `camera`, as its last frame or the one in `frames` has it.
    private func uprightSize(
        of camera: CameraPosition,
        from frames: [CameraPosition: CameraFrame]? = nil
    ) -> Canvas? {
        guard let frame = (frames ?? latest)[camera] else { return nil }
        let size = Canvas(width: CVPixelBufferGetWidth(frame.buffer), height: CVPixelBufferGetHeight(frame.buffer))
        return orientation.turns(for: camera) % 2 == 0 ? size : size.rotated
    }

    /// For tests that drive the frames by hand: returns once what the last search found counts.
    func waitForFaceSearch() {
        faces.waitForSearch()
        queue.sync {}
    }

    /// `layout` as it is drawn: with the section of the picture that follows a face.
    private func resolved(
        _ layout: LayoutState,
        from frames: [CameraPosition: CameraFrame]? = nil
    ) -> LayoutState {
        guard let index = layout.followingPane,
              let size = uprightSize(of: layout.panes[index].camera, from: frames)
        else {
            return layout
        }
        return layout.following(faceAim, canvasAspect: canvas.aspect, sourceAspect: size.aspect)
    }

    private func reportFaces() {
        if let report = faces.report() {
            Diagnostics.shared.log("faces", report)
        }
    }

    // MARK: Recording

    /// The self-timer runs: switches to the format of a recording now, so that it begins when the time is up.
    func prepareRecording() {
        queue.async {
            guard self.recorder == nil, !self.startPending, !self.isSuspended else { return }
            self.startPrepared = true
            if self.runningPreview, !self.isConfiguring {
                self.configure()
            }
        }
    }

    func cancelPreparedRecording() {
        queue.async {
            guard self.startPrepared else { return }
            self.startPrepared = false
            if self.isConfiguring {
                // The full format is still on its way: the lighter one follows it.
                self.needsConfigure = true
            } else {
                self.restorePreview()
            }
        }
    }

    func startRecording() {
        queue.async {
            self.startPrepared = false
            guard self.recorder == nil, !self.startPending else { return }
            self.startPending = true
            self.startAsked = CACurrentMediaTime()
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
        queue.async { self.stopWhenComplete(reason: nil) }
    }

    /// Stabilized frames arrive late: the recording goes on until those from before the stop are in, or it is
    /// clear that they will not come.
    private func stopWhenComplete(reason: StopReason?) {
        guard recorder != nil, !stabilized.isEmpty else {
            finishRecording(reason: reason)
            return
        }
        guard stopping == nil else { return }
        let cameras: Set<CameraPosition> = hasTwoCameras ? [.back, .front] : [driver]
        stopTicket += 1
        let ticket = stopTicket
        let drain = StopDrain(stop: source.now.seconds, cameras: cameras)
        stopping = PendingStop(drain: drain, reason: reason, ticket: ticket)
        // Sound from after the stop is dropped: that none counts must not rewire the session under the last frames.
        soundWatch = nil
        queue.asyncAfter(deadline: .now() + drainTimeout) {
            guard self.stopping?.ticket == ticket else { return }
            Diagnostics.shared.log("record", "the last frames did not come")
            self.finishRecording(reason: reason)
        }
    }

    private func rawFormat(for camera: CameraPosition, pair: FormatPair) -> VideoFormat? {
        guard let descriptor = pair.format(for: camera) else { return nil }
        let turns = orientation.turns(for: camera)
        return VideoFormat(
            width: descriptor.width,
            height: descriptor.height,
            range: pair.range,
            frameRate: pair.frameRate,
            transform: CGAffineTransform(rotationAngle: CGFloat(turns) * .pi / 2),
            quality: settings.videoQuality
        )
    }

    private func beginRecording() {
        guard recorder == nil, let active, let pair = active.pair else { return }
        // The picture that stands in for the new camera is not to get into the files or a photo.
        endLensChange()
        // The recording runs on this camera: a switch that was asked for and not done yet is off.
        if let info = zoomInfos[.back], !info.isShownTwice, !info.covered.contains(wantedLens) {
            wantedLens = runningLens
        }
        normalizeZoom()
        let composited = mode == .dual && settings.saveMode == .composited
        var formats: [CameraPosition: VideoFormat] = [:]
        if !composited {
            // One camera shown twice gives one clean file; the sidecar holds the layout of its small picture.
            let cameras: [CameraPosition] = mode == .dual && shownTwice == nil ? [.back, .front] : [driver]
            for camera in cameras {
                formats[camera] = rawFormat(for: camera, pair: pair)
            }
        }
        let bitrates = composited
            ? [StoragePolicy.bitrate(
                canvas: canvas,
                frameRate: pair.frameRate,
                range: pair.range,
                quality: settings.videoQuality
            )]
            : formats.values.map(\.bitrate)
        guard StoragePolicy.canStart(freeBytes: freeBytes ?? Library.freeBytes, bitrates: bitrates) else {
            refreshFreeBytes()
            Diagnostics.shared.log("storage", "not enough free space to start")
            publish(notice: .lowStorage)
            return
        }
        let sound = SoundPlan(
            setting: settings.sound,
            mode: mode,
            second: second,
            hasSidePorts: settings.sound == .frontAndBack && source.hasSideSounds
        )
        do {
            let folder = try library.newDirectory(kind: .video)
            var setup = RecordingSetup(
                name: folder.name,
                directory: folder.url,
                canvas: canvas,
                range: pair.range,
                frameRate: pair.frameRate,
                audio: source.hasAudio,
                mirrorFront: mirrorFront,
                mirrorBack: mirrorBack,
                driver: driver,
                second: second,
                quality: settings.videoQuality,
                sound: sound.source
            )
            setup.picturesAreLate = !stabilized.isEmpty
            setup.position = currentPosition(for: "recording")
            if setup.audio {
                source.setAudio(setup.sound)
                let reason = sound.fallback.map { ", front and back not possible: \($0)" } ?? ""
                Diagnostics.shared.log("sound", "records \(sound.source.rawValue)\(reason)")
            }
            if composited {
                recorder = try CompositedRecorder(setup: setup)
            } else {
                recorder = try TwoFileRecorder(setup: setup, formats: formats, layout: layout)
            }
            soundWatch = setup.audio && setup.sound == .frontAndBack ? SoundWatch() : nil
            // The searches from before belong to no recording; what they found leads up to this one.
            _ = faces.report()
            let followed = faceCamera(of: layout)
            let earlier = faces.startRecording(following: followed)
            if let followed {
                earlier.forEach { recorder?.record($0, of: followed) }
            }
            if !stabilized.isEmpty {
                // What arrives first was captured before now, and there is no sound from then. The sound mix
                // starts with the levels of this layout.
                let now = source.now
                recorder?.record(layout, at: now)
                recorder?.start(at: now)
            }
            picturesApart = 0
            reportsArrival = true
            let megabits = bitrates.map { String($0 / 1_000_000) }.joined(separator: "+")
            let delay = startAsked.map { CaptureEngine.seconds(since: $0) } ?? "-"
            Diagnostics.shared.log(
                "record",
                "start \(setup.name) \(composited ? "composited" : "raw") \(active.rung.label) "
                    + "\(megabits) Mbit/s, \(delay) after the tap"
            )
            publish {
                $0.isRecording = true
                $0.recordingStart = Date()
                $0.droppedFrames = 0
            }
            if adjustFrameRate(for: thermal) {
                publish(notice: .thermalFrameRateLowered)
            }
        } catch {
            source.setAudio(nil)
            Diagnostics.shared.log("record", "cannot start: \(error)")
            publish(notice: .failed(String(describing: error)))
        }
    }

    private func finishRecording(reason: StopReason?, then completion: (@Sendable () -> Void)? = nil) {
        // Also for what was stopped or taken just before: the app must not be suspended while it is being written.
        defer {
            if let completion {
                writing.notify(queue: queue, execute: completion)
            }
        }
        guard let recorder else { return }
        // An interruption while a stop waits for its last frames does not undo that the user stopped.
        let cause: StopReason? = if reason == .interrupted, let stopping { stopping.reason } else { reason }
        if hasTwoCameras, !stabilized.isEmpty {
            Diagnostics.shared.log(
                "record",
                "\(picturesApart) pictures out of step, arrival delay \(arrivalDelays)"
            )
        }
        reportsArrival = false
        stopping = nil
        self.recorder = nil
        soundWatch = nil
        source.setAudio(nil)
        reportFaces()
        let library = library
        let position = recorder.setup.position
        writing.enter()
        recorder.finish(queue: queue) { result in
            Diagnostics.shared.count("droppedFrames", by: result.droppedFrames)
            Diagnostics.shared.log(
                "record",
                "finished \(result.name): \(result.videos.count) file(s), frames \(result.frameCounts), "
                    + "dropped \(result.droppedFrames), errors \(result.errors), \(result.sound ?? "no sound track")"
            )
            self.orientation = self.normalized(self.source.orientation)
            self.applyCanvas()
            let canvas = self.canvas
            let orientation = self.orientation
            // One notice per recording: why it stopped if the user did not stop it, else where it went.
            let stopped = cause ?? result.errors.first.map { StopReason.failed($0) }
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
                self.writing.leave()
                self.afterRecording()
                return
            }
            library.notify()
            Library.saveToPhotos(
                result.videos,
                kind: .video,
                directory: result.directory,
                location: position
            ) { saved in
                if stopped == nil {
                    self.publish(notice: .saved(inPhotos: saved))
                }
                self.writing.leave()
            }
            self.afterRecording()
        }
    }

    /// To the lens the zoom asks for by now, else back to the preview format.
    private func afterRecording() {
        guard !isSuspended else { return }
        adjustFrameRate(for: thermal)
        if !settleLens() {
            leaveFullFormat()
        }
    }

    /// Back to the preview format, or to a new format if the heat asked for one.
    private func leaveFullFormat() {
        if ceiling != appliedCeiling, recorder == nil {
            configure()
        } else {
            restorePreview()
        }
    }

    private static func seconds(since start: CFTimeInterval) -> String {
        String(format: "%.2f s", CACurrentMediaTime() - start)
    }

    private func refreshFreeBytes() {
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let free = Library.freeBytes
            guard let self else { return }
            queue.async { self.freeBytes = free }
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
                self.freeBytes = free
                guard self.recorder != nil, StoragePolicy.mustStop(freeBytes: free) else { return }
                Diagnostics.shared.log("storage", "low storage, stopping")
                self.stopWhenComplete(reason: .lowStorage)
            }
        }
    }

    // MARK: Photos

    func capturePhoto() {
        queue.async {
            guard !self.photoPending else { return }
            guard let folder = try? self.library.newDirectory(kind: .photo) else {
                Diagnostics.shared.log("photo", "no folder for a photo")
                self.publish(notice: .photoFailed)
                return
            }
            let position = self.currentPosition(for: "photo")
            let photo = UnsavedPhoto(folder: folder, position: position, frames: self.currentPictures)
            self.pendingPhoto = photo
            self.unsaved.append(photo)
            self.photoWaits = true
            self.photoTicket += 1
            let ticket = self.photoTicket
            self.takeWaitingPhoto()
            // The photo outputs take longer than a video frame, and so does a wait for the cameras.
            let patience: Double = self.photoWaits || self.photoViaOutputs ? 12 : 6
            self.queue.asyncAfter(deadline: .now() + patience) { self.photoTimedOut(ticket) }
        }
    }

    private func takeWaitingPhoto() {
        guard photoPending, photoWaits, !isConfiguring else { return }
        photoWaits = false
        // The photo outputs take the photo from the running format: no switch away from the preview.
        if source.hasPhotoOutputs, active != nil {
            photoViaOutputs = true
            requestPhotoOutputs(photoTicket)
        } else {
            startFrameGrab()
        }
    }

    private func startFrameGrab() {
        if recorder == nil, !isConfiguring, runningPreview {
            configure()
        }
        takePhotoWhenReady()
    }

    private func requestPhotoOutputs(_ ticket: Int) {
        let cameras: [CameraPosition] = mode == .dual && shownTwice == nil ? [.back, .front] : [driver]
        var turns: [CameraPosition: Int] = [:]
        for camera in CameraPosition.allCases {
            turns[camera] = orientation.turns(for: camera)
        }
        source.capturePhotos(of: cameras, turns: turns, position: pendingPhoto?.position) { outcome in
            self.queue.async { self.photosArrived(outcome, ticket: ticket) }
        }
    }

    private func photosArrived(_ outcome: PhotoOutcome, ticket: Int) {
        guard photoPending, photoViaOutputs, ticket == photoTicket else { return }
        photoViaOutputs = false
        switch outcome {
        case .unsupported:
            Diagnostics.shared.log("photo", "no photo outputs, taking the photo from the video frames")
            startFrameGrab()
        case let .failed(message):
            Diagnostics.shared.log("photo", "photo output failed (\(message)), taking the photo from the video frames")
            startFrameGrab()
        case let .captured(photos):
            if let photo = takePending() {
                savePhotos(photos, of: photo)
            }
            followLock()
        }
    }

    /// The photo is taken from the first frame at the full format; the lighter preview format comes back after.
    private func takePhotoWhenReady() {
        // The back picture that stands during a change of the lens is from before it.
        guard photoPending, !photoViaOutputs, !photoWaits, !isConfiguring, !isChangingLens, active != nil
        else { return }
        if recorder == nil, runningPreview { return }
        guard hasEveryPicture(latest), let photo = takePending() else { return }
        takePhoto(photo, from: latest)
        restorePreview()
    }

    private func photoTimedOut(_ ticket: Int) {
        guard ticket == photoTicket, let photo = takePending() else { return }
        writeFallback(of: photo, why: "the photo did not come in time")
        restorePreview()
        followLock()
    }

    /// The photo that was still to be taken, which no longer is: late answers of the outputs find nothing.
    private func takePending() -> UnsavedPhoto? {
        defer {
            pendingPhoto = nil
            photoViaOutputs = false
            photoWaits = false
        }
        return pendingPhoto
    }

    private func hasEveryPicture(_ frames: [CameraPosition: CameraFrame]) -> Bool {
        mode == .dual ? frames[.back] != nil && frames[.front] != nil : frames[driver] != nil
    }

    /// The last pictures, without the back one that stands during a change of the lens: that is from before it.
    private var currentPictures: [CameraPosition: CameraFrame] {
        var pictures = latest
        if isChangingLens {
            pictures[driver] = nil
        }
        return pictures
    }

    /// The video pictures a photo is made of: those of its press, or the last ones if there were none then.
    private func pictures(of photo: UnsavedPhoto) -> [CameraPosition: CameraFrame] {
        hasEveryPicture(photo.frames) ? photo.frames : currentPictures
    }

    private func makeFallback(of photo: UnsavedPhoto) {
        photo.hasFallback = true
        photo.making.enter()
        makingFallbacks.enter()
        grab(photo, from: pictures(of: photo)) { images, sidecar in
            DispatchQueue.global(qos: .userInitiated).async {
                photo.fallback = (self.encodedPhotos(of: images, at: photo.position), sidecar)
                photo.making.leave()
                self.makingFallbacks.leave()
            }
        }
    }

    /// The full photo is not coming: the fallback is written instead, once it is made.
    private func writeFallback(of photo: UnsavedPhoto, why: String) {
        Diagnostics.shared.log("photo", "\(photo.folder.name): \(why)")
        if !photo.hasFallback, !isSuspended {
            makeFallback(of: photo)
        }
        unsaved.removeAll { $0 === photo }
        writing.enter()
        photo.making.notify(queue: .global(qos: .userInitiated)) {
            if photo.fallback.files.isEmpty {
                self.giveUp(photo, why: "there is no fallback")
            } else {
                Diagnostics.shared.log("photo", "\(photo.folder.name): saving the picture of the video")
                self.writePhotos(of: photo, sidecar: photo.fallback.sidecar) { photo.fallback.files }
            }
            self.writing.leave()
        }
    }

    private func giveUp(_ photo: UnsavedPhoto, why: String) {
        Diagnostics.shared.log("photo", "\(photo.folder.name) lost: \(why)")
        forget(photo)
        library.removeIfEmpty(photo.folder.url)
        publish(notice: .photoFailed)
    }

    /// Callable from any queue.
    private func forget(_ photo: UnsavedPhoto) {
        queue.async { self.unsaved.removeAll { $0 === photo } }
    }

    private func imageOrientation(for camera: CameraPosition) -> CGImagePropertyOrientation {
        CGImagePropertyOrientation(quarterTurns: orientation.turns(for: camera))
    }

    /// The position a capture made now carries: the last one, if the setting asks for it and it is recent enough.
    /// A capture never waits for a better one.
    private func currentPosition(for capture: String) -> Position? {
        guard settings.location, let location else { return nil }
        let now = Date()
        guard let position = location.lastPosition, PositionPolicy.isUsable(position, at: now) else {
            Diagnostics.shared.log("location", "\(capture) without location")
            return nil
        }
        let age = now.timeIntervalSince(position.time)
        let details = String(format: "age %.0f s, accuracy %.0f m", age, position.accuracy)
        Diagnostics.shared.log("location", "\(capture) with location, \(details)")
        return position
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

    /// Nothing unless every picture could be encoded: half a pair is no photo. Callable from any queue.
    private func encodedPhotos(of images: [PhotoImage], at position: Position?) -> [EncodedPhoto] {
        let files = images.compactMap { image in
            var ciImage = CIImage(cvPixelBuffer: image.buffer).oriented(image.orientation)
            if let position {
                let gps = [kCGImagePropertyGPSDictionary as String: position.gpsProperties]
                ciImage = ciImage.settingProperties(gps)
            }
            return self.heic(ciImage).map { EncodedPhoto(suffix: image.suffix, data: $0) }
        }
        return files.count == images.count ? files : []
    }

    /// Writes what `encode` returns, off the capture queue, then the sidecar, the Photos copy and the notice. When
    /// that is nothing, because the app was left in the middle of it say, the fallback of the photo is written instead.
    private func writePhotos(
        of photo: UnsavedPhoto,
        sidecar: Data?,
        encode: @escaping @Sendable () -> [EncodedPhoto]
    ) {
        let library = library
        writing.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            let files = encode()
            guard !files.isEmpty else {
                self.queue.async {
                    self.writeFallback(of: photo, why: "the photo could not be composed or encoded")
                    self.writing.leave()
                }
                return
            }
            let folder = photo.folder
            var written: [URL] = []
            for file in files {
                let url = folder.url.appendingPathComponent("\(folder.name)\(file.suffix).heic")
                do {
                    try file.data.write(to: url, options: .atomic)
                    written.append(url)
                    let size = PhotoComposer.pixelSize(of: file.data)
                    Diagnostics.shared.log("photo", "wrote \(url.lastPathComponent) \(size) \(file.data.count) bytes")
                } catch {
                    Diagnostics.shared.log("photo", "no \(url.lastPathComponent): \(error.localizedDescription)")
                }
            }
            if let sidecar {
                try? sidecar.write(to: folder.url.appendingPathComponent("\(folder.name).json"), options: .atomic)
            }
            guard !written.isEmpty else {
                self.giveUp(photo, why: "no file could be written")
                self.writing.leave()
                return
            }
            Diagnostics.shared.log("photo", "saved \(folder.name): \(written.count) file(s)")
            self.forget(photo)
            library.notify()
            Library.saveToPhotos(written, kind: .photo, directory: folder.url, location: photo.position) { saved in
                self.publish(notice: .photoSaved(inPhotos: saved))
                self.writing.leave()
            }
        }
    }

    /// Photos from the photo outputs: two files as delivered, or one composed photo with the current layout.
    private func savePhotos(_ photos: [CapturedPhoto], of photo: UnsavedPhoto) {
        let folder = photo.folder
        var data: [CameraPosition: Data] = [:]
        for captured in photos where data[captured.camera] == nil {
            data[captured.camera] = captured.data
        }
        let layout = layout
        let mirrorFront = mirrorFront
        let mirrorBack = mirrorBack
        let position = photo.position
        let tooFew = "the photo outputs gave too few pictures"
        if mode == .dual, settings.effectivePhotoSaveMode == .twoFiles {
            guard let back = data[.back], let front = data[.front] else {
                writeFallback(of: photo, why: tooFew)
                return
            }
            let sidecar = Sidecar(
                canvas: canvas,
                dynamicRange: .sdr,
                frameRate: nil,
                mirrorFront: mirrorFront,
                secondSource: second,
                files: SidecarFiles(back: "\(folder.name)_back.heic", front: "\(folder.name)_front.heic"),
                layoutEvents: [LayoutEvent(time: 0, layout: layout)],
                faceTracks: faceTracks(forPhotoWith: layout, from: data),
                location: position
            )
            let files = [EncodedPhoto(suffix: "_back", data: back), EncodedPhoto(suffix: "_front", data: front)]
            writePhotos(of: photo, sidecar: try? sidecar.encoded()) { files }
        } else if mode == .dual {
            let shown = resolved(layout)
            guard let main = data[driver] else {
                writeFallback(of: photo, why: tooFew)
                return
            }
            // One camera shown twice has one photo; its second picture is the crop of the same one.
            let both: [CameraPosition: Data] = [.back: data[.back] ?? main, .front: data[.front] ?? main]
            let canvas = canvas
            writePhotos(of: photo, sidecar: nil) {
                let composed = PhotoComposer.compose(
                    photos: both,
                    layout: shown,
                    canvas: canvas,
                    mirrorFront: mirrorFront,
                    mirrorBack: mirrorBack
                )
                return composed.map { [EncodedPhoto(suffix: "", data: $0)] } ?? []
            }
        } else if let only = data[driver] {
            let files = [EncodedPhoto(suffix: "", data: only)]
            writePhotos(of: photo, sidecar: nil) { files }
        } else {
            writeFallback(of: photo, why: tooFew)
        }
    }

    private func takePhoto(_ photo: UnsavedPhoto, from frames: [CameraPosition: CameraFrame]) {
        // Held while a composite renders: `completion` of `suspend` must not run in between.
        writing.enter()
        grab(photo, from: frames) { images, sidecar in
            self.writePhotos(of: photo, sidecar: sidecar) { self.encodedPhotos(of: images, at: photo.position) }
            self.writing.leave()
        }
    }

    /// The pictures of a photo made of video frames and its sidecar. `done` runs at once or, for a composite, on
    /// another thread once it is rendered, and gets no pictures when they could not be had.
    private func grab(
        _ photo: UnsavedPhoto,
        from frames: [CameraPosition: CameraFrame],
        done: @escaping @Sendable ([PhotoImage], Data?) -> Void
    ) {
        guard let active, hasEveryPicture(frames), let frame = frames[driver] else {
            Diagnostics.shared.log("photo", "\(photo.folder.name): the cameras had no pictures")
            done([], nil)
            return
        }
        let folder = photo.folder
        let layout = layout
        let position = photo.position
        if mode == .dual, settings.effectivePhotoSaveMode == .twoFiles {
            guard let back = frames[.back], let front = frames[.front] else {
                done([], nil)
                return
            }
            let sidecar = Sidecar(
                canvas: canvas,
                dynamicRange: .sdr,
                frameRate: nil,
                mirrorFront: mirrorFront,
                secondSource: second,
                files: SidecarFiles(back: "\(folder.name)_back.heic", front: "\(folder.name)_front.heic"),
                layoutEvents: [LayoutEvent(time: 0, layout: layout)],
                faceTracks: faceTracks(forPhotoWith: layout),
                location: position
            )
            let images = [
                PhotoImage(buffer: back.buffer, orientation: imageOrientation(for: .back), suffix: "_back"),
                PhotoImage(buffer: front.buffer, orientation: imageOrientation(for: .front), suffix: "_front"),
            ]
            done(images, try? sidecar.encoded())
        } else if mode == .dual, let compositor, let output = PixelBuffers.make(
            width: canvas.width,
            height: canvas.height,
            range: active.range
        ) {
            var request = RenderRequest(layout: resolved(layout, from: frames), buffers: frames.mapValues(\.buffer))
            request.mirrorFront = mirrorFront
            request.mirrorBack = mirrorBack
            request.turns = [.back: orientation.backTurns, .front: orientation.frontTurns]
            request.output = output
            let image = PhotoImage(buffer: output, orientation: .up, suffix: "")
            let rendered = compositor.render(request) { succeeded in
                done(succeeded ? [image] : [], nil)
            }
            if !rendered {
                done([], nil)
            }
        } else {
            done([PhotoImage(buffer: frame.buffer, orientation: imageOrientation(for: frame.camera), suffix: "")], nil)
        }
    }
}

private struct PendingStop {
    var drain: StopDrain
    let reason: StopReason?
    let ticket: Int
}

/// A photo from its press until its files are written.
private final class UnsavedPhoto: @unchecked Sendable {
    let folder: (name: String, url: URL)
    let position: Position?
    /// The video pictures on the screen at the press.
    let frames: [CameraPosition: CameraFrame]
    /// A fallback was asked for. The queue's.
    var hasFallback = false
    /// Entered while the fallback is made: what follows is written before it is left and read after.
    let making = DispatchGroup()
    var fallback: (files: [EncodedPhoto], sidecar: Data?) = ([], nil)

    init(folder: (name: String, url: URL), position: Position?, frames: [CameraPosition: CameraFrame]) {
        self.folder = folder
        self.position = position
        self.frames = frames
    }
}

private struct PhotoImage: @unchecked Sendable {
    let buffer: CVPixelBuffer
    let orientation: CGImagePropertyOrientation
    let suffix: String
}

private struct EncodedPhoto {
    let suffix: String
    let data: Data
}

/// What the cameras of this phone can do, kept across app updates. A new iOS version can change the formats, so
/// it measures again; raise `scheme` when the way of measuring changes.
enum CapabilityCache {
    private static let scheme = 1

    private static func key(_ name: String) -> String {
        let system = ProcessInfo.processInfo.operatingSystemVersionString
        return "\(name).v\(scheme).\(Diagnostics.deviceModel).\(system)"
    }

    static func loadFormats() -> KnownFormats? {
        guard let data = UserDefaults.standard.data(forKey: key("formats")) else { return nil }
        return try? JSONDecoder().decode(KnownFormats.self, from: data)
    }

    static func save(_ formats: KnownFormats) {
        if let data = try? JSONEncoder().encode(formats) {
            UserDefaults.standard.set(data, forKey: key("formats"))
        }
    }

    static func load() -> CapabilityTable? {
        guard let data = UserDefaults.standard.data(forKey: key("capabilities")) else { return nil }
        return try? JSONDecoder().decode(CapabilityTable.self, from: data)
    }

    static func save(_ table: CapabilityTable) {
        if let data = try? JSONEncoder().encode(table) {
            UserDefaults.standard.set(data, forKey: key("capabilities"))
        }
    }

    /// The second cameras that arrive too far apart from the back camera to run stabilized with it.
    static func loadUnpairable() -> UnpairableCameras {
        guard let data = UserDefaults.standard.data(forKey: key("unpairable")) else { return UnpairableCameras() }
        return (try? JSONDecoder().decode(UnpairableCameras.self, from: data)) ?? UnpairableCameras()
    }

    static func save(unpairable: UnpairableCameras) {
        if let data = try? JSONEncoder().encode(unpairable) {
            UserDefaults.standard.set(data, forKey: key("unpairable"))
        }
    }

    static func clear() {
        UserDefaults.standard.removeObject(forKey: key("capabilities"))
        UserDefaults.standard.removeObject(forKey: key("formats"))
        UserDefaults.standard.removeObject(forKey: key("unpairable"))
    }
}
