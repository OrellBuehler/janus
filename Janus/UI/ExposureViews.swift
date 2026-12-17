import JanusKit
import UIKit

enum ExposureText {
    /// "+0.3", "0.0" or "-0.7", with the decimal separator of the region.
    static func stops(_ bias: Double) -> String {
        let tenths = (bias * 10).rounded() / 10
        // Minus zero would keep its sign.
        let value = tenths == 0 ? 0 : tenths
        return value.formatted(.number.precision(.fractionLength(1)).sign(strategy: .always(includingZero: false)))
    }
}

/// The yellow square where the camera focuses and measures the light, and the sun beside it: a drag up or down
/// moves it and makes the picture brighter or darker.
final class FocusReticle: UIView {
    static let pointsPerStop = 90.0
    /// From the middle: the part a drag can start on when the picture below slides up and down itself.
    static let reach = 80.0
    static let sunOffset: CGFloat = 56
    private static let size = CGSize(width: 180, height: 140)
    private static let boxSide: CGFloat = 72
    private static let travel: CGFloat = 50

    private let content = UIView(frame: CGRect(origin: .zero, size: FocusReticle.size))
    private let line = CAShapeLayer()
    private var shown: (bias: Double, sunOnLeft: Bool)?
    private let sun = UIImageView(image: UIImage(
        systemName: "sun.max.fill",
        withConfiguration: UIImage.SymbolConfiguration(pointSize: 18, weight: .medium)
    ))

    init() {
        super.init(frame: CGRect(origin: .zero, size: FocusReticle.size))
        isUserInteractionEnabled = false
        addSubview(content)
        let box = CAShapeLayer()
        box.path = FocusReticle.boxPath.cgPath
        for layer in [box, line] {
            layer.strokeColor = UIColor.systemYellow.cgColor
            layer.fillColor = nil
            layer.lineWidth = 1.5
            content.layer.addSublayer(layer)
        }
        content.layer.shadowColor = UIColor.black.cgColor
        content.layer.shadowOpacity = 0.35
        content.layer.shadowRadius = 1.5
        content.layer.shadowOffset = .zero
        sun.tintColor = .systemYellow
        sun.sizeToFit()
        content.addSubview(sun)
        show(bias: 0, sunOnLeft: false)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    private static var boxPath: UIBezierPath {
        let box = CGRect(
            x: (size.width - boxSide) / 2,
            y: (size.height - boxSide) / 2,
            width: boxSide,
            height: boxSide
        )
        let path = UIBezierPath(rect: box)
        let tick: CGFloat = 6
        let ticks = [
            (CGPoint(x: box.midX, y: box.minY), CGPoint(x: box.midX, y: box.minY + tick)),
            (CGPoint(x: box.midX, y: box.maxY), CGPoint(x: box.midX, y: box.maxY - tick)),
            (CGPoint(x: box.minX, y: box.midY), CGPoint(x: box.minX + tick, y: box.midY)),
            (CGPoint(x: box.maxX, y: box.midY), CGPoint(x: box.maxX - tick, y: box.midY)),
        ]
        for (start, end) in ticks {
            path.move(to: start)
            path.addLine(to: end)
        }
        return path
    }

    func show(bias: Double, sunOnLeft: Bool) {
        // Every snapshot of the engine comes by here.
        guard shown?.bias != bias || shown?.sunOnLeft != sunOnLeft else { return }
        shown = (bias, sunOnLeft)
        let middle = CGPoint(x: FocusReticle.size.width / 2, y: FocusReticle.size.height / 2)
        let x = middle.x + (sunOnLeft ? -FocusReticle.sunOffset : FocusReticle.sunOffset)
        let y = middle.y - CGFloat(bias / ExposureLimits.range) * FocusReticle.travel
        sun.center = CGPoint(x: x, y: y)
        let gap: CGFloat = 15
        let top = middle.y - FocusReticle.travel - gap
        let bottom = middle.y + FocusReticle.travel + gap
        let path = UIBezierPath()
        if y - gap > top {
            path.move(to: CGPoint(x: x, y: top))
            path.addLine(to: CGPoint(x: x, y: y - gap))
        }
        if y + gap < bottom {
            path.move(to: CGPoint(x: x, y: y + gap))
            path.addLine(to: CGPoint(x: x, y: bottom))
        }
        line.path = path.cgPath
        accessibilityValue = ExposureText.stops(bias)
    }

    /// A new place: the square closes in on it.
    func appear() {
        wake()
        content.transform = CGAffineTransform(scaleX: 1.4, y: 1.4)
        UIView.animate(withDuration: 0.25, delay: 0, options: .curveEaseOut) {
            self.content.transform = .identity
        }
    }

    /// Focus and light stay as they are at this place: the square pulses once more.
    func lock() {
        appear()
        UIView.animate(withDuration: 0.2, delay: 0.3, options: .curveEaseInOut) {
            self.content.transform = CGAffineTransform(scaleX: 1.2, y: 1.2)
        } completion: { _ in
            UIView.animate(withDuration: 0.2, delay: 0, options: .curveEaseInOut) {
                self.content.transform = .identity
            }
        }
    }

    func stayBright() {
        content.layer.removeAllAnimations()
        content.alpha = 1
    }

    /// Bright while it is used, then fainter: the picture counts.
    func wake() {
        stayBright()
        UIView.animate(withDuration: 0.5, delay: 1.5, options: .curveEaseInOut) {
            self.content.alpha = 0.55
        }
    }
}

/// The exposure of all cameras: the value and the dial that changes it.
final class ExposurePanel: UIView {
    var onChange: ((Double) -> Void)?
    var onClose: (() -> Void)?

