public enum FormatSelector {
    public static func best(
        in formats: [FormatDescriptor],
        resolution: VideoResolution,
        frameRate: Int,
        range: DynamicRange,
        mode: CaptureMode
    ) -> FormatDescriptor? {
        formats
            .filter { format in
                format.resolution == resolution
                    && format.supports(frameRate: frameRate)
                    && format.supports(range: range)
                    && (mode == .single || format.isMultiCamSupported)
            }
            .min { lhs, rhs in
                if lhs.maxFrameRate != rhs.maxFrameRate { return lhs.maxFrameRate < rhs.maxFrameRate }
                if lhs.fieldOfView != rhs.fieldOfView { return lhs.fieldOfView > rhs.fieldOfView }
                return lhs.index < rhs.index
            }
    }

    public static func dualCandidates(
        rung: Rung,
        range: DynamicRange,
        back: [FormatDescriptor],
        front: [FormatDescriptor],
        frontLayout: LayoutPreset? = nil
    ) -> [Candidate] {
        guard let backFormat = best(
            in: back,
            resolution: rung.resolution,
            frameRate: rung.frameRate,
            range: range,
            mode: .dual
        )
        else {
            return []
        }
        let allowed = VideoResolution.allCases.filter { $0 <= rung.resolution }
        var order = Array(allowed.reversed())
        if let frontLayout {
            let canvas = rung.resolution.canvas(portrait: true)
            let layout = LayoutState.preset(frontLayout, primary: .back, canvasAspect: canvas.aspect)
            let needed = frontResolutionNeeded(layout: layout, camera: .front, canvas: canvas)
            order = allowed.filter { $0 >= needed }.sorted() + allowed.filter { $0 < needed }.sorted(by: >)
        }
        return order
            .compactMap { resolution in
                best(in: front, resolution: resolution, frameRate: rung.frameRate, range: range, mode: .dual)
            }
            .map { Candidate(
                rung: rung,
                pair: FormatPair(back: backFormat, front: $0, frameRate: rung.frameRate, range: range)
            ) }
    }

    public static func singleCandidates(
        rung: Rung,
        range: DynamicRange,
        camera: CameraPosition,
        formats: [FormatDescriptor]
    ) -> [Candidate] {
        guard let format = best(
            in: formats,
            resolution: rung.resolution,
            frameRate: rung.frameRate,
            range: range,
            mode: .single
        )
        else {
            return []
        }
        let pair = FormatPair(
            back: camera == .back ? format : nil,
            front: camera == .front ? format : nil,
            frameRate: rung.frameRate,
            range: range
        )
        return [Candidate(rung: rung, pair: pair)]
    }

    public static func ranges(for wanted: DynamicRange) -> [DynamicRange] {
        wanted == .hlg ? [.hlg, .sdr] : [.sdr]
    }

    public static func plan(
        settings: CaptureSettings,
        mode: CaptureMode,
        singleCamera: CameraPosition = .back,
        back: [FormatDescriptor],
        front: [FormatDescriptor],
        ceiling: ThermalCeiling = .none,
        frontLayout: LayoutPreset? = nil
    ) -> [Candidate] {
        let rungs = settings.rungs(ceiling: ceiling)
        return ranges(for: settings.dynamicRange).flatMap { range in
            rungs.flatMap { rung -> [Candidate] in
                switch mode {
                case .dual:
                    dualCandidates(rung: rung, range: range, back: back, front: front, frontLayout: frontLayout)
                case .single:
                    singleCandidates(
                        rung: rung,
                        range: range,
                        camera: singleCamera,
                        formats: singleCamera == .back ? back : front
                    )
                }
            }
        }
    }

    public static func frontResolutionNeeded(
        layout: LayoutState,
        camera: CameraPosition,
        canvas: Canvas
    ) -> VideoResolution {
        guard let index = layout.paneIndex(for: camera) else { return .hd720 }
        let pane = layout.panes[index]
        let longSide = max(pane.frame.width * Double(canvas.width), pane.frame.height * Double(canvas.height)) * pane
            .cropZoom
        return VideoResolution.allCases.first { Double($0.width) >= longSide } ?? .uhd4k
    }
}
