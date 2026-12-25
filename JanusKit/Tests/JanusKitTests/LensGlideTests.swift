import Foundation
@testable import JanusKit
import Testing

/// The speed of a zoom in powers of two a second.
private func speed(_ zoom: (Double) -> Double, at time: Double) -> Double {
    (log2(zoom(time + 0.001)) - log2(zoom(time))) / 0.001
}

struct LensLeaveTests {
    /// Zoom factors as shown: a camera with the wide lens and a longer one, and one with the ultra-wide and the wide.
    private let dual = 1.0 ... 100.0
    private let dualWide = 0.5 ... 50.0

    @Test func zoomingInTheOldCameraStopsACropShortOfTheWantedFactor() {
        #expect(LensGlide.leave(from: 1, to: 5, old: dualWide) == 2)
        #expect(LensGlide.leave(from: 0.5, to: 5, old: dualWide) == 2)
    }

    @Test func itNeverGoesBackForThat() {
        #expect(LensGlide.leave(from: 2, to: 5, old: dualWide) == 2)
        #expect(LensGlide.leave(from: 4, to: 5, old: dualWide) == 4)
        #expect(LensGlide.leave(from: 1, to: 2, old: dualWide) == 1)
    }

    @Test func zoomingOutItGoesAsWideAsItCan() {
        #expect(LensGlide.leave(from: 5, to: 0.5, old: dual) == 1)
        #expect(LensGlide.leave(from: 1, to: 0.5, old: dual) == 1)
        #expect(LensGlide.leave(from: 5, to: 2, old: dual) == 2)
        #expect(LensGlide.leave(from: 5, to: 1, old: 5 ... 500) == 5)
    }

    @Test func itStaysWithinWhatTheOldCameraTakes() {
        #expect(LensGlide.leave(from: 1, to: 10, old: 1 ... 3) == 3)
    }

    @Test func theExchangeWaitsForTheWidestPictureOnlyWhereTheCameraZoomsOut() {
        #expect(LensGlide.wait(for: 1, from: 5) > LensGlide.leaveTime)
        #expect(LensGlide.wait(for: 2, from: 1) < LensGlide.leaveTime)
    }

    @Test func aCameraThatLagsBehindItsRampIsWhereItWasSeen() {
        var leave = LensLeave(from: 4, to: 1, began: 10, duration: 0.2)
        leave.saw(4, at: 10.02)
        leave.saw(2.5, at: 10.1)
        leave.saw(2.5, at: 10.05)
        #expect(leave.zoom(at: 10.1) == 2.5)
        #expect(leave.zoom(at: 10.06) < 4 && leave.zoom(at: 10.06) > 2.5)
        // Never ahead of what was asked for, and there in the end.
        leave.saw(1, at: 10.12)
        #expect(isClose(leave.zoom(at: 10.12), pow(4, 1 - 0.6)))
        #expect(isClose(leave.zoom(at: 10.31), 1))
    }

    @Test func theCameraRampsAtASteadyRate() {
        let leave = LensLeave(from: 1, to: 4, began: 10, duration: 0.2)
        #expect(leave.zoom(at: 9) == 1)
        #expect(isClose(leave.zoom(at: 10.1), 2))
        #expect(isClose(leave.zoom(at: 10.2), 4))
        #expect(leave.zoom(at: 11) == 4)
        #expect(LensLeave(from: 2, to: 2, began: 10, duration: 0).zoom(at: 10) == 2)
    }
}

struct LensGlideTests {
    private let zoomIn = LensGlide(leaving: LensLeave(from: 1, to: 2, began: 10, duration: 0.2), to: 5)
    private let zoomOut = LensGlide(leaving: LensLeave(from: 5, to: 1, began: 10, duration: 0.2), to: 0.5)

