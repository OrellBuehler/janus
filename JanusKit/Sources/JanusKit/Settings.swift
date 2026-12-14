public enum ResolutionSetting: String, Codable, CaseIterable, Sendable {
    case auto
    case uhd4k
    case hd1080
    case hd720

    public var resolution: VideoResolution? {
        switch self {
        case .auto: nil
        case .uhd4k: .uhd4k
        case .hd1080: .hd1080
        case .hd720: .hd720
        }
    }
}

public enum FrameRateSetting: String, Codable, CaseIterable, Sendable {
    case auto
    case fps60
    case fps30
    case fps24

    public var frameRate: Int? {
        switch self {
        case .auto: nil
        case .fps60: 60
        case .fps30: 30
        case .fps24: 24
        }
    }
}

public enum SaveMode: String, Codable, CaseIterable, Sendable {
    case composited
    case twoFiles
}

public struct CaptureSettings: Codable, Hashable, Sendable {
    public var resolution: ResolutionSetting
    public var frameRate: FrameRateSetting
    public var dynamicRange: DynamicRange

    public init(
        resolution: ResolutionSetting = .auto,
        frameRate: FrameRateSetting = .auto,
        dynamicRange: DynamicRange = .hlg
    ) {
        self.resolution = resolution
        self.frameRate = frameRate
        self.dynamicRange = dynamicRange
    }

    public static let auto = CaptureSettings()

    public func rungs(ceiling: ThermalCeiling = .none) -> [Rung] {
        Rung.ladder.filter { rung in
            if let wanted = resolution.resolution {
                guard rung.resolution == wanted else { return false }
            }
            if let wanted = frameRate.frameRate {
                guard rung.frameRate == wanted else { return false }
            } else if rung.frameRate == 24 {
                return false
            }
            return ceiling.allows(rung)
        }
    }
}

public struct AppSettings: Codable, Hashable, Sendable {
    public var dual: CaptureSettings
    public var single: CaptureSettings
    public var mode: CaptureMode
    public var singleCamera: CameraPosition
    public var saveMode: SaveMode
    public var defaultLayout: LayoutPreset
    public var mirrorFront: Bool

    public init(
        dual: CaptureSettings = .auto,
        single: CaptureSettings = .auto,
        mode: CaptureMode = .dual,
        singleCamera: CameraPosition = .back,
        saveMode: SaveMode = .composited,
        defaultLayout: LayoutPreset = .pip,
        mirrorFront: Bool = true
    ) {
        self.dual = dual
        self.single = single
        self.mode = mode
        self.singleCamera = singleCamera
        self.saveMode = saveMode
        self.defaultLayout = defaultLayout
        self.mirrorFront = mirrorFront
    }

    public func capture(for mode: CaptureMode) -> CaptureSettings {
        mode == .dual ? dual : single
    }

    public mutating func setCapture(_ settings: CaptureSettings, for mode: CaptureMode) {
        if mode == .dual {
            dual = settings
        } else {
            single = settings
        }
    }
}
