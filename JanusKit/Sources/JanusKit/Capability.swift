public struct CapabilityEntry: Codable, Hashable, Sendable {
    public var mode: CaptureMode
    public var range: DynamicRange
    public var rung: Rung
    public var supported: Bool
    public var pair: FormatPair?
    public var hardwareCost: Double?
    public var reason: String?
    public var second: SecondSource

    public init(
        mode: CaptureMode,
        range: DynamicRange,
        rung: Rung,
        supported: Bool,
        pair: FormatPair? = nil,
        hardwareCost: Double? = nil,
        reason: String? = nil,
        second: SecondSource = .front
    ) {
        self.mode = mode
        self.range = range
        self.rung = rung
        self.supported = supported
        self.pair = pair
        self.hardwareCost = hardwareCost
        self.reason = reason
        self.second = second
    }

    enum CodingKeys: String, CodingKey {
        case mode, range, rung, supported, pair, hardwareCost, reason, second
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        mode = try container.decode(CaptureMode.self, forKey: .mode)
        range = try container.decode(DynamicRange.self, forKey: .range)
        rung = try container.decode(Rung.self, forKey: .rung)
        supported = try container.decode(Bool.self, forKey: .supported)
        pair = try container.decodeIfPresent(FormatPair.self, forKey: .pair)
        hardwareCost = try container.decodeIfPresent(Double.self, forKey: .hardwareCost)
        reason = try container.decodeIfPresent(String.self, forKey: .reason)
        second = (try? container.decodeIfPresent(SecondSource.self, forKey: .second)) ?? .front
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

    /// The dual rows describe one pair of cameras: swap them when that pair is measured again.
    public mutating func replaceDual(_ dual: [CapabilityEntry], second: SecondSource) {
        entries = entries.filter { !($0.mode == .dual && $0.second == second) } + dual
    }

    /// Whether rows exist for the mode; the second source only matters for dual rows.
    public func hasEntries(mode: CaptureMode, second: SecondSource = .front) -> Bool {
        entries.contains { $0.mode == mode && (mode == .single || $0.second == second) }
    }

    public func entry(
        mode: CaptureMode,
        range: DynamicRange,
        rung: Rung,
        second: SecondSource = .front
    ) -> CapabilityEntry? {
        entries.first {
            $0.mode == mode && $0.range == range && $0.rung == rung && (mode == .single || $0.second == second)
        }
    }

    public func isSupported(
        mode: CaptureMode,
        range: DynamicRange,
        rung: Rung,
        second: SecondSource = .front
    ) -> Bool {
        entry(mode: mode, range: range, rung: rung, second: second)?.supported ?? false
    }

    public func supportsAny(mode: CaptureMode, range: DynamicRange, second: SecondSource = .front) -> Bool {
        entries.contains {
            $0.mode == mode && $0.range == range && $0.supported && (mode == .single || $0.second == second)
        }
    }

    public func isSelectable(_ settings: CaptureSettings, mode: CaptureMode, second: SecondSource = .front) -> Bool {
        settings.rungs().contains {
            isSupported(mode: mode, range: settings.dynamicRange, rung: $0, second: second)
        }
    }

    func first(
        _ settings: CaptureSettings,
        mode: CaptureMode,
        second: SecondSource,
        ceiling: ThermalCeiling
    ) -> CapabilityEntry? {
        for range in FormatSelector.ranges(for: settings.dynamicRange) {
            for rung in settings.rungs(ceiling: ceiling) {
                if let entry = entry(mode: mode, range: range, rung: rung, second: second), entry.supported {
                    return entry
                }
            }
        }
        return nil
    }

    public func resolve(
        _ settings: CaptureSettings,
        mode: CaptureMode,
        second: SecondSource = .front,
        ceiling: ThermalCeiling = .none
    ) -> Resolved? {
        if let entry = first(settings, mode: mode, second: second, ceiling: ceiling) {
            return Resolved(entry: entry, fellBack: entry.range != settings.dynamicRange)
        }
        let auto = CaptureSettings(dynamicRange: settings.dynamicRange)
        let relaxed = first(auto, mode: mode, second: second, ceiling: ceiling)
            ?? first(auto, mode: mode, second: second, ceiling: .none)
        if let entry = relaxed {
            return Resolved(entry: entry, fellBack: true)
        }
        return nil
    }
}
