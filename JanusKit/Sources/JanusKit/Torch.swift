/// The light of the back camera in use.
public enum TorchState: Equatable, Sendable {
    /// No camera with a torch runs.
    case absent
    /// The system does not allow it, a hot phone for instance.
    case unavailable
    case off
    case on
}

/// The one light of the phone: what is wanted of it and how it stands. A light that cannot be on is no longer
/// wanted, so it never comes back by itself.
public struct TorchControl: Equatable, Sendable {
    public private(set) var isWanted = false

    public init() {}

    public mutating func set(_ isOn: Bool) {
        isWanted = isOn
    }

    /// `isInUse`: the camera beside the light gives a picture. `isRunning`: the cameras run at all. `isAvailable`:
    /// the system allows the light.
    public mutating func update(hasTorch: Bool, isInUse: Bool, isRunning: Bool, isAvailable: Bool) -> TorchState {
        isWanted = isWanted && hasTorch && isInUse && isRunning && isAvailable
        guard hasTorch, isInUse else { return .absent }
        guard isAvailable else { return .unavailable }
        return isWanted ? .on : .off
    }
}
