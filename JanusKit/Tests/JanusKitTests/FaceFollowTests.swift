import Foundation
@testable import JanusKit
import Testing

private func face(_ x: Double, _ y: Double, size: Double = 0.2) -> LayoutRect {
    LayoutRect(x: x, y: y, width: size, height: size)
}

/// The samples of a face that stays at `face` from `start` to `end`.
private func samples(_ face: LayoutRect?, from start: Double, to end: Double, rate: Double = 5) -> [FaceSample] {
    stride(from: 0, through: Int(((end - start) * rate).rounded()), by: 1).map { index in
        FaceSample(time: start + Double(index) / rate, face: face)
    }
}

private func motion(_ samples: [FaceSample]) -> FaceMotion {
    var motion = FaceMotion()
    for sample in samples {
        motion.add(sample)
    }
    return motion
}

private func followingLayout() -> LayoutState {
    var layout = LayoutState.preset(.pip, canvasAspect: portraitAspect)
    layout.setFollowsFace(true)
    return layout
}

struct FaceSelectorTests {
    @Test func startsWithTheLargestFace() {
        var selector = FaceSelector()
        let large = face(0.5, 0.5, size: 0.3)
        #expect(selector.select([face(0.1, 0.1), large], at: 0) == large)
    }

    @Test func staysWithItsFaceAgainstASlightlyLargerOne() {
        var selector = FaceSelector()
        _ = selector.select([face(0.1, 0.1)], at: 0)
        let moved = face(0.15, 0.1)
        #expect(selector.select([moved, face(0.6, 0.6, size: 0.22)], at: 0.2) == moved)
    }

    @Test func takesAClearlyLargerFace() {
        var selector = FaceSelector()
        _ = selector.select([face(0.1, 0.1)], at: 0)
        let larger = face(0.6, 0.6, size: 0.3)
        #expect(selector.select([face(0.1, 0.1), larger], at: 0.2) == larger)
        #expect(selector.select([face(0.1, 0.1), larger], at: 0.4) == larger)
    }

    @Test func waitsForItsFaceBeforeTakingAnother() {
        var selector = FaceSelector()
        _ = selector.select([face(0.1, 0.1)], at: 0)
        let other = face(0.6, 0.6)
        #expect(selector.select([other], at: 0.2) == nil)
        #expect(selector.select([other], at: 0.8) == nil)
        #expect(selector.select([other], at: 1) == other)
    }

    @Test func comesBackToTheSameFaceAfterAShortLoss() {
        var selector = FaceSelector()
        _ = selector.select([face(0.1, 0.1)], at: 0)
        #expect(selector.select([], at: 0.2) == nil)
        let again = face(0.12, 0.1)
        #expect(selector.select([again, face(0.6, 0.6)], at: 0.6) == again)
    }

    @Test func staysWithASmallFaceThatMoves() {
        var selector = FaceSelector()
        var found = 0
        // Far from the phone, 6 % of the width, to and fro at 0.35 widths per second.
        for step in 0 ... 50 {
            let time = Double(step) * 0.2
            let way = (time * 0.35).truncatingRemainder(dividingBy: 1.6)
            let small = face(way < 0.8 ? 0.05 + way : 1.65 - way, 0.3, size: 0.06)
            if selector.select([small], at: time) == small {
                found += 1
            }
        }
        #expect(found == 51)
    }

    @Test func doesNotTakeTheNeighbourOfAFaceThatIsMissed() {
        var selector = FaceSelector()
        let left = face(0.3, 0.3, size: 0.11)
        let right = face(0.42, 0.3, size: 0.1)
        #expect(selector.select([left, right], at: 0) == left)
        #expect(selector.select([right], at: 0.2) == nil)
        #expect(selector.select([face(0.41, 0.3, size: 0.1)], at: 0.4) == nil)
        #expect(selector.select([face(0.39, 0.3, size: 0.1)], at: 0.6) == nil)
        #expect(selector.select([right, left], at: 0.8) == left)
        #expect(selector.select([right], at: 1) == nil)
        #expect(selector.select([right], at: 1.8) == right)
    }

