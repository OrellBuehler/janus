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

    public init(
        camera: CameraPosition,
        frame: LayoutRect,
        zIndex: Int = 0,
        cornerRadius: Double = 0,
        cropZoom: Double = 1,
        cropCenter: LayoutPoint = .center
    ) {
        self.camera = camera
        self.frame = frame
        self.zIndex = zIndex
        self.cornerRadius = cornerRadius
        self.cropZoom = cropZoom
        self.cropCenter = cropCenter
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
    public static let pipMaxSize = 0.5
    public static let pipDefaultSize = 0.3
    public static let pipMargin = 0.04
    public static let pipCornerRadius = 0.1
    public static let dividerMin = 0.3
    public static let dividerMax = 0.7
    public static let maxCropZoom = 4.0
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

    mutating func resizePiP(scale: Double) {
        guard let index = pipIndex, scale > 0 else { return }
        var frame = panes[index].frame
        let center = frame.center
        let size = (frame.width * scale).clamped(LayoutLimits.pipMinSize, LayoutLimits.pipMaxSize)
        frame.width = size
        frame.height = size
        frame.x = (center.x - size / 2).clamped(0, 1 - size)
        frame.y = (center.y - size / 2).clamped(0, 1 - size)
        panes[index].frame = frame
    }

    mutating func snapPiP(canvasAspect: Double, insets: LayoutInsets = .zero) {
        guard let index = pipIndex else { return }
        var frame = panes[index].frame
        let marginX = LayoutLimits.pipMargin
        let marginY = LayoutLimits.pipMargin * canvasAspect
        let left = insets.left + marginX
        let right = 1 - insets.right - marginX - frame.width
        let top = insets.top + marginY
        let bottom = 1 - insets.bottom - marginY - frame.height
        frame.x = frame.center.x < 0.5 ? left : max(left, right)
        frame.y = frame.center.y < 0.5 ? top : max(top, bottom)
        panes[index].frame = frame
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
        panes[index].cropZoom = (panes[index].cropZoom * scale).clamped(1, LayoutLimits.maxCropZoom)
    }

    mutating func panCrop(paneAt index: Int, by delta: LayoutPoint) {
        guard panes.indices.contains(index) else { return }
        let center = panes[index].cropCenter
        panes[index].cropCenter = LayoutPoint(
            x: (center.x + delta.x).clamped(0, 1),
            y: (center.y + delta.y).clamped(0, 1)
        )
    }
}

public extension Pane {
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
