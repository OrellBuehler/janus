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

/// What the stream hands to a writer that takes everything.
private func add(_ samples: [Float], at position: Int, to stream: inout SoundStream) -> [SoundBlock] {
    var taken: [SoundBlock] = []
    stream.add(samples, at: position) { block in
        taken.append(block)
        return true
    }
    return taken
}

/// Drains after every block and collects what comes out, as a recording does.
private struct Recording {
    var mixer: SoundMixer
    var mixed: [Float] = []
    var start: Int?

    init(_ levels: SoundLevels = loud, origin: Int = 0, wait: Double = 0.5) {
        mixer = SoundMixer(curve: SoundCurve(levels), origin: origin, wait: wait)
    }

    mutating func add(_ value: Float, _ count: Int, at position: Int, side: CameraPosition) {
        mixer.add(constant(value, count), at: position, side: side)
        while let block = mixer.drain() {
            collect(block)
        }
    }

    mutating func finish() {
        while let block = mixer.finish() {
            collect(block)
        }
    }

    /// Both sides as a microphone delivers them, block by block: 0.4 at the back, 0.2 at the front.
    mutating func run(_ range: Range<Int>) {
        for position in stride(from: range.lowerBound, to: range.upperBound, by: 1024) {
            let count = min(1024, range.upperBound - position)
            add(0.4, count, at: position, side: .back)
            add(0.2, count, at: position, side: .front)
        }
    }

