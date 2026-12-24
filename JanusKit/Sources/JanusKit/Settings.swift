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

/// The steps of the bitrate slider, from small files to the most detail.
public enum VideoQuality: String, Codable, CaseIterable, Sendable {
    case smallest
    case small
    case standard
    case high
    case highest

    /// HEVC bits per pixel and frame in SDR; `standard` is close to the system camera.
    public var bitsPerPixel: Double {
        switch self {
        case .smallest: 0.06
        case .small: 0.08
        case .standard: 0.1
        case .high: 0.14
        case .highest: 0.2
        }
    }

    /// The position on a slider from 0 to 1.
    public var position: Double {
        Double(Self.allCases.firstIndex(of: self) ?? 0) / Double(Self.allCases.count - 1)
    }

    /// The step closest to a slider position.
    public init(position: Double) {
        let last = Self.allCases.count - 1
        let index = Int((position * Double(last)).rounded())
        self = Self.allCases[min(max(index, 0), last)]
    }
}

public enum PhotoResolution: String, Codable, CaseIterable, Sendable {
    case largest
    case mp12
    case mp8
    case mp2

    public var megapixels: Int? {
        switch self {
        case .largest: nil
        case .mp12: 12
        case .mp8: 8
        case .mp2: 2
        }
    }

    public var pixelLimit: Int? {
        switch self {
        case .largest: nil
        case .mp12: 13_000_000
        case .mp8: 9_000_000
        case .mp2: 2_500_000
        }
    }

    /// The largest size within the limit; the smallest one when all are above it.
    public static func pick(from pixelCounts: [Int], limit: Int?) -> Int? {
        let order = pixelCounts.indices.sorted { pixelCounts[$0] < pixelCounts[$1] }
        guard let limit else { return order.last }
        return order.last { pixelCounts[$0] <= limit } ?? order.first
    }
}

public enum SecondSource: String, Codable, CaseIterable, Sendable {
    case front
    case ultraWide
    case telephoto
    case same

    public var usesSecondCamera: Bool {
        self != .same
    }

    public var isMirrored: Bool {
        self == .front
    }
}

/// What a press of a volume button, Camera Control or the Action button does.
public enum VolumeButtonAction: String, Codable, CaseIterable, Sendable {
    case video
    case photo

    /// Whether the buttons are the shutter now, or stay the volume. Under the sheet of the layouts they only end a
    /// recording.
    public func captures(camerasRun: Bool, isChoosingLayout: Bool, isRecording: Bool) -> Bool {
        camerasRun && (!isChoosingLayout || self == .video && isRecording)
    }
}

public struct CaptureSettings: Codable, Hashable, Sendable {
    public var resolution: ResolutionSetting
    public var frameRate: FrameRateSetting
    public var dynamicRange: DynamicRange

    public init(
        resolution: ResolutionSetting = .auto,
        frameRate: FrameRateSetting = .auto,
        dynamicRange: DynamicRange = .sdr
    ) {
        self.resolution = resolution
        self.frameRate = frameRate
        self.dynamicRange = dynamicRange
    }

    /// Exactly one rung: how a lighter format is asked for through the same candidate planning.
    public init(rung: Rung, dynamicRange: DynamicRange) {
        resolution = ResolutionSetting.allCases.first { $0.resolution == rung.resolution } ?? .auto
        frameRate = FrameRateSetting.allCases.first { $0.frameRate == rung.frameRate } ?? .auto
        self.dynamicRange = dynamicRange
    }

    public static let auto = CaptureSettings()