    /// Where VoiceOver goes when the panel opens.
    var focusElement: UIView {
        dial
    }

    private let valueLabel = UILabel()
    private let dial = ExposureDial()

    init() {
        super.init(frame: .zero)
        layer.cornerRadius = 32
        layer.cornerCurve = .continuous
        layer.borderWidth = 1
        layer.borderColor = UIColor.white.withAlphaComponent(0.15).cgColor
        // A blur would be computed again for every picture of the cameras.
        backgroundColor = UIColor.black.withAlphaComponent(0.65)

        let title = UILabel()
        title.text = L10n.tr("capture.exposure").localizedUppercase
        title.font = .systemFont(ofSize: 13, weight: .medium)
        title.textColor = .white
        title.isAccessibilityElement = false
        valueLabel.font = .monospacedDigitSystemFont(ofSize: 28, weight: .regular)
        valueLabel.isAccessibilityElement = false

        var configuration = UIButton.Configuration.gray()
        configuration.image = UIImage(
            systemName: "chevron.down",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 14, weight: .semibold)
        )
        configuration.baseForegroundColor = .white
        configuration.cornerStyle = .capsule
        let close = UIButton(configuration: configuration)
        close.accessibilityIdentifier = "capture.exposure.close"
        close.accessibilityLabel = L10n.tr("capture.exposure.close")
        close.addAction(UIAction { [weak self] _ in self?.onClose?() }, for: .touchUpInside)

        dial.onChange = { [weak self] bias in
            self?.showValue(bias)
            self?.onChange?(bias)
        }
        for view in [title, valueLabel, close, dial] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            close.topAnchor.constraint(equalTo: topAnchor, constant: 10),
            close.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            close.widthAnchor.constraint(equalToConstant: 44),
            close.heightAnchor.constraint(equalToConstant: 44),
            title.topAnchor.constraint(equalTo: topAnchor, constant: 14),
            title.centerXAnchor.constraint(equalTo: centerXAnchor),
            valueLabel.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 4),
            valueLabel.centerXAnchor.constraint(equalTo: centerXAnchor),
            dial.topAnchor.constraint(equalTo: valueLabel.bottomAnchor),
            dial.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            dial.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            dial.heightAnchor.constraint(equalToConstant: 52),
            dial.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8),
        ])
        show(0)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    func show(_ bias: Double) {
        dial.show(bias)
        showValue(bias)
    }

    private func showValue(_ bias: Double) {
        valueLabel.text = ExposureText.stops(bias)
        valueLabel.textColor = bias == 0 ? .white : .systemYellow
    }
}

/// A strip of marks, one for each third of a stop, that moves below a fixed needle.
final class ExposureDial: UIView {
    var onChange: ((Double) -> Void)?

    private static let spacing: CGFloat = 18
    private static let pointsPerStop = CGFloat(ExposureLimits.stepsPerStop) * spacing

