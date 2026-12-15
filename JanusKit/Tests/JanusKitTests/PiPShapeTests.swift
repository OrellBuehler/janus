import Foundation
@testable import JanusKit
import Testing

struct PiPShapeTests {
    private func pip(_ layout: LayoutState) -> LayoutRect {
        layout.panes[1].frame
    }

    private func aspect(_ layout: LayoutState, _ canvasAspect: Double) -> Double {
        layout.panes[1].pixelAspect(canvasAspect: canvasAspect)
    }

    private func isInsideCanvas(_ rect: LayoutRect) -> Bool {
        rect.x >= -1e-9 && rect.y >= -1e-9 && rect.maxX <= 1 + 1e-9 && rect.maxY <= 1 + 1e-9
    }

    private func longer(_ rect: LayoutRect) -> Double {
        max(rect.width, rect.height)
    }

    @Test(arguments: [portraitAspect, landscapeAspect])
    func defaultPiPKeepsItsShape(canvasAspect: Double) {
        let layout = LayoutState.preset(.pip, canvasAspect: canvasAspect)
        #expect(isClose(pip(layout).width, pip(layout).height))
        #expect(isClose(aspect(layout, canvasAspect), canvasAspect))
        #expect(layout.pipAspect(canvasAspect: canvasAspect) == aspect(layout, canvasAspect))
        #expect(LayoutState.preset(.sideBySide).pipAspect(canvasAspect: canvasAspect) == nil)
    }

    @Test(arguments: [LayoutLimits.pipVerticalAspect, 1, LayoutLimits.pipHorizontalAspect], [
        portraitAspect,
        landscapeAspect,
    ])
    func setAspectProducesThePixelAspect(target: Double, canvasAspect: Double) {
        var layout = LayoutState.preset(.pip, canvasAspect: canvasAspect)
        layout.setPiPAspect(target, canvasAspect: canvasAspect)
        #expect(isClose(aspect(layout, canvasAspect), target, tolerance: 1e-6))
        #expect(isInsideCanvas(pip(layout)))
        #expect(longer(pip(layout)) <= LayoutLimits.pipMaxSize + 1e-9)
        #expect(longer(pip(layout)) >= LayoutLimits.pipMinSize - 1e-9)
    }

    @Test func setAspectKeepsTheCentreAndRoughlyTheArea() {
        var layout = LayoutState.preset(.pip, canvasAspect: portraitAspect)
        layout.movePiP(by: LayoutPoint(x: -0.3, y: -0.4))
        let before = pip(layout)
        layout.setPiPAspect(1, canvasAspect: portraitAspect)
        #expect(isClose(pip(layout).center.x, before.center.x))
        #expect(isClose(pip(layout).center.y, before.center.y))
        #expect(isClose(pip(layout).width * pip(layout).height, before.width * before.height))
    }

    @Test func setAspectLimitsTheLongerSide() {
        var layout = LayoutState.preset(.pip, canvasAspect: portraitAspect)
        layout.setPiPAspect(LayoutLimits.pipHorizontalAspect, canvasAspect: portraitAspect)
        #expect(isClose(longer(pip(layout)), LayoutLimits.pipMaxSize))
        #expect(isClose(aspect(layout, portraitAspect), LayoutLimits.pipHorizontalAspect, tolerance: 1e-6))
    }

    @Test func setAspectClampsToTheAspectLimits() {
        var layout = LayoutState.preset(.pip, canvasAspect: portraitAspect)
        layout.setPiPAspect(10, canvasAspect: portraitAspect)
        #expect(isClose(aspect(layout, portraitAspect), LayoutLimits.pipMaxAspect, tolerance: 1e-6))
        layout.setPiPAspect(0.01, canvasAspect: portraitAspect)
        #expect(isClose(aspect(layout, portraitAspect), LayoutLimits.pipMinAspect, tolerance: 1e-6))
    }

