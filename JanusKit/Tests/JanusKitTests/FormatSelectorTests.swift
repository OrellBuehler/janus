@testable import JanusKit
import Testing

struct BestFormatTests {
    @Test func respectsResolution() {
        let formats = makeFormats([.hd720, .hd1080, .uhd4k])
        for resolution in VideoResolution.allCases {
            let best = FormatSelector.best(
                in: formats,
                resolution: resolution,
                frameRate: 30,
                range: .sdr,
                mode: .single
            )
            #expect(best?.resolution == resolution)
        }
        let onlyHD = makeFormats([.hd720, .hd1080])
        #expect(FormatSelector.best(in: onlyHD, resolution: .uhd4k, frameRate: 30, range: .sdr, mode: .single) == nil)
    }

    @Test func respectsFrameRateRange() {
        let formats = [
            makeFormat(0, .uhd4k, fps: 1 ... 30),
            makeFormat(1, .hd1080, fps: 1 ... 60),
            makeFormat(2, .hd720, fps: 30 ... 60),
        ]
        #expect(FormatSelector.best(in: formats, resolution: .uhd4k, frameRate: 60, range: .sdr, mode: .single) == nil)
        #expect(FormatSelector.best(in: formats, resolution: .uhd4k, frameRate: 24, range: .sdr, mode: .single)?
            .index == 0)
        #expect(FormatSelector.best(in: formats, resolution: .hd1080, frameRate: 60, range: .sdr, mode: .single)?
            .index == 1)
        #expect(FormatSelector.best(in: formats, resolution: .hd720, frameRate: 24, range: .sdr, mode: .single) == nil)
        #expect(FormatSelector.best(in: formats, resolution: .hd720, frameRate: 30, range: .sdr, mode: .single)?
            .index == 2)
    }

    @Test func sdrNeedsEightBit() {
        let formats = [
            makeFormat(0, .hd1080, depth: .ten, hlg: true),
            makeFormat(1, .hd1080, depth: .eight),
        ]
        let best = FormatSelector.best(in: formats, resolution: .hd1080, frameRate: 30, range: .sdr, mode: .single)
        #expect(best?.index == 1)
        let tenBitOnly = [formats[0]]
        #expect(FormatSelector
            .best(in: tenBitOnly, resolution: .hd1080, frameRate: 30, range: .sdr, mode: .single) == nil)
    }

    @Test func hlgNeedsTenBitWithHLGSupport() {
        let formats = [
            makeFormat(0, .hd1080, depth: .eight, hlg: true),
            makeFormat(1, .hd1080, depth: .ten, hlg: false),
            makeFormat(2, .hd1080, depth: .ten, hlg: true),
        ]
        let best = FormatSelector.best(in: formats, resolution: .hd1080, frameRate: 30, range: .hlg, mode: .single)
        #expect(best?.index == 2)
        let withoutHLG = Array(formats.prefix(2))
        #expect(FormatSelector
            .best(in: withoutHLG, resolution: .hd1080, frameRate: 30, range: .hlg, mode: .single) == nil)
    }

    @Test func dualModeRequiresMultiCamSupportButSingleDoesNot() {
        let formats = [makeFormat(0, .uhd4k, multiCam: false)]
        #expect(FormatSelector.best(in: formats, resolution: .uhd4k, frameRate: 30, range: .sdr, mode: .dual) == nil)
        #expect(FormatSelector.best(in: formats, resolution: .uhd4k, frameRate: 30, range: .sdr, mode: .single)?
            .index == 0)

        let mixed = [makeFormat(0, .uhd4k, multiCam: false), makeFormat(1, .uhd4k, multiCam: true)]
        #expect(FormatSelector.best(in: mixed, resolution: .uhd4k, frameRate: 30, range: .sdr, mode: .dual)?.index == 1)
    }

    @Test func tieBreakPrefersLowestMaxFrameRate() {
        let formats = [
            makeFormat(0, .uhd4k, fps: 1 ... 60),
            makeFormat(1, .uhd4k, fps: 1 ... 30, fov: 60),
            makeFormat(2, .uhd4k, fps: 1 ... 120, fov: 90),
        ]
        let best = FormatSelector.best(in: formats, resolution: .uhd4k, frameRate: 24, range: .sdr, mode: .dual)
        #expect(best?.index == 1)
    }

    @Test func tieBreakThenPrefersWiderFieldOfView() {
        let formats = [
            makeFormat(0, .uhd4k, fov: 60),
            makeFormat(1, .uhd4k, fov: 78),
            makeFormat(2, .uhd4k, fov: 70),
        ]
        let best = FormatSelector.best(in: formats, resolution: .uhd4k, frameRate: 30, range: .sdr, mode: .dual)
        #expect(best?.index == 1)
    }

    @Test func tieBreakFinallyPrefersLowestIndex() {
        let formats = [makeFormat(7, .uhd4k), makeFormat(3, .uhd4k), makeFormat(5, .uhd4k)]
        let best = FormatSelector.best(in: formats, resolution: .uhd4k, frameRate: 30, range: .sdr, mode: .dual)
        #expect(best?.index == 3)
    }

    @Test func resultDoesNotDependOnInputOrder() {
        let formats = [
            makeFormat(0, .uhd4k, fps: 1 ... 60, fov: 70),
            makeFormat(1, .uhd4k, fps: 1 ... 30, fov: 60),
            makeFormat(2, .uhd4k, fps: 1 ... 30, fov: 75),
            makeFormat(3, .uhd4k, fps: 1 ... 30, fov: 75),
        ]
        var generator = SeededGenerator(state: 7)
        for _ in 0 ..< 20 {
            let shuffled = formats.shuffled(using: &generator)
            let best = FormatSelector.best(in: shuffled, resolution: .uhd4k, frameRate: 30, range: .sdr, mode: .dual)
            #expect(best?.index == 2)
        }
    }

    @Test func emptyInputYieldsNil() {
        #expect(FormatSelector.best(in: [], resolution: .hd720, frameRate: 30, range: .sdr, mode: .single) == nil)
    }
}

