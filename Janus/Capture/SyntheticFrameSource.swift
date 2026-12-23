import CoreMedia
import CoreVideo
import Foundation
import JanusKit

enum SyntheticPattern {
    static func fill(
        _ buffer: CVPixelBuffer,
        camera: CameraPosition,
        frame: Int,
        second: SecondSource = .front,
        gain: Double = 1,
        zoom: Double = 1
    ) {
        guard let range = PixelBuffers.range(of: buffer) else { return }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let coding = ColorCoding(range: range)
        let width = CVPixelBufferGetWidthOfPlane(buffer, 0)
        let bar = (frame * 4) % max(width, 1)
        let tint: (red: Double, green: Double, blue: Double) = switch (camera, second) {
        case (.back, _): (0.25, 0.45, 0.85)
        case (.front, .front): (0.95, 0.5, 0.25)
        case (.front, _): (0.3, 0.8, 0.4)
        }

        /// All rows are alike: one is built and copied. Writing sample by sample took a build without optimisation a
        /// tenth of a second a picture, and with it the sound that is due between two pictures piled up.
        func write(plane: Int, values: [UInt16]) {
            guard let base = CVPixelBufferGetBaseAddressOfPlane(buffer, plane) else { return }
            let stride = CVPixelBufferGetBytesPerRowOfPlane(buffer, plane)
            let bytes: [UInt8] = range == .sdr ? values.map { UInt8($0 >> 8) } : values.withUnsafeBytes { Array($0) }
            bytes.withUnsafeBytes { row in
                guard let source = row.baseAddress else { return }
                for line in 0 ..< CVPixelBufferGetHeightOfPlane(buffer, plane) {
                    (base + line * stride).copyMemory(from: source, byteCount: row.count)
                }
            }
        }

        func code(_ value: Double) -> UInt16 {
            UInt16((value * 65535).rounded().clamped(0, 65535))
        }

        var lumaRow = [UInt16](repeating: 0, count: width)
        var chromaRow = [UInt16](repeating: 0, count: (width / 2) * 2)
        for x in 0 ..< width {
            // Zoomed around the middle, as a lens does it: the shading spreads and the bar grows.
            let place = 0.5 + (Double(x) / Double(max(width - 1, 1)) - 0.5) / zoom
            let shade = (0.35 + 0.65 * place).clamped(0, 1)
            let inBar = abs(place * Double(width - 1) - Double(bar)) < Double(max(width / 40, 2))
            let scale = inBar ? 1.0 : min(shade * gain, 1)
            let encoded = coding.encode(red: tint.red * scale, green: tint.green * scale, blue: tint.blue * scale)
            lumaRow[x] = code(encoded.luma)
            if x % 2 == 0, x / 2 < width / 2 {
                chromaRow[x] = code(encoded.cb)
                chromaRow[x + 1] = code(encoded.cr)
            }
        }
        write(plane: 0, values: lumaRow)
        write(plane: 1, values: chromaRow)
    }

    static func solid(_ buffer: CVPixelBuffer, red: Double, green: Double, blue: Double) {
        guard let range = PixelBuffers.range(of: buffer) else { return }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let encoded = ColorCoding(range: range).encode(red: red, green: green, blue: blue)
        let values = [encoded.luma, encoded.cb, encoded.cr].map { UInt16(($0 * 65535).rounded().clamped(0, 65535)) }
        for plane in 0 ..< 2 {
            guard let base = CVPixelBufferGetBaseAddressOfPlane(buffer, plane) else { continue }
            let stride = CVPixelBufferGetBytesPerRowOfPlane(buffer, plane)
            let width = CVPixelBufferGetWidthOfPlane(buffer, plane)
            for row in 0 ..< CVPixelBufferGetHeightOfPlane(buffer, plane) {
                let pointer = base + row * stride
                for x in 0 ..< width {
                    let samples = plane == 0 ? [values[0]] : [values[1], values[2]]
                    for (offset, value) in samples.enumerated() {
                        let index = x * samples.count + offset
                        if range == .sdr {
                            pointer.assumingMemoryBound(to: UInt8.self)[index] = UInt8(value >> 8)
                        } else {
                            pointer.assumingMemoryBound(to: UInt16.self)[index] = value
                        }
                    }
                }
            }
        }
    }
}

private extension Double {
    func clamped(_ lower: Double, _ upper: Double) -> Double {
        Swift.min(Swift.max(self, lower), upper)
    }
}

