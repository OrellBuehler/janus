import Foundation

/// What one camera is asked for: how much brighter or darker, and the place it focuses on and measures the light at.
public struct CameraExposure: Hashable, Sendable {
    /// In stops (EV).
    public var bias: Double
    /// In the picture as the sensor delivers it; nil leaves focus and metering to the camera.
    public var point: LayoutPoint?
    /// Counts the taps: the same place tapped again focuses again.
    public var tap: Int
    /// Focus and exposure stay as they are once the camera has settled on the place.
    public var isLocked: Bool

    public init(bias: Double = 0, point: LayoutPoint? = nil, tap: Int = 0, isLocked: Bool = false) {
        self.bias = bias
        self.point = point
        self.tap = tap
        self.isLocked = isLocked
    }

    public static let auto = CameraExposure()
}

public enum ExposureLimits {
    /// How far the dial goes, and how far a drag goes on top of it, in stops.
    public static let range = 2.0
    public static let stepsPerStop = 3

    /// The nearest third of a stop within the range.
    public static func snapped(_ bias: Double) -> Double {
        let steps = Double(stepsPerStop)
        return (bias.clamped(-range, range) * steps).rounded() / steps
    }

    /// A drag moves the brightness in steps nobody sees, so the camera gets fewer of them.
    static func rounded(_ bias: Double) -> Double {
        (bias * 20).rounded() / 20
    }
}

/// The exposure a camera was locked at. It carries over to another format, where the shutter can have less time, and
/// a new brightness counts from it.
public struct LockedExposure: Hashable, Sendable {
    public struct Limits: Hashable, Sendable {
        /// In seconds; the longest is the length of a frame.
        public var duration: ClosedRange<Double>
        public var iso: ClosedRange<Double>

        public init(duration: ClosedRange<Double>, iso: ClosedRange<Double>) {
            self.duration = duration
            self.iso = iso
        }
    }

    public var duration: Double
    public var iso: Double
    /// The brightness that was set when the camera was locked, in stops.
    public var bias: Double

    public init(duration: Double, iso: Double, bias: Double) {
        self.duration = duration
        self.iso = iso
        self.bias = bias
    }

    /// Keeps the shutter and lets the sensitivity follow, until that reaches its end.
    public func settings(bias wanted: Double, within limits: Limits) -> (duration: Double, iso: Double) {
        let light = duration * iso * pow(2, wanted - bias)
        let time = duration.clamped(limits.duration.lowerBound, limits.duration.upperBound)
        let iso = (light / time).clamped(limits.iso.lowerBound, limits.iso.upperBound)
        return ((light / iso).clamped(limits.duration.lowerBound, limits.duration.upperBound), iso)
    }

    /// For a camera that cannot be set by hand and was locked again, at `duration` and `iso` with `bias` set: what to
    /// add to a wanted bias for it to give the light of the first lock.
    public func correction(duration: Double, iso: Double, bias: Double) -> Double {
        let measured = duration * iso
        guard measured > 0 else { return 0 }
        return bias - self.bias + log2(self.duration * self.iso / measured)
    }
}

/// The exposure as set on the camera screen. The dial holds for every camera until it is moved again. A tap on a
/// picture lets its camera focus and measure there, with a brightness of its own on top of the dial, until the
/// scene changes; a locked place stays until the next tap.
public struct ExposureControl: Hashable, Sendable {
    public struct Spot: Hashable, Sendable {
        public let camera: CameraPosition
        public let point: LayoutPoint
        public let tap: Int
        public let isLocked: Bool
        public fileprivate(set) var bias = 0.0
        fileprivate var scale = 1.0

        /// Where the place lies in the picture now: a zoom around the middle moves it.
        public var shownPoint: LayoutPoint {
            LayoutPoint(x: 0.5 + (point.x - 0.5) * scale, y: 0.5 + (point.y - 0.5) * scale)
        }
    }

    public private(set) var bias = 0.0
    public private(set) var spot: Spot?
    private var taps = 0

    public init() {}

    public mutating func setBias(_ value: Double) {
        bias = ExposureLimits.snapped(value)
    }

    /// `point` is in the picture as the sensor delivers it.
    public mutating func tap(_ camera: CameraPosition, at point: LayoutPoint, locks: Bool = false) {
        taps += 1
        spot = Spot(camera: camera, point: point, tap: taps, isLocked: locks)
    }

    public func isLocked(_ camera: CameraPosition) -> Bool {
        spot?.camera == camera && spot?.isLocked == true
    }

    public mutating func adjustSpot(by delta: Double) {
        guard let current = spot?.bias else { return }
        spot?.bias = (current + delta).clamped(-ExposureLimits.range, ExposureLimits.range)
    }

    public mutating func clearSpot() {
        spot = nil
    }

