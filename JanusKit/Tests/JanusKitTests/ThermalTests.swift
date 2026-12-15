@testable import JanusKit
import Testing

struct ThermalTests {
    @Test func levelsAreOrdered() {
        #expect(ThermalLevel.nominal < .fair)
        #expect(ThermalLevel.fair < .serious)
        #expect(ThermalLevel.serious < .critical)
        #expect(ThermalLevel.critical < .shutdown)
    }

    @Test func actionPerLevel() {
        #expect(ThermalGovernor.action(for: .nominal) == .none)
        #expect(ThermalGovernor.action(for: .fair) == .none)
        #expect(ThermalGovernor.action(for: .serious) == .warn)
        #expect(ThermalGovernor.action(for: .critical) == .stepDown)
        #expect(ThermalGovernor.action(for: .shutdown) == .finalizeAndStop)
    }

    @Test(arguments: [ThermalLevel.nominal, .fair])
    func calmLevelsImposeNoCeiling(level: ThermalLevel) {
        for rung in Rung.ladder {
            #expect(ThermalGovernor.ceiling(for: level, active: rung) == .none)
        }
    }

    @Test func seriousCapsFrameRateOnly() {
        #expect(ThermalGovernor.ceiling(for: .serious, active: Rung(.uhd4k, 60)) == ThermalCeiling(maxFrameRate: 30))
        #expect(ThermalGovernor.ceiling(for: .serious, active: Rung(.hd1080, 60)) == ThermalCeiling(maxFrameRate: 30))
        #expect(ThermalGovernor.ceiling(for: .serious, active: Rung(.uhd4k, 30)) == ThermalCeiling(maxFrameRate: 30))
        #expect(ThermalGovernor.ceiling(for: .serious, active: Rung(.uhd4k, 24)) == ThermalCeiling(maxFrameRate: 24))
    }

    @Test(arguments: [ThermalLevel.critical, .shutdown])
    func criticalStepsFrameRateDownBeforeResolution(level: ThermalLevel) {
        let fromSixty = ThermalGovernor.ceiling(for: level, active: Rung(.uhd4k, 60))
        #expect(fromSixty == ThermalCeiling(maxFrameRate: 30, maxResolution: nil))
        #expect(fromSixty.allows(Rung(.uhd4k, 30)))
        #expect(!fromSixty.allows(Rung(.uhd4k, 60)))

        let fromThirty = ThermalGovernor.ceiling(for: level, active: Rung(.uhd4k, 30))
        #expect(fromThirty == ThermalCeiling(maxFrameRate: 30, maxResolution: .hd1080))
        #expect(!fromThirty.allows(Rung(.uhd4k, 30)))
        #expect(fromThirty.allows(Rung(.hd1080, 30)))

        let fromFullHD = ThermalGovernor.ceiling(for: level, active: Rung(.hd1080, 30))
        #expect(fromFullHD == ThermalCeiling(maxFrameRate: 30, maxResolution: .hd720))

        let fromTwentyFour = ThermalGovernor.ceiling(for: level, active: Rung(.uhd4k, 24))
        #expect(fromTwentyFour == ThermalCeiling(maxFrameRate: 24, maxResolution: .hd1080))
    }

    @Test func resolutionBottomsOutAt720p() {
        let ceiling = ThermalGovernor.ceiling(for: .critical, active: Rung(.hd720, 30))
        #expect(ceiling == ThermalCeiling(maxFrameRate: 30, maxResolution: .hd720))
        #expect(ceiling.allows(Rung(.hd720, 30)))
    }

    @Test func repeatedCriticalEventsWalkDownTheLadderAndSettle() {
        var active = Rung(.uhd4k, 60)
        var visited = [active]
        for _ in 0 ..< 10 {
            let ceiling = ThermalGovernor.ceiling(for: .critical, active: active)
            guard let next = Rung.ladder.first(where: ceiling.allows), next != active else { break }
            active = next
            visited.append(next)
        }
        #expect(visited == [Rung(.uhd4k, 60), Rung(.uhd4k, 30), Rung(.hd1080, 30), Rung(.hd720, 30)])
    }

    @Test func ceilingNeverAllowsTheRungItWasComputedFromUnlessAtTheFloor() {
        for rung in Rung.ladder where rung.resolution != .hd720 || rung.frameRate > 30 {
            let ceiling = ThermalGovernor.ceiling(for: .critical, active: rung)
            #expect(!ceiling.allows(rung), "\(rung.label)")
        }
    }

