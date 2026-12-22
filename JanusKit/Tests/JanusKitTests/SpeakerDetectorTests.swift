import Foundation
@testable import JanusKit
import Testing

/// Numbers that look like chance and are the same in every run.
private struct Dice {
    var state: UInt64

    mutating func roll(_ low: Double, _ high: Double) -> Double {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        value ^= value >> 31
        return low + (high - low) * Double(value % 1_000_000) / 1_000_000
    }
}

private struct Segment {
    var seconds: Double
    var voices: Set<CameraPosition> = []
}

private func front(_ seconds: Double) -> Segment {
    Segment(seconds: seconds, voices: [.front])
}

private func back(_ seconds: Double) -> Segment {
    Segment(seconds: seconds, voices: [.back])
}

private func both(_ seconds: Double) -> Segment {
    Segment(seconds: seconds, voices: [.front, .back])
}

private func pause(_ seconds: Double) -> Segment {
    Segment(seconds: seconds)
}

/// Two people and two microphones: each hears both, the voice it faces the other one away from by `crosstalk`.
private struct Room {
    var frontVoice = -20.0
    var backVoice = -28.0
    var crosstalk = -6.0
    var noise = -58.0
    /// Added to everything the front microphone delivers.
    var offset = 0.0
    var seed: UInt64 = 1

    func levels(_ segments: [Segment]) -> (front: [Double], back: [Double]) {
        var dice = Dice(state: seed)
        var front: [Double] = []
        var back: [Double] = []
        for segment in segments {
            for window in 0 ..< Int((segment.seconds / LoudnessMeter.window).rounded()) {
                var frontPower = power(noise + dice.roll(-2, 2))
                var backPower = power(noise + dice.roll(-2, 2))
                for voice in [CameraPosition.front, .back] where segment.voices.contains(voice) {
                    // A gap between words now and then, and syllables of different strength.
                    let syllable = window % 9 == 8 ? -40 : dice.roll(-8, 4)
                    let level = (voice == .front ? frontVoice : backVoice) + syllable
                    let own = power(level + dice.roll(-1, 1))
                    let other = power(level + crosstalk + dice.roll(-1, 1))
                    frontPower += voice == .front ? own : other
                    backPower += voice == .back ? own : other
                }
                front.append(10 * log10(frontPower) + offset)
                back.append(10 * log10(backPower))
            }
        }
        return (front, back)
    }

    private func power(_ level: Double) -> Double {
        pow(10, level / 10)
    }

    func analysis(_ segments: [Segment], pace: CutPace = .normal) -> SpeakerAnalysis {
        let levels = levels(segments)
        let duration = segments.map(\.seconds).reduce(0, +)
        return SpeakerDetector.analyze(front: levels.front, back: levels.back, duration: duration, pace: pace)
    }

    func cuts(_ segments: [Segment], pace: CutPace = .normal) -> [AutoCut] {
        analysis(segments, pace: pace).cuts
    }
}

/// Front, back, front, back with short pauses: the new voice starts at 4.5, 7.9 and 13.4 seconds.
private let conversation = [front(4), pause(0.5), back(3), pause(0.4), front(5), pause(0.5), back(4)]

private func expect(
    _ cuts: [AutoCut],
    _ expected: [(Double, CameraPosition)],
    sourceLocation: SourceLocation = #_sourceLocation
) {
    #expect(cuts.map(\.large) == expected.map(\.1), "\(cuts)", sourceLocation: sourceLocation)
    guard cuts.count == expected.count else { return }
    for (cut, wanted) in zip(cuts, expected) {
        #expect(abs(cut.time - wanted.0) < 0.2, "\(cut.time) for \(wanted.0)", sourceLocation: sourceLocation)
    }
}

/// The cut 0.2 seconds before each new voice.
private let conversationCuts: [(Double, CameraPosition)] = [(0, .front), (4.3, .back), (7.7, .front), (13.2, .back)]