/// One tone for each way the microphone can listen, so that a file tells which of them it got.
enum SyntheticSound {
    static let amplitude: Float = 0.3

    static func frequency(of side: CameraPosition?) -> Double {
        switch side {
        case .back: 440
        case .front: 1000
        case nil: 660
        }
    }

    static func tone(of side: CameraPosition?, _ range: Range<Int>) -> [Float] {
        let step = 2 * Double.pi * frequency(of: side) / SoundBlock.sampleRate
        let (start, length, peak) = (range.lowerBound, range.count, amplitude)
        // Pointer and `while`: a build without optimisation makes this many times a second for each side.
        return [Float](unsafeUninitializedCapacity: length) { buffer, count in
            guard let samples = buffer.baseAddress else { return }
            var index = 0
            while index < length {
                samples[index] = peak * Float(sin(Double(start + index) * step))
                index += 1
            }
            count = length
        }
    }

    /// Two people taking turns, for the automatic cuts: how loud the microphone of `side` hears them at `position`.
    /// One talks for 1.6 s, then both are quiet for 0.4 s; the other microphone hears a third of it.
    static func turns(of side: CameraPosition, at position: Int) -> Float {
        let turn = Int(2 * SoundBlock.sampleRate)
        guard position % turn < turn * 4 / 5 else { return 0.003 }
        let talking: CameraPosition = (position / turn) % 2 == 0 ? .back : .front
        return side == talking ? 1 : 0.3
    }
}

/// Two moving test patterns instead of cameras: what the app runs on in the simulator and in tests. The store
/// screenshots give it photos to show. Like a camera it delivers landscape buffers, turned upright by a quarter turn
/// while the phone is upright.
final class SyntheticFrameSource: FrameSource, @unchecked Sendable {
    weak var sink: FrameSink?
    let isMultiCamSupported = true
    /// Sound only when asked for: tones stand in for the microphone.
    let hasAudio: Bool

    private let queue: DispatchQueue
    private var timer: DispatchSourceTimer?
    private var request: SourceRequest?
    private var active: Candidate?
    private var portrait = true
    private var baseRate = 30
    /// Queue only; tests read it through the queue.
    private(set) var currentFrameRate = 30
    private(set) var exposures: [CameraPosition: CameraExposure] = [:]
    private var torchControl = TorchControl()
    private var isTorchAvailable = true
    private var shownZoom: [CameraPosition: Double] = [:]
    /// What was asked for last: a camera that is exchanged starts there.
    private var wantedZoom: [CameraPosition: Double] = [:]
    /// The device zoom factors the cameras of the last request have for it.
    var zoom: [CameraPosition: Double] {
        Dictionary(uniqueKeysWithValues: shownZoom.map { camera, shown in (camera, shown / base(of: camera)) })
    }

    /// The device behind the main back picture of the last request.
    private(set) var back = BackCamera.wide
    /// The virtual cameras of the phone it stands for, and what one costs on top of a single lens; for tests to set
    /// before the cameras start.
    var virtualDevices: [BackCamera]
    var virtualSurcharge = 0.0
    /// The pixels of the photos of back cameras: the most one has, and what the budget leaves of that.
    var photoSizes: [BackCamera: (most: Int, affordable: Int)] = [:]

    /// The back lens of the last request.
    var lens: Lens {
        request?.lens ?? .wide
    }

    /// Stabilization as a phone can have it, for tests to set before the cameras start: whose formats support it,
    /// what it costs on top, and how many frames a stabilized camera holds back.
    var stabilizationSupport: Set<CameraPosition> = [.back, .front]
    var stabilizationSurcharge = 0.0
    var stabilizationDelay = 3
    /// How many pictures a second the cameras deliver at most, whatever their format says: a simulator composes and
    /// encodes them in software. For tests to set before the cameras start.
    var mostPictures: Int
    /// How long the back camera is away while it is exchanged for another lens; the front camera goes on. For tests
    /// to set.
    var exchangeGap = 0.2
    private var isExchanging = false
    /// The old back camera on its way out, and whether the next back picture is the first of the new one.
    private var leaving: LensLeave?
    private var announcesBack = false
    private var stops = 0
    private(set) var stabilized: Set<CameraPosition> = []
    private var held: [CameraPosition: [CameraFrame]] = [:]
    private var silent: Set<CameraPosition> = []
    /// When the last frame of each camera that was handed out was captured; tests read it through the queue.
    private(set) var delivered: [CameraPosition: CMTime] = [:]
    var isRunning: Bool {
        timer != nil
    }

