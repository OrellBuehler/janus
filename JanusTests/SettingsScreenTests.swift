@testable import Janus
import JanusKit
import UIKit
import XCTest

@MainActor
final class SettingsScreenTests: XCTestCase {
    private func makeScreen() throws -> SettingsViewController {
        let queue = DispatchQueue(label: "settings-tests")
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "settings-tests-\(UUID().uuidString)"))
        let engine = try CaptureEngine(
            source: SyntheticFrameSource(queue: queue),
            queue: queue,
            library: Library(root: temporaryDirectory()),
            store: SettingsStore(defaults: defaults)
        )
        let screen = SettingsViewController(engine: engine)
        screen.loadViewIfNeeded()
        return screen
    }

    private func sections(of screen: SettingsViewController) -> [String] {
        let table: UITableView = screen.tableView
        return (0 ..< screen.numberOfSections(in: table)).compactMap {
            screen.tableView(table, titleForHeaderInSection: $0)
        }
    }

    /// The identifiers of all rows; every row has a symbol in front.
    private func rows(of screen: SettingsViewController) throws -> [String] {
        let table: UITableView = screen.tableView
        var identifiers: [String] = []
        for section in 0 ..< screen.numberOfSections(in: table) {
            for row in 0 ..< screen.tableView(table, numberOfRowsInSection: section) {
                let cell = screen.tableView(table, cellForRowAt: IndexPath(row: row, section: section))
                let identifier = try XCTUnwrap(cell.accessibilityIdentifier)
                let content = try XCTUnwrap(cell.contentConfiguration as? UIListContentConfiguration)
                XCTAssertNotNil(content.image, identifier)
                identifiers.append(identifier)
            }
        }
        return identifiers
    }

    func testTheSectionsAndRowsOfTwoPictures() throws {
        let stored = SettingsStore.shared.settings
        defer { SettingsStore.shared.settings = stored }
        SettingsStore.shared.settings = AppSettings()
        let screen = try makeScreen()
        let keys = ["cameras", "video", "photo", "pip", "viewfinder", "saving", "about"]
        XCTAssertEqual(sections(of: screen), keys.map { L10n.tr("settings.section.\($0)") })
        XCTAssertEqual(try rows(of: screen), [
            "settings.mode", "settings.second", "settings.mirror",
            "settings.resolution", "settings.frameRate", "settings.dynamicRange", "settings.videoQuality",
            "settings.photoSize", "settings.photoSaveMode",
            "settings.layout", "settings.pipRoundness", "settings.pipFeather",
            "settings.grid", "settings.level", "settings.volumeButtons", "settings.lowPower",
            "settings.saveMode", "settings.deleteFromPhotos",
            "settings.diagnostics", "settings.version",
        ])
    }

    func testALongWordIsNotBrokenForTheControlBesideIt() {
        let font = UIFont.systemFont(ofSize: 17)
        // The save mode in German on a 390 point screen, beside its longest value and beside a short one.
        XCTAssertFalse(SettingsViewController.hasRoom(for: "Speichermodus", beside: 200, in: 350, font: font))
        XCTAssertTrue(SettingsViewController.hasRoom(for: "Speichermodus", beside: 70, in: 350, font: font))
        // Words that fit one by one wrap between them.
        XCTAssertTrue(SettingsViewController.hasRoom(for: "Auch aus Fotos löschen", beside: 70, in: 350, font: font))
    }

    func testOnePictureHasNoSmallPicture() throws {
        let stored = SettingsStore.shared.settings
        defer { SettingsStore.shared.settings = stored }
        SettingsStore.shared.settings = AppSettings(mode: .single)
        let screen = try makeScreen()
        let keys = ["cameras", "video", "photo", "viewfinder", "saving", "about"]
        XCTAssertEqual(sections(of: screen), keys.map { L10n.tr("settings.section.\($0)") })
        let identifiers = try rows(of: screen)
        XCTAssertTrue(identifiers.contains("settings.camera"))
        XCTAssertFalse(identifiers.contains("settings.layout"))
    }
}
