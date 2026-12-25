@preconcurrency import AVFoundation
import ImageIO
import JanusKit
import QuartzCore

extension FormatDescriptor {
    init?(_ format: AVCaptureDevice.Format, index: Int) {
        let subType = CMFormatDescriptionGetMediaSubType(format.formatDescription)
        let depth: PixelDepth
        switch subType {
        case kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange:
            depth = .eight
        case kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange:
            depth = .ten
        default:
            return nil
        }
        let dimensions = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
        let ranges = format.videoSupportedFrameRateRanges
        guard let minRate = ranges.map(\.minFrameRate).min(), let maxRate = ranges.map(\.maxFrameRate).max() else {
            return nil
        }
        self.init(
            index: index,
            width: Int(dimensions.width),
            height: Int(dimensions.height),
            minFrameRate: minRate,
            maxFrameRate: maxRate,
            depth: depth,
            supportsHLG: format.supportedColorSpaces.contains(.HLG_BT2020),
            isMultiCamSupported: format.isMultiCamSupported,
            fieldOfView: Double(format.videoFieldOfView)
        )
    }
}

extension ThermalLevel {
    init(_ level: AVCaptureDevice.SystemPressureState.Level) {
        switch level {
        case .nominal: self = .nominal
        case .fair: self = .fair
        case .serious: self = .serious
        case .critical: self = .critical
        case .shutdown: self = .shutdown
        default: self = .nominal
        }
    }
}

/// The cameras. Session work runs on its own queue; frames, audio and events reach the sink on `outputQueue`.
final class MultiCamFrameSource: NSObject, FrameSource, @unchecked Sendable {
    weak var sink: FrameSink?
    let isMultiCamSupported = AVCaptureMultiCamSession.isMultiCamSupported

    private let outputQueue: DispatchQueue
    private let sessionQueue = DispatchQueue(label: "ch.orellbuehler.janus.session")
    private let devices: [CameraPosition: AVCaptureDevice]
    private let descriptors: [CameraPosition: [FormatDescriptor]]
    private let lenses: [SecondSource: AVCaptureDevice]
    private let lensDescriptors: [SecondSource: [FormatDescriptor]]
    private let virtualDevices: [BackCamera: AVCaptureDevice]
    private let virtualDescriptors: [BackCamera: [FormatDescriptor]]
    /// The device sets the system allows in one multi-cam session, as unique IDs.
    private let multiCamSets: [Set<String>]
    /// What each back lens shows relative to the wide one.
    private let lensFactors: [Lens: Double]
    private let microphone = AVCaptureDevice.default(for: .audio)

    private var session: AVCaptureSession?
    private var sessionMode: CaptureMode?
    private var sessionCamera: CameraPosition?
    private var sessionSecond = SecondSource.front
    private var sessionBack = BackCamera.wide
    private var sessionDevices: [AVCaptureDevice] = []
    private var outputs: [CameraPosition: AVCaptureVideoDataOutput] = [:]
    private var inputs: [CameraPosition: AVCaptureDeviceInput] = [:]
    private var videoConnections: [CameraPosition: AVCaptureConnection] = [:]
    /// Read by the sample delegate on the output queue while the session queue rebuilds: behind `stateLock`.
    private var outputCameras: [ObjectIdentifier: CameraPosition] = [:]
    private var pressure: [String: ThermalLevel] = [:]
    private let stateLock = NSLock()
    /// Session queue only, except `photoReady`.
    private var videoPorts: [CameraPosition: AVCaptureInput.Port] = [:]
    private var photoOutputs: [CameraPosition: PhotoPath] = [:]
    private var photoDelegates: [UUID: [PhotoDelegate]] = [:]
    private var photoReady = false
    private var activeRate = 0
    /// Session queue only: when the cameras last started, and since when a photo is held for them after it.
    private var startedAt: CFTimeInterval = 0
    private var photoHeldSince: CFTimeInterval?
    /// Session queue only: what earlier tries found out, and the format the session runs now.
    private var known = CapabilityCache.loadFormats() ?? KnownFormats()
    private var appliedKey: FormatKey?
    /// Session queue only: back cameras that could not be wired or set. Trying them again at every change of the
    /// format would take the session apart each time. Forgotten when nothing at all runs: the cause was not theirs.
    private var unusable: Set<BackCamera> = []
    /// Session queue only: the cameras are to be set again, whatever they read as: an error can have reset them.
    private var setsAnew = false
    /// Session queue only: a format tried on the running session was over the hardware budget, which the session
    /// reports as an error of its own.
    private var wasOverBudget = false
    /// Frames of the old format can still arrive right after a switch on the running session: behind `stateLock`.
    private var settling: Settling?
    /// The timebase of the sample buffers of the running session: behind `stateLock`.
    private var clock: CMClock?
    /// What each camera should run, and whether the session queue has yet to look at it: behind `stateLock`.
    private var wantedExposures: [CameraPosition: CameraExposure] = [:]
    private var exposuresPending = false
    /// The zoom of each picture as shown, whether it glides there, and whether the session queue has yet to look at it:
    /// behind `stateLock`.
    private var wantedZoom: [CameraPosition: Double] = [:]
    private var zoomRamps = false
    private var zoomPending = false
    /// Behind `stateLock`: the back lens asked for last, whether the back zoom waits to be handed over to it, and the
    /// output whose first picture starts that.
    private var requestedLens = Lens.wide
    private var holdsBackZoom = false
    private var arrivalOutput: ObjectIdentifier?
    /// Behind `stateLock`: the output of a back camera that has not delivered yet.
    private var newBackOutput: ObjectIdentifier?
    /// Behind `stateLock`: when another zoom of the back camera was asked for and when its last pictures came, to time
    /// the changes of lens a virtual camera makes for it; the lens it uses, and how many changes were timed.
    private var zoomAsked: CFTimeInterval = 0
    private var backPictures: [CFTimeInterval] = []
    private var usedLens: String?
    private var timedLenses = 0
    private static let mostTimedLenses = 10
    /// Behind `stateLock`: the change of the back camera that is on its way, the lines that are said once, and the
    /// state last said of each camera under pressure.
    private var change: CameraChange?
    private var logged: Set<String> = []
    private var loggedPressure: [String: String] = [:]
    /// Session queue only: the handovers so far, and where each camera glides to.
    private var arrivals = 0
    private var rampTargets: [CameraPosition: CGFloat] = [:]
    /// Session queue only, by device: what was set last, forgotten with each format change; the tap the camera
    /// has focused for, until it has its defaults back; what it is locked at; and the locks that wait for it.
    private var appliedExposures: [String: CameraExposure] = [:]
    private var focusedTaps: [String: Int] = [:]
    private var heldExposures: [String: HeldExposure] = [:]
    private var holdChecks: [String: HoldCheck] = [:]
    /// Session queue only: the light was asked for and the cameras have not stopped since; how it was last said
    /// to stand.
    private var torchControl = TorchControl()
    private var torchState = TorchState.absent
    private var torchObservers: [NSKeyValueObservation] = []
    /// Session queue only: the microphone, the audio outputs on the session, and whether those are one for the
    /// back and one for the front.
    private var microphoneInput: AVCaptureDeviceInput?
    private var audioPaths: [AudioPath] = []
    private var isAudioSplit = false
    private var audioWanted = false
    /// Behind `stateLock`: the audio outputs on the session with the way each faces, nil for the one all around, and
    /// whether the microphone has a front and a back one.
    private var outputSides: [ObjectIdentifier: CameraPosition?] = [:]
    private var sidePorts = false
    private var observers: [NSObjectProtocol] = []
    private var deviceObservers: [NSObjectProtocol] = []
    private var pressureObservers: [NSKeyValueObservation] = []
    private var lensObservers: [NSKeyValueObservation] = []
    private var rotationObservers: [NSKeyValueObservation] = []
    private var coordinators: [CameraPosition: AVCaptureDevice.RotationCoordinator] = [:]
    private let orientationLock = NSLock()
    private var currentOrientation = SourceOrientation()

