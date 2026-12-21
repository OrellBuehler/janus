import Foundation

/// A piece of one channel of sound, placed by counting samples.
public struct SoundBlock: Equatable, Sendable {
    public static let sampleRate = 48000.0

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
    private var squares = 0.0
    private var count = 0
    private var gapEnd: Int?
    public private(set) var gaps = 0
    public private(set) var missingSamples = 0

    public init() {}

    /// The average level in dB below full scale; nil for silence.
    public var decibels: Double? {
        squares > 0 ? 10 * log10(squares / Double(count)) : nil
    }

    public var summary: String {
        let level = decibels.map { String(format: "%.1f dBFS", $0) } ?? "silent"
        let missing = Double(missingSamples) / SoundBlock.sampleRate
        return "\(level), missing \(gaps) times (\(String(format: "%.2f", missing)) s)"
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
}

/// Where the blocks of one side belong.
struct SoundTrack {
    /// Timestamps off by less are jitter, not a hole and not an overlap: 10 ms, half a block of the microphone.
    static let tolerance = 480

    private(set) var end: Int?

    /// The part of a block that is new, at its place; nil when nothing of it is.
    mutating func place(_ samples: [Float], at position: Int, notBefore floor: Int?) -> SoundBlock? {
        var start = position
        if let end, abs(start - end) <= Self.tolerance {
            start = end
        }
        let skipped = max(max(end ?? start, floor ?? start) - start, 0)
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

    public mutating func add(_ samples: [Float], at position: Int) -> SoundBlock? {
        let end = track.end
        guard let block = track.place(samples, at: position, notBefore: nil) else { return nil }
        stats.measure(block.samples)
        guard let end, block.start > end else { return block }
        stats.miss(from: end, to: block.start)
        let silence = [Float](repeating: 0, count: block.start - end)
        return SoundBlock(start: end, samples: silence + block.samples)
    }
}

/// Front and back sound into one track. The blocks of both arrive on their own; a side that does not keep up is not
/// waited for longer than `wait`, its place stays silent. What comes out has no holes and never clips.
public struct SoundMixer: Sendable {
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

    /// Nothing before `origin` is heard. `wait` is in seconds.
    public init(curve: SoundCurve, origin: Int, wait: Double = 0.1) {
        self.curve = curve
        self.origin = origin
        self.wait = SoundBlock.position(at: wait)
    }

    public func stats(of side: CameraPosition) -> SoundStats {
        sides[side]?.stats ?? SoundStats()
    }

    public mutating func change(to levels: SoundLevels, at time: Double) {
        // What is mixed already stays as it is.
        let mixed = position.map { Double($0) / SoundBlock.sampleRate } ?? time
        curve.change(to: levels, at: max(time, mixed))
    }

    public mutating func add(_ samples: [Float], at start: Int, side: CameraPosition) {
        guard var entry = sides[side], !entry.isClosed else { return }
        if let block = entry.track.place(samples, at: start, notBefore: max(origin, position ?? origin)) {
            entry.blocks.append(block)
            entry.stats.measure(block.samples)
        }
        sides[side] = entry
    }

    /// Nothing more comes from this side: the other one is not held back for it.
    public mutating func close(_ side: CameraPosition) {
        sides[side]?.isClosed = true
    }

    /// What can be mixed now.
    public mutating func drain() -> SoundBlock? {
        guard let from = next else { return nil }
        let ends = sides.values.map { $0.track.end ?? from }
        let latest = ends.max() ?? from
        let waited = sides.values.filter { !$0.isClosed }.map { $0.track.end ?? from }.min() ?? latest
        return mix(from: from, to: max(waited, latest - wait))
    }

    /// Everything that is left, at the end of a recording.
    public mutating func finish() -> SoundBlock? {
        guard let from = next else { return nil }
        return mix(from: from, to: sides.values.compactMap(\.track.end).max() ?? from)
    }

    private var next: Int? {
        position ?? sides.values.compactMap(\.blocks.first?.start).min()
    }

    private mutating func mix(from: Int, to: Int) -> SoundBlock? {
        guard to > from else { return nil }
        var mixed = [Float](repeating: 0, count: to - from)
        let levels = (from ..< to).map { curve.levels(at: Double($0) / SoundBlock.sampleRate) }
        for side in CameraPosition.allCases {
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
                        mixed[index - from] += block.samples[index - block.start] * Float(levels[index - from][side])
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
