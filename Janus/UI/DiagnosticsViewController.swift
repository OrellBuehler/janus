import JanusKit
import UIKit

final class DiagnosticsViewController: UIViewController {
    private let engine: CaptureEngine
    private let textView = UITextView()
    private var isReprobing = false

    private lazy var shareItem = UIBarButtonItem(
        barButtonSystemItem: .action,
        target: self,
        action: #selector(shareTapped)
    )

    private lazy var reprobeItem = UIBarButtonItem(
        title: L10n.tr("diagnostics.reprobe"),
        style: .plain,
        target: self,
        action: #selector(reprobeTapped)
    )

    init(engine: CaptureEngine) {
        self.engine = engine
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = L10n.tr("diagnostics.title")
        view.backgroundColor = .systemBackground
        navigationItem.largeTitleDisplayMode = .never
        shareItem.accessibilityIdentifier = "diagnostics.share"
        reprobeItem.accessibilityIdentifier = "diagnostics.reprobe"
        navigationItem.rightBarButtonItems = [shareItem, reprobeItem]
        buildTextView()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        refresh()
    }

    // MARK: Views

    private func buildTextView() {
        textView.isEditable = false
        textView.isSelectable = true
        textView.alwaysBounceVertical = true
        textView.backgroundColor = .systemBackground
        textView.textColor = .label
        let base = UIFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        textView.font = UIFontMetrics(forTextStyle: .footnote).scaledFont(for: base)
        textView.adjustsFontForContentSizeCategory = true
        textView.textContainerInset = UIEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
        textView.accessibilityIdentifier = "diagnostics.text"
        textView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(textView)
        NSLayoutConstraint.activate([
            textView.topAnchor.constraint(equalTo: view.topAnchor),
            textView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            textView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            textView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
    }

    private func refresh() {
        textView.text = makeText()
        reprobeItem.isEnabled = !isReprobing && !engine.snapshot.isRecording
    }

    // MARK: Actions

    @objc private func shareTapped() {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("janus-diagnostics.json")
        do {
            let data = try Diagnostics.shared.report().encoded()
            try data.write(to: url, options: .atomic)
        } catch {
            showExportError()
            return
        }
        let controller = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        controller.popoverPresentationController?.barButtonItem = shareItem
        present(controller, animated: true)
    }

    @objc private func reprobeTapped() {
        guard !isReprobing, !engine.snapshot.isRecording else { return }
        isReprobing = true
        reprobeItem.isEnabled = false
        CapabilityCache.clear()
        engine.start()
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(2))
            self?.isReprobing = false
            self?.refresh()
        }
    }

