import Foundation
@testable import JanusKit
import Testing

private func pip(_ primary: CameraPosition = .back) -> LayoutState {
    .preset(.pip, primary: primary, canvasAspect: portraitAspect)
}

private func moved(_ layout: LayoutState) -> LayoutState {
    var layout = layout
    layout.movePiP(by: LayoutPoint(x: -0.4, y: -0.3))
    layout.panes[1].roundness = 1
    layout.zoomCrop(paneAt: 1, scale: 2)
    return layout
}

private func swapped(_ layout: LayoutState) -> LayoutState {
    var layout = layout
    layout.swap()
    return layout
}

private func timeline(_ events: [(Double, LayoutState)]) -> LayoutTimeline {
    LayoutTimeline(events: events.map { LayoutEvent(time: $0.0, layout: $0.1) }, fallback: pip())
}

private let cuts = [
    AutoCut(time: 0, large: .back),
    AutoCut(time: 2, large: .front),
    AutoCut(time: 6, large: .back),
]

struct AutoCutTimelineTests {
    @Test func theCutsSwapThePicturesAndKeepTheRest() {
        let shown = timeline([(0, pip())]).showingLarge(cuts)
        #expect(shown.changeTimes == [2, 6])
        #expect(shown.layout(at: 1) == pip())
        #expect(shown.layout(at: 3) == swapped(pip()))
        #expect(shown.layout(at: 3).panes[1].frame == pip().panes[1].frame)
        #expect(shown.layout(at: 3).panes[1].camera == .back)
        #expect(shown.layout(at: 7) == pip())
    }

    @Test func changesOfTheSmallPictureStayWhereTheyWere() {
        let before = timeline([(0, pip()), (4, moved(pip()))])
        let shown = before.showingLarge(cuts)
        #expect(shown.changeTimes == [2, 4, 6])
        #expect(shown.layout(at: 3) == swapped(pip()))
        #expect(shown.layout(at: 5) == swapped(moved(pip())))
        #expect(shown.layout(at: 5).panes[1].frame == moved(pip()).panes[1].frame)
        #expect(shown.layout(at: 8) == moved(pip()))
    }

    @Test func removingThemGivesBackTheTimelineAsItWas() {
        let before = timeline([(0, pip(.front)), (3, moved(pip(.front))), (5, moved(pip(.back)))])
        let applied = before.cut(cuts, pace: .normal, replacing: nil)
        #expect(applied.timeline != before)
        #expect(applied.record.before == before.largePictures)
        #expect(applied.record.cuts == cuts)
        #expect(applied.record.pace == .normal)
        #expect(applied.timeline.removingCuts(applied.record) == before)
    }

    @Test func anotherPaceReplacesTheCutsAndKeepsWhatWasBeforeTheFirst() {
        let before = timeline([(0, pip()), (4, moved(pip()))])
        let first = before.cut(cuts, pace: .lively, replacing: nil)
        let other = [AutoCut(time: 0, large: .front), AutoCut(time: 5, large: .back)]
        let second = first.timeline.cut(other, pace: .calm, replacing: first.record)
        #expect(second.timeline.changeTimes == [4, 5])
        #expect(second.timeline.layout(at: 1) == swapped(pip()))
        #expect(second.timeline.layout(at: 4.5) == swapped(moved(pip())))
        #expect(second.timeline.layout(at: 6) == moved(pip()))
        #expect(second.record.before == first.record.before)
        #expect(second.timeline.removingCuts(second.record) == before)
    }

    @Test func aChangeAfterTheCutsSurvivesAnotherPaceAndRemoval() {
        let applied = timeline([(0, pip())]).cut(cuts, pace: .normal, replacing: nil)
        var edited = applied.timeline
        edited.replace(at: 3, with: moved(edited.layout(at: 3)))
        #expect(!edited.hasOwnSwaps(since: applied.record))
        let removed = edited.removingCuts(applied.record)
        #expect(removed.layout(at: 1) == pip())
        // The crop goes with its camera, as with the swap button.
        #expect(removed.layout(at: 3) == swapped(moved(swapped(pip()))))
        #expect(removed.layout(at: 3).panes[1].frame == moved(pip()).panes[1].frame)
        #expect(removed.layout(at: 3).primary == .back)
        #expect(removed.layout(at: 7) == pip())
    }

