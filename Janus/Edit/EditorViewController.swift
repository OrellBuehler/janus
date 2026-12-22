@preconcurrency import AVFoundation
import AVKit
import CoreImage
import JanusKit
import UIKit

/// Places the pictures of a recording kept as files, a video or a photo, with the gestures of the camera screen, and
/// exports it as one file. The pictures on the screen are drawn by the code that writes the export.
final class EditorViewController: UIViewController {
    private let item: LibraryItem
    private var sidecar: Sidecar?
    private var timeline = LayoutTimeline(.preset(.pip))
    private var soundMix = SoundMix.follow
    /// The faces stored in the sidecar, for the pictures that follow them.
    private var facePaths = FacePaths()
    private var analysis: Task<Void, Never>?
    /// Tells the reports of a cancelled search for faces from those of the running one.
    private var analysisRun = 0
    private var analysedCamera: CameraPosition?
    /// Cameras already looked through, so that one that cannot be is not tried over and over.
    private var searched: Set<CameraPosition> = []
    private var autoCut: AutoCutRecord?
    private var cutAnalysis: Task<Void, Never>?
    /// Tells the reports of a cancelled analysis from those of the running one.
    private var cutRun = 0
    /// What the last analysis was started for: the pace and the large pictures that were agreed to be replaced.
    private var runningCut: (pace: CutPace, chosenFor: [AutoCut])?
    /// The analysis that the app going to the background stopped, to start again.
    private var interruptedCut: (pace: CutPace, chosenFor: [AutoCut])?
    /// What the last action came to; it stays until the next edit, next to what still runs.
    private var outcome: String?
    private var facePercent = 0
    private var cutPercent = 0
    private var video: EditorVideo?
    private var photo: EditorPhoto?

    private let canvasArea = UIView()
    private let stage = UIView()
    private let pipHandle = HandleView()
    private let sectionOutline = UIView()
    private let sectionBar = SectionBar(frame: CGRect(origin: .zero, size: SectionBar.size))
    private let playButton = UIButton(type: .system)
    private let scrubber = UISlider()
    private let marks = TimelineMarksView()
    private let timeLabel = UILabel()
    private let timeRow = UIStackView()
    private let layoutButton = UIButton(type: .system)
    private let swapButton = UIButton(type: .system)
    private let everywhereButton = UIButton(type: .system)
    private let resetButton = UIButton(type: .system)
    private let soundButton = UIButton(type: .system)
    private let autoCutButton = UIButton(type: .system)
    private let toolRow = UIScrollView()
    private let hintLabel = UILabel()
    private let exportButton = UIButton(configuration: .filled())
    private let progressView = UIProgressView(progressViewStyle: .default)
    private let statusLabel = UILabel()
    private let shareButton = UIButton(configuration: .tinted())

    private var drag: LayoutDrag?
    private var resizeCorner: PiPCorner?
    private var pinchAxis = PinchAxis.uniform
    private var pinchedPiP = false
    private var isChoosingSection = false
    /// While the video plays, a touch records its layouts over time: the last one and when it was recorded.
    private var touch: (layout: LayoutState, time: Double)?
    private var isScrubbing = false
    private var wasPlaying = false
    private var exportTask: Task<Void, Never>?
    private var isUnreadable = false
    private var stageSize = CGSize.zero
    private let timeFormatter: DateComponentsFormatter = {
        let formatter = DateComponentsFormatter()
        formatter.allowedUnits = [.minute, .second]
        formatter.zeroFormattingBehavior = .pad
        return formatter
    }()