struct SpeakerDetectorTests {
    @Test(arguments: CutPace.allCases)
    func alternatingVoicesAreCut(pace: CutPace) {
        let cuts = Room().cuts(conversation, pace: pace)
        if pace == .calm {
            // Six seconds a shot: the voice that starts within them has its picture from then on.
            #expect(cuts.map(\.large) == [.front, .back, .front] || cuts.map(\.large) == [.front, .back])
            #expect(cuts.dropFirst().first.map { $0.time >= 6 } ?? true)
        } else {
            expect(cuts, conversationCuts)
        }
    }

    @Test func theCutComesShortlyBeforeTheFirstWordAndTheFirstPictureIsTheFirstVoice() throws {
        let cuts = Room().cuts([pause(2), back(4), pause(0.5), front(4)])
        expect(cuts, [(0, .back), (6.3, .front)])
        #expect(try #require(cuts.first).time == 0)
    }

    @Test(arguments: [-12.0, -3, 8, 25])
    func aLouderMicrophoneChangesNothing(offset: Double) {
        let cuts = Room(offset: offset).cuts(conversation)
        #expect(cuts == Room().cuts(conversation))
    }

    @Test(arguments: [(-12.0, -34.0), (-30.0, -20.0), (-24.0, -24.0)])
    func otherLoudnessesOfTheVoicesFindTheSameTurns(frontVoice: Double, backVoice: Double) {
        expect(Room(frontVoice: frontVoice, backVoice: backVoice).cuts(conversation), conversationCuts)
    }

    @Test(arguments: [UInt64(2), 3, 4, 5])
    func noiseDoesNotMoveTheCuts(seed: UInt64) {
        expect(Room(noise: -46, seed: seed).cuts(conversation), conversationCuts)
    }

    @Test func weaklySeparatedMicrophonesStillTellTheVoicesApart() {
        expect(Room(crosstalk: -3).cuts(conversation), conversationCuts)
    }

    @Test func oneVoiceAloneIsNotCut() {
        for voice in [front, back] {
            let analysis = Room().analysis([voice(8), pause(2), voice(5), pause(1), voice(20)])
            #expect(analysis.cuts.isEmpty, "\(analysis.summary)")
        }
    }

    @Test func oneVoiceInNoiseIsNotCut() {
        for seed in 1 ... 8 {
            let room = Room(noise: -40, seed: UInt64(seed))
            #expect(room.cuts([front(3), pause(1), front(30)], pace: .lively).isEmpty)
        }
    }

    /// Holes in a track are filled with zeros: they must not pass for the noise of the room.
    @Test func digitalSilenceDoesNotPullTheNoiseFloorDown() {
        for seed in 1 ... 20 {
            let room = Room(noise: -40, seed: UInt64(seed))
            var levels = room.levels([front(3), pause(1), front(30)])
            for index in levels.front.indices where index % 25 < 3 {
                levels.front[index] = LoudnessMeter.silence
                levels.back[index] = LoudnessMeter.silence
            }
            let analysis = SpeakerDetector.analyze(front: levels.front, back: levels.back, duration: 34, pace: .lively)
            #expect(analysis.cuts.isEmpty, "seed \(seed): \(analysis.summary)")
            #expect((analysis.front?.floor ?? -100) > -50, "seed \(seed): \(analysis.summary)")
        }
    }

    @Test func aLongMonologueStaysWithItsPicture() {
        expect(Room().cuts([back(3), pause(0.5), front(90)], pace: .lively), [(0, .back), (3.3, .front)])
    }

    @Test(arguments: CutPace.allCases)
    func aShortAgreementDoesNotCut(pace: CutPace) {
        let turns = [back(3), pause(0.4), front(8), back(0.4), front(6), pause(0.3), back(0.4), pause(0.3), front(5)]
        let cuts = Room().cuts([pause(0)] + turns, pace: pace)
        #expect(cuts.count <= 2, "\(cuts)")
        if pace != .calm {
            expect(cuts, [(0, .back), (3.2, .front)])
        }
    }

    @Test func theFirstWordOfAVoiceBeforeItsSentenceIsItsStart() {
        // "So," a breath, and then the sentence.
        let cuts = Room().cuts([front(5), pause(0.4), back(0.5), pause(0.6), back(4)])
        expect(cuts, [(0, .front), (5.2, .back)])
    }

