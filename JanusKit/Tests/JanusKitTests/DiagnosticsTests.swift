import Foundation
@testable import JanusKit
import Testing

private func event(_ number: Int) -> DiagnosticsEvent {
    DiagnosticsEvent(time: Date(timeIntervalSince1970: Double(number)), category: "test", message: "event \(number)")
}

private func makeReport(active: CapabilityEntry? = nil, events: [DiagnosticsEvent] = []) -> DiagnosticsReport {
    let pair = FormatPair(back: makeFormat(0, .uhd4k), front: makeFormat(1, .hd1080), frameRate: 30, range: .sdr)
    return DiagnosticsReport(
        appVersion: "1.2.3",
        build: "45",
        device: "iPhone17,1",
        system: "iOS 26.0",
        multiCamSupported: true,
        capabilities: CapabilityTable(entries: [
            CapabilityEntry(mode: .dual, range: .sdr, rung: Rung(.uhd4k, 30), supported: true, pair: pair),
            CapabilityEntry(mode: .dual, range: .hlg, rung: Rung(.uhd4k, 60), supported: false, reason: "no pair"),
        ]),
        backFormats: [makeFormat(0, .uhd4k, depth: .ten, hlg: true, fov: 78.5)],
        frontFormats: [makeFormat(1, .hd1080)],
        active: active,
        counters: ["thermalWarnings": 2, "droppedFrames": 14],
        events: events
    )
}

struct EventRingTests {
    @Test func startsEmpty() {
        #expect(EventRing().events.isEmpty)
    }

    @Test func keepsEverythingBelowCapacity() {
        var ring = EventRing(capacity: 5)
        for number in 0 ..< 3 {
            ring.append(event(number))
        }
        #expect(ring.events == [event(0), event(1), event(2)])
    }

    @Test func keepsExactlyCapacityEvents() {
        var ring = EventRing(capacity: 3)
        for number in 0 ..< 3 {
            ring.append(event(number))
        }
        #expect(ring.events == [event(0), event(1), event(2)])
    }

    @Test func keepsOnlyTheNewestCapacityEventsInOrder() {
        var ring = EventRing(capacity: 3)
        for number in 0 ..< 10 {
            ring.append(event(number))
        }
        #expect(ring.events == [event(7), event(8), event(9)])
    }

    @Test func capacityOfOneKeepsTheLatest() {
        var ring = EventRing(capacity: 1)
        ring.append(event(1))
        ring.append(event(2))
        #expect(ring.events == [event(2)])
    }

    @Test func capacityOfZeroKeepsNothing() {
        var ring = EventRing(capacity: 0)
        ring.append(event(1))
        ring.append(event(2))
        #expect(ring.events.isEmpty)
    }

    @Test func defaultCapacityIsFiveHundred() {
        var ring = EventRing()
        for number in 0 ..< 1200 {
            ring.append(event(number))
        }
        #expect(ring.events.count == 500)
        #expect(ring.events.first == event(700))
        #expect(ring.events.last == event(1199))
    }

    @Test func neverExceedsCapacityWhileFilling() {
        var ring = EventRing(capacity: 4)
        for number in 0 ..< 50 {
            ring.append(event(number))
            #expect(ring.events.count == min(number + 1, 4))
            #expect(ring.events.last == event(number))
        }
    }

    @Test func eventDefaultsToNow() {
        let before = Date()
        let created = DiagnosticsEvent(category: "x", message: "y")
        #expect(created.time >= before)
        #expect(created.time <= Date())
    }
}

struct DiagnosticsReportTests {
    @Test func encodedIsValidJSON() throws {
        let data = try makeReport(events: [event(1), event(2)]).encoded()
        let object = try JSONSerialization.jsonObject(with: data)
        #expect(object is [String: Any])
    }

    @Test func encodesAllTopLevelFields() throws {
        let entry = CapabilityEntry(mode: .dual, range: .sdr, rung: Rung(.uhd4k, 30), supported: true)
        let data = try makeReport(active: entry, events: [event(1)]).encoded()
        let root = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(root["appVersion"] as? String == "1.2.3")
        #expect(root["build"] as? String == "45")
        #expect(root["device"] as? String == "iPhone17,1")
        #expect(root["system"] as? String == "iOS 26.0")
        #expect(root["multiCamSupported"] as? Bool == true)
        #expect(root["active"] is [String: Any])
        #expect((root["backFormats"] as? [Any])?.count == 1)
        #expect((root["frontFormats"] as? [Any])?.count == 1)
        #expect((root["events"] as? [Any])?.count == 1)

        let capabilities = try #require(root["capabilities"] as? [String: Any])
        #expect((capabilities["entries"] as? [Any])?.count == 2)

        let counters = try #require(root["counters"] as? [String: Int])
        #expect(counters == ["thermalWarnings": 2, "droppedFrames": 14])
    }

    @Test func missingActiveEntryIsOmitted() throws {
        let root = try #require(try JSONSerialization.jsonObject(with: makeReport().encoded()) as? [String: Any])
        #expect(root["active"] == nil)
        #expect((root["events"] as? [Any])?.isEmpty == true)
    }

    @Test func eventsEncodeDatesAsISO8601() throws {
        let report = makeReport(events: [event(0), event(1_800_000_000)])
        let root = try #require(try JSONSerialization.jsonObject(with: report.encoded()) as? [String: Any])
        let events = try #require(root["events"] as? [[String: Any]])
        #expect(events[0]["time"] as? String == "1970-01-01T00:00:00Z")
        #expect(events[1]["time"] as? String == "2027-01-15T08:00:00Z")
        #expect(events[0]["category"] as? String == "test")
        #expect(events[0]["message"] as? String == "event 0")
    }

    @Test func encodingIsDeterministic() throws {
        let report = makeReport(events: [event(1), event(2)])
        #expect(try report.encoded() == report.encoded())
    }

    @Test func decodesBackWithTheMatchingDateStrategy() throws {
        let entry = CapabilityEntry(mode: .single, range: .hlg, rung: Rung(.hd1080, 60), supported: true)
        let report = makeReport(active: entry, events: [event(10), event(20)])
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(DiagnosticsReport.self, from: report.encoded())
        #expect(decoded.appVersion == report.appVersion)
        #expect(decoded.build == report.build)
        #expect(decoded.device == report.device)
        #expect(decoded.system == report.system)
        #expect(decoded.multiCamSupported == report.multiCamSupported)
        #expect(decoded.capabilities == report.capabilities)
        #expect(decoded.backFormats == report.backFormats)
        #expect(decoded.frontFormats == report.frontFormats)
        #expect(decoded.active == report.active)
        #expect(decoded.counters == report.counters)
        #expect(decoded.events == report.events)
    }

    @Test func largeEventListsStayValidJSON() throws {
        var ring = EventRing()
        for number in 0 ..< 800 {
            ring.append(event(number))
        }
        let data = try makeReport(events: ring.events).encoded()
        let root = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect((root["events"] as? [Any])?.count == 500)
    }

    @Test func specialCharactersSurviveEncoding() throws {
        let tricky = DiagnosticsEvent(
            time: Date(timeIntervalSince1970: 0),
            category: "quote\"slash\\",
            message: "line1\nline2 \u{1F4F7} tab\t"
        )
        let data = try makeReport(events: [tricky]).encoded()
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        #expect(try decoder.decode(DiagnosticsReport.self, from: data).events == [tricky])
    }
}