    init(outputQueue: DispatchQueue) {
        self.outputQueue = outputQueue
        var devices: [CameraPosition: AVCaptureDevice] = [:]
        var descriptors: [CameraPosition: [FormatDescriptor]] = [:]
        for (camera, position) in [(CameraPosition.back, AVCaptureDevice.Position.back), (.front, .front)] {
            guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: position) else {
                continue
            }
            devices[camera] = device
            descriptors[camera] = device.formats.enumerated().compactMap { FormatDescriptor($1, index: $0) }
        }
        // The device sets of the system only list the types that are asked for.
        let discovery = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInWideAngleCamera, .builtInUltraWideCamera, .builtInTelephotoCamera]
                + Self.virtualTypes,
            mediaType: .video,
            position: .unspecified
        )
        let lensTypes: [(SecondSource, AVCaptureDevice.DeviceType)] = [
            (.ultraWide, .builtInUltraWideCamera),
            (.telephoto, .builtInTelephotoCamera),
        ]
        var lenses: [SecondSource: AVCaptureDevice] = [:]
        var lensDescriptors: [SecondSource: [FormatDescriptor]] = [:]
        for (second, type) in lensTypes {
            guard let device = discovery.devices.first(where: { $0.deviceType == type && $0.position == .back })
            else { continue }
            lenses[second] = device
            lensDescriptors[second] = device.formats.enumerated().compactMap { FormatDescriptor($1, index: $0) }
        }
        var virtualDevices: [BackCamera: AVCaptureDevice] = [:]
        var virtualDescriptors: [BackCamera: [FormatDescriptor]] = [:]
        for device in discovery.devices where device.isVirtualDevice && device.position == .back {
            let parts = device.constituentDevices.compactMap(Self.lens(of:))
            guard parts.count > 1, parts.count == device.constituentDevices.count,
                  let longest = device.virtualDeviceSwitchOverVideoZoomFactors.last?.doubleValue
            else { continue }
            let camera = BackCamera(virtual: parts)
            virtualDevices[camera] = device
            virtualDescriptors[camera] = device.formats.enumerated().compactMap { index, format in
                // Not one that cannot zoom as far as the longest lens.
                Double(format.videoMaxZoomFactor) >= longest ? FormatDescriptor(format, index: index) : nil
            }
        }
        self.devices = devices
        self.descriptors = descriptors
        self.lenses = lenses
        self.lensDescriptors = lensDescriptors
        self.virtualDevices = virtualDevices
        self.virtualDescriptors = virtualDescriptors
        multiCamSets = discovery.supportedMultiCamDeviceSets.map { Set($0.map(\.uniqueID)) }
        lensFactors = Self.virtualLensFactors()
        super.init()
        if isMultiCamSupported {
            let sets = discovery.supportedMultiCamDeviceSets.map { set in
                set.map(Self.shortName).sorted().joined(separator: "+")
            }
            Diagnostics.shared.log("zoom", "cameras together: \(sets.sorted().joined(separator: ", "))")
        }
        DispatchQueue.main.async { self.observeRotation() }
    }

    var hasAudio: Bool {
        microphone != nil && AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
    }

    /// Asked before the first sound is switched on, when the route may still list no input: only another microphone
    /// speaks against the two. A wrong guess ends in the fallback of the recording.
    var hasSideSounds: Bool {
        guard hasAudio, stateLock.withLock({ sidePorts }) else { return false }
        return !hasExternalMicrophone
    }

    /// AirPods, a headset or a USB microphone: those have no front and back.
    private var hasExternalMicrophone: Bool {
        AVAudioSession.sharedInstance().currentRoute.inputs.contains { $0.portType != .builtInMic }
    }

    var orientation: SourceOrientation {
        orientationLock.withLock { currentOrientation }
    }

    var now: CMTime {
        CMClockGetTime(stateLock.withLock { clock } ?? CMClockGetHostTimeClock())
    }

    func formats(for camera: CameraPosition) -> [FormatDescriptor] {
        descriptors[camera] ?? []
    }

    func formats(of camera: BackCamera) -> [FormatDescriptor] {
        if camera.isVirtual {
            return virtualDescriptors[camera] ?? []
        }
        return switch camera.lenses.first {
        case .ultraWide?: lensDescriptors[.ultraWide] ?? []
        case .telephoto?: lensDescriptors[.telephoto] ?? []
        default: descriptors[.back] ?? []
        }
    }

    func secondFormats(_ second: SecondSource) -> [FormatDescriptor] {
        switch second {
        case .front: descriptors[.front] ?? []
        case .same: descriptors[.back] ?? []
        case .ultraWide, .telephoto: lensDescriptors[second] ?? []
        }
    }

    func availability(of second: SecondSource) -> SecondAvailability {
        switch second {
        case .same:
            return devices[.back] == nil ? .noDevice : .available
        case .front:
            return devices[.front] == nil ? .noDevice : .available
        case .ultraWide, .telephoto:
            guard let lens = lenses[second], let back = devices[.back] else { return .noDevice }
            let ids: Set<String> = [back.uniqueID, lens.uniqueID]
            return multiCamSets.contains { ids.isSubset(of: $0) } ? .available : .notTogether
        }
    }

    /// The device behind a slot: the first slot is the back camera in use (or `back`), the second the front camera or
    /// another back lens.
    private func captureDevice(
        _ camera: CameraPosition,
        second: SecondSource,
        back: BackCamera? = nil
    ) -> AVCaptureDevice? {
        guard camera == .front else { return backDevice(back ?? sessionBack) }
        return second == .front ? devices[.front] : lenses[second]
    }

    private func backDevice(_ camera: BackCamera) -> AVCaptureDevice? {
        if camera.isVirtual {
            return virtualDevices[camera]
        }
        return switch camera.lenses.first {
        case .ultraWide?: lenses[.ultraWide]
        case .telephoto?: lenses[.telephoto]
        default: devices[.back]
        }
    }

    // MARK: Lenses

    private static let virtualTypes: [AVCaptureDevice.DeviceType] = [
        .builtInTripleCamera, .builtInDualWideCamera, .builtInDualCamera,
    ]

    private static func shortName(_ device: AVCaptureDevice) -> String {
        let name = switch device.deviceType {
        case .builtInWideAngleCamera: "wide"
        case .builtInUltraWideCamera: "uw"
        case .builtInTelephotoCamera: "tele"
        case .builtInDualCamera: "dual"
        case .builtInDualWideCamera: "dualWide"
        case .builtInTripleCamera: "triple"
        default: device.localizedName
        }
        guard device.position == .front else { return name }
        return name == "wide" ? "front" : "front \(name)"
    }

    private static func lens(of device: AVCaptureDevice) -> Lens? {
        switch device.deviceType {
        case .builtInUltraWideCamera: .ultraWide
        case .builtInWideAngleCamera: .wide
        case .builtInTelephotoCamera: .telephoto
        default: nil
        }
    }

    /// The phone's virtual cameras know at which zoom factor each of their lenses takes over.
    private static func virtualLensFactors() -> [Lens: Double] {
        for type in virtualTypes {
            guard let device = AVCaptureDevice.default(type, for: .video, position: .back) else { continue }
            let lenses = device.constituentDevices.compactMap(lens(of:))
            let switchOvers = device.virtualDeviceSwitchOverVideoZoomFactors.map(\.doubleValue)
            let factors = ZoomPolicy.lensFactors(of: lenses, switchOvers: switchOvers)
            let text = factors.sorted { $0.value < $1.value }.map { "\($0.key.rawValue) \($0.value)" }
            Diagnostics.shared.log("zoom", "lenses \(text.joined(separator: ", ")) (\(device.localizedName))")
            return factors
        }
        return [.wide: 1]
    }

    func lensOptions(for slot: CameraPosition, mode: CaptureMode, second: SecondSource) -> [LensOption] {
        let second = mode == .dual ? second : .front
        if slot == .front {
            if let lens = second.lens {
                guard let factor = lensFactors[lens], let device = lenses[second] else { return [] }
                return [option(lens, factor: factor, device: device)]
            }
            return devices[.front].map { [option(.wide, factor: 1, device: $0)] } ?? []
        }
        // A lens can also run as a part of a virtual camera that leaves the second one free.
        let covered = virtualCameras(mode: mode, second: second)
            .filter { camera in !camera.lenses.contains { $0 == second.lens } }
            .flatMap(\.lenses)
        return Lens.allCases.compactMap { lens in
            guard let device = backDevice(BackCamera(lens)), let factor = lensFactors[lens] else { return nil }
            guard lens == .wide || covered.contains(lens) || canRun(lens, mode: mode, second: second)
            else { return nil }
            return option(lens, factor: factor, device: device)
        }
    }

    func virtualCameras(mode: CaptureMode, second: SecondSource) -> [BackCamera] {
        virtualDevices.compactMap { camera, device in
            canRun(device, mode: mode, second: second) ? camera : nil
        }
    }

    /// Another lens in the main picture: not the one of the second picture, and only where the system runs the two
    /// together.
    private func canRun(_ lens: Lens, mode: CaptureMode, second: SecondSource) -> Bool {
        guard mode == .dual else { return true }
        guard second.lens != lens, let device = backDevice(BackCamera(lens)) else { return false }
        return canRun(device, mode: mode, second: second)
    }

    /// Whether the system runs a camera of the main picture with that of the second one.
    private func canRun(_ device: AVCaptureDevice, mode: CaptureMode, second: SecondSource) -> Bool {
        guard mode == .dual else { return true }
        guard second != .same, let other = second == .front ? devices[.front] : lenses[second] else { return false }
        let ids: Set<String> = [device.uniqueID, other.uniqueID]
        return multiCamSets.contains { ids.isSubset(of: $0) }
    }

    private func option(_ lens: Lens, factor: Double, device: AVCaptureDevice) -> LensOption {
        let highest = device.formats.map { Double($0.videoMaxZoomFactor) }.max() ?? 1
        return LensOption(lens: lens, factor: factor, zoom: 1 ... max(1, highest))
    }

    // MARK: Rotation

    private func observeRotation() {
        for (camera, device) in devices {
            let coordinator = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: nil)
            coordinators[camera] = coordinator
            rotationObservers
                .append(coordinator.observe(\.videoRotationAngleForHorizonLevelCapture) { [weak self] _, _ in
                    DispatchQueue.main.async { self?.updateOrientation() }
                })
        }
        updateOrientation()
    }

    private func updateOrientation() {
        func turns(_ camera: CameraPosition) -> Int {
            guard let coordinator = coordinators[camera] else { return 1 }
            return (Int((coordinator.videoRotationAngleForHorizonLevelCapture / 90).rounded()) % 4 + 4) % 4
        }
        let back = turns(.back)
        let orientation = SourceOrientation(
            backTurns: back,
            frontTurns: turns(.front),
            portrait: back % 2 == 1,
            displayTurns: ((1 - back) % 4 + 4) % 4
        )
        let changed = orientationLock.withLock {
            let changed = currentOrientation != orientation
            currentOrientation = orientation
            return changed
        }
        if changed {
            outputQueue.async { self.sink?.receive(.orientation(orientation)) }
        }
    }

    // MARK: Session

    /// The session for these cameras: the running one where they are the same, whatever its back camera (see
    /// `showing`), else a new one with `back`. `format` is one that camera can have beside the other.
    private func buildSession(
        mode: CaptureMode,
        camera: CameraPosition,
        second: SecondSource,
        back: BackCamera = .wide,
        format: FormatDescriptor? = nil
    ) -> AVCaptureSession? {
        let second = mode == .dual ? second : .front
        if let session, sessionMode == mode, mode == .dual ? sessionSecond == second : sessionCamera == camera {
            return session
        }
        teardown()
        sessionBack = back
        let session: AVCaptureSession = mode == .dual ? AVCaptureMultiCamSession() : AVCaptureSession()
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        if mode == .single {
            session.sessionPreset = .inputPriority
        }
        session.automaticallyConfiguresCaptureDeviceForWideColor = false

        let cameras: [CameraPosition] = mode == .dual ? [.back, .front] : [camera]
        for camera in cameras {
            guard let device = captureDevice(camera, second: second),
                  wire(camera, device: device, format: camera == .back ? format : nil, to: session)
            else { return nil }
        }

        if hasAudio, let microphone, let input = try? AVCaptureDeviceInput(device: microphone),
           session.canAddInput(input)
        {
            session.addInputWithNoConnections(input)
            microphoneInput = input
            if mode == .dual {
                findSidePorts(of: input)
            }
            wireAudio(session, split: false)
        }

        self.session = session
        sessionMode = mode
        sessionCamera = mode == .single ? camera : nil
        sessionSecond = second
        observe(session)
        return session
    }

    /// One camera's input with a video data output of its own, wired by hand.
    private func wire(
        _ camera: CameraPosition,
        device: AVCaptureDevice,
        format: FormatDescriptor?,
        to session: AVCaptureSession
    ) -> Bool {
        // Before it is added: a multi-cam session takes a camera only with a format made for that.
        if let format, device.formats.indices.contains(format.index), (try? device.lockForConfiguration()) != nil {
            device.activeFormat = device.formats[format.index]
            device.unlockForConfiguration()
        }
        guard let input = try? AVCaptureDeviceInput(device: device), session.canAddInput(input) else { return false }
        session.addInputWithNoConnections(input)
        inputs[camera] = input
        // A virtual camera has a port for each of its lenses beside its own, which is the first.
        let port = device.isVirtualDevice
            ? input.ports.first(where: { $0.mediaType == .video })
            : input.ports(for: .video, sourceDeviceType: device.deviceType, sourceDevicePosition: device.position).first
        guard let port else { return false }
        let output = AVCaptureVideoDataOutput()
        output.alwaysDiscardsLateVideoFrames = true
        output.setSampleBufferDelegate(self, queue: outputQueue)
        guard session.canAddOutput(output) else { return false }
        session.addOutputWithNoConnections(output)
        let connection = AVCaptureConnection(inputPorts: [port], output: output)
        guard session.canAddConnection(connection) else { return false }
        session.addConnection(connection)
        videoPorts[camera] = port
        if connection.isVideoRotationAngleSupported(0) {
            connection.videoRotationAngle = 0
        }
        connection.automaticallyAdjustsVideoMirroring = false
        connection.isVideoMirrored = false
        if connection.isVideoStabilizationSupported {
            connection.preferredVideoStabilizationMode = .off
        }
        videoConnections[camera] = connection
        outputs[camera] = output
        stateLock.withLock {
            outputCameras[ObjectIdentifier(output)] = camera
            if camera == .back {
                newBackOutput = ObjectIdentifier(output)
            }
        }
        return true
    }

    private func unwire(_ camera: CameraPosition, from session: AVCaptureSession) {
        videoPorts[camera] = nil
        rampTargets[camera] = nil
        if let connection = videoConnections.removeValue(forKey: camera) {
            session.removeConnection(connection)
        }
        if let output = outputs.removeValue(forKey: camera) {
            // What the old camera still has on the way is not the new one's.
            stateLock.withLock { outputCameras[ObjectIdentifier(output)] = nil }
            session.removeOutput(output)
        }
        if let input = inputs.removeValue(forKey: camera) {
            stateLock.withLock { pressure[input.device.uniqueID] = nil }
            session.removeInput(input)
        }
    }

    /// The session with `back` in the main picture: exchanged on the session as it is, or built anew where it does not
    /// take that. `format` is one the new camera can have beside the other.
    private func showing(
        _ back: BackCamera,
        on session: AVCaptureSession,
        format: FormatDescriptor?,
        mode: CaptureMode,
        camera: CameraPosition,
        second: SecondSource
    ) -> AVCaptureSession? {
        guard inputs[.back] != nil, sessionBack != back else { return session }
        if exchangeBack(to: back, format: format, on: session) {
            return session
        }
        teardown()
        return buildSession(mode: mode, camera: camera, second: second, back: back, format: format)
    }

    /// Exchanges the input of the main back picture and what hangs on it, in one configuration block: the front camera,
    /// the microphone and a running session stay. False when the session does not take the new camera; it has no back
    /// camera then.
    private func exchangeBack(
        to back: BackCamera,
        format: FormatDescriptor?,
        on session: AVCaptureSession
    ) -> Bool {
        guard let device = backDevice(back) else { return false }
        putOutTorch()
        session.beginConfiguration()
        defer { commit(session) }
        detachPhotoOutputs(of: [.back], from: session, reason: nil)
        unwire(.back, from: session)
        sessionBack = back
        appliedKey = nil
        let isWired = wire(.back, device: device, format: format, to: session)
        observeDevices()
        if isWired {
            // Only the camera that left was not to take the zoom of another lens.
            stateLock.withLock { holdsBackZoom = false }
        } else {
            Diagnostics.shared.log("zoom", "\(device.localizedName) not taken on the running session")
        }
        return isWired
    }

    /// The light belongs to the camera that leaves; the next one is asked for it again.
    private func putOutTorch() {
        if let device = backDevice(sessionBack), device.hasTorch, device.torchMode != .off,
           (try? device.lockForConfiguration()) != nil
        {
            device.torchMode = .off
            device.unlockForConfiguration()
        }
    }

    private func teardown() {
        putOutTorch()
        session?.stopRunning()
        for observer in observers + deviceObservers {
            NotificationCenter.default.removeObserver(observer)
        }
        observers = []
        deviceObservers = []
        pressureObservers = []
        torchObservers = []
        lensObservers = []
        outputs = [:]
        inputs = [:]
        videoConnections = [:]
        stateLock.withLock {
            outputCameras = [:]
            pressure = [:]
        }
        photoOutputs = [:]
        photoDelegates = [:]
        videoPorts = [:]
        rampTargets = [:]
        activeRate = 0
        appliedKey = nil
        stateLock.withLock { photoReady = false }
        microphoneInput = nil
        audioPaths = []
        isAudioSplit = false
        stateLock.withLock {
            outputSides = [:]
            sidePorts = false
        }
        session = nil
        sessionMode = nil
        sessionCamera = nil
        sessionDevices = []
    }

    private func observe(_ session: AVCaptureSession) {
        let center = NotificationCenter.default
        let queue = outputQueue
        observers.append(center.addObserver(
            forName: AVCaptureSession.wasInterruptedNotification,
            object: session,
            queue: nil
        ) { [weak self] note in
            let raw = note.userInfo?[AVCaptureSessionInterruptionReasonKey] as? Int
            let reason = raw.flatMap(AVCaptureSession.InterruptionReason.init(rawValue:))
            let text = switch reason {
            case .videoDeviceNotAvailableInBackground: "background"
            case .audioDeviceInUseByAnotherClient: "audio in use"
            case .videoDeviceInUseByAnotherClient: "camera in use"
            case .videoDeviceNotAvailableWithMultipleForegroundApps: "multiple apps"
            case .videoDeviceNotAvailableDueToSystemPressure: "system pressure"
            default: "unknown"
            }
            queue.async { self?.sink?.receive(.interrupted(text)) }
        })
        observers.append(center.addObserver(
            forName: AVCaptureSession.interruptionEndedNotification,
            object: session,
            queue: nil
        ) { [weak self] _ in
            queue.async { self?.sink?.receive(.resumed) }
        })
        observers.append(center.addObserver(
            forName: AVCaptureSession.runtimeErrorNotification,
            object: session,
            queue: nil
        ) { [weak self] note in
            let error = note.userInfo?[AVCaptureSessionErrorKey] as? NSError
            let text = error?.localizedDescription ?? "runtime error"
            guard let self else { return }
            sessionQueue.async {
                // The state of a failed session is not to be trusted: the restart goes through every step.
                self.appliedKey = nil
                self.setsAnew = true
                // After a format that was tried and over budget the slow way has started the cameras again.
                let wasTried = self.wasOverBudget && self.session?.isRunning == true
                self.wasOverBudget = false
                if !wasTried {
                    queue.async { self.sink?.receive(.failed(text)) }
                }
            }
        })
        observers.append(center.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            let inputs = AVAudioSession.sharedInstance().currentRoute.inputs.map(\.portType.rawValue)
            Diagnostics.shared.log("sound", "route changed to \(inputs)")
            guard let self else { return }
            guard hasExternalMicrophone else { return }
            queue.async { self.sink?.receive(.externalMicrophone) }
        })
        observeDevices()
    }

    /// Scene changes, heat and the light of the cameras in use: anew whenever one of them is exchanged.
    private func observeDevices() {
        let center = NotificationCenter.default
        let queue = outputQueue
        for observer in deviceObservers {
            center.removeObserver(observer)
        }
        deviceObservers = []
        pressureObservers = []
        torchObservers = []
        lensObservers = []
        sessionDevices = inputs.values.map(\.device)
        if let back = inputs[.back]?.device, back.isVirtualDevice {
            // Which lens a virtual camera really uses, once for each.
            let options: NSKeyValueObservingOptions = [.initial, .new]
            stateLock.withLock { usedLens = nil }
            lensObservers.append(back.observe(\.activePrimaryConstituent, options: options) { [weak self] device, _ in
                guard let self, let lens = device.activePrimaryConstituent else { return }
                logOnce("zoom", "\(Self.shortName(device)) uses \(Self.shortName(lens))")
                timeChange(to: Self.shortName(lens), of: Self.shortName(device))
            })
        }
        if let torch = backDevice(sessionBack), torch.hasTorch, sessionDevices.contains(torch) {
            // A hot phone takes the light away.
            torchObservers.append(torch.observe(\.isTorchAvailable) { [weak self] _, _ in
                guard let self else { return }
                sessionQueue.async { self.applyTorch() }
            })
        }
        for device in sessionDevices {
            deviceObservers.append(center.addObserver(
                forName: AVCaptureDevice.subjectAreaDidChangeNotification,
                object: device,
                queue: nil
            ) { [weak self] _ in
                queue.async { self?.sink?.receive(.sceneChanged) }
            })
            let options: NSKeyValueObservingOptions = [.initial, .new]
            pressureObservers.append(device.observe(\.systemPressureState, options: options) { [weak self] device, _ in
                guard let self else { return }
                // The hotter camera decides: one event stream for both.
                let state = device.systemPressureState
                let text = "\(device.localizedName) \(state.level.rawValue) factors \(state.factors.rawValue)"
                // An exchange observes the cameras anew: said only when it is different.
                if stateLock.withLock({ self.loggedPressure.updateValue(text, forKey: device.uniqueID) }) != text {
                    Diagnostics.shared.log("thermal", text)
                }
                let level = stateLock.withLock {
                    self.pressure[device.uniqueID] = ThermalLevel(state.level)
                    return self.pressure.values.max() ?? .nominal
                }
                queue.async { self.sink?.receive(.thermal(level)) }
            })
        }
    }

    /// A virtual camera changed its lens: how long after the zoom that asked for it, and how long its pictures stood
    /// meanwhile, for the first changes of a run.
    private func timeChange(to lens: String, of camera: String) {
        let changed = CACurrentMediaTime()
        let timed: (from: String, asked: CFTimeInterval)? = stateLock.withLock {
            let from = usedLens
            usedLens = lens
            // While the back camera is exchanged, neither camera changes its lens for a zoom that was just asked for.
            guard let from, from != lens, change == nil, timedLenses < Self.mostTimedLenses, changed - zoomAsked < 5
            else {
                return nil
            }
            timedLenses += 1
            return (from, zoomAsked)
        }
        guard let timed else { return }
        // A pause can start with the new lens.
        sessionQueue.asyncAfter(deadline: .now() + 0.5) {
            // Up to now, so that a pause that has not ended yet counts.
            let pause = self.stateLock.withLock {
                PicturePause.longest(self.backPictures + [CACurrentMediaTime()], since: timed.asked)
            }
            let text = String(format: "%.2f s after the zoom, longest pause %.2f s", changed - timed.asked, pause)
            Diagnostics.shared.log("zoom", "\(camera): \(timed.from) to \(lens) \(text)")
        }
    }

    private func set(
        _ pair: FormatPair,
        on session: AVCaptureSession,
        stabilizing: Set<CameraPosition> = []
    ) -> Bool {
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        for camera in CameraPosition.allCases {
            guard let descriptor = pair.format(for: camera) else { continue }
            guard let device = captureDevice(camera, second: sessionSecond),
                  device.formats.indices.contains(descriptor.index)
            else { return false }
            // Setting what a camera already runs can hold up its picture.
            guard !runs(camera, as: pair, stabilized: stabilizing.contains(camera)) else { continue }
            do {
                try device.lockForConfiguration()
            } catch {
                return false
            }
            let duration = CMTime(value: 1, timescale: CMTimeScale(pair.frameRate))
            device.activeFormat = device.formats[descriptor.index]
            // A virtual camera is to change its lens with the zoom alone. With no lens to fall back to, neither a near
            // subject nor the dark keeps the picture on another one, and the lens follows a zoom set before the start.
            if device.activePrimaryConstituentDeviceSwitchingBehavior != .unsupported {
                device.fallbackPrimaryConstituentDevices = []
                device.setPrimaryConstituentDeviceSwitchingBehavior(.auto, restrictedSwitchingBehaviorConditions: [])
            }
            // Without the override the session reserves resources for the highest rate of the format.
            inputs[camera]?.videoMinFrameDurationOverride = duration
            device.activeVideoMinFrameDuration = duration
            device.activeVideoMaxFrameDuration = duration
            let colorSpace: AVCaptureColorSpace = pair.range == .hlg ? .HLG_BT2020 : .sRGB
            if device.activeFormat.supportedColorSpaces.contains(colorSpace) {
                device.activeColorSpace = colorSpace
            }
            // With the format, so that no picture of it shows without the zoom.
            let shown = stateLock.withLock { wantedZoom[camera] }
            let zoom = shown.map { $0 / baseZoom(camera) } ?? 1
            device.videoZoomFactor = max(1, min(CGFloat(zoom), device.activeFormat.videoMaxZoomFactor))
            device.unlockForConfiguration()
            appliedExposures[device.uniqueID] = nil
            // The connection keeps what was asked for the format before: say it for every format.
            if let connection = videoConnections[camera], connection.isVideoStabilizationSupported {
                connection.preferredVideoStabilizationMode = stabilizing.contains(camera) ? .standard : .off
            }
            let pixelFormat = PixelBuffers.pixelFormat(for: pair.range)
            if let output = outputs[camera], output.availableVideoPixelFormatTypes.contains(pixelFormat) {
                output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: pixelFormat]
            } else {
                return false
            }
        }
        activeRate = pair.frameRate
        setsAnew = false
        return true
    }

    /// Whether a camera already is as `set` would leave it, its zoom aside. A new input has no override of the frame
    /// duration yet, so a camera that was just added never is.
    private func runs(_ camera: CameraPosition, as pair: FormatPair, stabilized: Bool) -> Bool {
        guard !setsAnew, let descriptor = pair.format(for: camera),
              let device = captureDevice(camera, second: sessionSecond),
              device.formats.indices.contains(descriptor.index),
              let input = inputs[camera], let output = outputs[camera], let settings = output.videoSettings
        else { return false }
        let duration = CMTime(value: 1, timescale: CMTimeScale(pair.frameRate))
        let colorSpace: AVCaptureColorSpace = pair.range == .hlg ? .HLG_BT2020 : .sRGB
        let pixelFormat = settings[kCVPixelBufferPixelFormatTypeKey as String] as? OSType
        if let connection = videoConnections[camera], connection.isVideoStabilizationSupported,
           connection.preferredVideoStabilizationMode != (stabilized ? .standard : .off)
        {
            return false
        }
        return device.activeFormat == device.formats[descriptor.index]
            && input.videoMinFrameDurationOverride == duration
            && device.activeVideoMinFrameDuration == duration
            && device.activeVideoMaxFrameDuration == duration
            && (device.activeColorSpace == colorSpace
                || !device.activeFormat.supportedColorSpaces.contains(colorSpace))
            && pixelFormat == PixelBuffers.pixelFormat(for: pair.range)
    }

    /// The cameras whose photo outputs a change to `pair` makes invalid: their sizes belong to the format.
    private func changing(to pair: FormatPair, stabilizing: Set<CameraPosition>) -> [CameraPosition] {
        CameraPosition.allCases.filter { !runs($0, as: pair, stabilized: stabilizing.contains($0)) }
    }

    private func hasStandardStabilization(
        _ camera: CameraPosition,
        _ descriptor: FormatDescriptor,
        back: BackCamera,
        for request: SourceRequest
    ) -> Bool {
        // Also asked before the session for the request is there.
        let second = request.mode == .dual ? request.second : .front
        guard let device = captureDevice(camera, second: second, back: back),
              device.formats.indices.contains(descriptor.index)
        else { return false }
        return device.formats[descriptor.index].isVideoStabilizationModeSupported(.standard)
    }

    /// The cameras whose connection took the stabilization that was asked for with the running format.
    private var stabilizedConnections: Set<CameraPosition> {
        Set(videoConnections.filter {
            $0.value.isVideoStabilizationSupported && $0.value.preferredVideoStabilizationMode == .standard
        }.keys)
    }

    /// What a recording of this format would be stabilized with, before the budget has its say.
    private func stabilizable(
        _ candidate: Candidate,
        _ camera: BackCamera,
        _ request: SourceRequest
    ) -> Set<CameraPosition> {
        StabilizationPolicy.cameras(
            wanted: request.stabilizes(candidate, on: camera),
            pair: candidate.pair,
            supports: { hasStandardStabilization($0, $1, back: camera, for: request) }
        )
    }

    private func logStabilization(_ session: AVCaptureSession) {
        let cost = cost(of: session).map { String(format: "%.2f", $0) } ?? "-"
        for camera in CameraPosition.allCases {
            guard let connection = videoConnections[camera] else { continue }
            func name(_ mode: AVCaptureVideoStabilizationMode) -> String {
                switch mode {
                case .off: "off"
                case .standard: "standard"
                default: "mode \(mode.rawValue)"
                }
            }
            Diagnostics.shared.log(
                "stabilization",
                "\(camera.rawValue) asked \(name(connection.preferredVideoStabilizationMode)) "
                    + "active \(name(connection.activeVideoStabilizationMode)) "
                    + "supported \(connection.isVideoStabilizationSupported) cost \(cost)"
            )
        }
    }

    // MARK: Sound

    private func audioPort(
        _ position: AVCaptureDevice.Position,
        of input: AVCaptureDeviceInput
    ) -> AVCaptureInput.Port? {
        input.ports(for: .audio, sourceDeviceType: input.device.deviceType, sourceDevicePosition: position).first
    }

    /// The front and back beams are ports of the microphone that only a multi-cam session offers.
    private func findSidePorts(of input: AVCaptureDeviceInput) {
        let back = audioPort(.back, of: input) != nil
        let front = audioPort(.front, of: input) != nil
        stateLock.withLock { sidePorts = back && front }
        let all = input.ports.count(where: { $0.mediaType == .audio })
        Diagnostics.shared.log(
            "sound",
            "\(input.device.localizedName): \(all) audio port(s) listed, back \(back), front \(front)"
        )
    }

    /// One output for the microphone all around, or one for its back and one for its front beam. Without both of
    /// those the sound stays all around.
    private func wireAudio(_ session: AVCaptureSession, split: Bool) {
        guard let input = microphoneInput else { return }
        let split = split && hasSideSounds
        guard split != isAudioSplit || audioPaths.isEmpty else { return }
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        removeAudio(from: session)
        if split {
            var sides: [ObjectIdentifier: CameraPosition?] = [:]
            for camera in CameraPosition.allCases {
                let port = audioPort(camera == .back ? .back : .front, of: input)
                guard let path = addAudio(from: port, to: session) else { break }
                audioPaths.append(path)
                sides[ObjectIdentifier(path.output)] = camera
            }
            if audioPaths.count == CameraPosition.allCases.count {
                isAudioSplit = true
                stateLock.withLock { outputSides = sides }
                Diagnostics.shared.log("sound", "microphone wired for front and back")
                return
            }
            Diagnostics.shared.log("sound", "front and back connections refused, \(audioPaths.count) added")
            removeAudio(from: session)
            stateLock.withLock { sidePorts = false }
        }
        let port = audioPort(.unspecified, of: input) ?? input.ports.first { $0.mediaType == .audio }
        if let path = addAudio(from: port, to: session) {
            audioPaths = [path]
            stateLock.withLock { outputSides = [ObjectIdentifier(path.output): nil] }
        }
    }

    private func addAudio(from port: AVCaptureInput.Port?, to session: AVCaptureSession) -> AudioPath? {
        let output = AVCaptureAudioDataOutput()
        output.setSampleBufferDelegate(self, queue: outputQueue)
        guard let port, session.canAddOutput(output) else { return nil }
        session.addOutputWithNoConnections(output)
        let connection = AVCaptureConnection(inputPorts: [port], output: output)
        guard session.canAddConnection(connection) else {
            session.removeOutput(output)
            return nil
        }
        session.addConnection(connection)
        connection.isEnabled = audioWanted
        return AudioPath(output: output, connection: connection)
    }

    private func removeAudio(from session: AVCaptureSession) {
        for path in audioPaths {
            session.removeConnection(path.connection)
            session.removeOutput(path.output)
        }
        audioPaths = []
        isAudioSplit = false
        stateLock.withLock { outputSides = [:] }
    }

    // MARK: Photo outputs

    /// One photo output per camera in use, wired by hand like the video outputs: those that are missing. All or
    /// none: a camera without one would leave the photo half taken.
    private func attachPhotoOutputs(to session: AVCaptureSession) {
        let missing = videoPorts.filter { photoOutputs[$0.key] == nil }
        guard !missing.isEmpty else { return }
        session.beginConfiguration()
        var added = photoOutputs
        var complete = true
        for (camera, port) in missing {
            let output = AVCapturePhotoOutput()
            guard session.canAddOutput(output) else {
                complete = false
                break
            }
            session.addOutputWithNoConnections(output)
            let connection = AVCaptureConnection(inputPorts: [port], output: output)
            guard session.canAddConnection(connection) else {
                session.removeOutput(output)
                complete = false
                break
            }
            session.addConnection(connection)
            if connection.isVideoMirroringSupported {
                connection.automaticallyAdjustsVideoMirroring = false
                connection.isVideoMirrored = false
            }
            // Quality prioritisation and zero shutter lag keep a heavier pipeline alive the whole time.
            output.maxPhotoQualityPrioritization = .balanced
            added[camera] = PhotoPath(output: output, connection: connection)
        }
        if !complete {
            for path in added.values {
                session.removeConnection(path.connection)
                session.removeOutput(path.output)
            }
            added = [:]
            Diagnostics.shared.log("photo", "photo outputs cannot be added")
        }
        session.commitConfiguration()
        photoOutputs = added
        publishPhotoState()
    }

    private func detachPhotoOutputs(
        of cameras: [CameraPosition] = CameraPosition.allCases,
        from session: AVCaptureSession,
        reason: String?
    ) {
        let cameras = cameras.filter { photoOutputs[$0] != nil }
        guard !cameras.isEmpty else { return }
        session.beginConfiguration()
        for camera in cameras {
            guard let path = photoOutputs.removeValue(forKey: camera) else { continue }
            session.removeConnection(path.connection)
            session.removeOutput(path.output)
        }
        session.commitConfiguration()
        publishPhotoState()
        if let reason {
            Diagnostics.shared.log("photo", "photo outputs removed: \(reason)")
        }
    }

    private func publishPhotoState() {
        let ready = !photoOutputs.isEmpty
        stateLock.withLock { photoReady = ready }
    }

    /// The largest photo within the limit the active format of each device allows; a format change makes the
    /// old value invalid.
    private func configurePhotoDimensions(limit: Int?) {
        for (camera, path) in photoOutputs {
            if path.output.isZeroShutterLagSupported, path.output.isZeroShutterLagEnabled {
                path.output.isZeroShutterLagEnabled = false
            }
            guard let device = captureDevice(camera, second: sessionSecond) else { continue }
            let sizes = device.activeFormat.supportedMaxPhotoDimensions
            let pixels = sizes.map { Int($0.width) * Int($0.height) }
            guard let index = PhotoResolution.pick(from: pixels, limit: limit) else { continue }
            let best = sizes[index]
            let current = path.output.maxPhotoDimensions
            if current.width != best.width || current.height != best.height {
                path.output.maxPhotoDimensions = best
            }
        }
    }

    var hasPhotoOutputs: Bool {
        stateLock.withLock { photoReady }
    }

    func capturePhotos(
        of cameras: [CameraPosition],
        turns: [CameraPosition: Int],
        position: Position?,
        completion: @escaping @Sendable (PhotoOutcome) -> Void
    ) {
        sessionQueue.async {
            guard !self.holdsPhoto() else {
                self.sessionQueue.asyncAfter(deadline: .now() + 0.05) {
                    self.capturePhotos(of: cameras, turns: turns, position: position, completion: completion)
                }
                return
            }
            let queue = self.outputQueue
            guard let session = self.session, session.isRunning, !cameras.isEmpty else {
                queue.async { completion(.unsupported) }
                return
            }
            // A photo held for the cameras can find them taken away by now, with the app left say.
            guard !session.isInterrupted else {
                queue.async { completion(.failed("the session is interrupted")) }
                return
            }
            var shots: [(camera: CameraPosition, path: PhotoPath, settings: AVCapturePhotoSettings)] = []
            for camera in cameras {
                let angle = CGFloat((((turns[camera] ?? 0) % 4) + 4) % 4 * 90)
                guard
                    let path = self.photoOutputs[camera],
                    path.output.availablePhotoCodecTypes.contains(.hevc),
                    path.connection.isVideoRotationAngleSupported(angle)
                else {
                    queue.async { completion(.unsupported) }
                    return
                }
                path.connection.videoRotationAngle = angle
                let settings = AVCapturePhotoSettings(format: [AVVideoCodecKey: AVVideoCodecType.hevc])
                settings.flashMode = .off
                if let position {
                    settings.metadata[kCGImagePropertyGPSDictionary as String] = position.gpsProperties
                }
                let size = path.output.maxPhotoDimensions
                if size.width > 0, size.height > 0 {
                    settings.maxPhotoDimensions = size
                }
                // Anything above speed lets the photo change a locked exposure.
                let isHeld = self.inputs[camera].map { self.heldExposures[$0.device.uniqueID] != nil } ?? false
                settings.photoQualityPrioritization = isHeld ? .speed : path.output.maxPhotoQualityPrioritization
                Diagnostics.shared.log(
                    "photo",
                    "request \(camera.rawValue) max \(size.width)x\(size.height) "
                        + "quality \(settings.photoQualityPrioritization.rawValue)"
                )
                shots.append((camera, path, settings))
            }
            let id = UUID()
            let batch = PhotoBatch(cameras: cameras) { [weak self] outcome in
                if let self {
                    sessionQueue.async { self.photoDelegates[id] = nil }
                }
                queue.async { completion(outcome) }
            }
            let delegates = shots.map { PhotoDelegate(camera: $0.camera, batch: batch) }
            // The photo output does not keep its delegate alive.
            self.photoDelegates[id] = delegates
            for (shot, delegate) in zip(shots, delegates) {
                shot.path.output.capturePhoto(with: shot.settings, delegate: delegate)
            }
            self.sessionQueue.asyncAfter(deadline: .now() + 30) { self.photoDelegates[id] = nil }
        }
    }

    /// Right after the cameras start, after a lens change say, exposure, white balance and focus are still on their
    /// way: a photo asked for then is held until they are there, for a second at most. Session queue.
    private func holdsPhoto() -> Bool {
        let now = CACurrentMediaTime()
        let running = now - startedAt
        let isAdjusting = inputs.values.contains { input in
            let device = input.device
            return device.isAdjustingExposure || device.isAdjustingWhiteBalance || device.isAdjustingFocus
        }
        if running < 1, running < 0.5 || isAdjusting {
            photoHeldSince = photoHeldSince ?? now
            return true
        }
        if let since = photoHeldSince {
            photoHeldSince = nil
            let way = isAdjusting ? ", not settled" : ""
            Diagnostics.shared.log("zoom", String(format: "photo held %.2f s for the cameras", now - since) + way)
        }
        return false
    }

    // MARK: Frame rate

    func capFrameRate(_ rate: Int?) {
        sessionQueue.async {
            guard self.activeRate > 0 else { return }
            self.appliedKey = nil
            let target = rate.map { min($0, self.activeRate) } ?? self.activeRate
            for device in self.sessionDevices {
                let supported = device.activeFormat.videoSupportedFrameRateRanges.contains {
                    $0.minFrameRate <= Double(target) && Double(target) <= $0.maxFrameRate
                }
                guard supported, (try? device.lockForConfiguration()) != nil else {
                    Diagnostics.shared.log("thermal", "frame rate \(target) not applied to \(device.localizedName)")
                    continue
                }
                let duration = CMTime(value: 1, timescale: CMTimeScale(target))
                // Keep minimum and maximum consistent step by step: slower sets the longer duration first.
                if duration > device.activeVideoMinFrameDuration {
                    device.activeVideoMaxFrameDuration = duration
                    device.activeVideoMinFrameDuration = duration
                } else {
                    device.activeVideoMinFrameDuration = duration
                    device.activeVideoMaxFrameDuration = duration
                }
                // The shutter of a locked exposure depends on the length of a frame.
                let id = device.uniqueID
                if self.holdChecks[id] == nil, let held = self.heldExposures[id],
                   let exposure = self.appliedExposures[id]
                {
                    self.hold(device, at: held.exposure, bias: self.bias(of: exposure, on: device))
                }
                device.unlockForConfiguration()
            }
            Diagnostics.shared.log("thermal", "frame rate \(target) fps")
        }
    }

    // MARK: Torch

    func setTorch(_ isOn: Bool) {
        sessionQueue.async {
            self.torchControl.set(isOn)
            self.applyTorch()
        }
    }

    /// Brings the one light of the phone in line with what is wanted and says how it stands. It is a property of the
    /// back camera, not of the session: it also has to go off when that camera is no longer in use. Session queue.
    private func applyTorch() {
        guard let device = backDevice(sessionBack), device.hasTorch else {
            report(torch: torchControl.update(hasTorch: false, isInUse: false, isRunning: false, isAvailable: false))
            return
        }
        var state = torchControl.update(
            hasTorch: true,
            isInUse: inputs[.back] != nil,
            // A session that failed or found no format is stopped.
            isRunning: session?.isRunning == true,
            isAvailable: device.isTorchAvailable && device.isTorchModeSupported(.on)
        )
        if state == .on || device.torchMode != .off {
            do {
                try device.lockForConfiguration()
                defer { device.unlockForConfiguration() }
                if state == .on {
                    try device.setTorchModeOn(level: AVCaptureDevice.maxAvailableTorchLevel)
                } else if device.isTorchModeSupported(.off) {
                    device.torchMode = .off
                }
            } catch {
                torchControl.set(false)
                if state == .on {
                    state = .off
                }
                Diagnostics.shared.log("torch", "not set: \(error.localizedDescription)")
            }
        }
        report(torch: state)
    }

    private func report(torch: TorchState) {
        if torch != torchState {
            torchState = torch
            Diagnostics.shared.log("torch", "\(torch)")
        }
        outputQueue.async { self.sink?.receive(.torch(torch)) }
    }

    // MARK: Zoom

    /// A pinch asks for a new value with every movement: the session queue takes the latest.
    func setZoom(_ factors: [CameraPosition: Double], ramps: Bool) {
        let isWaiting = stateLock.withLock {
            let isWaiting = zoomPending
            if factors[.back] != wantedZoom[.back] {
                zoomAsked = CACurrentMediaTime()
            }
            wantedZoom = factors
            zoomRamps = ramps
            zoomPending = true
            return isWaiting
        }
        guard !isWaiting else { return }
        sessionQueue.async { self.applyZoom() }
    }

    private func applyZoom() {
        let (wanted, ramps, holdsBack) = stateLock.withLock {
            zoomPending = false
            return (wantedZoom, zoomRamps, holdsBackZoom)
        }
        for (camera, input) in inputs {
            // The camera that is about to leave must not jump to the zoom of the next lens.
            guard camera != .back || !holdsBack else { continue }
            let device = input.device
            // Outside of what the format takes the device raises an exception.
            let limits = zoomLimits(of: device)
            let raw = wanted[camera].map { $0 / baseZoom(camera) } ?? 1
            let factor = CGFloat(max(limits.lowerBound, min(raw, limits.upperBound)))
            if device.isRampingVideoZoom {
                guard rampTargets[camera] != factor else { continue }
            } else {
                guard factor != device.videoZoomFactor else { continue }
            }
            guard (try? device.lockForConfiguration()) != nil else {
                Diagnostics.shared.log("zoom", "\(device.localizedName) is locked")
                continue
            }
            if ramps, session?.isRunning == true {
                device.ramp(toVideoZoomFactor: factor, withRate: 8)
            } else {
                device.cancelVideoZoomRamp()
                device.videoZoomFactor = factor
            }
            rampTargets[camera] = factor
            device.unlockForConfiguration()
        }
    }

    /// What a camera of the session shows at a device zoom of 1, relative to the wide lens; `back` for the back camera
    /// that is to come. A virtual camera counts from its widest lens.
    private func baseZoom(_ camera: CameraPosition, back: BackCamera? = nil) -> Double {
        let lens = camera == .back ? (back ?? sessionBack).lenses.first : sessionSecond.lens
        return lens.flatMap { lensFactors[$0] } ?? 1
    }

    /// The device is locked.
    private func ramp(_ device: AVCaptureDevice, to factor: CGFloat, over duration: Double) {
        if let rate = ZoomRamp.rate(from: Double(device.videoZoomFactor), to: Double(factor), over: duration) {
            device.ramp(toVideoZoomFactor: factor, withRate: Float(rate))
        } else {
            device.videoZoomFactor = factor
        }
    }

    /// Before another back camera takes over, the running camera zooms towards what is wanted while it still delivers.
    /// The preview carries that on through the exchange, see `LensGlide`, and the new camera starts where it ends.
    private func leave(for camera: BackCamera, on session: AVCaptureSession) {
        stateLock.withLock { arrivalOutput = nil }
        guard sessionBack != camera, session.isRunning, let old = inputs[.back]?.device else { return }
        let base = baseZoom(.back)
        let limits = zoomLimits(of: old)
        let current = Double(old.videoZoomFactor) * base
        let wanted = stateLock.withLock { wantedZoom[.back] } ?? current
        let goal = LensGlide.leave(
            from: current,
            to: wanted,
            old: limits.lowerBound * base ... limits.upperBound * base
        )
        let factor = CGFloat(max(limits.lowerBound, min(goal / base, limits.upperBound)))
        var moves = false
        if abs(factor - old.videoZoomFactor) > 0.01, (try? old.lockForConfiguration()) != nil {
            moves = true
        }
        let leaving = LensLeave(
            from: current,
            to: moves ? Double(factor) * base : current,
            began: now.seconds,
            duration: moves ? LensGlide.leaveTime : 0
        )
        outputQueue.async { self.sink?.receive(.lensLeaving(leaving)) }
        guard moves else { return }
        // The ramp can change the lens of a virtual camera: that is part of the exchange and not timed.
        stateLock.withLock { zoomAsked = 0 }
        ramp(old, to: factor, over: LensGlide.leaveTime)
        old.unlockForConfiguration()
        // The exchange stops the pictures for a moment: they are to be on their way before.
        let waits = LensGlide.wait(for: leaving.to, from: leaving.from)
        let end = CACurrentMediaTime() + waits
        // The system may smooth the ramp: the preview is told where it really is.
        while CACurrentMediaTime() < end {
            let (zoom, time) = (Double(old.videoZoomFactor) * base, now.seconds)
            outputQueue.async { self.sink?.receive(.lensSeen(zoom: zoom, time: time)) }
            Thread.sleep(forTimeInterval: 1.0 / 120)
        }
        // Where it was when the exchange began, and where it was to go.
        let reached = Double(old.videoZoomFactor) * base
        let step = String(format: "zoom out %.2f to %.1f of %.1f", waits, reached, leaving.to)
        stateLock.withLock { change?.note(step) }
    }

    /// The change of the back camera is over with its first picture.
    private func awaitArrival() {
        let isAwaited = stateLock.withLock { change != nil }
        guard isAwaited, session?.isRunning == true, let output = outputs[.back] else {
            arrive()
            return
        }
        stateLock.withLock { arrivalOutput = ObjectIdentifier(output) }
        arrivals += 1
        let waiting = arrivals
        // In case no picture comes.
        sessionQueue.asyncAfter(deadline: .now() + 1) {
            if waiting == self.arrivals {
                self.arrive()
            }
        }
    }

    private func arrive() {
        arrivals += 1
        let (wasHeld, change) = stateLock.withLock {
            let held = holdsBackZoom
            holdsBackZoom = false
            arrivalOutput = nil
            let change = self.change
            self.change = nil
            if change != nil {
                // Nor is the lens the new camera takes for the zoom it starts at.
                zoomAsked = 0
            }
            return (held, change)
        }
        if let change {
            // The lens of a virtual camera settles a moment after its first picture.
            sessionQueue.asyncAfter(deadline: .now() + 0.5) {
                let lens = self.inputs[.back]?.device.activePrimaryConstituent
                let uses = lens.map { ", uses \(MultiCamFrameSource.shortName($0))" } ?? ""
                Diagnostics.shared.log("zoom", change.line + uses)
            }
        }
        if wasHeld {
            applyZoom()
        }
    }

    /// A step of the camera change on its way, if there is one.
    private func note(_ step: String, _ seconds: CFTimeInterval) {
        stateLock.withLock { change?.note(step, seconds) }
    }

    private func commit(_ session: AVCaptureSession) {
        let began = CACurrentMediaTime()
        session.commitConfiguration()
        let took = CACurrentMediaTime() - began
        // One inside another block takes no time of its own.
        if took > 0.005 {
            note("commit", took)
        }
    }

    private func logOnce(_ category: String, _ message: String) {
        if stateLock.withLock({ logged.insert(message).inserted }) {
            Diagnostics.shared.log(category, message)
        }
    }

    /// Which virtual camera runs the main picture, or why none does: each answer is said once.
    private func logChoice(_ request: SourceRequest) {
        guard let device = inputs[.back]?.device else { return }
        let other = request.second.rawValue
        let text: String
        if device.isVirtualDevice {
            text = "virtual camera \(Self.shortName(device))"
        } else if virtualDevices.isEmpty {
            text = "no virtual camera: the phone has none"
        } else if virtualCameras(mode: request.mode, second: request.second).isEmpty {
            text = "no virtual camera: none runs with \(other)"
        } else if request.virtual.isEmpty {
            text = "no virtual camera: none has \(request.lens.rawValue) and leaves \(other) free"
        } else {
            let reasons = request.virtual.map { candidates in
                let name = virtualDevices[candidates.camera].map(Self.shortName) ?? candidates.camera.name
                let like = CameraOutput.covering(asked(of: candidates.camera, request))
                let why = switch outcome(of: candidates.limited(to: like), request) {
                case _ where unusable.contains(candidates.camera): "cannot run"
                case .refuses: "has no such format within the budget"
                case .takes: "gives less than one of its lenses alone"
                case .untried: "was not taken"
                }
                return "\(name) \(why)"
            }
            text = "no virtual camera: \(reasons.joined(separator: ", "))"
        }
        logOnce("zoom", text)
    }

    private func zoomLimits(of device: AVCaptureDevice) -> ClosedRange<Double> {
        let lowest = Double(device.minAvailableVideoZoomFactor)
        let highest = Double(min(device.maxAvailableVideoZoomFactor, device.activeFormat.videoMaxZoomFactor))
        return lowest ... max(lowest, highest)
    }

    // MARK: Exposure

    /// A drag asks for a new value with every movement: the session queue takes the latest.
    func setExposures(_ exposures: [CameraPosition: CameraExposure]) {
        let isWaiting = stateLock.withLock {
            let isWaiting = exposuresPending
            wantedExposures = exposures
            exposuresPending = true
            return isWaiting
        }
        guard !isWaiting else { return }
        sessionQueue.async { self.applyExposures() }
    }

    private func applyExposures() {
        let wanted = stateLock.withLock {
            exposuresPending = false
            return wantedExposures
        }
        for (camera, input) in inputs {
            let device = input.device
            let id = device.uniqueID
            let exposure = wanted[camera] ?? .auto
            let last = appliedExposures[id]
            guard exposure != last else { continue }
            guard (try? device.lockForConfiguration()) != nil else {
                Diagnostics.shared.log("exposure", "\(device.localizedName) is locked")
                continue
            }
            if last == nil || exposure.point != last?.point || exposure.tap != last?.tap {
                meter(device, for: exposure)
            }
            // A camera that cannot be set by hand does not take its lock along to another format: it measures again and
            // its bias makes up for the difference, see `checkSettled`.
            let measuresAgain = last == nil && exposure.isLocked && heldExposures[id]?.tap == exposure.tap
                && !device.isExposureModeSupported(.custom)
            if measuresAgain {
                heldExposures[id]?.offset = 0
                if device.isExposureModeSupported(.continuousAutoExposure) {
                    device.exposureMode = .continuousAutoExposure
                }
            }
            let bias = bias(of: exposure, on: device, offset: heldExposures[id]?.offset ?? 0)
            if device.exposureTargetBias != bias {
                device.setExposureTargetBias(bias, completionHandler: nil)
            }
            if !measuresAgain, holdChecks[id] == nil, let held = heldExposures[id] {
                hold(device, at: held.exposure, bias: bias)
            }
            device.unlockForConfiguration()
            appliedExposures[id] = exposure
            if exposure.isLocked, measuresAgain || heldExposures[id] == nil {
                holdWhenSettled(id, tap: exposure.tap)
            }
        }
    }

    private func bias(of exposure: CameraExposure, on device: AVCaptureDevice, offset: Double = 0) -> Float {
        max(device.minExposureTargetBias, min(Float(exposure.bias + offset), device.maxExposureTargetBias))
    }

    /// Focus and metering at the tapped place, or back to what the camera does on its own. The device is locked.
    private func meter(_ device: AVCaptureDevice, for exposure: CameraExposure) {
        let id = device.uniqueID
        guard exposure.point != nil || focusedTaps[id] != nil else { return }
        if heldExposures[id]?.tap != exposure.tap {
            heldExposures[id] = nil
        }
        let point = exposure.point.map { CGPoint(x: $0.x, y: $0.y) } ?? CGPoint(x: 0.5, y: 0.5)
        // A format change in between, as at the start of a recording, must not make the camera hunt again.
        let isFocused = exposure.point != nil && focusedTaps[id] == exposure.tap && device.focusMode == .locked
        let focus: AVCaptureDevice.FocusMode = exposure.point == nil ? .continuousAutoFocus : .autoFocus
        if !isFocused, device.isFocusPointOfInterestSupported, device.isFocusModeSupported(focus) {
            device.focusPointOfInterest = point
            device.focusMode = focus
        }
        if heldExposures[id] == nil, device.isExposureModeSupported(.continuousAutoExposure) {
            // A face elsewhere in the picture would win against the tapped place.
            if exposure.point == nil {
                device.automaticallyAdjustsFaceDrivenAutoExposureEnabled = true
            } else {
                device.automaticallyAdjustsFaceDrivenAutoExposureEnabled = false
                device.isFaceDrivenAutoExposureEnabled = false
            }
            if device.isExposurePointOfInterestSupported {
                device.exposurePointOfInterest = point
            }
            device.exposureMode = .continuousAutoExposure
        }
        device.isSubjectAreaChangeMonitoringEnabled = exposure.point != nil && !exposure.isLocked
        if exposure.point == nil {
            focusedTaps[id] = nil
            Diagnostics.shared.log("exposure", "\(device.localizedName) automatic")
        } else {
            focusedTaps[id] = exposure.tap
            let place = String(format: "%.2f %.2f", point.x, point.y)
            let focusText = device.isFocusPointOfInterestSupported ? (isFocused ? "kept" : "new") : "fixed"
            Diagnostics.shared.log("exposure", "\(device.localizedName) at \(place), focus \(focusText)")
        }
    }

    // MARK: Exposure lock

    /// A camera needs a moment to focus and measure at a new place; what it found then is what stays. One check
    /// runs per device: a later tap or a format change only moves its times.
    private func holdWhenSettled(_ id: String, tap: Int) {
        let now = CACurrentMediaTime()
        let isChecking = holdChecks[id] != nil
        holdChecks[id] = HoldCheck(tap: tap, earliest: now + 0.3, latest: now + 2)
        if !isChecking {
            checkSettled(id)
        }
    }

    private func checkSettled(_ id: String) {
        sessionQueue.asyncAfter(deadline: .now() + 0.1) {
            guard let check = self.holdChecks[id] else { return }
            guard let device = self.inputs.values.first(where: { $0.device.uniqueID == id })?.device,
                  let exposure = self.appliedExposures[id], exposure.isLocked, exposure.tap == check.tap
            else {
                self.holdChecks[id] = nil
                return
            }
            let now = CACurrentMediaTime()
            let isSettled = !device.isAdjustingFocus && !device.isAdjustingExposure
            guard now >= check.earliest, isSettled || now >= check.latest,
                  (try? device.lockForConfiguration()) != nil
            else {
                self.checkSettled(id)
                return
            }
            defer { device.unlockForConfiguration() }
            self.holdChecks[id] = nil
            let time = device.exposureDuration.seconds
            let iso = Double(device.iso)
            guard time > 0, iso > 0 else {
                Diagnostics.shared.log("exposure", "\(device.localizedName) has nothing to lock")
                return
            }
            let bias = self.bias(of: exposure, on: device)
            if device.focusMode != .locked, device.isFocusModeSupported(.locked) {
                device.focusMode = .locked
            }
            if var held = self.heldExposures[id], held.tap == exposure.tap {
                // Measured again after a format change: locked first, then moved to what it was locked at before.
                held.offset = held.exposure.correction(duration: time, iso: iso, bias: Double(bias))
                self.heldExposures[id] = held
                self.hold(device, at: held.exposure, bias: bias)
                let corrected = self.bias(of: exposure, on: device, offset: held.offset)
                device.setExposureTargetBias(corrected, completionHandler: nil)
                let change = String(format: "%.2f", held.offset)
                Diagnostics.shared.log("exposure", "\(device.localizedName) locked again, \(change) EV")
                return
            }
            let held = LockedExposure(duration: time, iso: iso, bias: Double(bias))
            self.heldExposures[id] = HeldExposure(tap: exposure.tap, exposure: held)
            self.hold(device, at: held, bias: bias)
            let values = String(format: "1/%.0f s ISO %.0f", 1 / time, iso)
            let way = isSettled ? "" : ", not settled"
            Diagnostics.shared.log("exposure", "\(device.localizedName) locked at \(values)\(way)")
        }
    }

    /// Shutter and sensitivity are set by hand: that is the only way to take them along to another format. The bias
    /// has no effect on them then, so it is worked into the values. A virtual camera can only be locked, where the bias
    /// does work. The device is locked; values outside of its limits raise an exception.
    private func hold(_ device: AVCaptureDevice, at held: LockedExposure, bias: Float) {
        guard device.isExposureModeSupported(.custom) else {
            if device.isExposureModeSupported(.locked) {
                device.exposureMode = .locked
            }
            return
        }
        let format = device.activeFormat
        let shortest = format.minExposureDuration
        // Longer than a frame would slow the camera down.
        let frame = CMTimeMinimum(format.maxExposureDuration, device.activeVideoMinFrameDuration)
        let longest = CMTimeMaximum(shortest, frame)
        let limits = LockedExposure.Limits(
            duration: shortest.seconds ... longest.seconds,
            iso: Double(format.minISO) ... Double(format.maxISO)
        )
        let settings = held.settings(bias: Double(bias), within: limits)
        let time = CMTime(seconds: settings.duration, preferredTimescale: 1_000_000_000)
        let duration = CMTimeMaximum(shortest, CMTimeMinimum(time, longest))
        let iso = max(format.minISO, min(Float(settings.iso), format.maxISO))
        device.setExposureModeCustom(duration: duration, iso: iso, completionHandler: nil)
    }

    /// What each camera really runs, for the diagnostics export: the only way to see it without a debugger.
    private func logState() {
        for camera in CameraPosition.allCases {
            guard let input = inputs[camera] else { continue }
            let device = input.device
            let format = device.activeFormat
            let size = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
            let rate = device.activeVideoMinFrameDuration
            let fps = rate.value > 0 ? Int(Int64(rate.timescale) / rate.value) : 0
            let photos = format.supportedMaxPhotoDimensions.map { "\($0.width)x\($0.height)" }.joined(separator: " ")
            let stabilization = videoConnections[camera]?.activeVideoStabilizationMode.rawValue ?? -1
            var text = "\(camera.rawValue) \(device.localizedName) \(size.width)x\(size.height) \(fps) fps"
            text += " binned \(format.isVideoBinned) fov \(Int(format.videoFieldOfView))"
            text += " maxRate \(Int(format.videoSupportedFrameRateRanges.map(\.maxFrameRate).max() ?? 0))"
            text += " hdr \(device.isVideoHDREnabled) color \(device.activeColorSpace.rawValue)"
            text += " stabilization \(stabilization) bestPhoto \(format.isHighestPhotoQualitySupported)"
            let limits = zoomLimits(of: device)
            text += " zoom to \(limits.upperBound) photoSizes \(photos)"
            logOnce("state", text)
            let binned = device.formats.filter { $0.isVideoBinned && $0.isMultiCamSupported }.map { format in
                let size = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
                let top = Int(format.videoSupportedFrameRateRanges.map(\.maxFrameRate).max() ?? 0)
                return "\(size.width)x\(size.height)@\(top)"
            }
            logOnce("state", "\(camera.rawValue) binned multicam formats \(Set(binned).sorted())")
            if let path = photoOutputs[camera] {
                let output = path.output
                let size = output.maxPhotoDimensions
                var photo = "\(camera.rawValue) photo output \(size.width)x\(size.height)"
                photo += " prioritization \(output.maxPhotoQualityPrioritization.rawValue)"
                photo += " zsl \(output.isZeroShutterLagSupported)/\(output.isZeroShutterLagEnabled)"
                photo += " responsive \(output.isResponsiveCaptureEnabled)"
                logOnce("state", photo)
            }
        }
    }

    private func cost(of session: AVCaptureSession) -> Double? {
        (session as? AVCaptureMultiCamSession).map { Double($0.hardwareCost) }
    }

    private func pressureCost(of session: AVCaptureSession) -> Double? {
        (session as? AVCaptureMultiCamSession).map { Double($0.systemPressureCost) }
    }

    private func logCost(_ label: String, hardware: Double?, pressure: Double?) {
        let hardwareText = hardware.map { String(format: "%.2f", $0) } ?? "-"
        let pressureText = pressure.map { String(format: "%.2f", $0) } ?? "-"
        Diagnostics.shared.log("cost", "\(label) hardware \(hardwareText) pressure \(pressureText)")
    }

    func setAudio(_ sound: SoundSource?) {
        sessionQueue.async {
            self.audioWanted = sound != nil
            if let sound, let session = self.session {
                // The session was wired for it in advance; only a route that changed since makes this do anything.
                self.wireAudio(session, split: sound == .frontAndBack)
                let inputs = AVAudioSession.sharedInstance().currentRoute.inputs
                Diagnostics.shared.log("sound", "route \(inputs.map(\.portType.rawValue))")
            }
            for path in self.audioPaths {
                path.connection.isEnabled = self.audioWanted
            }
        }
    }

    func probe(second: SecondSource, completion: @escaping @Sendable ([CapabilityEntry]) -> Void) {
        sessionQueue.async {
            let back = self.formats(for: .back)
            let other = self.secondFormats(second)
            let availability = self.availability(of: second)
            var reason = "no format"
            if !self.isMultiCamSupported {
                reason = "no multi-cam"
            } else if availability == .noDevice {
                reason = "no device"
            } else if availability == .notTogether {
                reason = "not together"
            }
            let usable = self.isMultiCamSupported && availability == .available
            var session = usable ? self.buildSession(mode: .dual, camera: .back, second: second) : nil
            self.appliedKey = nil
            if let session {
                // The table describes the cameras; the photo outputs are weighed when a format is applied.
                self.detachPhotoOutputs(from: session, reason: "probe")
            }
            if let session, session.isRunning {
                session.stopRunning()
            }
            // The table describes the wide lens.
            session = session.flatMap {
                self.showing(
                    .wide,
                    on: $0,
                    format: back.first(where: \.isMultiCamSupported),
                    mode: .dual,
                    camera: .back,
                    second: second
                )
            }
            var entries: [CapabilityEntry] = []
            for range in DynamicRange.allCases {
                for rung in Rung.ladder {
                    let candidates = FormatSelector.dualCandidates(rung: rung, range: range, back: back, front: other)
                    var entry = CapabilityEntry(mode: .dual, range: range, rung: rung, supported: false, second: second)
                    entry.reason = reason
                    if let session {
                        for candidate in candidates {
                            guard self.set(candidate.pair, on: session) else {
                                entry.reason = "format rejected"
                                continue
                            }
                            let cost = self.cost(of: session) ?? 0
                            let pressure = self.pressureCost(of: session) ?? 0
                            let front = candidate.pair.front.map { "\($0.width)x\($0.height)" } ?? "-"
                            self.logCost(
                                "probe \(range.rawValue) \(rung.label) \(second.rawValue) \(front)",
                                hardware: cost,
                                pressure: pressure
                            )
                            entry.hardwareCost = cost
                            entry.pair = candidate.pair
                            if cost > 1 {
                                entry.reason = "hardware cost"
                                continue
                            }
                            if pressure > 1 {
                                entry.reason = "system pressure"
                                continue
                            }
                            entry.supported = true
                            entry.reason = nil
                            break
                        }
                    }
                    entries.append(entry)
                }
            }
            let rows = entries
            self.outputQueue.async { completion(rows) }
        }
    }

    /// The first candidate whose pair the session accepts within the hardware and pressure budget, and the cameras
    /// it stabilizes. `like` is that of the recording's format: a preview is only taken with exactly the same.
    private func firstUsable(
        _ candidates: [Candidate],
        on session: AVCaptureSession,
        request: SourceRequest,
        like: Set<CameraPosition>? = nil
    ) -> (entry: CapabilityEntry, stabilized: Set<CameraPosition>)? {
        formats: for candidate in candidates {
            let asked = like ?? stabilizable(candidate, sessionBack, request)
            let key = key(candidate, request, sessionBack, stabilizing: asked)
            for stabilizing in StabilizationPolicy.attempts(asked) {
                // A new format invalidates the photo sizes: wire the photo outputs again for each candidate.
                detachPhotoOutputs(from: session, reason: nil)
                guard set(candidate.pair, on: session, stabilizing: stabilizing) else { continue formats }
                let bare = "apply \(candidate.pair.range.rawValue) \(candidate.rung.label) without photo outputs"
                logCost(bare, hardware: self.cost(of: session), pressure: pressureCost(of: session))
                attachPhotoOutputs(to: session)
                configurePhotoDimensions(limit: request.photoPixelLimit)
                var cost = cost(of: session)
                var pressure = pressureCost(of: session)
                let standard = PhotoResolution.mp12.pixelLimit
                var limit = request.photoPixelLimit
                if !photoOutputs.isEmpty, (cost ?? 0) > 1 || (pressure ?? 0) > 1,
                   request.photoPixelLimit.map({ $0 > (standard ?? 0) }) ?? true
                {
                    // Larger photos than the cameras can spare: back to the standard size before giving them up.
                    logCost("apply with large photos", hardware: cost, pressure: pressure)
                    limit = standard
                    configurePhotoDimensions(limit: standard)
                    cost = self.cost(of: session)
                    pressure = pressureCost(of: session)
                }
                if !photoOutputs.isEmpty, (cost ?? 0) > 1 || (pressure ?? 0) > 1 {
                    // The photo outputs must not cost a format: it runs without them and photos use the frame grab.
                    logCost("apply with photo outputs", hardware: cost, pressure: pressure)
                    detachPhotoOutputs(from: session, reason: "cost")
                    cost = self.cost(of: session)
                    pressure = pressureCost(of: session)
                }
                let front = candidate.pair.front.map { "\($0.width)x\($0.height)" } ?? "-"
                let label = "apply \(candidate.pair.range.rawValue) \(candidate.rung.label)"
                logCost("\(label) \(request.second.rawValue) \(front)", hardware: cost, pressure: pressure)
                guard (cost ?? 0) <= 1, (pressure ?? 0) <= 1 else {
                    if !stabilizing.isEmpty {
                        Diagnostics.shared.log("stabilization", "\(candidate.rung.label) does not fit with it")
                    }
                    continue
                }
                known[key] = FormatVerdict(
                    usable: true,
                    hardwareCost: cost,
                    photoOutputs: !photoOutputs.isEmpty,
                    photoPixelLimit: limit,
                    stabilized: asked.isEmpty ? nil : stabilizedConnections
                )
                guard like == nil || stabilizedConnections == like else { continue formats }
                appliedKey = key
                return (entry(candidate, cost: cost, request: request), stabilizedConnections)
            }
            known[key] = .rejected
        }
        return nil
    }

    private func key(
        _ candidate: Candidate,
        _ request: SourceRequest,
        _ camera: BackCamera,
        stabilizing: Set<CameraPosition>
    ) -> FormatKey {
        FormatKey(
            mode: request.mode,
            singleCamera: request.singleCamera,
            second: request.second,
            photoPixelLimit: request.photoPixelLimit,
            candidate: candidate,
            camera: camera,
            stabilizing: stabilizing
        )
    }

    private func entry(_ candidate: Candidate, cost: Double?, request: SourceRequest) -> CapabilityEntry {
        CapabilityEntry(
            mode: request.mode,
            range: candidate.pair.range,
            rung: candidate.rung,
            supported: true,
            pair: candidate.pair,
            hardwareCost: cost,
            second: request.second
        )
    }

    private func photoPixels(_ candidate: Candidate, of camera: BackCamera, limit: Int?) -> Int? {
        guard let descriptor = candidate.pair.back, let device = backDevice(camera),
              device.formats.indices.contains(descriptor.index)
        else { return nil }
        let sizes = device.formats[descriptor.index].supportedMaxPhotoDimensions
        let pixels = sizes.map { Int($0.width) * Int($0.height) }
        return PhotoResolution.pick(from: pixels, limit: limit).map { pixels[$0] }
    }

    private func output(
        _ candidate: Candidate,
        of candidates: CameraCandidates,
        stabilized: Set<CameraPosition>,
        photoPixels: Int?,
        _ request: SourceRequest
    ) -> CameraOutput {
        let lighter = candidates.idlesLighter(after: candidate, stabilizing: stabilized) {
            hasStandardStabilization($0, $1, back: candidates.camera, for: request)
        }
        return CameraOutput(candidate, stabilized: stabilized, photoPixels: photoPixels, idlesLighter: lighter)
    }

    private func outcome(of candidates: CameraCandidates, _ request: SourceRequest) -> CameraOutcome {
        let camera = candidates.camera
        let pick = known.pick(from: candidates.plan) { candidate in
            key(candidate, request, camera, stabilizing: stabilizable(candidate, camera, request))
        }
        switch pick {
        case let .known(candidate, verdict):
            let photo = verdict.photoOutputs
                ? photoPixels(candidate, of: camera, limit: verdict.photoPixelLimit)
                : nil
            let stabilized = verdict.stabilized ?? []
            return .takes(output(candidate, of: candidates, stabilized: stabilized, photoPixels: photo, request))
        case .none:
            return .refuses
        case .unknown:
            return .untried
        }
    }

    /// All that each lens of a virtual camera could be asked for, the wide one first. A lens that cannot run alone
    /// gives up nothing in it.
    private func asked(of camera: BackCamera, _ request: SourceRequest) -> [CameraOutput] {
        request.singles(of: camera).compactMap { single in
            guard let lens = single.camera.lenses.first, let candidate = single.plan.first,
                  lens == .wide || canRun(lens, mode: request.mode, second: request.second)
            else { return nil }
            return output(
                candidate,
                of: single,
                stabilized: stabilizable(candidate, single.camera, request),
                photoPixels: photoPixels(candidate, of: single.camera, limit: request.photoPixelLimit),
                request
            )
        }
    }

    /// The back camera for this request as far as that is known, with the formats it is wanted for. Where one is yet
    /// to be tried, its first unknown format is what comes next.
    private func choose(_ request: SourceRequest) -> CameraCandidates {
        let lens = request.lensCandidates
        let virtual = request.virtual.filter { !unusable.contains($0.camera) }
        guard !virtual.isEmpty else { return lens }
        let reference = request.reference
        let pick = CameraPick.pick(
            virtual: virtual.count,
            asked: { asked(of: virtual[$0].camera, request) },
            virtualOutcome: { index, like in outcome(of: virtual[index].limited(to: like), request) },
            referenceOutcome: {
                // A lens that runs only as a part of a virtual camera takes any of them that has a format.
                request.lens == .wide || canRun(request.lens, mode: request.mode, second: request.second)
                    ? outcome(of: reference, request)
                    : .refuses
            }
        )
        switch pick {
        case let .virtual(index, like), let .tryVirtual(index, like):
            return virtual[index].limited(to: like)
        case .tryReference:
            // Where it could not be measured the wanted lens runs.
            return unusable.contains(reference.camera) ? lens : reference
        case .lens:
            return lens
        }
    }

    /// What is done next with what was found out before.
    private enum Step {
        case run(KnownRun)
        /// Nothing is known about this candidate yet; a preview is only taken with exactly the stabilization `like`.
        case measure(Candidate, on: BackCamera, like: Set<CameraPosition>?)
        case nothing
    }

    private func step(_ request: SourceRequest) -> Step {
        let chosen = choose(request)
        let camera = chosen.camera
        func targetKey(_ candidate: Candidate) -> FormatKey {
            key(candidate, request, camera, stabilizing: stabilizable(candidate, camera, request))
        }
        let target: Candidate
        let targetVerdict: FormatVerdict
        switch known.pick(from: chosen.plan, key: targetKey) {
        case let .known(candidate, verdict):
            (target, targetVerdict) = (candidate, verdict)
        case .none:
            return .nothing
        case .unknown:
            let new = chosen.plan.first { known[targetKey($0)] == nil }
            return new.map { Step.measure($0, on: camera, like: nil) } ?? .nothing
        }
        // What the connections took, not what was asked: a measured preview is tried and keyed with that.
        let stabilized = targetVerdict.stabilized ?? []
        var run = KnownRun(
            camera: camera,
            target: target,
            targetVerdict: targetVerdict,
            running: target,
            verdict: targetVerdict,
            key: targetKey(target)
        )
        if let previewPlan = chosen.previewPlan {
            let candidates = StabilizationPolicy.previews(
                previewPlan(target),
                stabilizing: stabilized,
                supports: { hasStandardStabilization($0, $1, back: camera, for: request) }
            )
            let pick = known.preview(from: candidates, stabilizing: stabilized) { candidate, cameras in
                key(candidate, request, camera, stabilizing: cameras)
            }
            switch pick {
            case let .known(lighter, lighterVerdict):
                run.running = lighter
                run.verdict = lighterVerdict
                run.key = key(lighter, request, camera, stabilizing: stabilized)
            case .none:
                break
            case .unknown:
                let new = candidates.first { known[key($0, request, camera, stabilizing: stabilized)] == nil }
                return new.map { Step.measure($0, on: camera, like: stabilized) } ?? .nothing
            }
        }
        return .run(run)
    }

    /// The same result as trying every candidate, looked up instead. When the back camera changes, what was never
    /// tried is tried on the running session first. Nil when the slow way has to do it.
    private func applyRunning(_ request: SourceRequest, on session: AVCaptureSession) -> AppliedFormat? {
        let tries = session.isRunning && inputs[.back] != nil && sessionBack != choose(request).camera
        var tried = false
        defer {
            if tried {
                CapabilityCache.save(known)
            }
        }
        // Each try adds to what is known: a virtual camera that does not fit, then the lens, then the preview.
        for _ in 0 ..< 8 {
            switch step(request) {
            case let .run(run):
                guard switchSession(session, to: run.running, on: run.camera, verdict: run.verdict, key: run.key)
                else { return nil }
                if tried {
                    logState()
                }
                return AppliedFormat(
                    target: entry(run.target, cost: run.targetVerdict.hardwareCost, request: request),
                    running: entry(run.running, cost: run.verdict.hardwareCost, request: request),
                    wasKnown: !tried,
                    stabilized: stabilizedConnections
                )
            case let .measure(candidate, camera, like):
                guard tries, tryRunning(candidate, on: camera, like: like, session: session, request: request)
                else { return nil }
                tried = true
            case .nothing:
                return nil
            }
        }
        return nil
    }

    /// One candidate tried on the running session: the front camera stays on the screen and the cost is read after the
    /// commit. True when it fits as it was asked for, which is then remembered; anything else is left to the slow way,
    /// which measures with the cameras stopped.
    private func tryRunning(
        _ candidate: Candidate,
        on camera: BackCamera,
        like: Set<CameraPosition>?,
        session: AVCaptureSession,
        request: SourceRequest
    ) -> Bool {
        let asked = like ?? stabilizable(candidate, camera, request)
        let key = key(candidate, request, camera, stabilizing: asked)
        let exchanges = sessionBack != camera
        appliedKey = nil
        session.beginConfiguration()
        detachPhotoOutputs(of: changing(to: candidate.pair, stabilizing: asked), from: session, reason: nil)
        let isExchanged = !exchanges || exchangeBack(to: camera, format: candidate.pair.back, on: session)
        let isSet = isExchanged && set(candidate.pair, on: session, stabilizing: asked)
        if isSet {
            attachPhotoOutputs(to: session)
            configurePhotoDimensions(limit: request.photoPixelLimit)
        } else {
            detachPhotoOutputs(from: session, reason: nil)
        }
        commit(session)
        guard isExchanged else {
            teardown()
            return false
        }
        if exchanges {
            startedAt = CACurrentMediaTime()
        }
        let cost = cost(of: session)
        let pressure = pressureCost(of: session)
        logCost("try \(candidate.pair.range.rawValue) \(candidate.rung.label)", hardware: cost, pressure: pressure)
        let fits = (cost ?? 0) <= 1 && (pressure ?? 0) <= 1
        // Too much system pressure ends in an interruption, not in an error.
        wasOverBudget = (cost ?? 0) > 1
        guard isSet, fits, !photoOutputs.isEmpty, like == nil || stabilizedConnections == like else { return false }
        known[key] = FormatVerdict(
            usable: true,
            hardwareCost: cost,
            photoOutputs: true,
            photoPixelLimit: request.photoPixelLimit,
            stabilized: asked.isEmpty ? nil : stabilizedConnections
        )
        appliedKey = key
        settle(candidate.pair)
        return true
    }

    /// One configuration block on the session as it is, running or not, with another back camera in it if asked for:
    /// stopping and starting the cameras is what makes a switch slow. False when the session did not take it; the
    /// format is then measured again.
    private func switchSession(
        _ session: AVCaptureSession,
        to candidate: Candidate,
        on camera: BackCamera,
        verdict: FormatVerdict,
        key: FormatKey
    ) -> Bool {
        let exchanges = inputs[.back] != nil && sessionBack != camera
        if appliedKey == key, !exchanges, devicesRun(candidate.pair) {
            return true
        }
        // An error of the hardware budget can have stopped it by the time the cost is read.
        let isRunning = session.isRunning
        appliedKey = nil
        session.beginConfiguration()
        let stabilizing = verdict.stabilized ?? []
        detachPhotoOutputs(of: changing(to: candidate.pair, stabilizing: stabilizing), from: session, reason: nil)
        let isExchanged = !exchanges || exchangeBack(to: camera, format: candidate.pair.back, on: session)
        let formatSet = isExchanged && set(candidate.pair, on: session, stabilizing: stabilizing)
        if formatSet, verdict.photoOutputs {
            attachPhotoOutputs(to: session)
            configurePhotoDimensions(limit: verdict.photoPixelLimit)
        } else {
            detachPhotoOutputs(from: session, reason: nil)
        }
        commit(session)
        guard isExchanged else {
            teardown()
            return false
        }
        if exchanges {
            startedAt = CACurrentMediaTime()
        }
        let cost = cost(of: session) ?? 0
        let pressure = pressureCost(of: session) ?? 0
        guard formatSet, cost <= 1, pressure <= 1, photoOutputs.isEmpty != verdict.photoOutputs else {
            wasOverBudget = isRunning && cost > 1
            known[key] = nil
            Diagnostics.shared.log("format", "known \(candidate.rung.label) was refused, measuring again")
            return false
        }
        appliedKey = key
        settle(candidate.pair)
        return true
    }

    /// Frames of the format before can still arrive for a moment.
    private func settle(_ pair: FormatPair) {
        let sizes = Dictionary(uniqueKeysWithValues: CameraPosition.allCases.compactMap { camera in
            pair.format(for: camera).map { (camera, Canvas(width: $0.width, height: $0.height)) }
        })
        let settling = Settling(
            until: CACurrentMediaTime() + 0.5,
            sizes: sizes,
            pixelFormat: PixelBuffers.pixelFormat(for: pair.range)
        )
        stateLock.withLock { self.settling = settling }
    }

    /// Another app can have changed a camera while this one was in the background.
    private func devicesRun(_ pair: FormatPair) -> Bool {
        let duration = CMTime(value: 1, timescale: CMTimeScale(pair.frameRate))
        return CameraPosition.allCases.allSatisfy { camera in
            guard let descriptor = pair.format(for: camera) else { return true }
            guard let device = captureDevice(camera, second: sessionSecond),
                  device.formats.indices.contains(descriptor.index)
            else { return false }
            return device.activeFormat == device.formats[descriptor.index]
                && device.activeVideoMinFrameDuration == duration
                && device.activeVideoMaxFrameDuration == duration
        }
    }

    func apply(_ request: SourceRequest, completion: @escaping @Sendable (AppliedFormat?) -> Void) {
        let requested = CACurrentMediaTime()
        stateLock.withLock {
            wantedZoom = request.zoom
            // What runs must not take the zoom of another lens by itself: it is handed over.
            if request.lens != requestedLens {
                holdsBackZoom = true
            }
            requestedLens = request.lens
        }
        sessionQueue.async {
            var result: AppliedFormat?
            var before: AVCaptureDevice?
            if self.session?.isRunning == true, let device = self.inputs[.back]?.device {
                before = device
                var change = CameraChange(from: Self.shortName(device), requested: requested)
                let waited = CACurrentMediaTime() - requested
                if waited > 0.05 {
                    change.note("waited", waited)
                }
                self.stateLock.withLock { self.change = change }
            }
            defer {
                let clock = self.session?.synchronizationClock
                self.stateLock.withLock { self.clock = clock }
                // A new format puts the light out.
                self.applyTorch()
                // Only another camera makes a change that is worth a line.
                let after = self.inputs[.back]?.device
                self.stateLock.withLock {
                    if let after, after.uniqueID != before?.uniqueID {
                        self.change?.to = Self.shortName(after)
                        self.change?.way = result.map { $0.wasKnown ? "known" : "measured" } ?? "failed"
                    } else {
                        self.change = nil
                    }
                }
                if result != nil {
                    self.logChoice(request)
                }
                self.awaitArrival()
                result?.zoomLimits = self.inputs.mapValues { self.zoomLimits(of: $0.device) }
                if self.inputs[.back] != nil {
                    result?.back = self.sessionBack
                    result?.backFactor = self.baseZoom(.back)
                }
                let result = result
                self.outputQueue.async { completion(result) }
            }
            let chosen = self.choose(request)
            // The lens runs only as a part of a virtual camera that takes no format: refused with the session as it is.
            guard chosen.camera.isVirtual || request.lens == .wide
                || self.canRun(request.lens, mode: request.mode, second: request.second)
            else { return }
            if let session = self.buildSession(
                mode: request.mode,
                camera: request.singleCamera,
                second: request.second,
                back: chosen.camera,
                format: chosen.plan.first?.pair.back
            ) {
                self.wireAudio(session, split: request.sound == .frontAndBack)
                self.leave(for: chosen.camera, on: session)
                if let switched = self.applyRunning(request, on: session) {
                    result = switched
                    self.applyExposures()
                    self.applyZoom()
                    if !session.isRunning {
                        session.startRunning()
                        self.startedAt = CACurrentMediaTime()
                    }
                    if request.stabilization {
                        self.logStabilization(session)
                    }
                    return
                }
            }
            result = self.applyMeasured(request)
            if result == nil {
                self.unusable = []
            }
        }
    }

    /// The session for the request, stopped, with the back camera that is to run it: cameras nothing is known about
    /// yet are measured for that, where the choice depends on them. Session queue.
    private func stoppedSession(_ request: SourceRequest) -> (AVCaptureSession, CameraCandidates)? {
        let wanted = request.lensCandidates.camera
        while true {
            let chosen = choose(request)
            let format = chosen.plan.first?.pair.back
            // What was just tried can have taken the session apart.
            var current = buildSession(
                mode: request.mode,
                camera: request.singleCamera,
                second: request.second,
                back: chosen.camera,
                format: format
            )
            if current?.isRunning == true {
                current?.stopRunning()
            }
            current = current.flatMap {
                showing(
                    chosen.camera,
                    on: $0,
                    format: format,
                    mode: request.mode,
                    camera: request.singleCamera,
                    second: request.second
                )
            }
            guard let session = current else {
                guard chosen.camera != wanted else { return nil }
                leaveOut(chosen.camera)
                continue
            }
            // With no virtual camera to choose there is nothing to find out before the formats are measured.
            guard !request.virtual.isEmpty, outcome(of: chosen, request) == .untried else { return (session, chosen) }
            appliedKey = nil
            _ = firstUsable(chosen.plan, on: session, request: request)
            if outcome(of: chosen, request) == .untried {
                // A format it did not take at all leaves nothing to remember.
                guard chosen.camera != wanted else { return (session, chosen) }
                leaveOut(chosen.camera)
            }
        }
    }

    private func leaveOut(_ camera: BackCamera) {
        unusable.insert(camera)
        Diagnostics.shared.log("zoom", "\(camera.name) cannot run")
    }

    /// The slow way: every candidate measured with the cameras stopped. Session queue.
    private func applyMeasured(_ request: SourceRequest) -> AppliedFormat? {
        defer { CapabilityCache.save(known) }
        guard let (session, chosen) = stoppedSession(request) else { return nil }
        wireAudio(session, split: request.sound == .frontAndBack)
        appliedKey = nil
        guard let first = firstUsable(chosen.plan, on: session, request: request) else { return nil }
        let target = first.entry
        let stabilized = first.stabilized
        var running = target
        if let previewPlan = chosen.previewPlan, let pair = target.pair {
            let all = previewPlan(Candidate(rung: target.rung, pair: pair))
            let candidates = StabilizationPolicy.previews(
                all,
                stabilizing: stabilized,
                supports: { hasStandardStabilization($0, $1, back: chosen.camera, for: request) }
            )
            let lighter = firstUsable(candidates, on: session, request: request, like: stabilized)
            if let lighter {
                running = lighter.entry
            } else if !candidates.isEmpty {
                // A refused lighter format leaves the session on it: back to the one a recording uses,
                // without photo outputs (their size belongs to the other format).
                detachPhotoOutputs(from: session, reason: "format change")
                _ = set(pair, on: session, stabilizing: stabilized)
                appliedKey = nil
            }
        }
        Diagnostics.shared.log("photo", photoOutputs.isEmpty ? "no photo outputs" : "photo outputs on")
        applyExposures()
        applyZoom()
        logState()
        session.startRunning()
        startedAt = CACurrentMediaTime()
        if request.stabilization {
            logStabilization(session)
        }
        return AppliedFormat(target: target, running: running, stabilized: stabilized)
    }

    func forgetFormats() {
        sessionQueue.async {
            self.known = KnownFormats()
            self.appliedKey = nil
            self.unusable = []
            self.stateLock.withLock { self.logged = [] }
        }
    }

    func stop(completion: (@Sendable () -> Void)?) {
        sessionQueue.async {
            self.torchControl.set(false)
            self.applyTorch()
            self.session?.stopRunning()
            if let completion {
                self.outputQueue.async(execute: completion)
            }
        }
    }
}