    @Test func setAspectNearTheEdgeStaysInsideTheCanvas() {
        var layout = LayoutState.preset(.pip, canvasAspect: portraitAspect)
        layout.setPiPAspect(LayoutLimits.pipHorizontalAspect, canvasAspect: portraitAspect)
        #expect(isInsideCanvas(pip(layout)))
        layout.movePiP(by: LayoutPoint(x: -1, y: 1))
        layout.setPiPAspect(LayoutLimits.pipVerticalAspect, canvasAspect: portraitAspect)
        #expect(isInsideCanvas(pip(layout)))
    }

    @Test func setAspectIgnoresInvalidInputAndMissingPiP() {
        var layout = LayoutState.preset(.pip)
        let original = layout
        layout.setPiPAspect(0, canvasAspect: portraitAspect)
        layout.setPiPAspect(-1, canvasAspect: portraitAspect)
        layout.setPiPAspect(1, canvasAspect: 0)
        layout.setPiPAspect(.nan, canvasAspect: portraitAspect)
        #expect(layout == original)

        var split = LayoutState.preset(.sideBySide)
        let splitOriginal = split
        split.setPiPAspect(1, canvasAspect: portraitAspect)
        #expect(split == splitOriginal)
    }

    @Test func setAspectLeavesPaneIdentityAndPrimaryAlone() {
        var layout = LayoutState.preset(.pip, primary: .front, canvasAspect: portraitAspect)
        layout.setPiPAspect(1, canvasAspect: portraitAspect)
        #expect(layout.panes[0] == LayoutState.preset(.pip, primary: .front, canvasAspect: portraitAspect).panes[0])
        #expect(layout.panes[1].camera == .back)
        #expect(layout.panes[1].zIndex == 1)
        #expect(layout.primary == .front)
    }

    @Test func resizeKeepsTheAspect() {
        var layout = LayoutState.preset(.pip, canvasAspect: portraitAspect)
        layout.setPiPAspect(1, canvasAspect: portraitAspect)
        let before = aspect(layout, portraitAspect)
        layout.resizePiP(scale: 1.2)
        #expect(isClose(aspect(layout, portraitAspect), before, tolerance: 1e-6))
        layout.resizePiP(scale: 0.6)
        #expect(isClose(aspect(layout, portraitAspect), before, tolerance: 1e-6))
    }

    @Test func resizeLimitsTheLongerSideOfAWidePiP() {
        var layout = LayoutState.preset(.pip, canvasAspect: portraitAspect)
        layout.setPiPAspect(LayoutLimits.pipHorizontalAspect, canvasAspect: portraitAspect)
        let before = aspect(layout, portraitAspect)
        layout.resizePiP(scale: 10)
        #expect(isClose(pip(layout).width, LayoutLimits.pipMaxSize))
        #expect(isClose(aspect(layout, portraitAspect), before, tolerance: 1e-6))
        layout.resizePiP(scale: 0.0001)
        #expect(isClose(longer(pip(layout)), LayoutLimits.pipMinSize))
        #expect(isClose(aspect(layout, portraitAspect), before, tolerance: 1e-6))
        #expect(isInsideCanvas(pip(layout)))
    }

    @Test func resizeLimitsTheLongerSideOfATallPiPOnALandscapeCanvas() {
        var layout = LayoutState.preset(.pip, canvasAspect: landscapeAspect)
        layout.setPiPAspect(LayoutLimits.pipVerticalAspect, canvasAspect: landscapeAspect)
        layout.resizePiP(scale: 10)
        #expect(isClose(pip(layout).height, LayoutLimits.pipMaxSize))
        #expect(pip(layout).width < pip(layout).height)
    }

    @Test func reshapeChangesOnlyTheScaledSide() {
        var layout = LayoutState.preset(.pip, canvasAspect: portraitAspect)
        let before = pip(layout)
        layout.reshapePiP(scaleX: 1.3, scaleY: 1, canvasAspect: portraitAspect)
        #expect(isClose(pip(layout).width, before.width * 1.3))
        #expect(isClose(pip(layout).height, before.height))

        var tall = LayoutState.preset(.pip, canvasAspect: portraitAspect)
        tall.reshapePiP(scaleX: 1, scaleY: 1.1, canvasAspect: portraitAspect)
        #expect(isClose(pip(tall).width, before.width))
        #expect(isClose(pip(tall).height, before.height * 1.1))
    }