    @Test func theDrawnZoomGoesOnFromTheCameraToTheWantedFactor() {
        let leaving = zoomIn.leaving
        #expect(zoomIn.zoom(at: 10.1) == leaving.zoom(at: 10.1))
        #expect(isClose(zoomIn.zoom(at: 10.2), 2))
        var last = 2.0
        for step in 1 ... 36 {
            let zoom = zoomIn.zoom(at: 10.2 + Double(step) / 60)
            #expect(zoom >= last)
            last = zoom
        }
        #expect(isClose(last, 5))
        #expect(isClose(zoomIn.zoom(at: 20), 5))
    }

    @Test func itStartsAsFastAsTheCameraWasAndSlowsDown() {
        let camera = speed(zoomIn.leaving.zoom, at: 10.1)
        #expect(isClose(speed(zoomIn.zoom, at: 10.2), camera, tolerance: 0.1))
        #expect(speed(zoomIn.zoom, at: 10.5) < camera / 2)
        #expect(speed(zoomIn.zoom, at: 10.79) < 0.1)
    }

    @Test func aCameraThatDidNotMoveStillGivesAMovementThatStartsAtOnce() {
        let still = LensGlide(leaving: LensLeave(from: 2, to: 2, began: 10, duration: 0), to: 4)
        #expect(still.zoom(at: 10) == 2)
        #expect(speed(still.zoom, at: 10) > 2)
        #expect(isClose(still.zoom(at: 10.6), 4))
    }

    /// When the first picture of the new camera comes, with the usual pause.
    private let usualArrival = 10 + LensGlide.leaveTime + LensGlide.lastPictures + LensGlide.usualPause

    @Test func zoomingOutThePictureWidensForAsLongAsTheExchangeTakes() {
        #expect(zoomOut.zoom(at: 10) == 5)
        for step in 0 ..< 18 {
            #expect(speed(zoomOut.zoom, at: 10 + Double(step) * 0.05) < -1)
        }
        #expect(zoomOut.zoom(at: usualArrival) > 1)
        // The widest picture is there by then: enlarged, never wider than it is.
        #expect(zoomOut.scale(at: 10.3, ofPictureAt: 10.25) < 3)
        for time in [11.05, 20] {
            #expect(isClose(zoomOut.zoom(at: time), 1))
            #expect(isClose(zoomOut.scale(at: time, ofPictureAt: 10.25), 1))
            #expect(!zoomOut.isMoving(at: time))
        }
    }

    @Test func theMovementOutDoesNotStopWhereTheNewCameraTakesOver() {
        for pause in [0.4, 0.5, 0.6, 0.75] {
            let leaving = LensLeave(from: 5, to: 1, began: 10, duration: 0.2)
            var glide = LensGlide(leaving: leaving, to: 0.5, pause: pause)
            let arrival = 10.3 + pause
            let before = speed(glide.zoom, at: arrival - 0.002)
            glide.arrive(at: arrival, over: 10.25)
            #expect(before < -1)
            #expect(isClose(speed(glide.zoom, at: arrival), before, tolerance: 0.1))
            #expect(isClose(glide.pause ?? 0, pause))
            var last = glide.zoom(at: arrival)
            for step in 1 ... 60 {
                let zoom = glide.zoom(at: arrival + Double(step) / 60)
                #expect(zoom <= last)
                last = zoom
            }
            #expect(isClose(last, 0.5))
        }
    }

    @Test func anExchangeThatEndsAtTheWidestOfTheOldCameraMovesTheSameWay() {
        var glide = LensGlide(leaving: zoomOut.leaving, to: 1)
        #expect(glide.zoom(at: 10.5) > 1.5)
        glide.arrive(at: usualArrival, over: 10.25)
        #expect(glide.newScale(at: usualArrival) > 1)
        #expect(isClose(glide.zoom(at: usualArrival + LensGlide.widenTime), 1))
    }

    @Test func aLatePictureOfTheOldCameraIsEnlargedByWhatItReallyLacks() {
        var glide = zoomOut
        glide.saw(5, at: 10.05)
        glide.saw(3, at: 10.15)
        #expect(isClose(glide.scale(at: 10.16, ofPictureAt: 10.15) * 3, glide.zoom(at: 10.16)))
        // Zooming in the pictures are drawn as they come.
        var inwards = zoomIn
        inwards.saw(1.2, at: 10.15)
        #expect(inwards == zoomIn)
    }

