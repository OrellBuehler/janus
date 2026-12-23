@testable import JanusKit
import Testing

struct ExposureControlTests {
    @Test func theDialMovesInThirdsWithinItsRange() {
        var control = ExposureControl()
        control.setBias(0.4)
        #expect(isClose(control.bias, 1.0 / 3))
        control.setBias(0.6)
        #expect(isClose(control.bias, 2.0 / 3))
        control.setBias(-9)
        #expect(control.bias == -2)
        control.setBias(0.1)
        #expect(control.bias == 0)
    }

    @Test func theDialHoldsForBothCameras() {
        var control = ExposureControl()
        #expect(control.cameras(shownTwice: false) == [.back: .auto, .front: .auto])
        control.setBias(1)
        #expect(control.cameras(shownTwice: false) == [
            .back: CameraExposure(bias: 1),
            .front: CameraExposure(bias: 1),
        ])
    }

    @Test func aTapConcernsItsCameraAlone() {
        var control = ExposureControl()
        control.setBias(1)
        control.tap(.front, at: LayoutPoint(x: 0.2, y: 0.3))
        control.adjustSpot(by: -0.5)
        let cameras = control.cameras(shownTwice: false)
        #expect(cameras[.back] == CameraExposure(bias: 1))
        #expect(cameras[.front] == CameraExposure(bias: 0.5, point: LayoutPoint(x: 0.2, y: 0.3), tap: 1))
    }

    @Test func oneCameraShownTwiceHasOneExposure() {
        var control = ExposureControl()
        control.tap(.front, at: .center)
        let cameras = control.cameras(shownTwice: true)
        #expect(cameras[.back] == cameras[.front])
        #expect(cameras[.back]?.point == .center)
    }

    @Test func aNewTapStartsOverAndIsTellableFromTheLast() {
        var control = ExposureControl()
        control.tap(.back, at: .center)
        let first = control.spot
        control.adjustSpot(by: 1)
        control.tap(.back, at: .center)
        #expect(control.spot?.bias == 0)
        #expect(control.spot?.tap != first?.tap)
        control.clearSpot()
        control.tap(.back, at: .center)
        #expect(control.spot?.tap == 3)
    }

    @Test func theDragStaysInItsRangeAndNeedsAPlace() {
        var control = ExposureControl()
        control.adjustSpot(by: 1)
        #expect(control == ExposureControl())
        control.tap(.back, at: .center)
        control.adjustSpot(by: 5)
        #expect(control.spot?.bias == 2)
        control.adjustSpot(by: -9)
        #expect(control.spot?.bias == -2)
        control.clearSpot()
        #expect(control.cameras(shownTwice: false)[.back] == .auto)
    }
}

struct ExposureLockTests {
    @Test func aLockedPlaceOutlivesTheSceneButNotTheNextTap() {
        var control = ExposureControl()
        control.tap(.back, at: .center)
        #expect(!control.isLocked(.back))
        control.sceneChanged()
        #expect(control.spot == nil)

        control.tap(.back, at: .center, locks: true)
        #expect(control.isLocked(.back))
        #expect(!control.isLocked(.front))
        control.sceneChanged()
        #expect(control.spot?.isLocked == true)
        #expect(control.cameras(shownTwice: false)[.back]?.isLocked == true)
        #expect(control.cameras(shownTwice: false)[.front] == .auto)

        control.tap(.front, at: .center)
        #expect(!control.isLocked(.front))
        #expect(control.spot?.isLocked == false)
        #expect(control.cameras(shownTwice: false)[.back] == .auto)
    }

    @Test func aLockedPlaceStillGetsBrighter() {
        var control = ExposureControl()
        control.setBias(1)
        control.tap(.back, at: .center, locks: true)
        control.adjustSpot(by: 0.5)
        #expect(control.cameras(shownTwice: false)[.back]?.bias == 1.5)
        #expect(control.spot?.isLocked == true)
    }

    @Test func aDragReachesTheCameraInSmallSteps() {
        var control = ExposureControl()
        control.tap(.back, at: .center)
        control.adjustSpot(by: 0.01)
        #expect(control.cameras(shownTwice: false)[.back]?.bias == 0)
        control.adjustSpot(by: 0.02)
        #expect(isClose(control.cameras(shownTwice: false)[.back]?.bias ?? 0, 0.05))
    }

    private let locked = LockedExposure(duration: 1.0 / 50, iso: 400, bias: 0)
    private let wide = LockedExposure.Limits(duration: 0.0001 ... 1.0 / 24, iso: 50 ... 3200)

    @Test func theSameFormatKeepsShutterAndSensitivity() {
        let settings = locked.settings(bias: 0, within: wide)
        #expect(isClose(settings.duration, 1.0 / 50))
        #expect(isClose(settings.iso, 400))
    }

