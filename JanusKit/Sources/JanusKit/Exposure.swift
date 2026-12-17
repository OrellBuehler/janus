/// What one camera is asked for: how much brighter or darker, and the place it focuses on and measures the light at.
public struct CameraExposure: Hashable, Sendable {
    /// In stops (EV).
    public var bias: Double
    /// In the picture as the sensor delivers it; nil leaves focus and metering to the camera.
    public var point: LayoutPoint?
    /// Counts the taps: the same place tapped again focuses again.
    public var tap: Int

    public init(bias: Double = 0, point: LayoutPoint? = nil, tap: Int = 0) {
        self.bias = bias
        self.point = point
        self.tap = tap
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
}

/// The exposure as set on the camera screen. The dial holds for every camera until it is moved again. A tap on a
/// picture lets its camera focus and measure there, with a brightness of its own on top of the dial, until the
/// scene changes.
public struct ExposureControl: Hashable, Sendable {
    public struct Spot: Hashable, Sendable {
        public let camera: CameraPosition
        public let point: LayoutPoint
        public let tap: Int
        public fileprivate(set) var bias = 0.0
    }

    public private(set) var bias = 0.0
    public private(set) var spot: Spot?
    private var taps = 0

    public init() {}

    public mutating func setBias(_ value: Double) {
        bias = ExposureLimits.snapped(value)
    }

    /// `point` is in the picture as the sensor delivers it.
    public mutating func tap(_ camera: CameraPosition, at point: LayoutPoint) {
        taps += 1
        spot = Spot(camera: camera, point: point, tap: taps)
    }

    public mutating func adjustSpot(by delta: Double) {
        guard let current = spot?.bias else { return }
        spot?.bias = (current + delta).clamped(-ExposureLimits.range, ExposureLimits.range)
    }

    public mutating func clearSpot() {
        spot = nil
    }

    /// What each camera gets. One camera shown twice has one exposure, whichever of its pictures was tapped.
    public func cameras(shownTwice: Bool) -> [CameraPosition: CameraExposure] {
        var result: [CameraPosition: CameraExposure] = [:]
        for camera in CameraPosition.allCases {
            guard let spot, shownTwice || spot.camera == camera else {
                result[camera] = CameraExposure(bias: bias)
                continue
            }
            result[camera] = CameraExposure(bias: bias + spot.bias, point: spot.point, tap: spot.tap)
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
            sensor: spot.point,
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
