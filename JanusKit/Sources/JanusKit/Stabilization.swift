/// Second cameras whose frames arrive too far apart from those of a back lens to run stabilized with it, from a frame
/// rate of the recording on: the same delay is more frames at a higher rate.
public struct UnpairableCameras: Codable, Hashable, Sendable {
    private var lowestRates: [Lens: [SecondSource: Int]] = [:]
    /// The same for virtual cameras; nil in stores from before them.
    private var virtualRates: [BackCamera: [SecondSource: Int]]?

    public init() {}

    public func includes(_ second: SecondSource, camera: BackCamera, at frameRate: Int) -> Bool {
        let rates = camera.isVirtual ? virtualRates?[camera] : camera.lenses.first.flatMap { lowestRates[$0] }
        return rates?[second].map { frameRate >= $0 } ?? false
    }

    /// False when that was known already.
    public mutating func insert(_ second: SecondSource, camera: BackCamera, at frameRate: Int) -> Bool {
        guard !includes(second, camera: camera, at: frameRate) else { return false }
        if camera.isVirtual {
            var rates = virtualRates ?? [:]
            rates[camera, default: [:]][second] = frameRate
            virtualRates = rates
        } else if let lens = camera.lenses.first {
            lowestRates[lens, default: [:]][second] = frameRate
        }
        return true
    }
}

/// Which cameras of a format run stabilized. Only the standard mode is used: the stronger ones cut off more of the
/// picture and hand it out about a second late.
public enum StabilizationPolicy {
    /// The cameras of a pair whose format has the standard mode, none when it is not wanted.
    public static func cameras(
        wanted: Bool,
        pair: FormatPair,
        supports: (CameraPosition, FormatDescriptor) -> Bool
    ) -> Set<CameraPosition> {
        guard wanted else { return [] }
        return Set(CameraPosition.allCases.filter { camera in
            pair.format(for: camera).map { supports(camera, $0) } ?? false
        })
    }

    /// What is tried for a format, in this order: one that only fits without it must not fail because of it.
    public static func attempts(_ cameras: Set<CameraPosition>) -> [Set<CameraPosition>] {
        cameras.isEmpty ? [[]] : [cameras, []]
    }

    /// The candidates of a preview that can stabilize what the recording's format does: else the picture would
    /// jump in crop when a recording starts.
    public static func previews(
        _ candidates: [Candidate],
        stabilizing cameras: Set<CameraPosition>,
        supports: (CameraPosition, FormatDescriptor) -> Bool
    ) -> [Candidate] {
        candidates.filter { candidate in
            cameras.isSubset(of: self.cameras(wanted: true, pair: candidate.pair, supports: supports))
        }
    }
}
