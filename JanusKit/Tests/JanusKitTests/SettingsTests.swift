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
            Rung(.uhd4k, 30), Rung(.hd1080, 30), Rung(.hd720, 30),
            Rung(.uhd4k, 60), Rung(.hd1080, 60), Rung(.hd720, 60),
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
        #expect(rungs == [Rung(.hd1080, 30), Rung(.hd1080, 60)])
    }

    @Test func theDefaultIsFourKThirtyInSDR() {
        #expect(CaptureSettings().rungs().first == Rung(.uhd4k, 30))
        #expect(CaptureSettings().dynamicRange == .sdr)
        #expect(CaptureSettings.auto.rungs() == [
            Rung(.uhd4k, 30), Rung(.hd1080, 30), Rung(.hd720, 30),
            Rung(.uhd4k, 60), Rung(.hd1080, 60), Rung(.hd720, 60),
        ])
    }

    @Test func explicitBothYieldsExactlyOneRung() {
        #expect(CaptureSettings(resolution: .uhd4k, frameRate: .fps30).rungs() == [Rung(.uhd4k, 30)])
        #expect(CaptureSettings(resolution: .hd720, frameRate: .fps24).rungs() == [Rung(.hd720, 24)])
    }

    @Test func anExplicitFrameRateStaysInLadderOrder() {
        let rungs = CaptureSettings(frameRate: .fps60).rungs()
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
        #expect(rungs == [Rung(.hd1080, 30), Rung(.hd720, 30), Rung(.hd1080, 60), Rung(.hd720, 60)])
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
        #expect(!settings.deleteFromPhotos)
        #expect(!settings.grid)
        #expect(!settings.level)
        #expect(settings.volumeButtons == .video)
        #expect(settings.selfTimer == .off)
        #expect(settings.sound == .everything)
        #expect(!settings.followFace)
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
            mirrorFront: false,
            deleteFromPhotos: true
        )
        settings.single = CaptureSettings(resolution: .uhd4k)
        let decoded = try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(settings))
        #expect(decoded == settings)
    }
}

struct ViewfinderSettingsTests {
    @Test func rawValuesAreStable() {
        #expect(VolumeButtonAction.allCases.map(\.rawValue) == ["video", "photo"])
    }

    @Test func roundTripsThroughJSON() throws {
        let settings = AppSettings(grid: true, level: true, volumeButtons: .photo, selfTimer: .ten)
        let decoded = try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(settings))
        #expect(decoded == settings)
    }

    @Test func settingsStoredBeforeThemAndUnknownValuesMeanTheDefaults() throws {
        let stored = AppSettings(grid: true, level: true, volumeButtons: .photo, selfTimer: .three)
        var object = try #require(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(stored)) as? [String: Any]
        )
        func decode() throws -> AppSettings {
            let data = try JSONSerialization.data(withJSONObject: object)
            return try JSONDecoder().decode(AppSettings.self, from: data)
        }
        object["volumeButtons"] = "zoom"
        object["selfTimer"] = "soon"
        #expect(try decode().volumeButtons == .video)
        #expect(try decode().selfTimer == .off)
        for key in ["grid", "level", "volumeButtons", "selfTimer"] {
            object[key] = nil
        }
        #expect(try decode() == AppSettings())
    }

    @Test(arguments: VolumeButtonAction.allCases)
    func theHardwareButtonsAreTheShutterWhileTheCamerasShow(action: VolumeButtonAction) {
        #expect(action.captures(camerasRun: true, isChoosingLayout: false, isRecording: false))
        #expect(action.captures(camerasRun: true, isChoosingLayout: false, isRecording: true))
        #expect(!action.captures(camerasRun: false, isChoosingLayout: false, isRecording: false))
        #expect(!action.captures(camerasRun: false, isChoosingLayout: true, isRecording: true))
        #expect(!action.captures(camerasRun: true, isChoosingLayout: true, isRecording: false))
    }

    @Test func underTheLayoutsTheyOnlyEndARecording() {
        #expect(VolumeButtonAction.video.captures(camerasRun: true, isChoosingLayout: true, isRecording: true))
        #expect(!VolumeButtonAction.photo.captures(camerasRun: true, isChoosingLayout: true, isRecording: true))
    }
}