    @Test func thePicturesOfTheNewCameraCarryTheZoomOut() {
        var glide = zoomOut
        glide.arrive(at: 12, over: 10.25)
        // It takes them at 0.5: enlarged twice they show what stood.
        #expect(isClose(glide.newScale(at: 12), 2))
        #expect(isClose(speed(glide.zoom, at: 12), 0, tolerance: 0.05))
        #expect(isClose(glide.zoom(at: 12 + LensGlide.widenTime / 2), 0.5.squareRoot()))
        // Fully there, and still on the way.
        #expect(glide.opacity(at: 12.25) == 1 && glide.isMoving(at: 12.25) && !glide.isOver(at: 12.25))
        #expect(isClose(glide.newScale(at: 12 + LensGlide.widenTime), 1))
        #expect(glide.isOver(at: 12.51) && !glide.isMoving(at: 12.51))
    }

    @Test func thePictureThatStoodDecidesWhereTheNewCameraStarts() {
        var glide = zoomOut
        // The exchange stopped the pictures half way through the ramp, and the movement got there long ago.
        let stood = glide.leaving.zoom(at: 10.1)
        #expect(isClose(glide.zoom(at: 11, ofPictureAt: 10.1), stood))
        glide.arrive(at: 11, over: 10.1)
        #expect(isClose(glide.newScale(at: 11), stood / 0.5))
    }

    @Test func nothingIsDrawnWiderThanACameraTookIt() {
        let ways = [(1.0, 1.0, 0.5), (5, 1, 0.5), (0.5, 2, 5), (1, 2, 5), (5, 2, 2), (5, 5, 1)]
        for (from, to, target) in ways {
            for (turned, arrival) in [(target, 10.7), (0.5, 10.9), (3, 11.2), (10, 10.3)] {
                let leaving = LensLeave(from: from, to: to, began: 10, duration: from == to ? 0 : 0.2)
                var glide = LensGlide(leaving: leaving, to: target)
                for step in 0 ... 120 {
                    let time = 10 + Double(step) / 60
                    if time >= 10.4 {
                        glide.turn(to: turned, at: time)
                    }
                    let captured = min(time, 10.15)
                    if time >= arrival {
                        glide.arrive(at: time, over: captured)
                    }
                    #expect(glide.scale(at: time, ofPictureAt: captured) >= 1)
                    #expect(glide.newScale(at: time) >= 1)
                }
            }
        }
    }

    @Test func aNewCameraThatShowsLessJustFadesIn() {
        var glide = zoomIn
        glide.arrive(at: 10.4, over: 10.1)
        #expect(glide.newScale(at: 10.4) == 1)
        #expect(glide.isOver(at: 10.61))
    }

    @Test func anotherExchangeGoesOnFromWhatWasStillEnlarged() {
        let leaving = LensLeave(from: 0.5, to: 2, began: 20, duration: 0.2)
        let glide = LensGlide(leaving: leaving, to: 5, enlarged: 1.5)
        #expect(isClose(glide.scale(at: 20, ofPictureAt: 20), 1.5))
        #expect(isClose(glide.zoom(at: 20.8), 5))
        #expect(LensGlide(leaving: leaving, to: 5, enlarged: 1) == LensGlide(leaving: leaving, to: 5))
    }

    @Test func aPictureIsScaledByWhatItLacksOfTheDrawnZoom() {
        // Live during the ramp it is as it is.
        #expect(isClose(zoomIn.scale(at: 10.1, ofPictureAt: 10.1), 1))
        // The camera stopped delivering half way through its ramp.
        #expect(isClose(zoomIn.scale(at: 10.8, ofPictureAt: 10.1), 5 / zoomIn.leaving.zoom(at: 10.1)))
        #expect(isClose(zoomIn.scale(at: 10.8, ofPictureAt: 10.3), 2.5))
    }

