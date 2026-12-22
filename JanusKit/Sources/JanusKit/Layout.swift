public enum CameraPosition: String, Codable, CaseIterable, Sendable {
    case back
    case front

    public var other: CameraPosition {
        self == .back ? .front : .back
    }
}

public enum LayoutPreset: String, Codable, CaseIterable, Sendable {
    case pip
    case sideBySide
    case topBottom
}

public struct Pane: Codable, Hashable, Sendable {
    public var camera: CameraPosition
    public var frame: LayoutRect
    public var zIndex: Int
    public var cornerRadius: Double
    public var cropZoom: Double
    public var cropCenter: LayoutPoint
    /// 0 is a rectangle, 1 rounds the shorter side completely (a circle when the pane is square). Wins over
    /// `cornerRadius`, which older files carry alone.
    public var roundness: Double?
    /// The part of half the shorter side over which the edge fades out, 0 to 1.
    public var feather: Double?
    /// The section of the small picture comes from the face in it, not from `cropCenter` (see `following`).
    public var followsFace: Bool?

    public init(
        camera: CameraPosition,
        frame: LayoutRect,
        zIndex: Int = 0,
        cornerRadius: Double = 0,
        cropZoom: Double = 1,
        cropCenter: LayoutPoint = .center,
        roundness: Double? = nil,
        feather: Double? = nil,
        followsFace: Bool? = nil
    ) {
        self.camera = camera
        self.frame = frame
        self.zIndex = zIndex
        self.cornerRadius = cornerRadius
        self.cropZoom = cropZoom
        self.cropCenter = cropCenter
        self.roundness = roundness
        self.feather = feather
        self.followsFace = followsFace
    }

    /// The corner radius in the unit of `width` and `height`.
    public func radius(width: Double, height: Double) -> Double {
        let half = min(width, height) / 2
        if let roundness {
            return roundness.clamped(0, 1) * half
        }
        return min(cornerRadius * height, half)
    }

    /// The width of the fading edge in the unit of `width` and `height`.
    public func featherWidth(width: Double, height: Double) -> Double {
        (feather ?? 0).clamped(0, 1) * min(width, height) / 2
    }
}

public struct PiPStyle: Codable, Hashable, Sendable {
    public var roundness: Double
    public var feather: Double

    public init(roundness: Double = 0.2, feather: Double = 0) {
        self.roundness = roundness
        self.feather = feather
    }
}

public enum PiPCorner: Sendable {
    case topLeft, topRight, bottomLeft, bottomRight

    public init(right: Bool, bottom: Bool) {
        self = switch (right, bottom) {
        case (false, false): .topLeft
        case (true, false): .topRight
        case (false, true): .bottomLeft
        case (true, true): .bottomRight
        }
    }

    public var isRight: Bool {
        self == .topRight || self == .bottomRight
    }

    public var isBottom: Bool {
        self == .bottomLeft || self == .bottomRight
    }
}

public struct LayoutState: Codable, Hashable, Sendable {
    public var preset: LayoutPreset
    public var primary: CameraPosition
    public var panes: [Pane]

    public init(preset: LayoutPreset, primary: CameraPosition, panes: [Pane]) {
        self.preset = preset
        self.primary = primary
        self.panes = panes
    }
}

public enum LayoutLimits {
    public static let pipMinSize = 0.15
    public static let pipMaxSize = 1.0
    /// The most of the canvas the small picture covers: a square one over the full width of a 9:16 canvas. A wide
    /// one reaches the full width with less, a tall one stops before it hides the large picture.
    public static let pipMaxArea = 9.0 / 16.0
    /// From this size on a released picture takes the whole side of the canvas.
    public static let pipFullSizeSnap = 0.9
    public static let pipDefaultSize = 0.3
    public static let pipMargin = 0.04
    public static let pipCornerRadius = 0.1
    public static let dividerMin = 0.3
    public static let dividerMax = 0.7
    public static let maxCropZoom = 4.0
    /// How far beside the small picture a pinch still counts for it.
    public static let pipPinchMargin = 0.08
    public static let pipMinAspect = 0.5
    public static let pipMaxAspect = 2.0
    public static let pipVerticalAspect = 9.0 / 16.0
    public static let pipSquareAspect = 1.0
    public static let pipHorizontalAspect = 16.0 / 9.0
    public static let pipSnapAspects = [pipVerticalAspect, pipSquareAspect, pipHorizontalAspect]
    public static let pipSnapTolerance = 0.12
    public static let pipAttachDistance = 0.06
}