    @Test func staysWithItsFaceWhereTheOtherOneWas() {
        var selector = FaceSelector()
        _ = selector.select([face(0.3, 0.3, size: 0.11), face(0.45, 0.3, size: 0.1)], at: 0)
        // The other one leaves and the followed one goes to its place, at 0.4 widths per second.
        for step in 1 ... 8 {
            let time = Double(step) * 0.2
            let moved = face(min(0.3 + time * 0.4, 0.45), 0.3, size: 0.11)
            #expect(selector.select([moved], at: time) == moved, "at \(time)")
        }
    }

    @Test func keepsItsFaceWhileTwoMoveTogether() {
        var selector = FaceSelector()
        for step in 0 ... 10 {
            let x = 0.05 + Double(step) * 0.07
            let followed = face(x, 0.3, size: 0.11)
            let neighbour = face(x + 0.12, 0.3, size: 0.1)
            #expect(selector.select([neighbour, followed], at: Double(step) * 0.2) == followed)
        }
    }
}

struct FaceMotionTests {
    private let left = face(0.1, 0.2)
    private let right = face(0.6, 0.2)

    @Test func hasNoAimBeforeTheFirstFace() {
        #expect(motion([]).aim(at: 1) == nil)
        #expect(motion(samples(nil, from: 0, to: 1)).aim(at: 1) == nil)
    }

    @Test func goesSmoothlyFromTheOwnSectionToTheFirstFace() throws {
        let moved = motion([FaceSample(time: 10, face: left)])
        let start = try #require(moved.aim(at: 10))
        #expect(start.weight == 0)
        #expect(isClose(start.point.x, 0.2))
        #expect(isClose(start.point.y, 0.28))
        var last = 0.0
        for step in 1 ... 20 {
            let weight = try #require(moved.aim(at: 10 + Double(step) * 0.1)).weight
            #expect(weight > last && weight <= 1)
            last = weight
        }
        #expect(last > 0.95)
    }

    @Test func ignoresSmallMovements() throws {
        let still = samples(left, from: 0, to: 2) + samples(face(0.13, 0.22), from: 2.2, to: 4)
        let aim = try #require(motion(still).aim(at: 4))
        #expect(isClose(aim.point.x, 0.2))
        #expect(isClose(aim.point.y, 0.28))
    }

    @Test func followsALargeMovementWithoutJumpingOrRacing() throws {
        var moved = motion(samples(left, from: 0, to: 2))
        var last = 0.2
        for sample in samples(right, from: 2.2, to: 5) {
            moved.add(sample)
            let aim = try #require(moved.aim(at: sample.time + 0.2))
            #expect(aim.point.x >= last)
            #expect(aim.point.x - last <= FaceFollow.maxSpeed * 0.2 + 1e-9)
            #expect(aim.point.x <= 0.7)
            last = aim.point.x
        }
        #expect(isClose(last, 0.7, tolerance: 0.02))
    }

    @Test func comesToRestNearTheFaceAndDoesNotStirForSmallMovements() throws {
        var moved = motion(samples(left, from: 0, to: 2) + samples(right, from: 2.2, to: 6))
        let rest = try #require(moved.aim(at: 6)).point
        for sample in samples(face(0.61, 0.2), from: 6.2, to: 8) {
            moved.add(sample)
        }
        #expect(try #require(moved.aim(at: 8)).point == rest)
    }

    @Test func goesTheSameWayHoweverOftenItIsAsked() throws {
        let moved = motion(samples(left, from: 0, to: 2) + [FaceSample(time: 2.2, face: right)])
        let once = try #require(moved.aim(at: 3))
        for step in 0 ... 80 {
            _ = moved.aim(at: 2.2 + Double(step) * 0.01)
        }
        #expect(moved.aim(at: 3) == once)
    }

    @Test func hardlyDependsOnHowOftenFacesAreFound() throws {
        let slow = motion(samples(left, from: 0, to: 2, rate: 5) + samples(right, from: 2.2, to: 3, rate: 5))
        let fast = motion(samples(left, from: 0, to: 2, rate: 30) + samples(right, from: 2.2, to: 3, rate: 30))
        let lhs = try #require(slow.aim(at: 3))
        let rhs = try #require(fast.aim(at: 3))
        #expect(isClose(lhs.point.x, rhs.point.x, tolerance: 0.01))
        #expect(isClose(lhs.weight, rhs.weight, tolerance: 0.01))
    }

