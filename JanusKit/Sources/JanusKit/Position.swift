import Foundation

/// Where a photo or video was taken, as the location services reported it.
public struct Position: Codable, Hashable, Sendable {
    public var latitude: Double
    public var longitude: Double
    /// The radius of the uncertainty in metres; negative means the fix is invalid.
    public var accuracy: Double
    /// Metres above sea level.
    public var altitude: Double?
    public var time: Date

    public init(latitude: Double, longitude: Double, accuracy: Double, altitude: Double? = nil, time: Date) {
        self.latitude = latitude
        self.longitude = longitude
        self.accuracy = accuracy
        self.altitude = altitude
        self.time = time
    }

    /// The system reports an altitude it does not know with a vertical accuracy of zero or less.
    public static func altitude(_ value: Double, verticalAccuracy: Double) -> Double? {
        verticalAccuracy > 0 && value.isFinite ? value : nil
    }

    /// The text QuickTime files carry: degrees with sign and four decimals, then the altitude if there is one.
    public var iso6709: String {
        let degrees = String(format: "%+08.4f%+09.4f", latitude, longitude)
        let height = altitude.map { String(format: "%+.3f", $0) } ?? ""
        return degrees + height + "/"
    }

    public var latitudeReference: String {
        latitude < 0 ? "S" : "N"
    }

    public var longitudeReference: String {
        longitude < 0 ? "W" : "E"
    }

    /// EXIF keeps the date and the time of a fix apart, both in UTC.
    public var utcStamp: (date: String, time: String) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: time)
        return (
            String(format: "%04d:%02d:%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0),
            String(format: "%02d:%02d:%02d", parts.hour ?? 0, parts.minute ?? 0, parts.second ?? 0)
        )
    }
}

/// Which fix is still good enough to go into a file: a capture never waits for a better one.
public enum PositionPolicy {
    /// While the phone moves, fixes keep coming: one this old only remains when it stands still.
    public static let preciseAge: TimeInterval = 300
    /// With reduced accuracy a fix comes only a few times an hour.
    public static let coarseAge: TimeInterval = 1200
    static let coarseAccuracy = 1000.0
    static let worstAccuracy = 20000.0
    /// The clock of a fix and the clock of the phone need not agree to the second.
    static let clockSlack: TimeInterval = 5

    public static func isUsable(_ position: Position, at date: Date) -> Bool {
        guard abs(position.latitude) <= 90, abs(position.longitude) <= 180,
              position.accuracy >= 0, position.accuracy <= worstAccuracy
        else { return false }
        let age = date.timeIntervalSince(position.time)
        let limit = position.accuracy <= coarseAccuracy ? preciseAge : coarseAge
        return age >= -clockSlack && age <= limit
    }
}
