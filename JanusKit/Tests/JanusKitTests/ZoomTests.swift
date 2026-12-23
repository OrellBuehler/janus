@testable import JanusKit
import Testing

private func option(_ lens: Lens, _ factor: Double, _ zoom: ClosedRange<Double> = 1 ... 100) -> LensOption {
    LensOption(lens: lens, factor: factor, zoom: zoom)
}

private func back(_ lenses: [LensOption], running: Lens = .wide) -> ZoomInfo {
    ZoomInfo(camera: .back, lenses: lenses, running: running)
}

private let allLenses = [option(.ultraWide, 0.5), option(.wide, 1), option(.telephoto, 5)]

/// The lenses of `allLenses` with a virtual camera of `covering` in place of a single one. Its device zoom counts from
/// its widest lens.
private func virtual(_ covering: [Lens], running: Lens = .wide) -> ZoomInfo {
    var info = back(allLenses, running: running)
    let factor = allLenses.first { $0.lens == covering.first }?.factor ?? 1
    info.virtual = VirtualZoom(lenses: covering, factor: factor, zoom: 1 ... 100)
    return info
}

private func factors(_ zoom: Zoom) -> [Double] {
    zoom.items.map(\.factor)
}

private func active(_ zoom: Zoom) -> Double? {
    zoom.items.first { $0.state == .active }?.factor
}

private func unavailable(_ zoom: Zoom) -> [Double] {
    zoom.items.filter { $0.state == .unavailable }.map(\.factor)
}

struct LensFactorTests {
    @Test func theSwitchOverFactorsAreRelativeToTheWideLens() {
        let triple: [Lens] = [.ultraWide, .wide, .telephoto]
        #expect(ZoomPolicy.lensFactors(of: triple, switchOvers: [2, 10]) == [.ultraWide: 0.5, .wide: 1, .telephoto: 5])
        #expect(ZoomPolicy.lensFactors(of: triple, switchOvers: [2, 6])[.telephoto] == 3)
        #expect(ZoomPolicy.lensFactors(of: triple, switchOvers: [2, 8])[.telephoto] == 4)
        #expect(ZoomPolicy.lensFactors(of: [.ultraWide, .wide], switchOvers: [2]) == [.ultraWide: 0.5, .wide: 1])
        #expect(ZoomPolicy.lensFactors(of: [.wide, .telephoto], switchOvers: [2]) == [.wide: 1, .telephoto: 2])
    }

    @Test func factorsThatDoNotFitLeaveTheWideLensAlone() {
        #expect(ZoomPolicy.lensFactors(of: [.ultraWide, .wide], switchOvers: []) == [.wide: 1])
        #expect(ZoomPolicy.lensFactors(of: [.ultraWide, .telephoto], switchOvers: [2]) == [.wide: 1])
    }
}

struct ZoomPolicyTests {
    @Test func startsAtOneOnTheWideLens() {
        let zoom = ZoomPolicy.zoom(nil, info: back(allLenses), maySwitch: true)
        #expect(zoom.lens == .wide)
        #expect(zoom.deviceFactor == 1)
        #expect(zoom.factor == 1)
        #expect(factors(zoom) == [0.5, 1, 2, 5])
        #expect(active(zoom) == 1)
        #expect(unavailable(zoom).isEmpty)
    }

    @Test(arguments: [
        (0.5, Lens.ultraWide, 1.0),
        (0.7, Lens.ultraWide, 1.4),
        (1.0, Lens.wide, 1.0),
        (3.0, Lens.wide, 3.0),
        (4.9, Lens.wide, 4.9),
        (4.97, Lens.telephoto, 1.0),
        (5.0, Lens.telephoto, 1.0),
        (7.0, Lens.telephoto, 1.4),
    ])
    func theFactorPicksTheLens(wanted: Double, lens: Lens, device: Double) {
        let zoom = ZoomPolicy.zoom(wanted, info: back(allLenses), maySwitch: true)
        #expect(zoom.lens == lens)
        #expect(isClose(zoom.deviceFactor, device))
        #expect(zoom.factor == wanted)
    }