    @Test func holdsTheLastPlaceAndThenDriftsBack() throws {
        let gone = motion(samples(left, from: 0, to: 3) + samples(nil, from: 3.2, to: 12))
        let held = try #require(gone.aim(at: 12))
        #expect(isClose(held.point.x, 0.2))
        #expect(held.weight < 0.01)
        let early = motion(samples(left, from: 0, to: 3))
        #expect(try #require(early.aim(at: 4.9)).weight > 0.95)
        let drifting = try #require(early.aim(at: 6.2)).weight
        #expect(drifting > 0.2 && drifting < 0.6)
    }

    @Test func goesStraightToAFaceThatShowsAfterTheDriftBack() throws {
        let back = motion(samples(left, from: 0, to: 2) + [FaceSample(time: 20, face: right)])
        let aim = try #require(back.aim(at: 20))
        #expect(isClose(aim.point.x, 0.7))
        #expect(aim.weight < 0.01)
    }

    @Test func closingInIsTheSameInOneStepAndInMany() {
        let whole = FaceFollow.remaining(1, after: 0.9, speed: 0.5, timeConstant: 0.35)
        var parts = 1.0
        for _ in 0 ..< 9 {
            parts = FaceFollow.remaining(parts, after: 0.1, speed: 0.5, timeConstant: 0.35)
        }
        #expect(isClose(whole, parts))
    }
}

struct FaceTrackTests {
    @Test func storesSamplesShortAndRounded() throws {
        let track = FaceTrack(samples: [
            FaceSample(time: 0.20049, face: LayoutRect(x: 0.12345, y: 0.5, width: 0.25, height: 0.1)),
            FaceSample(time: 0, face: nil),
        ])
        let data = try JSONEncoder().encode(track)
        let stored = try #require(try JSONSerialization.jsonObject(with: data) as? [[Double]])
        #expect(stored.map(\.count) == [1, 5])
        #expect(isClose(stored[1][0], 0.2))
        #expect(isClose(stored[1][1], 0.123))
        #expect(try JSONDecoder().decode(FaceTrack.self, from: data) == track)
        #expect(track.hasFaces)
        #expect(!FaceTrack(samples: samples(nil, from: 0, to: 1)).hasFaces)
    }

    @Test func showsWhatTheCameraFollowed() {
        let taken = samples(face(0.1, 0.2), from: 1, to: 3) + samples(face(0.6, 0.2), from: 3.2, to: 5)
        let path = FaceTrack(samples: taken).path
        for count in [1, 4, 11, taken.count] {
            let live = motion(Array(taken.prefix(count)))
            let time = taken[count - 1].time + 0.1
            #expect(path.aim(at: time) == live.aim(at: time))
        }
        #expect(path.aim(at: 0.5) == nil)
        #expect(path.aim(at: 4) == path.aim(at: 4))
    }

    @Test func showsAFaceFromTheStartWhenItWasThere() throws {
        let path = FaceTrack(samples: samples(face(0.6, 0.2), from: 0, to: 1)).path
        let first = try #require(path.aim(at: 0))
        #expect(first.weight == 1)
        #expect(isClose(first.point.x, 0.7))
        let late = FaceTrack(samples: samples(face(0.6, 0.2), from: 3, to: 4)).path
        #expect(try #require(late.aim(at: 3)).weight == 0)
    }

    @Test func knowsWhatItCovers() {
        let track = FaceTrack(samples: samples(nil, from: 0, to: 10) + samples(nil, from: 20, to: 30))
        #expect(track.covers(0 ... 10))
        #expect(track.covers(0 ... 12))
        #expect(!track.covers(0 ... 30))
        #expect(!track.covers(12 ... 18))
        #expect(track.covers(21 ... 29))
        #expect(!track.covers(31 ... 40))
        #expect(FaceTrack(samples: samples(nil, from: 0, to: 0)).covers(0 ... 0))
        #expect(!FaceTrack(samples: []).covers(0 ... 0))
    }