struct DualCandidatesTests {
    private let all: [VideoResolution] = [.uhd4k, .hd1080, .hd720]

    @Test func stepsFrontResolutionDownFirstKeepingBackFixed() {
        let candidates = FormatSelector.dualCandidates(
            rung: Rung(.uhd4k, 60),
            range: .sdr,
            back: makeFormats(all),
            front: makeFormats(all, startIndex: 10)
        )
        #expect(candidates.count == 3)
        #expect(candidates.map { $0.pair.front?.resolution } == [.uhd4k, .hd1080, .hd720])
        #expect(candidates.allSatisfy { $0.pair.back?.resolution == .uhd4k })
        #expect(candidates.allSatisfy { $0.rung == Rung(.uhd4k, 60) })
    }

    @Test func bothCamerasShareTheFrameRateAndRange() {
        let candidates = FormatSelector.dualCandidates(
            rung: Rung(.hd1080, 30),
            range: .hlg,
            back: makeFormats(all, depth: .ten, hlg: true),
            front: makeFormats(all, startIndex: 10, depth: .ten, hlg: true)
        )
        #expect(!candidates.isEmpty)
        for candidate in candidates {
            #expect(candidate.pair.frameRate == 30)
            #expect(candidate.pair.range == .hlg)
            #expect(candidate.pair.back?.supports(frameRate: 30) == true)
            #expect(candidate.pair.front?.supports(frameRate: 30) == true)
        }
    }

    @Test func frontIsNeverLargerThanBack() throws {
        for rung in Rung.ladder {
            let candidates = FormatSelector.dualCandidates(
                rung: rung,
                range: .sdr,
                back: makeFormats(all),
                front: makeFormats(all, startIndex: 10)
            )
            for candidate in candidates {
                let back = try #require(candidate.pair.back?.resolution)
                let front = try #require(candidate.pair.front?.resolution)
                #expect(front <= back, "\(rung.label)")
                #expect(back == rung.resolution, "\(rung.label)")
            }
        }
    }

    @Test func lowerRungOnlyOffersLowerFrontResolutions() {
        let candidates = FormatSelector.dualCandidates(
            rung: Rung(.hd1080, 30),
            range: .sdr,
            back: makeFormats(all),
            front: makeFormats(all, startIndex: 10)
        )
        #expect(candidates.map { $0.pair.front?.resolution } == [.hd1080, .hd720])
    }