extension MultiCamFrameSource: AVCaptureVideoDataOutputSampleBufferDelegate,
    AVCaptureAudioDataOutputSampleBufferDelegate
{
    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from _: AVCaptureConnection) {
        if output is AVCaptureAudioDataOutput {
            // An output that a new wiring replaces delivers until the change is committed: its sound must not count as
            // the one from all around.
            guard let side = stateLock.withLock({ outputSides[ObjectIdentifier(output)] }) else { return }
            sink?.receive(AudioSample(buffer: sampleBuffer, side: side))
            return
        }
        guard
            let camera = stateLock.withLock({ outputCameras[ObjectIdentifier(output)] }),
            let buffer = CMSampleBufferGetImageBuffer(sampleBuffer)
        else { return }
        guard !isLeftover(buffer, camera: camera) else {
            Diagnostics.shared.count("captureDrop.oldFormat")
            return
        }
        let (arrives, isNewBack) = stateLock.withLock {
            let isAwaited = arrivalOutput == ObjectIdentifier(output)
            if isAwaited {
                arrivalOutput = nil
                change?.arrived(at: CACurrentMediaTime())
            } else if camera == .front {
                change?.sawFront(at: CACurrentMediaTime())
            }
            if camera == .back {
                backPictures.append(CACurrentMediaTime())
                if backPictures.count > 90 {
                    backPictures.removeFirst()
                }
            }
            let isNewBack = newBackOutput == ObjectIdentifier(output)
            if isNewBack {
                newBackOutput = nil
            }
            return (isAwaited, isNewBack)
        }
        if arrives {
            sessionQueue.async { self.arrive() }
        }
        if isNewBack {
            sink?.receive(.lensArrived)
        }
        sink?.receive(CameraFrame(
            camera: camera,
            buffer: buffer,
            time: CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        ))
    }

    private func isLeftover(_ buffer: CVPixelBuffer, camera: CameraPosition) -> Bool {
        guard let settling = stateLock.withLock({ self.settling }) else { return false }
        guard CACurrentMediaTime() < settling.until else {
            stateLock.withLock { self.settling = nil }
            return false
        }
        guard let size = settling.sizes[camera] else { return false }
        return CVPixelBufferGetWidth(buffer) != size.width || CVPixelBufferGetHeight(buffer) != size.height
            || CVPixelBufferGetPixelFormatType(buffer) != settling.pixelFormat
    }

    func captureOutput(_ output: AVCaptureOutput, didDrop sampleBuffer: CMSampleBuffer, from _: AVCaptureConnection) {
        guard output is AVCaptureVideoDataOutput else { return }
        let key = kCMSampleBufferAttachmentKey_DroppedFrameReason
        let reason = CMGetAttachment(sampleBuffer, key: key, attachmentModeOut: nil) as? String
        Diagnostics.shared.count("captureDrop.\(reason ?? "unknown")")
    }
}

