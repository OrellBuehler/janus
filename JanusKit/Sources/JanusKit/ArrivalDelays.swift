/// How long after their capture the frames of each camera arrive. Stabilization holds them back, and two cameras
/// that differ in it have to be brought together again.
public struct ArrivalDelays: Sendable {
    private struct Arrival {
        var captured: Double
        var delay: Double
    }

    private var recent: [CameraPosition: [Arrival]] = [:]
    private let window: Int

    public init(window: Int = 60) {
        self.window = window
    }

    public mutating func add(_ camera: CameraPosition, captured: Double, arrived: Double) {
        recent[camera, default: []].append(Arrival(captured: captured, delay: arrived - captured))
        if let count = recent[camera]?.count, count > window {
            recent[camera]?.removeFirst()
        }
    }

    /// The median of the last frames, so that a late one does not count.
    public func delay(of camera: CameraPosition) -> Double? {
        median((recent[camera] ?? []).map(\.delay))
    }

    /// How many frames of the camera that is ahead wait for the other one; nil until enough of both have come.
    public var framesApart: Int? {
        guard CameraPosition.allCases.allSatisfy({ recent[$0]?.count == window }),
              let back = delay(of: .back), let front = delay(of: .front)
        else { return nil }
        let ahead = recent[back < front ? .back : .front] ?? []
        // Counted in the frames that came, not in those of the format: a camera that delivers fewer holds fewer.
        guard let interval = median(zip(ahead, ahead.dropFirst()).map { $1.captured - $0.captured }), interval > 0
        else { return nil }
        return Int((abs(back - front) / interval).rounded())
    }

    private func median(_ values: [Double]) -> Double? {
        values.isEmpty ? nil : values.sorted()[values.count / 2]
    }
}