    private func showExportError() {
        let alert = UIAlertController(title: L10n.tr("diagnostics.exportFailed"), message: nil, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: L10n.tr("diagnostics.ok"), style: .default))
        present(alert, animated: true)
    }

    // MARK: Text

    private func field(_ key: String, _ value: String) -> String {
        L10n.tr(key) + ": " + value
    }

    private func heading(_ title: String) -> String {
        "== " + title + " =="
    }

    private func yesNo(_ value: Bool) -> String {
        L10n.tr(value ? "diagnostics.yes" : "diagnostics.no")
    }

    private func modeLabel(_ mode: CaptureMode) -> String {
        L10n.tr(mode == .dual ? "capture.mode.dual" : "capture.mode.single")
    }

    private func rangeLabel(_ range: DynamicRange) -> String {
        L10n.tr(range == .sdr ? "settings.sdr" : "settings.hdr")
    }

    private func costText(_ cost: Double) -> String {
        L10n.format("diagnostics.cost", String(format: "%.2f", cost))
    }

    private func sizeText(_ key: String, _ format: FormatDescriptor?) -> String? {
        guard let format else { return nil }
        return L10n.tr(key) + " \(format.width)×\(format.height)"
    }

    private func activeText(_ entry: CapabilityEntry?) -> String {
        guard let entry else { return "-" }
        var parts: [String] = [
            modeLabel(entry.mode),
            entry.rung.label,
            rangeLabel(entry.range),
        ]
        if let cost = entry.hardwareCost {
            parts.append(costText(cost))
        }
        return parts.joined(separator: " · ")
    }

    private func stabilizationText(_ report: DiagnosticsReport) -> String {
        guard let cameras = report.stabilized else { return L10n.tr("diagnostics.stabilization.off") }
        guard !cameras.isEmpty else { return L10n.tr("diagnostics.stabilization.none") }
        let second = report.active?.second ?? .front
        return cameras
            .map { L10n.tr($0 == .back ? "diagnostics.back" : secondKey(second)) }
            .joined(separator: " · ")
    }

    private func secondKey(_ second: SecondSource) -> String {
        switch second {
        case .front: "diagnostics.front"
        case .ultraWide: "diagnostics.second.ultraWide"
        case .telephoto: "diagnostics.second.telephoto"
        case .same: "diagnostics.second.same"
        }
    }

    private func tableLine(_ entry: CapabilityEntry?, rung: Rung) -> String {
        let name = rung.label.padding(toLength: 9, withPad: " ", startingAt: 0)
        guard let entry else {
            return "- " + name + L10n.tr("diagnostics.notMeasured")
        }
        var parts: [String] = []
        if let cost = entry.hardwareCost {
            parts.append(costText(cost))
        }
        if let back = sizeText("diagnostics.back", entry.pair?.back) {
            parts.append(back)
        }
        if let front = sizeText(secondKey(entry.second), entry.pair?.front) {
            parts.append(front)
        }
        if !entry.supported, let reason = entry.reason {
            parts.append(reason)
        }
        let mark = entry.supported ? "✓ " : "✗ "
        return mark + name + parts.joined(separator: "  ")
    }

    private func makeText() -> String {
        let report = Diagnostics.shared.report()
        var lines: [String] = []
        lines.append(field("diagnostics.device", report.device))
        lines.append(field("diagnostics.system", report.system))
        lines.append(field("diagnostics.app", "\(report.appVersion) (\(report.build))"))
        lines.append(field("diagnostics.multiCam", yesNo(report.multiCamSupported)))
        lines.append(field("diagnostics.active", activeText(report.active)))
        lines.append(field("diagnostics.stabilization", stabilizationText(report)))
        for mode in CaptureMode.allCases {
            let seconds: [SecondSource] = mode == .dual ? SecondSource.allCases : [.front]
            for second in seconds {
                let measured = report.capabilities.hasEntries(mode: mode, second: second)
                guard second == .front || measured else { continue }
                for range in DynamicRange.allCases {
                    var title = L10n.format("diagnostics.table", modeLabel(mode), rangeLabel(range))
                    if second != .front {
                        title += " · " + L10n.tr(secondKey(second))
                    }
                    lines.append("")
                    lines.append(heading(title))
                    for rung in Rung.ladder {
                        let entry = report.capabilities.entry(mode: mode, range: range, rung: rung, second: second)
                        lines.append(tableLine(entry, rung: rung))
                    }
                }
            }
        }
        lines.append("")
        lines.append(heading(L10n.tr("diagnostics.counters")))
        if report.counters.isEmpty {
            lines.append("-")
        }
        for counter in report.counters.sorted(by: { $0.key < $1.key }) {
            lines.append("\(counter.key): \(counter.value)")
        }
        // All of them: what the export contains has to be seen here (reason 7D9E.1 of the privacy manifest).
        let recent = Array(report.events.reversed())
        lines.append("")
        lines.append(heading(L10n.format("diagnostics.events", recent.count)))
        if recent.isEmpty {
            lines.append("-")
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "HH:mm:ss"
        for event in recent {
            lines.append("\(formatter.string(from: event.time)) \(event.category) \(event.message)")
        }
        return lines.joined(separator: "\n")
    }
}
