import Foundation

public struct DiagnosticsEvent: Codable, Hashable, Sendable {
    public var time: Date
    public var category: String
    public var message: String

    public init(time: Date = Date(), category: String, message: String) {
        self.time = time
        self.category = category
        self.message = message
    }
}

public struct DiagnosticsReport: Codable, Sendable {
    public var appVersion: String
    public var build: String
    public var device: String
    public var system: String
    public var multiCamSupported: Bool
    public var capabilities: CapabilityTable
    public var backFormats: [FormatDescriptor]
    public var frontFormats: [FormatDescriptor]
    public var active: CapabilityEntry?
    public var counters: [String: Int]
    public var events: [DiagnosticsEvent]
    /// The cameras that run stabilized; nil while stabilization is switched off.
    public var stabilized: [CameraPosition]?

    public init(
        appVersion: String,
        build: String,
        device: String,
        system: String,
        multiCamSupported: Bool,
        capabilities: CapabilityTable,
        backFormats: [FormatDescriptor],
        frontFormats: [FormatDescriptor],
        active: CapabilityEntry?,
        counters: [String: Int],
        events: [DiagnosticsEvent],
        stabilized: [CameraPosition]? = nil
    ) {
        self.appVersion = appVersion
        self.build = build
        self.device = device
        self.system = system
        self.multiCamSupported = multiCamSupported
        self.capabilities = capabilities
        self.backFormats = backFormats
        self.frontFormats = frontFormats
        self.active = active
        self.counters = counters
        self.events = events
        self.stabilized = stabilized
    }

    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(self)
    }
}

public struct EventRing: Sendable {
    public private(set) var events: [DiagnosticsEvent] = []
    let capacity: Int

    public init(capacity: Int = 500) {
        self.capacity = capacity
    }

    public mutating func append(_ event: DiagnosticsEvent) {
        events.append(event)
        if events.count > capacity {
            events.removeFirst(events.count - capacity)
        }
    }
}
