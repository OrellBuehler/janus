import CoreMedia
import CoreVideo
import Foundation
import JanusKit

struct CameraFrame: @unchecked Sendable {
    let camera: CameraPosition
    let buffer: CVPixelBuffer
    let time: CMTime
}

struct AudioSample: @unchecked Sendable {
    let buffer: CMSampleBuffer
    /// The way the microphone faces for front and back sound; nil for the sound from all around.
    var side: CameraPosition?
}

struct SourceOrientation: Hashable {
    var backTurns = 0
    var frontTurns = 0
    var portrait = true
    var displayTurns = 0

    func turns(for camera: CameraPosition) -> Int {
        camera == .back ? backTurns : frontTurns
    }
}

enum SourceEvent {
    case orientation(SourceOrientation)
    case interrupted(String)
    case resumed
    case failed(String)
    case thermal(ThermalLevel)
    /// What a camera with a tapped place sees is no longer what was tapped.
    case sceneChanged
    case torch(TorchState)
    /// The audio route has a microphone other than the built-in one.
    case externalMicrophone
    /// The back camera is about to be exchanged: the old one zooms like this while it still delivers.
    case lensLeaving(LensLeave)
    /// Where that zoom was at a time on the clock of the pictures, as shown.
    case lensSeen(zoom: Double, time: Double)
    /// The pictures of the back camera are those of the new one from the next on.
    case lensArrived
}

/// Receives everything on the queue the source was created with.
protocol FrameSink: AnyObject, Sendable {
    func receive(_ frame: CameraFrame)
    func receive(_ audio: AudioSample)
    func receive(_ event: SourceEvent)
}

/// One camera's photo as its photo output encoded it (HEIC), already upright through its orientation tag.
struct CapturedPhoto {
    let camera: CameraPosition
    let data: Data
}

enum PhotoOutcome {
    case captured([CapturedPhoto])
    /// The running session has no photo outputs: the engine takes the photo from the video frames.
    case unsupported
    case failed(String)
}

enum SecondAvailability: Equatable {
    case available
    case noDevice
    case notTogether
}

/// What the session runs while nothing records is the lighter `running` entry; `target` is what a recording uses.
struct AppliedFormat {
    var target: CapabilityEntry
    var running: CapabilityEntry
    /// Both formats were known from before, so the session switched without trying them.
    var wasKnown = false
    /// The device zoom factors each camera takes as it runs now.
    var zoomLimits: [CameraPosition: ClosedRange<Double>] = [:]
    /// The cameras the running format stabilizes: their frames arrive later than they were captured.
    var stabilized: Set<CameraPosition> = []
    /// The device behind the main back picture.
    var back = BackCamera.wide
    /// What that shows at a device zoom of 1, relative to the wide lens.
    var backFactor = 1.0
}

/// A back camera with the formats wanted of it.
struct CameraCandidates {
    var camera: BackCamera
    var plan: [Candidate]
    /// The lighter candidates to run instead of the first usable one of `plan`; none keeps that one.
    var previewPlan: (@Sendable (Candidate) -> [Candidate])?
    /// What `previewPlan` is while nothing records and no lock holds the format: a camera is chosen for that too.
    var idlePlan: (@Sendable (Candidate) -> [Candidate])?

    /// Whether a lighter format with the same stabilization can run after `target` while nothing records.
    func idlesLighter(
        after target: Candidate,
        stabilizing: Set<CameraPosition>,
        supports: (CameraPosition, FormatDescriptor) -> Bool
    ) -> Bool {
        guard let candidates = idlePlan?(target) else { return false }
        return !StabilizationPolicy.previews(candidates, stabilizing: stabilizing, supports: supports).isEmpty
    }

    /// Only the formats for the same pictures as `output`; nil keeps all.
    func limited(to output: CameraOutput?) -> CameraCandidates {
        guard let output else { return self }
        var copy = self
        copy.plan = plan.filter(output.isSameFormat)
        return copy
    }
}

struct SourceRequest {
    var mode: CaptureMode
    var singleCamera: CameraPosition
    var second: SecondSource = .front
    var plan: [Candidate]
    /// The lighter candidates to run instead of the first usable one of `plan`; none keeps that one.
    var previewPlan: (@Sendable (Candidate) -> [Candidate])?
    var idlePlan: (@Sendable (Candidate) -> [Candidate])?
    /// The most pixels a photo may have; none asks for the largest the format offers.
    var photoPixelLimit: Int? = PhotoResolution.mp12.pixelLimit
    /// The sound a recording will ask for: the session is wired for it beforehand.
    var sound = SoundSource.everything
    /// The back lens in the main picture.
    var lens = Lens.wide
    /// The virtual cameras that reach that lens, best first: one runs in its place where nothing is given up for it.
    var virtual: [CameraCandidates] = []
    /// Each lens those reach, alone: a virtual camera is to give all that any of them could be asked for.
    var lenses: [Lens: CameraCandidates] = [:]
    var stabilization = false
    /// Two cameras too far apart run without it at the frame rates it was found for.
    var unpairable = UnpairableCameras()
    /// The zoom of each picture as it is shown, for the cameras of this request.
    var zoom: [CameraPosition: Double] = [:]

    /// The single lens with its formats.
    var lensCandidates: CameraCandidates {
        CameraCandidates(camera: BackCamera(lens), plan: plan, previewPlan: previewPlan, idlePlan: idlePlan)
    }

    /// The wide lens alone, which the virtual cameras are compared with, whichever lens is wanted.
    var reference: CameraCandidates {
        lenses[.wide] ?? lensCandidates
    }

