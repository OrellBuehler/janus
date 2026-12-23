import Foundation
@testable import JanusKit
import Testing

private func format(_ index: Int) -> FormatDescriptor {
    FormatDescriptor(
        index: index,
        width: 1920,
        height: 1080,
        minFrameRate: 1,
        maxFrameRate: 60,
        depth: .eight,
        supportsHLG: false,
        isMultiCamSupported: true
    )
}

private func candidate(back: Int?, front: Int?) -> Candidate {
    let pair = FormatPair(back: back.map(format), front: front.map(format), frameRate: 30, range: .sdr)
    return Candidate(rung: Rung(.hd1080, 30), pair: pair)
}

/// Format 9 has no standard mode, every other one has it.
private func supports(_: CameraPosition, _ format: FormatDescriptor) -> Bool {
    format.index != 9
}

struct StabilizationPolicyTests {
    @Test func eachCameraIsDecidedByItsOwnFormat() {
        func cameras(_ candidate: Candidate, wanted: Bool = true) -> Set<CameraPosition> {
            StabilizationPolicy.cameras(wanted: wanted, pair: candidate.pair, supports: supports)
        }
        #expect(cameras(candidate(back: 1, front: 2)) == [.back, .front])
        #expect(cameras(candidate(back: 1, front: 9)) == [.back])
        #expect(cameras(candidate(back: 9, front: 9)).isEmpty)
        #expect(cameras(candidate(back: nil, front: 2)) == [.front])
        #expect(cameras(candidate(back: 1, front: 2), wanted: false).isEmpty)
    }

    @Test func aFormatIsTriedWithoutItAfterWithIt() {
        #expect(StabilizationPolicy.attempts([.back]) == [[.back], []])
        #expect(StabilizationPolicy.attempts([]) == [[]])
    }

    @Test func aPreviewHasToStabilizeWhatTheRecordingDoes() {
        let candidates = [candidate(back: 1, front: 9), candidate(back: 1, front: 2)]
        func previews(_ cameras: Set<CameraPosition>) -> [Candidate] {
            StabilizationPolicy.previews(candidates, stabilizing: cameras, supports: supports)
        }
        #expect(previews([.back, .front]) == [candidates[1]])
        #expect(previews([.back]) == candidates)
        #expect(previews([]) == candidates)
    }
}

struct UnpairableCamerasTests {
    private func included(
        _ cameras: UnpairableCameras,
        _ second: SecondSource = .front,
        camera: BackCamera = .wide
    ) -> [Bool] {
        [24, 30, 60].map { cameras.includes(second, camera: camera, at: $0) }
    }

    @Test func whatFailsAtAHighRateMayStillWorkAtALowerOne() {
        var cameras = UnpairableCameras()
        #expect(included(cameras) == [false, false, false])
        let isNew = cameras.insert(.front, camera: .wide, at: 60)
        #expect(isNew)
        #expect(included(cameras) == [false, false, true])
        #expect(included(cameras, .telephoto) == [false, false, false])
    }

    @Test func whatWasFoundForOneLensSaysNothingAboutAnother() throws {
        var cameras = UnpairableCameras()
        let wide = cameras.insert(.front, camera: .wide, at: 30)
        #expect(wide)
        #expect(included(cameras, camera: BackCamera(.telephoto)) == [false, false, false])
        let telephoto = cameras.insert(.front, camera: BackCamera(.telephoto), at: 60)
        #expect(telephoto)
        #expect(included(cameras) == [false, true, true])
        #expect(included(cameras, camera: BackCamera(.telephoto)) == [false, false, true])
        let stored = try JSONEncoder().encode(cameras)
        #expect(try JSONDecoder().decode(UnpairableCameras.self, from: stored) == cameras)
    }

    @Test func whatFailsAtALowRateFailsAtEveryHigherOne() {
        var cameras = UnpairableCameras()
        let first = cameras.insert(.front, camera: .wide, at: 30)
        let higher = cameras.insert(.front, camera: .wide, at: 60)
        #expect(first)
        #expect(!higher)
        #expect(included(cameras) == [false, true, true])
        let lower = cameras.insert(.front, camera: .wide, at: 24)
        #expect(lower)
        #expect(included(cameras) == [true, true, true])
    }

