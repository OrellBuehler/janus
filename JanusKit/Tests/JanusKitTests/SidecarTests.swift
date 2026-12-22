import Foundation
@testable import JanusKit
import Testing

private func makeSidecar(
    events: [LayoutEvent]? = nil,
    mirrorFront: Bool = true,
    frameRate: Int? = 30,
    range: DynamicRange = .hlg
) -> Sidecar {
    var swapped = LayoutState.preset(.sideBySide, primary: .front, canvasAspect: portraitAspect)
    swapped.setDivider(0.4)
    swapped.zoomCrop(paneAt: 1, scale: 1.5)
    swapped.panes[1].cropCenter = LayoutPoint(x: 0.625, y: 0.25)
    let layoutEvents = events ?? [
        LayoutEvent(time: 0, layout: .preset(.pip, primary: .back, canvasAspect: portraitAspect)),
        LayoutEvent(time: 1.5, layout: swapped),
        LayoutEvent(time: 4.25, layout: .preset(.topBottom, primary: .back, canvasAspect: portraitAspect)),
    ]
    return Sidecar(
        canvas: Canvas(width: 2160, height: 3840),
        dynamicRange: range,
        frameRate: frameRate,
        mirrorFront: mirrorFront,
        files: SidecarFiles(back: "REC_0001_back.mov", front: "REC_0001_front.mov"),
        layoutEvents: layoutEvents
    )
}

private func jsonObject(_ data: Data) throws -> [String: Any] {
    try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
}

private func decodeSidecar(_ json: String) throws -> Sidecar {
    try Sidecar.decode(Data(json.utf8))
}

private let paneJSON = """
{"camera":"back","frame":{"x":0,"y":0,"width":1,"height":1},"zIndex":0,"cornerRadius":0,\
"cropZoom":1,"cropCenter":{"x":0.5,"y":0.5}}
"""

private func sidecarJSON(version: Int = 1, includeMirror: Bool = true, mirrorValue: Bool = false) -> String {
    let mirror = includeMirror ? "\"mirrorFront\": \(mirrorValue)," : ""
    return """
    {
      "version": \(version),
      "canvas": {"width": 1080, "height": 1920},
      "dynamicRange": "sdr",
      "frameRate": 60,
      \(mirror)
      "files": {"back": "REC_0007_back.mov", "front": "REC_0007_front.mov"},
      "layoutEvents": [
        {"time": 0, "layout": {"preset": "pip", "primary": "back", "panes": [\(paneJSON)]}},
        {"time": 2.5, "layout": {"preset": "sideBySide", "primary": "front", "panes": [\(paneJSON)]}},
        {"time": 5, "layout": {"preset": "topBottom", "primary": "back", "panes": []}}
      ]
    }
    """
}

struct SidecarCodingTests {
    @Test func currentVersionIsOne() {
        #expect(Sidecar.currentVersion == 1)
        #expect(makeSidecar().version == 1)
    }

    @Test func roundTripsThroughJSON() throws {
        let sidecar = makeSidecar()
        let decoded = try Sidecar.decode(sidecar.encoded())
        #expect(decoded == sidecar)
    }

    @Test(arguments: [true, false], [DynamicRange.sdr, .hlg])
    func roundTripsMirrorFrontAndRange(mirror: Bool, range: DynamicRange) throws {
        let sidecar = makeSidecar(mirrorFront: mirror, range: range)
        let decoded = try Sidecar.decode(sidecar.encoded())
        #expect(decoded.mirrorFront == mirror)
        #expect(decoded.dynamicRange == range)
    }

    @Test func roundTripsMissingFrameRate() throws {
        let sidecar = makeSidecar(frameRate: nil)
        let decoded = try Sidecar.decode(sidecar.encoded())
        #expect(decoded.frameRate == nil)
        #expect(decoded == sidecar)
    }

