@testable import JanusKit
import Testing

struct CountdownTests {
    @Test func withoutATimerAPressShootsAtOnce() {
        var countdown = Countdown()
        let photo = countdown.press(.photo, timer: .off, isRecording: false)
        let video = countdown.press(.video, timer: .off, isRecording: false)
        #expect(photo == .takePhoto)
        #expect(video == .startRecording)
        #expect(!countdown.isRunning)
        let tick = countdown.tick(isRecording: false)
        #expect(tick == nil)
    }

    @Test func itCountsTheSecondsDownAndThenStarts() {
        var countdown = Countdown()
        let first = countdown.press(.video, timer: .three, isRecording: false)
        #expect(first == .count(3))
        #expect(countdown.isRunning)
        #expect(countdown.shot == .video)
        let second = countdown.tick(isRecording: false)
        let third = countdown.tick(isRecording: false)
        #expect(second == .count(2))
        #expect(third == .count(1))
        #expect(countdown.remaining == 1)
        let last = countdown.tick(isRecording: false)
        #expect(last == .startRecording)
        #expect(!countdown.isRunning)
        #expect(countdown.remaining == 0)
        let after = countdown.tick(isRecording: false)
        #expect(after == nil)
    }

    @Test func tenSecondsAreTenTicks() {
        var countdown = Countdown()
        let first = countdown.press(.photo, timer: .ten, isRecording: false)
        #expect(first == .count(10))
        let steps = (0 ..< 10).compactMap { _ in countdown.tick(isRecording: false) }
        #expect(steps == (1 ... 9).reversed().map { .count($0) } + [.takePhoto])
    }

    @Test func aWaitOfOnesOwnCountsEverySecond() {
        var countdown = Countdown()
        let first = countdown.press(.video, timer: SelfTimer(seconds: SelfTimer.longest), isRecording: false)
        #expect(first == .count(60))
        let steps = (0 ..< 60).compactMap { _ in countdown.tick(isRecording: false) }
        #expect(steps == (1 ... 59).reversed().map { .count($0) } + [.startRecording])
    }

    @Test(arguments: [Shot.photo, .video])
    func aSecondPressOfEitherButtonCancels(shot: Shot) {
        var countdown = Countdown()
        _ = countdown.press(.photo, timer: .ten, isRecording: false)
        _ = countdown.tick(isRecording: false)
        let second = countdown.press(shot, timer: .ten, isRecording: false)
        #expect(second == .cancel)
        #expect(!countdown.isRunning)
        let after = countdown.tick(isRecording: false)
        #expect(after == nil)
    }

    @Test func whileRecordingNothingWaits() {
        var countdown = Countdown()
        let stop = countdown.press(.video, timer: .ten, isRecording: true)
        let photo = countdown.press(.photo, timer: .ten, isRecording: true)
        #expect(stop == .stopRecording)
        #expect(photo == .takePhoto)
        #expect(!countdown.isRunning)
    }

    @Test func aRecordingWinsOverAWaitThatStillRuns() {
        var countdown = Countdown()
        _ = countdown.press(.video, timer: .ten, isRecording: false)
        let stop = countdown.press(.video, timer: .ten, isRecording: true)
        #expect(stop == .stopRecording)
        #expect(!countdown.isRunning)

        _ = countdown.press(.photo, timer: .ten, isRecording: false)
        let photo = countdown.press(.photo, timer: .ten, isRecording: true)
        #expect(photo == .takePhoto)
        #expect(!countdown.isRunning)
    }

    @Test(arguments: 0 ..< 3)
    func aWaitForAVideoNeverStopsARecording(secondsBefore: Int) {
        var countdown = Countdown()
        _ = countdown.press(.video, timer: .three, isRecording: false)
        for _ in 0 ..< secondsBefore {
            _ = countdown.tick(isRecording: false)
        }
        let tick = countdown.tick(isRecording: true)
        #expect(tick == .cancel)
        #expect(!countdown.isRunning)
    }

    @Test func theMenuAlwaysOffersTheseWaits() {
        #expect(SelfTimer.presets.map(\.seconds) == [0, 3, 5, 10])
    }
}
