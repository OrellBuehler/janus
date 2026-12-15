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
    /// Read by the sample delegate on the output queue while the session queue rebuilds: behind `stateLock`.
    private var outputCameras: [ObjectIdentifier: CameraPosition] = [:]
    private var pressure: [String: ThermalLevel] = [:]
    private let stateLock = NSLock()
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
            if connection.isVideoRotationAngleSupported(0) {
                connection.videoRotationAngle = 0
            }
            connection.automaticallyAdjustsVideoMirroring = false
            connection.isVideoMirrored = false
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
        stateLock.withLock {
            outputCameras = [:]
            pressure = [:]
        }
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
                let level = stateLock.withLock {
                    self.pressure[device.uniqueID] = ThermalLevel(device.systemPressureState.level)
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
        return true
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
            guard set(candidate.pair, on: session) else { continue }
            let cost = cost(of: session)
            let pressure = pressureCost(of: session)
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
                    // A refused lighter format leaves the session on it: back to the one a recording uses.
                    _ = self.set(pair, on: session)
                }
            }
            result = AppliedFormat(target: target, running: running)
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
