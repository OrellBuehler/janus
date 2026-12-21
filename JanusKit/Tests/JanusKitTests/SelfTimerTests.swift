@testable import JanusKit
import Testing

struct CountdownTests {
    @Test func withoutATimerAPressShootsAtOnce() {
        var countdown = Countdown()
        #expect(countdown.press(.photo, timer: .off, isRecording: false) == .shoot(.photo))
        #expect(countdown.press(.video, timer: .off, isRecording: false) == .shoot(.video))
        #expect(!countdown.isRunning)
        #expect(countdown.tick() == nil)
    }

    @Test func itCountsTheSecondsDownAndThenShoots() {
        var countdown = Countdown()
        #expect(countdown.press(.video, timer: .three, isRecording: false) == .count(3))
        #expect(countdown.isRunning)
        #expect(countdown.shot == .video)
        #expect(countdown.tick() == .count(2))
        #expect(countdown.tick() == .count(1))
        #expect(countdown.remaining == 1)
        #expect(countdown.tick() == .shoot(.video))
        #expect(!countdown.isRunning)
        #expect(countdown.remaining == 0)
        #expect(countdown.tick() == nil)
    }

    @Test func tenSecondsAreTenTicks() {
        var countdown = Countdown()
        #expect(countdown.press(.photo, timer: .ten, isRecording: false) == .count(10))
        let steps = (0 ..< 10).compactMap { _ in countdown.tick() }
        #expect(steps == (1 ... 9).reversed().map { .count($0) } + [.shoot(.photo)])
    }

    @Test(arguments: [Shot.photo, .video])
    func aSecondPressOfEitherButtonCancels(shot: Shot) {
        var countdown = Countdown()
        _ = countdown.press(.photo, timer: .ten, isRecording: false)
        _ = countdown.tick()
        #expect(countdown.press(shot, timer: .ten, isRecording: false) == .cancel)
        #expect(!countdown.isRunning)
        #expect(countdown.tick() == nil)
    }

    @Test func whileRecordingNothingWaits() {
        var countdown = Countdown()
        // The stop of a recording and a photo beside it.
        #expect(countdown.press(.video, timer: .ten, isRecording: true) == .shoot(.video))
        #expect(countdown.press(.photo, timer: .ten, isRecording: true) == .shoot(.photo))
        #expect(!countdown.isRunning)
    }

    @Test func theSecondsAreTheStoredValue() {
        #expect(SelfTimer.allCases.map(\.rawValue) == [0, 3, 10])
    }
}