    @Test func aSwapByHandAfterTheCutsIsNoticed() {
        let applied = timeline([(0, pip())]).cut(cuts, pace: .normal, replacing: nil)
        #expect(!applied.timeline.hasOwnSwaps(since: applied.record))
        var edited = applied.timeline
        edited.replace(at: 3, with: swapped(edited.layout(at: 3)))
        #expect(edited.hasOwnSwaps(since: applied.record))
        var recorded = applied.timeline
        recorded.record(swapped(pip()), at: 8, after: 8, frameDuration: 1.0 / 30)
        #expect(recorded.hasOwnSwaps(since: applied.record))
    }

    @Test func everywhereKeepsTheCutsAndTheSwapsByHand() {
        var edited = timeline([(0, pip())]).showingLarge(cuts)
        let record = AutoCutRecord(pace: .normal, cuts: cuts, before: [AutoCut(time: 0, large: .back)])
        // A swap by hand after the last cut, and the small picture moved in the stretch before it.
        edited.record(swapped(pip()), at: 8, after: 8, frameDuration: 1.0 / 30)
        edited.replace(at: 7, with: moved(edited.layout(at: 7)))
        let large = edited.largePictures
        edited.setEverywhere(edited.layout(at: 7), keeping: record)
        #expect(edited.largePictures == large)
        #expect(edited.changeTimes == [2, 6, 8])
        for time in [1.0, 3, 7, 9] {
            #expect(edited.layout(at: time).panes[1].frame == moved(pip()).panes[1].frame)
        }
        #expect(edited.hasOwnSwaps(since: record))
        let removed = edited.removingCuts(record)
        #expect(removed.largePictures == [AutoCut(time: 0, large: .back)])
        #expect(removed.layout(at: 3).panes[1].frame == moved(pip()).panes[1].frame)
    }

    @Test func everywhereFromAnyStretchGivesTheSamePlaces() {
        let applied = timeline([(0, pip())]).cut(cuts, pace: .normal, replacing: nil)
        var edited = applied.timeline
        edited.setEverywhere(edited.layout(at: 3), keeping: applied.record)
        #expect(edited == applied.timeline)
        #expect(!edited.hasOwnSwaps(since: applied.record))
    }

    @Test func everywhereBringsTheCutsToWhereThePicturesWereSideBySide() {
        let split = LayoutState.preset(.sideBySide, primary: .back, canvasAspect: portraitAspect)
        let turns = [
            AutoCut(time: 0, large: .back),
            AutoCut(time: 4, large: .front),
            AutoCut(time: 8, large: .back),
            AutoCut(time: 12, large: .front),
            AutoCut(time: 16, large: .back),
            AutoCut(time: 20, large: .front),
        ]
        let applied = timeline([(0, pip()), (3, split), (18, pip())]).cut(turns, pace: .normal, replacing: nil)
        var edited = applied.timeline
        edited.setEverywhere(moved(pip()), keeping: applied.record)
        #expect(edited == timeline([(0, moved(pip()))]).showingLarge(turns))

        // A swap by hand elsewhere stays, and the stretch that was side by side still gets its cuts.
        var changed = applied.timeline
        changed.replace(at: 21, with: swapped(changed.layout(at: 21)))
        changed.setEverywhere(pip(), keeping: applied.record)
        #expect(changed.largePictures == Array(turns.dropLast()))
    }

