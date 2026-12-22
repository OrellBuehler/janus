import JanusKit
import Testing

struct PictureLineTests {
    private struct Line {
        var line = PictureLine<Int>()
        var written: [Int] = []

        mutating func admit(_ count: Int, together: Bool = false, isReady: Bool = true) -> Int {
            (0 ..< count).count { _ in line.admit(together: together, isReady: isReady) }
        }

        /// The GPU is done with `pictures`, and the encoder takes `most` of what waits.
        mutating func render(_ pictures: ClosedRange<Int>, taking most: Int = .max) {
            for picture in pictures {
                line.rendered(picture)
            }
            write(taking: most)
        }

        mutating func write(taking most: Int = .max) {
            var left = most
            var taken: [Int] = []
            _ = line.write(isReady: { left > 0 }) {
                left -= 1
                taken.append($0)
                return true
            }
            written += taken
        }
    }

    @Test func onlyAFewAreRenderedAtATime() {
        var line = Line()
        let admitted = line.admit(5)
        #expect(admitted == 3)
        line.render(1 ... 1)
        let next = line.admit(2)
        #expect(next == 1)
    }

    @Test func aSinglePictureIsNotRenderedForABusyEncoder() {
        var line = Line()
        let admitted = line.admit(1, isReady: false)
        #expect(admitted == 0)
    }

    @Test func whatIsRenderedAndNotTakenKeepsItsPlace() {
        var line = Line()
        _ = line.admit(3)
        line.render(1 ... 3, taking: 0)
        let admitted = line.admit(1)
        #expect(admitted == 0)
        #expect(line.written == [])
    }

    @Test func picturesThatCameTogetherAreAllRendered() {
        var line = Line()
        _ = line.admit(2)
        let burst = line.admit(8, together: true)
        #expect(burst == 8)
        // Also the one that comes before the GPU is done with them.
        let next = line.admit(1)
        #expect(next == 0)
        line.render(1 ... 1)
        let after = line.admit(1)
        #expect(after == 0)
        line.render(2 ... 4)
        let later = line.admit(1)
        #expect(later == 1)
    }

    @Test func theyWaitForABusyEncoderInTheirOrder() {
        var line = Line()
        let burst = line.admit(8, together: true, isReady: false)
        #expect(burst == 8)
        line.render(1 ... 8, taking: 0)
        #expect(line.line.isWaiting)
        #expect(!line.line.isRendering)
        let next = line.admit(1, isReady: false)
        #expect(next == 1)
        line.write(taking: 5)
        line.render(9 ... 9)
        #expect(line.written == Array(1 ... 9))
        #expect(!line.line.isWaiting)
    }

    @Test func theRoomOfABurstClosesAgain() {
        var line = Line()
        _ = line.admit(8, together: true)
        line.render(1 ... 8)
        for picture in 9 ... 16 {
            _ = line.admit(1)
            line.render(picture ... picture)
        }
        let admitted = line.admit(5)
        #expect(admitted == 3)
        let busy = line.admit(1, isReady: false)
        #expect(busy == 0)
        #expect(line.written == Array(1 ... 16))
    }

    @Test func aBehindEncoderDoesNotPileUpPictures() {
        var line = Line()
        var admitted = 0
        for _ in 0 ..< 10 {
            admitted += line.admit(8, together: true, isReady: false)
            admitted += line.admit(1, isReady: false)
        }
        #expect(admitted == 11)
    }

    @Test func whatIsRefusedAndWhatIsLeftAtTheEndCountsAsLost() {
        var line = PictureLine<Int>()
        _ = line.admit(together: false, isReady: true)
        _ = line.admit(together: false, isReady: true)
        line.rendered(1)
        line.rendered(2)
        var isReady = true
        let refused = line.write(isReady: { isReady }) { _ in
            isReady = false
            return false
        }
        #expect(refused == 1)
        let left = line.giveUp()
        #expect(left == 1)
        #expect(!line.isWaiting)
    }

    @Test func aPictureThatWillNotComeFreesItsPlace() {
        var line = Line()
        _ = line.admit(3)
        line.line.cancel()
        let admitted = line.admit(2)
        #expect(admitted == 1)
    }
}
