import Foundation

/// The old back camera zooming towards the next one while it still delivers. Factors as shown, times in seconds on the
/// clock of the pictures.
public struct LensLeave: Hashable, Sendable {
    public var from: Double
    public var to: Double
    public var began: Double
    public var duration: Double

    public init(from: Double, to: Double, began: Double, duration: Double) {
        self.from = from
        self.to = to
        self.began = began
        self.duration = duration
    }

    /// Where a camera that ramps at a steady rate is at `time`.
    public func zoom(at time: Double) -> Double {
        let progress = duration > 0 ? ((time - began) / duration).clamped(0, 1) : 1
        return from * pow(to / from, progress)
    }
}

/// What the preview draws while the back camera is exchanged and its pictures stand: the movement of the old camera
/// goes on over its last picture to the wanted factor, where the new camera starts, which then fades in. Factors as
/// shown, times in seconds on the clock of the pictures.
public struct LensGlide: Hashable, Sendable {
    public static let leaveTime = 0.2
    public static let glideTime = 0.6
    /// For a factor asked for on the way.
    public static let turnTime = 0.3
    public static let fadeTime = 0.2
    /// The most the last picture of the old camera is enlarged on the way to the wanted factor.
    public static let maxCrop = 2.5

    public let leaving: LensLeave
    public private(set) var target: Double
    /// The drawn zoom goes from `start` at `began` to `target` within `duration`, slowing down towards the end.
    private var start: Double
    private var began: Double
    private var duration = LensGlide.glideTime
    private var easing = 2.0
    /// Until another factor is asked for, the drawn zoom is that of the camera before `began`.
    private var follows = true
    private var arrived: Double?

    public init(leaving: LensLeave, to target: Double) {
        self.leaving = leaving
        self.target = target
        start = leaving.to
        began = leaving.began + leaving.duration
        let way = abs(log2(target / leaving.to))
        guard way > 0.001 else {
            duration = 0
            return
        }
        // As fast at the start as the camera was, so that no step shows.
        let speed = leaving.duration > 0 ? abs(log2(leaving.to / leaving.from)) / leaving.duration : 0
        easing = (speed * duration / way).clamped(2, 4)
    }

    /// Where the old camera goes while it still delivers. Zooming in, only as far as its picture can be enlarged to
    /// the wanted factor afterwards; zooming out, as wide as it goes.
    public static func leave(from current: Double, to wanted: Double, old: ClosedRange<Double>) -> Double {
        let goal = wanted > current ? max(current, wanted / maxCrop) : wanted
        return goal.clamped(min(old.lowerBound, current), max(old.upperBound, current))
    }

    /// The drawn zoom at `time`.
    public func zoom(at time: Double) -> Double {
        if follows, time < began {
            return leaving.zoom(at: time)
        }
        let progress = duration > 0 ? ((time - began) / duration).clamped(0, 1) : 1
        return start * pow(target / start, 1 - pow(1 - progress, easing))
    }

    /// By how much to enlarge a picture the old camera took at `captured` to show the drawn zoom of `time`; below 1 it
    /// gets smaller than its pane.
    public func scale(at time: Double, ofPictureAt captured: Double) -> Double {
        zoom(at: time) / leaving.zoom(at: captured)
    }

    /// Another factor is wanted: on from what is drawn now.
    public mutating func turn(to factor: Double, at time: Double) {
        guard abs(factor - target) > 0.001 else { return }
        start = zoom(at: time)
        began = time
        target = factor
        duration = Self.turnTime
        easing = 2
        follows = false
    }

    public var hasArrived: Bool {
        arrived != nil
    }

    /// The first picture of the new camera is there.
    public mutating func arrive(at time: Double) {
        arrived = arrived ?? time
    }

    /// That picture does not count after all: another camera follows.
    public mutating func awaitAnother() {
        arrived = nil
    }

    /// How much of the new camera's picture shows.
    public func opacity(at time: Double) -> Double {
        arrived.map { ((time - $0) / Self.fadeTime).clamped(0, 1) } ?? 0
    }

    /// The new camera's picture is all there is to see.
    public func isOver(at time: Double) -> Bool {
        opacity(at: time) >= 1
    }

    /// Whether what is drawn still changes without a new picture.
    public func isMoving(at time: Double) -> Bool {
        hasArrived ? !isOver(at: time) : time < began + duration
    }
}

public enum PicturePause {
    /// The longest time between two pictures of which the later one came after `since`; `times` are in order.
    public static func longest(_ times: [Double], since: Double) -> Double {
        zip(times, times.dropFirst()).filter { $0.1 > since }.map { $0.1 - $0.0 }.max() ?? 0
    }
}
