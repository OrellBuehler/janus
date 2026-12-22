/// How readily the automatic cuts follow the speakers.
public enum CutPace: String, Codable, CaseIterable, Sendable {
    case calm
    case normal
    case lively

    /// The least time between two cuts, in seconds.
    public var shortestShot: Double {
        switch self {
        case .calm: 6
        case .normal: 3
        case .lively: 1.5
        }
    }

    /// How long a voice has to speak to get the large picture, in seconds.
    var shortestTurn: Double {
        switch self {
        case .calm: 1.8
        case .normal: 1
        case .lively: 0.6
        }
    }

    /// How clearly a voice has to be one of the two, as a share of what lies between them.
    var doubt: Double {
        switch self {
        case .calm: 0.25
        case .normal: 0.18
        case .lively: 0.1
        }
    }
}

/// From `time` on, this picture is the large one.
public struct AutoCut: Codable, Hashable, Sendable {
    public var time: Double
    public var large: CameraPosition

    public init(time: Double, large: CameraPosition) {
        self.time = time
        self.large = large
    }
}

/// The automatic cuts of a recording, as the sidecar keeps them.
public struct AutoCutRecord: Codable, Hashable, Sendable {
    public var pace: CutPace
    public var cuts: [AutoCut]
    /// Which picture was large over time before the first automatic cut, so that removing them brings it back.
    public var before: [AutoCut]

    public init(pace: CutPace, cuts: [AutoCut], before: [AutoCut]) {
        self.pace = pace
        self.cuts = cuts
        self.before = before
    }
}

public extension LayoutTimeline {
    /// Which picture is the large one over time: at the start and at each change.
    var largePictures: [AutoCut] {
        var result: [AutoCut] = []
        for event in events where result.last?.large != event.layout.primary {
            result.append(AutoCut(time: event.time, large: event.layout.primary))
        }
        return result
    }

    /// The same layouts with the large picture that `cuts` say. Only picture in picture has a large one: its two
    /// pictures change places there, and everything else stays.
    func showingLarge(_ cuts: [AutoCut]) -> LayoutTimeline {
        var shown: [LayoutEvent] = []
        var event = 0
        var cut = 0
        for time in (events.map(\.time) + cuts.map(\.time)).sorted() {
            if let last = shown.last, time - last.time <= 1e-9 { continue }
            while event + 1 < events.count, events[event + 1].time <= time + 1e-9 {
                event += 1
            }
            while cut + 1 < cuts.count, cuts[cut + 1].time <= time + 1e-9 {
                cut += 1
            }
            var layout = events[event].layout
            if cuts.indices.contains(cut), layout.pipIndex != nil, layout.primary != cuts[cut].large {
                layout.swap()
            }
            shown.append(LayoutEvent(time: time, layout: layout))
        }
        return LayoutTimeline(events: shown, fallback: events[0].layout)
    }

    /// New automatic cuts in place of any earlier ones, and what to remember to take them away again.
    func cut(
        _ cuts: [AutoCut],
        pace: CutPace,
        replacing earlier: AutoCutRecord?
    ) -> (timeline: LayoutTimeline, record: AutoCutRecord) {
        let record = AutoCutRecord(pace: pace, cuts: cuts, before: earlier?.before ?? largePictures)
        return (showingLarge(cuts), record)
    }

    /// The large picture as before the automatic cuts; changes of position, size and shape stay.
    func removingCuts(_ record: AutoCutRecord) -> LayoutTimeline {
        showingLarge(record.before)
    }

    /// Whether the pictures were swapped by hand after the automatic cuts.
    func hasOwnSwaps(since record: AutoCutRecord) -> Bool {
        showingLarge(record.cuts) != self
    }
}

/// Why a recording cannot get automatic cuts.
public enum AutoCutBlocker: String, CaseIterable, Sendable {
    case photo
    case oneCamera
    case sound
    case layout
}

public extension Sidecar {
    func autoCutBlocker(isVideo: Bool, timeline: LayoutTimeline) -> AutoCutBlocker? {
        if !isVideo { return .photo }
        if files.isOneFile || secondSource == .same { return .oneCamera }
        if !hasSideSounds { return .sound }
        return timeline.events.contains { $0.layout.pipIndex != nil } ? nil : .layout
    }
}
