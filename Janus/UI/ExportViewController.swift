@preconcurrency import AVFoundation
import AVKit
import JanusKit
import UIKit

final class ExportViewController: UIViewController {
    private static let previewSeconds = 0.3
    private let item: LibraryItem
    private let sidecar: Sidecar?
    /// Place, size and section of the small picture as chosen here; starts as recorded.
    private var pipPane: Pane?
    private let previewView = ExportPreviewView()
    private let previewContainer = UIView()
    private let previewHint = UILabel()
    private let explanationLabel = UILabel()
    private let layoutCaption = UILabel()
    private let layoutControl = UISegmentedControl()
    private let primaryCaption = UILabel()
    private let primaryControl = UISegmentedControl()
    private let shapeControl = UISegmentedControl()
    private let exportButton = UIButton(configuration: .filled())
    private let progressView = UIProgressView(progressViewStyle: .default)
    private let statusLabel = UILabel()
    private let playButton = UIButton(configuration: .tinted())
    private var exportTask: Task<Void, Never>?

    init(item: LibraryItem) {
        self.item = item
        sidecar = item.sidecar.flatMap { url in
            (try? Data(contentsOf: url)).flatMap { try? Sidecar.decode($0) }
        }
        super.init(nibName: nil, bundle: nil)
        if let recorded = sidecar?.layout(at: Self.previewSeconds), let index = recorded.pipIndex {
            var pane = recorded.panes[index]
            if !isOneFile, recorded.primary != .back {
                // The section belongs to the other camera.
                pane.cropZoom = 1
                pane.cropCenter = .center
            }
            pipPane = pane
        }
    }

    /// One camera shown twice: both pictures come from the same file.
    private var isOneFile: Bool {
        sidecar?.files.isOneFile ?? false
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = L10n.tr("export.title")
        navigationItem.largeTitleDisplayMode = .never
        view.backgroundColor = .systemBackground
        buildControls()
        buildLayout()
        buildPreview()
        updatePrimaryEnabled()
        refreshPreview()
        loadPreviewImages()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if let task = exportTask {
            task.cancel()
            exportTask = nil
            UIApplication.shared.isIdleTimerDisabled = false
        }
    }