struct SelfTimerSettingTests {
    private func stored(_ values: [String: Any]) throws -> AppSettings {
        var object = try #require(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(AppSettings(grid: true))) as? [String: Any]
        )
        object.merge(values) { $1 }
        return try JSONDecoder().decode(AppSettings.self, from: JSONSerialization.data(withJSONObject: object))
    }

    @Test func theMenuHasThePresetsUntilAWaitOfOnesOwnIsChosen() {
        var settings = AppSettings()
        #expect(settings.selfTimerChoices.map(\.seconds) == [0, 3, 5, 10])
        #expect(settings.selfTimerWheelStart.seconds == 15)
        settings.selfTimer = .five
        #expect(settings.customSelfTimer == nil)

        settings.selfTimer = SelfTimer(seconds: 25)
        #expect(settings.selfTimerChoices.map(\.seconds) == [0, 3, 5, 10, 25])
        #expect(settings.selfTimerWheelStart.seconds == 25)

        settings.selfTimer = SelfTimer(seconds: 7)
        #expect(settings.selfTimerChoices.map(\.seconds) == [0, 3, 5, 7, 10])
    }

    @Test func aWaitOfOnesOwnStaysWhileAnotherOneIsPickedAndAcrossLaunches() throws {
        var settings = AppSettings()
        settings.selfTimer = SelfTimer(seconds: 25)
        settings.selfTimer = .three
        let decoded = try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(settings))
        #expect(decoded == settings)
        #expect(decoded.selfTimer == .three)
        #expect(decoded.selfTimerChoices.map(\.seconds) == [0, 3, 5, 10, 25])
    }

    @Test func aPresetFromTheWheelLeavesTheWaitOfOnesOwn() {
        var settings = AppSettings()
        settings.selfTimer = SelfTimer(seconds: 25)
        settings.selfTimer = SelfTimer(seconds: 10)
        #expect(settings.selfTimer == .ten)
        #expect(settings.customSelfTimer == SelfTimer(seconds: 25))
    }

    /// Earlier versions read the selected wait as a number and fall back to off for one they do not know.
    @Test func theSecondsAreStoredAsANumber() throws {
        var settings = AppSettings()
        settings.selfTimer = SelfTimer(seconds: 25)
        let object = try #require(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(settings)) as? [String: Any]
        )
        #expect(object["selfTimer"] as? Int == 25)
        #expect(object["customSelfTimer"] as? Int == 25)
    }

    @Test(arguments: [(3, 3), (10, 10), (1, 1), (60, 60), (61, 60), (3600, 60), (0, 0), (-5, 0)])
    func storedSecondsStayWithinTheWheel(stored seconds: Int, read: Int) throws {
        #expect(try stored(["selfTimer": seconds]).selfTimer.seconds == read)
    }

    @Test func storedValuesThatAreNoWaitKeepTheOtherSettings() throws {
        for value in ["soon", 2.5, true] as [Any] {
            let settings = try stored(["selfTimer": value, "customSelfTimer": value])
            #expect(settings == AppSettings(grid: true))
        }
    }

    @Test func aPresetOrNothingIsNoWaitOfOnesOwn() throws {
        for seconds in [0, 3, 5, 10, -1] {
            #expect(try stored(["customSelfTimer": seconds]).customSelfTimer == nil)
        }
        #expect(try stored(["customSelfTimer": 90]).customSelfTimer == SelfTimer(seconds: 60))
    }

    @Test func aSelectedWaitAlwaysHasItsLine() throws {
        let settings = try stored(["selfTimer": 40, "customSelfTimer": 25])
        #expect(settings.customSelfTimer == SelfTimer(seconds: 40))
    }
}

