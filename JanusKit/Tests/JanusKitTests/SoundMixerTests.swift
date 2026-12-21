@testable import JanusKit
import Testing

private let loud = SoundLevels(back: 1, front: 0.25)
private let swapped = SoundLevels(back: 0.25, front: 1)
private let rate = Int(SoundBlock.sampleRate)

private func constant(_ value: Float, _ count: Int) -> [Float] {
    [Float](repeating: value, count: count)
}

private func isClose(_ lhs: Float, _ rhs: Float, tolerance: Float = 1e-4) -> Bool {
    abs(lhs - rhs) <= tolerance
}

/// Drains after every block and collects what comes out, as a recording does.
private struct Recording {
    var mixer: SoundMixer
    var mixed: [Float] = []
    var start: Int?

    init(_ levels: SoundLevels = loud, origin: Int = 0, wait: Double = 0.1) {
        mixer = SoundMixer(curve: SoundCurve(levels), origin: origin, wait: wait)
    }

    mutating func add(_ value: Float, _ count: Int, at position: Int, side: CameraPosition) {
        mixer.add(constant(value, count), at: position, side: side)
        collect(mixer.drain())
    }

    mutating func finish() {
        collect(mixer.finish())
    }

    /// Both sides as a microphone delivers them, block by block: 0.4 at the back, 0.2 at the front.
    mutating func run(_ range: Range<Int>) {
        for position in stride(from: range.lowerBound, to: range.upperBound, by: 1024) {
            let count = min(1024, range.upperBound - position)
            add(0.4, count, at: position, side: .back)
            add(0.2, count, at: position, side: .front)
        }
    }

    private mutating func collect(_ block: SoundBlock?) {
        guard let block else { return }
        if let start {
            #expect(block.start == start + mixed.count, "a hole in the mix")
        } else {
            start = block.start
        }
        mixed += block.samples
    }
}

struct SoundMixerTests {
    @Test func mixesBothSidesAtTheirLevels() {
        var recording = Recording()
        recording.add(0.4, 1024, at: 0, side: .back)
        #expect(recording.mixed.isEmpty)
        recording.add(0.2, 1024, at: 0, side: .front)
        #expect(recording.mixed.count == 1024)
        #expect(recording.mixed.allSatisfy { isClose($0, 0.45) })
    }

    @Test func alignsBlocksOfDifferentSizesByTime() {
        var recording = Recording()
        // The front side starts 100 samples later and comes in smaller blocks.
        recording.add(0.4, 1024, at: 0, side: .back)
        recording.add(0.2, 480, at: 100, side: .front)
        recording.add(0.2, 480, at: 580, side: .front)
        recording.add(0.4, 1024, at: 1024, side: .back)
        recording.add(0.2, 988, at: 1060, side: .front)
        recording.finish()
        #expect(recording.start == 0)
        #expect(recording.mixed.count == 2048)
        #expect(recording.mixed[0 ..< 100].allSatisfy { isClose($0, 0.4) })
        #expect(recording.mixed[100 ..< 2048].allSatisfy { isClose($0, 0.45) })
        #expect(recording.mixer.stats(of: .front).missingSamples == 100)
        #expect(recording.mixer.stats(of: .back).gaps == 0)
    }

    @Test func doesNotWaitLongerThanAHundredMillisecondsForThePartner() {
        var recording = Recording()
        for block in 0 ..< 4 {
            recording.add(0.4, 1200, at: block * 1200, side: .back)
        }
        #expect(recording.mixed.isEmpty)
        recording.add(0.4, 1200, at: 4800, side: .back)
        #expect(recording.mixed.count == 1200)
        #expect(recording.mixed.allSatisfy { isClose($0, 0.4) })
        // What arrives after its place was mixed is too late.
        recording.add(0.8, 1200, at: 0, side: .front)
        #expect(recording.mixed.count == 1200)
        recording.add(0.2, 1200, at: 1200, side: .front)
        #expect(recording.mixed.count == 2400)
        #expect(recording.mixed[1200...].allSatisfy { isClose($0, 0.45) })
        #expect(recording.mixer.stats(of: .front).missingSamples == 1200)
        #expect(recording.mixer.stats(of: .front).gaps == 1)
    }

