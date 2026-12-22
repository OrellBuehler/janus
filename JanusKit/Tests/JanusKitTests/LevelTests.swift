import Foundation
@testable import JanusKit
import Testing

struct LevelMeterTests {
    /// Gravity for a phone turned clockwise by `roll` degrees and tipped by `pitch` degrees towards the floor or sky.
    private func gravity(roll: Double, pitch: Double = 0) -> (Double, Double, Double) {
        let turn = roll * .pi / 180
        let tip = pitch * .pi / 180
        return (sin(turn) * cos(tip), -cos(turn) * cos(tip), -sin(tip))
    }

    private func update(_ meter: inout LevelMeter, roll: Double, pitch: Double = 0) -> Bool {
        let (x, y, z) = gravity(roll: roll, pitch: pitch)
        return meter.update(x: x, y: y, z: z)
    }

    @Test func itIsNotSaidAgainRightAway() {
        var meter = LevelMeter()
        let first = meter.say(at: 100)
        let soon = meter.say(at: 100 + LevelMeter.quietSeconds - 0.1)
        let later = meter.say(at: 100 + LevelMeter.quietSeconds)
        #expect([first, soon, later] == [true, false, true])
    }

    @Test(arguments: [(0.0, 0), (90.0, 1), (180.0, 2), (-90.0, 3)])
    func everySideCanBeLevel(roll: Double, quarter: Int) {
        var meter = LevelMeter()
        let became = update(&meter, roll: roll)
        #expect(became)
        #expect(meter.isShown)
        #expect(meter.isLevel)
        #expect(meter.quarter == quarter)
        #expect(abs(meter.deviation) < 0.001)
    }

    @Test func theRollIsClockwiseAgainstTheSideThePhoneIsHeldOn() {
        var meter = LevelMeter()
        _ = update(&meter, roll: 10)
        #expect(abs(meter.roll - 10) < 0.001)
        #expect(abs(meter.deviation - 10) < 0.001)
        _ = update(&meter, roll: 83)
        #expect(meter.quarter == 1)
        #expect(abs(meter.deviation + 7) < 0.001)
        _ = update(&meter, roll: -175)
        #expect(meter.quarter == 2)
        #expect(abs(meter.deviation - 5) < 0.001)
    }

    @Test func theSideOnlyChangesWellPastTheMiddle() {
        var meter = LevelMeter()
        _ = update(&meter, roll: 0)
        _ = update(&meter, roll: 48)
        #expect(meter.quarter == 0)
        _ = update(&meter, roll: 52)
        #expect(meter.quarter == 1)
        _ = update(&meter, roll: 43)
        #expect(meter.quarter == 1)
        _ = update(&meter, roll: 38)
        #expect(meter.quarter == 0)
    }

    @Test func levelComesWithinOneDegreeAndGoesALittleLater() {
        var meter = LevelMeter()
        #expect(!update(&meter, roll: 1.2))
        #expect(!meter.isLevel)
        #expect(update(&meter, roll: 0.9))
        // Reported once, also while the hand moves a little.
        #expect(!update(&meter, roll: 0.2))
        #expect(!update(&meter, roll: 1.4))
        #expect(meter.isLevel)
        #expect(!update(&meter, roll: 1.6))
        #expect(!meter.isLevel)
        #expect(!update(&meter, roll: 1.2))
        #expect(!meter.isLevel)
        #expect(update(&meter, roll: -0.5))
    }

    @Test func pointingUpOrDownHidesIt() {
        var meter = LevelMeter()
        #expect(update(&meter, roll: 0))
        _ = update(&meter, roll: 0, pitch: 62)
        #expect(meter.isShown)
        _ = update(&meter, roll: 0, pitch: 70)
        #expect(!meter.isShown)
        #expect(!meter.isLevel)
        // Between the two limits it stays as it is.
        _ = update(&meter, roll: 0, pitch: -61)
        #expect(!meter.isShown)
        #expect(update(&meter, roll: 0, pitch: -50))
        #expect(meter.isShown)
    }

    @Test func aReadingWithoutGravityChangesNothing() {
        var meter = LevelMeter()
        let became = meter.update(x: 0, y: 0, z: 0)
        #expect(!became)
        #expect(meter == LevelMeter())
    }
}