    @Test func reshapeKeepsTheCentreWhenThereIsRoom() {
        var layout = LayoutState.preset(.pip, canvasAspect: portraitAspect)
        layout.movePiP(by: LayoutPoint(x: -0.3, y: -0.3))
        let before = pip(layout).center
        layout.reshapePiP(scaleX: 1.2, scaleY: 0.8, canvasAspect: portraitAspect)
        #expect(isClose(pip(layout).center.x, before.x))
        #expect(isClose(pip(layout).center.y, before.y))
    }

    @Test func reshapeWithEqualScalesIsAUniformResize() {
        var reshaped = LayoutState.preset(.pip, canvasAspect: portraitAspect)
        var resized = reshaped
        reshaped.reshapePiP(scaleX: 1.4, scaleY: 1.4, canvasAspect: portraitAspect)
        resized.resizePiP(scale: 1.4)
        #expect(reshaped == resized)
    }

    @Test func reshapeStopsAtTheAspectLimits() {
        var wide = LayoutState.preset(.pip, canvasAspect: portraitAspect)
        wide.reshapePiP(scaleX: 4, scaleY: 1, canvasAspect: portraitAspect)
        #expect(aspect(wide, portraitAspect) <= LayoutLimits.pipMaxAspect + 1e-9)
        #expect(isClose(aspect(wide, portraitAspect), LayoutLimits.pipMaxAspect, tolerance: 1e-6))

        var narrow = LayoutState.preset(.pip, canvasAspect: portraitAspect)
        narrow.reshapePiP(scaleX: 0.2, scaleY: 1, canvasAspect: portraitAspect)
        #expect(isClose(aspect(narrow, portraitAspect), LayoutLimits.pipMinAspect, tolerance: 1e-6))

        var tall = LayoutState.preset(.pip, canvasAspect: portraitAspect)
        tall.reshapePiP(scaleX: 1, scaleY: 5, canvasAspect: portraitAspect)
        #expect(isClose(aspect(tall, portraitAspect), LayoutLimits.pipMinAspect, tolerance: 1e-6))

        var flat = LayoutState.preset(.pip, canvasAspect: portraitAspect)
        flat.reshapePiP(scaleX: 1, scaleY: 0.1, canvasAspect: portraitAspect)
        #expect(isClose(aspect(flat, portraitAspect), LayoutLimits.pipMaxAspect, tolerance: 1e-6))
    }

    @Test func reshapeRespectsTheSizeLimitsAndTheCanvas() {
        var layout = LayoutState.preset(.pip, canvasAspect: portraitAspect)
        layout.reshapePiP(scaleX: 50, scaleY: 50, canvasAspect: portraitAspect)
        #expect(isClose(longer(pip(layout)), LayoutLimits.pipMaxSize))
        #expect(isInsideCanvas(pip(layout)))
        layout.reshapePiP(scaleX: 0.001, scaleY: 0.001, canvasAspect: portraitAspect)
        #expect(isClose(longer(pip(layout)), LayoutLimits.pipMinSize))
        #expect(isInsideCanvas(pip(layout)))
    }

    @Test func reshapeIgnoresInvalidInputAndMissingPiP() {
        var layout = LayoutState.preset(.pip)
        let original = layout
        layout.reshapePiP(scaleX: 0, scaleY: 1, canvasAspect: portraitAspect)
        layout.reshapePiP(scaleX: 1, scaleY: -1, canvasAspect: portraitAspect)
        layout.reshapePiP(scaleX: .nan, scaleY: 1, canvasAspect: portraitAspect)
        layout.reshapePiP(scaleX: 1, scaleY: 1, canvasAspect: 0)
        #expect(layout == original)

        var split = LayoutState.preset(.topBottom)
        let splitOriginal = split
        split.reshapePiP(scaleX: 2, scaleY: 2, canvasAspect: portraitAspect)
        #expect(split == splitOriginal)
    }

