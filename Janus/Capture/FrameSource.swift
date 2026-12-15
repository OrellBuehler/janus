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

struct SourceRequest {
    var mode: CaptureMode
    var singleCamera: CameraPosition
    var plan: [Candidate]
}

protocol FrameSource: AnyObject, Sendable {
    var sink: FrameSink? { get set }
    var isMultiCamSupported: Bool { get }
    var hasAudio: Bool { get }
    func formats(for camera: CameraPosition) -> [FormatDescriptor]
    func probe(singleCamera: CameraPosition, completion: @escaping @Sendable (CapabilityTable) -> Void)
    func apply(_ request: SourceRequest, completion: @escaping @Sendable (CapabilityEntry?) -> Void)
    var orientation: SourceOrientation { get }
    func stop(completion: (@Sendable () -> Void)?)
    /// Audio is only delivered while enabled: the engine switches it on for a recording.
    func setAudioEnabled(_ enabled: Bool)
}

extension FrameSource {
    func setAudioEnabled(_: Bool) {}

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
