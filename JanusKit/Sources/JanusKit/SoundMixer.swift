import Foundation

/// A piece of one channel of sound, placed by counting samples.
public struct SoundBlock: Equatable, Sendable {
    public static let sampleRate = 48000.0
    /// The most a piece that is handed out holds: a long hole must not become one huge buffer.
    public static let longest = 48000

    public var start: Int
    public var samples: [Float]

    public init(start: Int, samples: [Float]) {
        self.start = start
        self.samples = samples
    }

    public var end: Int {
        start + samples.count
    }

    /// The position of the sample at `time`, in seconds.
    public static func position(at time: Double) -> Int {
        Int((time * sampleRate).rounded())
    }
}

/// How loud a side was and how often it was not there.
public struct SoundStats: Sendable {
    /// The last sound of a side can be this much short of the end of a recording without having stopped.
    static let slack = 9600

    private var squares = 0.0
    private var count = 0
    private var gapEnd: Int?
    public private(set) var gaps = 0
    public private(set) var missingSamples = 0
    /// Delivered too late or twice, and not heard.
    public private(set) var skippedSamples = 0

    public init() {}

    /// The average level in dB below full scale; nil for silence.
    public var decibels: Double? {
        squares > 0 ? 10 * log10(squares / Double(count)) : nil
    }

    public var summary: String {
        let level = decibels.map { String(format: "%.1f dBFS", $0) } ?? "silent"
        let missing = Double(missingSamples) / SoundBlock.sampleRate
        let skipped = skippedSamples > 0 ? ", skipped \(skippedSamples) samples" : ""
        return "\(level), missing \(gaps) times (\(String(format: "%.2f", missing)) s)\(skipped)"
    }

    mutating func measure(_ samples: [Float]) {
        for sample in samples {
            squares += Double(sample) * Double(sample)
        }
        count += samples.count
    }

    mutating func miss(from: Int, to: Int) {
        if from != gapEnd {
            gaps += 1
        }
        gapEnd = to
        missingSamples += to - from
    }

    mutating func skip(_ samples: Int) {
        skippedSamples += samples
    }
}

/// Where the blocks of one side belong.
struct SoundTrack {
    /// Timestamps off by less are jitter or a drifting clock, not a hole and not an overlap: 10 ms, half a block of the
    /// microphone.
    static let tolerance = 480
    /// Within that, how far the timestamps and the samples may run apart before they are brought together: 1 ms.
    static let drift = 48

    var end: Int?

    /// The part of a block that is new, at its place; nil when nothing of it is. Within the tolerance a block starts
    /// where the last one ended. Once that is off the timestamps by more than `drift`, it gives or takes one sample:
    /// that follows a clock that runs a little apart from the samples without anyone hearing it.
    mutating func place(
        _ samples: [Float],
        at position: Int,
        notBefore floor: Int?,
        stats: inout SoundStats
    ) -> SoundBlock? {
        var start = position
        var samples = samples
        if let end, abs(start - end) <= Self.tolerance {
            if abs(start - end) > Self.drift {
                samples = PCMSamples.resample(samples, count: samples.count + (start - end).signum())
            }
            start = end
        }
        let skipped = min(max(max(end ?? start, floor ?? start) - start, 0), samples.count)
        stats.skip(skipped)
        end = max(end ?? start, start + samples.count)
        guard skipped < samples.count else { return nil }
        return SoundBlock(start: start + skipped, samples: Array(samples[skipped...]))
    }
}

/// One side as its own file gets it: a hole in the timestamps is filled with silence. The writer would close it and
/// move what follows forward, away from the other side.
public struct SoundStream: Sendable {
    private var track = SoundTrack()
    public private(set) var stats = SoundStats()

    public init() {}

    /// Where the file ends so far.
    public var end: Int? {
        track.end
    }

    /// Offers `take` what belongs into the file up to the end of this block, a long hole in pieces. The stream goes on
    /// only behind what was taken, so that a refused piece does not move what follows.
    public mutating func add(_ samples: [Float], at position: Int, take: (SoundBlock) -> Bool) {
        var placed = track
        guard let block = placed.place(samples, at: position, notBefore: nil, stats: &stats) else { return }
        while let end = track.end, end < block.start {
            let count = min(block.start - end, SoundBlock.longest)
            guard take(SoundBlock(start: end, samples: [Float](repeating: 0, count: count))) else { return }
            stats.miss(from: end, to: end + count)
            track.end = end + count
        }
        guard take(block) else { return }
        stats.measure(block.samples)
        track = placed
    }

    /// A side that stopped for good is missed until `end`, where the recording ended.
    public mutating func miss(until end: Int) {
        guard let last = track.end, end - last > SoundStats.slack else { return }
        stats.miss(from: last, to: end)
    }
}

/// Front and back sound into one track. The blocks of both arrive on their own; a side that does not keep up is not
/// waited for longer than `wait`, its place stays silent. What comes out has no holes and never clips.
public struct SoundMixer: Sendable {
    /// The most that waits for a writer that refuses, in samples.
    static let backlog = 5 * SoundBlock.longest

    private struct Side {
        var track = SoundTrack()
        var blocks: [SoundBlock] = []
        var stats = SoundStats()
        var isClosed = false
    }