    @Test func skipsFrontResolutionsTheCameraLacks() {
        let candidates = FormatSelector.dualCandidates(
            rung: Rung(.uhd4k, 30),
            range: .sdr,
            back: makeFormats(all),
            front: makeFormats([.hd1080, .hd720], startIndex: 10)
        )
        #expect(candidates.map { $0.pair.front?.resolution } == [.hd1080, .hd720])
    }

    @Test func frontFormatsMustSupportTheFrameRate() {
        let front = [
            makeFormat(10, .uhd4k, fps: 1 ... 30),
            makeFormat(11, .hd1080, fps: 1 ... 30),
            makeFormat(12, .hd720, fps: 1 ... 60),
        ]
        let candidates = FormatSelector.dualCandidates(
            rung: Rung(.uhd4k, 60),
            range: .sdr,
            back: makeFormats(all),
            front: front
        )
        #expect(candidates.map { $0.pair.front?.resolution } == [.hd720])
    }

    @Test func emptyWhenBackLacksTheRung() {
        let back = [makeFormat(0, .uhd4k, fps: 1 ... 30)]
        #expect(FormatSelector.dualCandidates(
            rung: Rung(.uhd4k, 60), range: .sdr, back: back, front: makeFormats(all)
        ).isEmpty)
        #expect(FormatSelector.dualCandidates(
            rung: Rung(.uhd4k, 30), range: .sdr, back: [makeFormat(0, .uhd4k, multiCam: false)], front: makeFormats(all)
        ).isEmpty)
    }

    @Test func emptyWhenFrontOnlyHasLargerResolutions() {
        let candidates = FormatSelector.dualCandidates(
            rung: Rung(.hd1080, 30),
            range: .sdr,
            back: makeFormats(all),
            front: makeFormats([.uhd4k], startIndex: 10)
        )
        #expect(candidates.isEmpty)
    }

    @Test func dynamicRangeAppliesToBothCameras() {
        let hlgBack = makeFormats(all, depth: .ten, hlg: true)
        let sdrFront = makeFormats(all, startIndex: 10)
        #expect(FormatSelector.dualCandidates(rung: Rung(.hd1080, 30), range: .hlg, back: hlgBack, front: sdrFront)
            .isEmpty)
        #expect(FormatSelector.dualCandidates(rung: Rung(.hd1080, 30), range: .sdr, back: hlgBack, front: sdrFront)
            .isEmpty)
    }
}

struct FrontPreferenceTests {
    private let all: [VideoResolution] = [.uhd4k, .hd1080, .hd720]

    private func fronts(_ rung: Rung, _ layout: LayoutPreset?, front: [VideoResolution]? = nil) -> [VideoResolution?] {
        FormatSelector.dualCandidates(
            rung: rung,
            range: .sdr,
            back: makeFormats(all),
            front: makeFormats(front ?? all, startIndex: 10),
            frontLayout: layout
        ).map { $0.pair.front?.resolution }
    }

    @Test func pipPrefersTheSmallestCoveringFrontThenLargerOnes() {
        #expect(fronts(Rung(.uhd4k, 30), .pip) == [.hd720, .hd1080, .uhd4k])
        #expect(fronts(Rung(.hd1080, 30), .pip) == [.hd720, .hd1080])
        #expect(fronts(Rung(.hd720, 30), .pip) == [.hd720])
    }

    @Test func withoutALayoutTheLargestFrontComesFirst() {
        #expect(fronts(Rung(.uhd4k, 30), nil) == [.uhd4k, .hd1080, .hd720])
    }

    @Test func splitLayoutsKeepAnAdequateFront() {
        #expect(fronts(Rung(.uhd4k, 30), .sideBySide) == [.uhd4k, .hd1080, .hd720])
        #expect(fronts(Rung(.uhd4k, 30), .topBottom) == [.uhd4k, .hd1080, .hd720])
        #expect(fronts(Rung(.hd1080, 30), .sideBySide) == [.hd1080, .hd720])
    }

    @Test func missingSmallFrontFormatFallsToTheNextLarger() {
        #expect(fronts(Rung(.uhd4k, 30), .pip, front: [.uhd4k, .hd1080]) == [.hd1080, .uhd4k])
    }

    @Test func tooSmallFrontsComeLast() {
        #expect(fronts(Rung(.uhd4k, 30), .sideBySide, front: [.hd720, .hd1080]) == [.hd1080, .hd720])
    }

