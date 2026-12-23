import JanusKit
import UIKit

extension SelfTimer {
    /// "1 second", "25 seconds".
    var spoken: String {
        seconds == 1 ? L10n.tr("capture.selfTimer.value.one") : L10n.format("capture.selfTimer.value", seconds)
    }
}

/// The wheel for a wait of one's own, every second up to the longest.
final class SelfTimerViewController: UIViewController {
    private let wheel = UIPickerView()
    private let start: SelfTimer
    private let onDone: (SelfTimer) -> Void

    init(start: SelfTimer, onDone: @escaping (SelfTimer) -> Void) {
        self.start = start
        self.onDone = onDone
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = L10n.tr("capture.selfTimer")
        let cancel = UIBarButtonItem(systemItem: .cancel, primaryAction: UIAction { [weak self] _ in
            self?.dismiss(animated: true)
        })
        cancel.accessibilityIdentifier = "capture.selfTimer.cancel"
        navigationItem.leftBarButtonItem = cancel
        let done = UIBarButtonItem(systemItem: .done, primaryAction: UIAction { [weak self] _ in
            self?.finish()
        })
        done.accessibilityIdentifier = "capture.selfTimer.done"
        navigationItem.rightBarButtonItem = done

        wheel.dataSource = self
        wheel.delegate = self
        wheel.accessibilityIdentifier = "capture.selfTimer.wheel"
        wheel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(wheel)
        NSLayoutConstraint.activate([
            wheel.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            wheel.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
            wheel.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            wheel.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
        ])
        wheel.selectRow(start.seconds - 1, inComponent: 0, animated: false)
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self], action: #selector(textSizeChanged))
    }

    @objc private func textSizeChanged() {
        wheel.reloadAllComponents()
    }

    private func finish() {
        onDone(SelfTimer(seconds: wheel.selectedRow(inComponent: 0) + 1))
        dismiss(animated: true)
    }
}

extension SelfTimerViewController: UIPickerViewDataSource, UIPickerViewAccessibilityDelegate {
    func numberOfComponents(in _: UIPickerView) -> Int {
        1
    }

    func pickerView(_: UIPickerView, numberOfRowsInComponent _: Int) -> Int {
        SelfTimer.longest
    }

    func pickerView(_: UIPickerView, rowHeightForComponent _: Int) -> CGFloat {
        UIFontMetrics(forTextStyle: .title2).scaledValue(for: 36)
    }

    func pickerView(_: UIPickerView, viewForRow row: Int, forComponent _: Int, reusing view: UIView?) -> UIView {
        let label = view as? UILabel ?? UILabel()
        label.font = .preferredFont(forTextStyle: .title2)
        label.textAlignment = .center
        label.adjustsFontSizeToFitWidth = true
        label.text = SelfTimer(seconds: row + 1).spoken
        return label
    }

    func pickerView(_: UIPickerView, accessibilityLabelForComponent _: Int) -> String? {
        L10n.tr("capture.selfTimer")
    }
}
