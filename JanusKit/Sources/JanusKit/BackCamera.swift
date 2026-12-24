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

    /// The camera to go back to at `factor`, as shown: at 1x and wider the ultra-wide lens is to be within reach of the
    /// zoom alone, so that a recording started there has it too. Nil where the running one does, or where that would
    /// cost lenses.
    public static func home(
        _ cameras: [BackCamera],
        at factor: Double,
        without second: Lens?,
        running: BackCamera
    ) -> BackCamera? {
        guard running.isVirtual, !running.lenses.contains(.ultraWide), (factor * 10).rounded() <= 10 else { return nil }
        return offered(cameras, for: .wide, without: second, running: running).first { camera in
            camera.lenses.contains(.ultraWide) && camera.lenses.count >= running.lenses.count
        }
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
    /// Whether it has a lighter format with the same stabilization to run while nothing records.
    public var idlesLighter: Bool

    public init(
        _ candidate: Candidate,
        stabilized: Set<CameraPosition>,
        photoPixels: Int?,
        idlesLighter: Bool = false
    ) {
        rung = candidate.rung
        range = candidate.pair.range
        front = candidate.pair.front
        self.stabilized = stabilized
        self.photoPixels = photoPixels
        self.idlesLighter = idlesLighter
    }

    /// Whether a candidate of another back camera is for the same pictures.
    public func isSameFormat(as candidate: Candidate) -> Bool {
        candidate.rung == rung && candidate.pair.range == range && candidate.pair.front == front
    }

    /// Nothing of the other is given up.
    public func isAsGood(as other: CameraOutput) -> Bool {
        rung == other.rung && range == other.range && front == other.front
            && stabilized.isSuperset(of: other.stabilized) && (photoPixels ?? 0) >= (other.photoPixels ?? 0)
            && (idlesLighter || !other.idlesLighter)
    }

    /// All of these together, in the format of one that has the pictures of every other; nil where none has.
    public static func covering(_ outputs: [CameraOutput]) -> CameraOutput? {
        guard var all = outputs.first(where: { one in outputs.allSatisfy(one.hasPictures) }) else { return nil }
        all.stabilized = outputs.reduce(into: []) { $0.formUnion($1.stabilized) }
        all.photoPixels = outputs.compactMap(\.photoPixels).max()
        all.idlesLighter = outputs.contains(where: \.idlesLighter)
        return all
    }

    private func hasPictures(of other: CameraOutput) -> Bool {
        rung.resolution >= other.rung.resolution && rung.frameRate >= other.rung.frameRate
            && (range == .hlg || other.range == .sdr)
    }

    /// What one lens of a virtual camera runs, and what the others could be asked for beyond that. `asked` is all of
    /// the lens itself: what it cannot have is not asked for the others either.
    fileprivate func with(_ others: some Sequence<CameraOutput>, asked: CameraOutput) -> CameraOutput {
        var all = self
        if stabilized.isSuperset(of: asked.stabilized) {
            all.stabilized = others.reduce(into: stabilized) { $0.formUnion($1.stabilized) }
        }
        if (photoPixels ?? 0) >= (asked.photoPixels ?? 0) {
            all.photoPixels = ([photoPixels] + others.map(\.photoPixels)).compactMap(\.self).max()
        }
        all.idlesLighter = idlesLighter || others.contains(where: \.idlesLighter)
        return all
    }
}

/// What is known about a camera for the formats that are wanted.
public enum CameraOutcome: Hashable, Sendable {
    case takes(CameraOutput)
    case refuses
    case untried
}

/// Which camera the main back picture runs: a virtual one where that costs nothing, else the single lens. A virtual
/// one is chosen for all its lenses, as the zoom alone changes between them, and so it does not depend on which one is
/// wanted.
public enum CameraPick: Hashable, Sendable {
    /// The virtual camera at `index` of those offered, with formats for the same pictures as `like`; nil takes any.
    case virtual(Int, like: CameraOutput?)
    case lens
    /// Nothing is known about this one yet: it has to be tried.
    case tryVirtual(Int, like: CameraOutput?)
    /// Nothing is known yet about the wide lens, which the virtual cameras are compared with.
    case tryReference

    /// `asked` is all that each lens of the virtual camera at an index could be asked for (format, stabilization, size
    /// of photos, a lighter format while idle), the wide lens first. `referenceOutcome` is that of the wide lens alone:
    /// what it cannot have is not asked of the others either. Where it `refuses`, any virtual camera will do.
    public static func pick(
        virtual count: Int,
        asked: (Int) -> [CameraOutput],
        virtualOutcome: (Int, CameraOutput?) -> CameraOutcome,
        referenceOutcome: () -> CameraOutcome
    ) -> CameraPick {
        guard count > 0 else { return .lens }
        func first(_ wanted: CameraOutput?, at index: Int) -> CameraPick? {
            switch virtualOutcome(index, wanted) {
            case let .takes(output) where wanted.map(output.isAsGood) ?? true:
                .virtual(index, like: wanted)
            case .untried:
                .tryVirtual(index, like: wanted)
            default:
                nil
            }
        }
        // One that gives all that is asked for needs nothing to compare with.
        for index in 0 ..< count {
            if let wanted = CameraOutput.covering(asked(index)), let pick = first(wanted, at: index) {
                return pick
            }
        }
        switch referenceOutcome() {
        case .untried:
            return .tryReference
        case let .takes(output):
            for index in 0 ..< count {
                let all = asked(index)
                let wanted = all.first.map { output.with(all.dropFirst(), asked: $0) } ?? output
                if let pick = first(wanted, at: index) {
                    return pick
                }
            }
        case .refuses:
            for index in 0 ..< count {
                if let pick = first(nil, at: index) {
                    return pick
                }
            }
        }
        return .lens
    }
}
