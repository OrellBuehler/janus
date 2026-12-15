@testable import JanusKit
import Testing

struct RecordingNameTests {
    @Test func videoNamesArePaddedToFourDigits() {
        #expect(RecordingName.base(kind: .video, number: 1) == "REC_0001")
        #expect(RecordingName.base(kind: .video, number: 42) == "REC_0042")
        #expect(RecordingName.base(kind: .video, number: 999) == "REC_0999")
        #expect(RecordingName.base(kind: .video, number: 0) == "REC_0000")
    }

    @Test func photoNamesUseTheImagePrefix() {
        #expect(RecordingName.base(kind: .photo, number: 12) == "IMG_0012")
        #expect(RecordingName.base(kind: .photo, number: 1) == "IMG_0001")
    }

    @Test func numbersAboveNineThousandNineHundredNinetyNineGrowPastFourDigits() {
        #expect(RecordingName.base(kind: .video, number: 9999) == "REC_9999")
        #expect(RecordingName.base(kind: .video, number: 10000) == "REC_10000")
        #expect(RecordingName.base(kind: .photo, number: 12345) == "IMG_12345")
        #expect(RecordingName.base(kind: .video, number: 1_000_000) == "REC_1000000")
    }

    @Test func parsesNumbersFromBaseNames() {
        #expect(RecordingName.number(from: "REC_0001") == 1)
        #expect(RecordingName.number(from: "IMG_0012") == 12)
        #expect(RecordingName.number(from: "REC_10000") == 10000)
        #expect(RecordingName.number(from: "REC_0000") == 0)
    }

    @Test func parsesNumbersFromFileNamesWithSuffixesAndExtensions() {
        #expect(RecordingName.number(from: "REC_0042.mov") == 42)
        #expect(RecordingName.number(from: "REC_0042_back.mov") == 42)
        #expect(RecordingName.number(from: "REC_0042_front.mov") == 42)
        #expect(RecordingName.number(from: "IMG_0007.heic") == 7)
        #expect(RecordingName.number(from: "IMG_0007_front.jpg") == 7)
    }

    @Test(arguments: [
        "", "REC", "REC_", "_0001", "REC_abc", "REC_.mov", "foo_0001", "rec_0001", "img_0001", "IMG-0001",
        "REC0001", "Movie_0001", ".DS_Store", "REC_99999999999999999999999",
    ])
    func rejectsGarbageNames(name: String) {
        #expect(RecordingName.number(from: name) == nil)
    }

    @Test func baseAndNumberRoundTrip() {
        for kind in [RecordingKind.video, .photo] {
            for number in [0, 1, 9, 10, 99, 100, 999, 1000, 9999, 10000, 123_456] {
                let name = RecordingName.base(kind: kind, number: number)
                #expect(RecordingName.number(from: name) == number, "\(name)")
            }
        }
    }

    @Test func nextStartsAtOneWhenNothingExists() {
        #expect(RecordingName.next(existing: []) == 1)
    }

    @Test func nextFollowsTheHighestExistingNumber() {
        #expect(RecordingName.next(existing: ["REC_0001"]) == 2)
        #expect(RecordingName.next(existing: ["REC_0001", "REC_0002", "REC_0003"]) == 4)
        #expect(RecordingName.next(existing: ["REC_0003", "REC_0001", "REC_0002"]) == 4)
        #expect(RecordingName.next(existing: ["REC_0001", "REC_0007"]) == 8)
    }

    @Test func nextSharesTheCounterBetweenVideosAndPhotos() {
        #expect(RecordingName.next(existing: ["REC_0003", "IMG_0012"]) == 13)
        #expect(RecordingName.next(existing: ["IMG_0002", "REC_0009"]) == 10)
    }

    @Test func nextIgnoresGarbage() {
        let existing = ["REC_0003", "notes.txt", "", "REC_", "IMG_xyz", ".DS_Store", "Movie_0099.mov", "REC_0002.mov"]
        #expect(RecordingName.next(existing: existing) == 4)
        #expect(RecordingName.next(existing: ["garbage", "REC_", "IMG_zzz"]) == 1)
    }

    @Test func nextCountsEveryFileOfARecording() {
        #expect(RecordingName.next(existing: ["REC_0005_back.mov", "REC_0005_front.mov", "REC_0005.json"]) == 6)
    }

    @Test func nextGrowsPastFourDigits() {
        #expect(RecordingName.next(existing: ["REC_9999"]) == 10000)
        #expect(RecordingName.base(kind: .video, number: RecordingName.next(existing: ["REC_9999"])) == "REC_10000")
        #expect(RecordingName.next(existing: ["REC_9999", "IMG_10000", "REC_0001"]) == 10001)
    }

    @Test func nextHandlesGapsByUsingTheMaximumNotTheCount() {
        #expect(RecordingName.next(existing: ["REC_0001", "REC_0100"]) == 101)
    }
}

