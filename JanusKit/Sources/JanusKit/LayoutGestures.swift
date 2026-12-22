/// What a one-finger drag on a layout moves.
public enum LayoutDrag: Hashable, Sendable {
    case pip
    case divider
    case crop(Int)
}

/// The direction of a two-finger pinch on the screen.
public enum PinchAxis: Sendable {
    case horizontal
    case vertical
    case uniform

    public static let ratio = 1.5

    /// Two touches that are clearly side by side change the width, clearly above each other the height.
    public init(dx: Double, dy: Double) {
        let dx = abs(dx)
        let dy = abs(dy)
        if dx > dy * Self.ratio {
            self = .horizontal
        } else if dy > dx * Self.ratio {
            self = .vertical
        } else {
            self = .uniform
        }
    }
}

/// The gestures of the camera screen and of the editor: both change a layout the same way.
public extension LayoutState {
    /// A drag that starts on the small picture moves it, or what it shows while its section is chosen; near the
    /// divider it moves the divider, elsewhere the picture inside the pane under the finger.
    func drag(startingAt point: LayoutPoint, choosingSection: Bool) -> LayoutDrag? {
        if let pip = pipIndex, panes[pip].frame.contains(point) {
            return choosingSection ? .crop(pip) : .pip
        }
        if isNearDivider(point) {
            return .divider
        }
        return paneIndex(at: point).map { .crop($0) }
    }

    /// One step of a drag by `delta` on the canvas, the finger now at `point`.
    mutating func apply(
        _ drag: LayoutDrag,
        delta: LayoutPoint,
        at point: LayoutPoint,
        canvasAspect: Double,
        sourceAspect: (CameraPosition) -> Double?,
        mirrored: (CameraPosition) -> Bool
    ) {
        switch drag {
        case .pip:
            movePiP(by: delta)
        case .divider:
            setDivider(preset == .sideBySide ? point.x : point.y)
        case let .crop(index):
            guard panes.indices.contains(index) else { return }
            let camera = panes[index].camera
            guard let aspect = sourceAspect(camera) else { return }
            slideCrop(
                paneAt: index,
                by: delta,
                canvasAspect: canvasAspect,
                sourceAspect: aspect,
                mirrored: mirrored(camera)
            )
        }
    }

    /// One step of a pinch at `point`. Two fingers rarely fit into the small picture: a pinch next to it counts as
    /// well. `turned` is true when the canvas lies turned by a quarter on the screen, so that the axes swap.
    /// Returns true when the pinch changed the size of the small picture.
    @discardableResult
    mutating func pinch(
        scale: Double,
        at point: LayoutPoint,
        axis: PinchAxis,
        turned: Bool,
        choosingSection: Bool,
        canvasAspect: Double
    ) -> Bool {
        if let pip = pipIndex, panes[pip].frame.contains(point, margin: LayoutLimits.pipPinchMargin) {
            guard !choosingSection else {
                zoomCrop(paneAt: pip, scale: scale)
                return false
            }
            switch axis {
            case .uniform:
                resizePiP(scale: scale)
            case .horizontal:
                reshapePiP(scaleX: turned ? 1 : scale, scaleY: turned ? scale : 1, canvasAspect: canvasAspect)
            case .vertical:
                reshapePiP(scaleX: turned ? scale : 1, scaleY: turned ? 1 : scale, canvasAspect: canvasAspect)
            }
            return true
        }
        if let index = paneIndex(at: point) {
            zoomCrop(paneAt: index, scale: scale)
        }
        return false
    }

    /// A preset from the layout menu, with the style of the small picture from the settings.
    mutating func choose(_ preset: LayoutPreset, style: PiPStyle, followsFace: Bool = false, canvasAspect: Double) {
        apply(preset, canvasAspect: canvasAspect)
        setPiPStyle(style)
        setFollowsFace(followsFace)
    }

    /// A shape from the layout menu: only the shape changes, the small picture keeps its place and its size.
    mutating func choosePiPShape(
        _ aspect: Double,
        style: PiPStyle,
        followsFace: Bool = false,
        canvasAspect: Double,
        insets: LayoutInsets = .zero
    ) {
        if preset != .pip {
            choose(.pip, style: style, followsFace: followsFace, canvasAspect: canvasAspect)
            snapPiP(canvasAspect: canvasAspect, insets: insets)
        }
        setPiPAspect(aspect, canvasAspect: canvasAspect)
        snapPiP(canvasAspect: canvasAspect, insets: insets, within: LayoutLimits.pipAttachDistance)
    }
}