    @Test func ceilingAllowsChecksBothAxes() {
        let ceiling = ThermalCeiling(maxFrameRate: 30, maxResolution: .hd1080)
        #expect(ceiling.allows(Rung(.hd1080, 30)))
        #expect(ceiling.allows(Rung(.hd720, 24)))
        #expect(!ceiling.allows(Rung(.hd1080, 60)))
        #expect(!ceiling.allows(Rung(.uhd4k, 24)))
        #expect(ThermalCeiling.none.allows(Rung(.uhd4k, 60)))
    }

    @Test func helperStepsAreMonotonic() {
        #expect(ThermalGovernor.lowerFrameRate(120) == 30)
        #expect(ThermalGovernor.lowerFrameRate(60) == 30)
        #expect(ThermalGovernor.lowerFrameRate(30) == 30)
        #expect(ThermalGovernor.lowerFrameRate(24) == 24)
        #expect(ThermalGovernor.lowerResolution(.uhd4k) == .hd1080)
        #expect(ThermalGovernor.lowerResolution(.hd1080) == .hd720)
        #expect(ThermalGovernor.lowerResolution(.hd720) == .hd720)
    }

    @Test(arguments: [ThermalLevel.nominal, .fair, .serious, .critical])
    func mayReconfigureIsFalseWhileRecordingBelowShutdown(level: ThermalLevel) {
        #expect(!ThermalGovernor.mayReconfigure(isRecording: true, level: level))
        #expect(ThermalGovernor.mayReconfigure(isRecording: false, level: level))
    }

    @Test func mayReconfigureAtShutdownEvenWhileRecording() {
        #expect(ThermalGovernor.mayReconfigure(isRecording: true, level: .shutdown))
        #expect(ThermalGovernor.mayReconfigure(isRecording: false, level: .shutdown))
    }

    @Test(arguments: [ThermalLevel.nominal, .fair])
    func calmLevelsNeverCapTheRecordingRate(level: ThermalLevel) {
        #expect(ThermalGovernor.recordingFrameRate(for: level, current: 60, supports: { _ in true }) == nil)
    }

    @Test func seriousCapsTheRecordingAtThirty() {
        #expect(ThermalGovernor.recordingFrameRate(for: .serious, current: 60, supports: { _ in true }) == 30)
        #expect(ThermalGovernor.recordingFrameRate(for: .serious, current: 120, supports: { _ in true }) == 30)
        #expect(ThermalGovernor.recordingFrameRate(for: .serious, current: 30, supports: { _ in true }) == nil)
        #expect(ThermalGovernor.recordingFrameRate(for: .serious, current: 24, supports: { _ in true }) == nil)
    }

    @Test(arguments: [ThermalLevel.critical, .shutdown])
    func criticalCapsTheRecordingAtTwentyFourWhenTheFormatAllowsIt(level: ThermalLevel) {
        #expect(ThermalGovernor.recordingFrameRate(for: level, current: 60, supports: { _ in true }) == 24)
        #expect(ThermalGovernor.recordingFrameRate(for: level, current: 30, supports: { _ in true }) == 24)
        #expect(ThermalGovernor.recordingFrameRate(for: level, current: 24, supports: { _ in true }) == nil)
        let noTwentyFour: (Int) -> Bool = { $0 != 24 }
        #expect(ThermalGovernor.recordingFrameRate(for: level, current: 60, supports: noTwentyFour) == 30)
        #expect(ThermalGovernor.recordingFrameRate(for: level, current: 30, supports: noTwentyFour) == nil)
    }

    @Test func theRecordingRateIsNeverRaised() {
        var rate = 60
        for level in [ThermalLevel.serious, .critical, .serious, .fair, .nominal, .serious] {
            if let capped = ThermalGovernor.recordingFrameRate(for: level, current: rate, supports: { _ in true }) {
                #expect(capped < rate)
                rate = capped
            }
        }
        #expect(rate == 24)
    }

    @Test func aRateTheFormatCannotRunIsNotChosen() {
        #expect(ThermalGovernor.recordingFrameRate(for: .serious, current: 60, supports: { _ in false }) == nil)
    }

    @Test func theNormalRateReturnsOnlyWhenCoolAndNotRecording() {
        for level in ThermalLevel.allCasesForTests {
            #expect(!ThermalGovernor.mayRestoreFrameRate(isRecording: true, level: level))
        }
        #expect(ThermalGovernor.mayRestoreFrameRate(isRecording: false, level: .nominal))
        #expect(ThermalGovernor.mayRestoreFrameRate(isRecording: false, level: .fair))
        #expect(!ThermalGovernor.mayRestoreFrameRate(isRecording: false, level: .serious))
        #expect(!ThermalGovernor.mayRestoreFrameRate(isRecording: false, level: .critical))
    }
}

private extension ThermalLevel {
    static let allCasesForTests: [ThermalLevel] = [.nominal, .fair, .serious, .critical, .shutdown]
}
