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

/// The light of the back camera in use.
enum TorchState: Equatable {
    /// No camera with a torch runs.
    case absent
    /// The system does not allow it, a hot phone for instance.
    case unavailable
    case off
    case on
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
}

struct SourceRequest {
    var mode: CaptureMode
    var singleCamera: CameraPosition
    var second: SecondSource = .front
    var plan: [Candidate]
    /// The lighter candidates to run instead of the first usable one of `plan`; none keeps that one.
    var previewPlan: (@Sendable (Candidate) -> [Candidate])?
    /// The most pixels a photo may have; none asks for the largest the format offers.
    var photoPixelLimit: Int? = PhotoResolution.mp12.pixelLimit
}

protocol FrameSource: AnyObject, Sendable {
    var sink: FrameSink? { get set }
    var isMultiCamSupported: Bool { get }
    var hasAudio: Bool { get }
    func formats(for camera: CameraPosition) -> [FormatDescriptor]
    /// The formats of the device behind the second picture: the front camera, a back lens, or the back camera again.
    func secondFormats(_ second: SecondSource) -> [FormatDescriptor]
    func availability(of second: SecondSource) -> SecondAvailability
    /// The dual rows of the back camera paired with `second`.
    func probe(second: SecondSource, completion: @escaping @Sendable ([CapabilityEntry]) -> Void)
    func apply(_ request: SourceRequest, completion: @escaping @Sendable (AppliedFormat?) -> Void)
    var orientation: SourceOrientation { get }
    /// Drops what `apply` remembers about formats, so the next one measures them again.
    func forgetFormats()
    func stop(completion: (@Sendable () -> Void)?)
    /// Audio is only delivered while enabled: the engine switches it on for a recording.
    func setAudioEnabled(_ enabled: Bool)
    /// True while the running session has a photo output for every camera in use.
    var hasPhotoOutputs: Bool { get }
    /// One photo per camera through its photo output, without changing the running format. `turns` are the
    /// quarter turns that make each camera upright. Completes on the queue the source was created with.
    func capturePhotos(
        of cameras: [CameraPosition],
        turns: [CameraPosition: Int],
        completion: @escaping @Sendable (PhotoOutcome) -> Void
    )
    /// Caps the running frame rate without reconfiguring the session; nil returns to the rate of the format.
    func capFrameRate(_ rate: Int?)
    /// Brightness, focus and metering of each camera, on the running session. Kept across format changes.
    func setExposures(_ exposures: [CameraPosition: CameraExposure])
    /// The light of the back camera. Kept across format changes, gone with `stop`; how it stands comes back as an
    /// event.
    func setTorch(_ isOn: Bool)
}

extension FrameSource {
    func setAudioEnabled(_: Bool) {}

    func forgetFormats() {}

    var hasPhotoOutputs: Bool {
        false
    }

    func capturePhotos(
        of _: [CameraPosition],
        turns _: [CameraPosition: Int],
        completion: @escaping @Sendable (PhotoOutcome) -> Void
    ) {
        completion(.unsupported)
    }

    func capFrameRate(_: Int?) {}

    func setExposures(_: [CameraPosition: CameraExposure]) {}

    func setTorch(_: Bool) {}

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
