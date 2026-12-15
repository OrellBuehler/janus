import Foundation
@testable import JanusKit
import Testing

struct LayoutPresetTests {
    @Test(arguments: [portraitAspect, landscapeAspect])
    func pipIsPrimaryFullCanvasWithSecondaryBottomRight(aspect: Double) {
        let layout = LayoutState.preset(.pip, primary: .back, canvasAspect: aspect)
        #expect(layout.preset == .pip)
        #expect(layout.primary == .back)
        #expect(layout.panes.count == 2)

        let main = layout.panes[0]
        #expect(main.camera == .back)
        #expect(main.frame == .full)

        let pip = layout.panes[1]
        #expect(pip.camera == .front)
        #expect(pip.zIndex > main.zIndex)
        #expect(isClose(pip.frame.width, LayoutLimits.pipDefaultSize))
        #expect(isClose(pip.frame.height, LayoutLimits.pipDefaultSize))
        #expect(isClose(pip.frame.maxX, 1 - LayoutLimits.pipMargin))
        #expect(isClose(pip.frame.maxY, 1 - LayoutLimits.pipMargin * aspect))
        #expect(pip.cornerRadius == LayoutLimits.pipCornerRadius)
    }

    @Test func pipMarginIsTheSameNumberOfPixelsOnBothAxes() {
        let canvas = Canvas(width: 1080, height: 1920)
        let pip = LayoutState.preset(.pip, canvasAspect: canvas.aspect).panes[1]
        let rightMargin = (1 - pip.frame.maxX) * Double(canvas.width)
        let bottomMargin = (1 - pip.frame.maxY) * Double(canvas.height)
        #expect(isClose(rightMargin, bottomMargin, tolerance: 1e-6))
    }

    @Test func frontPrimaryPutsBackInThePip() {
        let pip = LayoutState.preset(.pip, primary: .front)
        #expect(pip.primary == .front)
        #expect(pip.panes[0].camera == .front)
        #expect(pip.panes[1].camera == .back)

        let sideBySide = LayoutState.preset(.sideBySide, primary: .front)
        #expect(sideBySide.panes[0].camera == .front)
        #expect(sideBySide.panes[1].camera == .back)
    }

    @Test func sideBySideSplitsLeftRightEvenly() {
        let layout = LayoutState.preset(.sideBySide, primary: .back)
        #expect(layout.preset == .sideBySide)
        #expect(layout.panes[0].camera == .back)
        #expect(layout.panes[0].frame == LayoutRect(x: 0, y: 0, width: 0.5, height: 1))
        #expect(layout.panes[1].camera == .front)
        #expect(layout.panes[1].frame == LayoutRect(x: 0.5, y: 0, width: 0.5, height: 1))
    }

    @Test func topBottomSplitsTopBottomEvenly() {
        let layout = LayoutState.preset(.topBottom, primary: .back)
        #expect(layout.preset == .topBottom)
        #expect(layout.panes[0].camera == .back)
        #expect(layout.panes[0].frame == LayoutRect(x: 0, y: 0, width: 1, height: 0.5))
        #expect(layout.panes[1].camera == .front)
        #expect(layout.panes[1].frame == LayoutRect(x: 0, y: 0.5, width: 1, height: 0.5))
    }

    @Test(arguments: LayoutPreset.allCases, [portraitAspect, landscapeAspect])
    func coordinatesAreNormalised(preset: LayoutPreset, aspect: Double) {
        let layout = LayoutState.preset(preset, canvasAspect: aspect)
        for pane in layout.panes {
            #expect(pane.frame.x >= 0)
            #expect(pane.frame.y >= 0)
            #expect(pane.frame.width > 0)
            #expect(pane.frame.height > 0)
            #expect(pane.frame.maxX <= 1 + 1e-9)
            #expect(pane.frame.maxY <= 1 + 1e-9)
            #expect(pane.cropZoom == 1)
            #expect(pane.cropCenter == .center)
        }
    }

    @Test func presetsStartWithoutCropAndDefaultToBackPrimary() {
        let layout = LayoutState.preset(.pip)
        #expect(layout.primary == .back)
        #expect(layout.panes.allSatisfy { $0.cropZoom == 1 && $0.cropCenter == .center })
    }

    @Test func applyKeepsPrimaryAndRebuildsPanes() {
        var layout = LayoutState.preset(.pip, primary: .front)
        layout.movePiP(by: LayoutPoint(x: -0.5, y: -0.5))
        layout.apply(.sideBySide, canvasAspect: portraitAspect)
        #expect(layout == LayoutState.preset(.sideBySide, primary: .front, canvasAspect: portraitAspect))

        layout.apply(.pip, canvasAspect: landscapeAspect)
        #expect(layout == LayoutState.preset(.pip, primary: .front, canvasAspect: landscapeAspect))
    }

    @Test func pipIndexAndSortedPanes() {
        let pip = LayoutState.preset(.pip)
        #expect(pip.pipIndex == 1)
        #expect(pip.sortedPanes.map(\.camera) == [.back, .front])

        #expect(LayoutState.preset(.sideBySide).pipIndex == nil)
        #expect(LayoutState.preset(.topBottom).pipIndex == nil)
    }

