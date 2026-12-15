public enum ThermalLevel: Int, Codable, Comparable, Sendable {
    case nominal
    case fair
    case serious
    case critical
    case shutdown

    public static func < (lhs: ThermalLevel, rhs: ThermalLevel) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

public struct ThermalCeiling: Codable, Hashable, Sendable {
    public var maxFrameRate: Int?
    public var maxResolution: VideoResolution?

    public init(maxFrameRate: Int? = nil, maxResolution: VideoResolution? = nil) {
        self.maxFrameRate = maxFrameRate
        self.maxResolution = maxResolution
    }

    public static let none = ThermalCeiling()

    public func allows(_ rung: Rung) -> Bool {
        if let maxFrameRate, rung.frameRate > maxFrameRate { return false }
        if let maxResolution, rung.resolution > maxResolution { return false }
        return true
    }
}

public enum ThermalAction: Equatable, Sendable {
    case none
    case warn
    case stepDown
    case finalizeAndStop
}

public enum ThermalGovernor {
    public static func action(for level: ThermalLevel) -> ThermalAction {
        switch level {
        case .nominal, .fair: .none
        case .serious: .warn
        case .critical: .stepDown
        case .shutdown: .finalizeAndStop
        }
    }

    public static func ceiling(for level: ThermalLevel, active: Rung) -> ThermalCeiling {
        switch level {
        case .nominal, .fair:
            return .none
        case .serious:
            return ThermalCeiling(maxFrameRate: lowerFrameRate(active.frameRate))
        case .critical, .shutdown:
            let frameRate = lowerFrameRate(active.frameRate)
            let resolution = frameRate == active.frameRate ? lowerResolution(active.resolution) : nil
            return ThermalCeiling(maxFrameRate: frameRate, maxResolution: resolution)
        }
    }

    public static func mayReconfigure(isRecording: Bool, level: ThermalLevel) -> Bool {
        !isRecording || level == .shutdown
    }

    /// The frame rate to cap a running recording at, or nil to leave it: 30 from serious on, 24 from critical on
    /// when the format allows it (else 30). Only ever lowers the rate: a recording is never sped up.
    public static func recordingFrameRate(for level: ThermalLevel, current: Int, supports: (Int) -> Bool) -> Int? {
        let target: Int
        switch level {
        case .nominal, .fair:
            return nil
        case .serious:
            target = 30
        case .critical, .shutdown:
            target = supports(24) ? 24 : 30
        }
        guard target < current, supports(target) else { return nil }
        return target
    }

    /// The normal rate comes back once the heat is gone and nothing records.
    public static func mayRestoreFrameRate(isRecording: Bool, level: ThermalLevel) -> Bool {
        !isRecording && level <= .fair
    }

    static func lowerFrameRate(_ frameRate: Int) -> Int {
        frameRate > 30 ? 30 : frameRate
    }

    static func lowerResolution(_ resolution: VideoResolution) -> VideoResolution {
        switch resolution {
        case .uhd4k: .hd1080
        case .hd1080, .hd720: .hd720
        }
    }
}
