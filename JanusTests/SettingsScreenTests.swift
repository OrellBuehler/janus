@testable import Janus
import JanusKit
import UIKit
import XCTest

@MainActor
final class SettingsScreenTests: XCTestCase {
    private func makeScreen(location: LocationProvider? = nil) throws -> SettingsViewController {
        let queue = DispatchQueue(label: "settings-tests")
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "settings-tests-\(UUID().uuidString)"))
        let engine = try CaptureEngine(
            source: SyntheticFrameSource(queue: queue),
            queue: queue,
            library: Library(root: temporaryDirectory()),
            store: SettingsStore(defaults: defaults),
            location: location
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
        let keys = ["cameras", "video", "sound", "photo", "pip", "viewfinder", "saving", "about"]
        XCTAssertEqual(sections(of: screen), keys.map { L10n.tr("settings.section.\($0)") })
        XCTAssertEqual(try rows(of: screen), [
            "settings.mode", "settings.second", "settings.mirror",
            "settings.resolution", "settings.frameRate", "settings.dynamicRange", "settings.videoQuality",
            "settings.stabilization",
            "settings.sound",
            "settings.photoSize", "settings.photoSaveMode",
            "settings.layout", "settings.followFace", "settings.pipRoundness", "settings.pipFeather",
            "settings.grid", "settings.level", "settings.volumeButtons", "settings.lowPower",
            "settings.saveMode", "settings.deleteFromPhotos", "settings.location",
            "settings.diagnostics", "settings.version",
        ])
    }

    private func locationSwitch(of screen: SettingsViewController) throws -> UISwitch {
        let table: UITableView = screen.tableView
        let cells = (0 ..< screen.numberOfSections(in: table)).flatMap { section in
            (0 ..< screen.tableView(table, numberOfRowsInSection: section)).map { row in
                screen.tableView(table, cellForRowAt: IndexPath(row: row, section: section))
            }
        }
        let cell = try XCTUnwrap(cells.first { $0.accessibilityIdentifier == "settings.location" })
        return try XCTUnwrap(cell.accessoryView as? UISwitch)
    }

    func testTheLocationSwitchIsOffWithoutPermission() throws {
        let stored = SettingsStore.shared.settings
        defer { SettingsStore.shared.settings = stored }
        SettingsStore.shared.settings = AppSettings(location: true)
        XCTAssertTrue(try locationSwitch(of: makeScreen(location: FixedLocation())).isOn)
        XCTAssertFalse(try locationSwitch(of: makeScreen(location: FixedLocation(isRefused: true))).isOn)
    }

    func testARefusedPermissionSwitchesSavingOffForGood() throws {
        let stored = SettingsStore.shared.settings
        defer { SettingsStore.shared.settings = stored }
        SettingsStore.shared.settings = AppSettings(location: true)
        let screen = try makeScreen(location: FixedLocation(isRefused: true))
        screen.viewWillAppear(false)
        screen.viewWillDisappear(false)
        XCTAssertFalse(SettingsStore.shared.settings.location)
    }

    func testTheFooterSaysWhenStabilizationCannotWork() throws {
        let stored = SettingsStore.shared.settings
        defer { SettingsStore.shared.settings = stored }
        SettingsStore.shared.settings = AppSettings(stabilization: true)
        let queue = DispatchQueue(label: "settings-tests")
        let source = SyntheticFrameSource(queue: queue)
        source.stabilizationSupport = []
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "settings-tests-\(UUID().uuidString)"))
        let store = SettingsStore(defaults: defaults)
        store.update { $0.stabilization = true }
        CapabilityCache.clear()
        let engine = try CaptureEngine(
            source: source,
            queue: queue,
            library: Library(root: temporaryDirectory()),
            store: store
        )
        engine.start()
        let deadline = Date().addingTimeInterval(20)
        while !engine.snapshot.stabilizationUnavailable, Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        let screen = SettingsViewController(engine: engine)
        screen.loadViewIfNeeded()
        let table: UITableView = screen.tableView
        let footers = (0 ..< screen.numberOfSections(in: table)).compactMap {
            screen.tableView(table, titleForFooterInSection: $0)
        }
        let note = L10n.tr("settings.stabilization.unavailable")
        XCTAssertTrue(footers.contains { $0.contains(note) })
        engine.suspend()
    }

    func testTheDigitalZoomIsOfferedWhereTheCamerasHaveATelephotoLens() throws {
        let stored = SettingsStore.shared.settings
        defer { SettingsStore.shared.settings = stored }
        SettingsStore.shared.settings = AppSettings()
        let queue = DispatchQueue(label: "settings-tests")
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "settings-tests-\(UUID().uuidString)"))
        let engine = try CaptureEngine(
            source: SyntheticFrameSource(queue: queue),
            queue: queue,
            library: Library(root: temporaryDirectory()),
            store: SettingsStore(defaults: defaults)
        )
        engine.start()
        defer { engine.suspend() }
        let deadline = Date().addingTimeInterval(20)
        while engine.snapshot.zoom[.back] == nil, Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        let screen = SettingsViewController(engine: engine)
        screen.loadViewIfNeeded()
        let zoom = try row("settings.digitalZoom", in: "settings.section.video", of: screen)
        let content = try XCTUnwrap(zoom.cell.contentConfiguration as? UIListContentConfiguration)
        XCTAssertEqual(content.text, L10n.format("settings.digitalZoom", "5"))
        XCTAssertTrue(zoom.footer.contains(L10n.format("settings.digitalZoom.footer", "5")))
        let toggle = try XCTUnwrap(zoom.cell.accessoryView as? UISwitch)
        XCTAssertFalse(toggle.isOn)
        toggle.isOn = true
        toggle.sendActions(for: .valueChanged)
        XCTAssertTrue(SettingsStore.shared.settings.digitalZoom)
    }

    /// A row of a section and the footer under that section.
    private func row(
        _ identifier: String,
        in header: String,
        of screen: SettingsViewController
    ) throws -> (cell: UITableViewCell, footer: String) {
        let table: UITableView = screen.tableView
        let title = L10n.tr(header)
        let section = try XCTUnwrap((0 ..< screen.numberOfSections(in: table)).first {
            screen.tableView(table, titleForHeaderInSection: $0) == title
        })
        let cells = (0 ..< screen.tableView(table, numberOfRowsInSection: section)).map {
            screen.tableView(table, cellForRowAt: IndexPath(row: $0, section: section))
        }
        let cell = try XCTUnwrap(cells.first { $0.accessibilityIdentifier == identifier })
        return try (cell, XCTUnwrap(screen.tableView(table, titleForFooterInSection: section)))
    }

    /// The row of the microphone and the footer of its section.
    private func sound(of screen: SettingsViewController) throws -> (cell: UITableViewCell, footer: String) {
        try row("settings.sound", in: "settings.section.sound", of: screen)
    }

    func testTheMicrophoneOffersBothSoundsWithTwoCameras() throws {
        let stored = SettingsStore.shared.settings
        defer { SettingsStore.shared.settings = stored }
        SettingsStore.shared.settings = AppSettings(sound: .frontAndBack)
        let row = try sound(of: makeScreen())
        let button = try XCTUnwrap(row.cell.accessoryView as? UIButton)
        XCTAssertTrue(button.isEnabled)
        XCTAssertEqual(button.accessibilityValue, L10n.tr("settings.sound.frontAndBack"))
        XCTAssertEqual(button.menu?.children.map(\.title), [
            L10n.tr("settings.sound.everything"), L10n.tr("settings.sound.frontAndBack"),
        ])
        XCTAssertEqual(row.footer, L10n.tr("settings.sound.footer"))
    }

    func testTheMicrophoneIsDimmedAndSaysWhyWhereFrontAndBackCannotWork() throws {
        let stored = SettingsStore.shared.settings
        defer { SettingsStore.shared.settings = stored }
        let cases = [
            (AppSettings(mode: .single, sound: .frontAndBack), "settings.sound.locked.single"),
            (AppSettings(secondSource: .ultraWide, sound: .frontAndBack), "settings.sound.locked.second"),
            (AppSettings(secondSource: .same, sound: .frontAndBack), "settings.sound.locked.second"),
        ]
        for (settings, reason) in cases {
            SettingsStore.shared.settings = settings
            let row = try sound(of: makeScreen())
            let button = try XCTUnwrap(row.cell.accessoryView as? UIButton)
            XCTAssertFalse(button.isEnabled, reason)
            XCTAssertTrue(row.cell.accessibilityTraits.contains(.notEnabled), reason)
            XCTAssertEqual(button.accessibilityValue, L10n.tr("settings.sound.everything"), reason)
            XCTAssertTrue(row.footer.contains(L10n.tr(reason)), reason)
        }
    }

    func testFollowingTheFaceIsASwitchOfTheSmallPicture() throws {
        let stored = SettingsStore.shared.settings
        let storedLayout = SettingsStore.shared.layout
        let queue = DispatchQueue(label: "settings-tests")
        defer {
            SettingsStore.shared.settings = stored
            queue.sync {}
            SettingsStore.shared.layout = storedLayout
        }
        SettingsStore.shared.settings = AppSettings()
        // On the store the screen writes to, so that the engine takes up what the switch does.
        let engine = try CaptureEngine(
            source: SyntheticFrameSource(queue: queue),
            queue: queue,
            library: Library(root: temporaryDirectory()),
            store: .shared
        )
        engine.layout = .preset(.pip)
        let screen = SettingsViewController(engine: engine)
        screen.loadViewIfNeeded()
        let face = try row("settings.followFace", in: "settings.section.pip", of: screen)
        XCTAssertTrue(face.footer.contains(L10n.tr("settings.followFace.footer")))
        let toggle = try XCTUnwrap(face.cell.accessoryView as? UISwitch)
        XCTAssertFalse(toggle.isOn)

        toggle.isOn = true
        toggle.sendActions(for: .valueChanged)
        XCTAssertTrue(SettingsStore.shared.settings.followFace)
        queue.sync {}
        XCTAssertTrue(engine.layout.followsFace)

        // The presets chosen next, as the layout menu of the cameras chooses them.
        var layout = engine.layout
        let followsFace = SettingsStore.shared.settings.followFace
        layout.choose(.sideBySide, style: PiPStyle(), followsFace: followsFace, canvasAspect: 9.0 / 16)
        XCTAssertFalse(layout.followsFace)
        layout.choose(.pip, style: PiPStyle(), followsFace: followsFace, canvasAspect: 9.0 / 16)
        XCTAssertTrue(layout.followsFace)
    }

    /// The table as the phones of these widths lay it out: every title gets the width its longest word needs.
    func testNoTitleIsBrokenInsideAWord() throws {
        let stored = SettingsStore.shared.settings
        defer { SettingsStore.shared.settings = stored }
        let bundles = try ["en", "de"].map { language in
            try XCTUnwrap(Bundle.main.path(forResource: language, ofType: "lproj").flatMap(Bundle.init(path:)))
        }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        // Long values, in the rows of two cameras, of one camera shown twice and of one picture.
        var twoCameras = AppSettings()
        twoCameras.secondSource = .ultraWide
        var shownTwice = AppSettings()
        shownTwice.secondSource = .same
        shownTwice.saveMode = .twoFiles
        var onePicture = AppSettings()
        onePicture.mode = .single
        for settings in [twoCameras, shownTwice, onePicture] {
            SettingsStore.shared.settings = settings
            for bundle in bundles {
                try L10n.$bundle.withValue(bundle) {
                    for width: CGFloat in [375, 390, 402, 440] {
                        try assertWholeWords(width: width, scene: scene)
                    }
                }
            }
        }
    }

    private func assertWholeWords(width: CGFloat, scene: UIWindowScene) throws {
        let screen = try makeScreen()
        let host = UIViewController()
        let window = UIWindow(windowScene: scene)
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true }
        // Tall enough for every row, with the margins a phone of this width has.
        let margin: CGFloat = width < 414 ? 16 : 20
        host.addChild(screen)
        screen.view.autoresizingMask = []
        screen.view.frame = CGRect(x: 0, y: 0, width: width, height: 5000)
        screen.view.directionalLayoutMargins = NSDirectionalEdgeInsets(
            top: 0,
            leading: margin,
            bottom: 0,
            trailing: margin
        )
        host.view.addSubview(screen.view)
        screen.didMove(toParent: host)
        let table: UITableView = screen.tableView
        table.reloadData()
        table.layoutIfNeeded()
        XCTAssertEqual(table.bounds.width, width)
        for section in 0 ..< table.numberOfSections {
            for row in 0 ..< table.numberOfRows(inSection: section) {
                let cell = try XCTUnwrap(table.cellForRow(at: IndexPath(row: row, section: section)))
                cell.setNeedsLayout()
                cell.layoutIfNeeded()
                cell.layoutIfNeeded()
                try assertWholeWords(in: cell, width: width)
            }
        }
    }

    private func assertWholeWords(in cell: UITableViewCell, width: CGFloat) throws {
        let list = try XCTUnwrap(cell.contentView as? UIListContentView)
        let content = try XCTUnwrap(list.configuration as? UIListContentConfiguration)
        let title = try XCTUnwrap(content.text)
        let guide = try XCTUnwrap(list.textLayoutGuide)
        list.setNeedsLayout()
        list.layoutIfNeeded()
        // The label itself where it is one to be found.
        let label = list.subviews.compactMap { $0 as? UILabel }.first { $0.text == title }
        let available = label?.bounds.width ?? guide.layoutFrame.width
        XCTAssertGreaterThan(available, 0, title)
        for word in title.split(separator: " ") {
            let needed = (String(word) as NSString).size(withAttributes: [.font: content.textProperties.font]).width
            XCTAssertLessThanOrEqual(needed, available + 1, "\(title) at \(width) points")
        }
    }

    func testOnePictureHasNoSmallPicture() throws {
        let stored = SettingsStore.shared.settings
        defer { SettingsStore.shared.settings = stored }
        SettingsStore.shared.settings = AppSettings(mode: .single)
        let screen = try makeScreen()
        let keys = ["cameras", "video", "sound", "photo", "viewfinder", "saving", "about"]
        XCTAssertEqual(sections(of: screen), keys.map { L10n.tr("settings.section.\($0)") })
        let identifiers = try rows(of: screen)
        XCTAssertTrue(identifiers.contains("settings.camera"))
        XCTAssertFalse(identifiers.contains("settings.layout"))
        XCTAssertFalse(identifiers.contains("settings.followFace"))
    }
}