public extension LayoutState {
    static func preset(
        _ preset: LayoutPreset,
        primary: CameraPosition = .back,
        canvasAspect: Double = 9.0 / 16.0
    ) -> LayoutState {
        let secondary = primary.other
        let panes: [Pane]
        switch preset {
        case .pip:
            let size = LayoutLimits.pipDefaultSize
            let marginX = LayoutLimits.pipMargin
            let marginY = LayoutLimits.pipMargin * canvasAspect
            let frame = LayoutRect(x: 1 - marginX - size, y: 1 - marginY - size, width: size, height: size)
            panes = [
                Pane(camera: primary, frame: .full),
                Pane(camera: secondary, frame: frame, zIndex: 1, cornerRadius: LayoutLimits.pipCornerRadius),
            ]
        case .sideBySide:
            panes = [
                Pane(camera: primary, frame: LayoutRect(x: 0, y: 0, width: 0.5, height: 1)),
                Pane(camera: secondary, frame: LayoutRect(x: 0.5, y: 0, width: 0.5, height: 1)),
            ]
        case .topBottom:
            panes = [
                Pane(camera: primary, frame: LayoutRect(x: 0, y: 0, width: 1, height: 0.5)),
                Pane(camera: secondary, frame: LayoutRect(x: 0, y: 0.5, width: 1, height: 0.5)),
            ]
        }
        return LayoutState(preset: preset, primary: primary, panes: panes)
    }

    var pipIndex: Int? {
        guard preset == .pip, panes.count == 2 else { return nil }
        return panes.indices.max { panes[$0].zIndex < panes[$1].zIndex }
    }

    var sortedPanes: [Pane] {
        panes.sorted { $0.zIndex < $1.zIndex }
    }

    func paneIndex(at point: LayoutPoint) -> Int? {
        panes.indices
            .filter { panes[$0].frame.contains(point) }
            .max { panes[$0].zIndex < panes[$1].zIndex }
    }

    func paneIndex(for camera: CameraPosition) -> Int? {
        panes.firstIndex { $0.camera == camera }
    }

    var dividerFraction: Double? {
        guard panes.count == 2 else { return nil }
        switch preset {
        case .pip: return nil
        case .sideBySide: return panes[0].frame.width
        case .topBottom: return panes[0].frame.height
        }
    }

    func isNearDivider(_ point: LayoutPoint, tolerance: Double = 0.04) -> Bool {
        guard let fraction = dividerFraction else { return false }
        let position = preset == .sideBySide ? point.x : point.y
        return abs(position - fraction) <= tolerance
    }

    mutating func apply(_ preset: LayoutPreset, canvasAspect: Double) {
        self = .preset(preset, primary: primary, canvasAspect: canvasAspect)
    }

    mutating func swap() {
        guard panes.count == 2 else { return }
        let first = panes[0]
        panes[0].camera = panes[1].camera
        panes[0].cropZoom = panes[1].cropZoom
        panes[0].cropCenter = panes[1].cropCenter
        panes[1].camera = first.camera
        panes[1].cropZoom = first.cropZoom
        panes[1].cropCenter = first.cropCenter
        primary = primary.other
    }

    mutating func movePiP(by delta: LayoutPoint) {
        guard let index = pipIndex else { return }
        var frame = panes[index].frame
        frame.x = (frame.x + delta.x).clamped(0, 1 - frame.width)
        frame.y = (frame.y + delta.y).clamped(0, 1 - frame.height)
        panes[index].frame = frame
    }

    mutating func setPiPStyle(_ style: PiPStyle) {
        guard let index = pipIndex else { return }
        panes[index].roundness = style.roundness.clamped(0, 1)
        panes[index].feather = style.feather.clamped(0, 1)
    }

    /// Where the corner to resize from sits: the one that points to the middle of the canvas.
    var pipResizeCorner: PiPCorner? {
        guard let index = pipIndex else { return nil }
        let center = panes[index].frame.center
        return PiPCorner(right: center.x < 0.5, bottom: center.y < 0.5)
    }

