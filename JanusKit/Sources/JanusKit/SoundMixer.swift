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
    /// Given up because the writer did not take it.
    public private(set) var lostSamples = 0

    public init() {}

    /// The average level in dB below full scale; nil for silence.
    public var decibels: Double? {
        squares > 0 ? 10 * log10(squares / Double(count)) : nil
    }

    public var summary: String {
        let level = decibels.map { String(format: "%.1f dBFS", $0) } ?? "silent"
        let missing = Double(missingSamples) / SoundBlock.sampleRate
        let skipped = skippedSamples > 0 ? ", skipped \(skippedSamples) samples" : ""
        let seconds = Double(lostSamples) / SoundBlock.sampleRate
        let lost = lostSamples > 0 ? ", \(String(format: "%.2f", seconds)) s not written" : ""
        return "\(level), missing \(gaps) times (\(String(format: "%.2f", missing)) s)\(skipped)\(lost)"
    }

    mutating func measure(_ samples: [Float]) {
        // Pointer and `while`, here and in the mix: a build without optimisation has to keep up with the sound too.
        samples.withUnsafeBufferPointer { buffer in
            guard let values = buffer.baseAddress else { return }
            var sum = 0.0
            var index = 0
            while index < buffer.count {
                sum += Double(values[index]) * Double(values[index])
                index += 1
            }
            squares += sum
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

    mutating func lose(_ samples: Int) {
        lostSamples += samples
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
/// move what follows forward, away from the other side. What the writer cannot take waits and is offered again, so that
/// silence never takes the place of sound.
public struct SoundStream: Sendable {
    private var track = SoundTrack()
    private var pending: [SoundBlock] = []
    public private(set) var stats = SoundStats()
    /// Where the file ends so far.
    public private(set) var end: Int?

    public init() {}

    /// Something waits for the writer.
    public var isWaiting: Bool {
        !pending.isEmpty
    }

    /// Takes in a captured block and offers `take` what the file is due, a long hole in pieces. Only what waits beyond
    /// `SoundMixer.backlog` is given up.
    public mutating func add(_ samples: [Float], at position: Int, take: (SoundBlock) -> Bool) {
        if let block = track.place(samples, at: position, notBefore: nil, stats: &stats) {
            pending.append(block)
        }
        flush(take: take)
        var waiting = pending.reduce(0) { $0 + $1.samples.count }
        while waiting > SoundMixer.backlog {
            let count = pending.removeFirst().samples.count
            stats.lose(count)
            waiting -= count
        }
    }

    /// Offers what waits, in its order, until the writer refuses.
    public mutating func flush(take: (SoundBlock) -> Bool) {
        while let block = pending.first {
            while let last = end, last < block.start {
                let count = min(block.start - last, SoundBlock.longest)
                guard take(SoundBlock(start: last, samples: [Float](repeating: 0, count: count))) else { return }
                stats.miss(from: last, to: last + count)
                end = last + count
            }
            guard take(block) else { return }
            stats.measure(block.samples)
            end = block.end
            pending.removeFirst()
        }
    }

    /// The file is closed: what still waits is lost.
    public mutating func giveUp() {
        stats.lose(pending.reduce(0) { $0 + $1.samples.count })
        pending = []
    }

    /// A side that stopped for good is missed until `end`, where the recording ended.
    public mutating func miss(until end: Int) {
        guard let last = self.end, end - last > SoundStats.slack else { return }
        stats.miss(from: last, to: end)
    }
}

/// Front and back sound into one track. The blocks of both arrive on their own; a side that does not keep up is not
/// waited for longer than `wait`, its place stays silent. What comes out has no holes and never clips.
public struct SoundMixer: Sendable {
    /// The most that waits for a writer that refuses, in samples.
    static let backlog = 5 * SoundBlock.longest
    /// The most the latest sound waits for a picture, in samples.
    static let longestHold = 2 * SoundBlock.longest

    private struct Side {
        var track = SoundTrack()
        var blocks: [SoundBlock] = []
        var stats = SoundStats()
        var isClosed = false
    }

    /// `drain` mixes no further than this, for pictures that come after their sound: what such a picture says about
    /// the levels still finds its sound unmixed. Pictures that stop coming hold it back for `longestHold` at most.
    public var limit: Int?
    public private(set) var curve: SoundCurve
    /// Where the mix continues; nil until it has started.
    public private(set) var position: Int?
    private let origin: Int
    private let wait: Int
    private var sides: [CameraPosition: Side] = [.back: Side(), .front: Side()]
    /// Mixed before the sound from all around took over, and not taken yet.
    private var held: [SoundBlock] = []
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
    /// is. What both still hold is mixed first and comes out before it.
    public mutating func takeOver() {
        while let from = next, let block = mix(from: from, to: latest(from)) {
            held.append(block)
        }
        isTakenOver = true
        curve = SoundCurve(SoundLevels(back: 1, front: 0))
        sides[.front]?.isClosed = true
        sides[.front]?.blocks = []
    }

    /// The next piece of what can be mixed now.
    public mutating func drain() -> SoundBlock? {
        guard held.isEmpty else { return held.removeFirst() }
        guard let from = next else { return nil }
        let latest = latest(from)
        let waited = sides.values.filter { !$0.isClosed }.map { $0.track.end ?? from }.min() ?? latest
        var end = max(waited, latest - wait)
        if let limit {
            end = min(end, max(limit, latest - Self.longestHold))
        }
        return mix(from: from, to: end)
    }

    /// The next piece of everything that is left, at the end of a recording.
    public mutating func finish() -> SoundBlock? {
        guard held.isEmpty else { return held.removeFirst() }
        guard let from = next else { return nil }
        return mix(from: from, to: latest(from))
    }

    private func latest(_ from: Int) -> Int {
        sides.values.compactMap(\.track.end).max() ?? from
    }

    /// What has arrived and no writer has taken yet, in samples. The holes in it do not count.
    private var waiting: Int {
        let unmixed = heard.map { side in sides[side]?.blocks.reduce(0) { $0 + $1.samples.count } ?? 0 }.max() ?? 0
        return held.reduce(unmixed) { $0 + $1.samples.count }
    }

    /// Something waits to be mixed or to be taken.
    public var isWaiting: Bool {
        waiting > 0
    }

    /// So much waits that the oldest of it has to go if the writer still refuses.
    public var isOverfull: Bool {
        waiting > Self.backlog
    }

    /// Hands `take` what can be mixed now. A piece it refuses stays and comes again, so that what follows does not move
    /// forward; only while more than `backlog` waits, the oldest is given up.
    public mutating func drain(take: (SoundBlock) -> Bool) {
        var after = self
        while let block = after.drain() {
            if take(block) {
                self = after
            } else if isOverfull {
                after.lose(block.samples.count)
                self = after
                // Nothing more has to go: the next piece is not mixed for a writer that refuses.
                if !isOverfull { return }
            } else {
                return
            }
        }
    }

    /// The same for everything that is left, at the end.
    public mutating func finish(take: (SoundBlock) -> Bool) {
        var after = self
        while let block = after.finish() {
            guard take(block) else { return }
            self = after
        }
    }

    /// The file is closed: what still waits is lost.
    public mutating func giveUp() {
        lose(waiting)
        held = []
        for side in heard {
            sides[side]?.blocks = []
        }
    }

    private mutating func lose(_ samples: Int) {
        for side in heard {
            sides[side]?.stats.lose(samples)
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
                    add(block, side: side, from: low, to: high, into: &mixed, at: from)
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
        limit(&mixed)
        return SoundBlock(start: from, samples: mixed)
    }

    /// The part of a block from `low` to `high`, at the level of its side, into a mix that starts at `from`.
    private func add(
        _ block: SoundBlock,
        side: CameraPosition,
        from low: Int,
        to high: Int,
        into mixed: inout [Float],
        at from: Int
    ) {
        let rate = SoundBlock.sampleRate
        // Most of the time no fade runs: one level for all of it.
        let isFading = curve.isFading(from: Double(low) / rate, to: Double(high) / rate)
        let steady = isFading ? nil : Float(curve.levels(at: Double(low) / rate)[side])
        mixed.withUnsafeMutableBufferPointer { into in
            block.samples.withUnsafeBufferPointer { samples in
                guard let into = into.baseAddress, let samples = samples.baseAddress else { return }
                var index = low
                while index < high {
                    let level = steady ?? Float(curve.levels(at: Double(index) / rate)[side])
                    into[index - from] += samples[index - block.start] * level
                    index += 1
                }
            }
        }
    }

    private func limit(_ mixed: inout [Float]) {
        let knee = SoundLimiter.knee
        mixed.withUnsafeMutableBufferPointer { buffer in
            guard let samples = buffer.baseAddress else { return }
            var index = 0
            while index < buffer.count {
                if samples[index] > knee || samples[index] < -knee {
                    samples[index] = SoundLimiter.limit(samples[index])
                }
                index += 1
            }
        }
    }
}