    init(item: LibraryItem) {
        self.item = item
        sidecar = item.sidecar.flatMap { url in
            (try? Data(contentsOf: url)).flatMap { try? Sidecar.decode($0) }
        }
        super.init(nibName: nil, bundle: nil)
        if let sidecar {
            timeline = sidecar.timeline
            soundMix = sidecar.soundMix ?? .follow
            facePaths = FacePaths(sidecar)
            autoCut = sidecar.autoCut
        }
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    private var isVideo: Bool {
        item.kind == .video
    }

    /// A video with front and back sound, which the editor can choose between.
    private var hasSideSounds: Bool {
        isVideo && sidecar?.hasSideSounds == true
    }

    private var canvas: Canvas {
        sidecar?.canvas ?? Canvas(width: 1080, height: 1920)
    }

    /// The time of the picture on the screen.
    private var time: Double {
        video?.time ?? 0
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = item.name
        navigationItem.largeTitleDisplayMode = .never
        view.backgroundColor = .systemBackground
        buildStage()
        buildControls()
        buildLayout()
        buildGestures()
        buildOverlays()
        observeApp()
        loadMedia()
        refresh()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        video?.start()
        // Leaving stopped a search for faces; coming back takes it up again.
        analyseFaces()
        updateCanvasValue()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        // Where the tools do not all fit, this shows that their row goes on.
        toolRow.flashScrollIndicators()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        video?.stop()
        updatePlayButton()
        exportTask?.cancel()
        exportTask = nil
        stopAnalysis()
        interruptedCut = nil
        stopCutAnalysis()
        keepAwake()
        save()
        if isMovingFromParent || navigationController?.isBeingDismissed == true {
            video?.close()
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        // The stage lies deeper than the views that have their new frames by now.
        canvasArea.layoutIfNeeded()
        layoutOverlays()
        marks.setNeedsDisplay()
        if stage.bounds.size != stageSize {
            stageSize = stage.bounds.size
            video?.setNeedsDisplay()
            photo?.setNeedsDisplay()
        }
    }

    private func observeApp() {
        let center = NotificationCenter.default
        center.addObserver(
            self,
            selector: #selector(appEnteredBackground),
            name: UIApplication.didEnterBackgroundNotification,
            object: nil
        )
        center.addObserver(
            self,
            selector: #selector(appBecameActive),
            name: UIApplication.didBecomeActiveNotification,
            object: nil
        )
    }

    /// The analyses start over when the app is back: the search for faces needs the GPU, which an app in the
    /// background does not get, and a suspended app cannot go on reading sound.
    @objc private func appEnteredBackground() {
        stopAnalysis()
        if cutAnalysis != nil {
            interruptedCut = runningCut
            stopCutAnalysis()
        }
        updateCanvasValue()
    }

    @objc private func appBecameActive() {
        guard view.window != nil else { return }
        if let cut = interruptedCut {
            interruptedCut = nil
            findCuts(cut.pace, chosenFor: cut.chosenFor)
        }
        analyseFaces()
        updateCanvasValue()
    }

    /// Both change what the export writes, so it waits for both.
    private var isAnalysing: Bool {
        analysis != nil || cutAnalysis != nil
    }

    /// A locked screen would cut off the export and the analyses.
    private func keepAwake() {
        UIApplication.shared.isIdleTimerDisabled = exportTask != nil || isAnalysing
    }

    // MARK: Media

    private func loadMedia() {
        guard let sidecar else {
            showUnreadable()
            exportButton.isEnabled = false
            return
        }
        let layoutAt: (Double) -> LayoutState = { [weak self] time in
            guard let self else { return .preset(.pip) }
            return resolved(layoutToDraw(at: time), at: time)
        }
        let display: UIView
        if isVideo {
            let video = EditorVideo(sidecar: sidecar, directory: item.directory, layoutAt: layoutAt)
            video.onChange = { [weak self] in self?.videoChanged() }
            self.video = video
            display = video.view
            Task { [weak self] in
                do {
                    try await video.load()
                    self?.videoLoaded()
                } catch {
                    Diagnostics.shared.log("editor", "load failed: \(error)")
                    self?.showUnreadable()
                }
            }
        } else {
            let photo = EditorPhoto(sidecar: sidecar, directory: item.directory, layoutAt: layoutAt)
            self.photo = photo
            display = photo.view
            let screen = view.window?.screen.bounds.size ?? CGSize(width: 440, height: 956)
            let maxPixels = Int(max(screen.width, screen.height) * max(traitCollection.displayScale, 2))
            Task { [weak self] in
                await photo.load(maxPixels: maxPixels)
                self?.refresh()
            }
        }
        display.translatesAutoresizingMaskIntoConstraints = false
        stage.insertSubview(display, at: 0)
        NSLayoutConstraint.activate([
            display.topAnchor.constraint(equalTo: stage.topAnchor),
            display.bottomAnchor.constraint(equalTo: stage.bottomAnchor),
            display.leadingAnchor.constraint(equalTo: stage.leadingAnchor),
            display.trailingAnchor.constraint(equalTo: stage.trailingAnchor),
        ])
    }

    private func videoLoaded() {
        guard let video else { return }
        scrubber.maximumValue = Float(max(video.duration, 0.01))
        if isViewLoaded, view.window != nil {
            video.start()
        }
        refresh()
    }

    private func videoChanged() {
        guard let video else { return }
        if !isScrubbing {
            scrubber.value = Float(video.time)
        }
        updatePlayButton()
        updateTimeLabel()
        layoutOverlays()
    }

    /// While a touch records during playback, its layout shows until the next step of the touch.
    private func layoutToDraw(at time: Double) -> LayoutState {
        if let touch, video?.isPlaying == true, time >= touch.time {
            var layout = touch.layout
            // A cut that passes under a held finger shows all the same.
            if autoCut != nil {
                layout.showLarge(timeline.layout(at: time).primary)
            }
            return layout
        }
        return timeline.layout(at: time)
    }

    private var currentLayout: LayoutState {
        layoutToDraw(at: time)
    }

    /// `layout` as it is drawn: with the section of the picture that follows a face.
    private func resolved(_ layout: LayoutState, at time: Double) -> LayoutState {
        facePaths.resolve(layout, at: time, canvasAspect: canvas.aspect, sourceAspect: sourceAspect(for:))
    }

    private var shownLayout: LayoutState {
        resolved(currentLayout, at: time)
    }

    private func sourceAspect(for camera: CameraPosition) -> Double? {
        video?.sourceAspect(for: camera) ?? photo?.sourceAspect(for: camera)
    }

    private func isMirrored(_ camera: CameraPosition) -> Bool {
        guard let sidecar else { return false }
        return camera == .front ? sidecar.mirrorFront : sidecar.mirrorBack ?? false
    }

    // MARK: Editing

    /// While the video plays an edit is recorded at the time on the screen, as during a recording; while it stands
    /// still, it changes the layout of the stretch on the screen.
    private func update(_ change: (inout LayoutState) -> Void) {
        let now = time
        var layout = currentLayout
        change(&layout)
        if let video, video.isPlaying {
            let previous = touch?.time ?? now
            if autoCut == nil {
                timeline.record(layout, at: now, after: previous, frameDuration: video.frameDuration)
            } else {
                timeline.recordKeepingLarge(layout, at: now, after: previous, frameDuration: video.frameDuration)
            }
            if touch != nil {
                touch = (layout, now)
            }
        } else {
            timeline.replace(at: now, with: layout)
        }
        refresh()
        scheduleSave()
    }

    private func beginTouch() {
        touch = video?.isPlaying == true ? (currentLayout, time) : nil
    }

    private func endTouch() {
        touch = nil
    }

    /// `keepingStatus` when nothing was edited, as at the end of a search for faces.
    private func refresh(keepingStatus: Bool = false) {
        analyseFaces()
        video?.setNeedsDisplay()
        photo?.setNeedsDisplay()
        marks.marks = video.map { video in
            timeline.changeTimes.map { video.duration > 0 ? $0 / video.duration : 0 }
        } ?? []
        everywhereButton.isEnabled = !timeline.isSingle
        if hasSideSounds {
            video?.setSound(SoundCurve(timeline: timeline, mix: soundMix, sharedFrom: sidecar?.soundSharedFrom))
            soundButton.accessibilityValue = L10n.tr("editor.sound.\(soundMix.rawValue)")
        }
        resetButton.isEnabled = sidecar.map { timeline != $0.recordedTimeline } ?? false
        updateAutoCutTool()
        if !keepingStatus {
            clearStatus()
        }
        updateHint()
        updateCanvasValue()
        layoutOverlays()
    }

    private func scheduleSave() {
        NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(save), object: nil)
        perform(#selector(save), with: nil, afterDelay: 0.5)
    }

    /// The edit lives in the sidecar next to the recorded layouts, which stay as they were.
    @objc private func save() {
        NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(save), object: nil)
        guard var sidecar, let url = item.sidecar else { return }
        let edited: [LayoutEvent]? = timeline == sidecar.recordedTimeline ? nil : timeline.events
        let mix: SoundMix? = hasSideSounds && soundMix != .follow ? soundMix : nil
        guard edited != sidecar.editedEvents || mix != sidecar.soundMix || autoCut != sidecar.autoCut else { return }
        sidecar.editedEvents = edited
        sidecar.soundMix = mix
        sidecar.autoCut = autoCut
        write(sidecar, to: url)
    }

    private func write(_ changed: Sidecar, to url: URL) {
        do {
            try changed.encoded().write(to: url, options: .atomic)
            sidecar = changed
            Library.shared.notify()
        } catch {
            Diagnostics.shared.log("editor", "save failed: \(error.localizedDescription)")
        }
    }

    // MARK: Faces

    /// Looks through the files whose faces the layouts follow and the sidecar does not have, one at a time.
    private func analyseFaces() {
        guard let sidecar, isViewLoaded, UIApplication.shared.applicationState != .background else { return }
        // Before the video is loaded its length is unknown.
        let duration = video?.duration ?? 0
        guard video == nil || duration > 0 else { return }
        let missing = sidecar.missingFaces(in: timeline, duration: duration)
        searched.formIntersection(missing)
        if let analysedCamera, !missing.contains(analysedCamera) {
            stopAnalysis()
        }
        guard analysis == nil, let camera = missing.first(where: { !searched.contains($0) }) else { return }
        let picture = photo?.picture(of: camera)
        guard isVideo || picture != nil else { return }
        startAnalysis(of: camera, picture: picture)
    }

    private func startAnalysis(of camera: CameraPosition, picture: CIImage?) {
        guard let sidecar else { return }
        analysisRun += 1
        let run = analysisRun
        analysedCamera = camera
        let url = item.directory.appendingPathComponent(camera == .front ? sidecar.files.front : sidecar.files.back)
        let detector = AppEnvironment.makeFaceDetector()
        let still = picture.map { Unchecked($0) }
        let report: @Sendable (Double) -> Void = { [weak self] value in
            Task { @MainActor [weak self] in
                self?.analysisProgressed(value, run: run)
            }
        }
        analysis = Task.detached(priority: .userInitiated) { [weak self] in
            do {
                let track: FaceTrack = if let still {
                    try FaceAnalysis.still(still.value, detector: detector)
                } else {
                    try await FaceAnalysis.video(url, detector: detector, progress: report)
                }
                await self?.analysisFinished(track, camera: camera, run: run)
            } catch {
                await self?.analysisFailed(error, camera: camera, run: run)
            }
        }
        exportButton.isEnabled = false
        keepAwake()
        analysisProgressed(0, run: run)
        // Not the status line: while the sound is read that says so instead.
        UIAccessibility.post(notification: .announcement, argument: L10n.format("editor.face.analysing", 0))
    }

    private func analysisProgressed(_ value: Double, run: Int) {
        guard run == analysisRun, analysis != nil else { return }
        facePercent = Int(value * 100)
        updateStatus()
    }

    private func endAnalysis() {
        analysisRun += 1
        analysis = nil
        analysedCamera = nil
        keepAwake()
        exportButton.isEnabled = exportTask == nil && !isUnreadable && !isAnalysing
        updateStatus()
    }

    private func stopAnalysis() {
        guard let analysis else { return }
        analysis.cancel()
        endAnalysis()
    }

    private func analysisFinished(_ track: FaceTrack, camera: CameraPosition, run: Int) {
        guard run == analysisRun, var changed = sidecar, let url = item.sidecar else { return }
        endAnalysis()
        searched.insert(camera)
        var tracks = changed.faceTracks ?? FaceTracks()
        // What the camera followed while it recorded stays; the search only fills what it has not.
        let merged = tracks[camera]?.filled(with: track) ?? track
        tracks[camera] = merged
        changed.faceTracks = tracks
        sidecar = changed
        facePaths = FacePaths(changed)
        write(changed, to: url)
        refresh(keepingStatus: true)
        if !merged.hasFaces, analysis == nil {
            announceAfter(L10n.tr("editor.face.none"))
        }
    }

    private func analysisFailed(_ error: Error, camera: CameraPosition, run: Int) {
        guard run == analysisRun else { return }
        endAnalysis()
        searched.insert(camera)
        Diagnostics.shared.log("editor", "face search failed: \(error)")
        refresh(keepingStatus: true)
        if analysis == nil {
            announceAfter(L10n.tr("editor.face.failed"))
        }
    }

    /// Built when it opens: the layout on the screen changes while the video plays.
    private func layoutMenu() -> UIMenu {
        UIMenu(children: [UIDeferredMenuElement.uncached { [weak self] completion in
            completion(self?.layoutMenuItems() ?? [])
        }])
    }

    private func layoutMenuItems() -> [UIMenuElement] {
        let aspect = canvas.aspect
        let style = SettingsStore.shared.settings.pipStyle
        let followsFace = SettingsStore.shared.settings.followFace
        let current = currentLayout
        let presets: [(LayoutPreset, String, String)] = [
            (.pip, "capture.layout.pip", "rectangle.inset.bottomright.filled"),
            (.sideBySide, "capture.layout.sideBySide", "rectangle.split.2x1"),
            (.topBottom, "capture.layout.topBottom", "rectangle.split.1x2"),
        ]
        let presetActions = presets.map { preset, key, symbol in
            let action = UIAction(title: L10n.tr(key), image: UIImage(systemName: symbol)) { [weak self] _ in
                self?.update { $0.choose(preset, style: style, followsFace: followsFace, canvasAspect: aspect) }
            }
            action.accessibilityIdentifier = "editor.layout.\(preset.rawValue)"
            action.state = current.preset == preset ? .on : .off
            return action
        }
        let shapes: [(String, String, Double)] = [
            ("capture.layout.pipVertical", "pipVertical", LayoutLimits.pipVerticalAspect),
            ("capture.layout.pipSquare", "pipSquare", LayoutLimits.pipSquareAspect),
            ("capture.layout.pipHorizontal", "pipHorizontal", LayoutLimits.pipHorizontalAspect),
        ]
        let shapeActions = shapes.map { key, identifier, shape in
            let action = UIAction(title: L10n.tr(key)) { [weak self] _ in
                self?.update {
                    $0.choosePiPShape(shape, style: style, followsFace: followsFace, canvasAspect: aspect)
                }
            }
            action.accessibilityIdentifier = "editor.layout.\(identifier)"
            return action
        }
        return [
            UIMenu(options: .displayInline, children: presetActions),
            UIMenu(options: .displayInline, children: shapeActions),
        ]
    }

    @objc private func swapTapped() {
        guard !currentLayout.isSingle else { return }
        update { $0.swap() }
    }

    @objc private func everywhereTapped() {
        // With automatic cuts this is how the small picture is placed for the whole video: who is large stays.
        if let autoCut {
            timeline.setEverywhere(currentLayout, keeping: autoCut)
        } else {
            timeline.setEverywhere(currentLayout)
        }
        refresh()
        scheduleSave()
    }

    private func resetMenu() -> UIMenu {
        let reset = UIAction(
            title: L10n.tr("editor.reset.confirm"),
            image: UIImage(systemName: "arrow.uturn.backward"),
            attributes: .destructive
        ) { [weak self] _ in
            guard let self, let sidecar else { return }
            stopCutAnalysis()
            timeline = sidecar.recordedTimeline
            autoCut = nil
            refresh()
            scheduleSave()
        }
        reset.accessibilityIdentifier = "editor.reset.confirm"
        return UIMenu(title: L10n.tr("editor.reset.message"), children: [reset])
    }

    private func soundMenu() -> UIMenu {
        UIMenu(children: [UIDeferredMenuElement.uncached { [weak self] completion in
            completion(self?.soundMenuItems() ?? [])
        }])
    }

    private func soundMenuItems() -> [UIMenuElement] {
        SoundMix.allCases.map { mix -> UIMenuElement in
            let action = UIAction(title: L10n.tr("editor.sound.\(mix.rawValue)")) { [weak self] _ in
                guard let self else { return }
                soundMix = mix
                refresh()
                scheduleSave()
            }
            action.accessibilityIdentifier = "editor.sound.\(mix.rawValue)"
            action.state = soundMix == mix ? .on : .off
            return action
        }
    }

    // MARK: Automatic cuts

    private var autoCutBlocker: AutoCutBlocker? {
        sidecar?.autoCutBlocker(isVideo: isVideo, timeline: timeline)
    }

    /// The pace of the automatic cuts that are still as they were made.
    private var appliedPace: CutPace? {
        autoCut.flatMap { timeline.hasOwnSwaps(since: $0) ? nil : $0.pace }
    }

    /// A recording that cannot get automatic cuts keeps the tool: its menu says why.
    private func updateAutoCutTool() {
        let blocker = autoCutBlocker
        // Stays usable while the sound is read: its menu cancels.
        autoCutButton.isEnabled = sidecar != nil && !isUnreadable && exportTask == nil
        autoCutButton.configuration?.baseForegroundColor = blocker == nil ? nil : .tertiaryLabel
        let reason = blocker.map { L10n.tr("editor.autoCut.unavailable.\($0.rawValue)") }
        let applied = appliedPace.map { L10n.tr("editor.autoCut.\($0.rawValue)") }
        autoCutButton.accessibilityValue = reason ?? applied
    }

    private func autoCutMenu() -> UIMenu {
        UIMenu(children: [UIDeferredMenuElement.uncached { [weak self] completion in
            completion(self?.autoCutMenuItems() ?? [])
        }])
    }

    private func autoCutMenuItems() -> [UIMenuElement] {
        if cutAnalysis != nil {
            let cancel = UIAction(
                title: L10n.tr("common.cancel"),
                image: UIImage(systemName: "xmark")
            ) { [weak self] _ in
                self?.stopCutAnalysis()
            }
            cancel.accessibilityIdentifier = "editor.autoCut.cancel"
            return [cancel]
        }
        let blocker = autoCutBlocker
        let applied = appliedPace
        let paces = CutPace.allCases.map { pace -> UIMenuElement in
            let action = UIAction(
                title: L10n.tr("editor.autoCut.\(pace.rawValue)"),
                attributes: blocker == nil ? [] : .disabled
            ) { [weak self] _ in
                self?.discardingOwnChanges(button: "editor.autoCut.discard.replace") { [weak self] in
                    self?.findCuts(pace)
                }
            }
            action.accessibilityIdentifier = "editor.autoCut.\(pace.rawValue)"
            action.state = applied == pace ? .on : .off
            return action
        }
        if let blocker {
            let reason = L10n.tr("editor.autoCut.unavailable.\(blocker.rawValue)")
            return [UIMenu(title: reason, options: .displayInline, children: paces)]
        }
        guard let autoCut, timeline.removingCuts(autoCut) != timeline else { return paces }
        let remove = UIAction(
            title: L10n.tr("editor.autoCut.remove"),
            image: UIImage(systemName: "trash"),
            attributes: .destructive
        ) { [weak self] _ in
            self?.discardingOwnChanges(button: "editor.autoCut.discard.remove") { [weak self] in
                self?.removeCuts()
            }
        }
        remove.accessibilityIdentifier = "editor.autoCut.remove"
        return paces + [UIMenu(options: .displayInline, children: [remove])]
    }

    /// Cuts changed by hand would be lost without a way back: asks first, with `button` to go ahead.
    private func discardingOwnChanges(button: String, then proceed: @escaping @MainActor () -> Void) {
        guard let autoCut, timeline.hasOwnSwaps(since: autoCut) else {
            proceed()
            return
        }
        let alert = UIAlertController(
            title: L10n.tr("editor.autoCut.discard.title"),
            message: L10n.tr("editor.autoCut.discard.message"),
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: L10n.tr(button), style: .destructive) { _ in
            proceed()
        })
        alert.addAction(UIAlertAction(title: L10n.tr("common.cancel"), style: .cancel))
        present(alert, animated: true)
    }