    var orientation: SourceOrientation {
        Self.orientation(portrait: portrait)
    }

    private static func orientation(portrait: Bool) -> SourceOrientation {
        let turns = portrait ? 1 : 0
        return SourceOrientation(backTurns: turns, frontTurns: turns, portrait: portrait)
    }

    private var frame = 0
    /// Queue only: the sound that is asked for and where it continues. Tests read it through the queue.
    private(set) var sound: SoundSource?
    private var soundPosition = 0
    private var sidesAreSilent = false
    private let demo: DemoPictures?
    private let voices: Bool
    private let longSide: Int
    private let shortSide: Int
    private var pool: PixelBufferPool?

    var hasSideSounds: Bool {
        hasAudio
    }

    init(
        queue: DispatchQueue,
        demo: DemoPictures? = nil,
        audio: Bool = false,
        voices: Bool = false,
        mostPictures: Int = .max,
        virtualDevices: [BackCamera] = []
    ) {
        self.queue = queue
        self.virtualDevices = virtualDevices
        self.demo = demo
        self.voices = voices
        hasAudio = audio
        self.mostPictures = demo == nil ? mostPictures : min(mostPictures, DemoPictures.frameRate)
        longSide = demo == nil ? 640 : DemoPictures.longSide
        shortSide = demo == nil ? 360 : DemoPictures.shortSide
    }

    func formats(for camera: CameraPosition) -> [FormatDescriptor] {
        var formats: [FormatDescriptor] = []
        for resolution in VideoResolution.allCases {
            for depth in [PixelDepth.eight, .ten] {
                // A current iPhone runs both cameras in 4K: the screenshots say so too.
                let multiCam = resolution != .uhd4k || demo != nil
                formats.append(FormatDescriptor(
                    index: formats.count,
                    width: resolution.width,
                    height: resolution.height,
                    minFrameRate: 1,
                    maxFrameRate: resolution == .uhd4k && camera == .front ? 30 : 60,
                    depth: depth,
                    supportsHLG: depth == .ten,
                    isMultiCamSupported: multiCam,
                    fieldOfView: 70
                ))
            }
        }
        return formats
    }

    func secondFormats(_ second: SecondSource) -> [FormatDescriptor] {
        formats(for: second == .same ? .back : .front)
    }

    func availability(of _: SecondSource) -> SecondAvailability {
        .available
    }

    /// The lenses of a phone with three on the back.
    private static let lensFactors: [Lens: Double] = [.ultraWide: 0.5, .wide: 1, .telephoto: 5]

    func lensOptions(for slot: CameraPosition, mode: CaptureMode, second: SecondSource) -> [LensOption] {
        let second = mode == .dual ? second : .front
        func option(_ lens: Lens, zoom: ClosedRange<Double> = 1 ... 20) -> LensOption {
            LensOption(lens: lens, factor: Self.lensFactors[lens] ?? 1, zoom: zoom)
        }
        if slot == .front {
            return [second.lens.map { option($0) } ?? option(.wide, zoom: 1 ... 8)]
        }
        if second == .same {
            return [option(.wide)]
        }
        return Lens.allCases.filter { $0 != second.lens }.map { option($0) }
    }

    func virtualCameras(mode: CaptureMode, second: SecondSource) -> [BackCamera] {
        mode == .dual && second == .same ? [] : virtualDevices
    }

    func probe(second: SecondSource, completion: @escaping @Sendable ([CapabilityEntry]) -> Void) {
        let back = formats(for: .back)
        let front = secondFormats(second)
        var entries: [CapabilityEntry] = []
        for range in DynamicRange.allCases {
            for rung in Rung.ladder {
                let candidate = FormatSelector.dualCandidates(rung: rung, range: range, back: back, front: front).first
                let cost = candidate == nil ? nil : cost(of: rung)
                let supported = (cost ?? 2) <= 1
                entries.append(CapabilityEntry(
                    mode: .dual,
                    range: range,
                    rung: rung,
                    supported: supported,
                    pair: supported ? candidate?.pair : nil,
                    hardwareCost: cost,
                    reason: candidate == nil ? "no format" : (supported ? nil : "hardware cost"),
                    second: second
                ))
            }
        }
        let rows = entries
        queue.async { completion(rows) }
    }