    @Test(arguments: [LayoutLimits.pipVerticalAspect, 1, LayoutLimits.pipHorizontalAspect])
    func snapMovesAnAspectNearATargetOntoIt(target: Double) {
        for factor in [0.95, 1.0, 1.08] {
            var layout = LayoutState.preset(.pip, canvasAspect: portraitAspect)
            layout.setPiPAspect(target * factor, canvasAspect: portraitAspect)
            layout.snapPiPAspect(canvasAspect: portraitAspect)
            #expect(isClose(aspect(layout, portraitAspect), target, tolerance: 1e-6))
            #expect(isInsideCanvas(pip(layout)))
        }
    }

    @Test func snapLeavesAnAspectBetweenTargetsAlone() {
        var layout = LayoutState.preset(.pip, canvasAspect: portraitAspect)
        layout.setPiPAspect(1.3, canvasAspect: portraitAspect)
        let before = layout
        layout.snapPiPAspect(canvasAspect: portraitAspect)
        #expect(layout == before)
    }

    @Test func snapPicksTheNearestTarget() {
        var layout = LayoutState.preset(.pip, canvasAspect: portraitAspect)
        layout.setPiPAspect(0.9, canvasAspect: portraitAspect)
        layout.snapPiPAspect(canvasAspect: portraitAspect, tolerance: 0.5)
        #expect(isClose(aspect(layout, portraitAspect), 1, tolerance: 1e-6))
        layout.setPiPAspect(1.5, canvasAspect: portraitAspect)
        layout.snapPiPAspect(canvasAspect: portraitAspect, tolerance: 0.5)
        #expect(isClose(aspect(layout, portraitAspect), LayoutLimits.pipHorizontalAspect, tolerance: 1e-6))
    }

    @Test func snapHonoursTheTolerance() {
        var layout = LayoutState.preset(.pip, canvasAspect: portraitAspect)
        layout.setPiPAspect(1.1, canvasAspect: portraitAspect)
        let before = layout
        layout.snapPiPAspect(canvasAspect: portraitAspect, tolerance: 0.05)
        #expect(layout == before)
        layout.snapPiPAspect(canvasAspect: portraitAspect, tolerance: 0.15)
        #expect(isClose(aspect(layout, portraitAspect), 1, tolerance: 1e-6))
    }

    @Test func snapIsIdempotent() {
        var layout = LayoutState.preset(.pip, canvasAspect: portraitAspect)
        layout.reshapePiP(scaleX: 1.2, scaleY: 1, canvasAspect: portraitAspect)
        layout.snapPiPAspect(canvasAspect: portraitAspect)
        let once = layout
        layout.snapPiPAspect(canvasAspect: portraitAspect)
        #expect(isClose(pip(layout).width, pip(once).width))
        #expect(isClose(pip(layout).height, pip(once).height))
    }

    @Test func snapDoesNothingWithoutPiP() {
        var layout = LayoutState.preset(.sideBySide)
        let original = layout
        layout.snapPiPAspect(canvasAspect: portraitAspect)
        #expect(layout == original)
    }

    @Test(arguments: [portraitAspect, landscapeAspect])
    func cornerSnapAndMoveWorkWithNonSquareFrames(canvasAspect: Double) {
        for target in LayoutLimits.pipSnapAspects {
            var layout = LayoutState.preset(.pip, canvasAspect: canvasAspect)
            layout.setPiPAspect(target, canvasAspect: canvasAspect)
            layout.movePiP(by: LayoutPoint(x: -2, y: -2))
            #expect(pip(layout).x == 0)
            #expect(pip(layout).y == 0)
            layout.snapPiP(canvasAspect: canvasAspect)
            #expect(isClose(pip(layout).x, LayoutLimits.pipMargin))
            #expect(isClose(pip(layout).y, LayoutLimits.pipMargin * canvasAspect))

            layout.movePiP(by: LayoutPoint(x: 2, y: 2))
            #expect(isClose(pip(layout).maxX, 1))
            #expect(isClose(pip(layout).maxY, 1))
            layout.snapPiP(canvasAspect: canvasAspect)
            #expect(isClose(pip(layout).maxX, 1 - LayoutLimits.pipMargin))
            #expect(isClose(pip(layout).maxY, 1 - LayoutLimits.pipMargin * canvasAspect))
            #expect(isClose(aspect(layout, canvasAspect), target, tolerance: 1e-6))
        }
    }