    private let track = UIView()
    private let fade = CAGradientLayer()
    private let strip = ExposureMarks(spacing: ExposureDial.spacing)
    private let needle = UIView()
    private let haptics = UISelectionFeedbackGenerator()
    private var bias = 0.0
    /// The stops below the needle: between two marks while the finger moves the strip.
    private var position = 0.0
    private var isDragging = false

    init() {
        super.init(frame: .zero)
        fade.colors = [UIColor.clear, .white, .white, .clear].map(\.cgColor)
        fade.locations = [0, 0.35, 0.65, 1]
        fade.startPoint = CGPoint(x: 0, y: 0.5)
        fade.endPoint = CGPoint(x: 1, y: 0.5)
        track.layer.mask = fade
        track.isUserInteractionEnabled = false
        track.addSubview(strip)
        addSubview(track)
        needle.backgroundColor = .systemYellow
        needle.layer.cornerRadius = 1
        needle.isUserInteractionEnabled = false
        addSubview(needle)
        addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(handlePan)))
        isAccessibilityElement = true
        accessibilityIdentifier = "capture.exposure.dial"
        accessibilityLabel = L10n.tr("capture.exposure")
        accessibilityTraits = .adjustable
        accessibilityValue = ExposureText.stops(0)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    func show(_ bias: Double) {
        guard !isDragging, bias != self.bias else { return }
        self.bias = bias
        position = bias
        accessibilityValue = ExposureText.stops(bias)
        placeStrip()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        track.frame = bounds
        fade.frame = track.bounds
        needle.frame = CGRect(x: bounds.midX - 1, y: bounds.midY - 14, width: 2, height: 28)
        placeStrip()
    }

    private func placeStrip() {
        strip.center = CGPoint(
            x: bounds.midX - CGFloat(position) * ExposureDial.pointsPerStop,
            y: bounds.midY + 14 - strip.bounds.height / 2
        )
    }

    private func choose(_ value: Double) {
        let snapped = ExposureLimits.snapped(value)
        guard snapped != bias else { return }
        bias = snapped
        accessibilityValue = ExposureText.stops(snapped)
        onChange?(snapped)
    }

    @objc private func handlePan(_ recognizer: UIPanGestureRecognizer) {
        switch recognizer.state {
        case .began:
            isDragging = true
            haptics.prepare()
        case .changed:
            let moved = recognizer.translation(in: self).x
            recognizer.setTranslation(.zero, in: self)
            let wanted = position - Double(moved / ExposureDial.pointsPerStop)
            position = max(-ExposureLimits.range, min(wanted, ExposureLimits.range))
            placeStrip()
            let before = bias
            choose(position)
            if bias != before {
                haptics.selectionChanged()
            }
        case .ended, .cancelled, .failed:
            isDragging = false
            position = bias
            UIView.animate(withDuration: 0.2) { self.placeStrip() }
        default:
            break
        }
    }

    override func accessibilityIncrement() {
        step(1)
    }

    override func accessibilityDecrement() {
        step(-1)
    }

    private func step(_ steps: Double) {
        choose(bias + steps / Double(ExposureLimits.stepsPerStop))
        position = bias
        placeStrip()
    }
}

/// The marks of the dial; those of whole stops are brighter.
private final class ExposureMarks: UIView {
    private static let count = 2 * Int(ExposureLimits.range) * ExposureLimits.stepsPerStop + 1
    private let spacing: CGFloat

    init(spacing: CGFloat) {
        self.spacing = spacing
        super.init(frame: CGRect(x: 0, y: 0, width: CGFloat(ExposureMarks.count) * spacing, height: 14))
        backgroundColor = .clear
        isOpaque = false
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    override func draw(_: CGRect) {
        for index in 0 ..< ExposureMarks.count {
            let isWhole = index % ExposureLimits.stepsPerStop == 0
            UIColor.white.withAlphaComponent(isWhole ? 0.95 : 0.45).setFill()
            let x = (CGFloat(index) + 0.5) * spacing
            let mark = CGRect(x: x - 1, y: 0, width: 2, height: bounds.height)
            UIBezierPath(roundedRect: mark, cornerRadius: 1).fill()
        }
    }
}