    @Test func anotherFactorGoesOnFromWhatIsDrawn() {
        var glide = zoomIn
        let drawn = glide.zoom(at: 10.4)
        glide.turn(to: 1, at: 10.4)
        #expect(glide.target == 1)
        #expect(isClose(glide.zoom(at: 10.4), drawn))
        #expect(glide.zoom(at: 10.5) < drawn)
        // No wider than the old camera's pictures, which are as they were.
        #expect(isClose(glide.zoom(at: 10.4 + LensGlide.turnTime), 2))
        #expect(isClose(glide.scale(at: 11, ofPictureAt: 10.3), 1))
        glide.arrive(at: 11, over: 10.3)
        #expect(isClose(glide.newScale(at: 11), 2))
        #expect(isClose(glide.zoom(at: 11 + LensGlide.widenTime), 1))
    }

    @Test func aFactorAskedForAfterTheArrivalIsTheNewCamerasToZoom() {
        var glide = zoomOut
        glide.arrive(at: 11, over: 10.25)
        let before = glide
        glide.turn(to: 0.8, at: 11.2)
        #expect(glide == before)
    }

    @Test func aPictureThatDoesNotCountGivesWayToTheOneThatStood() {
        var glide = zoomOut
        glide.arrive(at: 11, over: 10.25)
        let drawn = glide.zoom(at: 11.08)
        #expect(drawn < 1)
        glide.awaitAnother(at: 11.08)
        #expect(!glide.hasArrived && glide.newScale(at: 11.08) == 1)
        #expect(isClose(glide.zoom(at: 11.08), drawn))
        #expect(isClose(glide.zoom(at: 11.5), 1))
    }

    @Test func aFactorAskedForDuringTheRampTurnsThereWithoutAJump() {
        var glide = zoomIn
        let drawn = glide.zoom(at: 10.1)
        glide.turn(to: 3, at: 10.1)
        #expect(isClose(glide.zoom(at: 10.1), drawn))
        #expect(isClose(glide.zoom(at: 10.4), 3))
    }

    @Test func theSameFactorChangesNothing() {
        var glide = zoomIn
        glide.turn(to: 5, at: 10.4)
        #expect(glide == zoomIn)
    }

    @Test func theNewCameraFadesInOverWhatIsStillMoving() {
        var glide = zoomIn
        #expect(!glide.hasArrived && glide.opacity(at: 10.5) == 0)
        glide.arrive(at: 10.4, over: 10.1)
        glide.arrive(at: 10.5, over: 10.1)
        #expect(glide.opacity(at: 10.4) == 0)
        #expect(isClose(glide.opacity(at: 10.5), 0.5))
        #expect(glide.zoom(at: 10.55) > glide.zoom(at: 10.45))
        #expect(glide.isMoving(at: 10.55) && !glide.isOver(at: 10.55))
        #expect(glide.isOver(at: 10.61) && !glide.isMoving(at: 10.61))
        glide.awaitAnother(at: 10.61)
        #expect(!glide.hasArrived && !glide.isOver(at: 10.61))
    }

    @Test func aLongChangeStandsAtTheEndOfTheMovement() {
        #expect(zoomIn.isMoving(at: 10.1))
        #expect(zoomIn.isMoving(at: 10.7))
        #expect(!zoomIn.isMoving(at: 10.81))
        #expect(!zoomIn.isOver(at: 20))
    }

    @Test func nothingToDrawDoesNotMoveAfterTheCamera() {
        let glide = LensGlide(leaving: LensLeave(from: 2, to: 2, began: 10, duration: 0), to: 2)
        #expect(!glide.isMoving(at: 10))
        #expect(glide.zoom(at: 10) == 2)
    }
}

struct PicturePauseTests {
    @Test func theLongestPauseSinceATimeCounts() {
        let times = [1.0, 1.5, 1.625, 1.875, 2.0]
        #expect(PicturePause.longest(times, since: 1.55) == 0.25)
        // The pause that was running then belongs to it.
        #expect(PicturePause.longest(times, since: 1.25) == 0.5)
        #expect(PicturePause.longest(times, since: 3) == 0)
        #expect(PicturePause.longest([], since: 0) == 0)
    }
}
