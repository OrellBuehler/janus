import Foundation
@testable import JanusKit
import Testing

private let now = Date(timeIntervalSince1970: 1_790_000_000)

private func position(
    latitude: Double = 47.3769,
    longitude: Double = 8.5417,
    accuracy: Double = 5,
    altitude: Double? = nil,
    age: TimeInterval = 0
) -> Position {
    Position(
        latitude: latitude,
        longitude: longitude,
        accuracy: accuracy,
        altitude: altitude,
        time: now.addingTimeInterval(-age)
    )
}

struct PositionTextTests {
    @Test(arguments: [
        (47.3769, 8.5417, "+47.3769+008.5417/"),
        (-33.8688, 151.2093, "-33.8688+151.2093/"),
        (37.3318, -122.0312, "+37.3318-122.0312/"),
        (-0.5, -0.25, "-00.5000-000.2500/"),
        (8.5, 180, "+08.5000+180.0000/"),
        (0, 0, "+00.0000+000.0000/"),
    ])
    func writesSignAndDigits(latitude: Double, longitude: Double, text: String) {
        #expect(position(latitude: latitude, longitude: longitude).iso6709 == text)
    }

    @Test func addsTheAltitudeWithItsSign() {
        #expect(position(altitude: 408).iso6709 == "+47.3769+008.5417+408.000/")
        #expect(position(altitude: -3.25).iso6709 == "+47.3769+008.5417-3.250/")
        #expect(position(altitude: 0).iso6709 == "+47.3769+008.5417+0.000/")
    }

    @Test func keepsAnAltitudeOnlyWithAVerticalAccuracy() {
        #expect(Position.altitude(408, verticalAccuracy: 3) == 408)
        #expect(Position.altitude(408, verticalAccuracy: 0) == nil)
        #expect(Position.altitude(408, verticalAccuracy: -1) == nil)
        #expect(Position.altitude(.nan, verticalAccuracy: 3) == nil)
    }

    @Test func splitsSignsAndTheUTCStampForPhotos() {
        let south = position(latitude: -1, longitude: -1)
        #expect(south.latitudeReference == "S")
        #expect(south.longitudeReference == "W")
        #expect(position().latitudeReference == "N")
        #expect(position().longitudeReference == "E")
        var fix = position()
        fix.time = Date(timeIntervalSince1970: 1_767_323_045)
        #expect(fix.utcStamp.date == "2026:01:02")
        #expect(fix.utcStamp.time == "03:04:05")
    }
}

struct PositionPolicyTests {
    @Test func takesAnAccurateFixForFiveMinutes() {
        #expect(PositionPolicy.isUsable(position(), at: now))
        #expect(PositionPolicy.isUsable(position(age: 299), at: now))
        #expect(!PositionPolicy.isUsable(position(age: 301), at: now))
        // A clock a few seconds ahead is no reason to lose the place, a fix from far in the future is one.
        #expect(PositionPolicy.isUsable(position(age: -4), at: now))
        #expect(!PositionPolicy.isUsable(position(age: -60), at: now))
    }

    @Test func takesACoarseFixForLonger() {
        #expect(PositionPolicy.isUsable(position(accuracy: 4000, age: 900), at: now))
        #expect(PositionPolicy.isUsable(position(accuracy: 4000, age: 1199), at: now))
        #expect(!PositionPolicy.isUsable(position(accuracy: 4000, age: 1201), at: now))
        #expect(!PositionPolicy.isUsable(position(accuracy: 1000, age: 900), at: now))
    }

    @Test(arguments: [-1.0, 20001, .infinity, .nan])
    func refusesAnAccuracyThatSaysNothing(accuracy: Double) {
        #expect(!PositionPolicy.isUsable(position(accuracy: accuracy), at: now))
    }

    @Test(arguments: [(90.5, 0.0), (-91, 0), (0, 180.5), (0, -181), (.nan, 0), (0, .infinity)])
    func refusesPlacesThatDoNotExist(latitude: Double, longitude: Double) {
        #expect(!PositionPolicy.isUsable(position(latitude: latitude, longitude: longitude), at: now))
    }
}

struct PositionStorageTests {
    @Test func isOffUnlessSwitchedOn() throws {
        #expect(!AppSettings().location)
        let settings = AppSettings(location: true)
        var data = try JSONEncoder().encode(settings)
        #expect(try JSONDecoder().decode(AppSettings.self, from: data) == settings)

        var object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        object["location"] = nil
        data = try JSONSerialization.data(withJSONObject: object)
        #expect(try JSONDecoder().decode(AppSettings.self, from: data) == AppSettings())
    }

    @Test func travelsInTheSidecarAndMayBeMissing() throws {
        var sidecar = Sidecar(
            canvas: Canvas(width: 1080, height: 1920),
            dynamicRange: .sdr,
            frameRate: 30,
            files: SidecarFiles(back: "a.mov", front: "b.mov"),
            layoutEvents: [],
            location: position(altitude: 408)
        )
        #expect(try Sidecar.decode(sidecar.encoded()).location == position(altitude: 408))

        sidecar.location = nil
        let data = try sidecar.encoded()
        let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(object["location"] == nil)
        #expect(try Sidecar.decode(data).location == nil)
    }

    @Test func anUnreadablePlaceDoesNotLoseTheRecording() throws {
        let sidecar = Sidecar(
            canvas: Canvas(width: 1080, height: 1920),
            dynamicRange: .sdr,
            frameRate: 30,
            files: SidecarFiles(back: "a.mov", front: "b.mov"),
            layoutEvents: [],
            location: position()
        )
        var object = try #require(JSONSerialization.jsonObject(with: sidecar.encoded()) as? [String: Any])
        object["location"] = ["latitude": "north"]
        let decoded = try Sidecar.decode(JSONSerialization.data(withJSONObject: object))
        #expect(decoded.location == nil)
        #expect(decoded.files == sidecar.files)
    }
}