    /// Drags one corner; the opposite corner stays where it is until the picture reaches the edge of the canvas and
    /// pushes it on.
    mutating func resizePiP(corner: PiPCorner, by delta: LayoutPoint, canvasAspect: Double) {
        guard let index = pipIndex, canvasAspect > 0 else { return }
        let frame = panes[index].frame
        var width = frame.width + (corner.isRight ? delta.x : -delta.x)
        var height = frame.height + (corner.isBottom ? delta.y : -delta.y)
        let smallest = LayoutLimits.pipMinSize * LayoutLimits.pipMinAspect
        width = width.clamped(smallest, LayoutLimits.pipMaxSize)
        height = height.clamped(smallest, LayoutLimits.pipMaxSize)
        let low = LayoutLimits.pipMinAspect / canvasAspect
        let high = LayoutLimits.pipMaxAspect / canvasAspect
        let widthLeads = abs(delta.x) >= abs(delta.y)
        if width / height > high {
            if widthLeads { height = width / high } else { width = height * high }
        } else if width / height < low {
            if widthLeads { height = width / low } else { width = height * low }
        }
        (width, height) = Self.limitedPiPSize(width: width, height: height)
        panes[index].frame = LayoutRect(
            x: (corner.isRight ? frame.x : frame.maxX - width).clamped(0, 1 - width),
            y: (corner.isBottom ? frame.y : frame.maxY - height).clamped(0, 1 - height),
            width: width,
            height: height
        )
    }

    func pipAspect(canvasAspect: Double) -> Double? {
        pipIndex.map { panes[$0].pixelAspect(canvasAspect: canvasAspect) }
    }

    mutating func resizePiP(scale: Double) {
        guard let index = pipIndex, scale > 0 else { return }
        let frame = panes[index].frame
        let (width, height) = Self.limitedPiPSize(width: frame.width * scale, height: frame.height * scale)
        panes[index].frame = Self.pipFrame(center: frame.center, width: width, height: height)
    }

    mutating func reshapePiP(scaleX: Double, scaleY: Double, canvasAspect: Double) {
        guard let index = pipIndex, scaleX > 0, scaleY > 0, canvasAspect > 0 else { return }
        let frame = panes[index].frame
        var width = frame.width * scaleX
        var height = frame.height * scaleY
        let low = LayoutLimits.pipMinAspect / canvasAspect
        let high = LayoutLimits.pipMaxAspect / canvasAspect
        // At the aspect limit the side the fingers moved less follows the other one.
        let widthLeads = max(scaleX, 1 / scaleX) >= max(scaleY, 1 / scaleY)
        if width / height > high {
            if widthLeads { height = width / high } else { width = height * high }
        } else if width / height < low {
            if widthLeads { height = width / low } else { width = height * low }
        }
        (width, height) = Self.limitedPiPSize(width: width, height: height)
        panes[index].frame = Self.pipFrame(center: frame.center, width: width, height: height)
    }

    mutating func setPiPAspect(_ aspect: Double, canvasAspect: Double) {
        guard let index = pipIndex, aspect > 0, canvasAspect > 0 else { return }
        let frame = panes[index].frame
        let target = aspect.clamped(LayoutLimits.pipMinAspect, LayoutLimits.pipMaxAspect)
        let ratio = target / canvasAspect
        let area = frame.width * frame.height
        let height = (area / ratio).squareRoot()
        let (width, limitedHeight) = Self.limitedPiPSize(width: height * ratio, height: height)
        panes[index].frame = Self.pipFrame(center: frame.center, width: width, height: limitedHeight)
    }

    mutating func snapPiPAspect(canvasAspect: Double, tolerance: Double = LayoutLimits.pipSnapTolerance) {
        guard let current = pipAspect(canvasAspect: canvasAspect), current > 0 else { return }
        let nearest = LayoutLimits.pipSnapAspects.min { distance(current, $0) < distance(current, $1) }
        guard let nearest, distance(current, nearest) <= tolerance else { return }
        setPiPAspect(nearest, canvasAspect: canvasAspect)
    }

    /// A picture that almost spans the canvas is meant to span it.
    mutating func snapPiPSize() {
        guard let index = pipIndex else { return }
        let frame = panes[index].frame
        let longer = max(frame.width, frame.height)
        guard longer >= LayoutLimits.pipFullSizeSnap else { return }
        resizePiP(scale: 1 / longer)
    }

    /// Where the small picture comes to rest when the fingers let go of it after a change of its size.
    mutating func settlePiP(canvasAspect: Double, insets: LayoutInsets = .zero) {
        snapPiPAspect(canvasAspect: canvasAspect)
        snapPiPSize()
        snapPiP(canvasAspect: canvasAspect, insets: insets, within: LayoutLimits.pipAttachDistance)
    }

    private func distance(_ lhs: Double, _ rhs: Double) -> Double {
        max(lhs / rhs, rhs / lhs) - 1
    }