    private func removeCuts() {
        guard let autoCut else { return }
        timeline = timeline.removingCuts(autoCut)
        self.autoCut = nil
        refresh()
        scheduleSave()
    }

    private func findCuts(_ pace: CutPace, chosenFor: [AutoCut]? = nil) {
        guard let sidecar, cutAnalysis == nil, exportTask == nil else { return }
        cutRun += 1
        let run = cutRun
        let directory = item.directory
        let chosenFor = chosenFor ?? timeline.largePictures
        runningCut = (pace, chosenFor)
        cutPercent = 0
        let report: @Sendable (Double) -> Void = { [weak self] value in
            Task { @MainActor [weak self] in
                self?.cutsProgressed(value, run: run)
            }
        }
        cutAnalysis = Task.detached(priority: .userInitiated) { [weak self] in
            do {
                let speakers = try await SoundAnalysis.analyze(
                    sidecar: sidecar,
                    directory: directory,
                    pace: pace,
                    progress: report
                )
                await self?.cutsFound(speakers, pace: pace, run: run, chosenFor: chosenFor)
            } catch {
                await self?.cutsFailed(error, run: run)
            }
        }
        exportButton.isEnabled = false
        keepAwake()
        updateAutoCutTool()
        clearStatus()
        UIAccessibility.post(notification: .announcement, argument: statusLabel.text)
    }