    /// An automatic frame rate means 30: two cameras at 60 heat the phone too fast to be the default. 60 only
    /// follows where no 30 exists.
    public func rungs(ceiling: ThermalCeiling = .none) -> [Rung] {
        let allowed = Rung.ladder.filter { rung in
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
        guard frameRate == .auto else { return allowed }
        return allowed.filter { $0.frameRate == 30 } + allowed.filter { $0.frameRate != 30 }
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
    public var secondSource: SecondSource
    public var lowPowerPreview: Bool
    public var photoResolution: PhotoResolution
    public var photoSaveMode: SaveMode
    public var pipStyle: PiPStyle
    public var videoQuality: VideoQuality
    /// The camera that is shown twice with `SecondSource.same`.
    public var sameCamera: CameraPosition
    /// Deleting a recording in the library also deletes the copies it saved to Photos.
    public var deleteFromPhotos: Bool
    /// Lines of thirds and a level over the preview; neither shows in what is recorded.
    public var grid: Bool
    public var level: Bool
    public var volumeButtons: VolumeButtonAction
    public var selfTimer: SelfTimer {
        didSet {
            if !selfTimer.isPreset {
                customSelfTimer = selfTimer
            }
        }
    }

    /// The last wait that was none of the presets: it keeps its line in the menu while another one is picked.
    public private(set) var customSelfTimer: SelfTimer?
    public var sound: SoundSource
    /// New layouts start with a small picture that follows the face in it.
    public var followFace: Bool
    /// Steadier videos for a slightly narrower picture.
    public var stabilization: Bool
    /// Photos and videos carry where they were taken.
    public var location: Bool
    /// A recording also offers the zoom of a lens its camera does not have, by enlarging the picture.
    public var digitalZoom: Bool

    public init(
        dual: CaptureSettings = .auto,
        single: CaptureSettings = .auto,
        mode: CaptureMode = .dual,
        singleCamera: CameraPosition = .back,
        saveMode: SaveMode = .composited,
        defaultLayout: LayoutPreset = .pip,
        mirrorFront: Bool = true,
        secondSource: SecondSource = .front,
        lowPowerPreview: Bool = true,
        photoResolution: PhotoResolution = .mp12,
        photoSaveMode: SaveMode? = nil,
        pipStyle: PiPStyle = PiPStyle(),
        videoQuality: VideoQuality = .standard,
        sameCamera: CameraPosition = .back,
        deleteFromPhotos: Bool = false,
        grid: Bool = false,
        level: Bool = false,
        volumeButtons: VolumeButtonAction = .video,
        selfTimer: SelfTimer = .off,
        sound: SoundSource = .everything,
        followFace: Bool = false,
        stabilization: Bool = false,
        location: Bool = false,
        digitalZoom: Bool = false
    ) {
        self.dual = dual
        self.single = single
        self.mode = mode
        self.singleCamera = singleCamera
        self.saveMode = saveMode
        self.defaultLayout = defaultLayout
        self.mirrorFront = mirrorFront
        self.secondSource = secondSource
        self.lowPowerPreview = lowPowerPreview
        self.photoResolution = photoResolution
        self.photoSaveMode = photoSaveMode ?? saveMode
        self.pipStyle = pipStyle
        self.videoQuality = videoQuality
        self.sameCamera = sameCamera
        self.deleteFromPhotos = deleteFromPhotos
        self.grid = grid
        self.level = level
        self.volumeButtons = volumeButtons
        self.selfTimer = selfTimer
        customSelfTimer = selfTimer.isPreset ? nil : selfTimer
        self.sound = sound
        self.followFace = followFace
        self.stabilization = stabilization
        self.location = location
        self.digitalZoom = digitalZoom
    }

    enum CodingKeys: String, CodingKey {
        case dual, single, mode, singleCamera, saveMode, defaultLayout, mirrorFront, secondSource, lowPowerPreview
        case photoResolution, photoSaveMode, pipStyle, videoQuality, sameCamera, deleteFromPhotos
        case grid, level, volumeButtons, selfTimer, customSelfTimer, sound, followFace, stabilization, location
        case digitalZoom
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        dual = try container.decode(CaptureSettings.self, forKey: .dual)
        single = try container.decode(CaptureSettings.self, forKey: .single)
        mode = try container.decode(CaptureMode.self, forKey: .mode)
        singleCamera = try container.decode(CameraPosition.self, forKey: .singleCamera)
        saveMode = try container.decode(SaveMode.self, forKey: .saveMode)
        defaultLayout = try container.decode(LayoutPreset.self, forKey: .defaultLayout)
        mirrorFront = try container.decode(Bool.self, forKey: .mirrorFront)
        secondSource = (try? container.decodeIfPresent(SecondSource.self, forKey: .secondSource)) ?? .front
        lowPowerPreview = try container.decodeIfPresent(Bool.self, forKey: .lowPowerPreview) ?? true
        photoResolution = (try? container.decodeIfPresent(PhotoResolution.self, forKey: .photoResolution)) ?? .mp12
        photoSaveMode = (try? container.decodeIfPresent(SaveMode.self, forKey: .photoSaveMode)) ?? saveMode
        pipStyle = (try? container.decodeIfPresent(PiPStyle.self, forKey: .pipStyle)) ?? PiPStyle()
        videoQuality = (try? container.decodeIfPresent(VideoQuality.self, forKey: .videoQuality)) ?? .standard
        sameCamera = (try? container.decodeIfPresent(CameraPosition.self, forKey: .sameCamera)) ?? .back
        deleteFromPhotos = (try? container.decodeIfPresent(Bool.self, forKey: .deleteFromPhotos)) ?? false
        grid = (try? container.decodeIfPresent(Bool.self, forKey: .grid)) ?? false
        level = (try? container.decodeIfPresent(Bool.self, forKey: .level)) ?? false
        volumeButtons = (try? container.decodeIfPresent(VolumeButtonAction.self, forKey: .volumeButtons)) ?? .video
        selfTimer = (try? container.decodeIfPresent(SelfTimer.self, forKey: .selfTimer)) ?? .off
        let custom = try? container.decodeIfPresent(SelfTimer.self, forKey: .customSelfTimer)
        customSelfTimer = selfTimer.isPreset ? custom.flatMap { $0.isPreset ? nil : $0 } : selfTimer
        sound = (try? container.decodeIfPresent(SoundSource.self, forKey: .sound)) ?? .everything
        followFace = (try? container.decodeIfPresent(Bool.self, forKey: .followFace)) ?? false
        stabilization = (try? container.decodeIfPresent(Bool.self, forKey: .stabilization)) ?? false
        location = (try? container.decodeIfPresent(Bool.self, forKey: .location)) ?? false
        digitalZoom = (try? container.decodeIfPresent(Bool.self, forKey: .digitalZoom)) ?? false
    }

    /// The waits the menu of the self-timer offers.
    public var selfTimerChoices: [SelfTimer] {
        (SelfTimer.presets + [customSelfTimer].compactMap(\.self)).sorted { $0.seconds < $1.seconds }
    }

    /// Where the wheel for a wait of one's own starts.
    public var selfTimerWheelStart: SelfTimer {
        customSelfTimer ?? SelfTimer(seconds: 15)
    }

    public var showsOneCameraTwice: Bool {
        mode == .dual && secondSource == .same
    }

    /// Photos cannot be recomposed later: a photo of one camera without its small picture would lose it for good.
    public var effectivePhotoSaveMode: SaveMode {
        showsOneCameraTwice ? .composited : photoSaveMode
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