    @Test func encodedJSONHasTheDocumentedShape() throws {
        let sidecar = makeSidecar()
        let root = try jsonObject(sidecar.encoded())

        #expect(root["version"] as? Int == 1)
        #expect(root["dynamicRange"] as? String == "hlg")
        #expect(root["frameRate"] as? Int == 30)
        #expect(root["mirrorFront"] as? Bool == true)

        let canvas = try #require(root["canvas"] as? [String: Any])
        #expect(canvas["width"] as? Int == 2160)
        #expect(canvas["height"] as? Int == 3840)

        let files = try #require(root["files"] as? [String: Any])
        #expect(files["back"] as? String == "REC_0001_back.mov")
        #expect(files["front"] as? String == "REC_0001_front.mov")

        let events = try #require(root["layoutEvents"] as? [[String: Any]])
        #expect(events.count == 3)
        #expect(events[0]["time"] as? Double == 0)
        #expect(events[1]["time"] as? Double == 1.5)
        #expect(events[2]["time"] as? Double == 4.25)

        let layout = try #require(events[0]["layout"] as? [String: Any])
        #expect(layout["preset"] as? String == "pip")
        #expect(layout["primary"] as? String == "back")
        let panes = try #require(layout["panes"] as? [[String: Any]])
        #expect(panes.count == 2)
        #expect(panes[0]["camera"] as? String == "back")
        let frame = try #require(panes[0]["frame"] as? [String: Any])
        #expect(Set(frame.keys) == ["x", "y", "width", "height"])
        let cropCenter = try #require(panes[0]["cropCenter"] as? [String: Any])
        #expect(Set(cropCenter.keys) == ["x", "y"])
        #expect(Set(panes[0].keys) == ["camera", "frame", "zIndex", "cornerRadius", "cropZoom", "cropCenter"])
    }

