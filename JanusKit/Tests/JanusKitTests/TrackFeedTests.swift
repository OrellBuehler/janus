import JanusKit
import Testing

/// Holds a track back while it is too far ahead of the other one, as an offline writer does.
private struct HoldingWriter {
    /// How far the pictures may be ahead of the sound; negative when the sound has to be ahead.
    var pictureLead = 1.0
    var soundLead = 1.0
    private(set) var pictures: [Double] = []
    private(set) var sound: [Double] = []
    var picturesFinished = false
    var soundFinished = false

    var takesPicture: Bool {
        soundFinished || (pictures.last ?? 0) - (sound.last ?? 0) < pictureLead
    }

    var takesSound: Bool {
        picturesFinished || (sound.last ?? 0) - (pictures.last ?? 0) < soundLead
    }

    mutating func append(picture time: Double) {
        pictures.append(time)
    }

    mutating func append(sound time: Double) {
        sound.append(time)
    }
}

struct TrackFeedTests {
    private let pictures = (0 ..< 240).map { Double($0) / 24 }

    private func sound(_ range: Range<Double>) -> [Double] {
        stride(from: range.lowerBound, to: range.upperBound, by: 0.17).map(\.self)
    }

    /// Nil when the writer waits for one side and the feed for the other.
    private func export(
        _ pictures: [Double],
        _ sound: [Double],
        to writer: HoldingWriter
    ) -> HoldingWriter? {
        var writer = writer
        var nextPicture = 0
        var nextSound = 0
        for _ in 0 ..< 10000 {
            let step = TrackFeed.step(
                pictures: TrackFeed.Track(
                    next: nextPicture < pictures.count ? pictures[nextPicture] : nil,
                    isReady: writer.takesPicture,
                    isFinished: writer.picturesFinished
                ),
                sound: TrackFeed.Track(
                    next: nextSound < sound.count ? sound[nextSound] : nil,
                    isReady: writer.takesSound,
                    isFinished: writer.soundFinished
                )
            )
            switch step {
            case .picture:
                writer.append(picture: pictures[nextPicture])
                nextPicture += 1
            case .sound:
                writer.append(sound: sound[nextSound])
                nextSound += 1
            case .finishPictures: writer.picturesFinished = true
            case .finishSound: writer.soundFinished = true
            case .wait: return nil
            case .done: return writer
            }
        }
        return nil
    }

    private func expectComplete(_ sound: [Double], pictures: [Double]? = nil) {
        let pictures = pictures ?? self.pictures
        // The second one takes pictures only with five seconds of sound in hand: AVAssetWriter was seen to want that.
        for writer in [HoldingWriter(), HoldingWriter(pictureLead: -5, soundLead: 8)] {
            let result = export(pictures, sound, to: writer)
            #expect(result?.pictures == pictures)
            #expect(result?.sound == sound)
        }
    }

    @Test func soundAsLongAsThePictures() {
        expectComplete(sound(0 ..< 10))
    }

    @Test func soundThatStartsLate() {
        expectComplete(sound(1.8 ..< 10))
        expectComplete(sound(6 ..< 10))
    }

    @Test func soundWithAGap() {
        expectComplete(sound(0 ..< 2) + sound(7 ..< 10))
    }

    @Test func soundThatEndsEarlyOrIsMissing() {
        expectComplete(sound(0 ..< 3))
        expectComplete([])
    }

    @Test func soundThatRunsOnAfterThePictures() {
        expectComplete(sound(0 ..< 14))
        expectComplete(sound(0 ..< 14), pictures: [])
    }

    @Test func theEarlierSampleGoesFirst() {
        func step(picture: Double, sound: Double) -> TrackFeed.Step {
            TrackFeed.step(
                pictures: TrackFeed.Track(next: picture, isReady: true, isFinished: false),
                sound: TrackFeed.Track(next: sound, isReady: true, isFinished: false)
            )
        }
        #expect(step(picture: 1, sound: 1) == .picture)
        #expect(step(picture: 1, sound: 0.9) == .sound)
        #expect(step(picture: 1, sound: 1.1) == .picture)
    }

    @Test func aBusyWriterIsWaitedFor() {
        let busy = TrackFeed.Track(next: 1, isReady: false, isFinished: false)
        #expect(TrackFeed.step(pictures: busy, sound: busy) == .wait)
        let ended = TrackFeed.Track(next: nil, isReady: false, isFinished: true)
        #expect(TrackFeed.step(pictures: busy, sound: ended) == .wait)
        #expect(TrackFeed.step(pictures: ended, sound: ended) == .done)
    }
}