    @Test func planPassesTheLayoutThrough() {
        let plan = FormatSelector.plan(
            settings: CaptureSettings(resolution: .hd1080, frameRate: .fps30, dynamicRange: .sdr),
            mode: .dual,
            back: makeFormats(all),
            front: makeFormats(all, startIndex: 10),
            frontLayout: .pip
        )
        #expect(plan.map { $0.pair.front?.resolution } == [.hd720, .hd1080])
    }
}

struct SingleCandidatesTests {
    @Test func backFillsOnlyTheBackFormat() {
        let candidates = FormatSelector.singleCandidates(
            rung: Rung(.uhd4k, 30),
            range: .sdr,
            camera: .back,
            formats: makeFormats([.uhd4k, .hd1080])
        )
        #expect(candidates.count == 1)
        #expect(candidates[0].pair.back?.resolution == .uhd4k)
        #expect(candidates[0].pair.front == nil)
        #expect(candidates[0].pair.frameRate == 30)
        #expect(candidates[0].pair.range == .sdr)
        #expect(candidates[0].rung == Rung(.uhd4k, 30))
    }

    @Test func frontFillsOnlyTheFrontFormat() {
        let candidates = FormatSelector.singleCandidates(
            rung: Rung(.hd1080, 60),
            range: .sdr,
            camera: .front,
            formats: makeFormats([.hd1080])
        )
        #expect(candidates.count == 1)
        #expect(candidates[0].pair.back == nil)
        #expect(candidates[0].pair.front?.resolution == .hd1080)
    }

    @Test func singleModeIgnoresMultiCamFlag() {
        let candidates = FormatSelector.singleCandidates(
            rung: Rung(.uhd4k, 60),
            range: .sdr,
            camera: .back,
            formats: [makeFormat(0, .uhd4k, multiCam: false)]
        )
        #expect(candidates.count == 1)
    }

    @Test func emptyWhenNothingMatches() {
        let formats = makeFormats([.hd720])
        #expect(FormatSelector.singleCandidates(rung: Rung(.uhd4k, 30), range: .sdr, camera: .back, formats: formats)
            .isEmpty)
        #expect(FormatSelector.singleCandidates(rung: Rung(.hd720, 30), range: .hlg, camera: .back, formats: formats)
            .isEmpty)
    }
}

struct PlanTests {
    private let all: [VideoResolution] = [.uhd4k, .hd1080, .hd720]

    private func capableFormats(startIndex: Int = 0) -> [FormatDescriptor] {
        makeFormats(all, startIndex: startIndex, depth: .ten, hlg: true)
            + makeFormats(all, startIndex: startIndex + 100)
    }

    @Test func rangesPutHLGBeforeSDRFallback() {
        #expect(FormatSelector.ranges(for: .hlg) == [.hlg, .sdr])
        #expect(FormatSelector.ranges(for: .sdr) == [.sdr])
    }

    @Test func listsAllHLGCandidatesBeforeAnySDR() throws {
        let plan = FormatSelector.plan(
            settings: CaptureSettings(dynamicRange: .hlg),
            mode: .dual,
            back: capableFormats(),
            front: capableFormats(startIndex: 10)
        )
        let ranges = plan.map(\.pair.range)
        #expect(ranges.contains(.hlg))
        #expect(ranges.contains(.sdr))
        let firstSDR = try #require(ranges.firstIndex(of: .sdr))
        let lastHLG = try #require(ranges.lastIndex(of: .hlg))
        #expect(lastHLG < firstSDR)
        #expect(ranges.prefix(firstSDR).allSatisfy { $0 == .hlg })
        #expect(ranges.suffix(from: firstSDR).allSatisfy { $0 == .sdr })
    }

    @Test func hlgPlanStartsAtTheTopRungWithFullResolutionFront() {
        let plan = FormatSelector.plan(
            settings: CaptureSettings(frameRate: .fps60, dynamicRange: .hlg),
            mode: .dual,
            back: capableFormats(),
            front: capableFormats(startIndex: 10)
        )
        #expect(plan.first?.rung == Rung(.uhd4k, 60))
        #expect(plan.first?.pair.range == .hlg)
        #expect(plan.first?.pair.front?.resolution == .uhd4k)
        #expect(plan.last?.rung == Rung(.hd720, 60))
        #expect(plan.last?.pair.range == .sdr)
    }