    /// Scales both sides together so that the longer one and the area stay within the size limits.
    private static func limitedPiPSize(width: Double, height: Double) -> (Double, Double) {
        let longer = max(width, height)
        guard longer > 0 else { return (LayoutLimits.pipMinSize, LayoutLimits.pipMinSize) }
        let factor = longer.clamped(LayoutLimits.pipMinSize, LayoutLimits.pipMaxSize) / longer
        let areaFactor = (LayoutLimits.pipMaxArea / (width * height)).squareRoot()
        let scale = min(factor, areaFactor)
        return (min(width * scale, 1), min(height * scale, 1))
    }

    private static func pipFrame(center: LayoutPoint, width: Double, height: Double) -> LayoutRect {
        LayoutRect(
            x: (center.x - width / 2).clamped(0, 1 - width),
            y: (center.y - height / 2).clamped(0, 1 - height),
            width: width,
            height: height
        )
    }

    /// Without `within` the small picture goes to the nearest corner. With it the picture stays where it is and
    /// only an edge closer than that distance (a fraction of the canvas width) attaches to the margin beside it.
    /// A picture that spans the canvas attaches to the edge itself, without margin and insets.
    mutating func snapPiP(canvasAspect: Double, insets: LayoutInsets = .zero, within distance: Double? = nil) {
        guard let index = pipIndex else { return }
        var frame = panes[index].frame
        let spansWidth = frame.width >= 1 - 1e-6
        let spansHeight = frame.height >= 1 - 1e-6
        let marginX = spansHeight ? 0 : LayoutLimits.pipMargin
        let marginY = spansWidth ? 0 : LayoutLimits.pipMargin * canvasAspect
        frame.x = Self.snapped(
            frame.x,
            size: frame.width,
            low: spansHeight ? 0 : insets.left + marginX,
            high: spansHeight ? 1 : 1 - insets.right - marginX,
            within: distance
        )
        frame.y = Self.snapped(
            frame.y,
            size: frame.height,
            low: spansWidth ? 0 : insets.top + marginY,
            high: spansWidth ? 1 : 1 - insets.bottom - marginY,
            within: distance.map { $0 * canvasAspect }
        )
        panes[index].frame = frame
    }

    /// The position of one side between `low` and `high`; a side too long for them only stays inside the canvas.
    private static func snapped(
        _ position: Double,
        size: Double,
        low: Double,
        high: Double,
        within distance: Double?
    ) -> Double {
        let last = high - size
        guard last >= low else { return position.clamped(0, max(0, 1 - size)) }
        guard let distance else { return position + size / 2 < 0.5 ? low : last }
        if position <= low + distance { return low }
        return position >= last - distance ? last : position
    }

    /// The same layout for a canvas turned by 90 degrees: a wide small picture becomes a tall one and the other way
    /// round, in the same corner or on the same end of the canvas. Turning twice gives the layout back.
    var turned: LayoutState {
        guard let index = pipIndex else { return self }
        var copy = self
        let frame = panes[index].frame
        let roomX = 1 - frame.width
        let roomY = 1 - frame.height
        var shareX = roomX > 1e-6 ? frame.x / roomX : nil
        var shareY = roomY > 1e-6 ? frame.y / roomY : nil
        shareX = shareX ?? shareY
        shareY = shareY ?? shareX
        copy.panes[index].frame = LayoutRect(
            x: (shareX ?? 0) * roomY,
            y: (shareY ?? 0) * roomX,
            width: frame.height,
            height: frame.width
        )
        let center = panes[index].cropCenter
        copy.panes[index].cropCenter = LayoutPoint(x: center.y, y: center.x)
        return copy
    }

    /// Layouts are stored for an upright canvas. Converts in both directions.
    func upright(_ canvas: Canvas) -> LayoutState {
        canvas.isPortrait ? self : turned
    }

    mutating func setDivider(_ fraction: Double) {
        guard panes.count == 2, preset != .pip else { return }
        let value = fraction.clamped(LayoutLimits.dividerMin, LayoutLimits.dividerMax)
        if preset == .sideBySide {
            panes[0].frame = LayoutRect(x: 0, y: 0, width: value, height: 1)
            panes[1].frame = LayoutRect(x: value, y: 0, width: 1 - value, height: 1)
        } else {
            panes[0].frame = LayoutRect(x: 0, y: 0, width: 1, height: value)
            panes[1].frame = LayoutRect(x: 0, y: value, width: 1, height: 1 - value)
        }
    }

    mutating func zoomCrop(paneAt index: Int, scale: Double) {
        guard panes.indices.contains(index), scale > 0 else { return }
        let pane = panes[index]
        // While a face is followed the zoom on the screen is at least its minimum: the pinch starts from there.
        let zoom = pane.followsFace == true ? max(pane.cropZoom, FaceFollow.minZoom) : pane.cropZoom
        panes[index].cropZoom = (zoom * scale).clamped(1, LayoutLimits.maxCropZoom)
    }

