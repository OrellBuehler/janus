import Foundation

/// The old back camera zooming towards the next one while it still delivers. Factors as shown, times in seconds on the
/// clock of the pictures.
public struct LensLeave: Hashable, Sendable {
    public var from: Double
    public var to: Double
    public var began: Double
    public var duration: Double
    /// Where the camera said it was, in the order of time.
    private var seen: [Sighting] = []

    private struct Sighting: Hashable {
        var time: Double
        var zoom: Double
    }

    public init(from: Double, to: Double, began: Double, duration: Double) {
        self.from = from
        self.to = to
        self.began = began
        self.duration = duration
    }

    /// The camera is on its way to a wider picture.
    public var widens: Bool {
        to < from * 0.999
    }

    /// The system may smooth the ramp: where the camera really was at `time`.
    public mutating func saw(_ zoom: Double, at time: Double) {
        guard zoom > 0, time > seen.last?.time ?? -.infinity else { return }
        seen.append(Sighting(time: time, zoom: zoom))
    }

    /// Where the camera is at `time`: where it was seen, as far as that is behind the ramp it was asked for, else where
    /// that ramp is.
    public func zoom(at time: Double) -> Double {
        let steady = ramp(at: time)
        guard let seen = seenZoom(at: time) else { return steady }
        let late = ramp(at: time - LensGlide.lastPictures)
        return seen.clamped(min(steady, late), max(steady, late))
    }

    private func seenZoom(at time: Double) -> Double? {
        guard let next = seen.firstIndex(where: { $0.time >= time }) else { return seen.last?.zoom }
        guard next > 0 else { return seen[next].zoom }
        let (before, after) = (seen[next - 1], seen[next])
        let progress = (time - before.time) / (after.time - before.time)
        return before.zoom * pow(after.zoom / before.zoom, progress)
    }

    /// A ramp at a steady rate.
    private func ramp(at time: Double) -> Double {
        let progress = duration > 0 ? ((time - began) / duration).clamped(0, 1) : 1
        return from * pow(to / from, progress)
    }
}

/// What the preview draws while the back camera is exchanged and its pictures stand. Zooming in, the last picture of
/// the old camera is enlarged on to the wanted factor, where the new camera starts, which then fades in. Zooming out,
/// the old camera is at its widest at once, but its pictures are drawn enlarged and widen only as fast as the exchange
/// takes; those of the new camera, enlarged as far, carry the movement on. Nothing is ever drawn wider than a camera
/// took it. Factors as shown, times in seconds on the clock of the pictures.
public struct LensGlide: Hashable, Sendable {
    public static let leaveTime = 0.2
    public static let glideTime = 0.6
    /// For a factor asked for on the way.
    public static let turnTime = 0.3
    public static let fadeTime = 0.2
    /// From the picture that stood to a wider factor, on the pictures of the new camera.
    public static let widenTime = 0.5
    /// How long the pictures stop for an exchange, until one was measured.
    public static let usualPause = 0.6
    /// How much longer than the exchange the movement out would take: it is not to slow down to a stop before.
    public static let spareTime = 0.15
    /// What the last pictures of a ramp take to arrive.
    public static let lastPictures = 0.1
    /// The most the last picture of the old camera is enlarged on the way to the wanted factor.
    public static let maxCrop = 2.5

    public private(set) var leaving: LensLeave
    public private(set) var target: Double
    /// The drawn zoom goes from `start` at `began` to `goal` within `duration`, slowing down towards the end. Before
    /// the
    /// new camera is there, `goal` is no wider than the old one gets.
    private var start: Double
    private var goal: Double
    private var began: Double
    private var duration = LensGlide.glideTime
    private var easing = 2.0
    /// How fast the movement of `widens` starts: 0 from a standstill, 2 slows down evenly.
    private var push = 0.0
    /// Until another factor is asked for, the drawn zoom is that of the camera before `began`.
    private var follows = true
    private var arrived: Double?
    /// The new camera's pictures carry the zoom to a wider factor.
    private var widens = false

