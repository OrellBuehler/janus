import JanusKit
import UIKit

/// The buttons shown while choosing what the small picture shows: its ends, its middle, and done.
final class SectionBar: UIView {
    static let size = CGSize(width: 4 * 44 + 3 * 10, height: 44)

    var onSelect: ((Double) -> Void)?
    var onDone: (() -> Void)?

    private let stack = UIStackView()
    private var sections: [UIButton] = []
    private var axis: CropAxis?

    override init(frame: CGRect) {
        super.init(frame: frame)
        stack.axis = .horizontal
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        for (position, name) in [(0.0, "start"), (0.5, "center"), (1.0, "end")] {
            let button = makeButton(identifier: "capture.section.\(name)")
            button.addAction(UIAction { [weak self] _ in self?.onSelect?(position) }, for: .touchUpInside)
            sections.append(button)
        }
        let done = makeButton(identifier: "capture.section.done")
        done.configuration?.image = Self.image("checkmark")
        done.configuration?.baseForegroundColor = .systemYellow
        done.accessibilityLabel = L10n.tr("capture.section.done")
        done.addAction(UIAction { [weak self] _ in self?.onDone?() }, for: .touchUpInside)
        show(axis: .vertical, quarterTurns: 0)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    /// Without an axis the picture shows everything and there is no section to jump to. The symbols turn with the
    /// canvas, like the picture on the screen.
    func show(axis: CropAxis?, quarterTurns: Int) {
        if axis != self.axis {
            self.axis = axis
            let symbols: [(String, String)] = axis == .horizontal
                ? [
                    ("rectangle.lefthalf.inset.filled", "capture.section.left"),
                    ("rectangle.center.inset.filled", "capture.section.center"),
                    ("rectangle.righthalf.inset.filled", "capture.section.right"),
                ]
                : [
                    ("rectangle.tophalf.inset.filled", "capture.section.top"),
                    ("rectangle.center.inset.filled", "capture.section.center"),
                    ("rectangle.bottomhalf.inset.filled", "capture.section.bottom"),
                ]
            for (button, symbol) in zip(sections, symbols) {
                button.configuration?.image = Self.image(symbol.0)
                button.accessibilityLabel = L10n.tr(symbol.1)
                button.isHidden = axis == nil
            }
        }
        let rotation = CGAffineTransform(rotationAngle: CGFloat(quarterTurns) * .pi / 2)
        for button in stack.arrangedSubviews where button.transform != rotation {
            button.transform = rotation
        }
    }

    private static func image(_ symbol: String) -> UIImage? {
        UIImage(
            systemName: symbol,
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .medium)
        )
    }

    private func makeButton(identifier: String) -> UIButton {
        var configuration = UIButton.Configuration.glass()
        configuration.baseForegroundColor = .white
        configuration.cornerStyle = .capsule
        configuration.contentInsets = .zero
        let button = UIButton(configuration: configuration)
        button.accessibilityIdentifier = identifier
        button.widthAnchor.constraint(equalToConstant: 44).isActive = true
        button.heightAnchor.constraint(equalToConstant: 44).isActive = true
        stack.addArrangedSubview(button)
        return button
    }
}
