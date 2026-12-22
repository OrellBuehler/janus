public struct GridLine: Equatable, Sendable {
    public var start: LayoutPoint
    public var end: LayoutPoint

    public init(start: LayoutPoint, end: LayoutPoint) {
        self.start = start
        self.end = end
    }
}

/// The lines that cut a picture into thirds, interrupted where the small picture lies on them.
public enum ThirdsGrid {
    /// `radius` rounds the corners of `hole`, in the unit of `area`.
    public static func lines(in area: LayoutRect, around hole: LayoutRect? = nil, radius: Double = 0) -> [GridLine] {
        var lines: [GridLine] = []
        for third in [1.0, 2.0] {
            let x = area.x + area.width * third / 3
            let gap = hole.flatMap { hole in
                span(at: x, from: hole.x, to: hole.maxX, low: hole.y, high: hole.maxY, radius: radius)
            }
            for (start, end) in pieces(from: area.y, to: area.maxY, without: gap) {
                lines.append(GridLine(start: LayoutPoint(x: x, y: start), end: LayoutPoint(x: x, y: end)))
            }
        }
        for third in [1.0, 2.0] {
            let y = area.y + area.height * third / 3
            let gap = hole.flatMap { hole in
                span(at: y, from: hole.y, to: hole.maxY, low: hole.x, high: hole.maxX, radius: radius)
            }
            for (start, end) in pieces(from: area.x, to: area.maxX, without: gap) {
                lines.append(GridLine(start: LayoutPoint(x: start, y: y), end: LayoutPoint(x: end, y: y)))
            }
        }
        return lines
    }

    /// The part of a line at `position` that runs inside a rounded rectangle: `from` to `to` across the line, `low`
    /// to `high` along it.
    private static func span(
        at position: Double,
        from: Double,
        to: Double,
        low: Double,
        high: Double,
        radius: Double
    ) -> (Double, Double)? {
        guard position > from, position < to else { return nil }
        let radius = radius.clamped(0, min(to - from, high - low) / 2)
        let edge = min(position - from, to - position)
        let inset = edge < radius ? radius - (radius * radius - (radius - edge) * (radius - edge)).squareRoot() : 0
        return (low + inset, high - inset)
    }

    private static func pieces(from start: Double, to end: Double, without gap: (Double, Double)?) -> [(
        Double,
        Double
    )] {
        guard let gap else { return [(start, end)] }
        return [(start, min(end, gap.0)), (max(start, gap.1), end)].filter { $0.1 > $0.0 }
    }
}