    @Test func sortedPanesOrdersByZIndex() {
        var layout = LayoutState.preset(.pip)
        layout.panes.swapAt(0, 1)
        #expect(layout.sortedPanes.map(\.zIndex) == [0, 1])
    }

    @Test func paneIndexForCamera() {
        let layout = LayoutState.preset(.pip, primary: .front)
        #expect(layout.paneIndex(for: .front) == 0)
        #expect(layout.paneIndex(for: .back) == 1)

        let single = LayoutState(preset: .pip, primary: .back, panes: [Pane(camera: .back, frame: .full)])
        #expect(single.paneIndex(for: .front) == nil)
    }

    @Test func layoutStateRoundTripsThroughJSON() throws {
        var layout = LayoutState.preset(.pip, primary: .front, canvasAspect: portraitAspect)
        layout.zoomCrop(paneAt: 0, scale: 2)
        layout.panCrop(paneAt: 0, by: LayoutPoint(x: 0.125, y: -0.25))
        let decoded = try JSONDecoder().decode(LayoutState.self, from: JSONEncoder().encode(layout))
        #expect(decoded == layout)
    }
}

struct PiPGestureTests {
    private func pip(_ layout: LayoutState) -> LayoutRect {
        layout.panes[1].frame
    }

    private func isInsideCanvas(_ rect: LayoutRect) -> Bool {
        rect.x >= -1e-9 && rect.y >= -1e-9 && rect.maxX <= 1 + 1e-9 && rect.maxY <= 1 + 1e-9
    }

    @Test func resizeScalesWidth() {
        var layout = LayoutState.preset(.pip)
        layout.resizePiP(scale: 1.5)
        #expect(isClose(pip(layout).width, 0.45))
        #expect(isClose(pip(layout).height, 0.45))
        layout.resizePiP(scale: 0.5)
        #expect(isClose(pip(layout).width, 0.225))
    }

    @Test func resizeClampsToFifteenAndFiftyPercentOfCanvasWidth() {
        var layout = LayoutState.preset(.pip)
        layout.resizePiP(scale: 100)
        #expect(pip(layout).width == LayoutLimits.pipMaxSize)
        #expect(pip(layout).width == 0.5)
        layout.resizePiP(scale: 0.001)
        #expect(pip(layout).width == LayoutLimits.pipMinSize)
        #expect(pip(layout).width == 0.15)
    }

    @Test func resizeKeepsCentreWhenThereIsRoom() {
        var layout = LayoutState.preset(.pip)
        layout.movePiP(by: LayoutPoint(x: -0.3, y: -0.3))
        let before = pip(layout).center
        layout.resizePiP(scale: 1.4)
        #expect(isClose(pip(layout).center.x, before.x))
        #expect(isClose(pip(layout).center.y, before.y))
    }

    @Test func resizeNearEdgeStaysInsideCanvas() {
        var layout = LayoutState.preset(.pip)
        layout.resizePiP(scale: 100)
        #expect(isInsideCanvas(pip(layout)))
        #expect(isClose(pip(layout).maxX, 1))
        #expect(isClose(pip(layout).maxY, 1))

        var topLeft = LayoutState.preset(.pip)
        topLeft.movePiP(by: LayoutPoint(x: -1, y: -1))
        topLeft.resizePiP(scale: 100)
        #expect(isInsideCanvas(pip(topLeft)))
        #expect(pip(topLeft).x >= 0)
        #expect(pip(topLeft).y >= 0)
    }

    @Test func resizeIgnoresNonPositiveScale() {
        var layout = LayoutState.preset(.pip)
        let original = layout
        layout.resizePiP(scale: 0)
        layout.resizePiP(scale: -2)
        layout.resizePiP(scale: .nan)
        #expect(layout == original)
    }

    @Test(arguments: [LayoutPreset.sideBySide, .topBottom])
    func resizeAndMoveDoNothingWithoutPip(preset: LayoutPreset) {
        var layout = LayoutState.preset(preset)
        let original = layout
        layout.resizePiP(scale: 2)
        layout.movePiP(by: LayoutPoint(x: 0.1, y: 0.1))
        layout.snapPiP(canvasAspect: portraitAspect)
        #expect(layout == original)
    }

    @Test func moveShiftsPipWithinCanvas() {
        var layout = LayoutState.preset(.pip)
        let start = pip(layout)
        layout.movePiP(by: LayoutPoint(x: -0.1, y: -0.2))
        #expect(isClose(pip(layout).x, start.x - 0.1))
        #expect(isClose(pip(layout).y, start.y - 0.2))
        #expect(pip(layout).width == start.width)
        #expect(pip(layout).height == start.height)
    }

    @Test func moveClampsInsideCanvas() {
        var layout = LayoutState.preset(.pip)
        layout.movePiP(by: LayoutPoint(x: 5, y: 5))
        #expect(isClose(pip(layout).maxX, 1))
        #expect(isClose(pip(layout).maxY, 1))

        layout.movePiP(by: LayoutPoint(x: -10, y: -10))
        #expect(pip(layout).x == 0)
        #expect(pip(layout).y == 0)
    }

