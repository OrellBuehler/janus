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
    private func candidate(_ rung: Rung, back: Int = 0) -> Candidate {
        let format = FormatDescriptor(
            index: back,
            width: rung.resolution.width,
            height: rung.resolution.height,
            minFrameRate: 1,
            maxFrameRate: 60,
            depth: .eight,
            supportsHLG: false,
            isMultiCamSupported: true,
            fieldOfView: 70
        )
        let pair = FormatPair(back: format, front: nil, frameRate: rung.frameRate, range: .sdr)
        return Candidate(rung: rung, pair: pair)
    }

    private func output(
        _ rung: Rung = Rung(.uhd4k, 30),
        stabilized: Set<CameraPosition> = [.back],
        photo: Int? = 12_000_000,
        back: Int = 0
    ) -> CameraOutput {
        CameraOutput(candidate(rung, back: back), stabilized: stabilized, photoPixels: photo)
    }

    /// Each virtual camera gives what it has whatever is asked, as far as it is for the same pictures.
    private func pick(_ cameras: [CameraOutcome], lens: CameraOutcome, ideal: CameraOutput? = nil) -> CameraPick {
        CameraPick.pick(
            virtual: cameras.count,
            ideal: ideal ?? output(),
            virtualOutcome: { index, wanted in
                guard case let .takes(output) = cameras[index], let wanted else { return cameras[index] }
                return output.rung == wanted.rung ? cameras[index] : .refuses
            },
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
            output(stabilized: []),
            output(photo: nil),
            output(photo: 8_000_000),
        ] {
            #expect(pick([.takes(less)], lens: .untried) == .tryLens)
            #expect(pick([.takes(less)], lens: .takes(output())) == .lens)
        }
        // Another format of the back camera is as good.
        #expect(pick([.takes(output(back: 7))], lens: .untried) == .virtual(0, like: output()))
    }

    @Test func whatTheLensCannotGiveIsNotAskedOfTheVirtualCamera() {
        let unstabilized = output(stabilized: [])
        #expect(pick([.takes(unstabilized)], lens: .takes(unstabilized)) == .virtual(0, like: unstabilized))
        let smaller = output(Rung(.hd1080, 30))
        #expect(pick([.takes(smaller)], lens: .takes(smaller)) == .virtual(0, like: smaller))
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
        #expect(wanted.isSameFormat(as: candidate(Rung(.uhd4k, 30), back: 5)))
        #expect(!wanted.isSameFormat(as: candidate(Rung(.uhd4k, 24))))
    }
}