    @Test func topLevelKeysAreExactlyTheDocumentedOnes() throws {
        let root = try jsonObject(makeSidecar().encoded())
        #expect(Set(root.keys) == [
            "version",
            "canvas",
            "dynamicRange",
            "frameRate",
            "mirrorFront",
            "files",
            "layoutEvents",
        ])
    }

    @Test func absentFrameRateIsOmittedFromJSON() throws {
        let root = try jsonObject(makeSidecar(frameRate: nil).encoded())
        #expect(root["frameRate"] == nil)
    }

    @Test func presetAndCameraRawValuesAreStable() throws {
        let events = LayoutPreset.allCases.enumerated().map { index, preset in
            LayoutEvent(time: Double(index), layout: .preset(preset, primary: index == 1 ? .front : .back))
        }
        let root = try jsonObject(makeSidecar(events: events).encoded())
        let jsonEvents = try #require(root["layoutEvents"] as? [[String: Any]])
        let presets = try jsonEvents.map { try #require(($0["layout"] as? [String: Any])?["preset"] as? String) }
        #expect(presets == ["pip", "sideBySide", "topBottom"])
        let primaries = try jsonEvents.map { try #require(($0["layout"] as? [String: Any])?["primary"] as? String) }
        #expect(primaries == ["back", "front", "back"])
        #expect(LayoutPreset.allCases.map(\.rawValue) == ["pip", "sideBySide", "topBottom"])
        #expect(DynamicRange.allCases.map(\.rawValue) == ["sdr", "hlg"])
    }

    @Test func encodingIsDeterministic() throws {
        let sidecar = makeSidecar()
        #expect(try sidecar.encoded() == sidecar.encoded())
    }

    @Test func decodesHandWrittenJSON() throws {
        let sidecar = try decodeSidecar(sidecarJSON())
        #expect(sidecar.version == 1)
        #expect(sidecar.canvas == Canvas(width: 1080, height: 1920))
        #expect(sidecar.dynamicRange == .sdr)
        #expect(sidecar.frameRate == 60)
        #expect(sidecar.mirrorFront == false)
        #expect(sidecar.files == SidecarFiles(back: "REC_0007_back.mov", front: "REC_0007_front.mov"))
        #expect(sidecar.layoutEvents.map(\.time) == [0, 2.5, 5])
        #expect(sidecar.layoutEvents.map(\.layout.preset) == [.pip, .sideBySide, .topBottom])
        #expect(sidecar.layoutEvents.map(\.layout.primary) == [.back, .front, .back])
        #expect(sidecar.layoutEvents[0].layout.panes == [Pane(camera: .back, frame: .full)])
        #expect(sidecar.layoutEvents[2].layout.panes.isEmpty)
    }

    @Test func decodesHandWrittenJSONWithoutMirrorFront() throws {
        let sidecar = try decodeSidecar(sidecarJSON(includeMirror: false))
        #expect(sidecar.mirrorFront == true)
        #expect(sidecar.layoutEvents.count == 3)
    }

    @Test func decodesHandWrittenJSONWithoutFrameRate() throws {
        let json = """
        {"version":1,"canvas":{"width":1920,"height":1080},"dynamicRange":"hlg",
         "files":{"back":"a.mov","front":"b.mov"},"layoutEvents":[]}
        """
        let sidecar = try decodeSidecar(json)
        #expect(sidecar.frameRate == nil)
        #expect(sidecar.mirrorFront == true)
        #expect(sidecar.layoutEvents.isEmpty)
    }

    @Test func rejectsNewerVersions() {
        for version in [2, 3, 99] {
            #expect(throws: DecodingError.self) { try decodeSidecar(sidecarJSON(version: version)) }
        }
    }

    @Test func rejectsNewerVersionsEvenWhenTheRestIsUnreadable() {
        #expect(throws: DecodingError.self) { try decodeSidecar("{\"version\": 2}") }
    }

    @Test func acceptsOlderVersions() throws {
        #expect(try decodeSidecar(sidecarJSON(version: 0)).version == 0)
        #expect(try decodeSidecar(sidecarJSON(version: 1)).version == 1)
    }

    @Test func rejectsMissingRequiredKeys() {
        #expect(throws: DecodingError.self) { try decodeSidecar("{}") }
        #expect(throws: DecodingError.self) {
            try decodeSidecar("""
            {"version":1,"dynamicRange":"sdr","files":{"back":"a","front":"b"},"layoutEvents":[]}
            """)
        }
    }

    @Test func rejectsUnknownRawValues() {
        #expect(throws: DecodingError.self) {
            try decodeSidecar(sidecarJSON().replacingOccurrences(of: "\"sdr\"", with: "\"dolby\""))
        }
        #expect(throws: DecodingError.self) {
            try decodeSidecar(sidecarJSON().replacingOccurrences(of: "\"sideBySide\"", with: "\"grid\""))
        }
    }

    @Test func rejectsGarbageData() {
        #expect(throws: (any Error).self) { try Sidecar.decode(Data("not json".utf8)) }
        #expect(throws: (any Error).self) { try Sidecar.decode(Data()) }
    }
}

struct SidecarLookupTests {
    private func sidecar() -> Sidecar {
        makeSidecar()
    }

    @Test func returnsTheLayoutInForceAtATime() {
        let sidecar = sidecar()
        let pip = sidecar.layoutEvents[0].layout
        let sideBySide = sidecar.layoutEvents[1].layout
        let topBottom = sidecar.layoutEvents[2].layout

        #expect(sidecar.timeline.layout(at: 0) == pip)
        #expect(sidecar.timeline.layout(at: 1.49) == pip)
        #expect(sidecar.timeline.layout(at: 1.5) == sideBySide)
        #expect(sidecar.timeline.layout(at: 3) == sideBySide)
        #expect(sidecar.timeline.layout(at: 4.25) == topBottom)
        #expect(sidecar.timeline.layout(at: 1000) == topBottom)
    }

    @Test func timesBeforeTheFirstEventUseTheFirstLayout() {
        let sidecar = sidecar()
        #expect(sidecar.timeline.layout(at: -1) == sidecar.layoutEvents[0].layout)
    }

    @Test func singleEventCoversEverything() {
        let layout = LayoutState.preset(.topBottom)
        let sidecar = makeSidecar(events: [LayoutEvent(time: 0, layout: layout)])
        #expect(sidecar.timeline.layout(at: 0) == layout)
        #expect(sidecar.timeline.layout(at: 600) == layout)
    }

