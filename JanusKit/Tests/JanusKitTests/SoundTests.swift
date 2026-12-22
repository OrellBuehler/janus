@testable import JanusKit
import Testing

private func layout(_ preset: LayoutPreset, primary: CameraPosition = .back) -> LayoutState {
    .preset(preset, primary: primary, canvasAspect: portraitAspect)
}

struct SoundPlanTests {
    @Test func frontAndBackNeedsBothCamerasAndTheMicrophones() {
        let plan = SoundPlan(setting: .frontAndBack, mode: .dual, second: .front, hasSidePorts: true)
        #expect(plan.source == .frontAndBack)
        #expect(plan.fallback == nil)
    }

    @Test(arguments: [
        (CaptureMode.single, SecondSource.front, true, "single mode"),
        (.dual, .ultraWide, true, "the second picture is not the front camera"),
        (.dual, .telephoto, true, "the second picture is not the front camera"),
        (.dual, .same, true, "the second picture is not the front camera"),
        (.dual, .front, false, "no front and back microphone"),
    ])
    func otherwiseTheSoundStaysAsItWas(mode: CaptureMode, second: SecondSource, ports: Bool, reason: String) {
        let plan = SoundPlan(setting: .frontAndBack, mode: mode, second: second, hasSidePorts: ports)
        #expect(plan.source == .everything)
        #expect(plan.fallback == reason)
    }

    @Test func theDefaultSoundHasNothingToFallBackFrom() {
        let plan = SoundPlan(setting: .everything, mode: .single, second: .same, hasSidePorts: false)
        #expect(plan.source == .everything)
        #expect(plan.fallback == nil)
    }
}

struct SoundWatchTests {
    /// Pictures at 30 a second, numbered; returns the numbers at which a loss was told.
    private func run(_ watch: inout SoundWatch, _ pictures: Range<Int>, heard: Bool) -> [Int] {
        pictures.filter { picture in
            if heard {
                watch.hear()
            }
            return watch.see(at: Double(picture) / 30) != nil
        }
    }

    @Test func aSoundThatComesIsNoLoss() {
        var watch = SoundWatch()
        #expect(run(&watch, 0 ..< 300, heard: true).isEmpty)
    }

    @Test func silenceOfAboutASecondIsALossToldOnce() {
        var watch = SoundWatch()
        _ = run(&watch, 0 ..< 30, heard: true)
        let told = run(&watch, 30 ..< 300, heard: false)
        #expect(told.count == 1)
        #expect((59 ... 61).contains(told.first ?? 0))
    }

    @Test func theMicrophonesGetLongerToComeUp() {
        var watch = SoundWatch()
        let told = run(&watch, 0 ..< 300, heard: false)
        #expect(told.count == 1)
        #expect((59 ... 61).contains(told.first ?? 0))
    }

    @Test func aStallOfThePicturesIsNoSilence() {
        var watch = SoundWatch()
        watch.hear()
        #expect(watch.see(at: 0) == nil)
        #expect(watch.see(at: 5) == nil)
        #expect(watch.see(at: 10) == nil)
    }

    @Test func anotherMicrophoneIsALossAtOnce() {
        var watch = SoundWatch()
        #expect(watch.meetExternalMicrophone() == .externalMicrophone)
        #expect(watch.meetExternalMicrophone() == nil)
        #expect(run(&watch, 0 ..< 300, heard: false).isEmpty)
    }
}

struct SoundLevelsTests {
    @Test func theLargePictureIsInFrontAndTheOtherOneTwelveDecibelsDown() {
        #expect(SoundLevels(.follow, layout: layout(.pip)) == SoundLevels(back: 1, front: 0.25))
        #expect(SoundLevels(.follow, layout: layout(.pip, primary: .front)) == SoundLevels(back: 0.25, front: 1))
        #expect(SoundLevels(.follow, layout: .single(.front)) == SoundLevels(back: 0.25, front: 1))
    }

    @Test(arguments: [LayoutPreset.sideBySide, .topBottom])
    func twoPicturesOfTheSameSizeSoundTheSame(preset: LayoutPreset) {
        for primary in CameraPosition.allCases {
            let levels = SoundLevels(.follow, layout: layout(preset, primary: primary))
            #expect(levels.back == SoundLevels.shared)
            #expect(levels.front == SoundLevels.shared)
        }
    }

    @Test func aChosenSideDoesNotFollowTheLayout() {
        for preset in LayoutPreset.allCases {
            #expect(SoundLevels(.front, layout: layout(preset)) == SoundLevels(back: 0, front: 1))
            #expect(SoundLevels(.back, layout: layout(preset, primary: .front)) == SoundLevels(back: 1, front: 0))
            let both = SoundLevels(.both, layout: layout(preset))
            #expect(both.back == both.front)
        }
    }
}

struct SoundCurveTests {
    private let back = SoundLevels(back: 1, front: 0.25)
    private let front = SoundLevels(back: 0.25, front: 1)