    private let recorded = face(0.6, 0.2)
    private let analysed = face(0.1, 0.2)

    private func search(from start: Double, to end: Double) -> FaceTrack {
        FaceTrack(samples: samples(analysed, from: start, to: end, rate: 4))
    }

    /// Which search the samples strictly inside the stretch are from.
    private func faces(_ track: FaceTrack, in stretch: Range<Double>) -> Set<LayoutRect?> {
        Set(track.samples.filter { stretch.contains($0.time) }.map(\.face))
    }

    @Test func fillsTheTimeBeforeAFollowThatWasSwitchedOnLate() {
        let live = FaceTrack(samples: samples(recorded, from: 30, to: 60))
        let merged = live.filled(with: search(from: 0, to: 60))
        #expect(faces(merged, in: 0 ..< 30) == [analysed])
        #expect(faces(merged, in: 30 ..< 61) == [recorded])
        #expect(merged.samples.count == live.samples.count + 120)
        #expect(merged.covers(0 ... 60))
    }

    @Test func fillsAGapInTheMiddleAndAtTheEnd() {
        let live = FaceTrack(samples: samples(recorded, from: 0, to: 10) + samples(recorded, from: 40, to: 50))
        let merged = live.filled(with: search(from: 0, to: 60))
        #expect(faces(merged, in: 0 ..< 10.1) == [recorded])
        #expect(faces(merged, in: 10.1 ..< 40) == [analysed])
        #expect(faces(merged, in: 40 ..< 50.1) == [recorded])
        #expect(faces(merged, in: 50.1 ..< 61) == [analysed])
        #expect(merged.covers(0 ... 60))
    }

    @Test func keepsARecordingWithoutAGapAsItWas() {
        // The pauses of a hot phone and samples from before the start are no gaps.
        let live = FaceTrack(samples: samples(recorded, from: -3, to: 20, rate: 1) + samples(nil, from: 22, to: 60))
        #expect(live.filled(with: search(from: 0, to: 60)) == live)
    }

    @Test func leavesNothingToLookThroughAgain() {
        var generator = SeededGenerator(state: 7)
        for _ in 0 ..< 2000 {
            let duration = Double.random(in: 0.1 ... 60, using: &generator)
            // What a search stores: four pictures a second up to the end of the video.
            let analysed = FaceTrack(samples: stride(from: 0, to: duration, by: 0.25).map {
                FaceSample(time: $0, face: nil)
            })
            // What a camera followed: a few stretches with pauses, from a little before the start.
            var recorded: [FaceSample] = []
            var time = Double.random(in: -4 ... duration, using: &generator)
            while time < duration {
                let end = min(duration, time + Double.random(in: 0 ... 10, using: &generator))
                recorded += samples(nil, from: time, to: end)
                time = end + Double.random(in: 0 ... 5, using: &generator)
            }
            let merged = FaceTrack(samples: recorded).filled(with: analysed)
            #expect(merged.covers(0 ... duration), "\(duration) s, followed until \(recorded.last?.time ?? 0)")
        }
    }

    @Test func mergesWithAnEmptyTrack() {
        let short = search(from: 0, to: 1)
        #expect(FaceTrack(samples: []).filled(with: short) == short)
        #expect(short.filled(with: FaceTrack(samples: [])) == short)
    }

    @Test func countsFromTheStartOfTheRecording() throws {
        let tracks = try #require(FaceTracks([.front: samples(face(0.1, 0.1), from: 100, to: 101)], since: 100.5))
        #expect(tracks.back == nil)
        #expect(tracks.front?.samples.first?.time == -0.5)
        #expect(tracks.front?.samples.last?.time == 0.5)
        #expect(FaceTracks([:], since: 0) == nil)
        #expect(FaceTracks([.back: []], since: 0) == nil)
    }
}

struct FollowingPaneTests {
    private let small = 1

    private func sourceRect(_ layout: LayoutState) -> LayoutRect {
        layout.panes[small].sourceRect(canvasAspect: portraitAspect, sourceAspect: portraitAspect)
    }

    private func shown(_ layout: LayoutState, at aim: FaceAim?) -> LayoutRect {
        sourceRect(layout.following(aim, canvasAspect: portraitAspect, sourceAspect: portraitAspect))
    }

