/// What an offline writer gets next. It collects seconds of sound before it takes more pictures and holds one track
/// back until it has enough of the other: whoever waits for that track alone, or hands out the sound only up to the
/// last picture, waits forever.
public enum TrackFeed {
    public struct Track: Hashable, Sendable {
        /// When the next sample of the track starts, in seconds; nil when there is none left.
        public var next: Double?
        /// The writer takes a sample of this track right now.
        public var isReady: Bool
        /// The writer knows that nothing more comes.
        public var isFinished: Bool

        public init(next: Double?, isReady: Bool, isFinished: Bool) {
            self.next = next
            self.isReady = isReady
            self.isFinished = isFinished
        }
    }

    public enum Step: Hashable, Sendable {
        case picture
        case sound
        case finishPictures
        case finishSound
        /// The writer is busy with what it has.
        case wait
        case done
    }

    /// The earlier sample first, but never one the writer holds back while it would take the other.
    public static func step(pictures: Track, sound: Track) -> Step {
        if pictures.next == nil, !pictures.isFinished {
            return .finishPictures
        }
        if sound.next == nil, !sound.isFinished {
            return .finishSound
        }
        let picture = pictures.isReady ? pictures.next : nil
        let audio = sound.isReady ? sound.next : nil
        switch (picture, audio) {
        case let (picture?, audio?): return audio < picture ? .sound : .picture
        case (_?, nil): return .picture
        case (nil, _?): return .sound
        case (nil, nil): return pictures.next == nil && sound.next == nil ? .done : .wait
        }
    }
}