    @Test func randomReshapeSequencesStayValid() {
        var generator = SeededGenerator(state: 7)
        for canvasAspect in [portraitAspect, landscapeAspect] {
            var layout = LayoutState.preset(.pip, canvasAspect: canvasAspect)
            for _ in 0 ..< 500 {
                switch Int.random(in: 0 ..< 5, using: &generator) {
                case 0:
                    layout.reshapePiP(
                        scaleX: Double.random(in: 0.3 ... 3, using: &generator),
                        scaleY: Double.random(in: 0.3 ... 3, using: &generator),
                        canvasAspect: canvasAspect
                    )
                case 1:
                    layout.resizePiP(scale: Double.random(in: 0.3 ... 3, using: &generator))
                case 2:
                    layout.setPiPAspect(Double.random(in: 0.1 ... 5, using: &generator), canvasAspect: canvasAspect)
                case 3:
                    layout.movePiP(by: LayoutPoint(
                        x: Double.random(in: -1 ... 1, using: &generator),
                        y: Double.random(in: -1 ... 1, using: &generator)
                    ))
                default:
                    layout.snapPiPAspect(canvasAspect: canvasAspect)
                    layout.snapPiP(canvasAspect: canvasAspect)
                }
                let frame = pip(layout)
                #expect(isInsideCanvas(frame))
                #expect(longer(frame) <= LayoutLimits.pipMaxSize + 1e-9)
                #expect(longer(frame) >= LayoutLimits.pipMinSize - 1e-9)
                let current = aspect(layout, canvasAspect)
                #expect(current >= LayoutLimits.pipMinAspect - 1e-6)
                #expect(current <= LayoutLimits.pipMaxAspect + 1e-6)
            }
        }
    }

    @Test(arguments: [portraitAspect, landscapeAspect])
    func sourceRectStillFillsANonSquarePane(canvasAspect: Double) {
        var layout = LayoutState.preset(.pip, canvasAspect: canvasAspect)
        layout.setPiPAspect(LayoutLimits.pipHorizontalAspect, canvasAspect: canvasAspect)
        let rect = layout.panes[1].sourceRect(canvasAspect: canvasAspect, sourceAspect: 9.0 / 16.0)
        #expect(isClose(rect.width, 1))
        #expect(rect.height < 1)
    }

    @Test func frontZoomAppliesToTheFrontPaneOnly() {
        let layout = LayoutState.preset(.pip, primary: .back, frontZoom: 2)
        #expect(layout.panes[0].cropZoom == 1)
        #expect(layout.panes[1].cropZoom == 2)
        let swapped = LayoutState.preset(.sideBySide, primary: .front, frontZoom: 2)
        #expect(swapped.panes[0].camera == .front)
        #expect(swapped.panes[0].cropZoom == 2)
        #expect(swapped.panes[1].cropZoom == 1)
        var applied = LayoutState.preset(.topBottom)
        applied.apply(.pip, canvasAspect: portraitAspect, frontZoom: 2)
        #expect(applied == LayoutState.preset(.pip, canvasAspect: portraitAspect, frontZoom: 2))
        #expect(LayoutState.preset(.pip) == LayoutState.preset(.pip, frontZoom: 1))
    }

    @Test func singleLayoutIsNotAffectedByTheFrontZoom() {
        #expect(LayoutState.single(.front).panes[0].cropZoom == 1)
    }
}
