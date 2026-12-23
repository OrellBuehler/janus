import Foundation
@testable import JanusKit
import Testing

struct KnownFormatsTests {
    private func candidate(_ rung: Rung) -> Candidate {
        Candidate(rung: rung, pair: FormatPair(back: nil, front: nil, frameRate: rung.frameRate, range: .sdr))
    }

    private func key(
        _ candidate: Candidate,
        limit: Int? = nil,
        second: SecondSource = .front,
        stabilizing: Set<CameraPosition> = []
    ) -> FormatKey {
        FormatKey(
            mode: .dual,
            singleCamera: .back,
            second: second,
            photoPixelLimit: limit,
            candidate: candidate,
            stabilizing: stabilizing
        )
    }

    @Test func picksTheFirstUsableAndSkipsTheRefused() {
        let plan = [Rung(.uhd4k, 60), Rung(.uhd4k, 30), Rung(.hd1080, 30)].map(candidate)
        let verdict = FormatVerdict(usable: true, hardwareCost: 0.9, photoOutputs: true, photoPixelLimit: 5)
        var known = KnownFormats()
        #expect(known.pick(from: plan) { key($0) } == .unknown)
        known[key(plan[1])] = verdict
        #expect(known.pick(from: plan) { key($0) } == .unknown)
        known[key(plan[0])] = .rejected
        #expect(known.pick(from: plan) { key($0) } == .known(plan[1], verdict))
        #expect(known.pick(from: [plan[0]]) { key($0) } == .none)
        #expect(known.pick(from: []) { key($0) } == .none)
    }

    @Test func aPreviewIsLookedUpWithTheCamerasTheRecordingFormatTook() {
        let plan = [Rung(.hd1080, 30), Rung(.hd720, 30)].map(candidate)
        let without = FormatVerdict(usable: true, stabilized: [])
        let with = FormatVerdict(usable: true, stabilized: [.back])
        var known = KnownFormats()
        func preview(_ plan: [Candidate], stabilizing: Set<CameraPosition>) -> KnownFormats.Pick {
            known.preview(from: plan, stabilizing: stabilizing) { key($0, stabilizing: $1) }
        }
        // The front camera refused, so the preview was tried with the back one only: its key names that one.
        known[key(plan[0], stabilizing: [.back])] = without
        #expect(preview(plan, stabilizing: [.back]) == .unknown)
        known[key(plan[1], stabilizing: [.back])] = with
        #expect(preview(plan, stabilizing: [.back]) == .known(plan[1], with))
        #expect(preview([plan[0]], stabilizing: [.back]) == .none)
        #expect(preview(plan, stabilizing: [.back, .front]) == .unknown)
        known[key(plan[0])] = FormatVerdict(usable: true)
        #expect(preview(plan, stabilizing: []) == .known(plan[0], FormatVerdict(usable: true)))
    }

    @Test func anotherPhotoSizeOrSecondCameraIsNotKnown() {
        let plan = [candidate(Rung(.uhd4k, 30))]
        var known = KnownFormats()
        known[key(plan[0])] = FormatVerdict(usable: true)
        #expect(known.pick(from: plan) { key($0, limit: 9) } == .unknown)
        #expect(known.pick(from: plan) { key($0, second: .telephoto) } == .unknown)
    }

    @Test func anotherLensIsNotKnownAndOldCachesAreOfTheWideOne() throws {
        let format = candidate(Rung(.uhd4k, 30))
        func lensKey(_ lens: Lens, mode: CaptureMode = .dual, camera: CameraPosition = .back) -> FormatKey {
            FormatKey(
                mode: mode,
                singleCamera: camera,
                second: .front,
                photoPixelLimit: nil,
                candidate: format,
                camera: BackCamera(lens)
            )
        }
        #expect(lensKey(.wide) == key(format))
        #expect(lensKey(.ultraWide) != key(format))
        #expect(lensKey(.telephoto) != lensKey(.ultraWide))
        #expect(lensKey(.ultraWide, mode: .single, camera: .front) == lensKey(.wide, mode: .single, camera: .front))
        var virtual = key(format)
        virtual.virtual = [.ultraWide, .wide]
        let dualWide = FormatKey(
            mode: .dual,
            singleCamera: .back,
            second: .front,
            photoPixelLimit: nil,
            candidate: format,
            camera: BackCamera(virtual: [.ultraWide, .wide])
        )
        #expect(dualWide == virtual)
        #expect(dualWide != key(format))
        let stored = try #require(String(data: JSONEncoder().encode(lensKey(.wide)), encoding: .utf8))
        #expect(!stored.contains("virtual"))
        #expect(!stored.contains("lens"))
        #expect(try JSONDecoder().decode(FormatKey.self, from: Data(stored.utf8)) == key(format))
    }

    @Test func roundTripsThroughJSON() throws {
        var known = KnownFormats()
        known[key(candidate(Rung(.uhd4k, 30)))] = FormatVerdict(usable: true, hardwareCost: 0.5, photoOutputs: true)
        known[key(candidate(Rung(.uhd4k, 60)))] = .rejected
        #expect(try JSONDecoder().decode(KnownFormats.self, from: JSONEncoder().encode(known)) == known)
    }
}

struct RestartBudgetTests {
    @Test func quickFailuresUseItUp() {
        var budget = RestartBudget()
        let taken = [0.0, 1, 2, 3, 4].map { budget.take(at: $0) }
        #expect(taken == [true, true, true, false, false])
    }

    @Test func aQuietTimeRefillsIt() {
        var budget = RestartBudget()
        for time in [0.0, 1, 2, 3] {
            _ = budget.take(at: time)
        }
        let tooSoon = budget.take(at: 32)
        let afterQuiet = budget.take(at: 62)
        #expect(!tooSoon)
        #expect(afterQuiet)
    }
}
