/// The layouts of a recording over time as the editor changes them. The first change is at 0; each layout holds
/// until the next change.
public struct LayoutTimeline: Codable, Hashable, Sendable {
    public private(set) var events: [LayoutEvent]

    public init(events: [LayoutEvent], fallback: LayoutState) {
        var events = events.isEmpty ? [LayoutEvent(time: 0, layout: fallback)] : events
        events[0].time = 0
        self.events = events
        merge()
    }

    public init(_ layout: LayoutState) {
        events = [LayoutEvent(time: 0, layout: layout)]
    }

    /// The index of the change that shows at `time`.
    public func index(at time: Double) -> Int {
        events.lastIndex { $0.time <= time + Self.epsilon } ?? 0
    }

    public func layout(at time: Double) -> LayoutState {
        events[index(at: time)].layout
    }

    /// Where the layout changes, after the start.
    public var changeTimes: [Double] {
        events.dropFirst().map(\.time)
    }

    public var isSingle: Bool {
        events.count == 1
    }

    /// An edit while the video stands still changes the layout that shows at `time`, from the change before it to
    /// the next one.
    public mutating func replace(at time: Double, with layout: LayoutState) {
        events[index(at: time)].layout = layout
        merge()
    }

    /// One layout from start to end.
    public mutating func setEverywhere(_ layout: LayoutState) {
        events = [LayoutEvent(time: 0, layout: layout)]
    }

    /// An edit while the video plays is recorded as during a recording: the changes recorded before between
    /// `previous` (the last step of the same touch, or where it began) and `time` give way to it, and the new
    /// layout holds until the next change after it. Changes less than a frame apart fall into one.
    public mutating func record(_ layout: LayoutState, at time: Double, after previous: Double, frameDuration: Double) {
        guard time >= previous - Self.epsilon else { return }
        events.removeAll { $0.time > previous + Self.epsilon && $0.time <= time + Self.epsilon }
        if events.isEmpty {
            events = [LayoutEvent(time: 0, layout: layout)]
            return
        }
        let index = index(at: time)
        if frame(events[index].time, duration: frameDuration) >= frame(time, duration: frameDuration) {
            events[index].layout = layout
        } else {
            events.insert(LayoutEvent(time: time, layout: layout), at: index + 1)
        }
        merge()
    }

    private static let epsilon = 1e-9

    private func frame(_ time: Double, duration: Double) -> Double {
        (time / max(duration, 1e-6) + 1e-6).rounded(.down)
    }

    /// A change to the layout that already shows is no change.
    private mutating func merge() {
        var merged: [LayoutEvent] = []
        for event in events {
            if let last = merged.last, last.layout == event.layout {
                continue
            }
            merged.append(event)
        }
        events = merged
    }
}
