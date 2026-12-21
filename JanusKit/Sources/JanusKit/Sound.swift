import Foundation

/// What the microphone records: one sound from all around, or one facing front and one facing back.
public enum SoundSource: String, Codable, CaseIterable, Sendable {
    case everything
    case frontAndBack
}

/// What a recording really uses.
public struct SoundPlan: Hashable, Sendable {
    public var source: SoundSource
    /// Why front and back were asked for and are not used, for the log.
    public var fallback: String?

    public init(setting: SoundSource, mode: CaptureMode, second: SecondSource, hasSidePorts: Bool) {
        var fallback: String?
        if setting == .frontAndBack {
            if mode != .dual {
                fallback = "single mode"
            } else if second != .front {
                fallback = "the second picture is not the front camera"
            } else if !hasSidePorts {
                fallback = "no front and back microphone"
            }
        }
        source = fallback == nil ? setting : .everything
        self.fallback = fallback
    }
}

/// Which of the two sounds of a recording plays.
public enum SoundMix: String, Codable, CaseIterable, Sendable {
    /// The sound of the large picture in front, the other one low.
    case follow
    case front
    case back
    case both
}

/// How loud the two sounds are, 0 to 1.
public struct SoundLevels: Hashable, Sendable {
    /// The side of the small picture, 12 dB down.
    public static let lowered = 0.25
    /// Each of two equal sides, 3 dB down.
    public static let shared = 0.708

    public var back: Double
    public var front: Double

    public init(back: Double, front: Double) {
        self.back = back
        self.front = front
    }

    public init(_ mix: SoundMix, layout: LayoutState) {
        switch mix {
        case .front:
            self.init(back: 0, front: 1)
        case .back:
            self.init(back: 1, front: 0)
        case .both:
            self.init(back: Self.shared, front: Self.shared)
        case .follow:
            // Side by side and top and bottom have no large picture.
            if layout.preset == .pip || layout.isSingle {
                let isBack = layout.primary == .back
                self.init(back: isBack ? 1 : Self.lowered, front: isBack ? Self.lowered : 1)
            } else {
                self.init(back: Self.shared, front: Self.shared)
            }
        }
    }

    public subscript(side: CameraPosition) -> Double {
        side == .back ? back : front
    }

    func moved(to other: SoundLevels, by progress: Double) -> SoundLevels {
        SoundLevels(
            back: back + (other.back - back) * progress,
            front: front + (other.front - front) * progress
        )
    }
}

/// The levels over the time of a recording. A change fades from whatever plays at that moment, so that the live
/// recording, the editor and the export sound the same.
public struct SoundCurve: Hashable, Sendable {
    /// How long a change takes, in seconds.
    public static let fade = 0.3

    public struct Ramp: Hashable, Sendable {
        public var start: Double
        public var end: Double
        public var from: Double
        public var to: Double
    }

    private struct Change: Hashable {
        var time: Double
        var from: SoundLevels
        var to: SoundLevels
    }

    public let initial: SoundLevels
    private var changes: [Change] = []

    public init(_ initial: SoundLevels) {
        self.initial = initial
    }

    public init(timeline: LayoutTimeline, mix: SoundMix) {
        self.init(SoundLevels(mix, layout: timeline.events[0].layout))
        for event in timeline.events.dropFirst() {
            change(to: SoundLevels(mix, layout: event.layout), at: event.time)
        }
    }

    private var target: SoundLevels {
        changes.last?.to ?? initial
    }

    /// Changes come in the order of their time.
    public mutating func change(to levels: SoundLevels, at time: Double) {
        let time = max(time, changes.last?.time ?? time)
        if changes.last?.time == time {
            changes.removeLast()
        }
        guard levels != target else { return }
        changes.append(Change(time: time, from: self.levels(at: time), to: levels))
    }

    public func levels(at time: Double) -> SoundLevels {
        var low = 0
        var high = changes.count
        while low < high {
            let middle = (low + high) / 2
            if changes[middle].time <= time {
                low = middle + 1
            } else {
                high = middle
            }
        }
        guard low > 0 else { return initial }
        let change = changes[low - 1]
        return change.from.moved(to: change.to, by: ((time - change.time) / Self.fade).clamped(0, 1))
    }

    /// The same curve as ramps of one side, for a player that fades on its own. The ramps do not overlap.
    public func ramps(for side: CameraPosition) -> [Ramp] {
        changes.indices.compactMap { index in
            let change = changes[index]
            var end = change.time + Self.fade
            if index + 1 < changes.count {
                end = min(end, changes[index + 1].time)
            }
            guard end > change.time else { return nil }
            return Ramp(start: change.time, end: end, from: change.from[side], to: levels(at: end)[side])
        }
    }
}

/// Keeps a mix below full scale: unchanged up to the knee, bent towards 1 above it.
public enum SoundLimiter {
    public static let knee: Float = 0.8

    public static func limit(_ sample: Float) -> Float {
        let size = abs(sample)
        guard size > knee else { return sample }
        let room = 1 - knee
        let bent = knee + room * tanhf((size - knee) / room)
        return sample < 0 ? -bent : bent
    }
}
