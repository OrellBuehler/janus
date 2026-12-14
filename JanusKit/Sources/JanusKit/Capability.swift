public struct CapabilityEntry: Codable, Hashable, Sendable {
    public var mode: CaptureMode
    public var range: DynamicRange
    public var rung: Rung
    public var supported: Bool
    public var pair: FormatPair?
    public var hardwareCost: Double?
    public var reason: String?

    public init(
        mode: CaptureMode,
        range: DynamicRange,
        rung: Rung,
        supported: Bool,
        pair: FormatPair? = nil,
        hardwareCost: Double? = nil,
        reason: String? = nil
    ) {
        self.mode = mode
        self.range = range
        self.rung = rung
        self.supported = supported
        self.pair = pair
        self.hardwareCost = hardwareCost
        self.reason = reason
    }
}

public struct Resolved: Codable, Hashable, Sendable {
    public var entry: CapabilityEntry
    public var fellBack: Bool

    public init(entry: CapabilityEntry, fellBack: Bool) {
        self.entry = entry
        self.fellBack = fellBack
    }
}

public struct CapabilityTable: Codable, Hashable, Sendable {
    public var entries: [CapabilityEntry]

    public init(entries: [CapabilityEntry] = []) {
        self.entries = entries
    }

    /// The single-camera rows describe one camera: swap them when the user picks the other one.
    public mutating func replaceSingle(_ single: [CapabilityEntry]) {
        entries = entries.filter { $0.mode != .single } + single
    }

    public func entry(mode: CaptureMode, range: DynamicRange, rung: Rung) -> CapabilityEntry? {
        entries.first { $0.mode == mode && $0.range == range && $0.rung == rung }
    }

    public func isSupported(mode: CaptureMode, range: DynamicRange, rung: Rung) -> Bool {
        entry(mode: mode, range: range, rung: rung)?.supported ?? false
    }

    public func supportsAny(mode: CaptureMode, range: DynamicRange) -> Bool {
        entries.contains { $0.mode == mode && $0.range == range && $0.supported }
    }

    public func isSelectable(_ settings: CaptureSettings, mode: CaptureMode) -> Bool {
        settings.rungs().contains { isSupported(mode: mode, range: settings.dynamicRange, rung: $0) }
    }

    func first(_ settings: CaptureSettings, mode: CaptureMode, ceiling: ThermalCeiling) -> CapabilityEntry? {
        for range in FormatSelector.ranges(for: settings.dynamicRange) {
            for rung in settings.rungs(ceiling: ceiling) {
                if let entry = entry(mode: mode, range: range, rung: rung), entry.supported {
                    return entry
                }
            }
        }
        return nil
    }

    public func resolve(_ settings: CaptureSettings, mode: CaptureMode, ceiling: ThermalCeiling = .none) -> Resolved? {
        if let entry = first(settings, mode: mode, ceiling: ceiling) {
            return Resolved(entry: entry, fellBack: entry.range != settings.dynamicRange)
        }
        let auto = CaptureSettings(dynamicRange: settings.dynamicRange)
        if let entry = first(auto, mode: mode, ceiling: ceiling) ?? first(auto, mode: mode, ceiling: .none) {
            return Resolved(entry: entry, fellBack: true)
        }
        return nil
    }
}