    @Test(arguments: CutPace.allCases)
    func bothAtOnceKeepThePicture(pace: CutPace) {
        // Both as loud at their own microphone.
        let room = Room(frontVoice: -22, backVoice: -22)
        #expect(room.cuts([front(8), both(5), front(8)], pace: pace).isEmpty)
        let cuts = room.cuts([front(8), both(3), back(8)], pace: pace)
        expect(cuts, [(0, .front), (10.8, .back)])
    }

    @Test func laughterOfBothDoesNotCut() {
        let room = Room(frontVoice: -22, backVoice: -22)
        var segments = [front(5), pause(0.5), back(5)]
        for _ in 0 ..< 8 {
            segments += [both(0.3), pause(0.15)]
        }
        segments += [back(4)]
        expect(room.cuts(segments, pace: .lively), [(0, .front), (5.3, .back)])
    }

    @Test func musicOnBothSidesIsNotCut() {
        var dice = Dice(state: 9)
        var frontLevels: [Double] = []
        var backLevels: [Double] = []
        for window in 0 ..< 2400 {
            let music = -24 + 8 * sin(Double(window) / 7) + dice.roll(-4, 4)
            frontLevels.append(music + dice.roll(-1.5, 1.5))
            backLevels.append(music - 2 + dice.roll(-1.5, 1.5))
        }
        for pace in CutPace.allCases {
            #expect(SpeakerDetector.analyze(front: frontLevels, back: backLevels, duration: 120, pace: pace)
                .cuts.isEmpty)
        }
    }

    @Test func silenceIsNotCut() {
        let analysis = Room().analysis([pause(60)], pace: .lively)
        #expect(analysis.cuts.isEmpty)
        #expect(analysis.separation == nil)
    }

    @Test func silenceKeepsThePicture() {
        expect(Room().cuts([front(4), pause(20), front(4), pause(10), back(4)]), [(0, .front), (37.8, .back)])
    }

    @Test func thePacesDifferClearly() {
        var segments: [Segment] = []
        for _ in 0 ..< 4 {
            segments += [front(8), pause(0.3), back(0.9), pause(0.3), front(2), pause(0.3), back(1.6), pause(0.3)]
            segments += [front(5), pause(0.3), back(7), pause(0.3)]
        }
        let counts = CutPace.allCases.map { pace in
            let cuts = Room().cuts(segments, pace: pace)
            for (earlier, later) in zip(cuts, cuts.dropFirst()) {
                #expect(later.time - earlier.time >= pace.shortestShot - 0.001, "\(pace)")
                #expect(later.large != earlier.large)
            }
            return cuts.count
        }
        #expect(counts[0] < counts[1])
        #expect(counts[1] < counts[2])
    }

    @Test func noCutInTheLastSecondAndNoneBeforeTheStart() {
        #expect(Room().cuts([front(10), pause(0.3), back(0.75)], pace: .lively).isEmpty)
        #expect(Room().cuts([front(10), pause(0.3), back(1.2)], pace: .lively).count == 2)
        let early = Room().cuts([back(2), front(6)], pace: .lively)
        #expect(early.first?.time == 0)
        #expect(early.allSatisfy { $0.time >= 0 })
    }

    @Test func nothingComesOfNoSound() {
        let cases: [([Double], [Double])] = [
            ([], []),
            (Array(repeating: .nan, count: 400), Array(repeating: .nan, count: 400)),
            (Array(repeating: -20, count: 400), Array(repeating: -26, count: 400)),
            (Array(repeating: LoudnessMeter.silence, count: 400), Array(repeating: LoudnessMeter.silence, count: 400)),
            ([-20, -60, -21], [-26, -61, -27]),
            (Array(repeating: .infinity, count: 400), Array(repeating: -.infinity, count: 400)),
        ]
        for (frontLevels, backLevels) in cases {
            let analysis = SpeakerDetector.analyze(front: frontLevels, back: backLevels, duration: 20, pace: .lively)
            #expect(analysis.cuts.isEmpty)
        }
    }

    @Test func aSoundThatStartsLateOrEndsEarlyOnOneSideStillWorks() {
        var levels = Room().levels(conversation)
        for index in 0 ..< 40 {
            levels.front[index] = .nan
        }
        levels.back.removeLast(30)
        let cuts = SpeakerDetector.analyze(front: levels.front, back: levels.back, duration: 17.4, pace: .normal).cuts
        #expect(cuts.map(\.large) == [.front, .back, .front, .back])
    }

    @Test func theSameLevelsGiveTheSameCuts() {
        let room = Room(noise: -44)
        #expect(room.analysis(conversation) == room.analysis(conversation))
    }

    @Test func anHourIsNoTrouble() {
        var segments: [Segment] = []
        for _ in 0 ..< 225 {
            segments += [front(5), pause(0.5), back(10), pause(0.5)]
        }
        let cuts = Room().cuts(segments, pace: .lively)
        #expect(cuts.count == 450)
        #expect(cuts.last.map { $0.time > 3580 } == true)
    }

    /// Why nothing was cut has to be in the log.
    @Test func whatIsNotEnoughForTwoVoicesIsStillMeasured() throws {
        let analysis = Room().analysis([front(8), pause(2), front(20)])
        #expect(analysis.cuts.isEmpty)
        let separation = try #require(analysis.separation)
        let dip = try #require(analysis.dip)
        #expect(separation < SpeakerDetector.minimumSeparation || dip > SpeakerDetector.deepestDip)
        #expect(analysis.summary.contains("dB apart, dip"), "\(analysis.summary)")
        #expect(Room().analysis([pause(30)]).summary.contains("too little speech"))
    }

    @Test func theSummaryHasNumbersAndNoSound() {
        let summary = Room().analysis(conversation).summary
        #expect(summary.contains("front floor"))
        #expect(summary.contains("3 cuts"))
        #expect(summary.contains("dB apart"))
    }
}