    @Test func aSwapFadesAlsoInsideABlock() {
        var recording = Recording()
        recording.run(0 ..< rate / 2)
        recording.mixer.change(to: swapped, at: 0.75)
        recording.run(rate / 2 ..< rate * 3 / 2)
        let before: Float = 0.4 + 0.2 * 0.25
        let after: Float = 0.4 * 0.25 + 0.2
        #expect(isClose(recording.mixed[rate * 3 / 4 - 1], before))
        #expect(isClose(recording.mixed[rate * 9 / 10], (before + after) / 2))
        #expect(isClose(recording.mixed[rate * 11 / 10], after))
        // No step from one sample to the next.
        for (sample, next) in zip(recording.mixed, recording.mixed.dropFirst()) {
            #expect(abs(next - sample) < 0.001)
        }
    }

    @Test func aChangeForWhatIsMixedAlreadyStartsNow() {
        var recording = Recording()
        recording.run(0 ..< rate)
        recording.mixer.change(to: swapped, at: 0.5)
        recording.run(rate ..< rate * 2)
        #expect(isClose(recording.mixed[rate], 0.45))
        #expect(isClose(recording.mixed[rate + rate / 2], 0.3))
    }

    @Test func oneSideEndingFirstLosesNothingOfTheOther() {
        var recording = Recording()
        recording.add(0.4, 4800, at: 0, side: .back)
        recording.add(0.2, 4800, at: 0, side: .front)
        recording.add(0.4, 9600, at: 4800, side: .back)
        recording.finish()
        #expect(recording.mixed.count == 14400)
        #expect(recording.mixed[4800...].allSatisfy { isClose($0, 0.4) })
        #expect(recording.mixer.stats(of: .front).missingSamples == 9600)
    }

    @Test func aClosedSideIsNotWaitedFor() {
        var mixer = SoundMixer(curve: SoundCurve(loud), origin: 0, wait: 2)
        mixer.add(constant(0.2, 480), at: 0, side: .front)
        mixer.close(.front)
        mixer.add(constant(0.4, 4800), at: 0, side: .back)
        #expect(mixer.drain()?.samples.count == 4800)
        #expect(mixer.finish() == nil)
    }

    @Test func theEndIsKeptForASideThatNeverCame() {
        var recording = Recording()
        recording.add(0.4, 1000, at: 0, side: .back)
        #expect(recording.mixed.isEmpty)
        recording.finish()
        #expect(recording.mixed.count == 1000)
        #expect(recording.mixer.stats(of: .front).decibels == nil)
        #expect(recording.mixer.stats(of: .front).gaps == 1)
    }

    @Test func aHoleInOneSideIsSilentAndAHoleInBothIsKept() {
        var recording = Recording()
        recording.add(0.4, 1024, at: 0, side: .back)
        recording.add(0.2, 1024, at: 0, side: .front)
        recording.add(0.4, 1024, at: 2048, side: .back)
        recording.add(0.2, 1024, at: 1024, side: .front)
        recording.add(0.2, 1024, at: 2048, side: .front)
        #expect(recording.mixed.count == 3072)
        #expect(recording.mixed[1024 ..< 2048].allSatisfy { isClose($0, 0.05) })
        recording.add(0.4, 1024, at: 6000, side: .back)
        recording.add(0.2, 1024, at: 6000, side: .front)
        #expect(recording.mixed.count == 7024)
        #expect(recording.mixed[3072 ..< 6000].allSatisfy { $0 == 0 })
    }

    @Test func smallJitterOfTheTimestampsIsNoHoleAndNoOverlap() {
        var recording = Recording()
        recording.add(0.4, 1024, at: 0, side: .back)
        recording.add(0.4, 1024, at: 1027, side: .back)
        recording.add(0.4, 1024, at: 2045, side: .back)
        recording.finish()
        #expect(recording.mixed.count == 3072)
        #expect(recording.mixed.allSatisfy { isClose($0, 0.4) })
        #expect(recording.mixer.stats(of: .back).gaps == 0)
    }

    @Test func startsAtItsOriginAndKeepsALateStartInItsPlace() {
        var recording = Recording(origin: 10000)
        recording.add(0.4, 1000, at: 9500, side: .back)
        recording.add(0.2, 1000, at: 9500, side: .front)
        #expect(recording.start == 10000)
        #expect(recording.mixed.count == 500)

        var late = Recording(origin: 10000)
        late.add(0.4, 1000, at: 30000, side: .back)
        late.add(0.2, 1000, at: 30000, side: .front)
        #expect(late.start == 30000)
    }

