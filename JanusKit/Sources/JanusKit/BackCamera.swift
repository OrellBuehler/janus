/// The device behind the main back picture: one lens, or a virtual camera of the phone that runs several of them and
/// changes between them by its zoom alone, without a gap.
public struct BackCamera: Codable, Hashable, Sendable {
    /// Widest first.
    public private(set) var lenses: [Lens]
    public private(set) var isVirtual: Bool

    public init(_ lens: Lens) {
        lenses = [lens]
        isVirtual = false
    }

    public init(virtual lenses: [Lens]) {
        self.lenses = lenses
        isVirtual = true
    }

    public static let wide = BackCamera(.wide)

    public var name: String {
        lenses.map(\.rawValue).joined(separator: "+")
    }

    /// The virtual cameras worth a try for `lens`, best first: the more lenses the better. The lens of the second
    /// picture has to stay free. Of two with as many the running one goes first, so that it is not exchanged without a
    /// reason.
    public static func offered(
        _ cameras: [BackCamera],
        for lens: Lens,
        without second: Lens?,
        running: BackCamera
    ) -> [BackCamera] {
        func rank(_ camera: BackCamera) -> (Int, Int, Int) {
            let widest = camera.lenses.first.flatMap(Lens.allCases.firstIndex) ?? 0
            return (-camera.lenses.count, camera == running ? 0 : 1, widest)
        }
        return cameras
            .filter { camera in
                camera.isVirtual && camera.lenses.contains(lens) && !camera.lenses.contains { $0 == second }
            }
            .sorted { rank($0) < rank($1) }
    }
}

/// What a camera gives for a format.
public struct CameraOutput: Hashable, Sendable {
    public var rung: Rung
    public var range: DynamicRange
    /// The front format beside it.
    public var front: FormatDescriptor?
    public var stabilized: Set<CameraPosition>
    /// The pixels of a photo of the back camera; nil without photo outputs.
    public var photoPixels: Int?

    public init(_ candidate: Candidate, stabilized: Set<CameraPosition>, photoPixels: Int?) {
        rung = candidate.rung
        range = candidate.pair.range
        front = candidate.pair.front
        self.stabilized = stabilized
        self.photoPixels = photoPixels
    }

    /// Whether a candidate of another back camera is for the same pictures.
    public func isSameFormat(as candidate: Candidate) -> Bool {
        candidate.rung == rung && candidate.pair.range == range && candidate.pair.front == front
    }

    /// Nothing of the other is given up.
    public func isAsGood(as other: CameraOutput) -> Bool {
        rung == other.rung && range == other.range && front == other.front
            && stabilized.isSuperset(of: other.stabilized) && (photoPixels ?? 0) >= (other.photoPixels ?? 0)
    }
}

/// What is known about a camera for the formats that are wanted.
public enum CameraOutcome: Hashable, Sendable {
    case takes(CameraOutput)
    case refuses
    case untried
}

/// Which camera the main back picture runs: a virtual one where that costs nothing, else the single lens.
public enum CameraPick: Hashable, Sendable {
    /// The virtual camera at `index` of those offered, with formats for the same pictures as `like`; nil takes any.
    case virtual(Int, like: CameraOutput?)
    case lens
    /// Nothing is known about this one yet: it has to be tried.
    case tryVirtual(Int, like: CameraOutput?)
    case tryLens

    /// `ideal` is all that the lens could be asked for: the format, stabilization and size of photos.
    public static func pick(
        virtual count: Int,
        ideal: CameraOutput?,
        virtualOutcome: (Int, CameraOutput?) -> CameraOutcome,
        lensOutcome: () -> CameraOutcome
    ) -> CameraPick {
        func first(as wanted: CameraOutput?) -> CameraPick? {
            for index in 0 ..< count {
                switch virtualOutcome(index, wanted) {
                case let .takes(output) where wanted.map(output.isAsGood) ?? true:
                    return .virtual(index, like: wanted)
                case .untried:
                    return .tryVirtual(index, like: wanted)
                default:
                    continue
                }
            }
            return nil
        }
        // One that gives all that is asked for needs no lens to compare with.
        if let ideal, let pick = first(as: ideal) {
            return pick
        }
        return switch lensOutcome() {
        case .untried: .tryLens
        case let .takes(output): first(as: output) ?? .lens
        case .refuses: first(as: nil) ?? .lens
        }
    }
}
