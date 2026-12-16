import Foundation
@testable import JanusKit
import Testing

struct FullWidthPiPTests {
    private func wide() -> LayoutState {
        var layout = LayoutState.preset(.pip, canvasAspect: portraitAspect)
        layout.setPiPAspect(LayoutLimits.pipHorizontalAspect, canvasAspect: portraitAspect)
        return layout
    }

    @Test func draggingTheHandleToTheEdgeGivesTheFullWidth() {
        var layout = wide()
        layout.snapPiP(canvasAspect: portraitAspect)
        for _ in 0 ..< 20 {
            let delta = LayoutPoint(x: -0.025, y: -0.025 * portraitAspect * portraitAspect)
            layout.resizePiP(corner: .topLeft, by: delta, canvasAspect: portraitAspect)
        }
        layout.settlePiP(canvasAspect: portraitAspect)
        let frame = layout.panes[1].frame
        #expect(isClose(frame.x, 0))
        #expect(isClose(frame.width, 1))
        #expect(isClose(layout.panes[1].pixelAspect(canvasAspect: portraitAspect), 16.0 / 9.0, tolerance: 1e-6))
    }

    @Test func aSquareReachesTheFullWidthAndATallPictureDoesNotCoverTheCanvas() {
        var square = LayoutState.preset(.pip, canvasAspect: portraitAspect)
        square.setPiPAspect(1, canvasAspect: portraitAspect)
        square.resizePiP(scale: 10)
        #expect(isClose(square.panes[1].frame.width, 1))
        var tall = LayoutState.preset(.pip, canvasAspect: portraitAspect)
        tall.resizePiP(scale: 10)
        tall.settlePiP(canvasAspect: portraitAspect)
        #expect(isClose(tall.panes[1].frame.width, 0.75))
    }

    @Test func aSpanningPictureAttachesToTheEdgeItself() {
        let insets = LayoutInsets(top: 0.1, bottom: 0.15)
        var layout = wide()
        layout.resizePiP(scale: 10)
        layout.movePiP(by: LayoutPoint(x: 0, y: 1))
        layout.movePiP(by: LayoutPoint(x: 0, y: -0.02))
        layout.snapPiP(canvasAspect: portraitAspect, insets: insets, within: LayoutLimits.pipAttachDistance)
        #expect(isClose(layout.panes[1].frame.maxY, 1))
        layout.movePiP(by: LayoutPoint(x: 0, y: -0.2))
        let free = layout
        layout.snapPiP(canvasAspect: portraitAspect, insets: insets, within: LayoutLimits.pipAttachDistance)
        #expect(layout == free)
    }

    @Test func turningTheCanvasTurnsTheShapeAndBack() {
        var layout = wide()
        layout.resizePiP(scale: 10)
        layout.movePiP(by: LayoutPoint(x: 0, y: 1))
        layout.panes[1].cropCenter = LayoutPoint(x: 0.5, y: 0.2)
        let turned = layout.turned
        let frame = turned.panes[1].frame
        #expect(isClose(frame.height, 1))
        #expect(isClose(frame.maxX, 1))
        #expect(isClose(turned.panes[1].pixelAspect(canvasAspect: landscapeAspect), 9.0 / 16.0, tolerance: 1e-6))
        #expect(turned.panes[1].cropCenter == LayoutPoint(x: 0.2, y: 0.5))
        let back = turned.turned.panes[1].frame
        #expect(isClose(back.y, layout.panes[1].frame.y))
        #expect(isClose(back.width, 1))
    }

    @Test func turningKeepsADefaultPictureAndOtherLayouts() {
        let frame = LayoutState.preset(.pip).panes[1].frame
        let turned = LayoutState.preset(.pip).turned.panes[1].frame
        #expect(isClose(turned.x, frame.x) && isClose(turned.y, frame.y))
        #expect(LayoutState.preset(.sideBySide).turned == .preset(.sideBySide))
        #expect(LayoutState.single(.back).turned == .single(.back))
        let portrait = Canvas(width: 1080, height: 1920)
        #expect(LayoutState.preset(.pip).upright(portrait) == .preset(.pip))
    }
}

struct CropSectionTests {
    private func strip() -> LayoutState {
        var layout = LayoutState.preset(.pip, canvasAspect: portraitAspect)
        layout.setPiPAspect(LayoutLimits.pipHorizontalAspect, canvasAspect: portraitAspect)
        layout.resizePiP(scale: 10)
        return layout
    }