    private func cutsProgressed(_ value: Double, run: Int) {
        guard run == cutRun, cutAnalysis != nil else { return }
        cutPercent = Int(value * 100)
        updateStatus()
    }

    private func endCutAnalysis() {
        cutRun += 1
        cutAnalysis = nil
        keepAwake()
        exportButton.isEnabled = exportTask == nil && !isUnreadable && !isAnalysing
        updateAutoCutTool()
        updateStatus()
    }

    private func stopCutAnalysis() {
        guard let cutAnalysis else { return }
        cutAnalysis.cancel()
        endCutAnalysis()
    }

    private func cutsFound(_ speakers: SpeakerAnalysis, pace: CutPace, run: Int, chosenFor: [AutoCut]) {
        guard run == cutRun else { return }
        endCutAnalysis()
        guard !speakers.cuts.isEmpty else {
            let result = L10n.tr(speakers.lostSides ? "editor.autoCut.lost" : "editor.autoCut.none")
            announce(statusLine(result, soundEndNote(speakers), outcome))
            return
        }
        // Pictures swapped while the sound was read were not agreed to. It asks only where there are earlier cuts:
        // without them the record keeps those swaps, and removing the cuts brings them back.
        if timeline.largePictures == chosenFor {
            apply(speakers, pace: pace)
        } else {
            discardingOwnChanges(button: "editor.autoCut.discard.replace") { [weak self] in
                self?.apply(speakers, pace: pace)
            }
        }
    }

    private func apply(_ speakers: SpeakerAnalysis, pace: CutPace) {
        let cuts = speakers.cuts
        // What a search for faces said while the sound was read, which the refresh forgets.
        let faces = outcome
        let applied = timeline.cut(cuts, pace: pace, replacing: autoCut)
        timeline = applied.timeline
        autoCut = applied.record
        refresh()
        scheduleSave()
        // A stretch side by side has no large picture to change.
        let count = cuts.dropFirst().count(where: { timeline.layout(at: $0.time).pipIndex != nil })
        let result = count == 1 ? L10n.tr("editor.autoCut.done.one") : L10n.format("editor.autoCut.done", count)
        announce(statusLine(result, soundEndNote(speakers), faces))
    }

    /// The cuts stop where front and back sound does.
    private func soundEndNote(_ speakers: SpeakerAnalysis) -> String? {
        speakers.sidesEnd
            .flatMap { timeFormatter.string(from: $0.rounded(.down)) }
            .map { L10n.format("editor.autoCut.soundEnds", $0) }
    }

    private func cutsFailed(_ error: Error, run: Int) {
        guard run == cutRun else { return }
        endCutAnalysis()
        Diagnostics.shared.log("cuts", "failed: \(error)")
        announce(statusLine(L10n.tr("editor.autoCut.failed"), outcome))
    }

    private func setChoosingSection(_ choosing: Bool) {
        isChoosingSection = choosing && currentLayout.pipIndex != nil
        clearStatus()
        updateHint()
        layoutOverlays()
    }

    private func showSection(_ position: Double) {
        let layout = currentLayout
        guard let index = layout.pipIndex else { return }
        let camera = layout.panes[index].camera
        guard let aspect = sourceAspect(for: camera) else { return }
        let canvasAspect = canvas.aspect
        let mirrored = isMirrored(camera)
        let shown = shownLayout
        update {
            $0.takeSection(paneAt: index, from: shown)
            $0.setCropSection(
                position,
                paneAt: index,
                canvasAspect: canvasAspect,
                sourceAspect: aspect,
                mirrored: mirrored
            )
        }
    }

    // MARK: Gestures

    private var mapping: ViewMapping {
        ViewMapping(
            viewWidth: Double(stage.bounds.width),
            viewHeight: Double(stage.bounds.height),
            canvas: canvas
        )
    }