    @Test func rungsStayInLadderOrderWithinEachRange() {
        let plan = FormatSelector.plan(
            settings: CaptureSettings(frameRate: .fps30, dynamicRange: .hlg),
            mode: .dual,
            back: capableFormats(),
            front: capableFormats(startIndex: 10)
        )
        for range in DynamicRange.allCases {
            let rungs = plan.filter { $0.pair.range == range }.map(\.rung)
            let positions = rungs.map { Rung.ladder.firstIndex(of: $0)! }
            #expect(positions == positions.sorted())
        }
    }

    @Test func sdrWantedProducesOnlySDR() {
        let plan = FormatSelector.plan(
            settings: CaptureSettings(dynamicRange: .sdr),
            mode: .dual,
            back: capableFormats(),
            front: capableFormats(startIndex: 10)
        )
        #expect(!plan.isEmpty)
        #expect(plan.allSatisfy { $0.pair.range == .sdr })
    }

    @Test func hlgWantedOnSDROnlyDeviceFallsBackToSDR() {
        let plan = FormatSelector.plan(
            settings: CaptureSettings(dynamicRange: .hlg),
            mode: .dual,
            back: makeFormats(all),
            front: makeFormats(all, startIndex: 10)
        )
        #expect(!plan.isEmpty)
        #expect(plan.allSatisfy { $0.pair.range == .sdr })
    }

    @Test func singleModeFillsOnlyTheChosenCamera() {
        let back = makeFormats(all)
        let front = makeFormats(all, startIndex: 10)
        let backPlan = FormatSelector.plan(
            settings: CaptureSettings(dynamicRange: .sdr),
            mode: .single,
            singleCamera: .back,
            back: back,
            front: front
        )
        #expect(!backPlan.isEmpty)
        #expect(backPlan.allSatisfy { $0.pair.back != nil && $0.pair.front == nil })
        #expect(backPlan.allSatisfy { ($0.pair.back?.index ?? 99) < 10 })

        let frontPlan = FormatSelector.plan(
            settings: CaptureSettings(dynamicRange: .sdr),
            mode: .single,
            singleCamera: .front,
            back: back,
            front: front
        )
        #expect(!frontPlan.isEmpty)
        #expect(frontPlan.allSatisfy { $0.pair.front != nil && $0.pair.back == nil })
        #expect(frontPlan.allSatisfy { ($0.pair.front?.index ?? 0) >= 10 })
    }

    @Test func singleModeDoesNotNeedMultiCamFormats() {
        let formats = [makeFormat(0, .uhd4k, multiCam: false)]
        let single = FormatSelector.plan(
            settings: CaptureSettings(dynamicRange: .sdr),
            mode: .single,
            back: formats,
            front: []
        )
        #expect(!single.isEmpty)
        let dual = FormatSelector.plan(
            settings: CaptureSettings(dynamicRange: .sdr),
            mode: .dual,
            back: formats,
            front: formats
        )
        #expect(dual.isEmpty)
    }

    @Test func autoFrameRateNeverPlansTwentyFour() {
        let plan = FormatSelector.plan(
            settings: CaptureSettings(dynamicRange: .sdr),
            mode: .dual,
            back: makeFormats(all),
            front: makeFormats(all, startIndex: 10)
        )
        #expect(!plan.contains { $0.rung.frameRate == 24 })
        #expect(!plan.contains { $0.pair.frameRate == 24 })
    }

    @Test func explicitSettingsRestrictThePlan() {
        let plan = FormatSelector.plan(
            settings: CaptureSettings(resolution: .hd1080, frameRate: .fps24, dynamicRange: .sdr),
            mode: .dual,
            back: makeFormats(all),
            front: makeFormats(all, startIndex: 10)
        )
        #expect(!plan.isEmpty)
        #expect(plan.allSatisfy { $0.rung == Rung(.hd1080, 24) })
        #expect(plan.map { $0.pair.front?.resolution } == [.hd1080, .hd720])
    }

    @Test func thermalCeilingFiltersThePlan() {
        let plan = FormatSelector.plan(
            settings: CaptureSettings(dynamicRange: .sdr),
            mode: .dual,
            back: makeFormats(all),
            front: makeFormats(all, startIndex: 10),
            ceiling: ThermalCeiling(maxFrameRate: 30, maxResolution: .hd1080)
        )
        #expect(!plan.isEmpty)
        #expect(plan.allSatisfy { $0.rung.frameRate <= 30 && $0.rung.resolution <= .hd1080 })
        #expect(plan.first?.rung == Rung(.hd1080, 30))
    }