/// What runs for a request whose formats are all known, and what a recording of it uses.
private struct KnownRun {
    let camera: BackCamera
    let target: Candidate
    let targetVerdict: FormatVerdict
    var running: Candidate
    var verdict: FormatVerdict
    var key: FormatKey
}

/// One change of the back camera, from the request to its first picture.
private struct CameraChange {
    let from: String
    var to = ""
    var way = ""
    let requested: CFTimeInterval
    private var steps: [String] = []
    private var lastFront: CFTimeInterval
    private var frontGap: CFTimeInterval = 0
    private var picture: CFTimeInterval?

    init(from: String, requested: CFTimeInterval) {
        self.from = from
        self.requested = requested
        lastFront = requested
    }

    mutating func note(_ step: String) {
        steps.append(step)
    }

    mutating func note(_ step: String, _ seconds: CFTimeInterval) {
        note("\(step) \(String(format: "%.2f", seconds))")
    }

    mutating func sawFront(at time: CFTimeInterval) {
        frontGap = max(frontGap, time - lastFront)
        lastFront = time
    }

    mutating func arrived(at time: CFTimeInterval) {
        picture = time
        frontGap = max(frontGap, time - lastFront)
    }

    var line: String {
        let after = picture.map { "picture after \(String(format: "%.2f", $0 - requested)) s" } ?? "no picture"
        let gap = String(format: "%.2f", frontGap)
        return "\(from) to \(to): \(after), front gap \(gap) s (\((steps + [way]).joined(separator: ", ")))"
    }
}