    private func canvasPoint(_ recognizer: UIGestureRecognizer) -> LayoutPoint {
        let location = recognizer.location(in: stage)
        let size = stage.bounds.size
        guard size.width > 0, size.height > 0 else { return .center }
        return mapping.canvasPoint(view: LayoutPoint(
            x: Double(location.x / size.width),
            y: Double(location.y / size.height)
        ))
    }

    private func canvasDelta(_ translation: CGPoint) -> LayoutPoint? {
        let size = stage.bounds.size
        guard size.width > 0, size.height > 0 else { return nil }
        return mapping.canvasDelta(view: LayoutPoint(
            x: Double(translation.x / size.width),
            y: Double(translation.y / size.height)
        ))
    }

    private func buildGestures() {
        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan))
        pan.maximumNumberOfTouches = 1
        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(handlePinch))
        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(handleDoubleTap))
        doubleTap.numberOfTapsRequired = 2
        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap))
        tap.require(toFail: doubleTap)
        for recognizer in [pan, pinch, doubleTap, tap] {
            stage.addGestureRecognizer(recognizer)
        }
        pipHandle.addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(handleResize)))
    }

    @objc private func handlePan(_ recognizer: UIPanGestureRecognizer) {
        switch recognizer.state {
        case .began:
            drag = currentLayout.drag(startingAt: canvasPoint(recognizer), choosingSection: isChoosingSection)
            beginTouch()
        case .changed:
            let translation = recognizer.translation(in: stage)
            recognizer.setTranslation(.zero, in: stage)
            guard let drag, let delta = canvasDelta(translation) else { return }
            let point = canvasPoint(recognizer)
            let canvasAspect = canvas.aspect
            let shown = shownLayout
            update { layout in
                // A section dragged by hand starts from where the face had it.
                if case let .crop(index) = drag {
                    layout.takeSection(paneAt: index, from: shown)
                }
                layout.apply(
                    drag,
                    delta: delta,
                    at: point,
                    canvasAspect: canvasAspect,
                    sourceAspect: sourceAspect(for:),
                    mirrored: isMirrored
                )
            }
        case .ended, .cancelled, .failed:
            if case .pip? = drag {
                let aspect = canvas.aspect
                update { $0.snapPiP(canvasAspect: aspect, within: LayoutLimits.pipAttachDistance) }
            }
            drag = nil
            endTouch()
        default:
            break
        }
    }

    @objc private func handlePinch(_ recognizer: UIPinchGestureRecognizer) {
        switch recognizer.state {
        case .began:
            if recognizer.numberOfTouches >= 2 {
                let first = recognizer.location(ofTouch: 0, in: stage)
                let second = recognizer.location(ofTouch: 1, in: stage)
                pinchAxis = PinchAxis(dx: Double(first.x - second.x), dy: Double(first.y - second.y))
            } else {
                pinchAxis = .uniform
            }
            pinchedPiP = false
            beginTouch()
        case .changed:
            let scale = Double(recognizer.scale)
            recognizer.scale = 1
            let point = canvasPoint(recognizer)
            let aspect = canvas.aspect
            let axis = pinchAxis
            let choosing = isChoosingSection
            var resized = false
            update { layout in
                resized = layout.pinch(
                    scale: scale,
                    at: point,
                    axis: axis,
                    turned: false,
                    choosingSection: choosing,
                    canvasAspect: aspect
                )
            }
            if resized {
                pinchedPiP = true
            }
        case .ended, .cancelled, .failed:
            if pinchedPiP {
                let aspect = canvas.aspect
                update { $0.settlePiP(canvasAspect: aspect) }
            }
            pinchedPiP = false
            endTouch()
        default:
            break
        }
    }

    @objc private func handleResize(_ recognizer: UIPanGestureRecognizer) {
        switch recognizer.state {
        case .began:
            resizeCorner = currentLayout.pipResizeCorner
            beginTouch()
        case .changed:
            let translation = recognizer.translation(in: stage)
            recognizer.setTranslation(.zero, in: stage)
            guard let corner = resizeCorner, let delta = canvasDelta(translation) else { return }
            let aspect = canvas.aspect
            update { $0.resizePiP(corner: corner, by: delta, canvasAspect: aspect) }
        case .ended, .cancelled, .failed:
            resizeCorner = nil
            let aspect = canvas.aspect
            update { $0.settlePiP(canvasAspect: aspect) }
            endTouch()
        default:
            break
        }
    }

    /// A tap on the small picture starts choosing its section, the next one anywhere ends it.
    @objc private func handleTap(_ recognizer: UITapGestureRecognizer) {
        if isChoosingSection {
            setChoosingSection(false)
        } else if let pip = currentLayout.pipIndex, currentLayout.panes[pip].frame.contains(canvasPoint(recognizer)) {
            setChoosingSection(true)
        }
    }

    @objc private func handleDoubleTap() {
        swapTapped()
    }

    // MARK: Playback

    @objc private func playTapped() {
        guard let video else { return }
        if video.isPlaying {
            video.pause()
        } else {
            setChoosingSection(false)
            video.play()
        }
    }

    @objc private func scrubBegan() {
        isScrubbing = true
        wasPlaying = video?.isPlaying ?? false
        video?.pause()
    }

    @objc private func scrubbed() {
        video?.seek(to: Double(scrubber.value))
        updateTimeLabel()
    }

    @objc private func scrubEnded() {
        isScrubbing = false
        video?.seek(to: Double(scrubber.value))
        if wasPlaying {
            video?.play()
        }
    }

    private func updatePlayButton() {
        let playing = video?.isPlaying ?? false
        playButton.configuration?.image = UIImage(systemName: playing ? "pause.fill" : "play.fill")
        playButton.accessibilityLabel = L10n.tr(playing ? "editor.pause" : "editor.play")
        playButton.accessibilityValue = playing ? "playing" : "paused"
        updateHint()
    }

    private func updateTimeLabel() {
        let shown = isScrubbing ? Double(scrubber.value) : time
        let total = video?.duration ?? 0
        let current = timeFormatter.string(from: shown.rounded(.down)) ?? "0:00"
        let length = timeFormatter.string(from: total.rounded()) ?? "0:00"
        timeLabel.text = "\(current) / \(length)"
    }

    // MARK: Export

    @objc private func startExport() {
        guard exportTask == nil, !isAnalysing, let sidecarURL = item.sidecar, let sidecar else { return }
        save()
        video?.pause()
        let timeline = timeline
        let output = item.exportURL
        let directory = item.directory
        let quality = SettingsStore.shared.settings.videoQuality
        let kind = item.kind
        let report: @Sendable (Double) -> Void = { [weak self] value in
            Task { @MainActor [weak self] in
                self?.exportProgressed(value)
            }
        }
        clearStatus()
        setExporting(true)
        exportTask = Task.detached(priority: .userInitiated) { [weak self] in
            do {
                if kind == .video {
                    _ = try await Recompositor.export(
                        sidecarURL: sidecarURL,
                        choice: .timeline(timeline),
                        output: output,
                        quality: quality,
                        progress: report
                    )
                } else {
                    try EditorViewController.exportPhoto(
                        sidecar: sidecar,
                        directory: directory,
                        layout: timeline.layout(at: 0),
                        output: output
                    )
                }
                Library.saveToPhotos([output], kind: kind, directory: directory, location: sidecar.location) { _ in }
                await self?.exportFinished()
            } catch {
                let cancelled = error is CancellationError || Task.isCancelled
                try? FileManager.default.removeItem(at: output)
                if !cancelled {
                    Diagnostics.shared.log("editor", "export failed: \(error)")
                }
                await self?.exportFailed(cancelled: cancelled)
            }
        }
        keepAwake()
        updateAutoCutTool()
    }

    /// The photo at full size, composed as the preview shows it.
    private nonisolated static func exportPhoto(
        sidecar: Sidecar,
        directory: URL,
        layout: LayoutState,
        output: URL
    ) throws {
        var photos: [CameraPosition: Data] = [:]
        for camera in CameraPosition.allCases {
            let name = camera == .front ? sidecar.files.front : sidecar.files.back
            photos[camera] = try Data(contentsOf: directory.appendingPathComponent(name))
        }
        let aspects = photos.compactMapValues { data in
            CIImage(data: data, options: [.applyOrientationProperty: true])
                .map { Double($0.extent.width / $0.extent.height) }
        }
        let drawn = FacePaths(sidecar).resolve(layout, at: 0, canvasAspect: sidecar.canvas.aspect) { aspects[$0] }
        guard let data = PhotoComposer.compose(
            photos: photos,
            layout: drawn,
            canvas: sidecar.canvas,
            mirrorFront: sidecar.mirrorFront,
            mirrorBack: sidecar.mirrorBack ?? false
        )
        else {
            throw RecompositorError.writer("photo")
        }
        try data.write(to: output, options: .atomic)
    }

    private func exportProgressed(_ value: Double) {
        guard exportTask != nil else { return }
        progressView.progress = Float(value)
    }

    private func setExporting(_ exporting: Bool) {
        exportButton.isEnabled = !exporting && !isAnalysing
        exportButton.configuration?.title = exporting ? L10n.tr("editor.exporting") : exportTitle
        progressView.progress = 0
        progressView.isHidden = !exporting || !isVideo
        if exporting {
            shareButton.isHidden = true
        }
    }

    private func exportFinished() {
        exportTask = nil
        keepAwake()
        setExporting(false)
        updateAutoCutTool()
        announce(L10n.tr("editor.exported"))
        shareButton.isHidden = false
        Library.shared.notify()
    }

    private func exportFailed(cancelled: Bool) {
        exportTask = nil
        keepAwake()
        setExporting(false)
        updateAutoCutTool()
        if !cancelled {
            announce(L10n.tr("editor.failed"))
        }
        Library.shared.notify()
    }

    @objc private func shareExport() {
        let controller = UIActivityViewController(activityItems: [item.exportURL], applicationActivities: nil)
        controller.popoverPresentationController?.sourceView = shareButton
        present(controller, animated: true)
    }

    /// The status takes the place of the hint until the next edit: a row of its own would shrink the picture. It
    /// says what the last action came to and what still runs, the analysis of the sound, which was asked for, before
    /// the search for faces.
    private func updateStatus() {
        var parts = outcome.map { [$0] } ?? []
        if cutAnalysis != nil {
            parts.append(L10n.format("editor.autoCut.listening", cutPercent))
        } else if analysis != nil {
            parts.append(L10n.format("editor.face.analysing", facePercent))
        }
        statusLabel.text = parts.joined(separator: " · ")
        statusLabel.isHidden = parts.isEmpty
        hintLabel.isHidden = !parts.isEmpty
    }

    private func showStatus(_ text: String) {
        outcome = text
        updateStatus()
    }

    /// A status that is also spoken.
    private func announce(_ text: String) {
        showStatus(text)
        UIAccessibility.post(notification: .announcement, argument: text)
    }

    /// What a search for faces came to follows what may have started it, such as the number of cuts.
    private func announceAfter(_ text: String) {
        // The searches of the two cameras may come to the same.
        announce(outcome?.hasSuffix(text) == true ? statusLine(outcome) : statusLine(outcome, text))
    }

    private func statusLine(_ parts: String?...) -> String {
        parts.compactMap(\.self).joined(separator: " · ")
    }

    private func showUnreadable() {
        isUnreadable = true
        showStatus(L10n.tr("editor.unreadable"))
        updateAutoCutTool()
    }

    /// Forgets what the last action came to; what still runs stays.
    private func clearStatus() {
        guard !isUnreadable else { return }
        outcome = nil
        updateStatus()
    }

    // MARK: Views

    private func buildStage() {
        stage.backgroundColor = .black
        stage.clipsToBounds = true
        stage.layer.cornerRadius = 10
        stage.layer.cornerCurve = .continuous
        stage.isAccessibilityElement = true
        stage.accessibilityIdentifier = "editor.canvas"
        stage.accessibilityLabel = L10n.tr(isVideo ? "editor.canvas.video" : "editor.canvas.photo")
        stage.accessibilityTraits = .image
        stage.accessibilityCustomActions = [
            UIAccessibilityCustomAction(name: L10n.tr("capture.swap")) { [weak self] _ in
                self?.swapTapped()
                return true
            },
            UIAccessibilityCustomAction(name: L10n.tr("capture.section.title")) { [weak self] _ in
                guard let self else { return false }
                setChoosingSection(!isChoosingSection)
                return true
            },
        ]
        stage.translatesAutoresizingMaskIntoConstraints = false
        canvasArea.translatesAutoresizingMaskIntoConstraints = false
        canvasArea.addSubview(stage)
        let aspect = CGFloat(canvas.aspect)
        let fillWidth = stage.widthAnchor.constraint(equalTo: canvasArea.widthAnchor)
        fillWidth.priority = .defaultHigh
        let fillHeight = stage.heightAnchor.constraint(equalTo: canvasArea.heightAnchor)
        fillHeight.priority = .defaultHigh
        NSLayoutConstraint.activate([
            stage.centerXAnchor.constraint(equalTo: canvasArea.centerXAnchor),
            stage.centerYAnchor.constraint(equalTo: canvasArea.centerYAnchor),
            stage.widthAnchor.constraint(equalTo: stage.heightAnchor, multiplier: aspect),
            stage.widthAnchor.constraint(lessThanOrEqualTo: canvasArea.widthAnchor),
            stage.heightAnchor.constraint(lessThanOrEqualTo: canvasArea.heightAnchor),
            fillWidth,
            fillHeight,
        ])
    }

    private func configureTool(_ button: UIButton, symbol: String, title: String, identifier: String) {
        var configuration = UIButton.Configuration.gray()
        configuration.image = UIImage(
            systemName: symbol,
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .medium)
        )
        configuration.title = title
        configuration.imagePlacement = .top
        configuration.imagePadding = 4
        let font = UIFont.preferredFont(forTextStyle: .caption2)
        configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
            var attributes = attributes
            attributes.font = font
            return attributes
        }
        configuration.cornerStyle = .large
        // Six tools in a row leave each little room.
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 2, bottom: 8, trailing: 2)
        configuration.titleLineBreakMode = .byTruncatingTail
        button.configuration = configuration
        button.accessibilityIdentifier = identifier
    }

    private var exportTitle: String {
        L10n.tr(isVideo ? "editor.export.video" : "editor.export.photo")
    }

    private func buildControls() {
        var play = UIButton.Configuration.plain()
        play.image = UIImage(systemName: "play.fill")
        playButton.configuration = play
        playButton.accessibilityIdentifier = "editor.play"
        playButton.addTarget(self, action: #selector(playTapped), for: .touchUpInside)
        playButton.widthAnchor.constraint(equalToConstant: 44).isActive = true
        playButton.heightAnchor.constraint(equalToConstant: 44).isActive = true

        scrubber.accessibilityIdentifier = "editor.scrubber"
        scrubber.accessibilityLabel = L10n.tr("editor.scrubber")
        scrubber.minimumValue = 0
        scrubber.maximumValue = 1
        scrubber.addTarget(self, action: #selector(scrubBegan), for: .touchDown)
        scrubber.addTarget(self, action: #selector(scrubbed), for: .valueChanged)
        scrubber.addTarget(self, action: #selector(scrubEnded), for: [.touchUpInside, .touchUpOutside, .touchCancel])
        marks.slider = scrubber
        marks.isUserInteractionEnabled = false
        marks.translatesAutoresizingMaskIntoConstraints = false

        timeLabel.font = .monospacedDigitSystemFont(ofSize: 13, weight: .regular)
        timeLabel.textColor = .secondaryLabel
        timeLabel.setContentHuggingPriority(.required, for: .horizontal)
        timeLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        timeLabel.accessibilityIdentifier = "editor.time"

        let scrubberStack = UIView()
        scrubber.translatesAutoresizingMaskIntoConstraints = false
        scrubberStack.addSubview(scrubber)
        scrubberStack.addSubview(marks)
        NSLayoutConstraint.activate([
            scrubber.topAnchor.constraint(equalTo: scrubberStack.topAnchor),
            scrubber.leadingAnchor.constraint(equalTo: scrubberStack.leadingAnchor),
            scrubber.trailingAnchor.constraint(equalTo: scrubberStack.trailingAnchor),
            marks.topAnchor.constraint(equalTo: scrubber.bottomAnchor),
            marks.leadingAnchor.constraint(equalTo: scrubberStack.leadingAnchor),
            marks.trailingAnchor.constraint(equalTo: scrubberStack.trailingAnchor),
            marks.heightAnchor.constraint(equalToConstant: 8),
            marks.bottomAnchor.constraint(equalTo: scrubberStack.bottomAnchor),
        ])
        for view in [playButton, scrubberStack, timeLabel] {
            timeRow.addArrangedSubview(view)
        }
        timeRow.axis = .horizontal
        timeRow.alignment = .center
        timeRow.spacing = 8
        timeRow.isHidden = !isVideo
        updateTimeLabel()

        configureTool(
            layoutButton,
            symbol: "rectangle.on.rectangle",
            title: L10n.tr("capture.layout.title"),
            identifier: "editor.layout"
        )
        layoutButton.showsMenuAsPrimaryAction = true
        layoutButton.menu = layoutMenu()
        configureTool(
            swapButton,
            symbol: "arrow.triangle.2.circlepath",
            title: L10n.tr("editor.swap"),
            identifier: "editor.swap"
        )
        swapButton.accessibilityLabel = L10n.tr("capture.swap")
        swapButton.addTarget(self, action: #selector(swapTapped), for: .touchUpInside)
        configureTool(
            everywhereButton,
            symbol: "arrow.left.and.right",
            title: L10n.tr("editor.everywhere"),
            identifier: "editor.everywhere"
        )
        everywhereButton.addTarget(self, action: #selector(everywhereTapped), for: .touchUpInside)
        everywhereButton.isHidden = !isVideo
        configureTool(
            resetButton,
            symbol: "arrow.uturn.backward",
            title: L10n.tr("editor.reset"),
            identifier: "editor.reset"
        )
        resetButton.showsMenuAsPrimaryAction = true
        resetButton.menu = resetMenu()
        configureTool(
            soundButton,
            symbol: "speaker.wave.2",
            title: L10n.tr("editor.sound"),
            identifier: "editor.sound"
        )
        soundButton.accessibilityLabel = L10n.tr("editor.sound")
        soundButton.showsMenuAsPrimaryAction = true
        soundButton.menu = soundMenu()
        soundButton.isHidden = !hasSideSounds
        configureTool(
            autoCutButton,
            symbol: "scissors",
            title: L10n.tr("editor.autoCut"),
            identifier: "editor.autoCut"
        )
        autoCutButton.accessibilityLabel = L10n.tr("editor.autoCut")
        autoCutButton.showsMenuAsPrimaryAction = true
        autoCutButton.menu = autoCutMenu()
        autoCutButton.isHidden = !isVideo

        hintLabel.font = .preferredFont(forTextStyle: .footnote)
        hintLabel.adjustsFontForContentSizeCategory = true
        hintLabel.textColor = .secondaryLabel
        hintLabel.textAlignment = .center
        hintLabel.numberOfLines = 0
        hintLabel.accessibilityIdentifier = "editor.hint"

        exportButton.configuration?.title = exportTitle
        exportButton.configuration?.buttonSize = .large
        exportButton.configuration?.cornerStyle = .capsule
        exportButton.accessibilityIdentifier = "editor.export"
        exportButton.addTarget(self, action: #selector(startExport), for: .touchUpInside)

        progressView.accessibilityIdentifier = "editor.progress"
        progressView.isHidden = true
        progressView.translatesAutoresizingMaskIntoConstraints = false

        statusLabel.font = .preferredFont(forTextStyle: .footnote)
        statusLabel.adjustsFontForContentSizeCategory = true
        statusLabel.textColor = .secondaryLabel
        statusLabel.textAlignment = .center
        statusLabel.numberOfLines = 0
        statusLabel.accessibilityIdentifier = "editor.status"
        statusLabel.isHidden = true

        shareButton.configuration?.title = L10n.tr("library.share")
        shareButton.configuration?.image = UIImage(systemName: "square.and.arrow.up")
        shareButton.configuration?.imagePadding = 6
        shareButton.configuration?.buttonSize = .large
        shareButton.configuration?.cornerStyle = .capsule
        shareButton.setContentHuggingPriority(.required, for: .horizontal)
        shareButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        shareButton.accessibilityIdentifier = "editor.share"
        shareButton.addTarget(self, action: #selector(shareExport), for: .touchUpInside)
        shareButton.isHidden = true
    }

    private func buildLayout() {
        let tools = UIStackView(arrangedSubviews: [
            layoutButton, swapButton, everywhereButton, soundButton, autoCutButton, resetButton,
        ])
        tools.axis = .horizontal
        tools.spacing = 8
        fillToolRow(with: tools)
        let exportRow = UIStackView(arrangedSubviews: [exportButton, shareButton])
        exportRow.axis = .horizontal
        exportRow.spacing = 8
        let controls = UIStackView(arrangedSubviews: [timeRow, toolRow, hintLabel, statusLabel, exportRow])
        controls.axis = .vertical
        controls.spacing = 12
        controls.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(canvasArea)
        view.addSubview(controls)
        view.addSubview(progressView)
        let guide = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            canvasArea.topAnchor.constraint(equalTo: guide.topAnchor, constant: 8),
            canvasArea.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: 16),
            canvasArea.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -16),
            canvasArea.bottomAnchor.constraint(equalTo: controls.topAnchor, constant: -12),
            controls.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: 16),
            controls.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -16),
            controls.bottomAnchor.constraint(equalTo: guide.bottomAnchor, constant: -8),
            // Between the hint and the button, where it takes no room from the picture.
            progressView.centerYAnchor.constraint(equalTo: exportRow.topAnchor, constant: -controls.spacing / 2),
            progressView.leadingAnchor.constraint(equalTo: exportRow.leadingAnchor, constant: 16),
            progressView.trailingAnchor.constraint(equalTo: exportRow.trailingAnchor, constant: -16),
        ])
    }

    /// The tools as wide as the screen while their titles fit, equal as far as they allow, and wider with the row
    /// scrolling when they do not, as with larger text.
    private func fillToolRow(with tools: UIStackView) {
        let shown = tools.arrangedSubviews.filter { !$0.isHidden }
        for tool in shown {
            tool.setContentHuggingPriority(.fittingSizeLevel, for: .horizontal)
            tool.setContentCompressionResistancePriority(.required, for: .horizontal)
        }
        for tool in shown.dropFirst() {
            let equal = tool.widthAnchor.constraint(equalTo: shown[0].widthAnchor)
            equal.priority = .defaultLow
            equal.isActive = true
        }
        toolRow.addSubview(tools)
        tools.translatesAutoresizingMaskIntoConstraints = false
        let content = toolRow.contentLayoutGuide
        let visible = toolRow.frameLayoutGuide
        let fill = tools.widthAnchor.constraint(equalTo: visible.widthAnchor)
        fill.priority = .defaultHigh
        NSLayoutConstraint.activate([
            tools.topAnchor.constraint(equalTo: content.topAnchor),
            tools.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            tools.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            tools.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            tools.heightAnchor.constraint(equalTo: visible.heightAnchor),
            tools.widthAnchor.constraint(greaterThanOrEqualTo: visible.widthAnchor),
            fill,
        ])
    }

    private func buildOverlays() {
        pipHandle.image = UIImage(
            systemName: "arrow.up.left.and.arrow.down.right",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .bold)
        )
        pipHandle.tintColor = .white
        pipHandle.contentMode = .center
        pipHandle.backgroundColor = UIColor.black.withAlphaComponent(0.55)
        pipHandle.layer.cornerRadius = 15
        pipHandle.layer.borderWidth = 1
        pipHandle.layer.borderColor = UIColor.white.withAlphaComponent(0.7).cgColor
        pipHandle.isUserInteractionEnabled = true
        pipHandle.isAccessibilityElement = true
        pipHandle.accessibilityIdentifier = "editor.pipHandle"
        pipHandle.accessibilityLabel = L10n.tr("capture.pipHandle")
        pipHandle.bounds = CGRect(x: 0, y: 0, width: 30, height: 30)
        pipHandle.isHidden = true
        view.addSubview(pipHandle)

        sectionOutline.isUserInteractionEnabled = false
        sectionOutline.layer.borderWidth = 2
        sectionOutline.layer.borderColor = UIColor.systemYellow.cgColor
        sectionOutline.isHidden = true
        view.insertSubview(sectionOutline, belowSubview: pipHandle)
        sectionBar.isHidden = true
        sectionBar.onSelect = { [weak self] position in self?.showSection(position) }
        sectionBar.onFollow = { [weak self] in self?.update { $0.setFollowsFace(!$0.followsFace) } }
        sectionBar.onDone = { [weak self] in self?.setChoosingSection(false) }
        view.addSubview(sectionBar)
    }

    /// The handle on the corner of the small picture that points to the middle, or the outline and the buttons
    /// while its section is chosen.
    private func layoutOverlays() {
        guard isViewLoaded, stage.bounds.width > 0 else { return }
        let layout = shownLayout
        guard let index = layout.pipIndex else {
            isChoosingSection = false
            pipHandle.isHidden = true
            sectionOutline.isHidden = true
            sectionBar.isHidden = true
            return
        }
        let pane = layout.panes[index]
        let shown = mapping.viewRect(canvas: pane.frame)
        let size = stage.bounds.size
        let local = CGRect(
            x: shown.x * size.width,
            y: shown.y * size.height,
            width: shown.width * size.width,
            height: shown.height * size.height
        )
        let frame = stage.convert(local, to: view)
        let stageFrame = stage.convert(stage.bounds, to: view)

        sectionOutline.isHidden = !isChoosingSection
        sectionBar.isHidden = !isChoosingSection
        pipHandle.isHidden = isChoosingSection
        if isChoosingSection {
            sectionOutline.frame = frame
            sectionOutline.layer.cornerRadius = pane.radius(width: frame.width, height: frame.height)
            let axis = sourceAspect(for: pane.camera).flatMap { aspect in
                pane.cropAxis(canvasAspect: canvas.aspect, sourceAspect: aspect)
            }
            sectionBar.show(axis: axis, quarterTurns: 0, follows: layout.followsFace)
            let half = SectionBar.size.height / 2
            let wanted = frame.midY > stageFrame.midY ? frame.minY - 12 - half : frame.maxY + 12 + half
            let top = stageFrame.minY + 8 + half
            let bottom = stageFrame.maxY - 8 - half
            sectionBar.center = CGPoint(x: stageFrame.midX, y: max(top, min(wanted, bottom)))
            return
        }
        guard let corner = resizeCorner ?? layout.pipResizeCorner else {
            pipHandle.isHidden = true
            return
        }
        let reach = stageFrame.insetBy(dx: 16, dy: 16)
        pipHandle.center = CGPoint(
            x: max(reach.minX, min(corner.isRight ? frame.maxX : frame.minX, reach.maxX)),
            y: max(reach.minY, min(corner.isBottom ? frame.maxY : frame.minY, reach.maxY))
        )
        pipHandle.transform = corner.isRight == corner.isBottom ? .identity : CGAffineTransform(rotationAngle: .pi / 2)
    }

    private func updateHint() {
        let key = if isChoosingSection {
            "editor.hint.section"
        } else if video?.isPlaying == true {
            "editor.hint.playing"
        } else if isVideo, !timeline.isSingle {
            "editor.hint.marks"
        } else if isVideo {
            "editor.hint.video"
        } else {
            "editor.hint.photo"
        }
        hintLabel.text = L10n.tr(key)
    }

    /// UI tests read the layout on the screen here.
    private func updateCanvasValue() {
        let layout = currentLayout
        var value = "\(layout.preset.rawValue),\(layout.primary.rawValue),\(timeline.events.count)"
        if let index = layout.followingPane {
            value += ",face"
            if facePaths.hasFaces(of: layout.panes[index].camera) {
                value += ",tracked"
            }
        }
        if analysis != nil {
            value += ",analysing"
        }
        stage.accessibilityValue = value
    }
}

/// Small ticks below the scrubber where the layout changes.
final class TimelineMarksView: UIView {
    weak var slider: UISlider?
    var marks: [Double] = [] {
        didSet {
            if marks != oldValue {
                setNeedsDisplay()
            }
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        contentMode = .redraw
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    override func draw(_: CGRect) {
        guard let slider else { return }
        let track = slider.trackRect(forBounds: slider.bounds)
        let thumb = slider.thumbRect(forBounds: slider.bounds, trackRect: track, value: slider.minimumValue)
        // The thumb's centre runs from half a thumb inside one end of the track to the other.
        let start = slider.convert(CGPoint(x: thumb.midX, y: 0), to: self).x
        let end = start + track.width - thumb.width
        UIColor.systemYellow.setFill()
        for mark in marks {
            let x = start + CGFloat(mark) * (end - start)
            UIBezierPath(roundedRect: CGRect(x: x - 1, y: 0, width: 2, height: bounds.height), cornerRadius: 1).fill()
        }
    }
}