    @Test func aMoveRecordedWhileItPlaysKeepsTheCutsItPasses() {
        var edited = timeline([(0, pip())]).showingLarge(cuts)
        // As the editor records a drag: step after step, each with the large picture that shows then.
        edited.recordKeepingLarge(moved(pip()), at: 1, after: 1, frameDuration: 1.0 / 30)
        edited.recordKeepingLarge(swapped(moved(pip())), at: 3, after: 1, frameDuration: 1.0 / 30)
        #expect(edited.largePictures == cuts)
        #expect(edited.layout(at: 1.5).panes[1].frame == moved(pip()).panes[1].frame)
        #expect(edited.layout(at: 2.5).primary == .front)
        #expect(edited.layout(at: 2.5).panes[1].frame == moved(pip()).panes[1].frame)
        #expect(edited.layout(at: 4).panes[1].frame == moved(pip()).panes[1].frame)
        #expect(edited.layout(at: 7) == pip())
    }

    @Test func aSwapRecordedWhileItPlaysStaysASwap() {
        var edited = timeline([(0, pip())]).showingLarge(cuts)
        edited.recordKeepingLarge(pip(), at: 3, after: 3, frameDuration: 1.0 / 30)
        #expect(edited.layout(at: 2.5).primary == .front)
        #expect(edited.layout(at: 3.5).primary == .back)
    }

    @Test func removingThemAfterTheSidecarWasSavedAndReadGivesBackWhatWasBefore() throws {
        let before = timeline([(0, pip()), (4, moved(pip()))])
        let applied = before.cut(cuts, pace: .normal, replacing: nil)
        let sidecar = Sidecar(
            canvas: Canvas(width: 1080, height: 1920),
            dynamicRange: .sdr,
            frameRate: 30,
            files: SidecarFiles(back: "REC_0001_back.mov", front: "REC_0001_front.mov"),
            layoutEvents: before.events,
            editedEvents: applied.timeline.events,
            sound: .frontAndBack,
            autoCut: applied.record
        )
        let read = try Sidecar.decode(sidecar.encoded())
        #expect(try read.timeline.removingCuts(#require(read.autoCut)) == before)
    }

    @Test func sideBySideHasNoLargePictureAndStays() {
        let split = LayoutState.preset(.sideBySide, primary: .back, canvasAspect: portraitAspect)
        let before = timeline([(0, pip()), (3, split), (8, pip())])
        let shown = before.showingLarge(cuts)
        #expect(shown.layout(at: 2.5) == swapped(pip()))
        #expect(shown.layout(at: 4) == split)
        #expect(shown.layout(at: 7) == split)
        #expect(shown.layout(at: 9) == pip())
    }

    @Test func cutsAtTheTimeOfAChangeMakeOneEvent() {
        let shown = timeline([(0, pip()), (2, moved(pip()))]).showingLarge(cuts)
        #expect(shown.changeTimes == [2, 6])
        #expect(shown.layout(at: 2) == swapped(moved(pip())))
    }

    @Test func noCutsChangeNothing() {
        let before = timeline([(0, pip()), (2, moved(pip()))])
        #expect(before.showingLarge([]) == before)
    }

    @Test func aThousandCutsAreOneThousandChanges() {
        let many = (0 ..< 1000).map { AutoCut(time: Double($0) * 3.6, large: $0 % 2 == 0 ? .back : .front) }
        let applied = timeline([(0, pip())]).cut(many, pace: .lively, replacing: nil)
        #expect(applied.timeline.events.count == 1000)
        #expect(applied.timeline.removingCuts(applied.record) == timeline([(0, pip())]))
    }
}

struct AutoCutSidecarTests {
    private func sidecar(
        sound: SoundSource? = .frontAndBack,
        files: SidecarFiles = SidecarFiles(back: "REC_0001_back.mov", front: "REC_0001_front.mov"),
        second: SecondSource? = .front,
        autoCut: AutoCutRecord? = nil
    ) -> Sidecar {
        Sidecar(
            canvas: Canvas(width: 1080, height: 1920),
            dynamicRange: .sdr,
            frameRate: 30,
            secondSource: second,
            files: files,
            layoutEvents: [LayoutEvent(time: 0, layout: pip())],
            sound: sound,
            autoCut: autoCut
        )
    }

    private let record = AutoCutRecord(pace: .lively, cuts: cuts, before: [AutoCut(time: 0, large: .back)])

