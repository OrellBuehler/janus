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
        /// Now: take the photo, or start or stop the video.
        case shoot(Shot)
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
    /// delayed, and a photo beside the recording is wanted now.
    public mutating func press(_ shot: Shot, timer: SelfTimer, isRecording: Bool) -> Step {
        if isRunning {
            cancel()
            return .cancel
        }
        guard !isRecording, timer != .off else { return .shoot(shot) }
        self.shot = shot
        remaining = timer.rawValue
        return .count(remaining)
    }

    /// One second is over; nil when nothing counts.
    public mutating func tick() -> Step? {
        guard let shot else { return nil }
        guard remaining > 1 else {
            cancel()
            return .shoot(shot)
        }
        remaining -= 1
        return .count(remaining)
    }

    public mutating func cancel() {
        shot = nil
        remaining = 0
    }
}
