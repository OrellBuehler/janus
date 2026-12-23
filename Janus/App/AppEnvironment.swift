import Foundation
import JanusKit

enum AppEnvironment {
    static var arguments: [String] {
        ProcessInfo.processInfo.arguments
    }

    static var isUITest: Bool {
        arguments.contains("-uitest")
    }

    /// Not under test: the permission alert would block the run.
    static var savesToPhotos: Bool {
        !isUITest && NSClassFromString("XCTestCase") == nil
    }

    /// Seconds without a touch before the idle cameras pause. Tests only get it when they ask for it: the app
    /// that hosts the unit tests must not pause under them.
    static var sleepDelay: Int? {
        if let raw = value(after: "-sleepDelay"), let seconds = Int(raw) {
            return seconds
        }
        return isUITest || NSClassFromString("XCTestCase") != nil ? nil : 120
    }

    static var usesSyntheticCamera: Bool {
        #if targetEnvironment(simulator)
        return true
        #else
        return arguments.contains("-synthetic")
        #endif
    }

    /// UI tests have no motion sensor: how the phone is held comes as `-gravity x,y,z`.
    static var testGravity: (x: Double, y: Double, z: Double)? {
        guard isUITest, let raw = value(after: "-gravity") else { return nil }
        let parts = raw.split(separator: ",").compactMap { Double($0) }
        return parts.count == 3 ? (parts[0], parts[1], parts[2]) : nil
    }

    static func value(after flag: String) -> String? {
        guard let index = arguments.firstIndex(of: flag), arguments.indices.contains(index + 1) else { return nil }
        return arguments[index + 1]
    }

    static func makeSource(queue: DispatchQueue) -> FrameSource {
        if usesSyntheticCamera {
            let demo = value(after: "-demo").flatMap { DemoPictures(directory: URL(fileURLWithPath: $0)) }
            // Composing in software starves the simulator while a UI test drives it. The app that only hosts the
            // unit tests shows its cameras to nobody, and the tests have engines of their own to run.
            let mostPictures = isUITest ? 15 : NSClassFromString("XCTestCase") != nil ? 1 : Int.max
            // Stands for a phone whose ultra-wide and wide lens run as one virtual camera.
            let virtual = arguments.contains("-virtual") ? [BackCamera(virtual: [.ultraWide, .wide])] : []
            return SyntheticFrameSource(
                queue: queue,
                demo: demo,
                audio: value(after: "-sound") != nil,
                voices: arguments.contains("-voices"),
                mostPictures: mostPictures,
                virtualDevices: virtual
            )
        }
        return MultiCamFrameSource(outputQueue: queue)
    }

    /// The test patterns have no face to find: the simulator gets one, unless photos stand in for the cameras.
    static func makeFaceDetector() -> FaceDetecting {
        usesSyntheticCamera && value(after: "-demo") == nil
            ? SyntheticFaceDetector(gate: value(after: "-holdFaces"))
            : VisionFaceDetector()
    }

    /// Tests get a fixed place: the permission dialog would block them.
    static func makeLocation() -> LocationProvider {
        if isUITest || NSClassFromString("XCTestCase") != nil {
            return FixedLocation(isRefused: value(after: "-location") == "denied")
        }
        return SystemLocation()
    }

    /// UI tests start from a known state: default settings, an empty library unless they keep it, and the options
    /// they pass.
    static func prepareForUITest() {
        guard isUITest else { return }
        CapabilityCache.clear()
        if !arguments.contains("-keepLibrary") {
            for item in Library.shared.items() {
                try? FileManager.default.removeItem(at: item.directory)
            }
        }
        SettingsStore.shared.layout = nil
        var settings = AppSettings()
        if let raw = value(after: "-saveMode"), let mode = SaveMode(rawValue: raw) {
            settings.saveMode = mode
            settings.photoSaveMode = mode
        }
        if let raw = value(after: "-range"), let range = DynamicRange(rawValue: raw) {
            settings.dual.dynamicRange = range
            settings.single.dynamicRange = range
        }
        if let raw = value(after: "-resolution"), let resolution = ResolutionSetting(rawValue: raw) {
            settings.dual.resolution = resolution
        }
        if let raw = value(after: "-layout"), let preset = LayoutPreset(rawValue: raw) {
            settings.defaultLayout = preset
        }
        if let raw = value(after: "-second"), let second = SecondSource(rawValue: raw) {
            settings.secondSource = second
        }
        if let raw = value(after: "-sound"), let sound = SoundSource(rawValue: raw) {
            settings.sound = sound
        }
        SettingsStore.shared.settings = settings
    }
}
