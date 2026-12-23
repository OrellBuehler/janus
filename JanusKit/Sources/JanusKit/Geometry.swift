public struct LayoutPoint: Codable, Hashable, Sendable {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }

    public static let center = LayoutPoint(x: 0.5, y: 0.5)

    /// The same place in a picture turned by quarter turns against this one; the negative count turns it back.
    public func turned(_ quarterTurns: Int) -> LayoutPoint {
        switch ((quarterTurns % 4) + 4) % 4 {
        case 1: LayoutPoint(x: y, y: 1 - x)
        case 2: LayoutPoint(x: 1 - x, y: 1 - y)
        case 3: LayoutPoint(x: 1 - y, y: x)
        default: self
        }
    }
}

public struct LayoutRect: Codable, Hashable, Sendable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public static let full = LayoutRect(x: 0, y: 0, width: 1, height: 1)

    public var maxX: Double {
        x + width
    }

    public var maxY: Double {
        y + height
    }

    public var center: LayoutPoint {
        LayoutPoint(x: x + width / 2, y: y + height / 2)
    }

    public func contains(_ point: LayoutPoint, margin: Double = 0) -> Bool {
        point.x >= x - margin && point.x <= maxX + margin && point.y >= y - margin && point.y <= maxY + margin
    }

    /// Where this section of a picture reads from it once the picture is enlarged around `center`; below 1 the section
    /// can reach past its edges.
    public func zoomed(by zoom: Double, around center: LayoutPoint) -> LayoutRect {
        LayoutRect(
            x: center.x + (x - center.x) / zoom,
            y: center.y + (y - center.y) / zoom,
            width: width / zoom,
            height: height / zoom
        )
    }
}

public struct LayoutInsets: Codable, Hashable, Sendable {
    public var top: Double
    public var left: Double
    public var bottom: Double
    public var right: Double

    public init(top: Double = 0, left: Double = 0, bottom: Double = 0, right: Double = 0) {
        self.top = top
        self.left = left
        self.bottom = bottom
        self.right = right
    }

    public static let zero = LayoutInsets()
}

public struct Canvas: Codable, Hashable, Sendable {
    public var width: Int
    public var height: Int

    public init(width: Int, height: Int) {
        self.width = width
        self.height = height
    }

    public var aspect: Double {
        Double(width) / Double(height)
    }

    public var isPortrait: Bool {
        height > width
    }

    public var rotated: Canvas {
        Canvas(width: height, height: width)
    }
}

extension Comparable {
    func clamped(_ lower: Self, _ upper: Self) -> Self {
        min(max(self, lower), upper)
    }
}