    private func shown(_ layout: LayoutState) -> LayoutRect {
        layout.panes[1].sourceRect(canvasAspect: portraitAspect, sourceAspect: portraitAspect)
    }

    @Test func aWidePictureShowsTheTopCentreOrBottomOfAnUprightSource() {
        var layout = strip()
        #expect(layout.panes[1].cropAxis(canvasAspect: portraitAspect, sourceAspect: portraitAspect) == .vertical)
        for position in [0.0, 0.5, 1.0] {
            layout.setCropSection(position, paneAt: 1, canvasAspect: portraitAspect, sourceAspect: portraitAspect)
            let rect = shown(layout)
            #expect(isClose(rect.width, 1))
            #expect(isClose(rect.y, position * (1 - rect.height)))
        }
    }

    @Test func aTallPictureShowsTheSidesOfAWideSourceAndAMirrorSwapsThem() {
        var layout = strip().turned
        let pane = layout.panes[1]
        #expect(pane.cropAxis(canvasAspect: landscapeAspect, sourceAspect: landscapeAspect) == .horizontal)
        layout.setCropSection(0, paneAt: 1, canvasAspect: landscapeAspect, sourceAspect: landscapeAspect)
        #expect(isClose(
            layout.panes[1].sourceRect(canvasAspect: landscapeAspect, sourceAspect: landscapeAspect).x,
            0
        ))
        layout.setCropSection(
            0,
            paneAt: 1,
            canvasAspect: landscapeAspect,
            sourceAspect: landscapeAspect,
            mirrored: true
        )
        #expect(isClose(
            layout.panes[1].sourceRect(canvasAspect: landscapeAspect, sourceAspect: landscapeAspect).maxX,
            1
        ))
    }

    @Test func aPictureThatShowsEverythingHasNoSection() {
        var layout = LayoutState.preset(.pip)
        #expect(layout.panes[1].cropAxis(canvasAspect: portraitAspect, sourceAspect: portraitAspect) == nil)
        let before = layout
        layout.setCropSection(0, paneAt: 1, canvasAspect: portraitAspect, sourceAspect: portraitAspect)
        #expect(layout == before)
        layout.zoomCrop(paneAt: 1, scale: 2)
        #expect(layout.panes[1].cropAxis(canvasAspect: portraitAspect, sourceAspect: portraitAspect) == .vertical)
    }

    @Test func slidingFollowsTheFingerAndStopsWithoutADeadZone() {
        var layout = strip()
        let start = shown(layout)
        let step = LayoutPoint(x: 0, y: 0.1)
        layout.slideCrop(paneAt: 1, by: step, canvasAspect: portraitAspect, sourceAspect: portraitAspect)
        #expect(isClose(shown(layout).y, start.y - 0.1))
        let far = LayoutPoint(x: 0, y: 5)
        layout.slideCrop(paneAt: 1, by: far, canvasAspect: portraitAspect, sourceAspect: portraitAspect)
        #expect(isClose(shown(layout).y, 0))
        let back = LayoutPoint(x: 0, y: -0.1)
        layout.slideCrop(paneAt: 1, by: back, canvasAspect: portraitAspect, sourceAspect: portraitAspect)
        #expect(isClose(shown(layout).y, 0.1))
    }

    @Test func slidingAMirroredPictureGoesTheOtherWay() {
        var plain = strip()
        plain.zoomCrop(paneAt: 1, scale: 2)
        var mirrored = plain
        let delta = LayoutPoint(x: 0.1, y: 0)
        plain.slideCrop(paneAt: 1, by: delta, canvasAspect: portraitAspect, sourceAspect: portraitAspect)
        mirrored.slideCrop(
            paneAt: 1,
            by: delta,
            canvasAspect: portraitAspect,
            sourceAspect: portraitAspect,
            mirrored: true
        )
        #expect(isClose(shown(plain).x, 0.2))
        #expect(isClose(shown(mirrored).x, 0.3))
        plain.slideCrop(paneAt: 9, by: delta, canvasAspect: portraitAspect, sourceAspect: portraitAspect)
        #expect(isClose(shown(plain).x, 0.2))
    }

    @Test func resettingTheCropsShowsEverythingAgain() {
        var layout = strip()
        layout.zoomCrop(paneAt: 1, scale: 3)
        layout.panes[1].cropCenter = LayoutPoint(x: 0.2, y: 0.9)
        layout.resetCrops()
        #expect(layout.panes.allSatisfy { $0.cropZoom == 1 && $0.cropCenter == .center })
    }
}
