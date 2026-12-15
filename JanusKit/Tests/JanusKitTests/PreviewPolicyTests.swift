import Foundation
@testable import JanusKit
import Testing

struct PreviewPolicyTests {
    @Test func theCapIsTenEightyPAtThirty() {
        #expect(PreviewPolicy.maxResolution == .hd1080)
        #expect(PreviewPolicy.maxFrameRate == 30)
    }

    @Test(arguments: [
        (Rung(.uhd4k, 60), Rung(.hd1080, 30)),
        (Rung(.uhd4k, 30), Rung(.hd1080, 30)),
        (Rung(.uhd4k, 24), Rung(.hd1080, 24)),
        (Rung(.hd1080, 60), Rung(.hd1080, 30)),
        (Rung(.hd720, 60), Rung(.hd720, 30)),
    ])
    func targetsAboveTheCapAreLowered(target: Rung, preview: Rung) {
        #expect(PreviewPolicy.rung(for: target) == preview)
        #expect(PreviewPolicy.needsSwitch(for: target))
    }

    @Test(arguments: [Rung(.hd1080, 30), Rung(.hd1080, 24), Rung(.hd720, 30), Rung(.hd720, 24)])
    func targetsAtOrBelowTheCapStayAsTheyAre(target: Rung) {
        #expect(PreviewPolicy.rung(for: target) == target)
        #expect(!PreviewPolicy.needsSwitch(for: target))
    }

    @Test func everyPreviewRungIsOnTheLadderAndNeverAboveTheTarget() {
        for target in Rung.ladder {
            let preview = PreviewPolicy.rung(for: target)
            #expect(Rung.ladder.contains(preview))
            #expect(preview.resolution <= target.resolution)
            #expect(preview.frameRate <= target.frameRate)
            #expect(PreviewPolicy.rung(for: preview) == preview)
        }
    }

    @Test func aRungAsSettingsPlansExactlyThatRung() {
        for rung in Rung.ladder {
            for range in DynamicRange.allCases {
                #expect(CaptureSettings(rung: rung, dynamicRange: range).rungs() == [rung])
            }
        }
    }

    @Test func theLighterFormatIsPlannedThroughTheSelector() {
        let back = makeFormats([.hd720, .hd1080, .uhd4k], hlg: true)
        let front = makeFormats([.hd720, .hd1080])
        let target = Rung(.uhd4k, 60)
        let settings = CaptureSettings(rung: PreviewPolicy.rung(for: target), dynamicRange: .sdr)
        let single = FormatSelector.plan(settings: settings, mode: .single, back: back, front: front)
        #expect(single.map(\.rung) == [Rung(.hd1080, 30)])
        #expect(single.first?.pair.back?.resolution == .hd1080)
        let dual = FormatSelector.plan(settings: settings, mode: .dual, back: back, front: front)
        #expect(!dual.isEmpty)
        #expect(dual.allSatisfy { $0.rung == Rung(.hd1080, 30) && $0.pair.range == .sdr })
    }
}

struct LowPowerSettingTests {
    @Test func isOnByDefault() {
        #expect(AppSettings().lowPowerPreview)
    }

    @Test func roundTripsThroughJSON() throws {
        let settings = AppSettings(lowPowerPreview: false)
        let decoded = try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(settings))
        #expect(decoded == settings)
        #expect(!decoded.lowPowerPreview)
    }

    @Test func storedSettingsWithoutTheFieldKeepItOn() throws {
        var object = try #require(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(AppSettings())) as? [String: Any]
        )
        object["lowPowerPreview"] = nil
        let data = try JSONSerialization.data(withJSONObject: object)
        #expect(try JSONDecoder().decode(AppSettings.self, from: data).lowPowerPreview)
    }
}
