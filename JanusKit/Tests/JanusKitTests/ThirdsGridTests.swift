@testable import JanusKit
import Testing

struct ThirdsGridTests {
    private let area = LayoutRect(x: 0, y: 90, width: 300, height: 600)

    private func vertical(_ lines: [GridLine], at x: Double) -> [(Double, Double)] {
        lines.filter { $0.start.x == x && $0.end.x == x }.map { ($0.start.y, $0.end.y) }
    }

    private func horizontal(_ lines: [GridLine], at y: Double) -> [(Double, Double)] {
        lines.filter { $0.start.y == y && $0.end.y == y }.map { ($0.start.x, $0.end.x) }
    }

    @Test func fourLinesCutThePictureIntoThirds() {
        let lines = ThirdsGrid.lines(in: area)
        #expect(lines.count == 4)
        for x in [100.0, 200] {
            #expect(vertical(lines, at: x).elementsEqual([(90, 690)], by: ==))
        }
        for y in [290.0, 490] {
            #expect(horizontal(lines, at: y).elementsEqual([(0, 300)], by: ==))
        }
    }

    @Test func theLinesStopAtTheSmallPicture() {
        let hole = LayoutRect(x: 150, y: 400, width: 130, height: 250)
        let lines = ThirdsGrid.lines(in: area, around: hole)
        #expect(vertical(lines, at: 100).elementsEqual([(90, 690)], by: ==))
        #expect(vertical(lines, at: 200).elementsEqual([(90, 400), (650, 690)], by: ==))
        #expect(horizontal(lines, at: 290).elementsEqual([(0, 300)], by: ==))
        #expect(horizontal(lines, at: 490).elementsEqual([(0, 150), (280, 300)], by: ==))
    }

    @Test func aPictureOnAnEdgeLeavesNoPieceBeyondIt() {
        let hole = LayoutRect(x: 0, y: 90, width: 300, height: 250)
        let lines = ThirdsGrid.lines(in: area, around: hole)
        #expect(vertical(lines, at: 100).elementsEqual([(340, 690)], by: ==))
        #expect(horizontal(lines, at: 290).isEmpty)
        #expect(horizontal(lines, at: 490).elementsEqual([(0, 300)], by: ==))
    }

    @Test func theLinesReachIntoRoundedCorners() {
        // A circle with its middle on the right vertical line and the lower horizontal one.
        let circle = LayoutRect(x: 140, y: 430, width: 120, height: 120)
        let lines = ThirdsGrid.lines(in: area, around: circle, radius: 60)
        #expect(vertical(lines, at: 200).elementsEqual([(90, 430), (550, 690)], by: ==))
        let across = horizontal(lines, at: 490)
        #expect(across.elementsEqual([(0, 140), (260, 300)], by: ==))
        // A line near the side of the circle only meets its bulge.
        let beside = LayoutRect(x: 90, y: 430, width: 120, height: 120)
        let cut = vertical(ThirdsGrid.lines(in: area, around: beside, radius: 60), at: 200)
        #expect(cut.count == 2)
        #expect(cut.first.map { $0.1 > 440 } == true)
        #expect(cut.last.map { $0.0 < 540 } == true)
    }

    @Test func aRadiusLargerThanThePictureIsCutToIt() {
        let hole = LayoutRect(x: 140, y: 430, width: 120, height: 120)
        #expect(ThirdsGrid.lines(in: area, around: hole, radius: 500)
            == ThirdsGrid.lines(in: area, around: hole, radius: 60))
    }
}
