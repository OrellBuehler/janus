import XCTest

@MainActor
final class CaptureFlowTests: XCTestCase {
    override func setUp() {
        super.setUp()
        continueAfterFailure = false
    }

    private func launch(_ extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-uitest", "-range", "sdr"] + extra
        app.launch()
        return app
    }

    private func waitForValue(
        _ element: XCUIElement,
        timeout: TimeInterval = 20,
        _ condition: @escaping (String) -> Bool
    ) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if element.exists, let value = element.value as? String, condition(value) {
                return true
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        return false
    }

    private func waitForLabel(
        _ element: XCUIElement,
        timeout: TimeInterval = 20,
        _ condition: @escaping (String) -> Bool
    ) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if element.exists, condition(element.label) {
                return true
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        return false
    }

    /// Drags the settings until all of a control lies in the part of the table that shows. `isHittable` cannot be
    /// asked on the way there: for a row below the screen it records a failure of its own.
    private func scroll(to control: XCUIElement, in app: XCUIApplication) {
        let table = app.tables["settings.table"]
        XCTAssertTrue(table.waitForExistence(timeout: 10))
        for _ in 0 ..< 16 {
            // Below the navigation bar and above the home indicator.
            let top = app.navigationBars.firstMatch.frame.maxY
            let bottom = min(table.frame.maxY, app.frame.maxY - 40)
            let frame = control.exists ? control.frame : .zero
            if !frame.isEmpty, frame.minY >= top, frame.maxY <= bottom {
                return
            }
            let isBelow = frame.isEmpty || frame.maxY > bottom
            // Short drags in the margin beside the rows, so that they move no switch or slider.
            let from = table.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: isBelow ? 0.7 : 0.45))
            let to = table.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: isBelow ? 0.45 : 0.7))
            from.press(forDuration: 0.05, thenDragTo: to, withVelocity: .slow, thenHoldForDuration: 0.1)
        }
        XCTFail("\(control) does not come into view")
    }

    func testLaunchShowsTheActiveFormat() {
        let app = launch()
        let badge = app.staticTexts["capture.badge"]
        XCTAssertTrue(waitForLabel(badge) { $0.contains("1080p 30") && $0.contains("SDR") })
        XCTAssertTrue(app.buttons["capture.shutter"].isEnabled)
    }

    func testGesturesChangeTheLayoutWhileRecording() {
        // 720p: composing and encoding 1080p in software starves the simulator's main thread on CI.
        let app = launch(["-resolution", "hd720"])
        let preview = app.otherElements["capture.preview"]
        let shutter = app.buttons["capture.shutter"]
        XCTAssertTrue(waitForValue(preview) { $0.hasPrefix("pip|back") })
        XCTAssertTrue(waitForLabel(app.staticTexts["capture.badge"]) { $0.contains("720p") })
        shutter.tap()
        XCTAssertTrue(waitForValue(shutter) { $0 == "recording" })

        preview.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.3)).doubleTap()
        XCTAssertTrue(waitForValue(preview) { $0.hasPrefix("pip|front") })

        app.buttons["capture.layoutButton"].tap()
        let sideBySide = app.buttons["Side by side"].firstMatch
        XCTAssertTrue(sideBySide.waitForExistence(timeout: 10))
        sideBySide.tap()
        XCTAssertTrue(waitForValue(preview) { $0.hasPrefix("sideBySide|front") && $0.contains("0.500") })

        let divider = preview.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        divider.press(
            forDuration: 0.2,
            thenDragTo: preview.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)),
            withVelocity: .slow,
            thenHoldForDuration: 0.1
        )
        XCTAssertTrue(waitForValue(preview) { $0.contains("0.700") })

        shutter.tap()
        XCTAssertTrue(waitForValue(shutter) { $0 == "idle" })
        // A label that takes taps is not reported as static text.
        let notice = app.descendants(matching: .any)["capture.notice"].firstMatch
        var seen: [String] = []
        let saved = waitForLabel(notice) { label in
            if seen.last != label {
                seen.append(label)
            }
            return label.contains("Saved")
        }
        XCTAssertTrue(saved, "notices seen: \(seen)")
    }

    func testPiPDragSnapsToACorner() {
        let app = launch()
        let preview = app.otherElements["capture.preview"]
        XCTAssertTrue(waitForValue(preview) { $0.hasPrefix("pip|back") })
        XCTAssertTrue(waitForLabel(app.staticTexts["capture.badge"]) { $0.contains("1080p") })
        let pip = preview.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.83))
        pip.press(forDuration: 0.2, thenDragTo: preview.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.25)))
        XCTAssertTrue(waitForValue(preview) { $0.contains("front:0.040,") })
    }

    func testTheTorchGoesOnAndOffAlsoWhileRecording() {
        let app = launch(["-resolution", "hd720"])
        let torch = app.buttons["capture.torch"]
        let shutter = app.buttons["capture.shutter"]
        XCTAssertTrue(waitForValue(torch) { $0 == "Off" })
        torch.tap()
        XCTAssertTrue(waitForValue(torch) { $0 == "On" && torch.yellowShare > 0.01 })
        shutter.tap()
        XCTAssertTrue(waitForValue(shutter) { $0 == "recording" })
        XCTAssertEqual(torch.value as? String, "On")
        torch.tap()
        XCTAssertTrue(waitForValue(torch) { $0 == "Off" })
        shutter.tap()
        XCTAssertTrue(waitForValue(shutter) { $0 == "idle" })
    }

    func testTheSelfTimerCountsDownAndATapCancelsIt() {
        let app = launch(["-resolution", "hd720"])
        let timer = app.buttons["capture.selfTimer"]
        let shutter = app.buttons["capture.shutter"]
        let countdown = app.buttons["capture.countdown"]
        XCTAssertTrue(waitForValue(timer) { $0 == "Off" })
        XCTAssertTrue(waitForValue(shutter) { _ in shutter.isEnabled })

        // Long enough that the tap which cancels cannot come too late.
        timer.tap()
        app.buttons["10 s"].firstMatch.tap()
        XCTAssertTrue(waitForValue(timer) { $0 == "10 seconds" && timer.yellowShare > 0.01 })
        shutter.tap()
        XCTAssertTrue(countdown.waitForExistence(timeout: 5))
        countdown.tap()
        XCTAssertTrue(waitForValue(shutter) { $0 == "idle" && !countdown.exists })

        timer.tap()
        app.buttons["3 s"].firstMatch.tap()
        XCTAssertTrue(waitForValue(timer) { $0 == "3 seconds" })
        shutter.tap()
        XCTAssertTrue(waitForValue(shutter, timeout: 30) { $0 == "recording" })
        // Stopping is never delayed.
        shutter.tap()
        XCTAssertTrue(waitForValue(shutter) { $0 == "idle" })
        XCTAssertFalse(countdown.exists)

        let photo = app.buttons["capture.photo"]
        XCTAssertTrue(waitForValue(shutter) { _ in photo.isEnabled })
        photo.tap()
        let notice = app.descendants(matching: .any)["capture.notice"].firstMatch
        XCTAssertTrue(waitForLabel(notice, timeout: 30) { $0.contains("Photo saved") })
    }

    func testACustomSelfTimerComesFromTheWheelAndStaysInTheMenu() {
        let app = launch(["-resolution", "hd720"])
        let timer = app.buttons["capture.selfTimer"]
        let shutter = app.buttons["capture.shutter"]
        // The value says where the volume buttons go.
        let layouts = app.buttons["capture.layoutButton"]
        XCTAssertTrue(waitForValue(timer) { $0 == "Off" })
        XCTAssertTrue(waitForValue(shutter) { _ in shutter.isEnabled })

        timer.tap()
        app.buttons["Custom…"].firstMatch.tap()
        let wheel = app.pickerWheels.firstMatch
        XCTAssertTrue(wheel.waitForExistence(timeout: 10))
        wheel.adjust(toPickerWheelValue: "20 seconds")
        app.buttons["capture.selfTimer.done"].tap()
        XCTAssertTrue(waitForValue(timer) { $0 == "20 seconds" })
        XCTAssertTrue(waitForValue(layouts) { $0 == "on" })

        timer.tap()
        app.buttons["3 s"].firstMatch.tap()
        XCTAssertTrue(waitForValue(timer) { $0 == "3 seconds" })
        timer.tap()
        app.buttons["20 s"].firstMatch.tap()
        XCTAssertTrue(waitForValue(timer) { $0 == "20 seconds" })

        // The wheel starts at the wait of one's own; leaving it changes nothing.
        timer.tap()
        app.buttons["Custom…"].firstMatch.tap()
        XCTAssertTrue(waitForValue(wheel) { $0.hasPrefix("20 seconds") })
        app.buttons["capture.selfTimer.cancel"].tap()
        XCTAssertTrue(wheel.waitForNonExistence(timeout: 10))
        XCTAssertTrue(waitForValue(timer) { $0 == "20 seconds" })

        let countdown = app.buttons["capture.countdown"]
        shutter.tap()
        XCTAssertTrue(countdown.waitForExistence(timeout: 5))
        countdown.tap()
        XCTAssertTrue(waitForValue(shutter) { $0 == "idle" && !countdown.exists })
    }

    func testGridAndLevelShowWhenSwitchedOn() {
        let app = launch(["-gravity", "0,-1,0"])
        XCTAssertTrue(waitForLabel(app.staticTexts["capture.badge"]) { $0.contains("1080p") })
        let grid = app.descendants(matching: .any)["capture.grid"].firstMatch
        let level = app.descendants(matching: .any)["capture.level"].firstMatch
        XCTAssertFalse(grid.exists)
        XCTAssertFalse(level.exists)
        app.buttons["capture.settings"].tap()
        for identifier in ["settings.grid", "settings.level"] {
            let toggle = app.switches[identifier].firstMatch
            scroll(to: toggle, in: app)
            toggle.tap()
        }
        app.buttons["settings.done"].tap()
        XCTAssertTrue(grid.waitForExistence(timeout: 10))
        XCTAssertTrue(waitForValue(level) { $0 == "Level" })
    }

    func testAnotherScreenEndsARunningSelfTimer() {
        let app = launch(["-resolution", "hd720"])
        let timer = app.buttons["capture.selfTimer"]
        let shutter = app.buttons["capture.shutter"]
        let countdown = app.buttons["capture.countdown"]
        XCTAssertTrue(waitForValue(shutter) { _ in shutter.isEnabled })
        timer.tap()
        app.buttons["10 s"].firstMatch.tap()
        XCTAssertTrue(waitForValue(timer) { $0 == "10 seconds" })
        shutter.tap()
        XCTAssertTrue(countdown.waitForExistence(timeout: 5))

        app.buttons["capture.settings"].tap()
        XCTAssertTrue(app.buttons["settings.done"].waitForExistence(timeout: 10))
        app.buttons["settings.done"].tap()
        XCTAssertTrue(waitForValue(shutter) { $0 == "idle" && shutter.isHittable && !countdown.exists })
    }

    func testTheHardwareButtonsComeBackHoweverTheLayoutsClose() {
        let app = launch()
        // The value says where the volume buttons go.
        let layouts = app.buttons["capture.layoutButton"]
        XCTAssertTrue(waitForValue(layouts) { $0 == "on" })
        let sideBySide = app.buttons["Side by side"].firstMatch

        layouts.tap()
        XCTAssertTrue(sideBySide.waitForExistence(timeout: 10))
        // Beside the sheet.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.04, dy: 0.1)).tap()
        XCTAssertTrue(sideBySide.waitForNonExistence(timeout: 10))
        XCTAssertTrue(waitForValue(layouts) { $0 == "on" })

        layouts.tap()
        XCTAssertTrue(sideBySide.waitForExistence(timeout: 10))
        sideBySide.tap()
        XCTAssertTrue(sideBySide.waitForNonExistence(timeout: 10))
        XCTAssertTrue(waitForValue(layouts) { $0 == "on" })
    }

    private struct SecondPane {
        var width: Double
        var height: Double
        var zoom: Double
        var sectionY: Double
    }

    /// The second pane of the preview value.
    private func secondPane(_ value: String) -> SecondPane? {
        guard let part = value.split(separator: "|").first(where: { $0.hasPrefix("front:") }) else { return nil }
        let numbers = part.dropFirst("front:".count).split(separator: ",").compactMap { Double($0) }
        guard numbers.count == 7 else { return nil }
        return SecondPane(width: numbers[2], height: numbers[3], zoom: numbers[4], sectionY: numbers[6])
    }

    func testTheHandleResizesTheSmallPicture() {
        let app = launch()
        let preview = app.otherElements["capture.preview"]
        XCTAssertTrue(waitForValue(preview) { $0.hasPrefix("pip|back") })
        XCTAssertTrue(waitForLabel(app.staticTexts["capture.badge"]) { $0.contains("1080p") })
        let before = secondPane(preview.value as? String ?? "")
        let handle = app.descendants(matching: .any)["capture.pipHandle"].firstMatch
        XCTAssertTrue(handle.waitForExistence(timeout: 20))
        let start = handle.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        start.press(
            forDuration: 0.2,
            thenDragTo: start.withOffset(CGVector(dx: -60, dy: -60)),
            withVelocity: .slow,
            thenHoldForDuration: 0.1
        )
        XCTAssertTrue(waitForValue(preview) { value in
            guard let pane = self.secondPane(value), let before else { return false }
            return pane.width > before.width + 0.05
        })
    }

    func testTheZoomPillZoomsAndARecordingKeepsItsLens() {
        let app = launch(["-resolution", "hd720"])
        let zoom = app.descendants(matching: .any)["capture.zoom"]
        XCTAssertTrue(waitForValue(zoom) { $0 == "1x" })
        app.buttons["capture.zoom.2"].tap()
        XCTAssertTrue(waitForValue(zoom) { $0 == "2x" })
        app.buttons["capture.zoom.0.5"].tap()
        XCTAssertTrue(waitForValue(zoom) { $0 == "0.5x" })

        let shutter = app.buttons["capture.shutter"]
        shutter.tap()
        XCTAssertTrue(waitForValue(shutter) { $0 == "recording" })
        // Only what the ultra-wide lens of the recording can do is left.
        XCTAssertTrue(app.buttons["capture.zoom.0.5"].exists)
        XCTAssertFalse(app.buttons["capture.zoom.1"].exists)
        XCTAssertFalse(app.buttons["capture.zoom.5"].exists)
        XCTAssertEqual(zoom.value as? String, "0.5x")

        shutter.tap()
        XCTAssertTrue(waitForValue(shutter) { $0 == "idle" })
        XCTAssertTrue(app.buttons["capture.zoom.5"].waitForExistence(timeout: 10))
    }

    func testARecordingReachesEveryLensOfAVirtualCamera() {
        let app = launch(["-resolution", "hd720", "-virtual"])
        let zoom = app.descendants(matching: .any)["capture.zoom"]
        XCTAssertTrue(waitForValue(zoom) { $0 == "1x" })
        let shutter = app.buttons["capture.shutter"]
        shutter.tap()
        XCTAssertTrue(waitForValue(shutter) { $0 == "recording" })
        XCTAssertTrue(app.buttons["capture.zoom.0.5"].exists)
        XCTAssertFalse(app.buttons["capture.zoom.5"].exists)
        app.buttons["capture.zoom.0.5"].tap()
        XCTAssertTrue(waitForValue(zoom) { $0 == "0.5x" })
        app.buttons["capture.zoom.2"].tap()
        XCTAssertTrue(waitForValue(zoom) { $0 == "2x" })

        shutter.tap()
        XCTAssertTrue(waitForValue(shutter) { $0 == "idle" })
        XCTAssertTrue(app.buttons["capture.zoom.5"].waitForExistence(timeout: 10))
    }

    func testARecordingOffersTheLongLensDigitallyWhenTheSettingsSaySo() {
        let app = launch(["-resolution", "hd720", "-virtual"])
        let zoom = app.descendants(matching: .any)["capture.zoom"]
        XCTAssertTrue(waitForValue(zoom) { $0 == "1x" })
        app.buttons["capture.settings"].tap()
        let toggle = app.switches["settings.digitalZoom"].firstMatch
        scroll(to: toggle, in: app)
        toggle.tap()
        app.buttons["settings.done"].tap()

        let shutter = app.buttons["capture.shutter"]
        XCTAssertTrue(waitForValue(shutter) { _ in shutter.isEnabled && shutter.isHittable })
        shutter.tap()
        XCTAssertTrue(waitForValue(shutter) { $0 == "recording" })
        XCTAssertTrue(app.buttons["capture.zoom.0.5"].exists)
        app.buttons["capture.zoom.5"].tap()
        XCTAssertTrue(waitForValue(zoom) { $0 == "5x" })

        shutter.tap()
        XCTAssertTrue(waitForValue(shutter) { $0 == "idle" })
    }

    func testAPinchOnTheLargePictureZoomsItsCameraAndCropsNothing() {
        let app = launch()
        let preview = app.otherElements["capture.preview"]
        let zoom = app.descendants(matching: .any)["capture.zoom"]
        XCTAssertTrue(waitForValue(zoom) { $0 == "1x" })
        preview.pinch(withScale: 2, velocity: 1)
        XCTAssertTrue(waitForValue(zoom) { $0 != "1x" })
        XCTAssertTrue(waitForValue(preview) { $0.contains("back:0.000,0.000,1.000,1.000,1.00") })
    }

    func testOneCameraShownTwiceZoomsByCroppingTheLargePicture() {
        let app = launch(["-second", "same"])
        let preview = app.otherElements["capture.preview"]
        let zoom = app.descendants(matching: .any)["capture.zoom"]
        XCTAssertTrue(waitForValue(zoom) { $0 == "1x" })
        XCTAssertFalse(app.buttons["capture.zoom.0.5"].exists)
        app.buttons["capture.zoom.2"].tap()
        XCTAssertTrue(waitForValue(zoom) { $0 == "2x" })
        XCTAssertTrue(waitForValue(preview) { $0.contains("back:0.000,0.000,1.000,1.000,2.00") })
    }

    func testTheSameCameraShownTwiceCanHaveAHorizontalPiP() {
        let app = launch(["-second", "same", "-resolution", "hd720"])
        let preview = app.otherElements["capture.preview"]
        XCTAssertTrue(waitForValue(preview) { $0.hasPrefix("pip|back") && $0.split(separator: "|").count == 4 })
        let before = secondPane(preview.value as? String ?? "")
        XCTAssertEqual(before?.zoom, 1)
        XCTAssertEqual(before?.width ?? 0, before?.height ?? 1, accuracy: 0.001)

        let layoutButton = app.buttons["capture.layoutButton"]
        XCTAssertTrue(layoutButton.waitForExistence(timeout: 20))
        layoutButton.tap()
        let horizontal = app.buttons["Picture in picture, horizontal"].firstMatch
        XCTAssertTrue(horizontal.waitForExistence(timeout: 10))
        horizontal.tap()
        XCTAssertTrue(waitForValue(preview) { value in
            guard let pane = self.secondPane(value) else { return false }
            return pane.width > pane.height * 2 && pane.zoom == 1
        })
    }

    func testAWidePictureGrowsToTheFullWidthAndShowsAChosenSection() {
        let app = launch(["-second", "same", "-resolution", "hd720"])
        let preview = app.otherElements["capture.preview"]
        XCTAssertTrue(waitForValue(preview) { $0.hasPrefix("pip|back") && $0.split(separator: "|").count == 4 })
        let layoutButton = app.buttons["capture.layoutButton"]
        XCTAssertTrue(layoutButton.waitForExistence(timeout: 20))
        layoutButton.tap()
        let horizontal = app.buttons["Picture in picture, horizontal"].firstMatch
        XCTAssertTrue(horizontal.waitForExistence(timeout: 10))
        horizontal.tap()
        XCTAssertTrue(waitForValue(preview) { (self.secondPane($0)?.width ?? 0) > 0.5 })

        let handle = app.descendants(matching: .any)["capture.pipHandle"].firstMatch
        XCTAssertTrue(handle.waitForExistence(timeout: 20))
        let start = handle.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        start.press(
            forDuration: 0.2,
            thenDragTo: start.withOffset(CGVector(dx: -158, dy: -100)),
            withVelocity: .slow,
            thenHoldForDuration: 0.1
        )
        XCTAssertTrue(waitForValue(preview) { (self.secondPane($0)?.width ?? 0) > 0.999 })

        preview.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7)).tap()
        let top = app.buttons["capture.section.start"]
        XCTAssertTrue(top.waitForExistence(timeout: 10))
        top.tap()
        XCTAssertTrue(waitForValue(preview) { (self.secondPane($0)?.sectionY ?? 1) < 0.25 })
        app.buttons["capture.section.end"].tap()
        XCTAssertTrue(waitForValue(preview) { (self.secondPane($0)?.sectionY ?? 0) > 0.75 })
        app.buttons["capture.section.done"].tap()
        XCTAssertTrue(waitForValue(preview) { _ in !top.exists })
    }

    func testATapFocusesAndADragChangesTheBrightnessThere() {
        let app = launch()
        let preview = app.otherElements["capture.preview"]
        XCTAssertTrue(waitForValue(preview) { $0.hasPrefix("pip|back") })
        XCTAssertTrue(waitForLabel(app.staticTexts["capture.badge"]) { $0.contains("1080p") })
        let layout = preview.value as? String
        let reticle = app.descendants(matching: .any)["capture.focus"].firstMatch
        XCTAssertFalse(reticle.exists)
        let place = preview.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.45))
        place.tap()
        XCTAssertTrue(waitForValue(reticle) { $0 == "0.0" })
        place.press(
            forDuration: 0.1,
            thenDragTo: preview.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.3)),
            withVelocity: .slow,
            thenHoldForDuration: 0.1
        )
        XCTAssertTrue(waitForValue(reticle) { $0.hasPrefix("+") })
        XCTAssertEqual(preview.value as? String, layout)
        // The dial is another value.
        XCTAssertEqual(app.buttons["capture.exposure"].value as? String, "0.0")
    }

    func testHoldingLocksFocusAndExposureUntilTheLabelIsTapped() {
        let app = launch()
        let preview = app.otherElements["capture.preview"]
        XCTAssertTrue(waitForValue(preview) { $0.hasPrefix("pip|back") })
        XCTAssertTrue(waitForLabel(app.staticTexts["capture.badge"]) { $0.contains("1080p") })
        let layout = preview.value as? String
        let locked = app.buttons["capture.exposure.locked"]
        let reticle = app.descendants(matching: .any)["capture.focus"].firstMatch
        XCTAssertFalse(locked.exists)
        preview.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.45)).press(forDuration: 1.0)
        XCTAssertTrue(locked.waitForExistence(timeout: 10))
        XCTAssertTrue(waitForValue(reticle) { $0 == "0.0" })
        // Holding once opened the layouts.
        XCTAssertFalse(app.buttons["Side by side"].exists)
        XCTAssertEqual(preview.value as? String, layout)
        locked.tap()
        XCTAssertTrue(locked.waitForNonExistence(timeout: 10))
        XCTAssertFalse(reticle.exists)
    }

    func testTheDialSetsTheExposureWithTheShutterInReach() {
        let app = launch()
        let button = app.buttons["capture.exposure"]
        XCTAssertTrue(waitForValue(button) { $0 == "0.0" && button.isEnabled })
        button.tap()
        let dial = app.descendants(matching: .any)["capture.exposure.dial"].firstMatch
        XCTAssertTrue(dial.waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["capture.shutter"].isHittable)
        dial.swipeLeft()
        XCTAssertTrue(waitForValue(dial) { $0.hasPrefix("+") })
        let value = dial.value as? String
        app.buttons["capture.exposure.close"].tap()
        XCTAssertTrue(waitForValue(button) { $0 == value && button.isHittable && button.yellowShare > 0.01 })
        XCTAssertFalse(dial.exists)
    }

    func testIdleCamerasPauseAndATapWakesThem() {
        let app = launch(["-sleepDelay", "6"])
        let shutter = app.buttons["capture.shutter"]
        XCTAssertTrue(waitForLabel(app.staticTexts["capture.badge"]) { $0.contains("1080p") })
        let cover = app.descendants(matching: .any)["capture.sleep"].firstMatch
        XCTAssertTrue(cover.waitForExistence(timeout: 20))
        cover.tap()
        XCTAssertTrue(waitForValue(shutter) { _ in !cover.exists })
        XCTAssertTrue(waitForLabel(app.staticTexts["capture.badge"]) { $0.contains("1080p") })
    }

    func testSettingsAndLibraryOpen() {
        let app = launch()
        XCTAssertTrue(app.buttons["capture.settings"].waitForExistence(timeout: 20))
        app.buttons["capture.settings"].tap()
        XCTAssertTrue(app.buttons["settings.done"].waitForExistence(timeout: 10))
        app.buttons["settings.done"].tap()
        app.buttons["capture.library"].tap()
        XCTAssertTrue(app.buttons["library.done"].waitForExistence(timeout: 10))
        // The cameras pause behind the library and come back with the camera screen.
        app.buttons["library.done"].tap()
        let shutter = app.buttons["capture.shutter"]
        XCTAssertTrue(waitForValue(shutter) { _ in shutter.isHittable && shutter.isEnabled })
        shutter.tap()
        XCTAssertTrue(waitForValue(shutter) { $0 == "recording" })
    }

    func testAStabilizedRecordingIsSaved() {
        let app = launch(["-resolution", "hd720"])
        XCTAssertTrue(waitForLabel(app.staticTexts["capture.badge"]) { $0.contains("720p") })
        app.buttons["capture.settings"].tap()
        XCTAssertTrue(app.buttons["settings.done"].waitForExistence(timeout: 10))
        let toggle = app.switches["settings.stabilization"].firstMatch
        scroll(to: toggle, in: app)
        XCTAssertTrue(waitForValue(toggle) { $0 == "0" })
        toggle.tap()
        XCTAssertTrue(waitForValue(toggle) { $0 == "1" })
        app.buttons["settings.done"].tap()

        let shutter = app.buttons["capture.shutter"]
        XCTAssertTrue(waitForValue(shutter) { _ in shutter.isHittable && shutter.isEnabled })
        shutter.tap()
        XCTAssertTrue(waitForValue(shutter) { $0 == "recording" })
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        shutter.tap()
        XCTAssertTrue(waitForValue(shutter) { $0 == "idle" })
        let notice = app.descendants(matching: .any)["capture.notice"].firstMatch
        XCTAssertTrue(waitForLabel(notice) { $0.contains("Saved") })
    }

    private func locationSwitch(in app: XCUIApplication) -> XCUIElement {
        app.buttons["capture.settings"].tap()
        XCTAssertTrue(app.buttons["settings.done"].waitForExistence(timeout: 10))
        let toggle = app.switches["settings.location"].firstMatch
        scroll(to: toggle, in: app)
        XCTAssertTrue(waitForValue(toggle) { $0 == "0" })
        return toggle
    }

    func testSavingTheLocationStaysSwitchedOn() {
        let app = launch()
        XCTAssertTrue(waitForLabel(app.staticTexts["capture.badge"]) { $0.contains("1080p") })
        let toggle = locationSwitch(in: app)
        toggle.tap()
        XCTAssertTrue(waitForValue(toggle) { $0 == "1" })
        app.buttons["settings.done"].tap()

        let photo = app.buttons["capture.photo"]
        XCTAssertTrue(waitForValue(app.buttons["capture.shutter"]) { _ in photo.isHittable && photo.isEnabled })
        photo.tap()
        let notice = app.descendants(matching: .any)["capture.notice"].firstMatch
        XCTAssertTrue(waitForLabel(notice, timeout: 30) { $0.contains("Photo saved") })
    }

    func testARefusedLocationSwitchesTheSettingBackOff() {
        let app = launch(["-location", "denied"])
        XCTAssertTrue(waitForLabel(app.staticTexts["capture.badge"]) { $0.contains("1080p") })
        let toggle = locationSwitch(in: app)
        toggle.tap()
        let alert = app.alerts.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 10))
        XCTAssertTrue(alert.buttons["Open Settings"].exists)
        alert.buttons["Cancel"].tap()
        XCTAssertTrue(waitForValue(toggle) { $0 == "0" })
    }

    func testTheQualitySliderMovesInSteps() {
        let app = launch()
        XCTAssertTrue(waitForLabel(app.staticTexts["capture.badge"]) { $0.contains("1080p") })
        app.buttons["capture.settings"].tap()
        let slider = app.sliders["settings.videoQuality"].firstMatch
        scroll(to: slider, in: app)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH '6 Mbit/s'")).firstMatch.exists)
        slider.adjust(toNormalizedSliderPosition: 1)
        let highest = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH '12 Mbit/s'")).firstMatch
        XCTAssertTrue(highest.waitForExistence(timeout: 10))
    }

    func testTwoFileRecordingIsEditedAndExported() {
        let app = launch(["-saveMode", "twoFiles"])
        let shutter = app.buttons["capture.shutter"]
        XCTAssertTrue(waitForLabel(app.staticTexts["capture.badge"]) { $0.contains("1080p") })
        shutter.tap()
        XCTAssertTrue(waitForValue(shutter) { $0 == "recording" })
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        shutter.tap()
        XCTAssertTrue(waitForValue(shutter) { $0 == "idle" })

        app.buttons["capture.library"].tap()
        let row = app.cells.matching(NSPredicate(format: "identifier BEGINSWITH 'library.row.REC'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.tap()
        // A tap opens the editor, not a menu.
        let canvas = app.descendants(matching: .any)["editor.canvas"].firstMatch
        XCTAssertTrue(canvas.waitForExistence(timeout: 10))
        XCTAssertTrue(waitForValue(canvas) { $0.hasPrefix("pip,back") })
        canvas.doubleTap()
        XCTAssertTrue(waitForValue(canvas) { $0.hasPrefix("pip,front") })
        let play = app.buttons["editor.play"]
        play.tap()
        XCTAssertTrue(waitForValue(play) { $0 == "playing" || $0 == "paused" })

        let export = app.buttons["editor.export"]
        XCTAssertTrue(export.waitForExistence(timeout: 10))
        let height = canvas.frame.height
        export.tap()
        XCTAssertTrue(waitForLabel(app.staticTexts["editor.status"], timeout: 60) { $0 == "Exported" })
        XCTAssertTrue(app.buttons["editor.share"].isHittable)
        // Exporting takes no room from the picture.
        XCTAssertEqual(canvas.frame.height, height, accuracy: 2)
    }

    func testFrontAndBackSoundIsSwitchedOnInTheSettings() {
        // The argument gives the simulator a microphone and leaves the sound as it comes.
        let app = launch(["-resolution", "hd720", "-saveMode", "twoFiles", "-sound", "everything"])
        let shutter = app.buttons["capture.shutter"]
        XCTAssertTrue(waitForValue(shutter) { _ in shutter.isEnabled })
        app.buttons["capture.settings"].tap()
        let microphone = app.buttons["settings.sound.menu"].firstMatch
        scroll(to: microphone, in: app)
        XCTAssertTrue(waitForValue(microphone) { $0 == "Everything around" })
        microphone.tap()
        app.buttons["Front and back"].firstMatch.tap()
        XCTAssertTrue(waitForValue(microphone) { $0 == "Front and back" })
        app.buttons["settings.done"].tap()

        XCTAssertTrue(waitForValue(shutter) { _ in shutter.isHittable && shutter.isEnabled })
        shutter.tap()
        XCTAssertTrue(waitForValue(shutter) { $0 == "recording" })
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        shutter.tap()
        XCTAssertTrue(waitForValue(shutter) { $0 == "idle" })

        app.buttons["capture.library"].tap()
        let row = app.cells.matching(NSPredicate(format: "identifier BEGINSWITH 'library.row.REC'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.tap()
        // The editor offers the tool only for a recording with front and back sound.
        XCTAssertTrue(app.buttons["editor.sound"].waitForExistence(timeout: 10))
    }

    func testTheEditorKeepsTheChosenSound() {
        let app = launch(["-saveMode", "twoFiles", "-sound", "frontAndBack"])
        let shutter = app.buttons["capture.shutter"]
        XCTAssertTrue(waitForLabel(app.staticTexts["capture.badge"]) { $0.contains("1080p") })
        shutter.tap()
        XCTAssertTrue(waitForValue(shutter) { $0 == "recording" })
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        shutter.tap()
        XCTAssertTrue(waitForValue(shutter) { $0 == "idle" })

        app.buttons["capture.library"].tap()
        let row = app.cells.matching(NSPredicate(format: "identifier BEGINSWITH 'library.row.REC'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.tap()
        let sound = app.buttons["editor.sound"]
        XCTAssertTrue(sound.waitForExistence(timeout: 10))
        XCTAssertTrue(waitForValue(sound) { $0 == "Follows the large picture" })
        sound.tap()
        let front = app.buttons["editor.sound.front"]
        XCTAssertTrue(front.waitForExistence(timeout: 10))
        front.tap()
        XCTAssertTrue(waitForValue(sound) { $0 == "Front" })

        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.tap()
        XCTAssertTrue(waitForValue(sound) { $0 == "Front" })
        app.buttons["editor.export"].tap()
        XCTAssertTrue(waitForLabel(app.staticTexts["editor.status"], timeout: 60) { $0 == "Exported" })
    }

    /// Records two files until the timer shows `length` and opens them in the editor.
    private func recordAndEdit(_ app: XCUIApplication, length: String) {
        let shutter = app.buttons["capture.shutter"]
        XCTAssertTrue(waitForLabel(app.staticTexts["capture.badge"]) { $0.contains("720p") })
        shutter.tap()
        XCTAssertTrue(waitForValue(shutter) { $0 == "recording" })
        let timer = app.descendants(matching: .any)["capture.timer"].firstMatch
        XCTAssertTrue(waitForValue(timer, timeout: 60) { $0 >= length })
        shutter.tap()
        XCTAssertTrue(waitForValue(shutter) { $0 == "idle" })

        app.buttons["capture.library"].tap()
        openRecording(app)
    }

    private func openRecording(_ app: XCUIApplication) {
        let row = app.cells.matching(NSPredicate(format: "identifier BEGINSWITH 'library.row.REC'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 20))
        row.tap()
        XCTAssertTrue(app.descendants(matching: .any)["editor.canvas"].firstMatch.waitForExistence(timeout: 10))
        // Loading the video redraws the tools and clears the status line: wait until its length shows.
        XCTAssertTrue(waitForLabel(app.staticTexts["editor.time"]) { $0.contains("/") && !$0.hasSuffix("/ 0:00") })
    }

    func testAutomaticCutsFollowWhoeverSpeaks() {
        // The synthetic speakers take turns of two seconds, with 1.6 s of talking: too short for calm cuts.
        let app = launch(["-saveMode", "twoFiles", "-sound", "frontAndBack", "-voices", "-resolution", "hd720"])
        recordAndEdit(app, length: "00:09")
        let canvas = app.descendants(matching: .any)["editor.canvas"].firstMatch
        let status = app.staticTexts["editor.status"]
        let autoCut = app.buttons["editor.autoCut"]
        XCTAssertTrue(waitForValue(canvas) { $0.hasPrefix("pip,") && $0.hasSuffix(",1") })
        func choose(_ item: String) {
            XCTAssertTrue(waitForValue(canvas) { _ in autoCut.isEnabled })
            autoCut.tap()
            let button = app.buttons["editor.autoCut.\(item)"]
            XCTAssertTrue(button.waitForExistence(timeout: 10))
            button.tap()
        }
        func cut(_ pace: String, _ name: String) {
            choose(pace)
            XCTAssertTrue(waitForValue(autoCut, timeout: 60) { $0 == name })
            XCTAssertTrue(waitForValue(canvas) { !$0.hasSuffix(",1") })
        }
        func swapByHand() {
            let swapped = (canvas.value as? String)?.contains(",front,") == true ? ",back," : ",front,"
            canvas.doubleTap()
            XCTAssertTrue(waitForValue(canvas) { $0.contains(swapped) })
        }
        func confirm(_ title: String) {
            let button = app.alerts.buttons[title]
            XCTAssertTrue(button.waitForExistence(timeout: 10))
            button.tap()
        }

        choose("calm")
        XCTAssertTrue(waitForLabel(status, timeout: 60) { $0 == "No clear change of speaker in the sound." })
        XCTAssertTrue(waitForValue(canvas) { $0.hasSuffix(",1") })

        cut("lively", "Lively")
        XCTAssertTrue(waitForLabel(status) { $0.contains("cut") })

        // "Everywhere" places the small picture for the whole video: who is large when stays.
        app.buttons["editor.everywhere"].tap()
        XCTAssertTrue(waitForValue(canvas) { !$0.hasSuffix(",1") })
        XCTAssertTrue(waitForValue(autoCut) { $0 == "Lively" })

        app.navigationBars.buttons.element(boundBy: 0).tap()
        openRecording(app)
        XCTAssertTrue(waitForValue(autoCut) { $0 == "Lively" })
        XCTAssertTrue(waitForValue(canvas) { !$0.hasSuffix(",1") })

        // A swap made by hand is not thrown away without asking.
        swapByHand()
        choose("remove")
        confirm("Remove")
        XCTAssertTrue(waitForValue(canvas) { $0 == "pip,back,1" })

        cut("lively", "Lively")
        swapByHand()
        choose("normal")
        confirm("Replace")
        XCTAssertTrue(waitForValue(autoCut, timeout: 60) { $0 == "Normal" })

        app.buttons["editor.reset"].tap()
        let original = app.buttons["editor.reset.confirm"]
        XCTAssertTrue(original.waitForExistence(timeout: 10))
        original.tap()
        XCTAssertTrue(waitForValue(canvas) { $0 == "pip,back,1" })
        autoCut.tap()
        XCTAssertTrue(app.buttons["editor.autoCut.lively"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["editor.autoCut.remove"].exists)
    }

    func testCutsAreMadeWhileAFaceIsSearched() throws {
        // The face search waits while this file is there. The simulator lets the app read it where the test wrote it.
        let gate = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data().write(to: gate)
        defer { try? FileManager.default.removeItem(at: gate) }
        let app = launch([
            "-saveMode", "twoFiles", "-sound", "frontAndBack", "-voices", "-holdFaces", gate.path,
            "-resolution", "hd720",
        ])
        recordAndEdit(app, length: "00:05")
        let canvas = app.descendants(matching: .any)["editor.canvas"].firstMatch
        let status = app.staticTexts["editor.status"]
        let export = app.buttons["editor.export"]
        canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.81, dy: 0.83)).tap()
        let follow = app.buttons["capture.section.face"]
        XCTAssertTrue(follow.waitForExistence(timeout: 10))
        follow.tap()
        app.buttons["capture.section.done"].tap()
        XCTAssertTrue(waitForValue(canvas) { $0.hasSuffix(",analysing") })
        XCTAssertFalse(export.isEnabled)

        app.buttons["editor.autoCut"].tap()
        let lively = app.buttons["editor.autoCut.lively"]
        XCTAssertTrue(lively.waitForExistence(timeout: 10))
        lively.tap()
        // The number of cuts stays readable beside the search that goes on, and the export still waits.
        XCTAssertTrue(waitForLabel(status, timeout: 60) { $0.contains("cut") && $0.contains("Looking for faces") })
        XCTAssertFalse(export.isEnabled)

        // The other camera is looked through as well, then the export is free.
        try FileManager.default.removeItem(at: gate)
        XCTAssertTrue(waitForValue(canvas, timeout: 120) { _ in export.isEnabled })
        XCTAssertTrue(waitForValue(canvas) { $0.hasSuffix(",face,tracked") })
        XCTAssertTrue(waitForLabel(status) { $0.contains("cut") && !$0.contains("Looking") })
        export.tap()
        XCTAssertTrue(waitForLabel(status, timeout: 60) { $0 == "Exported" })
    }

    func testAutomaticCutsSayWhyARecordingCannotHaveThem() {
        let app = launch(["-saveMode", "twoFiles", "-resolution", "hd720"])
        recordAndEdit(app, length: "00:02")
        let autoCut = app.buttons["editor.autoCut"]
        XCTAssertTrue(waitForValue(autoCut) { $0.hasPrefix("Needs front and back sound.") })
        autoCut.tap()
        let lively = app.buttons["editor.autoCut.lively"]
        XCTAssertTrue(lively.waitForExistence(timeout: 10))
        XCTAssertFalse(lively.isEnabled)
    }

    func testTwoFilePhotoIsEditedAndExported() {
        let app = launch(["-saveMode", "twoFiles"])
        XCTAssertTrue(waitForLabel(app.staticTexts["capture.badge"]) { $0.contains("1080p") })
        let photo = app.buttons["capture.photo"]
        XCTAssertTrue(waitForValue(photo) { _ in photo.isEnabled })
        photo.tap()

        app.buttons["capture.library"].tap()
        let row = app.cells.matching(NSPredicate(format: "identifier BEGINSWITH 'library.row.IMG'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 20))
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'library.share.IMG'"))
            .firstMatch.exists)
        row.tap()
        let canvas = app.descendants(matching: .any)["editor.canvas"].firstMatch
        XCTAssertTrue(canvas.waitForExistence(timeout: 10))
        XCTAssertTrue(waitForValue(canvas) { $0.hasPrefix("pip") })
        // A photo has no speakers to cut between.
        XCTAssertFalse(app.buttons["editor.autoCut"].exists)
        app.buttons["editor.layout"].tap()
        let sideBySide = app.buttons["editor.layout.sideBySide"]
        XCTAssertTrue(sideBySide.waitForExistence(timeout: 10))
        sideBySide.tap()
        XCTAssertTrue(waitForValue(canvas) { $0.hasPrefix("sideBySide") })

        app.buttons["editor.export"].tap()
        XCTAssertTrue(waitForLabel(app.staticTexts["editor.status"], timeout: 60) { $0 == "Exported" })
    }
}