    @Test func moveLeavesPrimaryPaneAlone() {
        var layout = LayoutState.preset(.pip)
        layout.movePiP(by: LayoutPoint(x: -0.4, y: -0.4))
        layout.resizePiP(scale: 1.2)
        #expect(layout.panes[0] == LayoutState.preset(.pip).panes[0])
    }

    @Test(arguments: [portraitAspect, landscapeAspect])
    func snapFromDefaultPositionIsIdempotent(aspect: Double) {
        let preset = LayoutState.preset(.pip, canvasAspect: aspect)
        var layout = preset
        layout.snapPiP(canvasAspect: aspect)
        #expect(isClose(pip(layout).x, pip(preset).x))
        #expect(isClose(pip(layout).y, pip(preset).y))
    }

    private enum Corner: CaseIterable {
        case topLeft, topRight, bottomLeft, bottomRight

        var isLeft: Bool {
            self == .topLeft || self == .bottomLeft
        }

        var isTop: Bool {
            self == .topLeft || self == .topRight
        }
    }

    @Test(arguments: Corner.allCases, [portraitAspect, landscapeAspect])
    private func snapGoesToNearestCornerHonouringMarginWithoutInsets(corner: Corner, aspect: Double) {
        var layout = LayoutState.preset(.pip, canvasAspect: aspect)
        let centerX = corner.isLeft ? 0.3 : 0.7
        let centerY = corner.isTop ? 0.35 : 0.65
        layout.panes[1].frame = LayoutRect(x: centerX - 0.15, y: centerY - 0.15, width: 0.3, height: 0.3)
        layout.snapPiP(canvasAspect: aspect)

        let marginX = LayoutLimits.pipMargin
        let marginY = LayoutLimits.pipMargin * aspect
        let frame = pip(layout)
        #expect(isClose(frame.x, corner.isLeft ? marginX : 1 - marginX - 0.3))
        #expect(isClose(frame.y, corner.isTop ? marginY : 1 - marginY - 0.3))
        #expect(frame.width == 0.3)
        #expect(frame.height == 0.3)
        #expect(isInsideCanvas(frame))
    }

    @Test(arguments: Corner.allCases, [portraitAspect, landscapeAspect])
    private func snapHonoursSafeAreaInsets(corner: Corner, aspect: Double) {
        let insets = LayoutInsets(top: 0.06, left: 0.02, bottom: 0.04, right: 0.03)
        var layout = LayoutState.preset(.pip, canvasAspect: aspect)
        let centerX = corner.isLeft ? 0.25 : 0.75
        let centerY = corner.isTop ? 0.25 : 0.75
        layout.panes[1].frame = LayoutRect(x: centerX - 0.15, y: centerY - 0.15, width: 0.3, height: 0.3)
        layout.snapPiP(canvasAspect: aspect, insets: insets)

        let marginX = LayoutLimits.pipMargin
        let marginY = LayoutLimits.pipMargin * aspect
        let frame = pip(layout)
        #expect(isClose(frame.x, corner.isLeft ? insets.left + marginX : 1 - insets.right - marginX - 0.3))
        #expect(isClose(frame.y, corner.isTop ? insets.top + marginY : 1 - insets.bottom - marginY - 0.3))
        #expect(isInsideCanvas(frame))
    }

    @Test func snapPicksTheNearerCornerPerAxisIndependently() {
        var layout = LayoutState.preset(.pip)
        layout.panes[1].frame = LayoutRect(x: 0.05, y: 0.6, width: 0.3, height: 0.3)
        layout.snapPiP(canvasAspect: portraitAspect)
        #expect(isClose(pip(layout).x, LayoutLimits.pipMargin))
        #expect(isClose(pip(layout).maxY, 1 - LayoutLimits.pipMargin * portraitAspect))
    }

    @Test func aDroppedPiPStaysWhereItIsAwayFromTheEdges() {
        var layout = LayoutState.preset(.pip)
        let frame = LayoutRect(x: 0.33, y: 0.4, width: 0.3, height: 0.2)
        layout.panes[1].frame = frame
        layout.snapPiP(canvasAspect: portraitAspect, within: LayoutLimits.pipAttachDistance)
        #expect(pip(layout) == frame)
    }

    @Test func aDroppedPiPAttachesToACornerNearby() {
        var layout = LayoutState.preset(.pip)
        layout.panes[1].frame = LayoutRect(x: 0.01, y: 0.77, width: 0.3, height: 0.2)
        layout.snapPiP(canvasAspect: portraitAspect, within: LayoutLimits.pipAttachDistance)
        #expect(isClose(pip(layout).x, LayoutLimits.pipMargin))
        #expect(isClose(pip(layout).maxY, 1 - LayoutLimits.pipMargin * portraitAspect))
    }

    @Test func aDroppedPiPAttachesToOneEdgeOnly() {
        var layout = LayoutState.preset(.pip)
        layout.panes[1].frame = LayoutRect(x: 0.66, y: 0.4, width: 0.3, height: 0.2)
        let insets = LayoutInsets(right: 0.02)
        layout.snapPiP(canvasAspect: portraitAspect, insets: insets, within: LayoutLimits.pipAttachDistance)
        #expect(isClose(pip(layout).maxX, 1 - 0.02 - LayoutLimits.pipMargin))
        #expect(pip(layout).y == 0.4)
    }