    @Test func aVirtualCameraIsJudgedForItself() throws {
        var cameras = UnpairableCameras()
        let virtual = BackCamera(virtual: [.ultraWide, .wide])
        let isNew = cameras.insert(.front, camera: virtual, at: 30)
        #expect(isNew)
        #expect(included(cameras, camera: virtual) == [false, true, true])
        #expect(included(cameras) == [false, false, false])
        #expect(included(cameras, camera: BackCamera(.ultraWide)) == [false, false, false])
        let stored = try JSONEncoder().encode(cameras)
        #expect(try JSONDecoder().decode(UnpairableCameras.self, from: stored) == cameras)
    }
}

struct StabilizedFormatKeyTests {
    private func key(_ stabilizing: Set<CameraPosition>) -> FormatKey {
        FormatKey(
            mode: .dual,
            singleCamera: .back,
            second: .front,
            photoPixelLimit: nil,
            candidate: candidate(back: 1, front: 2),
            stabilizing: stabilizing
        )
    }

    @Test func aStabilizedFormatIsAnotherFormat() throws {
        var known = KnownFormats()
        known[key([])] = FormatVerdict(usable: true)
        #expect(known[key([.back])] == nil)
        known[key([.back])] = FormatVerdict(usable: true, stabilized: [])
        #expect(known[key([])]?.stabilized == nil)
        #expect(try JSONDecoder().decode(KnownFormats.self, from: JSONEncoder().encode(known)) == known)
    }

    @Test func formatsStoredWithoutItStayKnown() throws {
        let stored = try JSONEncoder().encode(key([]))
        let text = String(decoding: stored, as: UTF8.self)
        #expect(!text.contains("stabilizing"))
        #expect(try JSONDecoder().decode(FormatKey.self, from: stored) == key([]))
    }
}

struct StopDrainTests {
    @Test func itEndsOnceEveryCameraHasDeliveredALaterFrame() {
        var drain = StopDrain(stop: 10, cameras: [.back, .front])
        #expect(drain.includes(9.9))
        #expect(drain.includes(10))
        #expect(!drain.includes(10.01))
        let frames: [(CameraPosition, Double)] = [(.back, 9.9), (.back, 10.02), (.front, 10), (.front, 10.03)]
        let done = frames.map { drain.add($0.0, at: $0.1) }
        #expect(done == [false, false, false, true])
    }

    @Test func aCameraThatIsNotRecordedDoesNotCount() {
        var drain = StopDrain(stop: 1, cameras: [.back])
        let done = [drain.add(.front, at: 2), drain.add(.back, at: 2)]
        #expect(done == [false, true])
    }
}

struct FramePairingTests {
    private struct Pairing {
        var pairing: FramePairing<String>

        init(capacity: Int = 8) {
            pairing = FramePairing(tolerance: 0.5, capacity: capacity)
        }

        /// The pairs a frame completes, as "main+other".
        mutating func add(_ frame: String, at time: Double) -> [String] {
            pairing.add(frame, isMain: frame.hasPrefix("b"), at: time).map { "\($0.main)+\($0.other ?? "-")" }
        }
    }

    @Test func framesThatArriveTogetherPairAtOnce() {
        var pairing = Pairing()
        let pairs = [("b1", 1.0), ("f1", 1.01), ("b2", 2), ("f2", 1.99)].map { pairing.add($0.0, at: $0.1) }
        #expect(pairs == [[], ["b1+f1"], [], ["b2+f2"]])
    }

    @Test func theEarlierCameraWaitsForTheLaterOne() {
        var front = Pairing()
        let early = [("f1", 1.0), ("f2", 2), ("f3", 3), ("b1", 1), ("b2", 2)].map { front.add($0.0, at: $0.1) }
        #expect(early == [[], [], [], ["b1+f1"], ["b2+f2"]])

        var back = Pairing()
        let late = [("b1", 1.0), ("b2", 2), ("b3", 3), ("f1", 1), ("f2", 2)].map { back.add($0.0, at: $0.1) }
        #expect(late == [[], [], [], ["b1+f1"], ["b2+f2"]])
    }

    @Test func aMissingFrameIsMadeUpWithTheClosestOne() {
        var pairing = Pairing()
        // The frame of the other camera at 2 was dropped.
        let pairs = [("b1", 1.0), ("f1", 1), ("b2", 2), ("f3", 2.9)].map { pairing.add($0.0, at: $0.1) }
        #expect(pairs == [[], ["b1+f1"], [], ["b2+f3"]])
    }