    @Test func zoomsALittleToHaveRoomToMove() {
        var layout = followingLayout()
        #expect(isClose(shown(layout, at: nil).width, 1 / FaceFollow.minZoom))
        layout.panes[small].cropZoom = 2
        #expect(isClose(shown(layout, at: nil).width, 0.5))
    }

    @Test func putsTheEyesABitAboveTheMiddle() {
        var layout = followingLayout()
        layout.panes[small].cropZoom = 2
        let rect = shown(layout, at: FaceAim(point: LayoutPoint(x: 0.4, y: 0.5)))
        #expect(isClose(rect.center.x, 0.4))
        #expect(isClose((0.5 - rect.y) / rect.height, FaceFollow.eyeHeight))
    }

    @Test func staysInsideThePicture() {
        var layout = followingLayout()
        layout.panes[small].cropZoom = 2
        let rect = shown(layout, at: FaceAim(point: LayoutPoint(x: 0.02, y: 0.99)))
        #expect(isClose(rect.x, 0))
        #expect(isClose(rect.maxY, 1))
    }

    @Test func goesFromTheOwnSectionToTheFaceByTheWeight() {
        var layout = followingLayout()
        layout.panes[small].cropZoom = 2
        layout.panes[small].cropCenter = LayoutPoint(x: 0.3, y: 0.3)
        let point = LayoutPoint(x: 0.7, y: 0.5)
        #expect(shown(layout, at: FaceAim(point: point, weight: 0)) == sourceRect(layout))
        let half = shown(layout, at: FaceAim(point: point, weight: 0.5))
        #expect(isClose(half.center.x, 0.5))
    }

    @Test func leavesEveryOtherPaneAlone() {
        let layout = followingLayout()
        let drawn = layout.following(
            FaceAim(point: LayoutPoint(x: 0.1, y: 0.1)),
            canvasAspect: portraitAspect,
            sourceAspect: portraitAspect
        )
        #expect(drawn.panes[0] == layout.panes[0])
        #expect(drawn.panes[1] != layout.panes[1])
        #expect(drawn.followsFace)
    }

    @Test func onlyTheSmallPictureFollows() {
        var layout = LayoutState.preset(.sideBySide, canvasAspect: portraitAspect)
        layout.setFollowsFace(true)
        #expect(!layout.followsFace)
        var single = LayoutState.single(.front)
        single.setFollowsFace(true)
        #expect(!single.followsFace)
        #expect(followingLayout().followingPane == 1)
    }

    @Test func offIsTheSameAsNeverOn() throws {
        var layout = followingLayout()
        layout.setFollowsFace(false)
        #expect(layout == .preset(.pip, canvasAspect: portraitAspect))
        let data = try JSONEncoder().encode(layout)
        #expect(!String(decoding: data, as: UTF8.self).contains("followsFace"))
    }

    @Test func theFlagIsStoredWithTheLayout() throws {
        let data = try JSONEncoder().encode(followingLayout())
        #expect(try JSONDecoder().decode(LayoutState.self, from: data).followsFace)
    }

    @Test func staysInItsPlaceWhenThePicturesSwap() {
        var layout = followingLayout()
        layout.panes[small].cropZoom = 2
        layout.swap()
        #expect(layout.followingPane == small)
        #expect(layout.panes[small].camera == .back)
        #expect(layout.panes[0].followsFace == nil)
        #expect(layout.panes[0].camera == .front)
    }

    @Test func staysOnWhenTheCanvasTurnsAndTheCropsReset() {
        var layout = followingLayout()
        #expect(layout.turned.followsFace)
        layout.resetCrops()
        #expect(layout.followsFace)
    }

    @Test func aSectionChosenByHandSwitchesItOff() {
        var slid = followingLayout()
        slid.slideCrop(
            paneAt: small,
            by: LayoutPoint(x: 0.01, y: 0),
            canvasAspect: portraitAspect,
            sourceAspect: landscapeAspect,
            mirrored: false
        )
        #expect(!slid.followsFace)
        var chosen = followingLayout()
        chosen.setCropSection(
            0,
            paneAt: small,
            canvasAspect: portraitAspect,
            sourceAspect: landscapeAspect,
            mirrored: false
        )
        #expect(!chosen.followsFace)
    }