    @Test func snapKeepsSizeAndPaneIdentity() {
        var layout = LayoutState.preset(.pip)
        layout.resizePiP(scale: 1.3)
        layout.movePiP(by: LayoutPoint(x: -0.4, y: -0.4))
        let before = layout.panes[1]
        layout.snapPiP(canvasAspect: portraitAspect)
        let after = layout.panes[1]
        #expect(after.frame.width == before.frame.width)
        #expect(after.frame.height == before.frame.height)
        #expect(after.camera == before.camera)
        #expect(after.zIndex == before.zIndex)
        #expect(after.cornerRadius == before.cornerRadius)
    }

    @Test func randomGestureSequencesAlwaysStayInsideCanvas() {
        var generator = SeededGenerator(state: 42)
        var layout = LayoutState.preset(.pip)
        for step in 0 ..< 1000 {
            switch Int.random(in: 0 ..< 3, using: &generator) {
            case 0:
                let delta = LayoutPoint(
                    x: Double.random(in: -1 ... 1, using: &generator),
                    y: Double.random(in: -1 ... 1, using: &generator)
                )
                layout.movePiP(by: delta)
            case 1:
                layout.resizePiP(scale: Double.random(in: 0.1 ... 5, using: &generator))
            default:
                let aspect = Bool.random(using: &generator) ? portraitAspect : landscapeAspect
                let insets = LayoutInsets(
                    top: Double.random(in: 0 ... 0.05, using: &generator),
                    left: Double.random(in: 0 ... 0.05, using: &generator),
                    bottom: Double.random(in: 0 ... 0.05, using: &generator),
                    right: Double.random(in: 0 ... 0.05, using: &generator)
                )
                layout.snapPiP(canvasAspect: aspect, insets: insets)
            }
            let frame = pip(layout)
            #expect(isInsideCanvas(frame), "step \(step): \(frame)")
            #expect(frame.width >= LayoutLimits.pipMinSize - 1e-9, "step \(step)")
            #expect(frame.width <= LayoutLimits.pipMaxSize + 1e-9, "step \(step)")
        }
    }
}

struct DividerTests {
    @Test(arguments: [LayoutPreset.sideBySide, .topBottom])
    func dividerFractionStartsAtHalf(preset: LayoutPreset) {
        #expect(LayoutState.preset(preset).dividerFraction == 0.5)
    }

    @Test func pipHasNoDivider() {
        #expect(LayoutState.preset(.pip).dividerFraction == nil)
    }

    @Test func setDividerMovesSideBySideSplit() {
        var layout = LayoutState.preset(.sideBySide)
        layout.setDivider(0.4)
        #expect(layout.dividerFraction == 0.4)
        #expect(layout.panes[0].frame == LayoutRect(x: 0, y: 0, width: 0.4, height: 1))
        #expect(isClose(layout.panes[1].frame.x, 0.4))
        #expect(isClose(layout.panes[1].frame.width, 0.6))
        #expect(layout.panes[1].frame.height == 1)
    }

    @Test func setDividerMovesTopBottomSplit() {
        var layout = LayoutState.preset(.topBottom)
        layout.setDivider(0.6)
        #expect(layout.dividerFraction == 0.6)
        #expect(layout.panes[0].frame == LayoutRect(x: 0, y: 0, width: 1, height: 0.6))
        #expect(isClose(layout.panes[1].frame.y, 0.6))
        #expect(isClose(layout.panes[1].frame.height, 0.4))
        #expect(layout.panes[1].frame.width == 1)
    }

    @Test(arguments: [LayoutPreset.sideBySide, .topBottom])
    func dividerClampsToThirtySeventy(preset: LayoutPreset) {
        var layout = LayoutState.preset(preset)
        layout.setDivider(0.05)
        #expect(layout.dividerFraction == 0.3)
        layout.setDivider(0.95)
        #expect(layout.dividerFraction == 0.7)
        layout.setDivider(-4)
        #expect(layout.dividerFraction == LayoutLimits.dividerMin)
        layout.setDivider(4)
        #expect(layout.dividerFraction == LayoutLimits.dividerMax)
        layout.setDivider(0.3)
        #expect(layout.dividerFraction == 0.3)
        layout.setDivider(0.7)
        #expect(layout.dividerFraction == 0.7)
    }

    @Test(arguments: [LayoutPreset.sideBySide, .topBottom])
    func panesAlwaysTileTheCanvasExactly(preset: LayoutPreset) {
        var layout = LayoutState.preset(preset)
        for step in -20 ... 120 {
            layout.setDivider(Double(step) / 100)
            let first = layout.panes[0].frame
            let second = layout.panes[1].frame
            if preset == .sideBySide {
                #expect(first.x == 0 && first.y == 0 && first.height == 1)
                #expect(first.maxX == second.x, "step \(step)")
                #expect(second.maxX == 1, "step \(step)")
                #expect(second.y == 0 && second.height == 1)
                #expect(first.width + second.width == 1, "step \(step)")
            } else {
                #expect(first.x == 0 && first.y == 0 && first.width == 1)
                #expect(first.maxY == second.y, "step \(step)")
                #expect(second.maxY == 1, "step \(step)")
                #expect(second.x == 0 && second.width == 1)
                #expect(first.height + second.height == 1, "step \(step)")
            }
        }
    }

