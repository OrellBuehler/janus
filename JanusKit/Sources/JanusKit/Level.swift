import Foundation

/// How the phone is held against the horizon, from gravity in the coordinates of the device (x to the right of the
/// screen, y to its top, z out of it).
public struct LevelMeter: Equatable, Sendable {
    /// Degrees from the horizon within which the phone becomes level, and past which it stops being level: apart,
    /// so that a hand does not make it flicker.
    public static let tolerance = 1.0
    public static let release = 1.5
    /// The share of gravity across the screen above which the phone points up or down and there is no horizon to
    /// show, and below which it shows again.
    public static let flat = 0.9
    public static let upright = 0.85
    /// How far past the middle between two sides the phone turns before the other side counts.
    static let sideRelease = 50.0
    /// The seconds in which "level" is not said again: held at the edge of the tolerance, the phone becomes level
    /// over and over.
    public static let quietSeconds = 4.0

    /// Degrees the phone is turned clockwise from upright.
    public private(set) var roll = 0.0
    /// The side the horizon is measured against, in quarter turns clockwise from upright.
    public private(set) var quarter = 0
    public private(set) var isLevel = false
    public private(set) var isShown = false
    private var saidAt: Double?

    public init() {}

    /// Whether to say "level" at `time` (seconds on any steady clock); a yes counts as said.
    public mutating func say(at time: Double) -> Bool {
        if let saidAt, time - saidAt < Self.quietSeconds {
            return false
        }
        saidAt = time
        return true
    }

    /// Degrees from the horizon of the side the phone is held on.
    public var deviation: Double {
        Self.wrapped(roll - Double(quarter) * 90)
    }

    /// True when the phone has just become level.
    public mutating func update(x: Double, y: Double, z: Double) -> Bool {
        let length = (x * x + y * y + z * z).squareRoot()
        guard length > 0 else { return false }
        let across = abs(z) / length
        if isShown ? across > Self.flat : across >= Self.upright {
            isShown = false
            isLevel = false
            return false
        }
        isShown = true
        roll = atan2(x, -y) * 180 / .pi
        if abs(deviation) > Self.sideRelease {
            quarter = (Int((roll / 90).rounded()) % 4 + 4) % 4
        }
        let wasLevel = isLevel
        isLevel = abs(deviation) <= (wasLevel ? Self.release : Self.tolerance)
        return isLevel && !wasLevel
    }

    /// The same angle between -180 and 180 degrees.
    private static func wrapped(_ degrees: Double) -> Double {
        degrees - (degrees / 360).rounded() * 360
    }
}
