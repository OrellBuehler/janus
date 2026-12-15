@preconcurrency import AVFoundation
import JanusKit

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
    /// The device sets the system allows in one multi-cam session, as unique IDs.
    private let multiCamSets: [Set<String>]
    private let microphone = AVCaptureDevice.default(for: .audio)

    private var session: AVCaptureSession?
    private var sessionMode: CaptureMode?
    private var sessionCamera: CameraPosition?
    private var sessionSecond = SecondSource.front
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
    private var audioOutput: AVCaptureAudioDataOutput?
    private var audioConnection: AVCaptureConnection?
    /// Session queue only.
    private var audioWanted = false
    private var observers: [NSObjectProtocol] = []
    private var pressureObservers: [NSKeyValueObservation] = []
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
        let discovery = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInWideAngleCamera, .builtInUltraWideCamera, .builtInTelephotoCamera],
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
        self.devices = devices
        self.descriptors = descriptors
        self.lenses = lenses
        self.lensDescriptors = lensDescriptors
        multiCamSets = discovery.supportedMultiCamDeviceSets.map { Set($0.map(\.uniqueID)) }
        super.init()
        DispatchQueue.main.async { self.observeRotation() }
    }

    var hasAudio: Bool {
        microphone != nil && AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
    }

    var orientation: SourceOrientation {
        orientationLock.withLock { currentOrientation }
    }

    func formats(for camera: CameraPosition) -> [FormatDescriptor] {
        descriptors[camera] ?? []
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

    /// The device behind a slot: the second slot is the front camera or one of the back lenses.
    private func captureDevice(_ camera: CameraPosition, second: SecondSource) -> AVCaptureDevice? {
        guard camera == .front else { return devices[.back] }
        return second == .front ? devices[.front] : lenses[second]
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

    private func buildSession(mode: CaptureMode, camera: CameraPosition, second: SecondSource) -> AVCaptureSession? {
        let second = mode == .dual ? second : .front
        if let session, sessionMode == mode, mode == .dual ? sessionSecond == second : sessionCamera == camera {
            return session
        }
        teardown()
        let session: AVCaptureSession = mode == .dual ? AVCaptureMultiCamSession() : AVCaptureSession()
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        if mode == .single {
            session.sessionPreset = .inputPriority
        }
        session.automaticallyConfiguresCaptureDeviceForWideColor = false

        let cameras: [CameraPosition] = mode == .dual ? [.back, .front] : [camera]
        var used: [AVCaptureDevice] = []
        for camera in cameras {
            guard
                let device = captureDevice(camera, second: second),
                let input = try? AVCaptureDeviceInput(device: device),
                session.canAddInput(input)
            else { return nil }
            session.addInputWithNoConnections(input)
            inputs[camera] = input
            used.append(device)
            guard let port = input.ports(
                for: .video,
                sourceDeviceType: device.deviceType,
                sourceDevicePosition: device.position
            ).first
            else { return nil }
            let output = AVCaptureVideoDataOutput()
            output.alwaysDiscardsLateVideoFrames = true
            output.setSampleBufferDelegate(self, queue: outputQueue)
            guard session.canAddOutput(output) else { return nil }
            session.addOutputWithNoConnections(output)
            let connection = AVCaptureConnection(inputPorts: [port], output: output)
            guard session.canAddConnection(connection) else { return nil }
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
            stateLock.withLock { outputCameras[ObjectIdentifier(output)] = camera }
        }

        if hasAudio, let microphone, let input = try? AVCaptureDeviceInput(device: microphone),
           session.canAddInput(input)
        {
            session.addInputWithNoConnections(input)
            let output = AVCaptureAudioDataOutput()
            output.setSampleBufferDelegate(self, queue: outputQueue)
            let port = input.ports(
                for: .audio,
                sourceDeviceType: microphone.deviceType,
                sourceDevicePosition: .unspecified
            ).first
                ?? input.ports.first { $0.mediaType == .audio }
            if let port, session.canAddOutput(output) {
                session.addOutputWithNoConnections(output)
                let connection = AVCaptureConnection(inputPorts: [port], output: output)
                if session.canAddConnection(connection) {
                    session.addConnection(connection)
                    connection.isEnabled = audioWanted
                    audioConnection = connection
                    audioOutput = output
                }
            }
        }

        self.session = session
        sessionMode = mode
        sessionCamera = mode == .single ? camera : nil
        sessionSecond = second
        sessionDevices = used
        observe(session)
        return session
    }

    private func teardown() {
        session?.stopRunning()
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
        }
        observers = []
        pressureObservers = []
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
        activeRate = 0
        stateLock.withLock { photoReady = false }
        audioOutput = nil
        audioConnection = nil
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
            queue.async { self?.sink?.receive(.failed(text)) }
        })
        for device in sessionDevices {
            let options: NSKeyValueObservingOptions = [.initial, .new]
            pressureObservers.append(device.observe(\.systemPressureState, options: options) { [weak self] device, _ in
                guard let self else { return }
                // The hotter camera decides: one event stream for both.
                let state = device.systemPressureState
                Diagnostics.shared.log(
                    "thermal",
                    "\(device.localizedName) \(state.level.rawValue) factors \(state.factors.rawValue)"
                )
                let level = stateLock.withLock {
                    self.pressure[device.uniqueID] = ThermalLevel(state.level)
                    return self.pressure.values.max() ?? .nominal
                }
                queue.async { self.sink?.receive(.thermal(level)) }
            })
        }
    }

    private func set(_ pair: FormatPair, on session: AVCaptureSession) -> Bool {
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        for camera in CameraPosition.allCases {
            guard let descriptor = pair.format(for: camera) else { continue }
            guard let device = captureDevice(camera, second: sessionSecond),
                  device.formats.indices.contains(descriptor.index)
            else { return false }
            do {
                try device.lockForConfiguration()
            } catch {
                return false
            }
            let duration = CMTime(value: 1, timescale: CMTimeScale(pair.frameRate))
            device.activeFormat = device.formats[descriptor.index]
            // Without the override the session reserves resources for the highest rate of the format.
            inputs[camera]?.videoMinFrameDurationOverride = duration
            device.activeVideoMinFrameDuration = duration
            device.activeVideoMaxFrameDuration = duration
            let colorSpace: AVCaptureColorSpace = pair.range == .hlg ? .HLG_BT2020 : .sRGB
            if device.activeFormat.supportedColorSpaces.contains(colorSpace) {
                device.activeColorSpace = colorSpace
            }
            device.unlockForConfiguration()
            let pixelFormat = PixelBuffers.pixelFormat(for: pair.range)
            if let output = outputs[camera], output.availableVideoPixelFormatTypes.contains(pixelFormat) {
                output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: pixelFormat]
            } else {
                return false
            }
        }
        activeRate = pair.frameRate
        return true
    }

    // MARK: Photo outputs

    /// One photo output per camera in use, wired by hand like the video outputs. All or none: a camera without
    /// one would leave the photo half taken.
    private func attachPhotoOutputs(to session: AVCaptureSession) {
        guard photoOutputs.isEmpty, !videoPorts.isEmpty else { return }
        session.beginConfiguration()
        var added: [CameraPosition: PhotoPath] = [:]
        var complete = true
        for (camera, port) in videoPorts {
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

    private func detachPhotoOutputs(from session: AVCaptureSession, reason: String?) {
        guard !photoOutputs.isEmpty else { return }
        session.beginConfiguration()
        for path in photoOutputs.values {
            session.removeConnection(path.connection)
            session.removeOutput(path.output)
        }
        session.commitConfiguration()
        photoOutputs = [:]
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
            if path.output.isZeroShutterLagSupported {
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
        completion: @escaping @Sendable (PhotoOutcome) -> Void
    ) {
        sessionQueue.async {
            let queue = self.outputQueue
            guard let session = self.session, session.isRunning, !cameras.isEmpty else {
                queue.async { completion(.unsupported) }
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
                let size = path.output.maxPhotoDimensions
                if size.width > 0, size.height > 0 {
                    settings.maxPhotoDimensions = size
                }
                settings.photoQualityPrioritization = path.output.maxPhotoQualityPrioritization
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

    // MARK: Frame rate

    func capFrameRate(_ rate: Int?) {
        sessionQueue.async {
            guard self.activeRate > 0 else { return }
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
                device.unlockForConfiguration()
            }
            Diagnostics.shared.log("thermal", "frame rate \(target) fps")
        }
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
            text += " photoSizes \(photos)"
            Diagnostics.shared.log("state", text)
            let binned = device.formats.filter { $0.isVideoBinned && $0.isMultiCamSupported }.map { format in
                let size = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
                let top = Int(format.videoSupportedFrameRateRanges.map(\.maxFrameRate).max() ?? 0)
                return "\(size.width)x\(size.height)@\(top)"
            }
            Diagnostics.shared.log("state", "\(camera.rawValue) binned multicam formats \(Set(binned).sorted())")
            if let path = photoOutputs[camera] {
                let output = path.output
                let size = output.maxPhotoDimensions
                var photo = "\(camera.rawValue) photo output \(size.width)x\(size.height)"
                photo += " prioritization \(output.maxPhotoQualityPrioritization.rawValue)"
                photo += " zsl \(output.isZeroShutterLagSupported)/\(output.isZeroShutterLagEnabled)"
                photo += " responsive \(output.isResponsiveCaptureEnabled)"
                Diagnostics.shared.log("state", photo)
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

    func setAudioEnabled(_ enabled: Bool) {
        sessionQueue.async {
            self.audioWanted = enabled
            self.audioConnection?.isEnabled = enabled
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
            let session = usable ? self.buildSession(mode: .dual, camera: .back, second: second) : nil
            if let session {
                // The table describes the cameras; the photo outputs are weighed when a format is applied.
                self.detachPhotoOutputs(from: session, reason: "probe")
            }
            if let session, session.isRunning {
                session.stopRunning()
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

    /// The first candidate whose pair the session accepts within the hardware and pressure budget.
    private func firstUsable(
        _ candidates: [Candidate],
        on session: AVCaptureSession,
        request: SourceRequest
    ) -> CapabilityEntry? {
        for candidate in candidates {
            // A new format invalidates the photo sizes: wire the photo outputs again for each candidate.
            detachPhotoOutputs(from: session, reason: nil)
            guard set(candidate.pair, on: session) else { continue }
            let bare = "apply \(candidate.pair.range.rawValue) \(candidate.rung.label) without photo outputs"
            logCost(bare, hardware: self.cost(of: session), pressure: pressureCost(of: session))
            attachPhotoOutputs(to: session)
            configurePhotoDimensions(limit: request.photoPixelLimit)
            var cost = cost(of: session)
            var pressure = pressureCost(of: session)
            let standard = PhotoResolution.mp12.pixelLimit
            if !photoOutputs.isEmpty, (cost ?? 0) > 1 || (pressure ?? 0) > 1,
               request.photoPixelLimit.map({ $0 > (standard ?? 0) }) ?? true
            {
                // Larger photos than the cameras can spare: back to the standard size before giving them up.
                logCost("apply with large photos", hardware: cost, pressure: pressure)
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
            if let cost, cost > 1 { continue }
            if let pressure, pressure > 1 { continue }
            return CapabilityEntry(
                mode: request.mode,
                range: candidate.pair.range,
                rung: candidate.rung,
                supported: true,
                pair: candidate.pair,
                hardwareCost: cost,
                second: request.second
            )
        }
        return nil
    }

    func apply(_ request: SourceRequest, completion: @escaping @Sendable (AppliedFormat?) -> Void) {
        sessionQueue.async {
            var result: AppliedFormat?
            defer {
                let result = result
                self.outputQueue.async { completion(result) }
            }
            guard let session = self.buildSession(
                mode: request.mode,
                camera: request.singleCamera,
                second: request.second
            )
            else { return }
            if session.isRunning {
                session.stopRunning()
            }
            guard let target = self.firstUsable(request.plan, on: session, request: request) else { return }
            var running = target
            if let previewPlan = request.previewPlan, let pair = target.pair {
                let candidates = previewPlan(Candidate(rung: target.rung, pair: pair))
                if let lighter = self.firstUsable(candidates, on: session, request: request) {
                    running = lighter
                } else if !candidates.isEmpty {
                    // A refused lighter format leaves the session on it: back to the one a recording uses,
                    // without photo outputs (their size belongs to the other format).
                    self.detachPhotoOutputs(from: session, reason: "format change")
                    _ = self.set(pair, on: session)
                }
            }
            result = AppliedFormat(target: target, running: running)
            Diagnostics.shared.log("photo", self.photoOutputs.isEmpty ? "no photo outputs" : "photo outputs on")
            self.logState()
            session.startRunning()
        }
    }

    func stop(completion: (@Sendable () -> Void)?) {
        sessionQueue.async {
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
            sink?.receive(AudioSample(buffer: sampleBuffer))
            return
        }
        guard
            let camera = stateLock.withLock({ outputCameras[ObjectIdentifier(output)] }),
            let buffer = CMSampleBufferGetImageBuffer(sampleBuffer)
        else { return }
        sink?.receive(CameraFrame(
            camera: camera,
            buffer: buffer,
            time: CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        ))
    }

    func captureOutput(_ output: AVCaptureOutput, didDrop sampleBuffer: CMSampleBuffer, from _: AVCaptureConnection) {
        guard output is AVCaptureVideoDataOutput else { return }
        let key = kCMSampleBufferAttachmentKey_DroppedFrameReason
        let reason = CMGetAttachment(sampleBuffer, key: key, attachmentModeOut: nil) as? String
        Diagnostics.shared.count("captureDrop.\(reason ?? "unknown")")
    }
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
}