    @Test func setDividerKeepsCamerasAndCrops() {
        var layout = LayoutState.preset(.sideBySide, primary: .front)
        layout.zoomCrop(paneAt: 1, scale: 2)
        layout.setDivider(0.35)
        #expect(layout.panes.map(\.camera) == [.front, .back])
        #expect(layout.panes[1].cropZoom == 2)
        #expect(layout.primary == .front)
    }

    @Test func setDividerDoesNothingInPip() {
        var layout = LayoutState.preset(.pip)
        let original = layout
        layout.setDivider(0.4)
        #expect(layout == original)
    }

    @Test func isNearDividerSideBySideUsesHorizontalDistance() {
        let layout = LayoutState.preset(.sideBySide)
        #expect(layout.isNearDivider(LayoutPoint(x: 0.5, y: 0.1)))
        #expect(layout.isNearDivider(LayoutPoint(x: 0.53, y: 0.9)))
        #expect(layout.isNearDivider(LayoutPoint(x: 0.47, y: 0.5)))
        #expect(!layout.isNearDivider(LayoutPoint(x: 0.56, y: 0.5)))
        #expect(!layout.isNearDivider(LayoutPoint(x: 0.1, y: 0.5)))
    }

    @Test func isNearDividerTopBottomUsesVerticalDistance() {
        let layout = LayoutState.preset(.topBottom)
        #expect(layout.isNearDivider(LayoutPoint(x: 0.1, y: 0.5)))
        #expect(layout.isNearDivider(LayoutPoint(x: 0.9, y: 0.52)))
        #expect(!layout.isNearDivider(LayoutPoint(x: 0.5, y: 0.1)))
        #expect(!layout.isNearDivider(LayoutPoint(x: 0.5, y: 0.6)))
    }

    @Test func isNearDividerHonoursToleranceAndMovedDivider() {
        var layout = LayoutState.preset(.sideBySide)
        #expect(!layout.isNearDivider(LayoutPoint(x: 0.6, y: 0.5)))
        #expect(layout.isNearDivider(LayoutPoint(x: 0.6, y: 0.5), tolerance: 0.1))
        layout.setDivider(0.3)
        #expect(layout.isNearDivider(LayoutPoint(x: 0.3, y: 0.5)))
        #expect(!layout.isNearDivider(LayoutPoint(x: 0.5, y: 0.5)))
    }

    @Test func isNearDividerIsFalseForPip() {
        let layout = LayoutState.preset(.pip)
        #expect(!layout.isNearDivider(LayoutPoint(x: 0.5, y: 0.5)))
        #expect(!layout.isNearDivider(LayoutPoint(x: 0.5, y: 0.5), tolerance: 1))
    }
}

struct SwapTests {
    private func croppedLayout(_ preset: LayoutPreset) -> LayoutState {
        var layout = LayoutState.preset(preset)
        layout.zoomCrop(paneAt: 0, scale: 2)
        layout.panCrop(paneAt: 0, by: LayoutPoint(x: -0.2, y: 0.1))
        layout.zoomCrop(paneAt: 1, scale: 3)
        layout.panCrop(paneAt: 1, by: LayoutPoint(x: 0.3, y: -0.3))
        return layout
    }

    @Test(arguments: LayoutPreset.allCases)
    func swapExchangesCamerasAndCropsButNotFrames(preset: LayoutPreset) {
        let before = croppedLayout(preset)
        var layout = before
        layout.swap()

        #expect(layout.primary == before.primary.other)
        for index in 0 ..< 2 {
            let other = 1 - index
            #expect(layout.panes[index].camera == before.panes[other].camera)
            #expect(layout.panes[index].cropZoom == before.panes[other].cropZoom)
            #expect(layout.panes[index].cropCenter == before.panes[other].cropCenter)
            #expect(layout.panes[index].frame == before.panes[index].frame)
            #expect(layout.panes[index].zIndex == before.panes[index].zIndex)
            #expect(layout.panes[index].cornerRadius == before.panes[index].cornerRadius)
        }
        #expect(layout.preset == before.preset)
    }

    @Test(arguments: LayoutPreset.allCases)
    func swapTwiceIsIdentity(preset: LayoutPreset) {
        let before = croppedLayout(preset)
        var layout = before
        layout.swap()
        #expect(layout != before)
        layout.swap()
        #expect(layout == before)
    }

    @Test func swapKeepsPrimaryInTheFirstPane() {
        var layout = LayoutState.preset(.pip, primary: .back)
        layout.swap()
        #expect(layout.primary == .front)
        #expect(layout.panes[0].camera == layout.primary)
        #expect(layout.panes[0].frame == .full)
        #expect(layout.panes[1].camera == .back)
    }

