@testable import JanusKit
import Testing

private let dualWide = BackCamera(virtual: [.ultraWide, .wide])
private let dual = BackCamera(virtual: [.wide, .telephoto])
private let triple = BackCamera(virtual: [.ultraWide, .wide, .telephoto])

struct OfferedCameraTests {
    private let all = [dual, dualWide, triple]

    private func offered(
        _ lens: Lens,
        without second: Lens? = nil,
        running: BackCamera = .wide,
        _ cameras: [BackCamera]? = nil
    ) -> [BackCamera] {
        BackCamera.offered(cameras ?? all, for: lens, without: second, running: running)
    }

    @Test func theMostLensesComeFirst() {
        #expect(offered(.wide) == [triple, dualWide, dual])
        #expect(offered(.telephoto) == [triple, dual])
        #expect(offered(.ultraWide) == [triple, dualWide])
    }

    @Test func theRunningOneIsKeptAmongEquals() {
        #expect(offered(.wide, running: dual, [dualWide, dual]) == [dual, dualWide])
        #expect(offered(.wide, running: dual) == [triple, dual, dualWide])
    }

    @Test func theLensOfTheSecondPictureStaysFree() {
        #expect(offered(.wide, without: .ultraWide) == [dual])
        #expect(offered(.wide, without: .telephoto) == [dualWide])
        #expect(offered(.ultraWide, without: .ultraWide).isEmpty)
    }

    @Test func singleLensesAreNotOffered() {
        #expect(offered(.wide, [.wide]).isEmpty)
        #expect(triple.name == "ultraWide+wide+telephoto")
        #expect(BackCamera(.wide) == .wide)
        #expect(dualWide != BackCamera(virtual: [.wide, .telephoto]))
    }
}

struct CameraPickTests {
    private func format(_ rung: Rung, index: Int) -> FormatDescriptor {
        FormatDescriptor(
            index: index,
            width: rung.resolution.width,
            height: rung.resolution.height,
            minFrameRate: 1,
            maxFrameRate: 60,
            depth: .ten,
            supportsHLG: true,
            isMultiCamSupported: true,
            fieldOfView: 70
        )
    }

    private func candidate(
        _ rung: Rung = Rung(.uhd4k, 30),
        back: Int = 0,
        front: Int = 1,
        range: DynamicRange = .hlg
    ) -> Candidate {
        let pair = FormatPair(
            back: format(rung, index: back),
            front: format(rung, index: front),
            frameRate: rung.frameRate,
            range: range
        )
        return Candidate(rung: rung, pair: pair)
    }

    private func output(
        _ rung: Rung = Rung(.uhd4k, 30),
        stabilized: Set<CameraPosition> = [.back],
        photo: Int? = 12_000_000,
        lighter: Bool = true,
        back: Int = 0,
        front: Int = 1,
        range: DynamicRange = .hlg
    ) -> CameraOutput {
        CameraOutput(
            candidate(rung, back: back, front: front, range: range),
            stabilized: stabilized,
            photoPixels: photo,
            idlesLighter: lighter
        )
    }

    /// Each virtual camera gives what it has, whatever is wanted of it.
    private func pick(_ cameras: [CameraOutcome], lens: CameraOutcome, asked: [CameraOutput]? = nil) -> CameraPick {
        CameraPick.pick(
            virtual: cameras.count,
            asked: { _ in asked ?? [output()] },
            virtualOutcome: { index, _ in cameras[index] },
            lensOutcome: { lens }
        )
    }

    @Test func aVirtualCameraThatGivesEverythingNeedsNoLens() {
        #expect(pick([.takes(output())], lens: .untried) == .virtual(0, like: output()))
        #expect(pick([.untried], lens: .untried) == .tryVirtual(0, like: output()))
        #expect(pick([.refuses, .takes(output())], lens: .untried) == .virtual(1, like: output()))
    }

    @Test func nothingIsGivenUpForAVirtualCamera() {
        for less in [
            output(Rung(.hd1080, 30)),
            output(Rung(.uhd4k, 24)),
            output(range: .sdr),
            output(front: 2),
            output(stabilized: []),
            output(photo: nil),
            output(photo: 8_000_000),
            output(lighter: false),
        ] {
            #expect(pick([.takes(less)], lens: .untried) == .tryLens)
            #expect(pick([.takes(less)], lens: .takes(output())) == .lens)
        }
        // Another format of the back camera is as good, and so is more than was asked for.
        #expect(pick([.takes(output(back: 7))], lens: .untried) == .virtual(0, like: output()))
        let more = output(stabilized: [.back, .front], photo: 48_000_000)
        #expect(pick([.takes(more)], lens: .untried) == .virtual(0, like: output()))
    }

    @Test func everyLensOfAVirtualCameraCounts() {
        let wanted = output()
        for other in [output(stabilized: [.back, .front]), output(photo: 48_000_000)] {
            // What another lens could be asked for is missing, whichever of the two is wanted.
            #expect(pick([.takes(wanted)], lens: .takes(wanted), asked: [wanted, other]) == .lens)
            #expect(pick([.takes(wanted)], lens: .takes(other), asked: [other, wanted]) == .lens)
            #expect(pick([.takes(other)], lens: .untried, asked: [wanted, other]) == .virtual(0, like: other))
            #expect(pick([.takes(other)], lens: .untried, asked: [other, wanted]) == .virtual(0, like: other))
        }
        let still = output(lighter: false)
        #expect(pick([.takes(still)], lens: .takes(still), asked: [still, output()]) == .lens)
    }

    @Test func theFormatIsOneThatHasThePicturesOfEveryLens() {
        let smaller = output(Rung(.hd1080, 30))
        #expect(CameraOutput.covering([smaller, output()])?.rung == Rung(.uhd4k, 30))
        #expect(CameraOutput.covering([output(range: .sdr), output()])?.range == .hlg)
        // More pictures a second on one, more lines on the other: no format has both.
        let faster = output(Rung(.hd1080, 60))
        #expect(CameraOutput.covering([output(), faster]) == nil)
        #expect(CameraOutput.covering([]) == nil)
        #expect(pick([.untried], lens: .untried, asked: [output(), faster]) == .tryLens)
    }

    @Test func whatTheLensCannotGiveIsNotAskedOfTheVirtualCamera() {
        let large = output(photo: 48_000_000)
        for less in [output(stabilized: []), output(Rung(.hd1080, 30)), output()] {
            #expect(pick([.takes(less)], lens: .takes(less), asked: [large, large]) == .virtual(0, like: less))
        }
        // Without its stabilization the wanted lens asks none for the others either.
        let still = output(stabilized: [])
        #expect(pick([.takes(still)], lens: .takes(still), asked: [output(), output()]) == .virtual(0, like: still))
    }

    @Test func aLensThatCannotRunLeavesItToAnyVirtualCamera() {
        let smaller = output(Rung(.hd1080, 30))
        #expect(pick([.takes(smaller)], lens: .refuses) == .virtual(0, like: nil))
        #expect(pick([.refuses], lens: .refuses) == .lens)
        #expect(pick([], lens: .takes(output())) == .lens)
        #expect(pick([], lens: .untried) == .tryLens)
    }

    @Test func aCandidateOfAnotherCameraIsForTheSamePictures() {
        let wanted = output()
        #expect(wanted.isSameFormat(as: candidate(back: 5)))
        #expect(!wanted.isSameFormat(as: candidate(Rung(.uhd4k, 24))))
        #expect(!wanted.isSameFormat(as: candidate(range: .sdr)))
        #expect(!wanted.isSameFormat(as: candidate(front: 2)))
    }
}
