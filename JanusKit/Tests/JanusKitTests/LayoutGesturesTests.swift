@testable import JanusKit
import Testing

private let aspect = portraitAspect

private func noAspect(_: CameraPosition) -> Double? {
    nil
}

private func wideSource(_: CameraPosition) -> Double? {
    16.0 / 9.0
}

private func notMirrored(_: CameraPosition) -> Bool {
    false
}

struct LayoutGesturesTests {
    @Test func pinchAxisFollowsTheFingers() {
        #expect(PinchAxis(dx: 100, dy: 10) == .horizontal)
        #expect(PinchAxis(dx: -10, dy: 100) == .vertical)
        #expect(PinchAxis(dx: 100, dy: 80) == .uniform)
    }

    @Test func aDragOnTheSmallPictureMovesIt() {
        let layout = LayoutState.preset(.pip, canvasAspect: aspect)
        let center = layout.panes[1].frame.center
        #expect(layout.drag(startingAt: center, choosingSection: false) == .pip)
        #expect(layout.drag(startingAt: center, choosingSection: true) == .crop(1))
        #expect(layout.drag(startingAt: LayoutPoint(x: 0.2, y: 0.2), choosingSection: false) == .crop(0))
    }

    @Test func aDragNearTheDividerMovesIt() {
        var layout = LayoutState.preset(.sideBySide, canvasAspect: aspect)
        #expect(layout.drag(startingAt: LayoutPoint(x: 0.51, y: 0.5), choosingSection: false) == .divider)
        layout.apply(
            .divider,
            delta: LayoutPoint(x: 0.1, y: 0),
            at: LayoutPoint(x: 0.6, y: 0.5),
            canvasAspect: aspect,
            sourceAspect: noAspect,
            mirrored: notMirrored
        )
        #expect(isClose(layout.panes[0].frame.width, 0.6))
    }

    @Test func movingTheSmallPictureKeepsItsSize() {
        var layout = LayoutState.preset(.pip, canvasAspect: aspect)
        let before = layout.panes[1].frame
        layout.apply(
            .pip,
            delta: LayoutPoint(x: -0.2, y: -0.1),
            at: .center,
            canvasAspect: aspect,
            sourceAspect: noAspect,
            mirrored: notMirrored
        )
        let after = layout.panes[1].frame
        #expect(isClose(after.x, before.x - 0.2))
        #expect(isClose(after.y, before.y - 0.1))
        #expect(after.width == before.width)
    }

    @Test func aCropDragNeedsTheSourceAspect() {
        var layout = LayoutState.preset(.sideBySide, canvasAspect: aspect)
        let before = layout
        layout.apply(
            .crop(0),
            delta: LayoutPoint(x: 0.1, y: 0),
            at: .center,
            canvasAspect: aspect,
            sourceAspect: noAspect,
            mirrored: notMirrored
        )
        #expect(layout == before)
        layout.apply(
            .crop(0),
            delta: LayoutPoint(x: 0.1, y: 0),
            at: .center,
            canvasAspect: aspect,
            sourceAspect: wideSource,
            mirrored: notMirrored
        )
        #expect(layout.panes[0].cropCenter.x < 0.5)
    }

    @Test func aPinchOnTheSmallPictureResizesIt() {
        var layout = LayoutState.preset(.pip, canvasAspect: aspect)
        let before = layout.panes[1].frame
        let resized = layout.pinch(
            scale: 1.2,
            at: before.center,
            axis: .uniform,
            turned: false,
            choosingSection: false,
            canvasAspect: aspect
        )
        #expect(resized)
        #expect(isClose(layout.panes[1].frame.width, before.width * 1.2))
        #expect(isClose(layout.panes[1].frame.height, before.height * 1.2))
    }

    @Test func aSidewaysPinchOnATurnedCanvasChangesTheHeight() {
        var layout = LayoutState.preset(.pip, canvasAspect: aspect)
        let before = layout.panes[1].frame
        layout.pinch(
            scale: 0.9,
            at: before.center,
            axis: .horizontal,
            turned: true,
            choosingSection: false,
            canvasAspect: aspect
        )
        #expect(isClose(layout.panes[1].frame.width, before.width))
        #expect(isClose(layout.panes[1].frame.height, before.height * 0.9))
    }

    @Test func whileChoosingTheSectionAPinchZoomsIntoTheSmallPicture() {
        var layout = LayoutState.preset(.pip, canvasAspect: aspect)
        let before = layout.panes[1].frame
        let resized = layout.pinch(
            scale: 2,
            at: before.center,
            axis: .uniform,
            turned: false,
            choosingSection: true,
            canvasAspect: aspect
        )
        #expect(!resized)
        #expect(layout.panes[1].frame == before)
        #expect(layout.panes[1].cropZoom == 2)
    }

    @Test func aPinchElsewhereZoomsIntoThePaneBelow() {
        var layout = LayoutState.preset(.pip, canvasAspect: aspect)
        let resized = layout.pinch(
            scale: 1.5,
            at: LayoutPoint(x: 0.2, y: 0.2),
            axis: .uniform,
            turned: false,
            choosingSection: false,
            canvasAspect: aspect
        )
        #expect(!resized)
        #expect(layout.panes[0].cropZoom == 1.5)
    }

    @Test func choosingAPresetTakesTheStyle() {
        var layout = LayoutState.preset(.sideBySide, canvasAspect: aspect)
        layout.choose(.pip, style: PiPStyle(roundness: 0.5, feather: 0.25), canvasAspect: aspect)
        #expect(layout.preset == .pip)
        #expect(layout.panes[1].roundness == 0.5)
        #expect(layout.panes[1].feather == 0.25)
    }

    @Test func choosingAShapeKeepsTheSmallPictureInPlace() throws {
        var layout = LayoutState.preset(.pip, canvasAspect: aspect)
        let before = layout.panes[1].frame
        layout.choosePiPShape(LayoutLimits.pipHorizontalAspect, style: PiPStyle(), canvasAspect: aspect)
        let shape = try #require(layout.pipAspect(canvasAspect: aspect))
        #expect(isClose(shape, LayoutLimits.pipHorizontalAspect, tolerance: 1e-6))
        #expect(isClose(layout.panes[1].frame.maxX, before.maxX, tolerance: 1e-6))
        #expect(layout.panes[1].frame.center.y > 0.5)
    }

    @Test func choosingAShapeFromTwoHalvesMakesASmallPicture() {
        var layout = LayoutState.preset(.topBottom, canvasAspect: aspect)
        layout.choosePiPShape(LayoutLimits.pipSquareAspect, style: PiPStyle(), canvasAspect: aspect)
        #expect(layout.preset == .pip)
        #expect(layout.pipAspect(canvasAspect: aspect).map { isClose($0, 1, tolerance: 1e-6) } == true)
    }
}