    @Test func swapIgnoresLayoutsWithoutExactlyTwoPanes() {
        var layout = LayoutState(preset: .pip, primary: .back, panes: [Pane(camera: .back, frame: .full)])
        let original = layout
        layout.swap()
        #expect(layout == original)
    }
}

struct PaneLookupTests {
    @Test func pipWinsOverPrimaryWhereTheyOverlap() {
        let layout = LayoutState.preset(.pip)
        let pip = layout.panes[1].frame
        #expect(layout.paneIndex(at: pip.center) == 1)
        #expect(layout.paneIndex(at: LayoutPoint(x: 0.1, y: 0.1)) == 0)
        #expect(layout.paneIndex(at: LayoutPoint(x: pip.x - 0.01, y: pip.center.y)) == 0)
    }

    @Test func zIndexDecidesRegardlessOfArrayOrder() {
        var layout = LayoutState.preset(.pip)
        layout.panes.reverse()
        #expect(layout.paneIndex(at: layout.panes[0].frame.center) == 0)
        #expect(layout.panes[0].camera == .front)
        #expect(layout.paneIndex(at: LayoutPoint(x: 0.1, y: 0.1)) == 1)
    }

    @Test func overlappingPanesReturnHighestZIndex() {
        let layout = LayoutState(
            preset: .pip,
            primary: .back,
            panes: [
                Pane(camera: .back, frame: .full, zIndex: 5),
                Pane(camera: .front, frame: LayoutRect(x: 0.5, y: 0.5, width: 0.3, height: 0.3), zIndex: 1),
            ]
        )
        #expect(layout.paneIndex(at: LayoutPoint(x: 0.6, y: 0.6)) == 0)
    }

    @Test func sideBySideAndTopBottomHitTestPanes() {
        let sideBySide = LayoutState.preset(.sideBySide)
        #expect(sideBySide.paneIndex(at: LayoutPoint(x: 0.2, y: 0.8)) == 0)
        #expect(sideBySide.paneIndex(at: LayoutPoint(x: 0.8, y: 0.2)) == 1)

        let topBottom = LayoutState.preset(.topBottom)
        #expect(topBottom.paneIndex(at: LayoutPoint(x: 0.9, y: 0.2)) == 0)
        #expect(topBottom.paneIndex(at: LayoutPoint(x: 0.1, y: 0.8)) == 1)
    }

    @Test func pointsOutsideTheCanvasHitNothing() {
        #expect(LayoutState.preset(.sideBySide).paneIndex(at: LayoutPoint(x: 1.2, y: 0.5)) == nil)
        #expect(LayoutState.preset(.pip).paneIndex(at: LayoutPoint(x: -0.1, y: 0.5)) == nil)
    }
}

struct CropTests {
    @Test func zoomMultipliesAndClampsBetweenOneAndFour() {
        var layout = LayoutState.preset(.sideBySide)
        layout.zoomCrop(paneAt: 0, scale: 2)
        #expect(layout.panes[0].cropZoom == 2)
        layout.zoomCrop(paneAt: 0, scale: 1.5)
        #expect(layout.panes[0].cropZoom == 3)
        layout.zoomCrop(paneAt: 0, scale: 10)
        #expect(layout.panes[0].cropZoom == LayoutLimits.maxCropZoom)
        #expect(layout.panes[0].cropZoom == 4)
        layout.zoomCrop(paneAt: 0, scale: 0.001)
        #expect(layout.panes[0].cropZoom == 1)
        #expect(layout.panes[1].cropZoom == 1)
    }

    @Test func zoomIgnoresInvalidInput() {
        var layout = LayoutState.preset(.sideBySide)
        let original = layout
        layout.zoomCrop(paneAt: 2, scale: 2)
        layout.zoomCrop(paneAt: -1, scale: 2)
        layout.zoomCrop(paneAt: 0, scale: 0)
        layout.zoomCrop(paneAt: 0, scale: -1)
        #expect(layout == original)
    }

    @Test func panMovesAndClampsCentre() {
        var layout = LayoutState.preset(.topBottom)
        layout.panCrop(paneAt: 1, by: LayoutPoint(x: 0.25, y: -0.25))
        #expect(layout.panes[1].cropCenter == LayoutPoint(x: 0.75, y: 0.25))
        layout.panCrop(paneAt: 1, by: LayoutPoint(x: 5, y: -5))
        #expect(layout.panes[1].cropCenter == LayoutPoint(x: 1, y: 0))
        layout.panCrop(paneAt: 1, by: LayoutPoint(x: -5, y: 5))
        #expect(layout.panes[1].cropCenter == LayoutPoint(x: 0, y: 1))
        #expect(layout.panes[0].cropCenter == .center)
    }

    @Test func panIgnoresInvalidIndex() {
        var layout = LayoutState.preset(.topBottom)
        let original = layout
        layout.panCrop(paneAt: 7, by: LayoutPoint(x: 0.5, y: 0.5))
        layout.panCrop(paneAt: -1, by: LayoutPoint(x: 0.5, y: 0.5))
        #expect(layout == original)
    }
}