    @Test func theActiveItemIsTheLastOneReached() {
        let info = back(allLenses)
        #expect(active(ZoomPolicy.zoom(0.9, info: info, maySwitch: true)) == 0.5)
        #expect(active(ZoomPolicy.zoom(1.9, info: info, maySwitch: true)) == 1)
        #expect(active(ZoomPolicy.zoom(2, info: info, maySwitch: true)) == 2)
        #expect(active(ZoomPolicy.zoom(9, info: info, maySwitch: true)) == 5)
    }

    @Test func staysWithinWhatTheLensesAndTheAppAllow() {
        #expect(ZoomPolicy.zoom(0.1, info: back(allLenses), maySwitch: true).factor == 0.5)
        #expect(ZoomPolicy.zoom(100, info: back(allLenses), maySwitch: true).factor == 10)
        let long = [option(.wide, 1), option(.telephoto, 8)]
        #expect(ZoomPolicy.zoom(100, info: back(long), maySwitch: true).factor == 16)
        let small = [option(.wide, 1, 1 ... 3)]
        #expect(ZoomPolicy.zoom(100, info: back(small), maySwitch: true).deviceFactor == 3)
    }

    @Test func aFormatThatStartsAboveOneIsNotAskedForLess() {
        let zoom = ZoomPolicy.zoom(nil, info: back([option(.wide, 1, 1.2 ... 10)]), maySwitch: true)
        #expect(zoom.factor == 1.2)
        #expect(zoom.deviceFactor == 1.2)
        #expect(active(zoom) == 1)
    }

    @Test func aRecordingStaysOnTheWideLensAndZoomsIt() {
        let near = ZoomPolicy.zoom(0.5, info: back(allLenses), maySwitch: false)
        #expect(near.lens == .wide)
        #expect(near.factor == 1)
        #expect(unavailable(near) == [0.5, 5])

        let far = ZoomPolicy.zoom(7, info: back(allLenses), maySwitch: false)
        #expect(far.lens == .wide)
        #expect(far.deviceFactor == 7)
        #expect(active(far) == 2)
    }

    @Test func aRecordingOnAnotherLensKeepsThatLens() {
        let tele = ZoomPolicy.zoom(1, info: back(allLenses, running: .telephoto), maySwitch: false)
        #expect(tele.lens == .telephoto)
        #expect(tele.factor == 5)
        #expect(tele.deviceFactor == 1)
        #expect(unavailable(tele) == [0.5, 1, 2])
        #expect(active(tele) == 5)

        let wider = ZoomPolicy.zoom(1.5, info: back(allLenses, running: .ultraWide), maySwitch: false)
        #expect(wider.lens == .ultraWide)
        #expect(wider.deviceFactor == 3)
        #expect(unavailable(wider) == [1, 2, 5])
        #expect(active(wider) == 0.5)
    }

    @Test func aLensThatIsNotThereLeavesItsFactorToTheOthers() {
        let zoom = ZoomPolicy.zoom(5, info: back([option(.ultraWide, 0.5), option(.wide, 1)]), maySwitch: true)
        #expect(zoom.lens == .wide)
        #expect(zoom.deviceFactor == 5)
        #expect(factors(zoom) == [0.5, 1, 2])
    }

    @Test func theFrontCameraHasOneAndTwoIfItCan() {
        let front = ZoomInfo(camera: .front, lenses: [option(.wide, 1)], isFront: true)
        let zoom = ZoomPolicy.zoom(100, info: front, maySwitch: true)
        #expect(factors(zoom) == [1, 2])
        #expect(zoom.factor == 4)
        let fixed = ZoomInfo(camera: .front, lenses: [option(.wide, 1, 1 ... 1.5)], isFront: true)
        #expect(factors(ZoomPolicy.zoom(nil, info: fixed, maySwitch: true)) == [1])
    }

