import JanusKit
import UIKit

/// The zoom above the shutter: a round item for each factor of the lenses, the active one larger and with the factor
/// in use. A drag sideways zooms through them.
final class ZoomPill: UIView {
    private static let height: CGFloat = 44
    private static let padding: CGFloat = 2
    /// The touch width of an item where the pill has the room, and the least it narrows to.
    private static let itemWidth: CGFloat = 36
    private static let narrowestItem: CGFloat = 27
    private static let pointsPerDoubling = 90.0

    /// The factor of a tapped item.
    var onSelect: ((Double) -> Void)?
    /// A drag or a VoiceOver step: the factor to multiply the zoom with, and whether the gesture is over.
    var onScale: ((Double, Bool) -> Void)?

    private let adjuster = ZoomAdjuster()
    private var buttons: [(button: UIButton, circle: UIView)] = []
    private var shown: Zoom?
    private var widths: [NSLayoutConstraint] = []

    init() {
        super.init(frame: .zero)
        let background = UIView()
        background.backgroundColor = UIColor.black.withAlphaComponent(0.35)
        background.layer.cornerRadius = (Self.height - 4) / 2
        background.layer.cornerCurve = .continuous
        adjuster.accessibilityIdentifier = "capture.zoom"
        adjuster.accessibilityLabel = L10n.tr("capture.zoom")
        adjuster.onStep = { [weak self] step in self?.onScale?(pow(2, step / 3), true) }
        for view in [background, adjuster] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: Self.height),
            background.topAnchor.constraint(equalTo: topAnchor, constant: 2),
            background.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2),
            background.leadingAnchor.constraint(equalTo: leadingAnchor),
            background.trailingAnchor.constraint(equalTo: trailingAnchor),
            adjuster.topAnchor.constraint(equalTo: topAnchor),
            adjuster.bottomAnchor.constraint(equalTo: bottomAnchor),
            adjuster.leadingAnchor.constraint(equalTo: leadingAnchor),
            adjuster.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
        addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(handlePan)))
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    func show(_ zoom: Zoom) {
        // Every snapshot of the engine comes by here.
        guard zoom != shown else { return }
        if zoom.items.map(\.factor) != shown?.items.map(\.factor) {
            rebuild(zoom.items.map(\.factor))
        }
        shown = zoom
        for (entry, item) in zip(buttons, zoom.items) {
            style(entry.button, circle: entry.circle, item: item, factor: zoom.factor)
        }
        adjuster.accessibilityValue = L10n.format("capture.zoom.value", text(zoom.factor))
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let shown, !buttons.isEmpty else { return }
        let slot = (bounds.width - 2 * Self.padding) / CGFloat(buttons.count)
        for (index, (entry, item)) in zip(buttons, shown.items).enumerated() {
            let x = Self.padding + slot * CGFloat(index)
            entry.button.frame = CGRect(x: x, y: 0, width: slot, height: bounds.height)
            // A circle may reach a little beyond a narrow touch area, never into the circle beside it.
            let diameter = item.state == .active ? min(36, slot + 4) : min(28, slot - 4)
            entry.circle.bounds = CGRect(x: 0, y: 0, width: diameter, height: diameter)
            entry.circle.center = entry.button.center
            entry.circle.layer.cornerRadius = diameter / 2
        }
    }

    private func rebuild(_ factors: [Double]) {
        for entry in buttons {
            entry.button.removeFromSuperview()
            entry.circle.removeFromSuperview()
        }
        buttons = factors.map { factor -> (button: UIButton, circle: UIView) in
            let circle = UIView()
            circle.isUserInteractionEnabled = false
            let button = UIButton(type: .system)
            button.accessibilityIdentifier = "capture.zoom.\(ZoomText.number(factor))"
            button.accessibilityLabel = L10n.format("capture.zoom.item", text(factor))
            button.addAction(UIAction { [weak self] _ in self?.onSelect?(factor) }, for: .touchUpInside)
            addSubview(circle)
            addSubview(button)
            return (button, circle)
        }
        let count = CGFloat(factors.count)
        NSLayoutConstraint.deactivate(widths)
        let preferred = widthAnchor.constraint(equalToConstant: count * Self.itemWidth + 2 * Self.padding)
        preferred.priority = .defaultHigh
        let narrowest = count * Self.narrowestItem + 2 * Self.padding
        widths = [preferred, widthAnchor.constraint(greaterThanOrEqualToConstant: narrowest)]
        NSLayoutConstraint.activate(widths)
        // Buttons after the pill: where they overlap it, a finger finds them.
        var elements: [UIView] = [adjuster]
        elements.append(contentsOf: buttons.map(\.button))
        accessibilityElements = elements
    }

    private func style(_ button: UIButton, circle: UIView, item: ZoomItem, factor: Double) {
        let isActive = item.state == .active
        let title = isActive ? text(factor) + "×" : ZoomText.short(item.factor, separator: separator)
        var configuration = UIButton.Configuration.plain()
        configuration.title = title
        configuration.titleLineBreakMode = .byClipping
        let size: CGFloat = isActive && title.count <= 4 ? 12 : 11
        configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
            var attributes = attributes
            attributes.font = .monospacedDigitSystemFont(ofSize: size, weight: .semibold)
            return attributes
        }
        configuration.contentInsets = .zero
        configuration.baseForegroundColor = isActive ? .systemYellow : .white
        button.configuration = configuration
        button.isEnabled = item.state != .unavailable
        button.alpha = button.isEnabled ? 1 : 0.35
        circle.backgroundColor = UIColor.black.withAlphaComponent(isActive ? 0.65 : 0.4)
        circle.alpha = button.alpha
        button.accessibilityValue = isActive ? L10n.format("capture.zoom.value", text(factor)) : nil
        var traits: UIAccessibilityTraits = .button
        if isActive {
            traits.insert(.selected)
        }
        if !button.isEnabled {
            traits.insert(.notEnabled)
        }
        button.accessibilityTraits = traits
    }

    private var separator: String {
        Locale.current.decimalSeparator ?? "."
    }

    private func text(_ factor: Double) -> String {
        ZoomText.number(factor, separator: separator)
    }

    @objc private func handlePan(_ recognizer: UIPanGestureRecognizer) {
        switch recognizer.state {
        case .changed:
            let distance = recognizer.translation(in: self).x
            recognizer.setTranslation(.zero, in: self)
            onScale?(pow(2, Double(distance) / Self.pointsPerDoubling), false)
        case .ended, .cancelled, .failed:
            onScale?(1, true)
        default:
            break
        }
    }
}

/// The whole pill for VoiceOver: a swipe up or down zooms.
private final class ZoomAdjuster: UIView {
    var onStep: ((Double) -> Void)?

    init() {
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        isAccessibilityElement = true
        accessibilityTraits = .adjustable
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    override func accessibilityIncrement() {
        onStep?(1)
    }

    override func accessibilityDecrement() {
        onStep?(-1)
    }
}