struct LoudnessMeterTests {
    private func tone(_ frequency: Double, amplitude: Float = 0.5, samples: Int = 48000) -> [Float] {
        let step = 2 * Double.pi * frequency / SoundBlock.sampleRate
        return (0 ..< samples).map { amplitude * Float(sin(Double($0) * step)) }
    }

    private func levels(_ samples: [Float], at position: Int = 0, duration: Double = 1) -> [Double] {
        var meter = LoudnessMeter(duration: duration)
        // In the small pieces a reader hands out.
        var start = 0
        while start < samples.count {
            let end = min(start + 1024, samples.count)
            meter.add(Array(samples[start ..< end]), at: position + start)
            start = end
        }
        return meter.levels
    }

    @Test func aToneHasItsRootMeanSquare() {
        let result = levels(tone(1000))
        #expect(result.count == 20)
        for level in result.dropFirst() {
            #expect(abs(level - 20 * log10(0.5 / 2.0.squareRoot())) < 0.2)
        }
    }

    @Test func aRumbleCountsForLittle() {
        let rumble = levels(tone(20))
        let voice = levels(tone(300))
        #expect(rumble[10] < voice[10] - 12)
    }

    @Test func whatIsNotThereHasNoLevel() {
        let result = levels(tone(1000, samples: 24000), at: 12000)
        #expect(!result[0 ..< 5].contains { !$0.isNaN })
        #expect(!result[5 ..< 15].contains { !$0.isFinite })
        #expect(!result[15...].contains { !$0.isNaN })
    }

    @Test func soundOutsideTheRecordingIsLeftOut() {
        let result = levels(tone(1000, samples: 96000), at: -12000)
        #expect(result.count == 20)
        #expect(!result.contains { !$0.isFinite })
    }

    @Test func zerosAreSilence() {
        let result = levels([Float](repeating: 0, count: 48000))
        #expect(result.allSatisfy { $0 == LoudnessMeter.silence })
    }

    @Test func aBrokenSampleDoesNotSpoilTheRest() {
        var samples = tone(1000)
        samples[100] = .nan
        samples[200] = .infinity
        #expect(!levels(samples).contains { !$0.isFinite })
    }

    @Test func noLengthHasNoWindows() {
        for duration in [0, -1, .nan, .infinity] {
            #expect(levels(tone(1000, samples: 100), duration: duration).isEmpty)
        }
    }
}