    private func cost(of rung: Rung) -> Double {
        rung.resolution == .hd1080 && rung.frameRate == 60 ? 1.2 : 0.8
    }

    func apply(_ request: SourceRequest, completion: @escaping @Sendable (AppliedFormat?) -> Void) {
        queue.async {
            self.wantedZoom = request.zoom
            guard self.exchanges(request), self.exchangeGap > 0 else {
                self.run(request, completion: completion)
                return
            }
            // Like a real camera the old one zooms towards the new one while it still delivers.
            let leaving = self.leave(for: request)
            self.leaving = leaving
            self.sink?.receive(.lensLeaving(leaving))
            let stops = self.stops
            self.queue.asyncAfter(deadline: .now() + leaving.duration) {
                self.isExchanging = true
                self.queue.asyncAfter(deadline: .now() + self.exchangeGap) {
                    self.isExchanging = false
                    self.leaving = nil
                    self.announcesBack = true
                    self.run(request, completion: completion)
                    // Stopped meanwhile: a real session stops once the change is made.
                    if stops != self.stops {
                        self.halt()
                    }
                }
            }
        }
    }

    private func leave(for next: SourceRequest) -> LensLeave {
        let lowest = base(of: .back)
        let current = max(shownZoom[.back] ?? lowest, lowest)
        let highest = lowest * (back.isVirtual ? 40 : 20)
        let wanted = next.zoom[.back] ?? current
        let target = LensGlide.leave(from: current, to: wanted, old: lowest ... highest)
        let duration = abs(target - current) > 0.01 ? LensGlide.leaveTime : 0
        return LensLeave(from: current, to: target, began: now.seconds, duration: duration)
    }

    /// Whether only the back camera of the running ones is exchanged.
    private func exchanges(_ next: SourceRequest) -> Bool {
        guard timer != nil, let request, request.mode == next.mode, request.second == next.second,
              next.mode == .dual || request.singleCamera == next.singleCamera
        else { return false }
        return choose(next).camera != back
    }

    private func supportsStabilization(_ camera: CameraPosition, _: FormatDescriptor) -> Bool {
        stabilizationSupport.contains(camera)
    }

    private func cost(of candidate: Candidate, on camera: BackCamera, stabilized: Set<CameraPosition>) -> Double {
        cost(of: candidate.rung) + (stabilized.isEmpty ? 0 : stabilizationSurcharge)
            + (camera.isVirtual ? virtualSurcharge : 0)
    }

    private func stabilizable(
        _ candidate: Candidate,
        on camera: BackCamera,
        for request: SourceRequest
    ) -> Set<CameraPosition> {
        StabilizationPolicy.cameras(
            wanted: request.stabilizes(candidate, on: camera),
            pair: candidate.pair,
            supports: supportsStabilization
        )
    }

    /// The order of the tries is that of the real cameras.
    private func usable(
        _ candidates: [Candidate],
        on camera: BackCamera,
        for request: SourceRequest,
        like: Set<CameraPosition>? = nil
    ) -> (candidate: Candidate, stabilized: Set<CameraPosition>)? {
        for candidate in candidates {
            let asked = like ?? stabilizable(candidate, on: camera, for: request)
            for stabilized in StabilizationPolicy.attempts(asked) where like == nil || stabilized == asked {
                if request.mode == .single || cost(of: candidate, on: camera, stabilized: stabilized) <= 1 {
                    return (candidate, stabilized)
                }
            }
        }
        return nil
    }

    /// The back camera the request runs on, chosen by the rules of the real cameras.
    private func choose(_ request: SourceRequest) -> CameraCandidates {
        let lens = request.lensCandidates
        func output(
            _ candidates: CameraCandidates,
            _ candidate: Candidate,
            _ stabilized: Set<CameraPosition>,
            _ photoPixels: Int?
        ) -> CameraOutput {
            let lighter = candidates.idlesLighter(
                after: candidate,
                stabilizing: stabilized,
                supports: supportsStabilization
            )
            return CameraOutput(candidate, stabilized: stabilized, photoPixels: photoPixels, idlesLighter: lighter)
        }
        func outcome(_ candidates: CameraCandidates) -> CameraOutcome {
            guard let found = usable(candidates.plan, on: candidates.camera, for: request) else { return .refuses }
            let photo = photoSizes[candidates.camera]?.affordable
            return .takes(output(candidates, found.candidate, found.stabilized, photo))
        }
        let pick = CameraPick.pick(
            virtual: request.virtual.count,
            asked: { index in
                request.singles(of: request.virtual[index].camera).compactMap { single in
                    single.plan.first.map { candidate in
                        let stabilized = stabilizable(candidate, on: single.camera, for: request)
                        return output(single, candidate, stabilized, photoSizes[single.camera]?.most)
                    }
                }
            },
            virtualOutcome: { index, like in outcome(request.virtual[index].limited(to: like)) },
            referenceOutcome: { outcome(request.reference) }
        )
        guard case let .virtual(index, like) = pick else { return lens }
        return request.virtual[index].limited(to: like)
    }

