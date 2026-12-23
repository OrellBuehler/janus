/// How long a shot waits, in whole seconds; stored as that number.
public struct SelfTimer: Hashable, Codable, Sendable {
    /// Enough to join a group or to reach a phone on a tripod; two cameras that wait longer only heat it.
    public static let longest = 60
    public static let off = SelfTimer(seconds: 0)
    public static let three = SelfTimer(seconds: 3)
    public static let five = SelfTimer(seconds: 5)
    public static let ten = SelfTimer(seconds: 10)
    /// What is always on offer; any other length is one of the user's own.
    public static let presets = [off, three, five, ten]

    public let seconds: Int

    /// Anything below nothing is off, anything above the longest wait is that.
    public init(seconds: Int) {
        self.seconds = min(max(seconds, 0), Self.longest)
    }

    public init(from decoder: Decoder) throws {
        try self.init(seconds: decoder.singleValueContainer().decode(Int.self))
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(seconds)
    }

    public var isPreset: Bool {
        Self.presets.contains(self)
    }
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
        remaining = timer.seconds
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