/// What a camera was locked at for the tap, and what its bias needs on top to keep that.
private struct HeldExposure {
    let tap: Int
    let exposure: LockedExposure
    var offset = 0.0
}

/// A camera that gets locked once it has settled on the place of this tap.
private struct HoldCheck {
    let tap: Int
    let earliest: CFTimeInterval
    let latest: CFTimeInterval
}

private struct Settling {
    let until: CFTimeInterval
    let sizes: [CameraPosition: Canvas]
    let pixelFormat: OSType
}

private struct AudioPath {
    let output: AVCaptureAudioDataOutput
    let connection: AVCaptureConnection
}

private struct PhotoPath {
    let output: AVCapturePhotoOutput
    let connection: AVCaptureConnection
}

/// Collects the photos of one request and reports once, when every camera has answered.
private final class PhotoBatch: @unchecked Sendable {
    private let lock = NSLock()
    private var pending: Set<CameraPosition>
    private var photos: [CapturedPhoto] = []
    private var failure: String?
    private let done: @Sendable (PhotoOutcome) -> Void

    init(cameras: [CameraPosition], done: @escaping @Sendable (PhotoOutcome) -> Void) {
        pending = Set(cameras)
        self.done = done
    }

    func deliver(camera: CameraPosition, data: Data?, error: Error?) {
        let outcome: PhotoOutcome? = lock.withLock {
            guard pending.remove(camera) != nil else { return nil }
            if let data {
                photos.append(CapturedPhoto(camera: camera, data: data))
            } else if failure == nil {
                failure = error?.localizedDescription ?? "no photo data"
            }
            guard pending.isEmpty else { return nil }
            if let failure { return .failed(failure) }
            return .captured(photos)
        }
        if let outcome {
            done(outcome)
        }
    }
}

private final class PhotoDelegate: NSObject, AVCapturePhotoCaptureDelegate, @unchecked Sendable {
    private let camera: CameraPosition
    private let batch: PhotoBatch

    init(camera: CameraPosition, batch: PhotoBatch) {
        self.camera = camera
        self.batch = batch
    }

    func photoOutput(_: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        let data = error == nil ? photo.fileDataRepresentation() : nil
        batch.deliver(camera: camera, data: data, error: error)
    }

    /// The last message of every capture: one that was cut off may bring no photo at all. The batch takes only the
    /// first answer of a camera.
    func photoOutput(
        _: AVCapturePhotoOutput,
        didFinishCaptureFor _: AVCaptureResolvedPhotoSettings,
        error: Error?
    ) {
        batch.deliver(camera: camera, data: nil, error: error)
    }
}