    @Test func aFasterFormatTradesTimeForSensitivity() {
        let fast = LockedExposure.Limits(duration: 0.0001 ... 1.0 / 100, iso: 50 ... 3200)
        let settings = locked.settings(bias: 0, within: fast)
        #expect(isClose(settings.duration, 1.0 / 100))
        #expect(isClose(settings.iso, 800))
        // The way back is the same as before.
        #expect(isClose(locked.settings(bias: 0, within: wide).iso, 400))
    }

    @Test func aNewBrightnessCountsFromTheLockedOne() {
        let brighter = LockedExposure(duration: 1.0 / 50, iso: 400, bias: 1).settings(bias: 2, within: wide)
        #expect(isClose(brighter.duration, 1.0 / 50))
        #expect(isClose(brighter.iso, 800))
        let darker = locked.settings(bias: -1, within: wide)
        #expect(isClose(darker.iso, 200))
    }

    @Test func theShutterHelpsWhereTheSensitivityEnds() {
        let short = LockedExposure.Limits(duration: 0.0001 ... 1.0 / 24, iso: 200 ... 800)
        let darker = locked.settings(bias: -2, within: short)
        #expect(isClose(darker.iso, 200))
        #expect(isClose(darker.duration, 1.0 / 100))
        let brighter = LockedExposure(duration: 1.0 / 100, iso: 800, bias: 0).settings(bias: 1, within: short)
        #expect(isClose(brighter.iso, 800))
        #expect(isClose(brighter.duration, 1.0 / 50))
    }

    @Test func nothingLeavesTheLimits() {
        for bias in stride(from: -4.0, through: 4, by: 0.5) {
            let limits = LockedExposure.Limits(duration: 0.001 ... 1.0 / 60, iso: 50 ... 1000)
            let settings = locked.settings(bias: bias, within: limits)
            #expect(limits.duration.contains(settings.duration))
            #expect(limits.iso.contains(settings.iso))
        }
    }
}

struct SensorPointTests {
    private func pane(zoom: Double = 1, center: LayoutPoint = .center) -> Pane {
        Pane(camera: .back, frame: .full, cropZoom: zoom, cropCenter: center)
    }

    private func sensor(_ pane: Pane, _ x: Double, _ y: Double, mirrored: Bool = false, turns: Int) -> LayoutPoint {
        pane.sensorPoint(
            canvas: LayoutPoint(x: x, y: y),
            canvasAspect: portraitAspect,
            sourceAspect: portraitAspect,
            mirrored: mirrored,
            turns: turns
        )
    }

    /// Held upright, the top of the picture is the left side of the sensor's picture, as the shader test shows.
    @Test func theTopOfAnUprightPictureIsTheLeftOfTheSensor() {
        let point = sensor(pane(), 0.25, 0.1, turns: 1)
        #expect(isClose(point.x, 0.1))
        #expect(isClose(point.y, 0.75))
        let mirrored = sensor(pane(), 0.25, 0.1, mirrored: true, turns: 1)
        #expect(isClose(mirrored.x, 0.1))
        #expect(isClose(mirrored.y, 0.25))
    }

    @Test func theCropCounts() {
        let point = sensor(pane(zoom: 2, center: LayoutPoint(x: 0.25, y: 0.75)), 1, 0, turns: 0)
        #expect(isClose(point.x, 0.5))
        #expect(isClose(point.y, 0.5))
    }

    @Test func everyWayLeadsBack() throws {
        let frame = LayoutRect(x: 0.3, y: 0.5, width: 0.6, height: 0.4)
        let target = LayoutPoint(x: 0.42, y: 0.81)
        for turns in 0 ..< 4 {
            for mirrored in [false, true] {
                for zoom in [1.0, 1.7] {
                    let pane = Pane(
                        camera: .front,
                        frame: frame,
                        cropZoom: zoom,
                        cropCenter: LayoutPoint(x: 0.4, y: 0.3)
                    )
                    let sensor = pane.sensorPoint(
                        canvas: target,
                        canvasAspect: portraitAspect,
                        sourceAspect: portraitAspect,
                        mirrored: mirrored,
                        turns: turns
                    )
                    let back = try #require(pane.canvasPoint(
                        sensor: sensor,
                        canvasAspect: portraitAspect,
                        sourceAspect: portraitAspect,
                        mirrored: mirrored,
                        turns: turns
                    ))
                    #expect(isClose(back.x, target.x), "turns \(turns) mirrored \(mirrored) zoom \(zoom)")
                    #expect(isClose(back.y, target.y), "turns \(turns) mirrored \(mirrored) zoom \(zoom)")
                }
            }
        }
    }

    @Test func whatTheCropHidesHasNoPlaceOnTheCanvas() {
        let hidden = pane(zoom: 2).canvasPoint(
            sensor: LayoutPoint(x: 0.1, y: 0.5),
            canvasAspect: portraitAspect,
            sourceAspect: portraitAspect,
            mirrored: false,
            turns: 0
        )
        #expect(hidden == nil)
    }
}