    @Test func emptyDeviceYieldsEmptyPlan() {
        #expect(FormatSelector.plan(settings: .auto, mode: .dual, back: [], front: []).isEmpty)
        #expect(FormatSelector.plan(settings: .auto, mode: .single, back: [], front: []).isEmpty)
    }
}

struct FrontResolutionNeededTests {
    private let uhdCanvas = VideoResolution.uhd4k.canvas(portrait: true)

    @Test func smallPipOnA4KCanvasNeedsLessThan4K() {
        let layout = LayoutState.preset(.pip, primary: .back, canvasAspect: uhdCanvas.aspect)
        let needed = FormatSelector.frontResolutionNeeded(layout: layout, camera: .front, canvas: uhdCanvas)
        #expect(needed < .uhd4k)
        #expect(needed == .hd720)
    }

    @Test func smallPipOnALandscape4KCanvasNeedsLessThan4K() {
        let canvas = VideoResolution.uhd4k.canvas(portrait: false)
        let layout = LayoutState.preset(.pip, primary: .back, canvasAspect: canvas.aspect)
        #expect(FormatSelector.frontResolutionNeeded(layout: layout, camera: .front, canvas: canvas) == .hd720)
    }

    @Test func fullCanvasPaneNeedsTheCanvasResolution() {
        let layout = LayoutState.preset(.pip, primary: .back, canvasAspect: uhdCanvas.aspect)
        #expect(FormatSelector.frontResolutionNeeded(layout: layout, camera: .back, canvas: uhdCanvas) == .uhd4k)

        let fullHD = VideoResolution.hd1080.canvas(portrait: true)
        let hdLayout = LayoutState.preset(.pip, primary: .back, canvasAspect: fullHD.aspect)
        #expect(FormatSelector.frontResolutionNeeded(layout: hdLayout, camera: .back, canvas: fullHD) == .hd1080)
    }

    @Test func largerPipNeedsMoreResolution() {
        var layout = LayoutState.preset(.pip, primary: .back, canvasAspect: uhdCanvas.aspect)
        var previous = FormatSelector.frontResolutionNeeded(layout: layout, camera: .front, canvas: uhdCanvas)
        for _ in 0 ..< 6 {
            layout.resizePiP(scale: 1.2)
            let needed = FormatSelector.frontResolutionNeeded(layout: layout, camera: .front, canvas: uhdCanvas)
            #expect(needed >= previous)
            previous = needed
        }
        #expect(previous == .hd1080)
    }

    @Test func cropZoomRaisesTheRequirement() {
        var layout = LayoutState.preset(.pip, primary: .back, canvasAspect: uhdCanvas.aspect)
        layout.zoomCrop(paneAt: 1, scale: 1.5)
        #expect(FormatSelector.frontResolutionNeeded(layout: layout, camera: .front, canvas: uhdCanvas) == .hd1080)
        layout.zoomCrop(paneAt: 1, scale: 2)
        #expect(FormatSelector.frontResolutionNeeded(layout: layout, camera: .front, canvas: uhdCanvas) == .uhd4k)
    }

    @Test func sideBySidePaneOnA4KCanvasStillNeedsFullHeight() {
        let layout = LayoutState.preset(.sideBySide, canvasAspect: uhdCanvas.aspect)
        #expect(FormatSelector.frontResolutionNeeded(layout: layout, camera: .front, canvas: uhdCanvas) == .uhd4k)
    }

    @Test func missingCameraFallsBackTo720p() {
        let layout = LayoutState(preset: .pip, primary: .back, panes: [Pane(camera: .back, frame: .full)])
        #expect(FormatSelector.frontResolutionNeeded(layout: layout, camera: .front, canvas: uhdCanvas) == .hd720)
    }

    @Test func demandBeyond4KIsCappedAt4K() {
        var layout = LayoutState.preset(.pip, primary: .back, canvasAspect: uhdCanvas.aspect)
        layout.panes[0].cropZoom = 4
        #expect(FormatSelector.frontResolutionNeeded(layout: layout, camera: .back, canvas: uhdCanvas) == .uhd4k)
    }
}
