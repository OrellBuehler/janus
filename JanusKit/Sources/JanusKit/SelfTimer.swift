/// How long a shot waits; the raw value is the seconds.
public enum SelfTimer: Int, Codable, CaseIterable, Sendable {
    case off = 0
    case three = 3
    case ten = 10
}

public enum Shot: Equatable, Sendable {
    case photo
    case video
}

/// The wait of the self-timer: what a press of a shot button and each second mean.
public struct Countdown: Equatable, Sendable {
    public enum Step: Equatable, Sendable {
        case takePhoto
        case startRecording
        case stopRecording
        /// Seconds left to show.
        case count(Int)
        /// The wait ends without a shot.
        case cancel
    }

    public private(set) var shot: Shot?
    public private(set) var remaining = 0

    public init() {}

    public var isRunning: Bool {
        shot != nil
    }

    /// A press of either button ends a running wait. While a video records the timer is off: stopping is never
    /// delayed, not even by a wait that was begun before the recording showed, and a photo beside it is wanted now.
    public mutating func press(_ shot: Shot, timer: SelfTimer, isRecording: Bool) -> Step {
        if isRecording {
            cancel()
            return shot == .video ? .stopRecording : .takePhoto
        }
        if isRunning {
            cancel()
            return .cancel
        }
        guard timer != .off else { return Self.step(for: shot) }
        self.shot = shot
        remaining = timer.rawValue
        return .count(remaining)
    }

    /// One second is over; nil when nothing counts. A wait for a video only ever starts one: where a recording
    /// already runs it ends without doing anything.
    public mutating func tick(isRecording: Bool) -> Step? {
        guard let shot else { return nil }
        if isRecording, shot == .video {
            cancel()
            return .cancel
        }
        guard remaining > 1 else {
            cancel()
            return Self.step(for: shot)
        }
        remaining -= 1
        return .count(remaining)
    }

    public mutating func cancel() {
        shot = nil
        remaining = 0
    }

    private static func step(for shot: Shot) -> Step {
        shot == .video ? .startRecording : .takePhoto
    }
}
