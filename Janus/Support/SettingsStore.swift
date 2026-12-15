import Foundation
import JanusKit

final class SettingsStore: @unchecked Sendable {
    static let shared = SettingsStore()
    static let didChange = Notification.Name("ch.orellbuehler.janus.settingsDidChange")

    private let defaults: UserDefaults
    private let key = "settings.v1"
    private let layoutKey = "layout.v1"
    private let lock = NSLock()
    private var cached: AppSettings

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: key), let stored = try? JSONDecoder().decode(AppSettings.self, from: data) {
            cached = stored
        } else {
            cached = AppSettings()
        }
    }

    var settings: AppSettings {
        get { lock.withLock { cached } }
        set {
            let changed = lock.withLock {
                let changed = cached != newValue
                cached = newValue
                return changed
            }
            guard changed else { return }
            if let data = try? JSONEncoder().encode(newValue) {
                defaults.set(data, forKey: key)
            }
            NotificationCenter.default.post(name: SettingsStore.didChange, object: self)
        }
    }

    var layout: LayoutState? {
        get { defaults.data(forKey: layoutKey).flatMap { try? JSONDecoder().decode(LayoutState.self, from: $0) } }
        set {
            if let newValue, let data = try? JSONEncoder().encode(newValue) {
                defaults.set(data, forKey: layoutKey)
            } else {
                defaults.removeObject(forKey: layoutKey)
            }
        }
    }

    func update(_ change: (inout AppSettings) -> Void) {
        var copy = settings
        change(&copy)
        settings = copy
    }
}