struct ExposureGestureTests {
    private let reach = LayoutPoint(x: 0.15, y: 0.1)

    private func spot(_ camera: CameraPosition, _ x: Double, _ y: Double) -> ExposureControl.Spot? {
        var control = ExposureControl()
        control.tap(camera, at: LayoutPoint(x: x, y: y))
        return control.spot
    }

    private func place(_ layout: LayoutState, _ spot: ExposureControl.Spot?) -> LayoutPoint? {
        spot.flatMap {
            layout.spotPoint(
                $0,
                canvasAspect: portraitAspect,
                sourceAspect: portraitAspect,
                mirrored: false,
                turns: 0
            )
        }
    }

    private func sets(
        _ layout: LayoutState,
        from start: LayoutPoint,
        moving delta: LayoutPoint = LayoutPoint(x: 0, y: -0.1),
        spot: LayoutPoint
    ) -> Bool {
        layout.dragSetsExposure(
            startingAt: start,
            moving: delta,
            spot: spot,
            reach: reach,
            canvasAspect: portraitAspect,
            sourceAspect: portraitAspect
        )
    }

    @Test func thePlaceShowsInTheLargePictureOnly() {
        var layout = LayoutState.preset(.pip, canvasAspect: portraitAspect)
        #expect(place(layout, spot(.back, 0.3, 0.3)) == LayoutPoint(x: 0.3, y: 0.3))
        let below = layout.panes[1].frame.center
        #expect(place(layout, spot(.back, below.x, below.y)) == nil)
        layout.swap()
        #expect(place(layout, spot(.back, 0.3, 0.3)) == nil)
        #expect(place(.single(.back), spot(.front, 0.3, 0.3)) == nil)
    }

    @Test func anUpOrDownDragAnywhereInTheLargePictureSetsTheExposure() {
        let layout = LayoutState.preset(.pip, canvasAspect: portraitAspect)
        let spot = LayoutPoint(x: 0.3, y: 0.3)
        #expect(sets(layout, from: LayoutPoint(x: 0.2, y: 0.6), spot: spot))
        #expect(!sets(layout, from: LayoutPoint(x: 0.2, y: 0.6), moving: LayoutPoint(x: 0.1, y: 0.01), spot: spot))
        #expect(!sets(layout, from: layout.panes[1].frame.center, spot: spot))
    }

    /// The same way on both axes of the canvas is not the same way on the screen.
    @Test func theDirectionIsMeasuredInDistances() {
        let layout = LayoutState.single(.back)
        let start = LayoutPoint(x: 0.5, y: 0.5)
        #expect(sets(layout, from: start, moving: LayoutPoint(x: 0.1, y: 0.06), spot: start))
        #expect(!sets(layout, from: start, moving: LayoutPoint(x: 0.1, y: 0.05), spot: start))
    }

    @Test func aPictureThatSlidesUpAndDownKeepsItsDragsAwayFromThePlace() {
        let layout = LayoutState.preset(.topBottom, canvasAspect: portraitAspect)
        let spot = LayoutPoint(x: 0.2, y: 0.2)
        #expect(sets(layout, from: LayoutPoint(x: 0.25, y: 0.25), spot: spot))
        #expect(!sets(layout, from: LayoutPoint(x: 0.8, y: 0.2), spot: spot))
        #expect(!sets(layout, from: LayoutPoint(x: 0.2, y: 0.8), spot: spot))
    }

    @Test func theDividerKeepsItsDrag() {
        let layout = LayoutState.preset(.topBottom, canvasAspect: portraitAspect)
        #expect(!sets(layout, from: LayoutPoint(x: 0.2, y: 0.49), spot: LayoutPoint(x: 0.2, y: 0.45)))
    }
}

struct ExposureCorrectionTests {
    private let held = LockedExposure(duration: 0.01, iso: 100, bias: 0)

    @Test func theSameLightNeedsNoCorrection() {
        #expect(held.correction(duration: 0.01, iso: 100, bias: 0) == 0)
        // Measured with a brighter setting, which the result already has in it.
        #expect(held.correction(duration: 0.01, iso: 200, bias: 1) == 0)
    }

    @Test func aBrighterResultIsTakenBack() {
        #expect(held.correction(duration: 0.01, iso: 200, bias: 0) == -1)
        #expect(held.correction(duration: 0.005, iso: 100, bias: 0) == 1)
        #expect(held.correction(duration: 0, iso: 100, bias: 0) == 0)
    }
}
