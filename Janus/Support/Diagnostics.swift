import Foundation
import JanusKit
import UIKit

/// The only log there is without a Mac: shown and exported in Settings.
final class Diagnostics: @unchecked Sendable {
    static let shared = Diagnostics()

    private let lock = NSLock()
    private var ring = EventRing()
    private var counters: [String: Int] = [:]
    private var table = CapabilityTable()
    private var formats: [CameraPosition: [FormatDescriptor]] = [:]
    private var active: CapabilityEntry?
    private var stabilized: [CameraPosition]?
    private var multiCam = false

    func log(_ category: String, _ message: String) {
        lock.withLock { ring.append(DiagnosticsEvent(category: category, message: message)) }
    }

    func count(_ key: String, by amount: Int = 1) {
        lock.withLock { counters[key, default: 0] += amount }
    }

    func set(table: CapabilityTable, back: [FormatDescriptor], front: [FormatDescriptor], multiCam: Bool) {
        lock.withLock {
            self.table = table
            formats = [.back: back, .front: front]
            self.multiCam = multiCam
        }
    }

    func set(active: CapabilityEntry?) {
        lock.withLock { self.active = active }
    }

    /// The cameras the running format stabilizes; nil while stabilization is switched off.
    func set(stabilized: Set<CameraPosition>?) {
        lock.withLock { self.stabilized = stabilized.map { set in CameraPosition.allCases.filter(set.contains) } }
    }

    var events: [DiagnosticsEvent] {
        lock.withLock { ring.events }
    }

    var capabilities: CapabilityTable {
        lock.withLock { table }
    }

    var activeEntry: CapabilityEntry? {
        lock.withLock { active }
    }

    var allCounters: [String: Int] {
        lock.withLock { counters }
    }

    static var deviceModel: String {
        var size = 0
        sysctlbyname("hw.machine", nil, &size, nil, 0)
        var machine = [CChar](repeating: 0, count: size)
        sysctlbyname("hw.machine", &machine, &size, nil, 0)
        return String(decoding: machine.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    func report() -> DiagnosticsReport {
        let info = Bundle.main.infoDictionary
        let system = ProcessInfo.processInfo.operatingSystemVersionString
        return lock.withLock {
            DiagnosticsReport(
                appVersion: info?["CFBundleShortVersionString"] as? String ?? "?",
                build: info?["CFBundleVersion"] as? String ?? "?",
                device: Diagnostics.deviceModel,
                system: system,
                multiCamSupported: multiCam,
                capabilities: table,
                backFormats: formats[.back] ?? [],
                frontFormats: formats[.front] ?? [],
                active: active,
                counters: counters,
                events: ring.events,
                stabilized: stabilized
            )
        }
    }
}