    @Test func lookupSurvivesTheRoundTrip() throws {
        let original = sidecar()
        let decoded = try Sidecar.decode(original.encoded())
        for time in stride(from: 0.0, through: 6.0, by: 0.25) {
            #expect(decoded.timeline.layout(at: time) == original.timeline.layout(at: time), "t=\(time)")
        }
    }
}

struct LayoutEventLogTests {
    private let pip = LayoutState.preset(.pip)
    private let sideBySide = LayoutState.preset(.sideBySide)
    private let topBottom = LayoutState.preset(.topBottom)

    private func frameIndex(_ time: Double, fps: Int) -> Int {
        Int((time * Double(fps) + 1e-6).rounded(.down))
    }

    @Test func startsWithAnEventAtTimeZero() {
        let log = LayoutEventLog(frameRate: 30, initial: pip)
        #expect(log.events == [LayoutEvent(time: 0, layout: pip)])
    }

    @Test func skipsUnchangedLayouts() {
        var log = LayoutEventLog(frameRate: 30, initial: pip)
        log.record(pip, at: 0)
        log.record(pip, at: 1)
        log.record(pip, at: 10)
        #expect(log.events.count == 1)

        log.record(sideBySide, at: 2)
        log.record(sideBySide, at: 3)
        log.record(sideBySide, at: 4)
        #expect(log.events.count == 2)
    }

