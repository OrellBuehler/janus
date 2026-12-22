import Foundation

/// What the levels of the two sides showed.
public struct SpeakerAnalysis: Hashable, Sendable {
    /// The noise of a side and how far its usual voice is above it, in dB.
    public struct Side: Hashable, Sendable {
        public var floor: Double
        public var spread: Double
    }

    /// Where the large picture changes, the first one at 0; empty without a clear change of speaker.
    public var cuts: [AutoCut] = []
    public var front: Side?
    public var back: Side?
    /// How far apart the two places lie where the differences of the sides gather, in dB, also when that is too little
    /// for two voices; nil without enough speech.
    public var separation: Double?
    /// How thick the differences are between the two places, as a share of what gathers at them: two voices leave it
    /// thin, one is thickest there.
    public var dip: Double?
    /// Front and back sound ended so near the start that there was nothing to compare.
    public var lostSides = false
    /// Where front and back sound ends before the recording does, in seconds: nothing after it was compared.
    public var sidesEnd: Double?

    public var summary: String {
        func describe(_ side: Side?) -> String {
            guard let side else { return "no sound" }
            return String(format: "floor %.1f dB spread %.1f dB", side.floor, side.spread)
        }
        var voices = "too little speech"
        if let separation, let dip {
            voices = String(format: "voices %.1f dB apart, dip %.2f", separation, dip)
        }
        let lost = lostSides ? ", front and back lost early" : ""
        return "front \(describe(front)), back \(describe(back)), \(voices), \(max(cuts.count - 1, 0)) cuts\(lost)"
    }
}

/// Finds who speaks when from the levels of the front and the back sound. Both microphones hear both people, so what
/// tells them apart is the difference of the two levels: it stays about the same while one of them talks, however
/// loud. The two places it gathers at are found in the recording itself, so a louder person, a louder microphone or
/// another distance changes nothing.
public enum SpeakerDetector {
    /// A voice is this much above the noise of its side.
    static let gate = 7.0
    /// And no further than this below the usual voice of the side.
    static let range = 25.0
    /// The least the two voices have to differ in the difference of the sides, in dB.
    static let minimumSeparation = 3.5
    /// The least speech of a second voice, in seconds.
    static let minimumVoice = 0.6
    /// The most the differences between two voices may gather, as a share of what gathers at each.
    static let deepestDip = 0.75
    /// The cut comes this much before the first word.
    static let lead = 0.2
    /// No cut this close to the end.
    static let tail = 1.0
    /// A voice goes on across pauses up to this long.
    static let longestPause = 1.5
    /// Shorter than this, a sound of the other voice is noise.
    static let blip = 0.3

    public static func analyze(front: [Double], back: [Double], duration: Double, pace: CutPace) -> SpeakerAnalysis {
        var analysis = SpeakerAnalysis()
        let frontSide = profile(front)
        let backSide = profile(back)
        analysis.front = frontSide?.side
        analysis.back = backSide?.side
        guard let frontSide, let backSide else { return analysis }

        var speech: [Int] = []
        var differences: [Double] = []
        for index in 0 ..< min(front.count, back.count) {
            let levels = (front: front[index], back: back[index])
            guard levels.front > LoudnessMeter.silence, levels.back > LoudnessMeter.silence else { continue }
            guard levels.front >= frontSide.gate || levels.back >= backSide.gate else { continue }
            speech.append(index)
            differences.append(levels.front - levels.back)
        }
        (speech, differences) = steady(differences, at: speech)
        guard let voices = voices(differences) else { return analysis }
        analysis.separation = voices.front - voices.back
        analysis.dip = voices.dip
        guard voices.front - voices.back >= minimumSeparation, voices.dip <= deepestDip else { return analysis }

        let middle = (voices.front + voices.back) / 2
        let doubt = pace.doubt * (voices.front - voices.back)
        var runs: [Run] = []
        for (index, difference) in zip(speech, differences) {
            // Between the two voices lies who cannot be told: both at once, a laugh, an echo.
            guard abs(difference - middle) > doubt else { continue }
            join(Run(side: difference > middle ? .front : .back, first: index, last: index, count: 1), to: &runs)
        }
        analysis.cuts = cuts(runs, duration: duration, pace: pace)
        return analysis
    }

    // MARK: Levels

    private static func profile(_ levels: [Double]) -> (side: SpeakerAnalysis.Side, gate: Double)? {
        // Exact zeros fill the holes of a track: they are not the noise of the room.
        let sorted = levels.filter { $0.isFinite && $0 > LoudnessMeter.silence }.sorted()
        guard !sorted.isEmpty else { return nil }
        let floor = percentile(sorted, 0.1)
        let loud = Array(sorted.drop { $0 < floor + gate })
        guard !loud.isEmpty else { return (SpeakerAnalysis.Side(floor: floor, spread: 0), .infinity) }
        let usual = percentile(loud, 0.95)
        return (SpeakerAnalysis.Side(floor: floor, spread: usual - floor), max(floor + gate, usual - range))
    }

    private static func percentile(_ sorted: [Double], _ share: Double) -> Double {
        sorted[Int((Double(sorted.count - 1) * share).rounded())]
    }

