import Foundation

/// The level of a sound over time: the root mean square of each window, in dB below full scale. Only the levels are
/// kept, so an hour of sound costs next to no memory.
public struct LoudnessMeter: Sendable {
    /// The length of a window, in seconds.
    public static let window = 0.05
    /// The level of exact zeros, which a hole in a track is filled with: no microphone delivers them.
    public static let silence = -100.0

    static let size = Int(window * SoundBlock.sampleRate)
    /// A first order high-pass at 100 Hz: wind and the hand on the phone are not voices.
    private static let highPass = Float(1 / (1 + 2 * Double.pi * 100 / SoundBlock.sampleRate))

    private var sums: [Double]
    private var counts: [Int]
    private var input: Float = 0
    private var output: Float = 0

    public init(duration: Double) {
        let windows = duration.isFinite && duration > 0 ? Int((duration / Self.window).rounded(.up)) : 0
        sums = [Double](repeating: 0, count: windows)
        counts = [Int](repeating: 0, count: windows)
    }

    /// Adds sound that starts at the sample `position`; what lies before 0 or after the end is left out.
    public mutating func add(_ samples: [Float], at position: Int) {
        for (offset, sample) in samples.enumerated() {
            let sample = sample.isFinite ? sample : 0
            output = Self.highPass * (output + sample - input)
            input = sample
            let place = position + offset
            guard place >= 0, place / Self.size < sums.count else { continue }
            sums[place / Self.size] += Double(output) * Double(output)
            counts[place / Self.size] += 1
        }
    }

    /// One level for each window, NaN where less than half of it has sound.
    public var levels: [Double] {
        sums.indices.map { index in
            guard counts[index] * 2 >= Self.size else { return .nan }
            let mean = sums[index] / Double(counts[index])
            return mean > 1e-10 ? 10 * log10(mean) : Self.silence
        }
    }
}