    @Test func choosingTheSectionStartsFromWhatIsOnTheScreen() {
        var layout = followingLayout()
        let drawn = layout.following(
            FaceAim(point: LayoutPoint(x: 0.2, y: 0.5)),
            canvasAspect: portraitAspect,
            sourceAspect: portraitAspect
        )
        layout.takeSection(paneAt: 0, from: drawn)
        #expect(layout.followsFace)
        layout.takeSection(paneAt: small, from: drawn)
        #expect(!layout.followsFace)
        #expect(layout.panes[small].cropZoom == FaceFollow.minZoom)
        #expect(layout.panes[small].cropCenter == drawn.panes[small].cropCenter)
        #expect(sourceRect(layout) == sourceRect(drawn))
    }

    @Test func zoomingStartsFromWhatIsOnTheScreen() {
        var layout = followingLayout()
        layout.zoomCrop(paneAt: small, scale: 1.2)
        #expect(isClose(layout.panes[small].cropZoom, FaceFollow.minZoom * 1.2))
        #expect(layout.followsFace)
    }

    @Test func aPresetFromTheMenuFollowsAsTheSettingSays() {
        let style = PiPStyle()
        var layout = LayoutState.preset(.sideBySide, canvasAspect: portraitAspect)
        layout.choose(.pip, style: style, followsFace: true, canvasAspect: portraitAspect)
        #expect(layout.followsFace)
        layout.choose(.pip, style: style, canvasAspect: portraitAspect)
        #expect(!layout.followsFace)
        var fromOther = LayoutState.preset(.topBottom, canvasAspect: portraitAspect)
        fromOther.choosePiPShape(1, style: style, followsFace: true, canvasAspect: portraitAspect)
        #expect(fromOther.followsFace)
        var kept = LayoutState.preset(.pip, canvasAspect: portraitAspect)
        kept.choosePiPShape(1, style: style, followsFace: true, canvasAspect: portraitAspect)
        #expect(!kept.followsFace)
    }

    @Test func aPlaceOnlyCountsForAPictureOfTheSameShape() {
        let video = Canvas(width: 1080, height: 1920)
        #expect(FaceFollow.isSameShape(video, Canvas(width: 2268, height: 4032)))
        #expect(!FaceFollow.isSameShape(video, Canvas(width: 3024, height: 4032)))
        #expect(!FaceFollow.isSameShape(video, Canvas(width: 4032, height: 2268)))
    }

    @Test func facesAreSearchedLessOftenWhenHot() {
        #expect(FaceFollow.detectionInterval(for: .nominal) == 0.2)
        #expect(FaceFollow.detectionInterval(for: .fair) == 0.2)
        #expect(FaceFollow.detectionInterval(for: .serious) == 1)
        #expect(FaceFollow.detectionInterval(for: .critical) == nil)
        #expect(FaceFollow.detectionInterval(for: .shutdown) == nil)
    }
}

struct SidecarFaceTests {
    private func sidecar(
        events: [LayoutEvent]? = nil,
        oneFile: Bool = false,
        faceTracks: FaceTracks? = nil
    ) -> Sidecar {
        Sidecar(
            canvas: Canvas(width: 1080, height: 1920),
            dynamicRange: .sdr,
            frameRate: 30,
            mirrorFront: true,
            files: SidecarFiles(back: "a.mov", front: oneFile ? "a.mov" : "b.mov"),
            layoutEvents: events ?? [LayoutEvent(time: 0, layout: followingLayout())],
            faceTracks: faceTracks
        )
    }

    private func track(from start: Double, to end: Double) -> FaceTrack {
        FaceTrack(samples: samples(face(0.1, 0.1), from: start, to: end))
    }

    @Test func keepsTheFacesOfARecording() throws {
        let original = sidecar(faceTracks: FaceTracks(front: track(from: 0, to: 2)))
        #expect(try Sidecar.decode(original.encoded()) == original)
    }