    /// The windows with one voice, each with the median of its difference and those next to it. One voice keeps the
    /// difference steady from syllable to syllable; two at once make it jump with whoever is the louder just then. A
    /// loud window on its own is a knock or noise: a voice goes on for a syllable at least.
    private static func steady(_ differences: [Double], at windows: [Int]) -> ([Int], [Double]) {
        var found: [Int] = []
        var medians: [Double] = []
        var jumps: [Double] = []
        for index in differences.indices {
            var near: [Double] = []
            for other in max(index - 4, 0) ... min(index + 4, differences.count - 1)
                where abs(windows[other] - windows[index]) <= 4
            {
                near.append(differences[other])
            }
            guard near.count >= 4 else { continue }
            near.sort()
            let median = percentile(near, 0.5)
            found.append(windows[index])
            medians.append(median)
            jumps.append(near.map { abs($0 - median) }.reduce(0, +) / Double(near.count))
        }
        guard !jumps.isEmpty else { return ([], []) }
        // What is usual depends on the room and the microphones, so the recording says it itself.
        let limit = max(2 * percentile(jumps.sorted(), 0.5), 1.5)
        let kept = jumps.indices.filter { jumps[$0] <= limit }
        return (kept.map { found[$0] }, kept.map { medians[$0] })
    }

    // MARK: Voices

    /// The two places where the differences gather, and how much lies between them: one person, music or noise gather
    /// in one place only, which shows as two places close together or thick in between. The split is the one that
    /// leaves the two parts the furthest apart (Otsu's method). Nil with too little speech.
    private static func voices(_ differences: [Double]) -> (back: Double, front: Double, dip: Double)? {
        let minimum = windows(minimumVoice)
        guard differences.count >= 2 * minimum else { return nil }
        var sorted = differences.sorted()
        let median = percentile(sorted, 0.5)
        sorted = sorted.map { min(max($0, median - 40), median + 40) }
        let total = sorted.reduce(0, +)
        var sum = sorted[0 ..< minimum].reduce(0, +)
        var best = (score: -1.0, split: minimum)
        for split in minimum ... sorted.count - minimum {
            let low = Double(split)
            let high = Double(sorted.count - split)
            let apart = (total - sum) / high - sum / low
            let score = low * high * apart * apart
            if score > best.score {
                best = (score, split)
            }
            sum += sorted[split]
        }
        let back = percentile(Array(sorted[..<best.split]), 0.5)
        let front = percentile(Array(sorted[best.split...]), 0.5)
        let width = (front - back) / 8
        func count(near center: Double) -> Int {
            position(of: center + width, in: sorted) - position(of: center - width, in: sorted)
        }
        let gathered = min(count(near: back), count(near: front))
        let dip = gathered > 0 ? Double(count(near: (back + front) / 2)) / Double(gathered) : 1
        return (back, front, dip)
    }

    /// How many of the sorted values are smaller.
    private static func position(of value: Double, in sorted: [Double]) -> Int {
        var low = 0
        var high = sorted.count
        while low < high {
            let middle = (low + high) / 2
            if sorted[middle] < value {
                low = middle + 1
            } else {
                high = middle
            }
        }
        return low
    }

    // MARK: Cuts

    /// Speech of one voice without the other in between, in windows.
    private struct Run {
        var side: CameraPosition
        var first: Int
        var last: Int
        /// The windows with its voice.
        var count: Int
    }

    private static func windows(_ seconds: Double) -> Int {
        Int((seconds / LoudnessMeter.window).rounded())
    }

    private static func join(_ run: Run, to runs: inout [Run]) {
        if let previous = runs.last, previous.side == run.side, run.first - previous.last <= windows(longestPause) {
            runs[runs.count - 1].last = run.last
            runs[runs.count - 1].count += run.count
        } else {
            runs.append(run)
        }
    }

    /// Takes out what is shorter than `length` and interrupts the other voice, which goes on as if unbroken.
    private static func removingInterruptions(_ runs: [Run], shorterThan length: Int) -> [Run] {
        var result: [Run] = []
        for (index, run) in runs.enumerated() {
            let interrupts = run.count < length
                && result.last.map { $0.side != run.side } == true
                && runs.indices.contains(index + 1) && runs[index + 1].side != run.side
            if !interrupts {
                join(run, to: &result)
            }
        }
        return result
    }

    private static func cuts(_ runs: [Run], duration: Double, pace: CutPace) -> [AutoCut] {
        let turn = windows(pace.shortestTurn)
        let turns = removingInterruptions(removingInterruptions(runs, shorterThan: windows(blip)), shorterThan: turn)
            .filter { $0.count >= turn }
        guard let first = turns.first else { return [] }
        var cuts = [AutoCut(time: 0, large: first.side)]
        var previous = 0.0
        for run in turns.dropFirst() where run.side != cuts.last?.large {
            var time = max(Double(run.first) * LoudnessMeter.window - lead, 0)
            if time < previous + pace.shortestShot {
                time = previous + pace.shortestShot
                // The new voice has to be still there by then.
                guard Double(run.last + 1) * LoudnessMeter.window - time >= min(pace.shortestTurn, 1) else { continue }
            }
            time = (time * 1000).rounded() / 1000
            guard time <= duration - tail else { break }
            cuts.append(AutoCut(time: time, large: run.side))
            previous = time
        }
        return cuts.count > 1 ? cuts : []
    }
}
