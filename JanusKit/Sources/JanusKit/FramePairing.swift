/// The frames of two cameras brought together by when they were captured. A stabilized camera delivers later than
/// one that is not, so the pictures that came first wait for their partners.
public struct FramePairing<Frame> {
    public struct Pair {
        public let main: Frame
        /// Nil while the other camera has delivered nothing at all.
        public let other: Frame?
        /// The pictures are not of the same instant: the partner did not come in time, or is gone already.
        public let isApart: Bool
    }

    private var mains: [(time: Double, frame: Frame)] = []
    private var others: [(time: Double, frame: Frame)] = []
    private let tolerance: Double
    private let capacity: Int

    /// `tolerance` is how far apart the two pictures of one instant can be. The capture outputs have few buffers,
    /// so no more than `capacity` frames of a camera are held back.
    public init(tolerance: Double, capacity: Int = 8) {
        self.tolerance = tolerance
        self.capacity = capacity
    }

    /// Whether cameras that are this many frames apart still meet, with room for a late frame.
    public func bridges(_ frames: Int) -> Bool {
        frames <= capacity - 2
    }

    /// The pairs that are complete now, oldest first. There is one for every frame of the main camera, in order.
    public mutating func add(_ frame: Frame, isMain: Bool, at time: Double) -> [Pair] {
        if isMain {
            mains.append((time, frame))
        } else {
            others.append((time, frame))
            if others.count > capacity {
                others.removeFirst()
            }
        }
        var pairs: [Pair] = []
        while let main = mains.first {
            let hasCaughtUp = others.last.map { $0.time >= main.time - tolerance } ?? false
            guard hasCaughtUp || mains.count > capacity else { break }
            let closest = others.indices.min { abs(others[$0].time - main.time) < abs(others[$1].time - main.time) }
            // Frames before the partner are too old for every later picture too.
            others.removeFirst(closest ?? 0)
            let partner = others.first
            // Half a frame between the two cameras is the same instant, with room for jitter.
            let isApart = partner.map { abs($0.time - main.time) > 1.5 * tolerance } ?? true
            pairs.append(Pair(main: main.frame, other: partner?.frame, isApart: isApart))
            mains.removeFirst()
        }
        return pairs
    }
}
