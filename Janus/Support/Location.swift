import CoreLocation
import ImageIO
import JanusKit

/// Where the phone is, for the files when the settings ask for it. The camera screen starts and stops it.
protocol LocationProvider: AnyObject, Sendable {
    /// The last fix, readable from any queue; `PositionPolicy` says whether it is recent enough.
    var lastPosition: Position? { get }
    @MainActor var isDenied: Bool { get }
    /// Asks for the permission if that never happened; false when there is none.
    @MainActor func requestAccess() async -> Bool
    @MainActor func setRunning(_ running: Bool)
}

extension LocationProvider {
    /// A refused permission switches the setting off: saving must not come back by itself once it is allowed again.
    @MainActor func switchOffIfDenied(_ store: SettingsStore = .shared) {
        guard isDenied, store.settings.location else { return }
        store.update { $0.location = false }
        Diagnostics.shared.log("location", "refused, setting switched off")
    }
}

/// Core Location while the app is in use. Made on the main thread, so its delegate is called there.
final class SystemLocation: NSObject, LocationProvider, @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Position?
    /// Everything below belongs to the main thread.
    private let manager = CLLocationManager()
    private var isRunning = false
    private var isUpdating = false
    private var waiting: [CheckedContinuation<Bool, Never>] = []
    private let store: SettingsStore

    init(store: SettingsStore = .shared) {
        self.store = store
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyNearestTenMeters
        // With "while in use" a pause lasts until the updates are started again.
        manager.pausesLocationUpdatesAutomatically = false
    }

    var lastPosition: Position? {
        lock.withLock { stored }
    }

    @MainActor var isDenied: Bool {
        manager.authorizationStatus == .denied || manager.authorizationStatus == .restricted
    }

    @MainActor func requestAccess() async -> Bool {
        guard manager.authorizationStatus == .notDetermined else { return isAllowed }
        return await withCheckedContinuation { continuation in
            waiting.append(continuation)
            manager.requestWhenInUseAuthorization()
        }
    }

    @MainActor func setRunning(_ running: Bool) {
        isRunning = running
        askIfForgotten()
        update()
    }

    /// "Allow once" ends some time after the app was left, so iOS is asked again while the cameras run.
    private func askIfForgotten() {
        if isRunning, manager.authorizationStatus == .notDetermined {
            manager.requestWhenInUseAuthorization()
        }
    }

    private var isAllowed: Bool {
        manager.authorizationStatus == .authorizedWhenInUse || manager.authorizationStatus == .authorizedAlways
    }

    private func update() {
        let wanted = isRunning && isAllowed
        guard wanted != isUpdating else { return }
        isUpdating = wanted
        if wanted {
            manager.startUpdatingLocation()
        } else {
            manager.stopUpdatingLocation()
        }
        Diagnostics.shared.log("location", wanted ? "updates on" : "updates off")
    }
}

extension SystemLocation: CLLocationManagerDelegate {
    func locationManagerDidChangeAuthorization(_: CLLocationManager) {
        let allowed = isAllowed
        // What was found before can be more precise than what is allowed now.
        lock.withLock { stored = nil }
        if isUpdating {
            // Starting again brings a new position at once.
            manager.stopUpdatingLocation()
            isUpdating = false
        }
        update()
        askIfForgotten()
        // The manager is made on the main thread, so it calls there.
        MainActor.assumeIsolated { switchOffIfDenied(store) }
        guard manager.authorizationStatus != .notDetermined else { return }
        let accuracy = manager.accuracyAuthorization == .fullAccuracy ? "full" : "reduced"
        Diagnostics.shared.log("location", allowed ? "allowed, \(accuracy) accuracy" : "not allowed")
        let resumed = waiting
        waiting = []
        for continuation in resumed {
            continuation.resume(returning: allowed)
        }
    }

    func locationManager(_: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard isUpdating, let latest = locations.last else { return }
        let position = Position(latest)
        let isFirst = lock.withLock {
            let had = stored
            stored = position
            return had == nil
        }
        if isFirst {
            Diagnostics.shared.log("location", String(format: "first fix, accuracy %.0f m", position.accuracy))
        }
    }

    func locationManager(_: CLLocationManager, didFailWithError error: Error) {
        // "Unknown" means: not yet, it goes on trying.
        guard (error as? CLError)?.code != .locationUnknown else { return }
        Diagnostics.shared.log("location", "failed: \(error.localizedDescription)")
    }
}

/// The place of the tests: always just seen, and no system dialog.
final class FixedLocation: LocationProvider {
    private let age: TimeInterval
    private let isRefused: Bool

    init(age: TimeInterval = 0, isRefused: Bool = false) {
        self.age = age
        self.isRefused = isRefused
    }

    var lastPosition: Position? {
        guard !isRefused else { return nil }
        let time = Date(timeIntervalSinceNow: -age)
        return Position(latitude: 47.3769, longitude: 8.5417, accuracy: 5, altitude: 408, time: time)
    }

    @MainActor var isDenied: Bool {
        isRefused
    }

    @MainActor func requestAccess() async -> Bool {
        !isRefused
    }

    @MainActor func setRunning(_: Bool) {}
}

extension Position {
    init(_ location: CLLocation) {
        self.init(
            latitude: location.coordinate.latitude,
            longitude: location.coordinate.longitude,
            accuracy: location.horizontalAccuracy,
            altitude: Position.altitude(location.altitude, verticalAccuracy: location.verticalAccuracy),
            time: location.timestamp
        )
    }

    var location: CLLocation {
        CLLocation(
            coordinate: CLLocationCoordinate2D(latitude: latitude, longitude: longitude),
            altitude: altitude ?? 0,
            horizontalAccuracy: accuracy,
            verticalAccuracy: altitude == nil ? -1 : accuracy,
            timestamp: time
        )
    }

    /// The GPS block of a photo's metadata.
    var gpsProperties: [String: Any] {
        let stamp = utcStamp
        var properties: [String: Any] = [
            kCGImagePropertyGPSLatitude as String: abs(latitude),
            kCGImagePropertyGPSLatitudeRef as String: latitudeReference,
            kCGImagePropertyGPSLongitude as String: abs(longitude),
            kCGImagePropertyGPSLongitudeRef as String: longitudeReference,
            kCGImagePropertyGPSHPositioningError as String: accuracy,
            kCGImagePropertyGPSDateStamp as String: stamp.date,
            kCGImagePropertyGPSTimeStamp as String: stamp.time,
        ]
        if let altitude {
            properties[kCGImagePropertyGPSAltitude as String] = abs(altitude)
            properties[kCGImagePropertyGPSAltitudeRef as String] = altitude < 0 ? 1 : 0
        }
        return properties
    }
}
