import JanusKit
import UIKit

/// The buttons shown while choosing what the small picture shows: its ends, its middle, following the face in it,
/// and done.
final class SectionBar: UIView {
    static let size = CGSize(width: 5 * 44 + 4 * 10, height: 44)

    var onSelect: ((Double) -> Void)?
    var onFollow: (() -> Void)?
    var onDone: (() -> Void)?

    private let stack = UIStackView()
    private var sections: [UIButton] = []
    private var follow: UIButton?
    private var axis: CropAxis?
    private var follows: Bool?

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
        let follow = makeButton(identifier: "capture.section.face")
        follow.configuration?.image = Self.image("face.dashed")
        follow.accessibilityLabel = L10n.tr("capture.section.face")
        follow.addAction(UIAction { [weak self] _ in self?.onFollow?() }, for: .touchUpInside)
        self.follow = follow
        let done = makeButton(identifier: "capture.section.done")
        done.configuration?.image = Self.image("checkmark")
        done.configuration?.colorGlass(.systemYellow)
        done.accessibilityLabel = L10n.tr("capture.section.done")
        done.addAction(UIAction { [weak self] _ in self?.onDone?() }, for: .touchUpInside)
        show(axis: .vertical, quarterTurns: 0, follows: false)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    /// Without an axis the picture shows everything and there is no section to jump to. The symbols turn with the
    /// canvas, like the picture on the screen.
    func show(axis: CropAxis?, quarterTurns: Int, follows: Bool) {
        // Called with every layout: the button is drawn again only when it changes.
        if follows != self.follows {
            self.follows = follows
            follow?.configuration?.colorGlass(follows ? .systemYellow : nil)
            follow?.accessibilityValue = L10n.tr(follows ? "common.on" : "common.off")
        }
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
