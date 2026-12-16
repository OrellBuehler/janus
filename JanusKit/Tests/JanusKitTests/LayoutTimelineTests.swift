import Foundation
@testable import JanusKit
import Testing

private let pip = LayoutState.preset(.pip, canvasAspect: portraitAspect)
private let side = LayoutState.preset(.sideBySide, canvasAspect: portraitAspect)
private let stacked = LayoutState.preset(.topBottom, canvasAspect: portraitAspect)
private let frame = 1.0 / 30

private func moved(_ x: Double) -> LayoutState {
    var layout = pip
    layout.movePiP(by: LayoutPoint(x: -x, y: 0))
    return layout
}

private func recorded() -> LayoutTimeline {
    LayoutTimeline(
        events: [
            LayoutEvent(time: 0, layout: pip),
            LayoutEvent(time: 2, layout: side),
            LayoutEvent(time: 5, layout: stacked),
        ],
        fallback: pip
    )
}

struct LayoutTimelineTests {
    @Test func withoutEventsTheFallbackShowsEverywhere() {
        let timeline = LayoutTimeline(events: [], fallback: side)
        #expect(timeline.events == [LayoutEvent(time: 0, layout: side)])
        #expect(timeline.layout(at: 7) == side)
        #expect(timeline.isSingle)
    }

    @Test func theFirstLayoutStartsAtZero() {
        let timeline = LayoutTimeline(events: [LayoutEvent(time: 0.02, layout: side)], fallback: pip)
        #expect(timeline.events.first?.time == 0)
        #expect(timeline.layout(at: 0) == side)
    }

    @Test func eachLayoutHoldsUntilTheNextChange() {
        let timeline = recorded()
        #expect(timeline.layout(at: 0) == pip)
        #expect(timeline.layout(at: 1.99) == pip)
        #expect(timeline.layout(at: 2) == side)
        #expect(timeline.layout(at: 4.9) == side)
        #expect(timeline.layout(at: 60) == stacked)
        #expect(timeline.changeTimes == [2, 5])
    }

    @Test func repeatedLayoutsAreOneChange() {
        let timeline = LayoutTimeline(
            events: [LayoutEvent(time: 0, layout: pip), LayoutEvent(time: 1, layout: pip)],
            fallback: pip
        )
        #expect(timeline.changeTimes.isEmpty)
    }

    @Test func aStillEditChangesTheStretchThatShows() {
        var timeline = recorded()
        timeline.replace(at: 3, with: moved(0.2))
        #expect(timeline.layout(at: 1) == pip)
        #expect(timeline.layout(at: 2) == moved(0.2))
        #expect(timeline.layout(at: 4.9) == moved(0.2))
        #expect(timeline.layout(at: 5) == stacked)
    }

    @Test func aStillEditThatMatchesTheStretchBeforeJoinsIt() {
        var timeline = recorded()
        timeline.replace(at: 3, with: pip)
        #expect(timeline.changeTimes == [5])
    }

    @Test func oneLayoutEverywhere() {
        var timeline = recorded()
        timeline.setEverywhere(side)
        #expect(timeline.events == [LayoutEvent(time: 0, layout: side)])
    }

    @Test func playingEditsAreRecordedOverTime() {
        var timeline = LayoutTimeline(pip)
        timeline.record(moved(0.1), at: 1, after: 0.9, frameDuration: frame)
        timeline.record(moved(0.2), at: 1.5, after: 1, frameDuration: frame)
        #expect(timeline.layout(at: 0.5) == pip)
        #expect(timeline.layout(at: 1.2) == moved(0.1))
        #expect(timeline.layout(at: 9) == moved(0.2))
        #expect(timeline.changeTimes == [1, 1.5])
    }

    @Test func aPlayingEditReplacesTheChangesItPassesAndHoldsUntilTheNextOne() {
        var timeline = recorded()
        timeline.record(moved(0.1), at: 1.5, after: 1, frameDuration: frame)
        timeline.record(moved(0.2), at: 3, after: 1.5, frameDuration: frame)
        #expect(timeline.layout(at: 1.2) == pip)
        #expect(timeline.layout(at: 2.5) == moved(0.1))
        #expect(timeline.layout(at: 4) == moved(0.2))
        #expect(timeline.layout(at: 5) == stacked)
        #expect(timeline.changeTimes == [1.5, 3, 5])
    }

    @Test func playingChangesWithinOneFrameFallIntoOne() {
        var timeline = recorded()
        timeline.record(moved(0.1), at: 2.001, after: 2, frameDuration: frame)
        #expect(timeline.changeTimes == [2, 5])
        #expect(timeline.layout(at: 3) == moved(0.1))
    }

    @Test func aTouchAtTheStartChangesTheFirstLayout() {
        var timeline = recorded()
        timeline.record(side, at: 0.01, after: 0, frameDuration: frame)
        #expect(timeline.events.first == LayoutEvent(time: 0, layout: side))
        #expect(timeline.changeTimes == [5])
    }

    @Test func aStepBackInTimeIsIgnored() {
        var timeline = recorded()
        timeline.record(moved(0.3), at: 1, after: 3, frameDuration: frame)
        #expect(timeline == recorded())
    }

    @Test func roundTripsThroughJSON() throws {
        var timeline = recorded()
        timeline.record(moved(0.1), at: 3, after: 2.5, frameDuration: frame)
        let decoded = try JSONDecoder().decode(LayoutTimeline.self, from: JSONEncoder().encode(timeline))
        #expect(decoded == timeline)
    }
}

struct SidecarEditTests {
    private func sidecar(edited: [LayoutEvent]? = nil) -> Sidecar {
        Sidecar(
            canvas: Canvas(width: 1080, height: 1920),
            dynamicRange: .sdr,
            frameRate: 30,
            files: SidecarFiles(back: "REC_0001_back.mov", front: "REC_0001_front.mov"),
            layoutEvents: recorded().events,
            editedEvents: edited
        )
    }

    @Test func withoutAnEditTheRecordedLayoutsShow() {
        #expect(sidecar().timeline == recorded())
        #expect(sidecar().recordedTimeline == recorded())
    }

    @Test func anEditShowsAndKeepsTheRecordedLayouts() throws {
        let edited = sidecar(edited: [LayoutEvent(time: 0, layout: stacked)])
        #expect(edited.timeline.events == [LayoutEvent(time: 0, layout: stacked)])
        #expect(edited.recordedTimeline == recorded())
        let decoded = try Sidecar.decode(edited.encoded())
        #expect(decoded == edited)
        #expect(decoded.version == Sidecar.currentVersion)
    }

    @Test func anUnreadableEditIsLeftOut() throws {
        var json = try #require(try JSONSerialization.jsonObject(with: sidecar().encoded()) as? [String: Any])
        json["editedEvents"] = "garbage"
        let decoded = try Sidecar.decode(JSONSerialization.data(withJSONObject: json))
        #expect(decoded.editedEvents == nil)
        #expect(decoded.timeline == recorded())
    }

    @Test func noEditIsLeftOutOfTheFile() throws {
        let root = try #require(try JSONSerialization.jsonObject(with: sidecar().encoded()) as? [String: Any])
        #expect(root["editedEvents"] == nil)
    }
}