struct SourceRectTests {
    private let sourceAspects = [portraitAspect, landscapeAspect, 3.0 / 4.0, 4.0 / 3.0, 1]

    @Test func pixelAspectFollowsFrameAndCanvas() {
        let layout = LayoutState.preset(.pip, canvasAspect: portraitAspect)
        #expect(isClose(layout.panes[0].pixelAspect(canvasAspect: portraitAspect), portraitAspect))
        #expect(isClose(layout.panes[1].pixelAspect(canvasAspect: portraitAspect), portraitAspect))

        let sideBySide = LayoutState.preset(.sideBySide)
        #expect(isClose(sideBySide.panes[0].pixelAspect(canvasAspect: portraitAspect), portraitAspect / 2))
        let topBottom = LayoutState.preset(.topBottom)
        #expect(isClose(topBottom.panes[0].pixelAspect(canvasAspect: portraitAspect), portraitAspect * 2))
    }

    @Test func matchingAspectUsesWholeSource() {
        let pane = Pane(camera: .back, frame: .full)
        let rect = pane.sourceRect(canvasAspect: portraitAspect, sourceAspect: portraitAspect)
        #expect(isClose(rect.x, 0) && isClose(rect.y, 0))
        #expect(isClose(rect.width, 1) && isClose(rect.height, 1))
    }

    @Test func wideSourceIsCroppedHorizontally() {
        let pane = Pane(camera: .back, frame: .full)
        let rect = pane.sourceRect(canvasAspect: portraitAspect, sourceAspect: landscapeAspect)
        #expect(isClose(rect.height, 1))
        #expect(isClose(rect.width, portraitAspect / landscapeAspect))
        #expect(isClose(rect.center.x, 0.5))
    }

    @Test func tallSourceIsCroppedVertically() {
        let pane = Pane(camera: .back, frame: .full)
        let rect = pane.sourceRect(canvasAspect: landscapeAspect, sourceAspect: portraitAspect)
        #expect(isClose(rect.width, 1))
        #expect(isClose(rect.height, portraitAspect / landscapeAspect))
        #expect(isClose(rect.center.y, 0.5))
    }