    @Test func readsSidecarsWithoutOrWithUnreadableFaces() throws {
        let plain = sidecar()
        let data = try plain.encoded()
        #expect(!String(decoding: data, as: UTF8.self).contains("faceTracks"))
        #expect(try Sidecar.decode(data).faceTracks == nil)
        var object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        object["faceTracks"] = "later format"
        let changed = try JSONSerialization.data(withJSONObject: object)
        #expect(try Sidecar.decode(changed) == plain)
    }

    @Test func asksForTheCamerasStillToLookThrough() {
        let bare = sidecar()
        #expect(bare.missingFaces(in: bare.timeline, duration: 10) == [.front])
        let partly = sidecar(faceTracks: FaceTracks(front: track(from: 0, to: 4)))
        #expect(partly.missingFaces(in: partly.timeline, duration: 10) == [.front])
        let covered = sidecar(faceTracks: FaceTracks(front: track(from: 0, to: 10)))
        #expect(covered.missingFaces(in: covered.timeline, duration: 10).isEmpty)
        let plain = sidecar(events: [LayoutEvent(time: 0, layout: .preset(.pip, canvasAspect: portraitAspect))])
        #expect(plain.missingFaces(in: plain.timeline, duration: 10).isEmpty)
    }

    @Test func asksOnlyForTheStretchesThatFollow() {
        let events = [
            LayoutEvent(time: 0, layout: .preset(.pip, canvasAspect: portraitAspect)),
            LayoutEvent(time: 20, layout: followingLayout()),
        ]
        let late = sidecar(events: events, faceTracks: FaceTracks(front: track(from: 20, to: 30)))
        #expect(late.missingFaces(in: late.timeline, duration: 30).isEmpty)
        #expect(late.missingFaces(in: late.timeline, duration: 40) == [.front])
        #expect(late.missingFaces(in: late.timeline, duration: 10).isEmpty)
    }

    @Test func asksForBothCamerasWhenTheyTakeTurns() {
        var swapped = followingLayout()
        swapped.swap()
        let turns = sidecar(events: [
            LayoutEvent(time: 0, layout: followingLayout()),
            LayoutEvent(time: 5, layout: swapped),
        ])
        #expect(turns.missingFaces(in: turns.timeline, duration: 10) == [.front, .back])
    }

    @Test func oneCameraShownTwiceHasOneTrack() {
        let bare = sidecar(oneFile: true)
        #expect(bare.missingFaces(in: bare.timeline, duration: 10) == [.back])
        let covered = sidecar(oneFile: true, faceTracks: FaceTracks(back: track(from: 0, to: 10)))
        #expect(covered.missingFaces(in: covered.timeline, duration: 10).isEmpty)
    }

    @Test func aPhotoNeedsOneSample() {
        let photo = sidecar(faceTracks: FaceTracks(front: track(from: 0, to: 0)))
        #expect(photo.missingFaces(in: photo.timeline, duration: 0).isEmpty)
    }

    @Test func drawsEveryFrameFromTheTrackOfItsCamera() {
        let tracks = FaceTracks(back: FaceTrack(samples: samples(face(0.7, 0.4), from: 0, to: 2)))
        let layout = followingLayout()
        let resolve = { (sidecar: Sidecar) in
            FacePaths(sidecar).resolve(layout, at: 1, canvasAspect: portraitAspect) { _ in portraitAspect }
        }
        let twice = resolve(sidecar(oneFile: true, faceTracks: tracks))
        let own = resolve(sidecar(faceTracks: tracks))
        #expect(FacePaths(sidecar(oneFile: true, faceTracks: tracks)).hasFaces(of: .front))
        #expect(!FacePaths(sidecar(faceTracks: tracks)).hasFaces(of: .front))
        #expect(twice.panes[1].cropCenter.x > 0.55)
        #expect(own.panes[1].cropCenter.x == 0.5)
        #expect(own.panes[1].cropZoom == FaceFollow.minZoom)
        #expect(resolve(sidecar()) == own)
        let still = LayoutState.preset(.pip, canvasAspect: portraitAspect)
        #expect(FacePaths().resolve(still, at: 1, canvasAspect: portraitAspect) { _ in portraitAspect } == still)
    }
}
