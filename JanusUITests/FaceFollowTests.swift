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

    /// Zoom and horizontal middle of the section a camera's pane shows, from the preview value.
    private func section(_ preview: XCUIElement, of camera: String = "front") -> (zoom: Double, x: Double)? {
        let panes = value(of: preview).split(separator: "|")
        guard let part = panes.first(where: { $0.hasPrefix(camera + ":") }) else { return nil }
        let numbers = part.dropFirst(camera.count + 1).split(separator: ",").compactMap { Double($0) }
        guard numbers.count == 7 else { return nil }
        return (numbers[4], numbers[5])
    }

    /// Zoomed a little, with the section moved to the face on the left.
    private func isOnTheFace(_ preview: XCUIElement, of camera: String) -> Bool {
        guard let shown = section(preview, of: camera) else { return false }
        return shown.zoom == 1.15 && shown.x < 0.47
    }

    func testZoomingAndSwappingLeaveTheSmallPictureFollowing() {
        let app = launch()
        let preview = app.otherElements["capture.preview"]
        let badge = app.staticTexts["capture.badge"]
        XCTAssertTrue(wait { badge.exists && badge.label.contains("1080p") })

        preview.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.83)).tap()
        let follow = app.buttons["capture.section.face"]
        XCTAssertTrue(follow.waitForExistence(timeout: 10))
        follow.tap()
        XCTAssertTrue(wait { value(of: follow) == "On" })
        app.buttons["capture.section.done"].tap()

        app.buttons["capture.zoom.2"].tap()
        let zoom = app.descendants(matching: .any)["capture.zoom"]
        XCTAssertTrue(wait { value(of: zoom) == "2x" })
        XCTAssertTrue(wait { isOnTheFace(preview, of: "front") })

        let large = preview.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.3))
        large.doubleTap()
        XCTAssertTrue(wait { isOnTheFace(preview, of: "back") })
        XCTAssertEqual(section(preview, of: "front")?.zoom, 1)
        large.doubleTap()
        XCTAssertTrue(wait { isOnTheFace(preview, of: "front") })
        XCTAssertTrue(wait { value(of: zoom) == "2x" })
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
        XCTAssertLessThan(follow.yellowShare, 0.01)
        follow.tap()
        XCTAssertTrue(wait { value(of: follow) == "On" && follow.yellowShare > 0.01 })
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
        XCTAssertTrue(wait { value(of: follow) == "Off" && follow.yellowShare < 0.01 })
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
        // The faces are stored once the file is looked through, which starts only when its length is known.
        XCTAssertTrue(wait(timeout: 60) { value(of: canvas).hasSuffix(",face,tracked") }, value(of: canvas))
        XCTAssertEqual(follow.value as? String, "On")
        // No message says that the search failed or found nobody.
        XCTAssertFalse(app.staticTexts["editor.status"].exists)

        let export = app.buttons["editor.export"]
        XCTAssertTrue(wait { export.isEnabled })
        export.tap()
        let status = app.staticTexts["editor.status"]
        XCTAssertTrue(wait(timeout: 60) { status.exists && status.label == "Exported" })
    }
}
