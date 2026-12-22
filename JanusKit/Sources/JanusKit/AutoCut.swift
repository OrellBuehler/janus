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

public extension LayoutState {
    /// With `camera` as the large picture. Only picture in picture has a large one: its two pictures change places.
    mutating func showLarge(_ camera: CameraPosition) {
        if pipIndex != nil, primary != camera {
            swap()
        }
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

    /// The same layouts with the large picture that `cuts` say; everything else stays.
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
            if cuts.indices.contains(cut) {
                layout.showLarge(cuts[cut].large)
            }
            shown.append(LayoutEvent(time: time, layout: layout))
        }
        return LayoutTimeline(events: shown, fallback: events[0].layout)
    }

    /// `setEverywhere` that leaves which picture is large over time as it was: cuts and swaps stay. Side by side has
    /// no large picture, so a stretch like that gets the one the automatic cuts say.
    mutating func setEverywhere(_ layout: LayoutState, keeping record: AutoCutRecord) {
        let times = (events.map(\.time) + record.cuts.map(\.time)).sorted()
        let large = times.map { time in
            let shown = self.layout(at: time)
            let cut = record.cuts.last { $0.time <= time + 1e-9 }
            return AutoCut(time: time, large: shown.pipIndex == nil ? cut?.large ?? shown.primary : shown.primary)
        }
        setEverywhere(layout)
        self = showingLarge(large)
    }

    /// `record` that keeps the cuts: a change that leaves the large picture as it is at `time`, a move or a resize,
    /// passes them without undoing them. A swap is recorded like any change.
    mutating func recordKeepingLarge(
        _ layout: LayoutState,
        at time: Double,
        after previous: Double,
        frameDuration: Double
    ) {
        let large = largePictures
        let isSwap = layout.primary != self.layout(at: time).primary
        record(layout, at: time, after: previous, frameDuration: frameDuration)
        if !isSwap {
            self = showingLarge(large)
        }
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
    /// Front and back sound ended so near the start that there was nothing to compare.
    func lostSideSoundsEarly(duration: Double) -> Bool {
        soundSharedFrom.map { $0 < min(10, duration / 2) } ?? false
    }

    /// Where front and back sound ends early enough to stop the cuts, but not so early that there are none.
    func sideSoundsEnd(duration: Double) -> Double? {
        guard let end = soundSharedFrom, !lostSideSoundsEarly(duration: duration),
              end < duration - SpeakerDetector.tail
        else { return nil }
        return end
    }

    func autoCutBlocker(isVideo: Bool, timeline: LayoutTimeline) -> AutoCutBlocker? {
        if !isVideo { return .photo }
        if files.isOneFile || secondSource == .same { return .oneCamera }
        if !hasSideSounds { return .sound }
        return timeline.events.contains { $0.layout.pipIndex != nil } ? nil : .layout
    }
}
