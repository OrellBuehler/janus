import XCTest

/// Takes the App Store screenshots in English and German, with the photos of `store/demo` as cameras. Only the
/// screenshots workflow runs it: it names the folders through the environment.
@MainActor
final class StoreScreenshots: XCTestCase {
    private var output = ""
    private var demo = ""
    private var language = "en"

    func testStoreScreenshots() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let output = environment["SCREENSHOTS_DIR"], let demo = environment["DEMO_DIR"] else {
            throw XCTSkip("Only the screenshots workflow runs this.")
        }
        continueAfterFailure = false
        self.output = output
        self.demo = demo
        let edited = fillLibrary()
        for language in ["en", "de"] {
            self.language = language
            try shootLibraryAndEditor(edited)
            try shootCameras()
            try shootSettings()
        }
        // Last, because a recording that is cut off stays in the library.
        for language in ["en", "de"] {
            self.language = language
            try shootRecording()
        }
    }

    // MARK: Library

    /// A few takes to show, the oldest first. Returns the name of the one for the editor.
    private func fillLibrary() -> String {
        takePhoto("snow", ["-layout", "pip"], keepsLibrary: false)
        takePhoto("road", ["-layout", "topBottom"])
        record("shore", ["-layout", "sideBySide"], swaps: 0)
        takePhoto("shore", ["-layout", "pip", "-saveMode", "twoFiles"])
        record("lake", ["-layout", "pip", "-saveMode", "twoFiles"], swaps: 2)
        takePhoto("road", ["-layout", "pip"])
        return "REC_0005"
    }

    private func takePhoto(_ scene: String, _ options: [String], keepsLibrary: Bool = true) {
        let app = launch(scene, options + ["-resolution", "hd1080"], keepsLibrary: keepsLibrary)
        app.buttons["capture.photo"].tap()
        waitUntilSaved(app)
    }

    private func record(_ scene: String, _ options: [String], swaps: Int) {
        let app = launch(scene, options + ["-resolution", "hd1080"])
        let shutter = app.buttons["capture.shutter"]
        shutter.tap()
        XCTAssertTrue(waitFor(shutter) { $0.value as? String == "recording" })
        pause(3)
        for _ in 0 ..< swaps {
            app.buttons["capture.swap"].tap()
            pause(3)
        }
        shutter.tap()
        waitUntilSaved(app)
    }

    /// The simulator's encoder is sometimes very slow.
    private func waitUntilSaved(_ app: XCUIApplication) {
        let notice = app.descendants(matching: .any)["capture.notice"].firstMatch
        XCTAssertTrue(waitFor(notice, timeout: 300) { $0.label.lowercased().contains("saved") })
    }

    // MARK: Screens

    private func shootLibraryAndEditor(_ edited: String) throws {
        let app = launch("lake")
        app.buttons["capture.library"].tap()
        let row = app.cells["library.row.\(edited)"]
        XCTAssertTrue(row.waitForExistence(timeout: 20))
        pause(5)
        try shoot("06-library")
        row.tap()
        let canvas = app.descendants(matching: .any)["editor.canvas"].firstMatch
        XCTAssertTrue(canvas.waitForExistence(timeout: 20))
        pause(3)
        app.sliders["editor.scrubber"].adjust(toNormalizedSliderPosition: 0.5)
        pause(3)
        try shoot("05-editor")
    }

    private func shootCameras() throws {
        _ = launch("lake", ["-layout", "pip"])
        try shoot("01-picture-in-picture")
        _ = launch("shore", ["-layout", "sideBySide"])
        try shoot("02-side-by-side")

        let app = launch("snow", ["-layout", "pip"])
        let preview = app.otherElements["capture.preview"]
        let place = preview.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.42))
        place.press(forDuration: 1)
        XCTAssertTrue(app.buttons["capture.exposure.locked"].waitForExistence(timeout: 10))
        place.press(
            forDuration: 0.1,
            thenDragTo: preview.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.46)),
            withVelocity: .slow,
            thenHoldForDuration: 0.1
        )
        try shoot("04-exposure-lock")
    }

    private func shootSettings() throws {
        let app = launch("lake")
        app.buttons["capture.settings"].tap()
        XCTAssertTrue(app.buttons["settings.done"].waitForExistence(timeout: 20))
        try shoot("07-settings")
    }

    private func shootRecording() throws {
        let app = launch("road", ["-layout", "topBottom", "-resolution", "hd1080"])
        let shutter = app.buttons["capture.shutter"]
        shutter.tap()
        XCTAssertTrue(waitFor(shutter) { $0.value as? String == "recording" })
        pause(10)
        try shoot("03-recording")
        app.terminate()
    }

    // MARK: Helpers

    private func launch(_ scene: String, _ options: [String] = [], keepsLibrary: Bool = true) -> XCUIApplication {
        let app = XCUIApplication()
        let locale = language == "de" ? "de_CH" : "en_US"
        app.launchArguments = [
            "-uitest",
            "-demo", "\(demo)/\(scene)",
            "-AppleLanguages", "(\(language))",
            "-AppleLocale", locale,
        ] + options
        if keepsLibrary {
            app.launchArguments.append("-keepLibrary")
        }
        app.launch()
        let badge = app.staticTexts["capture.badge"]
        XCTAssertTrue(waitFor(badge, timeout: 60) { $0.label.contains("SDR") })
        let shutter = app.buttons["capture.shutter"]
        XCTAssertTrue(waitFor(shutter) { $0.isEnabled })
        return app
    }

    private func shoot(_ name: String) throws {
        pause(2)
        let folder = URL(fileURLWithPath: output).appendingPathComponent(language)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let picture = XCUIScreen.main.screenshot().pngRepresentation
        try picture.write(to: folder.appendingPathComponent("\(name).png"))
    }

    private func waitFor(
        _ element: XCUIElement,
        timeout: TimeInterval = 20,
        _ condition: (XCUIElement) -> Bool
    ) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if element.exists, condition(element) {
                return true
            }
            pause(0.2)
        }
        return false
    }

    private func pause(_ seconds: TimeInterval) {
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }
}
