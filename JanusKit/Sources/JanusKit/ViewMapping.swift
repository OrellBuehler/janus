public struct ViewMapping: Hashable, Sendable {
    public var viewWidth: Double
    public var viewHeight: Double
    public var canvas: Canvas
    public var quarterTurns: Int
    public var fill: Bool

    public init(viewWidth: Double, viewHeight: Double, canvas: Canvas, quarterTurns: Int = 0, fill: Bool = false) {
        self.viewWidth = viewWidth
        self.viewHeight = viewHeight
        self.canvas = canvas
        self.quarterTurns = ((quarterTurns % 4) + 4) % 4
        self.fill = fill
    }

    var displayedAspect: Double {
        quarterTurns % 2 == 0 ? canvas.aspect : 1 / canvas.aspect
    }

    public var displayRect: LayoutRect {
        guard viewWidth > 0, viewHeight > 0 else { return .full }
        let viewAspect = viewWidth / viewHeight
        var width = 1.0
        var height = 1.0
        if (displayedAspect > viewAspect) != fill {
            height = viewAspect / displayedAspect
        } else {
            width = displayedAspect / viewAspect
        }
        return LayoutRect(x: (1 - width) / 2, y: (1 - height) / 2, width: width, height: height)
    }

    func canvasPoint(display: LayoutPoint) -> LayoutPoint {
        switch quarterTurns {
        case 1: LayoutPoint(x: display.y, y: 1 - display.x)
        case 2: LayoutPoint(x: 1 - display.x, y: 1 - display.y)
        case 3: LayoutPoint(x: 1 - display.y, y: display.x)
        default: display
        }
    }

    public var canvasCorners: [LayoutPoint] {
        [
            LayoutPoint(x: 0, y: 0),
            LayoutPoint(x: 1, y: 0),
            LayoutPoint(x: 0, y: 1),
            LayoutPoint(x: 1, y: 1),
        ].map(canvasPoint(display:))
    }

    public func canvasPoint(view: LayoutPoint) -> LayoutPoint {
        let rect = displayRect
        let display = LayoutPoint(x: (view.x - rect.x) / rect.width, y: (view.y - rect.y) / rect.height)
        let point = canvasPoint(display: display)
        return LayoutPoint(x: point.x.clamped(0, 1), y: point.y.clamped(0, 1))
    }

    public func canvasDelta(view delta: LayoutPoint) -> LayoutPoint {
        let rect = displayRect
        let x = delta.x / rect.width
        let y = delta.y / rect.height
        switch quarterTurns {
        case 1: return LayoutPoint(x: y, y: -x)
        case 2: return LayoutPoint(x: -x, y: -y)
        case 3: return LayoutPoint(x: -y, y: x)
        default: return LayoutPoint(x: x, y: y)
        }
    }

    public func viewRect(canvas rect: LayoutRect) -> LayoutRect {
        let corners = [
            LayoutPoint(x: rect.x, y: rect.y),
            LayoutPoint(x: rect.maxX, y: rect.maxY),
        ].map { point -> LayoutPoint in
            let display: LayoutPoint = switch quarterTurns {
            case 1: LayoutPoint(x: 1 - point.y, y: point.x)
            case 2: LayoutPoint(x: 1 - point.x, y: 1 - point.y)
            case 3: LayoutPoint(x: point.y, y: 1 - point.x)
            default: point
            }
            return LayoutPoint(
                x: displayRect.x + display.x * displayRect.width,
                y: displayRect.y + display.y * displayRect.height
            )
        }
        let minX = min(corners[0].x, corners[1].x)
        let minY = min(corners[0].y, corners[1].y)
        return LayoutRect(
            x: minX,
            y: minY,
            width: abs(corners[0].x - corners[1].x),
            height: abs(corners[0].y - corners[1].y)
        )
    }
}
