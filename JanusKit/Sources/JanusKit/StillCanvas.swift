/// The canvas of a composited photo: the canvas aspect at the resolution of the photos.
public enum StillCanvas {
    public static let maxLongSide = 6048

    /// Wide enough that the pane showing its photo at the most detail loses no pixel and no pane is enlarged;
    /// `sources` are the upright photo sizes. Never longer than `maxLongSide`.
    public static func canvas(layout: LayoutState, aspect: Double, sources: [CameraPosition: Canvas]) -> Canvas {
        guard aspect > 0 else { return Canvas(width: 1, height: 1) }
        var width = Double.infinity
        for pane in layout.panes {
            guard let source = sources[pane.camera], source.width > 0, source.height > 0, pane.frame.width > 0 else {
                continue
            }
            let rect = pane.sourceRect(canvasAspect: aspect, sourceAspect: source.aspect)
            width = min(width, rect.width * Double(source.width) / pane.frame.width)
        }
        if !width.isFinite {
            width = Double(sources.values.map(\.width).max() ?? 1080)
        }
        var height = width / aspect
        let longSide = max(width, height)
        if longSide > Double(maxLongSide) {
            let factor = Double(maxLongSide) / longSide
            width *= factor
            height *= factor
        }
        return Canvas(width: max(Int(width.rounded()), 1), height: max(Int(height.rounded()), 1))
    }
}
