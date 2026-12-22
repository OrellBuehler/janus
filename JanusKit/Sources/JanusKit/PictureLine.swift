/// The pictures of a composited recording on their way into the file: a few are rendered at a time, and what is
/// rendered goes to the encoder in its order. Pictures released together, as after a stall of a stabilized camera,
/// get room beyond those few. It closes by one with each single picture that follows.
public struct PictureLine<Picture> {
    private let usual: Int
    private let most: Int
    private var room: Int
    private var rendering = 0
    private var waiting: [Picture] = []

    /// `most` holds the eight pictures the pairing of the cameras can release at once on top of the usual ones.
    public init(usual: Int = 3, most: Int = 11) {
        self.usual = usual
        self.most = most
        room = usual
    }

    public var isRendering: Bool {
        rendering > 0
    }

    /// Something rendered still waits for the encoder.
    public var isWaiting: Bool {
        !waiting.isEmpty
    }

    /// Whether the next picture may be rendered; else it is lost. `together` for one that was released with others.
    /// A busy encoder gets no single picture, but those of a burst can wait for it.
    public mutating func admit(together: Bool, isReady: Bool) -> Bool {
        room = together ? most : max(usual, room - 1)
        guard rendering + waiting.count < room, isReady || room > usual else { return false }
        rendering += 1
        return true
    }

    /// An admitted picture that will not come.
    public mutating func cancel() {
        rendering -= 1
    }

    public mutating func rendered(_ picture: Picture) {
        rendering -= 1
        waiting.append(picture)
    }

    /// Hands `append` what waits, oldest first, while the encoder is ready. Returns how many it refused.
    public mutating func write(isReady: () -> Bool, append: (Picture) -> Bool) -> Int {
        var refused = 0
        while let picture = waiting.first, isReady() {
            waiting.removeFirst()
            if !append(picture) {
                refused += 1
            }
        }
        return refused
    }

    /// The file is closed: what still waits is lost. Returns how many that are.
    public mutating func giveUp() -> Int {
        defer { waiting = [] }
        return waiting.count
    }
}
