import Foundation
@testable import JanusKit
import Testing

struct VideoResolutionTests {
    @Test func dimensionsAndLabels() {
        #expect(VideoResolution.hd720.width == 1280)
        #expect(VideoResolution.hd720.height == 720)
        #expect(VideoResolution.hd1080.width == 1920)
        #expect(VideoResolution.hd1080.height == 1080)
        #expect(VideoResolution.uhd4k.width == 3840)
        #expect(VideoResolution.uhd4k.height == 2160)
        #expect(VideoResolution.allCases.map(\.label) == ["720p", "1080p", "4K"])
    }

    @Test func ordersByPixelCount() {
        #expect(VideoResolution.hd720 < .hd1080)
        #expect(VideoResolution.hd1080 < .uhd4k)
        #expect(!(VideoResolution.uhd4k < .hd720))
        #expect(VideoResolution.allCases.sorted() == [.hd720, .hd1080, .uhd4k])
    }

    @Test func canvasFollowsOrientation() {
        #expect(VideoResolution.uhd4k.canvas(portrait: true) == Canvas(width: 2160, height: 3840))
        #expect(VideoResolution.uhd4k.canvas(portrait: false) == Canvas(width: 3840, height: 2160))
        #expect(VideoResolution.hd1080.canvas(portrait: true).isPortrait)
        #expect(!VideoResolution.hd720.canvas(portrait: false).isPortrait)
    }
}

struct FormatDescriptorTests {
    @Test func resolutionMatchesExactDimensionsOnly() {
        #expect(makeFormat(0, .uhd4k).resolution == .uhd4k)
        #expect(makeFormat(0, .hd1080).resolution == .hd1080)
        #expect(makeFormat(0, .hd720).resolution == .hd720)

        let fourByThree = FormatDescriptor(
            index: 0,
            width: 4032,
            height: 3024,
            minFrameRate: 1,
            maxFrameRate: 30,
            depth: .eight,
            supportsHLG: false,
            isMultiCamSupported: false
        )
        #expect(fourByThree.resolution == nil)
    }

    @Test func frameRateRangeIsInclusiveWithTolerance() {
        let format = makeFormat(0, .uhd4k, fps: 24 ... 30)
        #expect(format.supports(frameRate: 24))
        #expect(format.supports(frameRate: 30))
        #expect(!format.supports(frameRate: 60))
        #expect(!format.supports(frameRate: 23))

        let slightlyUnder = makeFormat(0, .uhd4k, fps: 1 ... 29.999)
        #expect(slightlyUnder.supports(frameRate: 30))
        #expect(!slightlyUnder.supports(frameRate: 60))

        let clearlyUnder = makeFormat(0, .uhd4k, fps: 1 ... 29.9)
        #expect(!clearlyUnder.supports(frameRate: 30))
    }

    @Test func eightBitIsSDROnly() {
        let eight = makeFormat(0, .hd1080, depth: .eight, hlg: false)
        #expect(eight.supports(range: .sdr))
        #expect(!eight.supports(range: .hlg))

        let eightWithFlag = makeFormat(0, .hd1080, depth: .eight, hlg: true)
        #expect(eightWithFlag.supports(range: .sdr))
        #expect(!eightWithFlag.supports(range: .hlg))
    }

    @Test func tenBitIsHLGOnlyWhenFlagged() {
        let hlg = makeFormat(0, .hd1080, depth: .ten, hlg: true)
        #expect(hlg.supports(range: .hlg))
        #expect(!hlg.supports(range: .sdr))

        let tenWithoutHLG = makeFormat(0, .hd1080, depth: .ten, hlg: false)
        #expect(!tenWithoutHLG.supports(range: .hlg))
        #expect(!tenWithoutHLG.supports(range: .sdr))
    }

    @Test func formatPairLooksUpByCamera() {
        let back = makeFormat(1, .uhd4k)
        let front = makeFormat(2, .hd1080)
        let pair = FormatPair(back: back, front: front, frameRate: 30, range: .sdr)
        #expect(pair.format(for: .back) == back)
        #expect(pair.format(for: .front) == front)

        let single = FormatPair(back: back, front: nil, frameRate: 30, range: .sdr)
        #expect(single.format(for: .front) == nil)
    }

    @Test func descriptorRoundTripsThroughJSON() throws {
        let format = makeFormat(3, .uhd4k, fps: 1 ... 60, depth: .ten, hlg: true, fov: 78.5)
        let decoded = try JSONDecoder().decode(FormatDescriptor.self, from: JSONEncoder().encode(format))
        #expect(decoded == format)
    }
}

struct RungTests {
    @Test func ladderOrderIsResolutionThenFrameRateDescending() {
        #expect(Rung.ladder == [
            Rung(.uhd4k, 60), Rung(.uhd4k, 30), Rung(.uhd4k, 24),
            Rung(.hd1080, 60), Rung(.hd1080, 30), Rung(.hd1080, 24),
            Rung(.hd720, 60), Rung(.hd720, 30), Rung(.hd720, 24),
        ])
    }

    @Test func ladderStartsAt4K60AndEndsAt720p24() {
        #expect(Rung.ladder.first == Rung(.uhd4k, 60))
        #expect(Rung.ladder.last == Rung(.hd720, 24))
        #expect(Rung.ladder.count == 9)
    }

    @Test func labelCombinesResolutionAndFrameRate() {
        #expect(Rung(.uhd4k, 60).label == "4K 60")
        #expect(Rung(.hd1080, 24).label == "1080p 24")
    }
}