    /// Each lens of a virtual camera alone, the wide one first.
    func singles(of camera: BackCamera) -> [CameraCandidates] {
        (camera.lenses.filter { $0 == .wide } + camera.lenses.filter { $0 != .wide }).compactMap { lenses[$0] }
    }

    func stabilizes(_ candidate: Candidate, on camera: BackCamera) -> Bool {
        stabilization && !(mode == .dual && unpairable.includes(second, camera: camera, at: candidate.rung.frameRate))
    }
}

protocol FrameSource: AnyObject, Sendable {
    var sink: FrameSink? { get set }
    var isMultiCamSupported: Bool { get }
    var hasAudio: Bool { get }
    /// True while the running session can record the front and the back sound apart.
    var hasSideSounds: Bool { get }
    func formats(for camera: CameraPosition) -> [FormatDescriptor]
    /// The formats of the device behind the second picture: the front camera, a back lens, or the back camera again.
    func secondFormats(_ second: SecondSource) -> [FormatDescriptor]
    func availability(of second: SecondSource) -> SecondAvailability
    /// The formats of a back camera in the main picture; `formats(for: .back)` are those of the wide lens.
    func formats(of camera: BackCamera) -> [FormatDescriptor]
    /// The virtual cameras of the back that can run in the main picture of this setup.
    func virtualCameras(mode: CaptureMode, second: SecondSource) -> [BackCamera]
    /// The lenses the picture of a slot can run, widest first.
    func lensOptions(for slot: CameraPosition, mode: CaptureMode, second: SecondSource) -> [LensOption]
    /// The dual rows of the back camera paired with `second`.
    func probe(second: SecondSource, completion: @escaping @Sendable ([CapabilityEntry]) -> Void)
    func apply(_ request: SourceRequest, completion: @escaping @Sendable (AppliedFormat?) -> Void)
    var orientation: SourceOrientation { get }
    /// The present on the clock that stamps frames and audio.
    var now: CMTime { get }
    /// Drops what `apply` remembers about formats, so the next one measures them again.
    func forgetFormats()
    func stop(completion: (@Sendable () -> Void)?)
    /// Audio is only delivered while a sound is asked for: the engine asks for a recording, nil switches it off.
    func setAudio(_ sound: SoundSource?)
    /// True while the running session has a photo output for every camera in use.
    var hasPhotoOutputs: Bool { get }
    /// One photo per camera through its photo output, without changing the running format. `turns` are the
    /// quarter turns that make each camera upright, `position` is written into each photo. Completes on the queue
    /// the source was created with.
    func capturePhotos(
        of cameras: [CameraPosition],
        turns: [CameraPosition: Int],
        position: Position?,
        completion: @escaping @Sendable (PhotoOutcome) -> Void
    )
    /// Caps the running frame rate without reconfiguring the session; nil returns to the rate of the format.
    func capFrameRate(_ rate: Int?)
    /// Brightness, focus and metering of each camera, on the running session. Kept across format changes.
    func setExposures(_ exposures: [CameraPosition: CameraExposure])
    /// The zoom of each picture as it is shown, relative to the wide lens, on the running session, gliding there when
    /// `ramps`. Kept across format changes.
    func setZoom(_ factors: [CameraPosition: Double], ramps: Bool)
    /// The light of the back camera. Kept across format changes, gone with `stop`; how it stands comes back as an
    /// event.
    func setTorch(_ isOn: Bool)
}

extension FrameSource {
    var hasSideSounds: Bool {
        false
    }

    var now: CMTime {
        CMClockGetTime(CMClockGetHostTimeClock())
    }

    func setAudio(_: SoundSource?) {}

    func forgetFormats() {}

    var hasPhotoOutputs: Bool {
        false
    }

    func capturePhotos(
        of _: [CameraPosition],
        turns _: [CameraPosition: Int],
        position _: Position?,
        completion: @escaping @Sendable (PhotoOutcome) -> Void
    ) {
        completion(.unsupported)
    }

    func capFrameRate(_: Int?) {}

    func setExposures(_: [CameraPosition: CameraExposure]) {}

    func setTorch(_: Bool) {}

    func formats(of _: BackCamera) -> [FormatDescriptor] {
        formats(for: .back)
    }

    func virtualCameras(mode _: CaptureMode, second _: SecondSource) -> [BackCamera] {
        []
    }

    /// One lens that does not zoom: there is nothing to offer.
    func lensOptions(for _: CameraPosition, mode _: CaptureMode, second _: SecondSource) -> [LensOption] {
        [LensOption(lens: .wide, zoom: 1 ... 1)]
    }

    func setZoom(_: [CameraPosition: Double], ramps _: Bool) {}

    /// One camera shown twice has no pair to measure: its rows are the single rows of that camera.
    func sameTable(camera: CameraPosition) -> [CapabilityEntry] {
        singleTable(camera: camera).map { entry in
            var copy = entry
            copy.mode = .dual
            copy.second = .same
            return copy
        }
    }

    func singleTable(camera: CameraPosition) -> [CapabilityEntry] {
        let formats = formats(for: camera)
        return DynamicRange.allCases.flatMap { range in
            Rung.ladder.map { rung in
                let candidate = FormatSelector.singleCandidates(
                    rung: rung,
                    range: range,
                    camera: camera,
                    formats: formats
                ).first
                return CapabilityEntry(
                    mode: .single,
                    range: range,
                    rung: rung,
                    supported: candidate != nil,
                    pair: candidate?.pair,
                    reason: candidate == nil ? "no format" : nil
                )
            }
        }
    }
}