    private func run(_ request: SourceRequest, completion: @escaping @Sendable (AppliedFormat?) -> Void) {
        self.timer?.cancel()
        self.timer = nil
        held = [:]
        let chosen = choose(request)
        let camera = chosen.camera
        func entry(_ choice: (candidate: Candidate, stabilized: Set<CameraPosition>)) -> CapabilityEntry {
            CapabilityEntry(
                mode: request.mode,
                range: choice.candidate.pair.range,
                rung: choice.candidate.rung,
                supported: true,
                pair: choice.candidate.pair,
                hardwareCost: request.mode == .dual
                    ? cost(of: choice.candidate, on: camera, stabilized: choice.stabilized)
                    : nil,
                second: request.second
            )
        }
        guard let target = usable(chosen.plan, on: camera, for: request) else {
            reportTorch()
            completion(nil)
            return
        }
        var running = target
        if let previewPlan = chosen.previewPlan {
            let candidates = StabilizationPolicy.previews(
                previewPlan(target.candidate),
                stabilizing: target.stabilized,
                supports: supportsStabilization
            )
            running = usable(candidates, on: camera, for: request, like: target.stabilized) ?? target
        }
        self.request = request
        back = request.mode == .single && request.singleCamera == .front ? .wide : camera
        shownZoom = wantedZoom
        active = running.candidate
        stabilized = running.stabilized
        baseRate = running.candidate.pair.frameRate
        currentFrameRate = running.candidate.pair.frameRate
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: period(at: running.candidate.pair.frameRate))
        timer.setEventHandler { [weak self] in self?.tick() }
        timer.resume()
        self.timer = timer
        reportTorch()
        completion(AppliedFormat(
            target: entry(target),
            running: entry(running),
            // In the factors of the device itself, which counts from its widest lens.
            zoomLimits: back.isVirtual ? [.back: 1 ... 40] : [:],
            stabilized: running.stabilized,
            back: back,
            backFactor: base(of: .back)
        ))
    }

    func capFrameRate(_ rate: Int?) {
        queue.async {
            guard let timer = self.timer else { return }
            let target = rate.map { min($0, self.baseRate) } ?? self.baseRate
            self.currentFrameRate = target
            timer.schedule(deadline: .now(), repeating: self.period(at: target))
        }
    }

    /// From one picture to the next at a rate of the format.
    private func period(at rate: Int) -> Double {
        1.0 / Double(max(min(rate, mostPictures), 1))
    }

    func setExposures(_ exposures: [CameraPosition: CameraExposure]) {
        queue.async { self.exposures = exposures }
    }

    func setZoom(_ factors: [CameraPosition: Double], ramps _: Bool) {
        queue.async {
            self.wantedZoom = factors
            self.shownZoom = factors
        }
    }

    /// What a camera of the last request shows at a device zoom of 1.
    private func base(of camera: CameraPosition) -> Double {
        let lens = camera == .back ? back.lenses.first : request?.second.lens
        return lens.flatMap { Self.lensFactors[$0] } ?? 1
    }

    func setTorch(_ isOn: Bool) {
        queue.async {
            self.torchControl.set(isOn)
            self.reportTorch()
        }
    }

    /// Takes the light away, or gives it back, as the heat of a phone does.
    func setTorchAvailable(_ isAvailable: Bool) {
        queue.async {
            self.isTorchAvailable = isAvailable
            self.reportTorch()
        }
    }

    /// Like a phone it has one light, beside the back camera.
    private func reportTorch() {
        let state = torchControl.update(
            hasTorch: true,
            isInUse: request.map { $0.mode == .dual || $0.singleCamera == .back } ?? false,
            isRunning: timer != nil,
            isAvailable: isTorchAvailable
        )
        sink?.receive(.torch(state))
    }

    /// Like a microphone it delivers from the moment it is asked, however late the next picture comes.
    func setAudio(_ sound: SoundSource?) {
        let asked = SoundBlock.position(at: now.seconds)
        queue.async {
            self.sound = self.hasAudio ? sound : nil
            self.soundPosition = asked
        }
    }

    /// The front and back microphones stop delivering; the sound from all around still works.
    func silenceSides() {
        queue.async { self.sidesAreSilent = true }
    }

    /// As when AirPods connect: the route gets another microphone.
    func connectMicrophone() {
        queue.async { self.sink?.receive(.externalMicrophone) }
    }

    func setPortrait(_ portrait: Bool) {
        queue.async {
            self.portrait = portrait
            self.sink?.receive(.orientation(Self.orientation(portrait: portrait)))
        }
    }

    /// Stops or restarts the frames of cameras as a stalled one does; what it holds back stays held.
    func setSilent(_ cameras: Set<CameraPosition>) {
        queue.async { self.silent = cameras }
    }

    func stop(completion: (@Sendable () -> Void)?) {
        queue.async {
            self.stops += 1
            self.halt()
            completion?()
        }
    }

    private func halt() {
        timer?.cancel()
        timer = nil
        held = [:]
        reportTorch()
    }

    private func tick() {
        guard let request, let active, let sink else { return }
        frame += 1
        let time = CMClockGetTime(CMClockGetHostTimeClock())
        playSound(until: time, into: sink)
        let cameras: [CameraPosition] = request.mode == .dual ? [.back, .front] : [request.singleCamera]
        for camera in cameras where !silent.contains(camera) && !(isExchanging && camera == .back) {
            let width = longSide
            let height = shortSide
            let range = active.pair.range
            let bias = exposures[camera]?.bias ?? 0
            if let demo {
                let picture = demo.buffer(
                    camera: camera,
                    width: width,
                    height: height,
                    turns: orientation.turns(for: camera),
                    range: range,
                    bias: bias
                )
                guard let picture else { continue }
                deliver(CameraFrame(camera: camera, buffer: picture, time: time), to: sink)
                continue
            }
            guard let buffer = nextBuffer(range: range) else { continue }
            let ramped = camera == .back ? leaving?.zoom(at: time.seconds) : nil
            let shown = ramped ?? shownZoom[camera] ?? base(of: camera)
            SyntheticPattern.fill(
                buffer,
                camera: camera,
                frame: frame,
                second: request.second,
                gain: pow(2, bias),
                // A camera cannot show more than its lens does.
                zoom: max(shown, base(of: camera))
            )
            deliver(CameraFrame(camera: camera, buffer: buffer, time: time), to: sink)
        }
    }

    /// Pictures are used again as those of a real camera are.
    private func nextBuffer(range: DynamicRange) -> CVPixelBuffer? {
        if pool?.range != range {
            pool = PixelBufferPool(canvas: Canvas(width: longSide, height: shortSide), range: range)
        }
        return pool?.next()
    }

    /// A stabilized camera hands its frames out late, with the time they were captured at.
    private func deliver(_ frame: CameraFrame, to sink: FrameSink) {
        var next = frame
        if stabilized.contains(frame.camera) {
            held[frame.camera, default: []].append(frame)
            guard held[frame.camera, default: []].count > stabilizationDelay,
                  let oldest = held[frame.camera]?.removeFirst()
            else { return }
            next = oldest
        }
        delivered[next.camera] = next.time
        if next.camera == .back, announcesBack {
            announcesBack = false
            sink.receive(.lensArrived)
        }
        sink.receive(next)
    }

    /// In the small blocks a microphone delivers, front and back in turn.
    private func playSound(until time: CMTime, into sink: FrameSink) {
        guard let sound else { return }
        let now = SoundBlock.position(at: time.seconds)
        var from = soundPosition
        soundPosition = now
        var sides: [CameraPosition?] = [nil]
        if sound == .frontAndBack {
            sides = sidesAreSilent ? [] : [.back, .front]
        }
        while from < now {
            let range = from ..< min(from + 1024, now)
            for side in sides {
                var samples = SyntheticSound.tone(of: side, range)
                if voices, let side {
                    let gain = SyntheticSound.turns(of: side, at: from)
                    samples = samples.map { $0 * gain }
                }
                let block = SoundBlock(start: from, samples: samples)
                if let buffer = SoundBuffers.make(block) {
                    sink.receive(AudioSample(buffer: buffer, side: side))
                }
            }
            from = range.upperBound
        }
    }
}
