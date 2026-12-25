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

    @Test func atOneAndWiderTheCameraWithTheUltraWideLensIsHome() {
        func home(
            _ factor: Double,
            _ cameras: [BackCamera] = [dual, dualWide],
            running: BackCamera = dual,
            without second: Lens? = nil
        ) -> BackCamera? {
            BackCamera.home(cameras, at: factor, without: second, running: running)
        }
        #expect(home(1) == dualWide)
        #expect(home(1.04) == dualWide)
        #expect(home(1.1) == nil && home(2) == nil)
        #expect(home(1, running: dualWide) == nil && home(1, running: triple) == nil)
        #expect(home(1, running: .wide) == nil)
        #expect(home(1, [dual]) == nil)
        #expect(home(1, without: .ultraWide) == nil)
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
    private func pick(_ cameras: [CameraOutcome], wide: CameraOutcome, asked: [CameraOutput]? = nil) -> CameraPick {
        CameraPick.pick(
            virtual: cameras.count,
            asked: { _ in asked ?? [output()] },
            virtualOutcome: { index, _ in cameras[index] },
            referenceOutcome: { wide }
        )
    }

    @Test func aVirtualCameraThatGivesEverythingNeedsNoComparison() {
        #expect(pick([.takes(output())], wide: .untried) == .virtual(0, like: output()))
        #expect(pick([.untried], wide: .untried) == .tryVirtual(0, like: output()))
        #expect(pick([.refuses, .takes(output())], wide: .untried) == .virtual(1, like: output()))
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
            #expect(pick([.takes(less)], wide: .untried) == .tryReference)
            #expect(pick([.takes(less)], wide: .takes(output())) == .lens)
        }
        // Another format of the back camera is as good, and so is more than was asked for.
        #expect(pick([.takes(output(back: 7))], wide: .untried) == .virtual(0, like: output()))
        let more = output(stabilized: [.back, .front], photo: 48_000_000)
        #expect(pick([.takes(more)], wide: .untried) == .virtual(0, like: output()))
    }

    @Test func everyLensOfAVirtualCameraCounts() {
        let wanted = output()
        for other in [output(stabilized: [.back, .front]), output(photo: 48_000_000)] {
            // What another lens could be asked for is missing, whichever of the two is the wide one.
            #expect(pick([.takes(wanted)], wide: .takes(wanted), asked: [wanted, other]) == .lens)
            #expect(pick([.takes(wanted)], wide: .takes(other), asked: [other, wanted]) == .lens)
            #expect(pick([.takes(other)], wide: .untried, asked: [wanted, other]) == .virtual(0, like: other))
            #expect(pick([.takes(other)], wide: .untried, asked: [other, wanted]) == .virtual(0, like: other))
        }
        let still = output(lighter: false)
        #expect(pick([.takes(still)], wide: .takes(still), asked: [still, output()]) == .lens)
    }

    @Test func theFormatIsOneThatHasThePicturesOfEveryLens() {
        let smaller = output(Rung(.hd1080, 30))
        #expect(CameraOutput.covering([smaller, output()])?.rung == Rung(.uhd4k, 30))
        #expect(CameraOutput.covering([output(range: .sdr), output()])?.range == .hlg)
        // More pictures a second on one, more lines on the other: no format has both.
        let faster = output(Rung(.hd1080, 60))
        #expect(CameraOutput.covering([output(), faster]) == nil)
        #expect(CameraOutput.covering([]) == nil)
        #expect(pick([.untried], wide: .untried, asked: [output(), faster]) == .tryReference)
    }

    @Test func whatTheWideLensCannotGiveIsNotAskedOfTheVirtualCamera() {
        let large = output(photo: 48_000_000)
        for less in [output(stabilized: []), output(Rung(.hd1080, 30)), output()] {
            #expect(pick([.takes(less)], wide: .takes(less), asked: [large, large]) == .virtual(0, like: less))
        }
        // Without its stabilization the wide lens asks none for the others either.
        let still = output(stabilized: [])
        #expect(pick([.takes(still)], wide: .takes(still), asked: [output(), output()]) == .virtual(0, like: still))
    }

    @Test func withNothingToCompareWithAnyVirtualCameraWillDo() {
        let smaller = output(Rung(.hd1080, 30))
        #expect(pick([.takes(smaller)], wide: .refuses) == .virtual(0, like: nil))
        #expect(pick([.refuses], wide: .refuses) == .lens)
        #expect(pick([], wide: .takes(output())) == .lens)
        #expect(pick([], wide: .untried) == .lens)
    }

    @Test func aCandidateOfAnotherCameraIsForTheSamePictures() {
        let wanted = output()
        #expect(wanted.isSameFormat(as: candidate(back: 5)))
        #expect(!wanted.isSameFormat(as: candidate(Rung(.uhd4k, 24))))
        #expect(!wanted.isSameFormat(as: candidate(range: .sdr)))
        #expect(!wanted.isSameFormat(as: candidate(front: 2)))
    }
}
