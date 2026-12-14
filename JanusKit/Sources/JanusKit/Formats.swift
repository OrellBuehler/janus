public enum DynamicRange: String, Codable, CaseIterable, Sendable {
    case sdr
    case hlg
}

public enum CaptureMode: String, Codable, CaseIterable, Sendable {
    case dual
    case single
}

public enum VideoResolution: Int, Codable, CaseIterable, Comparable, Sendable {
    case hd720 = 720
    case hd1080 = 1080
    case uhd4k = 2160

    public var width: Int {
        switch self {
        case .hd720: 1280
        case .hd1080: 1920
        case .uhd4k: 3840
        }
    }

    public var height: Int {
        rawValue
    }

    public var label: String {
        switch self {
        case .hd720: "720p"
        case .hd1080: "1080p"
        case .uhd4k: "4K"
        }
    }

    public static func < (lhs: VideoResolution, rhs: VideoResolution) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    public func canvas(portrait: Bool) -> Canvas {
        portrait ? Canvas(width: height, height: width) : Canvas(width: width, height: height)
    }
}

public enum PixelDepth: Int, Codable, Sendable {
    case eight = 8
    case ten = 10
}

public struct FormatDescriptor: Codable, Hashable, Sendable {
    public var index: Int
    public var width: Int
    public var height: Int
    public var minFrameRate: Double
    public var maxFrameRate: Double
    public var depth: PixelDepth
    public var supportsHLG: Bool
    public var isMultiCamSupported: Bool
    public var fieldOfView: Double

    public init(
        index: Int,
        width: Int,
        height: Int,
        minFrameRate: Double,
        maxFrameRate: Double,
        depth: PixelDepth,
        supportsHLG: Bool,
        isMultiCamSupported: Bool,
        fieldOfView: Double = 0
    ) {
        self.index = index
        self.width = width
        self.height = height
        self.minFrameRate = minFrameRate
        self.maxFrameRate = maxFrameRate
        self.depth = depth
        self.supportsHLG = supportsHLG
        self.isMultiCamSupported = isMultiCamSupported
        self.fieldOfView = fieldOfView
    }

    public var resolution: VideoResolution? {
        VideoResolution.allCases.first { $0.width == width && $0.height == height }
    }

    public func supports(frameRate: Int) -> Bool {
        let rate = Double(frameRate)
        return rate >= minFrameRate - 0.01 && rate <= maxFrameRate + 0.01
    }

    public func supports(range: DynamicRange) -> Bool {
        switch range {
        case .sdr: depth == .eight
        case .hlg: depth == .ten && supportsHLG
        }
    }
}

public struct Rung: Codable, Hashable, Sendable {
    public var resolution: VideoResolution
    public var frameRate: Int

    public init(_ resolution: VideoResolution, _ frameRate: Int) {
        self.resolution = resolution
        self.frameRate = frameRate
    }

    public var label: String {
        "\(resolution.label) \(frameRate)"
    }

    public static let ladder: [Rung] = VideoResolution.allCases.reversed().flatMap { resolution in
        [60, 30, 24].map { Rung(resolution, $0) }
    }
}

public struct FormatPair: Codable, Hashable, Sendable {
    public var back: FormatDescriptor?
    public var front: FormatDescriptor?
    public var frameRate: Int
    public var range: DynamicRange

    public init(back: FormatDescriptor?, front: FormatDescriptor?, frameRate: Int, range: DynamicRange) {
        self.back = back
        self.front = front
        self.frameRate = frameRate
        self.range = range
    }

    public func format(for camera: CameraPosition) -> FormatDescriptor? {
        camera == .back ? back : front
    }
}

public struct Candidate: Codable, Hashable, Sendable {
    public var rung: Rung
    public var pair: FormatPair

    public init(rung: Rung, pair: FormatPair) {
        self.rung = rung
        self.pair = pair
    }
}
