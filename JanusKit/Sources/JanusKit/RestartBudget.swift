/// Restarts after camera errors: a few in a row, and a fresh budget only after a quiet time. Frames alone prove
/// nothing, a camera can fail again right after its first one.
public struct RestartBudget: Hashable, Sendable {
    public static let limit = 3
    public static let quietSeconds = 30.0

    private var used = 0
    private var last: Double?

    public init() {}

    /// Takes one restart at `time` (seconds on any steady clock); false when the budget is used up.
    public mutating func take(at time: Double) -> Bool {
        if let last, time - last >= Self.quietSeconds {
            used = 0
        }
        last = time
        guard used < Self.limit else { return false }
        used += 1
        return true
    }
}