    @Test func appendsAnEventForALaterFrame() {
        var log = LayoutEventLog(frameRate: 30, initial: pip)
        log.record(sideBySide, at: 1.0)
        log.record(topBottom, at: 2.5)
        #expect(log.events == [
            LayoutEvent(time: 0, layout: pip),
            LayoutEvent(time: 1.0, layout: sideBySide),
            LayoutEvent(time: 2.5, layout: topBottom),
        ])
    }

    @Test func consecutiveFramesGetSeparateEvents() {
        var log = LayoutEventLog(frameRate: 30, initial: pip)
        log.record(sideBySide, at: 1.0)
        log.record(topBottom, at: 1.0 + 1.0 / 30.0)
        #expect(log.events.map(\.layout) == [pip, sideBySide, topBottom])
    }

    @Test func changesWithinOneFrameCollapseToTheLast() {
        var log = LayoutEventLog(frameRate: 30, initial: pip)
        log.record(sideBySide, at: 1.0)
        log.record(topBottom, at: 1.005)
        log.record(sideBySide, at: 1.010)
        log.record(topBottom, at: 1.020)
        #expect(log.events.count == 2)
        #expect(log.events[1].layout == topBottom)
        #expect(log.events[1].time == 1.0)
    }

    @Test func changesInTheInitialFrameReplaceTheInitialEventKeepingTimeZero() {
        var log = LayoutEventLog(frameRate: 30, initial: pip)
        log.record(sideBySide, at: 0.01)
        #expect(log.events == [LayoutEvent(time: 0, layout: sideBySide)])
        log.record(topBottom, at: 0.02)
        #expect(log.events == [LayoutEvent(time: 0, layout: topBottom)])
    }

    @Test func changingAndRevertingWithinOneFrameLeavesNoRedundantEvent() {
        var log = LayoutEventLog(frameRate: 30, initial: pip)
        log.record(sideBySide, at: 1.0)
        log.record(pip, at: 1.01)
        #expect(log.events == [LayoutEvent(time: 0, layout: pip)])

        log.record(sideBySide, at: 2.0)
        log.record(topBottom, at: 2.34)
        log.record(sideBySide, at: 2.345)
        #expect(log.events == [LayoutEvent(time: 0, layout: pip), LayoutEvent(time: 2.0, layout: sideBySide)])
    }

    @Test func neverStoresTwoConsecutiveIdenticalLayouts() throws {
        var generator = SeededGenerator(state: 99)
        let layouts = [pip, sideBySide, topBottom, LayoutState.preset(.pip, primary: .front)]
        var log = LayoutEventLog(frameRate: 30, initial: pip)
        var time = 0.0
        for _ in 0 ..< 2000 {
            time += Double.random(in: 0 ... 0.08, using: &generator)
            try log.record(#require(layouts.randomElement(using: &generator)), at: time)
        }
        for (previous, next) in zip(log.events, log.events.dropFirst()) {
            #expect(previous.layout != next.layout)
        }
    }

    @Test func recordsAtMostOneEventPerOutputFrameWithAscendingTimes() throws {
        for fps in [24, 25, 30, 60] {
            var generator = SeededGenerator(state: UInt64(fps))
            let layouts = [pip, sideBySide, topBottom, LayoutState.preset(.pip, primary: .front)]
            var log = LayoutEventLog(frameRate: fps, initial: pip)
            var time = 0.0
            for _ in 0 ..< 3000 {
                time += Double.random(in: 0 ... (2.0 / Double(fps)), using: &generator)
                try log.record(#require(layouts.randomElement(using: &generator)), at: time)
            }
            #expect(log.events.first?.time == 0, "fps \(fps)")
            let frames = log.events.map { frameIndex($0.time, fps: fps) }
            #expect(Set(frames).count == frames.count, "fps \(fps)")
            #expect(frames == frames.sorted(), "fps \(fps)")
            #expect(log.events.map(\.time) == log.events.map(\.time).sorted(), "fps \(fps)")
        }
    }

    @Test func frameBoundariesAreNotLostToFloatingPointRounding() {
        for fps in [24, 25, 30, 60] {
            var log = LayoutEventLog(frameRate: fps, initial: pip)
            var expected = [pip]
            let layouts = [pip, sideBySide, topBottom]
            for frame in 1 ... 400 {
                let layout = layouts[frame % layouts.count]
                log.record(layout, at: Double(frame) / Double(fps))
                expected.append(layout)
            }
            #expect(log.events.map(\.layout) == expected, "fps \(fps)")
            #expect(log.events.count == 401, "fps \(fps)")
        }
    }

    @Test func eventsAtExactFrameTimesLandOnDistinctFrames() {
        var log = LayoutEventLog(frameRate: 25, initial: pip)
        log.record(sideBySide, at: 28.0 / 25.0)
        log.record(topBottom, at: 29.0 / 25.0)
        #expect(log.events.map(\.layout) == [pip, sideBySide, topBottom])
    }

    @Test func negativeTimesAreTreatedAsTimeZero() {
        var log = LayoutEventLog(frameRate: 30, initial: pip)
        log.record(sideBySide, at: -5)
        #expect(log.events == [LayoutEvent(time: 0, layout: sideBySide)])
    }

    @Test func zeroFrameRateIsTreatedAsOneFramePerSecond() {
        var log = LayoutEventLog(frameRate: 0, initial: pip)
        log.record(sideBySide, at: 1.5)
        log.record(topBottom, at: 1.9)
        log.record(sideBySide, at: 2.5)
        #expect(log.events == [
            LayoutEvent(time: 0, layout: pip),
            LayoutEvent(time: 1.5, layout: topBottom),
            LayoutEvent(time: 2.5, layout: sideBySide),
        ])
    }

    @Test func logFeedsASidecarThatReplaysTheSameLayouts() throws {
        var log = LayoutEventLog(frameRate: 30, initial: pip)
        log.record(sideBySide, at: 1.0)
        log.record(topBottom, at: 2.0)
        let sidecar = makeSidecar(events: log.events)
        let decoded = try Sidecar.decode(sidecar.encoded())
        #expect(decoded.timeline.layout(at: 0.5) == pip)
        #expect(decoded.timeline.layout(at: 1.5) == sideBySide)
        #expect(decoded.timeline.layout(at: 2.5) == topBottom)
    }
}

struct SidecarSecondSourceTests {
    @Test func absentSecondSourceIsOmittedAndDecodesAsNil() throws {
        let sidecar = makeSidecar()
        #expect(sidecar.secondSource == nil)
        let root = try jsonObject(sidecar.encoded())
        #expect(root["secondSource"] == nil)
        #expect(try decodeSidecar(sidecarJSON()).secondSource == nil)
    }

