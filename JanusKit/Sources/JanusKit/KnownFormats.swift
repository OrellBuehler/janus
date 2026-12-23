/// What a format was tried for: the same pair costs more with larger photos or another second camera.
public struct FormatKey: Codable, Hashable, Sendable {
    public var mode: CaptureMode
    public var singleCamera: CameraPosition
    public var second: SecondSource
    public var photoPixelLimit: Int?
    public var candidate: Candidate
    /// The back lens in the main picture; nil for the wide one, as in caches from before there was a choice, and for a
    /// virtual camera.
    public var lens: Lens?
    /// The lenses of a virtual camera there; nil for a single lens.
    public var virtual: [Lens]?
    /// The cameras asked to run stabilized; nil for none, as in formats stored without it.
    public var stabilizing: Set<CameraPosition>?

    public init(
        mode: CaptureMode,
        singleCamera: CameraPosition,
        second: SecondSource,
        photoPixelLimit: Int?,
        candidate: Candidate,
        camera: BackCamera = .wide,
        stabilizing: Set<CameraPosition> = []
    ) {
        self.mode = mode
        // The camera only matters in single mode, the second picture only in dual mode, the device only where the back
        // camera runs.
        self.singleCamera = mode == .single ? singleCamera : .back
        self.second = mode == .dual ? second : .front
        let hasBack = mode == .dual || singleCamera == .back
        lens = camera.isVirtual || camera == .wide || !hasBack ? nil : camera.lenses.first
        virtual = camera.isVirtual && hasBack ? camera.lenses : nil
        self.photoPixelLimit = photoPixelLimit
        self.candidate = candidate
        self.stabilizing = stabilizing.isEmpty ? nil : stabilizing
    }
}

public struct FormatVerdict: Codable, Hashable, Sendable {
    public var usable: Bool
    public var hardwareCost: Double?
    public var photoOutputs: Bool
    /// The photo limit that fitted the budget; can be lower than the one asked for.
    public var photoPixelLimit: Int?
    /// The cameras that took the stabilization that was asked for; none when it did not fit, nil when none was
    /// asked for.
    public var stabilized: Set<CameraPosition>?

    public init(
        usable: Bool,
        hardwareCost: Double? = nil,
        photoOutputs: Bool = false,
        photoPixelLimit: Int? = nil,
        stabilized: Set<CameraPosition>? = nil
    ) {
        self.usable = usable
        self.hardwareCost = hardwareCost
        self.photoOutputs = photoOutputs
        self.photoPixelLimit = photoPixelLimit
        self.stabilized = stabilized
    }

    public static let rejected = FormatVerdict(usable: false)
}

/// Formats the cameras already accepted or refused, so a switch to a known one needs no trial.
public struct KnownFormats: Codable, Hashable, Sendable {
    public enum Pick: Hashable, Sendable {
        case known(Candidate, FormatVerdict)
        /// Every candidate was refused before.
        case none
        /// A candidate that was never tried comes before the first usable one.
        case unknown
    }

    private var verdicts: [FormatKey: FormatVerdict] = [:]

    public init() {}

    public subscript(key: FormatKey) -> FormatVerdict? {
        get { verdicts[key] }
        set { verdicts[key] = newValue }
    }

    /// `fits` passes over verdicts that are usable, but not for what is wanted now.
    public func pick(
        from plan: [Candidate],
        key: (Candidate) -> FormatKey,
        where fits: (FormatVerdict) -> Bool = { _ in true }
    ) -> Pick {
        for candidate in plan {
            guard let verdict = verdicts[key(candidate)] else { return .unknown }
            if verdict.usable, fits(verdict) {
                return .known(candidate, verdict)
            }
        }
        return .none
    }

    /// The preview of a format whose cameras `taken` are stabilized. It is tried like a measured one, which asks
    /// for exactly those and takes nothing less.
    public func preview(
        from plan: [Candidate],
        stabilizing taken: Set<CameraPosition>,
        key: (Candidate, Set<CameraPosition>) -> FormatKey
    ) -> Pick {
        pick(from: plan, key: { key($0, taken) }, where: { ($0.stabilized ?? []) == taken })
    }
}