    @Test func aChangeFadesOverAThirdOfASecond() {
        var curve = SoundCurve(back)
        curve.change(to: front, at: 2)
        #expect(curve.levels(at: 1.999) == back)
        #expect(curve.levels(at: 2) == back)
        #expect(isClose(curve.levels(at: 2.15).back, 0.625))
        #expect(isClose(curve.levels(at: 2.15).front, 0.625))
        #expect(curve.levels(at: 2.3 + 1e-9) == front)
        #expect(curve.levels(at: 60) == front)
    }

    @Test func aChangeDuringAFadeStartsFromWhatPlays() {
        var curve = SoundCurve(back)
        curve.change(to: front, at: 1)
        curve.change(to: back, at: 1.15)
        #expect(isClose(curve.levels(at: 1.15).back, 0.625))
        #expect(isClose(curve.levels(at: 1.3).back, 0.8125))
        #expect(isClose(curve.levels(at: 1.45).back, 1, tolerance: 1e-6))
    }

    @Test func theSameLevelsAgainDoNotRestartAFade() {
        var curve = SoundCurve(back)
        curve.change(to: front, at: 1)
        curve.change(to: front, at: 1.2)
        #expect(curve.levels(at: 1.3 + 1e-9) == front)
        #expect(curve.ramps(for: .back).count == 1)
    }

    @Test func aChangeTakenBackAtTheSameTimeIsNone() {
        var curve = SoundCurve(back)
        curve.change(to: front, at: 1)
        curve.change(to: back, at: 1)
        #expect(curve == SoundCurve(back))
        #expect(curve.levels(at: 1.2) == back)
    }

    @Test func rampsDoNotOverlapAndMatchTheLevels() {
        var curve = SoundCurve(back)
        curve.change(to: front, at: 1)
        curve.change(to: back, at: 1.1)
        curve.change(to: front, at: 5)
        for side in CameraPosition.allCases {
            let ramps = curve.ramps(for: side)
            #expect(ramps.count == 3)
            for (ramp, next) in zip(ramps, ramps.dropFirst()) {
                #expect(ramp.end <= next.start)
            }
            for ramp in ramps {
                #expect(isClose(curve.levels(at: ramp.start)[side], ramp.from))
                #expect(isClose(curve.levels(at: ramp.end)[side], ramp.to, tolerance: 1e-6))
            }
        }
    }

    @Test func theCurveOfATimelineFollowsItsLargePictures() {
        var timeline = LayoutTimeline(layout(.pip))
        timeline.record(layout(.pip, primary: .front), at: 2, after: 2, frameDuration: 1.0 / 30)
        timeline.record(layout(.sideBySide, primary: .front), at: 4, after: 4, frameDuration: 1.0 / 30)
        let curve = SoundCurve(timeline: timeline, mix: .follow)
        #expect(curve.levels(at: 1) == back)
        #expect(curve.levels(at: 3) == front)
        #expect(curve.levels(at: 5).back == SoundLevels.shared)

        let fixed = SoundCurve(timeline: timeline, mix: .front)
        #expect(fixed.ramps(for: .front).isEmpty)
        #expect(fixed.levels(at: 3) == SoundLevels(back: 0, front: 1))
    }

    @Test func oneSidePlaysAloneFromWhereBothHoldTheSame() {
        var timeline = LayoutTimeline(layout(.pip, primary: .front))
        timeline.record(layout(.pip), at: 8, after: 8, frameDuration: 1.0 / 30)
        let alone = SoundLevels(back: 1, front: 0)
        let curve = SoundCurve(timeline: timeline, mix: .follow, sharedFrom: 5)
        #expect(curve.levels(at: 4.7) == front)
        #expect(curve.levels(at: 5 + 1e-9) == alone)
        #expect(curve.levels(at: 20) == alone)

        #expect(SoundCurve(timeline: timeline, mix: .both, sharedFrom: 0) == SoundCurve(alone))
    }

    @Test func movingTheSmallPictureChangesNothing() {
        var moved = layout(.pip)
        moved.movePiP(by: LayoutPoint(x: -0.2, y: -0.2))
        var curve = SoundCurve(SoundLevels(.follow, layout: layout(.pip)))
        curve.change(to: SoundLevels(.follow, layout: moved), at: 1)
        #expect(curve.ramps(for: .back).isEmpty)
    }
}

struct SoundLimiterTests {
    @Test func leavesAloneWhatIsBelowTheKnee() {
        for sample: Float in [0, 0.1, -0.5, 0.8, -0.8] {
            #expect(SoundLimiter.limit(sample) == sample)
        }
    }

    @Test func neverReachesBeyondFullScaleAndStaysInOrder() {
        var last: Float = -2
        for step in -400 ... 400 {
            let value = SoundLimiter.limit(Float(step) / 100)
            #expect(abs(value) <= 1)
            #expect(value >= last)
            last = value
        }
        #expect(SoundLimiter.limit(0.801) > 0.8)
        #expect(SoundLimiter.limit(1.25) > 0.99)
    }
}