    @Test func neverDistortsStaysInsideSourceAndFillsThePane() {
        for preset in LayoutPreset.allCases {
            for canvasAspect in [portraitAspect, landscapeAspect] {
                for sourceAspect in sourceAspects {
                    for zoom in [1.0, 1.7, 4.0] {
                        for center in [LayoutPoint.center, LayoutPoint(x: 0, y: 0), LayoutPoint(x: 1, y: 1)] {
                            var layout = LayoutState.preset(preset, canvasAspect: canvasAspect)
                            for index in layout.panes.indices {
                                layout.panes[index].cropZoom = zoom
                                layout.panes[index].cropCenter = center
                            }
                            for pane in layout.panes {
                                let rect = pane.sourceRect(canvasAspect: canvasAspect, sourceAspect: sourceAspect)
                                let context = "\(preset) canvas \(canvasAspect) source \(sourceAspect) zoom \(zoom)"
                                #expect(rect.x >= -1e-9 && rect.y >= -1e-9, "\(context)")
                                #expect(rect.maxX <= 1 + 1e-9 && rect.maxY <= 1 + 1e-9, "\(context)")
                                #expect(rect.width > 0 && rect.height > 0, "\(context)")
                                let resulting = rect.width * sourceAspect / rect.height
                                #expect(
                                    isClose(resulting, pane.pixelAspect(canvasAspect: canvasAspect)),
                                    "\(context): \(resulting)"
                                )
                                #expect(isClose(max(rect.width, rect.height) * zoom, 1), "\(context)")
                            }
                        }
                    }
                }
            }
        }
    }

    @Test func zoomShrinksTheRectProportionally() {
        var pane = Pane(camera: .back, frame: LayoutRect(x: 0, y: 0, width: 0.5, height: 1))
        let base = pane.sourceRect(canvasAspect: portraitAspect, sourceAspect: landscapeAspect)
        pane.cropZoom = 2
        let zoomed = pane.sourceRect(canvasAspect: portraitAspect, sourceAspect: landscapeAspect)
        #expect(isClose(zoomed.width, base.width / 2))
        #expect(isClose(zoomed.height, base.height / 2))
        pane.cropZoom = 4
        let maxZoomed = pane.sourceRect(canvasAspect: portraitAspect, sourceAspect: landscapeAspect)
        #expect(isClose(maxZoomed.width, base.width / 4))
        #expect(maxZoomed.width < zoomed.width)
    }

    @Test func zoomBelowOneIsTreatedAsOne() {
        var pane = Pane(camera: .back, frame: .full)
        let base = pane.sourceRect(canvasAspect: portraitAspect, sourceAspect: portraitAspect)
        pane.cropZoom = 0.25
        #expect(pane.sourceRect(canvasAspect: portraitAspect, sourceAspect: portraitAspect) == base)
    }

    @Test func zoomedRectFollowsCropCentre() {
        var pane = Pane(camera: .back, frame: .full, cropZoom: 2, cropCenter: LayoutPoint(x: 0.4, y: 0.6))
        let rect = pane.sourceRect(canvasAspect: portraitAspect, sourceAspect: portraitAspect)
        #expect(isClose(rect.width, 0.5) && isClose(rect.height, 0.5))
        #expect(isClose(rect.center.x, 0.4))
        #expect(isClose(rect.center.y, 0.6))

        pane.cropCenter = LayoutPoint(x: 0.5, y: 0.5)
        #expect(pane.sourceRect(canvasAspect: portraitAspect, sourceAspect: portraitAspect)
            == LayoutRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5))
    }

    @Test func centreIsClampedSoTheRectNeverLeavesTheSource() {
        var pane = Pane(camera: .back, frame: .full, cropZoom: 2)
        pane.cropCenter = LayoutPoint(x: 0, y: 0)
        var rect = pane.sourceRect(canvasAspect: portraitAspect, sourceAspect: portraitAspect)
        #expect(rect == LayoutRect(x: 0, y: 0, width: 0.5, height: 0.5))

        pane.cropCenter = LayoutPoint(x: 1, y: 1)
        rect = pane.sourceRect(canvasAspect: portraitAspect, sourceAspect: portraitAspect)
        #expect(rect == LayoutRect(x: 0.5, y: 0.5, width: 0.5, height: 0.5))

        pane.cropCenter = LayoutPoint(x: 7, y: -7)
        rect = pane.sourceRect(canvasAspect: portraitAspect, sourceAspect: portraitAspect)
        #expect(rect == LayoutRect(x: 0.5, y: 0, width: 0.5, height: 0.5))
    }

    @Test func cropCentreOnlyMovesAlongTheCroppedAxisWithoutZoom() {
        var pane = Pane(camera: .back, frame: .full, cropCenter: LayoutPoint(x: 0, y: 0))
        var rect = pane.sourceRect(canvasAspect: portraitAspect, sourceAspect: landscapeAspect)
        #expect(rect.x == 0 && rect.y == 0)

        pane.cropCenter = LayoutPoint(x: 1, y: 1)
        rect = pane.sourceRect(canvasAspect: portraitAspect, sourceAspect: landscapeAspect)
        #expect(isClose(rect.maxX, 1))
        #expect(rect.y == 0)
        #expect(isClose(rect.height, 1))
    }

    @Test func draggingACornerKeepsTheOppositeOne() {
        let aspect = 9.0 / 16.0
        var layout = LayoutState.preset(.pip, canvasAspect: aspect)
        let before = layout.panes[1].frame
        #expect(layout.pipResizeCorner == .topLeft)
        layout.resizePiP(corner: .topLeft, by: LayoutPoint(x: -0.1, y: -0.05), canvasAspect: aspect)
        let after = layout.panes[1].frame
        #expect(abs(after.maxX - before.maxX) < 1e-9)
        #expect(abs(after.maxY - before.maxY) < 1e-9)
        #expect(abs(after.width - (before.width + 0.1)) < 1e-9)
        #expect(abs(after.height - (before.height + 0.05)) < 1e-9)
        layout.resizePiP(corner: .topLeft, by: LayoutPoint(x: -2, y: -2), canvasAspect: aspect)
        let large = layout.panes[1].frame
        #expect(large.width <= LayoutLimits.pipMaxSize + 1e-9)
        #expect(large.x >= 0 && large.y >= 0)
        layout.resizePiP(corner: .topLeft, by: LayoutPoint(x: 2, y: 2), canvasAspect: aspect)
        let small = layout.panes[1].frame
        #expect(max(small.width, small.height) >= LayoutLimits.pipMinSize - 1e-9)
        let pixelAspect = small.width / small.height * aspect
        #expect(pixelAspect >= LayoutLimits.pipMinAspect - 1e-9)
        #expect(pixelAspect <= LayoutLimits.pipMaxAspect + 1e-9)
    }

    @Test func roundnessReachesACircleAndOldFilesKeepTheirRadius() throws {
        var pane = Pane(camera: .front, frame: .full, cornerRadius: 0.1)
        #expect(pane.radius(width: 200, height: 100) == 10)
        #expect(pane.featherWidth(width: 200, height: 100) == 0)
        pane.roundness = 1
        pane.feather = 0.5
        #expect(pane.radius(width: 100, height: 100) == 50)
        #expect(pane.radius(width: 200, height: 100) == 50)
        #expect(pane.featherWidth(width: 200, height: 100) == 25)
        let old = #"{"camera":"front","frame":{"x":0,"y":0,"width":1,"height":1},"zIndex":1,"cornerRadius":0.1,"#
            + #""cropZoom":1,"cropCenter":{"x":0.5,"y":0.5}}"#
        let decoded = try JSONDecoder().decode(Pane.self, from: Data(old.utf8))
        #expect(decoded.roundness == nil)
        var layout = LayoutState.preset(.pip)
        layout.setPiPStyle(PiPStyle(roundness: 2, feather: 0.3))
        #expect(layout.panes[1].roundness == 1)
        #expect(layout.panes[1].feather == 0.3)
        #expect(layout.panes[0].roundness == nil)
    }
}