struct StabilizationSettingTests {
    @Test func isOffUnlessSwitchedOn() throws {
        #expect(!AppSettings().stabilization)
        let settings = AppSettings(stabilization: true)
        var data = try JSONEncoder().encode(settings)
        #expect(try JSONDecoder().decode(AppSettings.self, from: data) == settings)

        var object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        object["stabilization"] = nil
        data = try JSONSerialization.data(withJSONObject: object)
        #expect(try JSONDecoder().decode(AppSettings.self, from: data) == AppSettings())
    }
}

struct VideoQualityTests {
    @Test func sliderPositionsRoundTrip() {
        #expect(VideoQuality.allCases.map(\.position) == [0, 0.25, 0.5, 0.75, 1])
        for quality in VideoQuality.allCases {
            #expect(VideoQuality(position: quality.position) == quality)
        }
        #expect(VideoQuality(position: 0.6) == .standard)
        #expect(VideoQuality(position: -1) == .smallest)
        #expect(VideoQuality(position: 2) == .highest)
    }

    @Test func missingOrUnknownStoredValuesMeanStandard() throws {
        var object = try #require(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(AppSettings(videoQuality: .high))) as? [String: Any]
        )
        func decode() throws -> VideoQuality {
            let data = try JSONSerialization.data(withJSONObject: object)
            return try JSONDecoder().decode(AppSettings.self, from: data).videoQuality
        }
        #expect(try decode() == .high)
        object["videoQuality"] = "extreme"
        #expect(try decode() == .standard)
        object["videoQuality"] = nil
        #expect(try decode() == .standard)
    }
}

struct SoundSourceTests {
    @Test func rawValuesAreStable() {
        #expect(SoundSource.allCases.map(\.rawValue) == ["everything", "frontAndBack"])
        #expect(SoundMix.allCases.map(\.rawValue) == ["follow", "front", "back", "both"])
    }

    @Test func missingOrUnknownStoredValuesMeanEverything() throws {
        var object = try #require(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(AppSettings(sound: .frontAndBack)))
                as? [String: Any]
        )
        func decode() throws -> SoundSource {
            let data = try JSONSerialization.data(withJSONObject: object)
            return try JSONDecoder().decode(AppSettings.self, from: data).sound
        }
        #expect(try decode() == .frontAndBack)
        object["sound"] = "surround"
        #expect(try decode() == .everything)
        object["sound"] = nil
        #expect(try decode() == .everything)
    }
}

struct SecondSourceTests {
    @Test func defaultsToTheFrontCamera() {
        #expect(AppSettings().secondSource == .front)
    }

    @Test func rawValuesAreStable() {
        #expect(SecondSource.allCases.map(\.rawValue) == ["front", "ultraWide", "telephoto", "same"])
    }

    @Test func onlyTheSameCameraNeedsNoSecondDevice() {
        #expect(SecondSource.allCases.filter { !$0.usesSecondCamera } == [.same])
    }

    @Test func onlyTheFrontCameraIsMirrored() {
        #expect(SecondSource.allCases.filter(\.isMirrored) == [.front])
    }

    @Test func theSameCameraIsTheBackOneUntilItIsSet() throws {
        var settings = AppSettings(secondSource: .same)
        #expect(settings.sameCamera == .back)
        #expect(settings.showsOneCameraTwice)
        settings.sameCamera = .front
        let data = try JSONEncoder().encode(settings)
        #expect(try JSONDecoder().decode(AppSettings.self, from: data).sameCamera == .front)
        var object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        object["sameCamera"] = nil
        let old = try JSONSerialization.data(withJSONObject: object)
        #expect(try JSONDecoder().decode(AppSettings.self, from: old).sameCamera == .back)
        settings.mode = .single
        #expect(!settings.showsOneCameraTwice)
    }

