@preconcurrency import AVFoundation
import AVKit
import JanusKit
import UIKit

final class ExportViewController: UIViewController {
    private let item: LibraryItem
    private let explanationLabel = UILabel()
    private let layoutCaption = UILabel()
    private let layoutControl = UISegmentedControl()
    private let primaryCaption = UILabel()
    private let primaryControl = UISegmentedControl()
    private let exportButton = UIButton(configuration: .filled())
    private let progressView = UIProgressView(progressViewStyle: .default)
    private let statusLabel = UILabel()
    private let playButton = UIButton(configuration: .tinted())
    private var exportTask: Task<Void, Never>?

    init(item: LibraryItem) {
        self.item = item
        super.init(nibName: nil, bundle: nil)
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
        updatePrimaryEnabled()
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
        explanationLabel.text = L10n.tr("export.explanation")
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

    private func recordedSecondSource() -> SecondSource {
        guard let url = item.sidecar, let data = try? Data(contentsOf: url) else { return .front }
        return (try? Sidecar.decode(data))?.secondSource ?? .front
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
            exportButton,
            progressView,
            statusLabel,
            playButton,
        ]
        let stack = UIStackView(arrangedSubviews: views)
        stack.axis = .vertical
        stack.spacing = 12
        stack.setCustomSpacing(24, after: explanationLabel)
        stack.setCustomSpacing(24, after: primaryControl)
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        let guide = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: guide.topAnchor, constant: 20),
            stack.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -20),
        ])
    }

    private func setControlsEnabled(_ enabled: Bool) {
        layoutControl.isEnabled = enabled
        primaryControl.isEnabled = enabled && layoutControl.selectedSegmentIndex != 0
        exportButton.isEnabled = enabled
    }

    private func updatePrimaryEnabled() {
        let recorded = layoutControl.selectedSegmentIndex == 0
        primaryControl.isEnabled = !recorded
        primaryCaption.isHidden = recorded
        primaryControl.isHidden = recorded
    }

    private func currentChoice() -> LayoutChoice {
        let primary: CameraPosition = primaryControl.selectedSegmentIndex == 1 ? .front : .back
        switch layoutControl.selectedSegmentIndex {
        case 1: return .preset(.pip, primary: primary)
        case 2: return .preset(.sideBySide, primary: primary)
        case 3: return .preset(.topBottom, primary: primary)
        default: return .recorded
        }
    }

    @objc private func layoutChanged() {
        updatePrimaryEnabled()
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