    @Test func oneCameraShownTwiceCropsInsteadOfZooming() {
        let twice = ZoomInfo(camera: .back, lenses: [option(.wide, 1, 1 ... 4)], isShownTwice: true)
        let zoom = ZoomPolicy.zoom(9, info: twice, maySwitch: true)
        #expect(zoom.deviceFactor == 1)
        #expect(zoom.factor == 4)
        #expect(factors(zoom) == [1, 2])
        #expect(active(zoom) == 2)
    }

    @Test func aSecondLensInTheLargePictureCountsFromItsOwnFactor() {
        let ultraWide = ZoomInfo(camera: .second(.ultraWide), lenses: [option(.ultraWide, 0.5)], running: .ultraWide)
        let zoom = ZoomPolicy.zoom(nil, info: ultraWide, maySwitch: true)
        #expect(zoom.factor == 0.5)
        #expect(zoom.deviceFactor == 1)
        #expect(factors(zoom) == [0.5, 1])
        let telephoto = ZoomInfo(camera: .second(.telephoto), lenses: [option(.telephoto, 5)], running: .telephoto)
        #expect(factors(ZoomPolicy.zoom(nil, info: telephoto, maySwitch: true)) == [5, 10])
    }

    @Test func withoutALensThereIsNothingToOffer() {
        let zoom = ZoomPolicy.zoom(2, info: back([]), maySwitch: true)
        #expect(zoom.items.isEmpty)
        #expect(zoom.deviceFactor == 1)
    }
}

struct VirtualZoomTests {
    private let triple = virtual([.ultraWide, .wide, .telephoto])

    @Test(arguments: [(0.5, 1.0), (1.0, 2.0), (2.0, 4.0), (5.0, 10.0), (7.0, 14.0)])
    func aCameraThatCoversEveryLensOnlyZooms(wanted: Double, device: Double) {
        let zoom = ZoomPolicy.zoom(wanted, info: triple, maySwitch: true)
        #expect(!zoom.switches)
        #expect(isClose(zoom.deviceFactor, device))
        #expect(zoom.factor == wanted)
    }

    @Test func aRecordingReachesWhatTheCameraCovers() {
        let zoom = ZoomPolicy.zoom(0.5, info: triple, maySwitch: false)
        #expect(zoom.factor == 0.5)
        #expect(!zoom.switches)
        #expect(unavailable(zoom).isEmpty)

        let two = virtual([.ultraWide, .wide])
        let near = ZoomPolicy.zoom(0.5, info: two, maySwitch: false)
        #expect(near.factor == 0.5)
        #expect(near.deviceFactor == 1)
        #expect(unavailable(near) == [5])
        // Past the lens it cannot have it enlarges what it has.
        let far = ZoomPolicy.zoom(7, info: two, maySwitch: false)
        #expect(far.deviceFactor == 14)
        #expect(active(far) == 2)
    }

    @Test func onlyALensItDoesNotCoverNeedsAnotherCamera() {
        let two = virtual([.ultraWide, .wide])
        #expect(!ZoomPolicy.zoom(0.5, info: two, maySwitch: true).switches)
        #expect(!ZoomPolicy.zoom(4.9, info: two, maySwitch: true).switches)
        let tele = ZoomPolicy.zoom(5, info: two, maySwitch: true)
        #expect(tele.switches)
        #expect(tele.lens == .telephoto)
        #expect(tele.deviceFactor == 1)

        let dual = virtual([.wide, .telephoto], running: .telephoto)
        #expect(!ZoomPolicy.zoom(1, info: dual, maySwitch: true).switches)
        #expect(ZoomPolicy.zoom(0.5, info: dual, maySwitch: true).switches)
    }

    @Test func aCameraWithoutTheUltraWideCountsFromTheWideLens() {
        let dual = virtual([.wide, .telephoto])
        for wanted in [1.0, 2, 5, 7] {
            #expect(ZoomPolicy.zoom(wanted, info: dual, maySwitch: true).deviceFactor == wanted)
        }
        let recording = ZoomPolicy.zoom(0.5, info: dual, maySwitch: false)
        #expect(recording.factor == 1)
        #expect(recording.deviceFactor == 1)
        #expect(unavailable(recording) == [0.5])
    }

