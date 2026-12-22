/// A recording that was stopped while pictures from before the stop were still on their way, as they are when
/// stabilization holds them back: it ends once every recorded camera has delivered a later one.
public struct StopDrain: Sendable {
    public let stop: Double
    private var waiting: Set<CameraPosition>

    public init(stop: Double, cameras: Set<CameraPosition>) {
        self.stop = stop
        waiting = cameras
    }

    /// Whether a picture or a sound of that time still belongs to the recording.
    public func includes(_ time: Double) -> Bool {
        time <= stop
    }

    /// True once nothing from before the stop can come any more.
    public mutating func add(_ camera: CameraPosition, at time: Double) -> Bool {
        if !includes(time) {
            waiting.remove(camera)
        }
        return waiting.isEmpty
    }
}
