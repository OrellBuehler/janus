import Foundation
@testable import JanusKit
import Testing

struct CaptureSettingsTests {
    @Test func settingMappingsToConcreteValues() {
        #expect(ResolutionSetting.allCases.map(\.resolution) == [nil, .uhd4k, .hd1080, .hd720])
        #expect(FrameRateSetting.allCases.map(\.frameRate) == [nil, 60, 30, 24])
    }

    @Test func autoSettingsLeaveOutTwentyFour() {
        let rungs = CaptureSettings(dynamicRange: .sdr).rungs()
        #expect(rungs == [
            Rung(.uhd4k, 60), Rung(.uhd4k, 30),
            Rung(.hd1080, 60), Rung(.hd1080, 30),
            Rung(.hd720, 60), Rung(.hd720, 30),
        ])
        #expect(!rungs.contains { $0.frameRate == 24 })
    }

    @Test func autoResolutionWithExplicitFrameRateFiltersFrameRate() {
        let sixty = CaptureSettings(frameRate: .fps60).rungs()
        #expect(sixty == [Rung(.uhd4k, 60), Rung(.hd1080, 60), Rung(.hd720, 60)])

        let twentyFour = CaptureSettings(frameRate: .fps24).rungs()
        #expect(twentyFour == [Rung(.uhd4k, 24), Rung(.hd1080, 24), Rung(.hd720, 24)])
    }

    @Test func explicitResolutionWithAutoFrameRate() {
        let rungs = CaptureSettings(resolution: .hd1080).rungs()
        #expect(rungs == [Rung(.hd1080, 60), Rung(.hd1080, 30)])
    }

    @Test func explicitBothYieldsExactlyOneRung() {
        #expect(CaptureSettings(resolution: .uhd4k, frameRate: .fps30).rungs() == [Rung(.uhd4k, 30)])
        #expect(CaptureSettings(resolution: .hd720, frameRate: .fps24).rungs() == [Rung(.hd720, 24)])
    }

    @Test func autoStaysInLadderOrder() {
        let rungs = CaptureSettings.auto.rungs()
        let positions = rungs.compactMap { Rung.ladder.firstIndex(of: $0) }
        #expect(positions == positions.sorted())
        #expect(rungs.first == Rung(.uhd4k, 60))
    }

    @Test func thermalCeilingFiltersFrameRate() {
        let rungs = CaptureSettings.auto.rungs(ceiling: ThermalCeiling(maxFrameRate: 30))
        #expect(rungs == [Rung(.uhd4k, 30), Rung(.hd1080, 30), Rung(.hd720, 30)])
    }

    @Test func thermalCeilingFiltersResolution() {
        let rungs = CaptureSettings.auto.rungs(ceiling: ThermalCeiling(maxResolution: .hd1080))
        #expect(rungs == [Rung(.hd1080, 60), Rung(.hd1080, 30), Rung(.hd720, 60), Rung(.hd720, 30)])
    }

    @Test func thermalCeilingCanEmptyAnExplicitSetting() {
        let settings = CaptureSettings(resolution: .uhd4k, frameRate: .fps60)
        #expect(settings.rungs(ceiling: ThermalCeiling(maxFrameRate: 30)).isEmpty)
        #expect(settings.rungs(ceiling: ThermalCeiling(maxResolution: .hd1080)).isEmpty)
        #expect(settings.rungs(ceiling: .none) == [Rung(.uhd4k, 60)])
    }

    @Test func ceilingStillAllowsExplicitTwentyFourWhenFrameRateIsCapped() {
        let rungs = CaptureSettings(frameRate: .fps24).rungs(ceiling: ThermalCeiling(maxFrameRate: 30))
        #expect(rungs == [Rung(.uhd4k, 24), Rung(.hd1080, 24), Rung(.hd720, 24)])
    }
}

struct AppSettingsTests {
    @Test func defaults() {
        let settings = AppSettings()
        #expect(settings.dual == .auto)
        #expect(settings.single == .auto)
        #expect(settings.mode == .dual)
        #expect(settings.singleCamera == .back)
        #expect(settings.saveMode == .composited)
        #expect(settings.defaultLayout == .pip)
        #expect(settings.mirrorFront)
    }

    @Test func captureSettingsAreKeptPerMode() {
        var settings = AppSettings()
        let dual = CaptureSettings(resolution: .hd1080, frameRate: .fps30, dynamicRange: .sdr)
        let single = CaptureSettings(resolution: .uhd4k, frameRate: .fps60, dynamicRange: .hlg)
        settings.setCapture(dual, for: .dual)
        settings.setCapture(single, for: .single)
        #expect(settings.capture(for: .dual) == dual)
        #expect(settings.capture(for: .single) == single)
        #expect(settings.dual == dual)
        #expect(settings.single == single)

        settings.setCapture(.auto, for: .dual)
        #expect(settings.capture(for: .dual) == .auto)
        #expect(settings.capture(for: .single) == single)
    }

    @Test func roundTripsThroughJSON() throws {
        var settings = AppSettings(
            dual: CaptureSettings(resolution: .hd1080, frameRate: .fps24, dynamicRange: .sdr),
            mode: .single,
            singleCamera: .front,
            saveMode: .twoFiles,
            defaultLayout: .topBottom,
            mirrorFront: false
        )
        settings.single = CaptureSettings(resolution: .uhd4k)
        let decoded = try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(settings))
        #expect(decoded == settings)
    }
}