    public private(set) var curve: SoundCurve
    /// Where the mix continues; nil until it has started.
    public private(set) var position: Int?
    private let origin: Int
    private let wait: Int
    private var sides: [CameraPosition: Side] = [.back: Side(), .front: Side()]
    private var isTakenOver = false

    /// Nothing before `origin` is heard. `wait` is in seconds.
    public init(curve: SoundCurve, origin: Int, wait: Double = 0.5) {
        self.curve = curve
        self.origin = origin
        self.wait = SoundBlock.position(at: wait)
    }

    public func stats(of side: CameraPosition) -> SoundStats {
        sides[side]?.stats ?? SoundStats()
    }

    public mutating func change(to levels: SoundLevels, at time: Double) {
        guard !isTakenOver else { return }
        // What is mixed already stays as it is.
        let mixed = position.map { Double($0) / SoundBlock.sampleRate } ?? time
        curve.change(to: levels, at: max(time, mixed))
    }

    public mutating func add(_ samples: [Float], at start: Int, side: CameraPosition) {
        // What is from before the recording is not missed.
        let early = min(max(origin - start, 0), samples.count)
        guard var entry = sides[side], !entry.isClosed, early < samples.count else { return }
        if let block = entry.track.place(
            Array(samples[early...]),
            at: start + early,
            notBefore: position,
            stats: &entry.stats
        ) {
            entry.blocks.append(block)
            entry.stats.measure(block.samples)
        }
        sides[side] = entry
    }

    /// Nothing more comes from this side: the other one is not held back for it.
    public mutating func close(_ side: CameraPosition) {
        sides[side]?.isClosed = true
    }

    /// The sound from all around takes over from both sides: from here on it comes in as the back one and plays as it
    /// is. Call `finish` until it is empty first.
    public mutating func takeOver() {
        isTakenOver = true
        curve = SoundCurve(SoundLevels(back: 1, front: 0))
        sides[.front]?.isClosed = true
        sides[.front]?.blocks = []
    }

    /// The next piece of what can be mixed now.
    public mutating func drain() -> SoundBlock? {
        guard let from = next else { return nil }
        let ends = sides.values.map { $0.track.end ?? from }
        let latest = ends.max() ?? from
        let waited = sides.values.filter { !$0.isClosed }.map { $0.track.end ?? from }.min() ?? latest
        return mix(from: from, to: max(waited, latest - wait))
    }

    /// The next piece of everything that is left, at the end of a recording.
    public mutating func finish() -> SoundBlock? {
        guard let from = next else { return nil }
        return mix(from: from, to: sides.values.compactMap(\.track.end).max() ?? from)
    }

    /// Hands `take` what can be mixed now. A piece it refuses stays and comes again, so that what follows does not move
    /// forward; only once more than `backlog` waits behind it, it is given up.
    public mutating func drain(take: (SoundBlock) -> Bool) {
        var after = self
        while let block = after.drain() {
            guard take(block) || after.waiting > Self.backlog else { return }
            self = after
        }
    }

    /// The same for everything that is left: at the end, or before `takeOver`.
    public mutating func finish(take: (SoundBlock) -> Bool) {
        var after = self
        while let block = after.finish() {
            guard take(block) else { return }
            self = after
        }
    }

    /// Sides that stopped before the recording did are missed until `end`. Call after the last `finish`.
    public mutating func miss(until end: Int) {
        let mixed = position ?? origin
        guard end - mixed > SoundStats.slack else { return }
        for side in heard {
            sides[side]?.stats.miss(from: mixed, to: end)
        }
    }

    private var heard: [CameraPosition] {
        isTakenOver ? [.back] : CameraPosition.allCases
    }

    /// What has arrived and is not mixed yet, in samples.
    private var waiting: Int {
        let mixed = position ?? origin
        return (heard.compactMap { sides[$0]?.track.end }.max() ?? mixed) - mixed
    }

    private var next: Int? {
        position ?? sides.values.compactMap(\.blocks.first?.start).min()
    }

    private mutating func mix(from: Int, to: Int) -> SoundBlock? {
        let to = min(to, from + SoundBlock.longest)
        guard to > from else { return nil }
        var mixed = [Float](repeating: 0, count: to - from)
        for side in heard {
            guard var entry = sides[side] else { continue }
            var covered = from
            var rest: [SoundBlock] = []
            for block in entry.blocks {
                let low = max(block.start, from)
                let high = min(block.end, to)
                if low < high {
                    if low > covered {
                        entry.stats.miss(from: covered, to: low)
                    }
                    for index in low ..< high {
                        let level = curve.levels(at: Double(index) / SoundBlock.sampleRate)[side]
                        mixed[index - from] += block.samples[index - block.start] * Float(level)
                    }
                    covered = high
                }
                if block.start >= to {
                    rest.append(block)
                } else if block.end > to {
                    rest.append(SoundBlock(start: to, samples: Array(block.samples[(to - block.start)...])))
                }
            }
            if covered < to {
                entry.stats.miss(from: covered, to: to)
            }
            entry.blocks = rest
            sides[side] = entry
        }
        position = to
        return SoundBlock(start: from, samples: mixed.map(SoundLimiter.limit))
    }
}