    private func buildControls() {
        explanationLabel.text = L10n.tr(isOneFile ? "export.explanation.one" : "export.explanation")
        explanationLabel.font = .preferredFont(forTextStyle: .body)
        explanationLabel.adjustsFontForContentSizeCategory = true
        explanationLabel.textColor = .secondaryLabel
        explanationLabel.numberOfLines = 0

        configureCaption(layoutCaption, key: "export.layout.title")
        let layoutTitles: [String] = [
            L10n.tr("export.layout.recorded"),
            L10n.tr("export.layout.pip"),
            L10n.tr("export.layout.side"),
            L10n.tr("export.layout.stacked"),
        ]
        configureSegments(layoutControl, titles: layoutTitles, identifier: "export.layout")
        layoutControl.apportionsSegmentWidthsByContent = true
        layoutControl.addTarget(self, action: #selector(layoutChanged), for: .valueChanged)

        configureCaption(primaryCaption, key: "export.primary.title")
        let primaryTitles: [String] = switch recordedSecondSource() {
        case .ultraWide: [L10n.tr("export.primary.wide"), L10n.tr("export.primary.ultraWide")]
        case .telephoto: [L10n.tr("export.primary.wide"), L10n.tr("export.primary.telephoto")]
        case .front, .same: [L10n.tr("export.primary.back"), L10n.tr("export.primary.front")]
        }
        configureSegments(primaryControl, titles: primaryTitles, identifier: "export.primary")
        primaryControl.addTarget(self, action: #selector(primaryChanged), for: .valueChanged)

        let shapeTitles: [String] = [
            L10n.tr("export.shape.vertical"),
            L10n.tr("export.shape.square"),
            L10n.tr("export.shape.horizontal"),
        ]
        configureSegments(shapeControl, titles: shapeTitles, identifier: "export.shape")
        shapeControl.accessibilityLabel = L10n.tr("export.shape.title")
        shapeControl.addTarget(self, action: #selector(shapeChanged), for: .valueChanged)

        exportButton.configuration?.title = L10n.tr("export.start")
        exportButton.configuration?.buttonSize = .large
        exportButton.accessibilityIdentifier = "export.start"
        exportButton.addTarget(self, action: #selector(startExport), for: .touchUpInside)

        progressView.accessibilityIdentifier = "export.progress"
        progressView.isHidden = true

        statusLabel.font = .preferredFont(forTextStyle: .footnote)
        statusLabel.adjustsFontForContentSizeCategory = true
        statusLabel.textColor = .secondaryLabel
        statusLabel.numberOfLines = 0
        statusLabel.accessibilityIdentifier = "export.status"
        statusLabel.isHidden = true

        playButton.configuration?.title = L10n.tr("export.play")
        playButton.accessibilityIdentifier = "export.play"
        playButton.addTarget(self, action: #selector(playExport), for: .touchUpInside)
        playButton.isHidden = true
    }

    private var canvasAspect: Double {
        sidecar?.canvas.aspect ?? 9.0 / 16.0
    }

    private func buildPreview() {
        previewView.canvasAspect = canvasAspect
        previewView.mirrorFront = sidecar?.mirrorFront ?? true
        previewView.mirrorBack = sidecar?.mirrorBack ?? false
        previewView.isAccessibilityElement = true
        previewView.accessibilityIdentifier = "export.preview"
        previewView.accessibilityLabel = L10n.tr("export.preview.label")
        previewView.accessibilityTraits = .image
        previewView.onMove = { [weak self] delta in
            self?.movePiP(by: delta)
        }
        previewView.onPinch = { [weak self] scale in
            self?.pinchPiP(by: scale)
        }
        previewView.onTap = { [weak self] in
            guard let self else { return }
            previewView.isChoosingSection.toggle()
            refreshPreview()
        }
        previewView.onEnd = { [weak self] in
            self?.releasePiP()
        }
        previewView.translatesAutoresizingMaskIntoConstraints = false
        previewContainer.addSubview(previewView)
        let preferred = previewView.heightAnchor.constraint(
            equalTo: view.heightAnchor,
            multiplier: 0.4
        )
        preferred.priority = .defaultHigh
        NSLayoutConstraint.activate([
            previewView.topAnchor.constraint(equalTo: previewContainer.topAnchor),
            previewView.bottomAnchor.constraint(equalTo: previewContainer.bottomAnchor),
            previewView.centerXAnchor.constraint(equalTo: previewContainer.centerXAnchor),
            previewView.widthAnchor.constraint(equalTo: previewView.heightAnchor, multiplier: canvasAspect),
            previewView.heightAnchor.constraint(lessThanOrEqualTo: view.heightAnchor, multiplier: 0.45),
            previewView.widthAnchor.constraint(lessThanOrEqualTo: previewContainer.widthAnchor),
            preferred,
        ])

        previewHint.font = .preferredFont(forTextStyle: .footnote)
        previewHint.adjustsFontForContentSizeCategory = true
        previewHint.textColor = .secondaryLabel
        previewHint.textAlignment = .center
        previewHint.numberOfLines = 0
        previewHint.accessibilityIdentifier = "export.preview.hint"
    }

    private func loadPreviewImages() {
        guard let sidecar, let url = item.sidecar else { return }
        let directory = url.deletingLastPathComponent()
        let back = directory.appendingPathComponent(sidecar.files.back)
        let front = directory.appendingPathComponent(sidecar.files.front)
        Task { [weak self] in
            let images = await Task.detached(priority: .userInitiated) {
                await ExportPreviewImages.load(back: back, front: front)
            }.value
            self?.previewView.images = images
        }
    }

    private func previewLayout() -> LayoutState {
        switch currentChoice() {
        case .recorded:
            sidecar?.layout(at: Self.previewSeconds) ?? .preset(.pip, canvasAspect: canvasAspect)
        case let .preset(preset, primary):
            .preset(preset, primary: primary, canvasAspect: canvasAspect)
        case let .custom(layout):
            layout
        }
    }

    private func refreshPreview() {
        let pip = layoutControl.selectedSegmentIndex == 1
        previewView.isDraggable = pip
        if !pip, previewView.isChoosingSection {
            previewView.isChoosingSection = false
        }
        previewHint.isHidden = !pip
        previewHint.text = L10n
            .tr(previewView.isChoosingSection ? "export.preview.hint.section" : "export.preview.hint")
        let layout = previewLayout()
        previewView.layout = layout
        if let aspect = layout.pipAspect(canvasAspect: canvasAspect) {
            let shape = LayoutLimits.pipSnapAspects.firstIndex { abs(aspect / $0 - 1) < 0.01 }
            shapeControl.selectedSegmentIndex = shape ?? UISegmentedControl.noSegment
        }
    }

    private func storePiP(_ layout: LayoutState) {
        if let index = layout.pipIndex {
            pipPane = layout.panes[index]
        }
        refreshPreview()
    }

    private func movePiP(by delta: LayoutPoint) {
        var layout = previewLayout()
        if previewView.isChoosingSection {
            guard let index = layout.pipIndex else { return }
            let camera = layout.panes[index].camera
            guard let aspect = previewView.sourceAspect(for: camera) else { return }
            layout.slideCrop(
                paneAt: index,
                by: delta,
                canvasAspect: canvasAspect,
                sourceAspect: aspect,
                mirrored: camera == .front ? previewView.mirrorFront : previewView.mirrorBack
            )
        } else {
            layout.movePiP(by: delta)
        }
        storePiP(layout)
    }

    private func pinchPiP(by scale: Double) {
        var layout = previewLayout()
        guard let index = layout.pipIndex else { return }
        if previewView.isChoosingSection {
            layout.zoomCrop(paneAt: index, scale: scale)
        } else {
            layout.resizePiP(scale: scale)
        }
        storePiP(layout)
    }

    @objc private func shapeChanged() {
        let shapes = LayoutLimits.pipSnapAspects
        guard shapes.indices.contains(shapeControl.selectedSegmentIndex) else { return }
        var layout = previewLayout()
        layout.setPiPAspect(shapes[shapeControl.selectedSegmentIndex], canvasAspect: canvasAspect)
        layout.settlePiP(canvasAspect: canvasAspect)
        storePiP(layout)
    }

    private func releasePiP() {
        guard !previewView.isChoosingSection else { return }
        var layout = previewLayout()
        layout.settlePiP(canvasAspect: canvasAspect)
        storePiP(layout)
    }

    private func recordedSecondSource() -> SecondSource {
        sidecar?.secondSource ?? .front
    }

    private func configureCaption(_ label: UILabel, key: String) {
        label.text = L10n.tr(key)
        label.font = .preferredFont(forTextStyle: .footnote)
        label.adjustsFontForContentSizeCategory = true
        label.textColor = .secondaryLabel
    }

    private func configureSegments(_ control: UISegmentedControl, titles: [String], identifier: String) {
        for (index, title) in titles.enumerated() {
            control.insertSegment(withTitle: title, at: index, animated: false)
        }
        control.selectedSegmentIndex = 0
        control.accessibilityIdentifier = identifier
    }

    private func buildLayout() {
        let views: [UIView] = [
            explanationLabel,
            layoutCaption,
            layoutControl,
            primaryCaption,
            primaryControl,
            shapeControl,
            previewContainer,
            previewHint,
            exportButton,
            progressView,
            statusLabel,
            playButton,
        ]
        let stack = UIStackView(arrangedSubviews: views)
        stack.axis = .vertical
        stack.spacing = 12
        stack.setCustomSpacing(24, after: explanationLabel)
        stack.setCustomSpacing(24, after: shapeControl)
        stack.translatesAutoresizingMaskIntoConstraints = false
        let scroll = UIScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        // Dragging the small picture must not scroll the screen.
        scroll.panGestureRecognizer.require(toFail: previewView.pan)
        scroll.addSubview(stack)
        view.addSubview(scroll)
        let guide = view.safeAreaLayoutGuide
        let content = scroll.contentLayoutGuide
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 20),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -20),
            stack.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -20),
            content.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor),
        ])
    }

    private func setControlsEnabled(_ enabled: Bool) {
        layoutControl.isEnabled = enabled
        primaryControl.isEnabled = enabled && layoutControl.selectedSegmentIndex != 0
        shapeControl.isEnabled = enabled
        exportButton.isEnabled = enabled
    }

    private func updatePrimaryEnabled() {
        let recorded = layoutControl.selectedSegmentIndex == 0
        primaryControl.isEnabled = !recorded
        primaryCaption.isHidden = recorded || isOneFile
        primaryControl.isHidden = recorded || isOneFile
        shapeControl.isHidden = layoutControl.selectedSegmentIndex != 1
    }

    private func currentChoice() -> LayoutChoice {
        let primary: CameraPosition = primaryControl.selectedSegmentIndex == 1 ? .front : .back
        switch layoutControl.selectedSegmentIndex {
        case 1:
            var layout = LayoutState.preset(.pip, primary: primary, canvasAspect: canvasAspect)
            layout.setPiPStyle(SettingsStore.shared.settings.pipStyle)
            if let pane = pipPane, let index = layout.pipIndex {
                layout.panes[index].frame = pane.frame
                layout.panes[index].cropZoom = pane.cropZoom
                layout.panes[index].cropCenter = pane.cropCenter
            }
            return .custom(layout)
        case 2: return .preset(.sideBySide, primary: primary)
        case 3: return .preset(.topBottom, primary: primary)
        default: return .recorded
        }
    }

    @objc private func layoutChanged() {
        updatePrimaryEnabled()
        refreshPreview()
    }

    @objc private func primaryChanged() {
        // The small picture now shows the other camera: all of it.
        pipPane?.cropZoom = 1
        pipPane?.cropCenter = .center
        refreshPreview()
    }

    @objc private func startExport() {
        guard exportTask == nil else { return }
        guard let sidecar = item.sidecar else {
            Diagnostics.shared.log("export", "failed: \(RecompositorError.noSidecar)")
            exportFailed(RecompositorError.noSidecar)
            return
        }
        let choice: LayoutChoice = currentChoice()
        let output: URL = item.exportURL
        let quality = SettingsStore.shared.settings.videoQuality
        let report: @Sendable (Double) -> Void = { [weak self] value in
            Task { @MainActor [weak self] in
                self?.exportProgressed(value)
            }
        }
        setControlsEnabled(false)
        playButton.isHidden = true
        progressView.progress = 0
        progressView.isHidden = false
        statusLabel.text = L10n.tr("export.running")
        statusLabel.isHidden = false
        UIApplication.shared.isIdleTimerDisabled = true
        exportTask = Task.detached(priority: .userInitiated) { [weak self] in
            do {
                let url: URL = try await Recompositor.export(
                    sidecarURL: sidecar,
                    choice: choice,
                    output: output,
                    quality: quality,
                    progress: report
                )
                await self?.exportFinished(url)
            } catch {
                let cancelled: Bool = error is CancellationError || Task.isCancelled
                try? FileManager.default.removeItem(at: output)
                if cancelled {
                    await self?.exportCancelled()
                } else {
                    Diagnostics.shared.log("export", "failed: \(error)")
                    await self?.exportFailed(error)
                }
            }
        }
    }

    private func exportProgressed(_ value: Double) {
        guard exportTask != nil else { return }
        progressView.progress = Float(value)
    }

    private func exportFinished(_ url: URL) {
        exportTask = nil
        UIApplication.shared.isIdleTimerDisabled = false
        progressView.progress = 1
        statusLabel.text = L10n.tr("export.done")
        statusLabel.isHidden = false
        UIAccessibility.post(notification: .announcement, argument: statusLabel.text)
        Library.saveToPhotos([url], kind: .video) { _ in }
        Library.shared.notify()
        setControlsEnabled(true)
        playButton.isHidden = false
    }

    private func exportCancelled() {
        exportTask = nil
        UIApplication.shared.isIdleTimerDisabled = false
        progressView.isHidden = true
        statusLabel.isHidden = true
        setControlsEnabled(true)
        Library.shared.notify()
    }

    private func exportFailed(_ error: Error) {
        exportTask = nil
        UIApplication.shared.isIdleTimerDisabled = false
        progressView.isHidden = true
        statusLabel.text = L10n.tr("export.failed")
        UIAccessibility.post(notification: .announcement, argument: statusLabel.text)
        statusLabel.isHidden = false
        playButton.isHidden = true
        setControlsEnabled(true)
        Library.shared.notify()
    }

    @objc private func playExport() {
        let player = AVPlayer(url: item.exportURL)
        let controller = AVPlayerViewController()
        controller.player = player
        present(controller, animated: true)
        player.play()
    }
}