    /// `enlarged` is by how much the pictures of the camera that leaves were still enlarged for the movement before,
    /// `pause` how long the pictures stopped for the last exchange.
    public init(leaving: LensLeave, to target: Double, enlarged: Double = 1, pause: Double = LensGlide.usualPause) {
        self.leaving = leaving
        self.target = target
        goal = max(target, leaving.to)
        guard !leaving.widens else {
            start = leaving.from * max(enlarged, 1)
            began = leaving.began
            duration = Self.wait(for: leaving.to, from: leaving.from) + pause.clamped(0.3, 0.9) + Self.spareTime
            easing = 1.5
            follows = false
            return
        }
        guard enlarged < 1.001 else {
            start = leaving.from * enlarged
            began = leaving.began
            duration += leaving.duration
            follows = false
            return
        }
        start = leaving.to
        began = leaving.began + leaving.duration
        let way = abs(log2(goal / leaving.to))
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

    /// How long the exchange waits once the old camera is on its way to `goal`. Its pictures stop with it: zooming out
    /// the widest one is to be there before.
    public static func wait(for goal: Double, from current: Double) -> Double {
        goal < current ? leaveTime + lastPictures : leaveTime * 0.75
    }

    /// How long the pictures stopped for this exchange, once it is through.
    public var pause: Double? {
        arrived.map { time in
            let waited = leaving.duration > 0 ? Self.wait(for: leaving.to, from: leaving.from) : 0
            return max(time - leaving.began - waited, 0)
        }
    }

    /// Where the old camera really was: its pictures are enlarged by what they lack. Zooming in they are drawn as they
    /// come.
    public mutating func saw(_ zoom: Double, at time: Double) {
        guard leaving.widens else { return }
        leaving.saw(zoom, at: time)
    }

    /// The drawn zoom at `time`.
    public func zoom(at time: Double) -> Double {
        if follows, time < began {
            return leaving.zoom(at: time)
        }
        let progress = duration > 0 ? ((time - began) / duration).clamped(0, 1) : 1
        let way = widens
            ? progress * progress * (3 - 2 * progress) + push * progress * (1 - progress) * (1 - progress)
            : 1 - pow(1 - progress, easing)
        return start * pow(goal / start, way)
    }

    /// How fast the drawn zoom gets wider, in powers of two a second.
    private func wideningSpeed(at time: Double) -> Double {
        let step = 0.001
        return max(log2(zoom(at: time) / zoom(at: time + step)) / step, 0)
    }

    /// What a picture the old camera took at `captured` shows at `time`: never more than it has.
    public func zoom(at time: Double, ofPictureAt captured: Double) -> Double {
        max(zoom(at: time), leaving.zoom(at: captured))
    }

    /// By how much to enlarge that picture for it.
    public func scale(at time: Double, ofPictureAt captured: Double) -> Double {
        zoom(at: time, ofPictureAt: captured) / leaving.zoom(at: captured)
    }

    /// By how much to enlarge the pictures of the new camera, which takes them at the wanted factor.
    public func newScale(at time: Double) -> Double {
        widens ? max(zoom(at: time) / target, 1) : 1
    }

    /// Another factor is wanted: on from what is drawn now. Once the new camera is there it zooms by itself.
    public mutating func turn(to factor: Double, at time: Double) {
        guard !hasArrived, abs(factor - target) > 0.001 else { return }
        target = factor
        move(to: max(factor, leaving.to), at: time)
    }

    private mutating func move(to factor: Double, at time: Double) {
        start = zoom(at: time)
        began = time
        goal = factor
        duration = Self.turnTime
        easing = 2
        follows = false
        widens = false
    }

    public var hasArrived: Bool {
        arrived != nil
    }

    /// The first picture of the new camera is there, over the one the old camera took at `captured`.
    public mutating func arrive(at time: Double, over captured: Double) {
        guard !hasArrived else { return }
        arrived = time
        let shown = zoom(at: time, ofPictureAt: captured)
        guard shown > target * 1.001 else { return }
        // A picture that stood starts gently, as it is still to be seen then. One that moved goes on as fast.
        let stood = shown > zoom(at: time) * 1.001
        let speed = stood ? 0 : wideningSpeed(at: time)
        let way = log2(shown / target)
        start = shown
        began = time
        goal = target
        duration = speed > 0 ? min(Self.widenTime, 2 * way / speed) : Self.widenTime
        push = speed * duration / way
        follows = false
        widens = true
    }

    /// That picture does not count after all: another camera follows.
    public mutating func awaitAnother(at time: Double) {
        if widens {
            move(to: max(target, leaving.to), at: time)
        }
        arrived = nil
    }

    /// How much of the new camera's picture shows.
    public func opacity(at time: Double) -> Double {
        arrived.map { ((time - $0) / Self.fadeTime).clamped(0, 1) } ?? 0
    }

    /// The new camera's picture is all there is to see.
    public func isOver(at time: Double) -> Bool {
        opacity(at: time) >= 1 && (!widens || time >= began + duration)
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