    @Test func secondSourceRoundTrips() throws {
        let base = makeSidecar()
        let sidecar = Sidecar(
            canvas: base.canvas,
            dynamicRange: base.dynamicRange,
            frameRate: base.frameRate,
            mirrorFront: false,
            secondSource: .ultraWide,
            files: base.files,
            layoutEvents: base.layoutEvents
        )
        let root = try jsonObject(sidecar.encoded())
        #expect(root["secondSource"] as? String == "ultraWide")
        #expect(try Sidecar.decode(sidecar.encoded()) == sidecar)
        #expect(Sidecar.currentVersion == 1)
    }

    @Test func anUnknownSecondSourceIsIgnored() throws {
        let json = sidecarJSON().replacingOccurrences(
            of: "\"files\"",
            with: "\"secondSource\": \"periscope\", \"files\""
        )
        #expect(try decodeSidecar(json).secondSource == nil)
    }
}

struct SidecarSoundTests {
    private func sidecar(sound: SoundSource?, mix: SoundMix? = nil, oneFile: Bool = false) -> Sidecar {
        let back = "REC_0001_back.mov"
        return Sidecar(
            canvas: Canvas(width: 1080, height: 1920),
            dynamicRange: .sdr,
            frameRate: 30,
            files: SidecarFiles(back: back, front: oneFile ? back : "REC_0001_front.mov"),
            layoutEvents: [],
            sound: sound,
            soundMix: mix
        )
    }

    @Test func olderRecordingsHaveOneSound() throws {
        let old = try decodeSidecar(sidecarJSON())
        #expect(old.sound == nil)
        #expect(old.soundMix == nil)
        #expect(!old.hasSideSounds)
        let root = try jsonObject(makeSidecar().encoded())
        #expect(root["sound"] == nil)
        #expect(root["soundMix"] == nil)
        #expect(root["soundSharedFrom"] == nil)
    }

    @Test func eachSideIsInItsOwnFile() throws {
        let both = sidecar(sound: .frontAndBack, mix: .front)
        let decoded = try Sidecar.decode(both.encoded())
        #expect(decoded == both)
        #expect(decoded.hasSideSounds)
        #expect(decoded.soundFile(of: .back) == "REC_0001_back.mov")
        #expect(decoded.soundFile(of: .front) == "REC_0001_front.mov")
        #expect(!sidecar(sound: .everything).hasSideSounds)
        #expect(!sidecar(sound: .frontAndBack, oneFile: true).hasSideSounds)
        #expect(Sidecar.currentVersion == 1)
    }

    @Test func whereFrontAndBackWereLostIsKept() throws {
        var lost = sidecar(sound: .frontAndBack)
        lost.soundSharedFrom = 12.5
        let decoded = try Sidecar.decode(lost.encoded())
        #expect(decoded.soundSharedFrom == 12.5)
        #expect(decoded.hasSideSounds)
    }

    @Test func unknownSoundValuesAreIgnored() throws {
        let json = sidecarJSON().replacingOccurrences(
            of: "\"files\"",
            with: "\"sound\": \"surround\", \"soundMix\": \"loudest\", \"files\""
        )
        let decoded = try decodeSidecar(json)
        #expect(decoded.sound == nil)
        #expect(decoded.soundMix == nil)
    }
}

struct OneFileSidecarTests {
    @Test func oneCameraShownTwiceIsOneFileAndCanBeMirroredTwice() throws {
        let sidecar = Sidecar(
            canvas: Canvas(width: 1080, height: 1920),
            dynamicRange: .sdr,
            frameRate: 30,
            mirrorBack: true,
            secondSource: .same,
            files: SidecarFiles(back: "REC_0001_front.mov", front: "REC_0001_front.mov"),
            layoutEvents: []
        )
        let decoded = try Sidecar.decode(sidecar.encoded())
        #expect(decoded == sidecar)
        #expect(decoded.files.isOneFile)
        #expect(decoded.mirrorBack == true)
    }
}