struct StoragePolicyTests {
    @Test func thresholds() {
        #expect(StoragePolicy.stopBelowBytes == 300_000_000)
        #expect(StoragePolicy.startSeconds == 30)
    }

    @Test func mustStopBelowThreshold() {
        #expect(StoragePolicy.mustStop(freeBytes: 0))
        #expect(StoragePolicy.mustStop(freeBytes: 299_999_999))
        #expect(!StoragePolicy.mustStop(freeBytes: 300_000_000))
        #expect(!StoragePolicy.mustStop(freeBytes: 50_000_000_000))
    }

    @Test func bitrateScalesWithPixelsFrameRateAndRange() {
        let canvas = Canvas(width: 1080, height: 1920)
        let sdr30 = StoragePolicy.bitrate(canvas: canvas, frameRate: 30, range: .sdr)
        let sdr60 = StoragePolicy.bitrate(canvas: canvas, frameRate: 60, range: .sdr)
        let hlg30 = StoragePolicy.bitrate(canvas: canvas, frameRate: 30, range: .hlg)
        #expect(sdr30 > 0)
        #expect(abs(sdr60 - 2 * sdr30) <= 1)
        #expect(abs(Double(hlg30) - 1.25 * Double(sdr30)) <= 1)

        let uhd = VideoResolution.uhd4k.canvas(portrait: true)
        let uhd30 = StoragePolicy.bitrate(canvas: uhd, frameRate: 30, range: .sdr)
        #expect(abs(Double(uhd30) - 4 * Double(sdr30)) <= 4)
    }

    @Test func bitrateValue() {
        let canvas = Canvas(width: 1080, height: 1920)
        #expect(abs(StoragePolicy.bitrate(canvas: canvas, frameRate: 30, range: .sdr) - 6_220_800) <= 1)
        #expect(abs(StoragePolicy.bitrate(canvas: canvas, frameRate: 30, range: .hlg) - 7_776_000) <= 1)
    }

    @Test func everyQualityStepRaisesTheBitrateUpToTheLimit() {
        for resolution in VideoResolution.allCases {
            let rates = VideoQuality.allCases.map {
                StoragePolicy.bitrate(
                    canvas: resolution.canvas(portrait: true),
                    frameRate: 60,
                    range: .hlg,
                    quality: $0
                )
            }
            #expect(rates == rates.sorted())
            #expect(Set(rates).count == rates.count)
            #expect(rates.allSatisfy { $0 <= StoragePolicy.maxBitrate })
        }
    }

    @Test func bitrateIsIndependentOfOrientation() {
        let portrait = Canvas(width: 1080, height: 1920)
        #expect(
            StoragePolicy.bitrate(canvas: portrait, frameRate: 30, range: .sdr)
                == StoragePolicy.bitrate(canvas: portrait.rotated, frameRate: 30, range: .sdr)
        )
    }

    @Test func requiredToStartAddsThirtySecondsOfRecordingToTheStopThreshold() {
        #expect(StoragePolicy.requiredToStart(bitrates: []) == 300_000_000)
        #expect(StoragePolicy.requiredToStart(bitrates: [8_000_000]) == 300_000_000 + 30_000_000)
        #expect(StoragePolicy.requiredToStart(bitrates: [8_000_000, 16_000_000]) == 300_000_000 + 90_000_000)
    }

    @Test func requiredToStartGrowsWithEachBitrate() {
        let one = StoragePolicy.requiredToStart(bitrates: [10_000_000])
        let two = StoragePolicy.requiredToStart(bitrates: [10_000_000, 10_000_000])
        #expect(two > one)
        #expect(two - StoragePolicy.stopBelowBytes == 2 * (one - StoragePolicy.stopBelowBytes))
    }

    @Test func canStartAtExactlyTheRequiredAmount() {
        let bitrates = [8_000_000, 16_000_000]
        let required = StoragePolicy.requiredToStart(bitrates: bitrates)
        #expect(StoragePolicy.canStart(freeBytes: required, bitrates: bitrates))
        #expect(StoragePolicy.canStart(freeBytes: required + 1, bitrates: bitrates))
        #expect(!StoragePolicy.canStart(freeBytes: required - 1, bitrates: bitrates))
        #expect(!StoragePolicy.canStart(freeBytes: 0, bitrates: bitrates))
    }

    @Test func aStartableRecordingIsNotImmediatelyStopped() {
        let bitrates = [20_000_000, 8_000_000]
        let required = StoragePolicy.requiredToStart(bitrates: bitrates)
        #expect(!StoragePolicy.mustStop(freeBytes: required))
        #expect(!StoragePolicy.canStart(freeBytes: StoragePolicy.stopBelowBytes, bitrates: bitrates))
    }

    @Test func recordingKindRawValues() {
        #expect(RecordingKind.video.rawValue == "video")
        #expect(RecordingKind.photo.rawValue == "photo")
    }
}