    /// Drags the picture inside a pane by a distance on the canvas; what it shows moves the other way.
    mutating func slideCrop(
        paneAt index: Int,
        by delta: LayoutPoint,
        canvasAspect: Double,
        sourceAspect: Double,
        mirrored: Bool = false
    ) {
        guard panes.indices.contains(index) else { return }
        let pane = panes[index]
        guard pane.frame.width > 0, pane.frame.height > 0 else { return }
        let shown = pane.sourceRect(canvasAspect: canvasAspect, sourceAspect: sourceAspect)
        let direction = mirrored ? -1.0 : 1.0
        let x = shown.x - direction * delta.x / pane.frame.width * shown.width
        let y = shown.y - delta.y / pane.frame.height * shown.height
        panes[index].cropCenter = LayoutPoint(
            x: x.clamped(0, 1 - shown.width) + shown.width / 2,
            y: y.clamped(0, 1 - shown.height) + shown.height / 2
        )
        panes[index].followsFace = nil
    }

    /// Shows one part of the source along the axis with the most room: 0 is its top or left end as seen in the
    /// pane, 1 the other end.
    mutating func setCropSection(
        _ position: Double,
        paneAt index: Int,
        canvasAspect: Double,
        sourceAspect: Double,
        mirrored: Bool = false
    ) {
        guard panes.indices.contains(index) else { return }
        let pane = panes[index]
        guard let axis = pane.cropAxis(canvasAspect: canvasAspect, sourceAspect: sourceAspect) else { return }
        let shown = pane.sourceRect(canvasAspect: canvasAspect, sourceAspect: sourceAspect)
        let share = position.clamped(0, 1)
        var center = shown.center
        switch axis {
        case .horizontal:
            center.x = (mirrored ? 1 - share : share) * (1 - shown.width) + shown.width / 2
        case .vertical:
            center.y = share * (1 - shown.height) + shown.height / 2
        }
        panes[index].cropCenter = center
        panes[index].followsFace = nil
    }

    mutating func resetCrops() {
        for index in panes.indices {
            panes[index].cropZoom = 1
            panes[index].cropCenter = .center
        }
    }

    /// The large pictures are zoomed by their cameras, so a crop zoom belongs to the small one alone: what a picture
    /// had while it was small waits in `parked` until it is small again.
    mutating func parkCropZooms(_ parked: inout [CameraPosition: Double]) {
        for index in panes.indices {
            let camera = panes[index].camera
            if index == pipIndex {
                panes[index].cropZoom = parked.removeValue(forKey: camera) ?? panes[index].cropZoom
            } else if panes[index].cropZoom != 1 {
                parked[camera] = panes[index].cropZoom
                panes[index].cropZoom = 1
            }
        }
    }

    /// Layouts stored before the cameras zoomed can carry a crop zoom of a large picture.
    mutating func resetLargeCropZooms() {
        var dropped: [CameraPosition: Double] = [:]
        parkCropZooms(&dropped)
    }
}

public enum CropAxis: Sendable {
    case horizontal
    case vertical
}

public extension Pane {
    /// The axis along which the source has the most that the pane does not show; nil when it shows everything.
    func cropAxis(canvasAspect: Double, sourceAspect: Double) -> CropAxis? {
        let shown = sourceRect(canvasAspect: canvasAspect, sourceAspect: sourceAspect)
        let roomX = 1 - shown.width
        let roomY = 1 - shown.height
        guard max(roomX, roomY) > 1e-3 else { return nil }
        if abs(roomX - roomY) < 1e-3 {
            return sourceAspect < 1 ? .vertical : .horizontal
        }
        return roomX > roomY ? .horizontal : .vertical
    }

    func pixelAspect(canvasAspect: Double) -> Double {
        frame.width * canvasAspect / frame.height
    }

    func sourceRect(canvasAspect: Double, sourceAspect: Double) -> LayoutRect {
        let paneAspect = pixelAspect(canvasAspect: canvasAspect)
        var width = 1.0
        var height = 1.0
        if sourceAspect > paneAspect {
            width = paneAspect / sourceAspect
        } else {
            height = sourceAspect / paneAspect
        }
        let zoom = max(cropZoom, 1)
        width /= zoom
        height /= zoom
        let x = (cropCenter.x - width / 2).clamped(0, 1 - width)
        let y = (cropCenter.y - height / 2).clamped(0, 1 - height)
        return LayoutRect(x: x, y: y, width: width, height: height)
    }
}