    /// A zoom shows another part of the scene: like a new scene it ends a tapped place. A locked one stays, and moves
    /// in the picture with what it shows.
    public mutating func zoomed(_ camera: CameraPosition, by ratio: Double) {
        guard spot?.camera == camera, ratio > 0, abs(ratio - 1) > 1e-6 else { return }
        if spot?.isLocked == true {
            spot?.scale *= ratio
        } else {
            spot = nil
        }
    }

    public mutating func sceneChanged() {
        if spot?.isLocked == false {
            spot = nil
        }
    }

    /// What each camera gets. One camera shown twice has one exposure, whichever of its pictures was tapped.
    public func cameras(shownTwice: Bool) -> [CameraPosition: CameraExposure] {
        var result: [CameraPosition: CameraExposure] = [:]
        for camera in CameraPosition.allCases {
            guard let spot, shownTwice || spot.camera == camera else {
                result[camera] = CameraExposure(bias: bias)
                continue
            }
            result[camera] = CameraExposure(
                bias: bias + ExposureLimits.rounded(spot.bias),
                point: spot.point,
                tap: spot.tap,
                isLocked: spot.isLocked
            )
        }
        return result
    }
}

public extension Pane {
    /// The place in the picture as the sensor delivers it that shows at `point` of the canvas: the way the shader
    /// takes (`paneVertex`), through the crop, the mirroring and the quarter turns that make the picture upright.
    func sensorPoint(
        canvas point: LayoutPoint,
        canvasAspect: Double,
        sourceAspect: Double,
        mirrored: Bool,
        turns: Int
    ) -> LayoutPoint {
        guard frame.width > 0, frame.height > 0 else { return .center }
        let shown = sourceRect(canvasAspect: canvasAspect, sourceAspect: sourceAspect)
        let x = ((point.x - frame.x) / frame.width).clamped(0, 1)
        let y = ((point.y - frame.y) / frame.height).clamped(0, 1)
        return LayoutPoint(
            x: shown.x + (mirrored ? 1 - x : x) * shown.width,
            y: shown.y + y * shown.height
        ).turned(turns)
    }

    /// The way back: where on the canvas a place of the sensor's picture shows, nil when the pane does not show it.
    func canvasPoint(
        sensor point: LayoutPoint,
        canvasAspect: Double,
        sourceAspect: Double,
        mirrored: Bool,
        turns: Int
    ) -> LayoutPoint? {
        let shown = sourceRect(canvasAspect: canvasAspect, sourceAspect: sourceAspect)
        guard shown.width > 0, shown.height > 0 else { return nil }
        let upright = point.turned(-turns)
        let x = (upright.x - shown.x) / shown.width
        let y = (upright.y - shown.y) / shown.height
        let inside = LayoutRect.full.contains(LayoutPoint(x: x, y: y), margin: 1e-6)
        guard inside else { return nil }
        return LayoutPoint(
            x: frame.x + (mirrored ? 1 - x : x) * frame.width,
            y: frame.y + y * frame.height
        )
    }
}

public extension LayoutState {
    /// Where the tapped place of a camera shows on the canvas: nil in the small picture, below it and outside of
    /// what the pane shows.
    func spotPoint(
        _ spot: ExposureControl.Spot,
        canvasAspect: Double,
        sourceAspect: Double,
        mirrored: Bool,
        turns: Int
    ) -> LayoutPoint? {
        guard let index = paneIndex(for: spot.camera), index != pipIndex else { return nil }
        let point = panes[index].canvasPoint(
            sensor: spot.shownPoint,
            canvasAspect: canvasAspect,
            sourceAspect: sourceAspect,
            mirrored: mirrored,
            turns: turns
        )
        guard let point, pipIndex.map({ !panes[$0].frame.contains(point) }) ?? true else { return nil }
        return point
    }

    /// Whether a drag changes the brightness at the tapped place instead of moving a picture: it goes up or down,
    /// in the pane of that place. Where the picture itself can slide up and down, it has to start within `reach`
    /// of the place.
    func dragSetsExposure(
        startingAt start: LayoutPoint,
        moving delta: LayoutPoint,
        spot: LayoutPoint,
        reach: LayoutPoint,
        canvasAspect: Double,
        sourceAspect: Double
    ) -> Bool {
        guard abs(delta.y) > abs(delta.x) * canvasAspect, !isNearDivider(start),
              let index = paneIndex(at: start), index != pipIndex, index == paneIndex(at: spot)
        else { return false }
        if abs(start.x - spot.x) <= reach.x, abs(start.y - spot.y) <= reach.y {
            return true
        }
        let shown = panes[index].sourceRect(canvasAspect: canvasAspect, sourceAspect: sourceAspect)
        return 1 - shown.height < 1e-3
    }
}