    private mutating func collect(_ block: SoundBlock) {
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

    @Test func doesNotWaitLongerThanHalfASecondForThePartner() {
        var recording = Recording()
        for block in 0 ..< 20 {
            recording.add(0.4, 1200, at: block * 1200, side: .back)
        }
        #expect(recording.mixed.isEmpty)
        recording.add(0.4, 1200, at: 24000, side: .back)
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
        #expect(recording.mixer.stats(of: .front).skippedSamples == 1200)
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

    @Test func aSideThatStoppedForGoodIsMissedUntilTheEnd() {
        var recording = Recording()
        recording.run(0 ..< rate)
        recording.finish()
        // The last buffers can be a little short of the last picture: that is no stop.
        recording.mixer.miss(until: rate + 4800)
        #expect(recording.mixer.stats(of: .back).gaps == 0)
        recording.mixer.miss(until: rate * 3)
        for side in CameraPosition.allCases {
            #expect(recording.mixer.stats(of: side).missingSamples == rate * 2)
            #expect(recording.mixer.stats(of: side).gaps == 1)
        }
    }

    @Test func aLongHoleComesOutInPiecesOfASecond() {
        var mixer = SoundMixer(curve: SoundCurve(loud), origin: 0)
        var end = 0
        var longest = 0
        var holes = 0
        func collect(_ block: SoundBlock) {
            holes += block.start == end ? 0 : 1
            end = block.end
            longest = max(longest, block.samples.count)
        }
        for position in [0, rate * 600] {
            for side in CameraPosition.allCases {
                mixer.add(constant(0.5, 1024), at: position, side: side)
                while let block = mixer.drain() {
                    collect(block)
                }
            }
        }
        while let block = mixer.finish() {
            collect(block)
        }
        #expect(holes == 0)
        #expect(end == rate * 600 + 1024)
        #expect(longest == SoundBlock.longest)
        for side in CameraPosition.allCases {
            #expect(mixer.stats(of: side).missingSamples == rate * 600 - 1024)
            #expect(mixer.stats(of: side).gaps == 1)
        }
    }

    @Test func theSoundFromAllAroundTakesThePlaceOfBothSides() {
        var recording = Recording()
        recording.run(0 ..< rate)
        recording.finish()
        recording.mixer.takeOver()
        // It starts half a second later: that stays silent, so that nothing after it moves forward.
        recording.add(0.6, 4800, at: rate * 3 / 2, side: .back)
        recording.add(0.9, 4800, at: rate * 3 / 2, side: .front)
        recording.mixer.change(to: swapped, at: 0.1)
        recording.finish()
        #expect(recording.mixed.count == rate * 3 / 2 + 4800)
        #expect(recording.mixed[rate ..< rate * 3 / 2].allSatisfy { $0 == 0 })
        #expect(recording.mixed[(rate * 3 / 2)...].allSatisfy { isClose($0, 0.6) })
        #expect(recording.mixer.stats(of: .front).gaps == 0)
    }

    @Test func aRefusedPieceIsMixedAgain() {
        var mixer = SoundMixer(curve: SoundCurve(loud), origin: 0)
        func add(at position: Int) {
            for side in CameraPosition.allCases {
                mixer.add(constant(0.5, 1024), at: position, side: side)
            }
        }
        add(at: 0)
        var offered = 0
        mixer.drain { _ in
            offered += 1
            return false
        }
        #expect(offered == 1)
        #expect(mixer.position == nil)
        add(at: 1024)
        var taken: [SoundBlock] = []
        mixer.drain { block in
            taken.append(block)
            return true
        }
        #expect(taken.map(\.start) == [0])
        #expect(taken.first?.samples.count == 2048)
        #expect(mixer.stats(of: .back).gaps == 0)

        add(at: 2048)
        mixer.finish { _ in false }
        #expect(mixer.position == 2048)
        var rest = 0
        mixer.finish { block in
            rest += block.samples.count
            return true
        }
        #expect(rest == 1024)
    }

    @Test func aWriterThatRefusesForLongLosesTheOldest() {
        var mixer = SoundMixer(curve: SoundCurve(loud), origin: 0)
        for second in 0 ..< 20 {
            for side in CameraPosition.allCases {
                mixer.add(constant(0.5, rate), at: second * rate, side: side)
            }
            mixer.drain { _ in false }
        }
        var taken: [SoundBlock] = []
        mixer.drain { block in
            taken.append(block)
            return true
        }
        // Five seconds wait; what is older is gone.
        #expect(taken.first?.start == rate * 15)
        #expect(taken.last?.end == rate * 20)
    }

    @Test func noPieceIsMixedOnlyToBeThrownAway() {
        var mixer = SoundMixer(curve: SoundCurve(loud), origin: 0)
        for side in CameraPosition.allCases {
            mixer.add(constant(0.5, rate * 11 / 2), at: 0, side: side)
        }
        #expect(mixer.isOverfull)
        var offered = 0
        mixer.drain { _ in
            offered += 1
            return false
        }
        #expect(offered == 1)
        #expect(!mixer.isOverfull)
        #expect(mixer.stats(of: .back).lostSamples == rate)
    }

    @Test func whatIsRefusedBeforeTheTakeoverKeepsBothSides() {
        var mixer = SoundMixer(curve: SoundCurve(loud), origin: 0)
        mixer.add(constant(0.4, 4800), at: 0, side: .back)
        mixer.add(constant(0.2, 4800), at: 0, side: .front)
        mixer.drain { _ in false }
        mixer.takeOver()
        mixer.add(constant(0.6, 4800), at: 9600, side: .back)
        var mixed: [Float] = []
        mixer.drain { block in
            #expect(block.start == mixed.count)
            mixed += block.samples
            return true
        }
        #expect(mixed.count == 14400)
        #expect(mixed[..<4800].allSatisfy { isClose($0, 0.45) })
        #expect(mixed[4800 ..< 9600].allSatisfy { $0 == 0 })
        #expect(mixed[9600...].allSatisfy { isClose($0, 0.6) })
        #expect(!mixer.isWaiting)
    }

    @Test func whatTheMixerStillHoldsWhenTheFileIsClosedIsLost() {
        var mixer = SoundMixer(curve: SoundCurve(loud), origin: 0)
        for side in CameraPosition.allCases {
            mixer.add(constant(0.5, rate), at: 0, side: side)
        }
        mixer.finish { _ in false }
        #expect(mixer.isWaiting)
        mixer.giveUp()
        #expect(!mixer.isWaiting)
        #expect(mixer.finish() == nil)
        #expect(mixer.stats(of: .back).lostSamples == rate)
    }

    /// A hole before the sound from all around is not sound that waits: nothing of it may go.
    @Test func aLongHoleDoesNotCountAsWaiting() {
        var mixer = SoundMixer(curve: SoundCurve(loud), origin: 0)
        mixer.takeOver()
        mixer.add(constant(0.6, 1024), at: 0, side: .back)
        mixer.drain { _ in true }
        mixer.add(constant(0.6, 1024), at: rate * 20, side: .back)
        #expect(!mixer.isOverfull)
        mixer.drain { _ in false }
        var end = 1024
        mixer.drain { block in
            #expect(block.start == end)
            end = block.end
            return true
        }
        #expect(end == rate * 20 + 1024)
        #expect(mixer.stats(of: .back).lostSamples == 0)
    }

    @Test func theSoundFromAllAroundCanTakeOverBeforeASideWasHeard() {
        var recording = Recording()
        recording.mixer.takeOver()
        recording.add(0.6, 4800, at: rate * 2, side: .back)
        recording.finish()
        #expect(recording.start == rate * 2)
        #expect(recording.mixed.count == 4800)
        #expect(recording.mixed.allSatisfy { isClose($0, 0.6) })
    }

    /// Stabilized pictures come after their sound, here by half a second, and the swap shows in the one of 0.5 s.
    @Test func aSwapIsHeardWhereItsLatePictureShowsIt() {
        var recording = Recording()
        recording.mixer.limit = 0
        recording.run(0 ..< rate)
        #expect(recording.mixed.isEmpty)
        recording.mixer.change(to: swapped, at: 0.5)
        recording.mixer.limit = rate / 2
        recording.run(rate ..< rate + 1024)
        #expect(recording.mixed.count == rate / 2)
        recording.finish()
        #expect(recording.mixed.count == rate + 1024)
        #expect(recording.mixed[..<(rate / 2)].allSatisfy { isClose($0, 0.45) })
        #expect(isClose(recording.mixed[rate * 65 / 100], 0.375, tolerance: 1e-3))
        #expect(recording.mixed[(rate * 8 / 10)...].allSatisfy { isClose($0, 0.3) })
    }

    @Test func picturesThatStopComingHoldTheSoundBackForTwoSecondsOnly() {
        var recording = Recording()
        recording.mixer.limit = 0
        recording.run(0 ..< 5 * rate)
        #expect(recording.mixed.count == 3 * rate)
        recording.finish()
        #expect(recording.mixed.count == 5 * rate)
        #expect(recording.mixer.stats(of: .back).gaps == 0)
    }

    @Test func soundThatIsHeldBackForPicturesStillGivesWayToTheBacklog() {
        var mixer = SoundMixer(curve: SoundCurve(loud), origin: 0)
        mixer.limit = 0
        for second in 0 ..< 20 {
            for side in CameraPosition.allCases {
                mixer.add(constant(0.5, rate), at: second * rate, side: side)
            }
            mixer.drain { _ in false }
        }
        var taken: [SoundBlock] = []
        mixer.drain { block in
            taken.append(block)
            return true
        }
        #expect(taken.first?.start == rate * 15)
        #expect(taken.last?.end == rate * 18)
    }

    /// Two minutes of a microphone at 44.1 kHz: no sample of the mix is silence and none is thrown away.
    @Test(arguments: [940, 1024, 4096])
    func twoMicrophonesAtAnotherRateLoseNothing(frames: Int) {
        var mixer = SoundMixer(curve: SoundCurve(loud), origin: 0)
        let source = constant(0.5, frames)
        let count = 120 * 44100 / frames
        var end = 0
        var wrong = 0
        func collect(_ block: SoundBlock) {
            wrong += block.start == end && block.samples.allSatisfy { isClose($0, 0.625) } ? 0 : 1
            end = block.end
        }
        for index in 0 ..< count {
            let block = PCMSamples.block(source, rate: 44100, at: Double(index * frames) / 44100)
            for side in CameraPosition.allCases {
                mixer.add(block.samples, at: block.start, side: side)
                while let mixed = mixer.drain() {
                    collect(mixed)
                }
            }
        }
        while let mixed = mixer.finish() {
            collect(mixed)
        }
        #expect(wrong == 0)
        #expect(end == SoundBlock.position(at: Double(count * frames) / 44100))
        for side in CameraPosition.allCases {
            #expect(mixer.stats(of: side).gaps == 0)
            #expect(mixer.stats(of: side).skippedSamples == 0)
        }
    }
}

struct SoundTrackTests {
    /// A clock that runs 50 millionths apart from the samples is 90 ms off after half an hour. The track follows it one
    /// sample at a time: no hole, nothing thrown away, never more than 1 ms from the timestamps.
    @Test(arguments: [1 + 50e-6, 1 - 50e-6])
    func followsADriftingClock(clock: Double) {
        var track = SoundTrack()
        var stats = SoundStats()
        let samples = constant(0.5, 1024)
        var end = 0
        var holes = 0
        var furthest = 0
        for index in 0 ..< 30 * 60 * rate / 1024 {
            let position = SoundBlock.position(at: Double(index * 1024) / SoundBlock.sampleRate * clock)
            guard let block = track.place(samples, at: position, notBefore: nil, stats: &stats) else { continue }
            holes += block.start == end ? 0 : 1
            furthest = max(furthest, abs(block.start - position))
            end = block.end
        }
        #expect(holes == 0)
        #expect(furthest <= SoundTrack.drift + 1)
        #expect(stats.skippedSamples == 0)
        #expect(abs(end - SoundBlock.position(at: 30 * 60 * clock)) <= SoundTrack.drift + 1)
    }
}

struct SoundStreamTests {
    @Test func fillsAHoleWithSilence() {
        var stream = SoundStream()
        #expect(add(constant(0.5, 100), at: 1000, to: &stream).map(\.start) == [1000])
        let next = add(constant(0.5, 100), at: 2100, to: &stream)
        #expect(next.map(\.start) == [1100, 2100])
        #expect(next.first?.samples == constant(0, 1000))
        #expect(stream.stats.gaps == 1)
        #expect(stream.stats.missingSamples == 1000)
    }

    @Test func dropsWhatItHasAlready() {
        var stream = SoundStream()
        _ = add(constant(0.5, 1000), at: 0, to: &stream)
        #expect(add(constant(0.5, 100), at: 100, to: &stream).isEmpty)
        let next = add(constant(0.5, 1000), at: 400, to: &stream)
        #expect(next.map(\.start) == [1000])
        #expect(next.first?.samples.count == 400)
        #expect(stream.stats.skippedSamples == 700)
        #expect(stream.stats.summary.hasSuffix(", skipped 700 samples"))
    }

    @Test func whatTheWriterRefusesKeepsItsPlace() {
        var stream = SoundStream()
        _ = add(constant(0.5, 1000), at: 0, to: &stream)
        stream.add(constant(0.4, 1000), at: 1000) { _ in false }
        #expect(stream.end == 1000)
        #expect(stream.isWaiting)
        let next = add(constant(0.5, 1000), at: 2000, to: &stream)
        #expect(next.map(\.start) == [1000, 2000])
        // The sound itself, not silence in its place.
        #expect(next.first?.samples == constant(0.4, 1000))
        #expect(!stream.isWaiting)
        #expect(stream.stats.gaps == 0)
    }

    @Test func whatWaitsIsOfferedAgainWithoutANewBlock() {
        var stream = SoundStream()
        _ = add(constant(0.5, 1000), at: 0, to: &stream)
        stream.add(constant(0.4, 1000), at: 3000) { _ in false }
        var taken: [SoundBlock] = []
        stream.flush { block in
            taken.append(block)
            return true
        }
        #expect(taken.map(\.start) == [1000, 3000])
        #expect(taken.first?.samples == constant(0, 2000))
        #expect(taken.last?.samples == constant(0.4, 1000))
        #expect(stream.end == 4000)
    }

    /// A writer that is busy takes one piece and then no more until later.
    @Test func aWriterThatTakesOnePieceAtATimeLosesNoSound() {
        var stream = SoundStream()
        var file: [Float] = []
        var isFree = false
        func take(_ block: SoundBlock) -> Bool {
            guard isFree else { return false }
            isFree = false
            file += block.samples
            return true
        }
        for index in 0 ..< 100 {
            isFree = true
            // Three blocks in a burst for every time the writer is free.
            stream.add(constant(0.5, 1024), at: index * 1024, take: take)
        }
        while stream.isWaiting {
            isFree = true
            stream.flush(take: take)
        }
        #expect(file == constant(0.5, 100 * 1024))
        #expect(stream.stats.lostSamples == 0)
    }

    @Test func aStreamThatIsRefusedForLongGivesUpTheOldest() {
        var stream = SoundStream()
        _ = add(constant(0.5, rate), at: 0, to: &stream)
        for second in 1 ..< 9 {
            stream.add(constant(0.5, rate), at: second * rate) { _ in false }
        }
        #expect(stream.stats.lostSamples == 3 * rate)
        var taken: [SoundBlock] = []
        stream.flush { block in
            taken.append(block)
            return true
        }
        // Silence stands where the three seconds were, so that the rest keeps its place.
        #expect(taken.first?.start == rate)
        #expect(taken.first?.samples.allSatisfy { $0 == 0 } == true)
        #expect(taken.last?.end == 9 * rate)
        #expect(stream.stats.summary.hasSuffix(", 3.00 s not written"))
    }

    @Test func whatStillWaitsWhenTheFileIsClosedIsLost() {
        var stream = SoundStream()
        stream.add(constant(0.5, rate), at: 0) { _ in false }
        stream.giveUp()
        #expect(!stream.isWaiting)
        #expect(stream.stats.lostSamples == rate)
        #expect(stream.stats.summary.hasSuffix(", 1.00 s not written"))
    }

    @Test func aLongHoleIsFilledInPiecesOfASecond() {
        var stream = SoundStream()
        _ = add(constant(0.5, 1000), at: 0, to: &stream)
        var end = 1000
        var longest = 0
        var holes = 0
        stream.add(constant(0.5, 1000), at: rate * 600) { block in
            holes += block.start == end ? 0 : 1
            longest = max(longest, block.samples.count)
            end = block.end
            return true
        }
        #expect(holes == 0)
        #expect(longest == SoundBlock.longest)
        #expect(end == rate * 600 + 1000)
        #expect(stream.stats.gaps == 1)
        #expect(stream.stats.missingSamples == rate * 600 - 1000)
    }

    @Test func aSideThatStoppedForGoodIsMissedUntilTheEnd() {
        var stream = SoundStream()
        _ = add(constant(0.5, 1000), at: 0, to: &stream)
        stream.miss(until: 1000 + 4800)
        #expect(stream.stats.gaps == 0)
        stream.miss(until: rate * 10)
        #expect(stream.stats.gaps == 1)
        #expect(stream.stats.missingSamples == rate * 10 - 1000)
    }

    @Test(arguments: [512, 940, 941, 1024, 4096])
    func aMicrophoneAtAnotherRateLosesNothing(frames: Int) {
        var stream = SoundStream()
        let source = constant(0.5, frames)
        let count = 120 * 44100 / frames
        var end = 0
        var holes = 0
        for index in 0 ..< count {
            let block = PCMSamples.block(source, rate: 44100, at: Double(index * frames) / 44100)
            stream.add(block.samples, at: block.start) { taken in
                holes += taken.start == end ? 0 : 1
                end = taken.end
                return true
            }
        }
        #expect(holes == 0)
        #expect(end == SoundBlock.position(at: Double(count * frames) / 44100))
        #expect(stream.stats.gaps == 0)
        #expect(stream.stats.skippedSamples == 0)
    }

    @Test func keepsTheBlocksOfASteadyMicrophoneTogether() {
        var stream = SoundStream()
        var end: Int?
        for index in 0 ..< 100 {
            // Timestamps that run a little fast against the samples.
            let blocks = add(constant(0.5, 1024), at: index * 1025, to: &stream)
            #expect(blocks.count == 1)
            if let end {
                #expect(blocks.first?.start == end)
            }
            end = blocks.first?.end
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
        let resampled = PCMSamples.block(samples, rate: 44100, at: 1)
        #expect(resampled.start == 48000)
        #expect(resampled.samples.count == 480)
        #expect(isClose(resampled.samples[240], samples[220], tolerance: 0.01))
        #expect(PCMSamples.block(samples, rate: 48000, at: 0).samples == samples)
    }

    /// 1024 frames at 44.1 kHz are 1114.56 samples: rounded one buffer at a time that would add up.
    @Test(arguments: [512, 940, 941, 1024, 4096])
    func buffersOfAnotherRateJoinWithoutGapOrOverlap(frames: Int) {
        let samples = constant(0.5, frames)
        var end = 0
        var holes = 0
        for index in 0 ..< 120 * 44100 / frames {
            let block = PCMSamples.block(samples, rate: 44100, at: Double(index * frames) / 44100)
            holes += block.start == end ? 0 : 1
            end = block.end
        }
        #expect(holes == 0)
    }
}
