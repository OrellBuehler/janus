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

    /// The frames of a format at `recording` per second that the camera ahead delivers while the other one is still
    /// behind, judged from frames that came at `running` per second; nil until enough of both have.
    public func framesApart(running: Int, recording: Int) -> Int? {
        guard CameraPosition.allCases.allSatisfy({ recent[$0]?.count == window }),
              let back = delay(of: .back), let front = delay(of: .front)
        else { return nil }
        let ahead = recent[back < front ? .back : .front] ?? []
        guard let interval = median(zip(ahead, ahead.dropFirst()).map { $1.captured - $0.captured }), interval > 0
        else { return nil }
        // A source that delivers slower than its format holds its frames back that much longer.
        let stretch = max(1, interval * Double(running))
        return Int((abs(back - front) / stretch * Double(recording)).rounded())
    }

    private func median(_ values: [Double]) -> Double? {
        values.isEmpty ? nil : values.sorted()[values.count / 2]
    }
}