    @Test func aSingleLensNeedsAnotherCameraForTheNext() {
        #expect(ZoomPolicy.zoom(5, info: back(allLenses), maySwitch: true).switches)
        #expect(!ZoomPolicy.zoom(3, info: back(allLenses), maySwitch: true).switches)
        #expect(!ZoomPolicy.zoom(5, info: back(allLenses), maySwitch: false).switches)
        #expect(back(allLenses).covered == [.wide])
        #expect(triple.covered == [.ultraWide, .wide, .telephoto])
    }
}

struct ZoomControlTests {
    @Test func eachCameraKeepsItsZoom() {
        let main = back(allLenses)
        let front = ZoomInfo(camera: .front, lenses: [option(.wide, 1)], isFront: true)
        var control = ZoomControl()
        control.set(3, info: main, maySwitch: true)
        control.set(2, info: front, maySwitch: true)
        #expect(control.zoom(for: main, maySwitch: true).factor == 3)
        #expect(control.zoom(for: front, maySwitch: true).factor == 2)
    }

    @Test func remembersWhatTheCameraCouldDo() {
        var control = ZoomControl()
        control.set(100, info: back(allLenses), maySwitch: true)
        #expect(control.factors[.back] == 10)
        control.set(0.5, info: back(allLenses), maySwitch: false)
        #expect(control.factors[.back] == 1)
    }

    @Test func theCameraOfAPictureDependsOnTheSecondOne() {
        #expect(ZoomedCamera(slot: .back, second: .telephoto) == .back)
        #expect(ZoomedCamera(slot: .front, second: .front) == .front)
        #expect(ZoomedCamera(slot: .front, second: .same) == .front)
        #expect(ZoomedCamera(slot: .front, second: .ultraWide) == .second(.ultraWide))
        #expect(SecondSource.telephoto.lens == .telephoto)
        #expect(SecondSource.front.lens == nil)
    }
}

struct ZoomTextTests {
    @Test func writesAtMostOneDecimal() {
        #expect(ZoomText.number(1) == "1")
        #expect(ZoomText.number(1.44) == "1.4")
        #expect(ZoomText.number(0.5) == "0.5")
        #expect(ZoomText.number(4.97) == "5")
        #expect(ZoomText.number(2.5, separator: ",") == "2,5")
        #expect(ZoomText.short(0.5) == ".5")
        #expect(ZoomText.short(0.5, separator: ",") == ",5")
        #expect(ZoomText.short(10) == "10")
    }
}

struct ZoomLayoutTests {
    @Test func theCropZoomOfAPictureWaitsWhileItIsLarge() {
        var layout = LayoutState.preset(.pip)
        layout.panes[1].cropZoom = 2
        var parked: [CameraPosition: Double] = [:]

        layout.swap()
        layout.parkCropZooms(&parked)
        #expect(layout.panes[0].camera == .front)
        #expect(layout.panes[0].cropZoom == 1)
        #expect(layout.panes[1].cropZoom == 1)
        #expect(parked == [.front: 2])

        layout.swap()
        layout.parkCropZooms(&parked)
        #expect(layout.panes[1].camera == .front)
        #expect(layout.panes[1].cropZoom == 2)
        #expect(parked.isEmpty)
    }

    @Test func aSmallPictureThatFollowsAFaceKeepsFollowingThroughSwaps() {
        var layout = LayoutState.preset(.pip)
        layout.setFollowsFace(true)
        layout.zoomCrop(paneAt: 1, scale: 2)
        let chosen = FaceFollow.minZoom * 2
        var parked: [CameraPosition: Double] = [:]

        layout.swap()
        layout.parkCropZooms(&parked)
        #expect(layout.followingPane == 1)
        #expect(layout.panes[1].camera == .back)
        #expect(layout.panes[1].cropZoom == 1)
        #expect(parked == [.front: chosen])

        // One camera shown twice zooms by the crop of the large picture.
        layout.zoomCrop(paneAt: 0, scale: 3)
        #expect(layout.followingPane == 1)

        layout.swap()
        layout.parkCropZooms(&parked)
        #expect(layout.followingPane == 1)
        #expect(layout.panes[1].camera == .front)
        #expect(layout.panes[1].cropZoom == chosen)

        layout.resetLargeCropZooms()
        #expect(layout.followingPane == 1)
        #expect(layout.panes[1].cropZoom == chosen)
    }

