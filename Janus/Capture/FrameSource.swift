import CoreMedia
import CoreVideo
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

enum SourceEvent {
    case orientation(SourceOrientation)
    case interrupted(String)
    case resumed
    case failed(String)
    case thermal(ThermalLevel)
}

/// Receives everything on the queue the source was created with.
protocol FrameSink: AnyObject, Sendable {
    func receive(_ frame: CameraFrame)
    func receive(_ audio: AudioSample)
    func receive(_ event: SourceEvent)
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
}

struct SourceRequest {
    var mode: CaptureMode
    var singleCamera: CameraPosition
    var second: SecondSource = .front
    var plan: [Candidate]
    /// The lighter candidates to run instead of the first usable one of `plan`; none keeps that one.
    var previewPlan: (@Sendable (Candidate) -> [Candidate])?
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
    func stop(completion: (@Sendable () -> Void)?)
    /// Audio is only delivered while enabled: the engine switches it on for a recording.
    func setAudioEnabled(_ enabled: Bool)
}

extension FrameSource {
    func setAudioEnabled(_: Bool) {}

    /// One camera shown twice has no pair to measure: its rows are the back camera's single rows.
    func sameTable() -> [CapabilityEntry] {
        singleTable(camera: .back).map { entry in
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