    @Test func neverClips() {
        var recording = Recording(SoundLevels(back: 1, front: 1))
        recording.add(1, 1024, at: 0, side: .back)
        recording.add(1, 1024, at: 0, side: .front)
        #expect(recording.mixed.allSatisfy { $0 <= 1 && $0 > 0.99 })
    }

    @Test func measuresTheLevelOfEachSide() {
        var recording = Recording()
        recording.add(0.5, 1024, at: 0, side: .back)
        recording.add(0.1, 1024, at: 0, side: .front)
        let back = recording.mixer.stats(of: .back)
        let front = recording.mixer.stats(of: .front)
        #expect(abs((back.decibels ?? 0) + 6.02) < 0.01)
        #expect(abs((front.decibels ?? 0) + 20) < 0.01)
        #expect(back.summary == "-6.0 dBFS, missing 0 times (0.00 s)")
    }
}

struct SoundStreamTests {
    @Test func fillsAHoleWithSilence() {
        var stream = SoundStream()
        #expect(stream.add(constant(0.5, 100), at: 1000)?.start == 1000)
        let next = stream.add(constant(0.5, 100), at: 2100)
        #expect(next?.start == 1100)
        #expect(next?.samples == constant(0, 1000) + constant(0.5, 100))
        #expect(stream.stats.gaps == 1)
        #expect(stream.stats.missingSamples == 1000)
    }

    @Test func dropsWhatItHasAlready() {
        var stream = SoundStream()
        _ = stream.add(constant(0.5, 1000), at: 0)
        #expect(stream.add(constant(0.5, 100), at: 100) == nil)
        let next = stream.add(constant(0.5, 1000), at: 400)
        #expect(next?.start == 1000)
        #expect(next?.samples.count == 400)
    }

    @Test func keepsTheBlocksOfASteadyMicrophoneTogether() {
        var stream = SoundStream()
        var end: Int?
        for index in 0 ..< 100 {
            // Timestamps that run a little fast against the samples.
            let block = stream.add(constant(0.5, 1024), at: index * 1025)
            #expect(block != nil)
            if let end {
                #expect(block?.start == end)
            }
            end = block?.end
        }
        #expect(stream.stats.gaps == 0)
    }
}

struct PCMSamplesTests {
    private func mono(_ planes: [[some Any]], format: PCMFormat) -> [Float] {
        let bytes = planes.map { plane in plane.withUnsafeBytes { Array($0) } }
        return bytes.count == 1
            ? bytes[0].withUnsafeBytes { PCMSamples.mono([$0], format: format) }
            : bytes[0].withUnsafeBytes { first in
                bytes[1].withUnsafeBytes { second in PCMSamples.mono([first, second], format: format) }
            }
    }

    @Test func readsSixteenBitMono() {
        let format = PCMFormat(sample: .int16, channels: 1, isInterleaved: true, sampleRate: 48000)
        let samples: [Int16] = [0, 16384, -32768]
        #expect(mono([samples], format: format) == [0, 0.5, -1])
    }

    @Test func averagesInterleavedChannels() {
        let format = PCMFormat(sample: .float32, channels: 2, isInterleaved: true, sampleRate: 48000)
        let samples: [Float] = [0.2, 0.4, -1, 1]
        let result = mono([samples], format: format)
        #expect(result.count == 2)
        #expect(isClose(result[0], 0.3))
        #expect(isClose(result[1], 0))
    }

    @Test func averagesPlanarChannels() {
        let format = PCMFormat(sample: .int32, channels: 2, isInterleaved: false, sampleRate: 44100)
        let left: [Int32] = [1 << 30, 0]
        let right: [Int32] = [0, 1 << 30]
        #expect(mono([left, right], format: format) == [0.25, 0.25])
        #expect(format.label == "int32 2 ch planar 44100 Hz")
    }

    @Test func resamplesWithoutChangingTheDuration() {
        let samples = (0 ..< 441).map { Float($0) / 441 }
        let resampled = PCMSamples.resample(samples, from: 44100, to: 48000)
        #expect(resampled.count == 480)
        #expect(isClose(resampled[240], samples[220], tolerance: 0.01))
        #expect(PCMSamples.resample(samples, from: 48000, to: 48000) == samples)
    }
}