    @Test func aCameraThatStopsHoldsBackNoMoreThanTheCapacity() {
        var pairing = Pairing(capacity: 3)
        let pairs = (1 ... 5).map { pairing.add("b\($0)", at: Double($0)) }
        #expect(pairs == [[], [], [], ["b1+-"], ["b2+-"]])
    }

    @Test func theOtherCameraIsNotKeptBeyondTheCapacityEither() {
        var pairing = Pairing(capacity: 2)
        for time in 1 ... 5 {
            _ = pairing.add("f\(time)", at: Double(time))
        }
        let pairs = pairing.add("b1", at: 1)
        #expect(pairs == ["b1+f4"])
    }

    @Test func aPartnerThatIsMissingIsTold() {
        var pairing = FramePairing<Int>(tolerance: 0.5)
        var apart: [Bool] = []
        for (frame, isMain, time) in [(1, true, 1.0), (2, false, 1.4), (3, true, 3), (4, false, 3.9)] {
            apart += pairing.add(frame, isMain: isMain, at: time).map(\.isApart)
        }
        #expect(apart == [false, true])
    }

    /// The pairs out of step over 60 frames with one camera `delay` frames late.
    private func apart(delay: Int, mainIsLate: Bool) -> Int {
        var pairing = FramePairing<Int>(tolerance: 0.5)
        var count = 0
        for tick in 0 ..< 60 {
            for isMain in [true, false] {
                let captured = isMain == mainIsLate ? tick - delay : tick
                guard captured >= 0 else { continue }
                let pairs = pairing.add(captured, isMain: isMain, at: Double(captured))
                count += pairs.filter(\.isApart).count
            }
        }
        return count
    }

    @Test(arguments: [true, false]) func aDelayBeyondTheCapacityLosesThePartners(mainIsLate: Bool) {
        let pairing = FramePairing<Int>(tolerance: 0.5)
        #expect(pairing.bridges(6))
        #expect(!pairing.bridges(7))
        #expect(apart(delay: 6, mainIsLate: mainIsLate) == 0)
        #expect(apart(delay: 12, mainIsLate: mainIsLate) > 30)
    }
}

struct ArrivalDelaysTests {
    /// Both cameras capture every `interval`; the back one arrives `late` seconds after the front one.
    private func delays(late: Double, interval: Double = 1.0 / 30, frames: Int = 10) -> ArrivalDelays {
        var delays = ArrivalDelays(window: 10)
        for frame in 0 ..< frames {
            let captured = Double(frame) * interval
            delays.add(.back, captured: captured, arrived: captured + 0.01 + late)
            delays.add(.front, captured: captured, arrived: captured + 0.01)
        }
        return delays
    }

    private func frames(_ delays: ArrivalDelays, recording: Int = 30) -> Int? {
        delays.framesApart(running: 30, recording: recording)
    }

    @Test func theyAreCountedInFramesOfTheRecordingFormat() {
        #expect(frames(delays(late: 0)) == 0)
        #expect(frames(delays(late: 0.4)) == 12)
        #expect(frames(delays(late: -0.4)) == 12)
        // A preview at 30 frames judges a recording at 60 by the same time.
        #expect(frames(delays(late: 0.14)) == 4)
        #expect(frames(delays(late: 0.14), recording: 60) == 8)
    }

    @Test func aSourceThatDeliversSlowerThanItsFormatHoldsBackFewer() {
        #expect(frames(delays(late: 0.4, interval: 0.1)) == 4)
        #expect(frames(delays(late: 0.4, interval: 0.1), recording: 60) == 8)
    }

    @Test func nothingIsSaidBeforeEnoughFramesCame() {
        #expect(frames(delays(late: 0.4, frames: 9)) == nil)
        #expect(ArrivalDelays().delay(of: .back) == nil)
    }

    @Test func aFewLateFramesDoNotCount() throws {
        var delays = delays(late: 0)
        for frame in 10 ..< 14 {
            let captured = Double(frame) / 30
            delays.add(.back, captured: captured, arrived: captured + 0.5)
        }
        #expect(try abs(#require(delays.delay(of: .back)) - 0.01) < 0.001)
        #expect(frames(delays) == 0)
    }
}
