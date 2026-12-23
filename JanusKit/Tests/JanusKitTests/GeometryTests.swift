import Foundation
@testable import JanusKit
import Testing

struct GeometryTests {
    @Test func rectEdgesAndCenter() {
        let rect = LayoutRect(x: 0.2, y: 0.1, width: 0.5, height: 0.4)
        #expect(isClose(rect.maxX, 0.7))
        #expect(isClose(rect.maxY, 0.5))
        #expect(isClose(rect.center.x, 0.45))
        #expect(isClose(rect.center.y, 0.3))
    }

    @Test func fullRectIsTheUnitSquare() {
        #expect(LayoutRect.full == LayoutRect(x: 0, y: 0, width: 1, height: 1))
        #expect(LayoutRect.full.center == .center)
        #expect(LayoutPoint.center == LayoutPoint(x: 0.5, y: 0.5))
    }

    @Test func containsIsInclusiveOnEdges() {
        let rect = LayoutRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5)
        #expect(rect.contains(LayoutPoint(x: 0.5, y: 0.5)))
        #expect(rect.contains(LayoutPoint(x: 0.25, y: 0.25)))
        #expect(rect.contains(LayoutPoint(x: 0.75, y: 0.75)))
        #expect(!rect.contains(LayoutPoint(x: 0.24, y: 0.5)))
        #expect(!rect.contains(LayoutPoint(x: 0.5, y: 0.76)))
        #expect(!rect.contains(LayoutPoint(x: 1.5, y: 1.5)))
    }

    @Test func aSectionOfAnEnlargedPictureShrinksTowardsTheCenterAndGrowsAwayFromIt() {
        let section = LayoutRect(x: 0.25, y: 0, width: 0.5, height: 1)
        #expect(section.zoomed(by: 2, around: .center) == LayoutRect(x: 0.375, y: 0.25, width: 0.25, height: 0.5))
        #expect(section.zoomed(by: 0.5, around: .center) == LayoutRect(x: 0, y: -0.5, width: 1, height: 2))
        #expect(section.zoomed(by: 1, around: .center) == section)
        let off = LayoutRect(x: 0, y: 0, width: 0.5, height: 0.5)
        #expect(off.zoomed(by: 2, around: off.center) == LayoutRect(x: 0.125, y: 0.125, width: 0.25, height: 0.25))
    }

    @Test func canvasAspectAndOrientation() {
        let portrait = Canvas(width: 1080, height: 1920)
        #expect(isClose(portrait.aspect, portraitAspect))
        #expect(portrait.isPortrait)

        let landscape = Canvas(width: 1920, height: 1080)
        #expect(isClose(landscape.aspect, landscapeAspect))
        #expect(!landscape.isPortrait)

        #expect(!Canvas(width: 1080, height: 1080).isPortrait)
    }

    @Test func rotatedCanvasSwapsAxesAndRoundTrips() {
        let canvas = Canvas(width: 2160, height: 3840)
        #expect(canvas.rotated == Canvas(width: 3840, height: 2160))
        #expect(canvas.rotated.rotated == canvas)
    }

    @Test func insetsDefaultToZero() {
        #expect(LayoutInsets.zero == LayoutInsets(top: 0, left: 0, bottom: 0, right: 0))
        let insets = LayoutInsets(top: 0.1, right: 0.2)
        #expect(insets.top == 0.1)
        #expect(insets.left == 0)
        #expect(insets.bottom == 0)
        #expect(insets.right == 0.2)
    }

    @Test func clampedLimitsValuesToRange() {
        #expect(5.clamped(0, 3) == 3)
        #expect((-1).clamped(0, 3) == 0)
        #expect(2.clamped(0, 3) == 2)
        #expect(0.7.clamped(0.3, 0.7) == 0.7)
        #expect(0.9.clamped(0.3, 0.7) == 0.7)
        #expect(0.1.clamped(0.3, 0.7) == 0.3)
    }

    @Test func geometryRoundTripsThroughJSON() throws {
        let rect = LayoutRect(x: 0.25, y: 0.5, width: 0.125, height: 0.0625)
        let decoded = try JSONDecoder().decode(LayoutRect.self, from: JSONEncoder().encode(rect))
        #expect(decoded == rect)

        let canvas = Canvas(width: 1080, height: 1920)
        #expect(try JSONDecoder().decode(Canvas.self, from: JSONEncoder().encode(canvas)) == canvas)
    }
}
