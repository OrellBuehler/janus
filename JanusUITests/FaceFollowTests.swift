import XCTest

/// The synthetic cameras come with one face, a bit left of and above the middle.
@MainActor
final class FaceFollowTests: XCTestCase {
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

    private func wait(timeout: TimeInterval = 20, until condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() {
                return true
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        return false
    }

    private func value(of element: XCUIElement) -> String {
        element.exists ? element.value as? String ?? "" : ""
    }

    /// Zoom and horizontal middle of the section the front camera's pane shows, from the preview value.
    private func section(_ preview: XCUIElement) -> (zoom: Double, x: Double)? {
        let panes = value(of: preview).split(separator: "|")
        guard let part = panes.first(where: { $0.hasPrefix("front:") }) else { return nil }
        let numbers = part.dropFirst("front:".count).split(separator: ",").compactMap { Double($0) }
        guard numbers.count == 7 else { return nil }
        return (numbers[4], numbers[5])
    }

    func testTheSmallPictureFollowsTheFaceUntilItsSectionIsDragged() {
        let app = launch()
        let preview = app.otherElements["capture.preview"]
        let badge = app.staticTexts["capture.badge"]
        XCTAssertTrue(wait { badge.exists && badge.label.contains("1080p") })
        XCTAssertEqual(section(preview)?.zoom, 1)

        preview.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.83)).tap()
        let follow = app.buttons["capture.section.face"]
        XCTAssertTrue(follow.waitForExistence(timeout: 10))
        XCTAssertEqual(follow.value as? String, "Off")
        follow.tap()
        XCTAssertTrue(wait { value(of: follow) == "On" })
        // Zoomed a little, the section has moved to the face on the left.
        XCTAssertTrue(wait {
            guard let shown = section(preview) else { return false }
            return shown.zoom == 1.15 && shown.x < 0.47
        })

        let pip = preview.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.83))
        // The front camera is mirrored: dragging to the right shows more of the file's right side.
        pip.press(
            forDuration: 0.2,
            thenDragTo: preview.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.83)),
            withVelocity: .slow,
            thenHoldForDuration: 0.1
        )
        // Dragged by hand: no longer following, and the zoom stays as it was on the screen.
        XCTAssertTrue(wait { value(of: follow) == "Off" })
        XCTAssertTrue(wait {
            guard let shown = section(preview) else { return false }
            return shown.zoom == 1.15 && shown.x > 0.47
        })
    }

    func testTheEditorLooksForTheFaceAndExportsIt() {
        let app = launch(["-saveMode", "twoFiles", "-resolution", "hd720"])
        let shutter = app.buttons["capture.shutter"]
        let badge = app.staticTexts["capture.badge"]
        XCTAssertTrue(wait { badge.exists && badge.label.contains("720p") })
        shutter.tap()
        XCTAssertTrue(wait { value(of: shutter) == "recording" })
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        shutter.tap()
        XCTAssertTrue(wait { value(of: shutter) == "idle" })

        app.buttons["capture.library"].tap()
        let row = app.cells.matching(NSPredicate(format: "identifier BEGINSWITH 'library.row.REC'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.tap()
        let canvas = app.descendants(matching: .any)["editor.canvas"].firstMatch
        XCTAssertTrue(canvas.waitForExistence(timeout: 10))
        XCTAssertTrue(wait { value(of: canvas).hasPrefix("pip,back") })
        XCTAssertFalse(value(of: canvas).contains("face"))

        canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.81, dy: 0.83)).tap()
        let follow = app.buttons["capture.section.face"]
        XCTAssertTrue(follow.waitForExistence(timeout: 10))
        follow.tap()
        XCTAssertTrue(wait(timeout: 60) {
            let shown = value(of: canvas)
            return shown.contains("face") && !shown.contains("analysing")
        })
        XCTAssertEqual(follow.value as? String, "On")
        // The faces are stored, and no message says that the search failed or found nobody.
        XCTAssertTrue(value(of: canvas).hasSuffix(",face,tracked"), value(of: canvas))
        XCTAssertFalse(app.staticTexts["editor.status"].exists)

        let export = app.buttons["editor.export"]
        XCTAssertTrue(wait { export.isEnabled })
        export.tap()
        let status = app.staticTexts["editor.status"]
        XCTAssertTrue(wait(timeout: 60) { status.exists && status.label == "Exported" })
    }
}