    @Test func roundTripsThroughJSON() throws {
        let settings = AppSettings(saveMode: .twoFiles, secondSource: .telephoto)
        let decoded = try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(settings))
        #expect(decoded == settings)
        #expect(decoded.secondSource == .telephoto)
    }

    @Test func storedSettingsWithoutTheFieldStillDecode() throws {
        let json = """
        {"dual":{"resolution":"hd1080","frameRate":"auto","dynamicRange":"sdr"},\
        "single":{"resolution":"auto","frameRate":"auto","dynamicRange":"hlg"},\
        "mode":"dual","singleCamera":"front","saveMode":"twoFiles","defaultLayout":"sideBySide",\
        "mirrorFront":false}
        """
        let decoded = try JSONDecoder().decode(AppSettings.self, from: Data(json.utf8))
        #expect(decoded.secondSource == .front)
        #expect(decoded.saveMode == .twoFiles)
        #expect(decoded.defaultLayout == .sideBySide)
        #expect(decoded.singleCamera == .front)
        #expect(decoded.dual.resolution == .hd1080)
        #expect(!decoded.mirrorFront)
    }

    @Test func followingTheFaceIsOffUntilItIsChosen() throws {
        let data = try JSONEncoder().encode(AppSettings(followFace: true))
        #expect(try JSONDecoder().decode(AppSettings.self, from: data).followFace)
        var object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        object["followFace"] = nil
        let old = try JSONSerialization.data(withJSONObject: object)
        #expect(try !JSONDecoder().decode(AppSettings.self, from: old).followFace)
    }

    @Test func theDigitalZoomIsOffUntilItIsChosen() throws {
        #expect(!AppSettings().digitalZoom)
        let data = try JSONEncoder().encode(AppSettings(digitalZoom: true))
        #expect(try JSONDecoder().decode(AppSettings.self, from: data).digitalZoom)
        var object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        object["digitalZoom"] = nil
        let old = try JSONSerialization.data(withJSONObject: object)
        #expect(try !JSONDecoder().decode(AppSettings.self, from: old).digitalZoom)
    }

    @Test func anUnknownStoredSecondSourceFallsBackToFront() throws {
        var object = try #require(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(AppSettings())) as? [String: Any]
        )
        object["secondSource"] = "periscope"
        let data = try JSONSerialization.data(withJSONObject: object)
        #expect(try JSONDecoder().decode(AppSettings.self, from: data).secondSource == .front)
    }

    @Test func photoSizeIsTheLargestWithinTheLimit() {
        let sizes = [3840 * 2160, 1920 * 1080, 4224 * 2376, 8064 * 6048]
        #expect(PhotoResolution.pick(from: sizes, limit: PhotoResolution.largest.pixelLimit) == 3)
        #expect(PhotoResolution.pick(from: sizes, limit: PhotoResolution.mp12.pixelLimit) == 2)
        #expect(PhotoResolution.pick(from: sizes, limit: PhotoResolution.mp8.pixelLimit) == 0)
        #expect(PhotoResolution.pick(from: sizes, limit: PhotoResolution.mp2.pixelLimit) == 1)
        #expect(PhotoResolution.pick(from: [3840 * 2160], limit: PhotoResolution.mp2.pixelLimit) == 0)
        #expect(PhotoResolution.pick(from: [], limit: nil) == nil)
    }

    @Test func photoSaveModeFollowsTheVideoOneUntilItIsSet() throws {
        #expect(AppSettings(saveMode: .twoFiles).photoSaveMode == .twoFiles)
        let old = """
        {"dual":{"resolution":"auto","frameRate":"auto","dynamicRange":"sdr"},\
        "single":{"resolution":"auto","frameRate":"auto","dynamicRange":"sdr"},\
        "mode":"dual","singleCamera":"back","saveMode":"twoFiles","defaultLayout":"pip","mirrorFront":true}
        """
        let decoded = try JSONDecoder().decode(AppSettings.self, from: Data(old.utf8))
        #expect(decoded.photoSaveMode == .twoFiles)
        #expect(decoded.photoResolution == .mp12)
        var settings = AppSettings(photoSaveMode: .twoFiles)
        #expect(settings.saveMode == .composited)
        settings.secondSource = .same
        #expect(settings.effectivePhotoSaveMode == .composited)
    }
}