    @Test func theRecordIsKeptInTheSidecar() throws {
        let decoded = try Sidecar.decode(sidecar(autoCut: record).encoded())
        #expect(decoded.autoCut == record)
    }

    @Test func theRecordLiesBesideEverythingElseTheSidecarKeeps() throws {
        var full = sidecar(autoCut: record)
        full.editedEvents = [LayoutEvent(time: 0, layout: swapped(pip()))]
        full.soundMix = .front
        full.soundSharedFrom = 42
        full.faceTracks = FaceTracks(front: FaceTrack(samples: [
            FaceSample(time: 0.5, face: LayoutRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5)),
        ]))
        full.location = Position(
            latitude: 46.5,
            longitude: 7.5,
            accuracy: 10,
            time: Date(timeIntervalSinceReferenceDate: 800_000_000)
        )
        #expect(try Sidecar.decode(full.encoded()) == full)
    }

    @Test func aFileWithoutItOrWithAnUnknownPaceStillOpens() throws {
        #expect(try Sidecar.decode(sidecar().encoded()).autoCut == nil)
        let text = try #require(String(bytes: sidecar(autoCut: record).encoded(), encoding: .utf8))
        let newer = text.replacingOccurrences(of: "\"lively\"", with: "\"frantic\"")
        #expect(newer != text)
        let decoded = try Sidecar.decode(Data(newer.utf8))
        #expect(decoded.autoCut == nil)
        #expect(decoded.layoutEvents.count == 1)
    }

    @Test func soundLostNearTheStartLeftNothingToCompare() {
        var lost = sidecar()
        #expect(!lost.lostSideSoundsEarly(duration: 60))
        lost.soundSharedFrom = 2
        #expect(lost.lostSideSoundsEarly(duration: 60))
        #expect(!lost.lostSideSoundsEarly(duration: 3))
        lost.soundSharedFrom = 30
        #expect(!lost.lostSideSoundsEarly(duration: 600))
    }

    @Test func soundLostLaterEndsTheCutsThere() {
        var lost = sidecar()
        #expect(lost.sideSoundsEnd(duration: 60) == nil)
        lost.soundSharedFrom = 42
        #expect(lost.sideSoundsEnd(duration: 60) == 42)
        // No cut comes in the last second anyway.
        #expect(lost.sideSoundsEnd(duration: 42.5) == nil)
        lost.soundSharedFrom = 2
        #expect(lost.sideSoundsEnd(duration: 60) == nil)
    }

    @Test func cutsNeedAVideoWithFrontAndBackSoundInPictureInPicture() {
        let inPiP = LayoutTimeline(pip())
        let split = LayoutTimeline(.preset(.sideBySide, primary: .back, canvasAspect: portraitAspect))
        let stacked = LayoutTimeline(.preset(.topBottom, primary: .back, canvasAspect: portraitAspect))
        #expect(sidecar().autoCutBlocker(isVideo: true, timeline: inPiP) == nil)
        #expect(sidecar().autoCutBlocker(isVideo: false, timeline: inPiP) == .photo)
        #expect(sidecar(sound: nil).autoCutBlocker(isVideo: true, timeline: inPiP) == .sound)
        #expect(sidecar(sound: .everything).autoCutBlocker(isVideo: true, timeline: inPiP) == .sound)
        let one = SidecarFiles(back: "REC_0001_back.mov", front: "REC_0001_back.mov")
        #expect(sidecar(sound: nil, files: one, second: .same).autoCutBlocker(isVideo: true, timeline: inPiP)
            == .oneCamera)
        #expect(sidecar(sound: nil, second: .same).autoCutBlocker(isVideo: true, timeline: inPiP) == .oneCamera)
        #expect(sidecar().autoCutBlocker(isVideo: true, timeline: split) == .layout)
        #expect(sidecar().autoCutBlocker(isVideo: true, timeline: stacked) == .layout)
        let mixed = timeline([(0, split.layout(at: 0)), (3, pip())])
        #expect(sidecar().autoCutBlocker(isVideo: true, timeline: mixed) == nil)
    }
}