    @Test func storedCropZoomsOfLargePicturesGo() {
        var pip = LayoutState.preset(.pip)
        pip.panes[0].cropZoom = 3
        pip.panes[1].cropZoom = 2
        pip.resetLargeCropZooms()
        #expect(pip.panes.map(\.cropZoom) == [1, 2])

        var halves = LayoutState.preset(.sideBySide)
        halves.panes[0].cropZoom = 3
        halves.panes[1].cropZoom = 2
        halves.panes[1].cropCenter = LayoutPoint(x: 0.2, y: 0.5)
        halves.resetLargeCropZooms()
        #expect(halves.panes.map(\.cropZoom) == [1, 1])
        #expect(halves.panes[1].cropCenter == LayoutPoint(x: 0.2, y: 0.5))
    }
}

struct ZoomExposureTests {
    @Test func aZoomEndsATappedPlace() {
        var control = ExposureControl()
        control.tap(.back, at: LayoutPoint(x: 0.6, y: 0.5))
        control.zoomed(.front, by: 2)
        control.zoomed(.back, by: 1)
        #expect(control.spot != nil)
        control.zoomed(.back, by: 2)
        #expect(control.spot == nil)
    }

    @Test func aLockedPlaceMovesWithWhatItShows() throws {
        var control = ExposureControl()
        control.tap(.back, at: LayoutPoint(x: 0.6, y: 0.25), locks: true)
        control.zoomed(.back, by: 2)
        var spot = try #require(control.spot)
        #expect(isClose(spot.shownPoint.x, 0.7))
        #expect(isClose(spot.shownPoint.y, 0))
        #expect(spot.point == LayoutPoint(x: 0.6, y: 0.25))
        control.zoomed(.back, by: 0.5)
        spot = try #require(control.spot)
        #expect(spot.shownPoint == LayoutPoint(x: 0.6, y: 0.25))
    }
}

struct ZoomHandoverTests {
    private let wide = 1.0 ... 100.0
    private let ultraWide = 0.5 ... 50.0
    private let telephoto = 5.0 ... 500.0

    @Test func theOldCameraGoesToTheWantedZoomAndTheNewOneTakesOver() {
        let handover = ZoomHandover(from: 2, to: 5, old: wide, new: telephoto)
        #expect(handover == ZoomHandover(from: 5, to: 5, old: wide, new: telephoto))
        #expect(handover.leave == 5)
        #expect(handover.arrive == 5)
    }

    @Test func aLensThatCannotGoWiderStaysAndTheNewOneStartsThere() {
        let back = ZoomHandover(from: 5, to: 1, old: telephoto, new: wide)
        #expect(back.leave == 5)
        #expect(back.arrive == 5)
        let toUltraWide = ZoomHandover(from: 1, to: 0.5, old: wide, new: ultraWide)
        #expect(toUltraWide.leave == 1)
        #expect(toUltraWide.arrive == 1)
    }

    @Test func aLensThatCannotGoThatCloseIsMetAtItsOwnStart() {
        let handover = ZoomHandover(from: 1, to: 5, old: 1 ... 3, new: telephoto)
        #expect(handover.leave == 3)
        #expect(handover.arrive == 5)
    }

    @Test func theRampTakesTheSameTimeHoweverFarItGoes() throws {
        #expect(ZoomRamp.rate(from: 1, to: 4, over: 0.5) == 4)
        #expect(ZoomRamp.rate(from: 4, to: 1, over: 0.5) == 4)
        let short = try #require(ZoomRamp.rate(from: 1, to: 2, over: 0.25))
        #expect(short == 4)
        #expect(ZoomRamp.rate(from: 2, to: 2, over: 0.5) == nil)
    }
}
