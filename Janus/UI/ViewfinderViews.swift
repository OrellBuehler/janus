import JanusKit
import UIKit

/// Lines of thirds over the picture of the preview, white with a dark hairline beside them so that they also show on
/// a bright picture. Two strokes instead of a shadow, which would be computed again for every picture of the cameras.
final class GridOverlay: UIView {
    private let shade = CAShapeLayer()
    private let lines = CAShapeLayer()
    private var shown: [GridLine] = []

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        for (stroke, color, width) in [
            (shade, UIColor.black.withAlphaComponent(0.25), 2.0),
            (lines, UIColor.white.withAlphaComponent(0.35), 1.0),
        ] {
            stroke.strokeColor = color.cgColor
            stroke.lineWidth = width
            stroke.fillColor = nil
            layer.addSublayer(stroke)
        }
        accessibilityIdentifier = "capture.grid"
        // Nothing to hear about; tests look for it.
        isAccessibilityElement = AppEnvironment.isUITest
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    func show(_ segments: [GridLine]) {
        guard segments != shown else { return }
        shown = segments
        let path = UIBezierPath()
        for segment in segments {
            path.move(to: CGPoint(x: segment.start.x, y: segment.start.y))
            path.addLine(to: CGPoint(x: segment.end.x, y: segment.end.y))
        }
        // A layer of its own would slide to the new place.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        shade.path = path.cgPath
        lines.path = path.cgPath
        CATransaction.commit()
    }
}

/// A line through the middle of the picture that stays with the horizon, between two marks that stay with the side
/// the phone is held on: yellow when they meet.
final class LevelOverlay: UIView {
    static let size = CGSize(width: 180, height: 180)

    private let horizon = UIView(frame: CGRect(x: 44, y: 89, width: 92, height: 2))
    private let marks = UIView(frame: CGRect(origin: .zero, size: LevelOverlay.size))

    init() {
        super.init(frame: CGRect(origin: .zero, size: LevelOverlay.size))
        isUserInteractionEnabled = false
        alpha = 0
        let ends = [CGRect(x: 14, y: 89, width: 22, height: 2), CGRect(x: 144, y: 89, width: 22, height: 2)]
        let lines = ends.map { UIView(frame: $0) }
        for line in lines + [horizon] {
            line.layer.shadowColor = UIColor.black.cgColor
            line.layer.shadowOpacity = 0.4
            line.layer.shadowRadius = 1
            line.layer.shadowOffset = .zero
            line.layer.shadowPath = UIBezierPath(rect: line.bounds).cgPath
        }
        for line in lines {
            marks.addSubview(line)
        }
        addSubview(marks)
        addSubview(horizon)
        // An element here would hide what VoiceOver can do with the picture; tests look for it.
        isAccessibilityElement = AppEnvironment.isUITest
        accessibilityIdentifier = "capture.level"
        accessibilityLabel = L10n.tr("capture.level")
        show(LevelMeter())
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    func show(_ meter: LevelMeter) {
        let color: UIColor = meter.isLevel ? .systemYellow : .white
        for line in marks.subviews + [horizon] {
            line.backgroundColor = color
        }
        marks.transform = CGAffineTransform(rotationAngle: CGFloat(-meter.quarter) * .pi / 2)
        horizon.transform = CGAffineTransform(rotationAngle: CGFloat(-meter.roll) * .pi / 180)
        accessibilityValue = L10n.tr(meter.isLevel ? "capture.level.level" : "capture.level.tilted")
        let wanted: CGFloat = meter.isShown ? 1 : 0
        guard alpha != wanted else { return }
        UIView.animate(withDuration: 0.25) { self.alpha = wanted }
    }
}

/// The seconds of the self-timer, large in the middle of the picture; a tap ends the wait.
final class CountdownButton: UIButton {
    static let side: CGFloat = 200

    init() {
        super.init(frame: .zero)
        let font = UIFont.monospacedDigitSystemFont(ofSize: 144, weight: .medium)
        titleLabel?.font = font.fontDescriptor.withDesign(.rounded).map { UIFont(descriptor: $0, size: 0) } ?? font
        setTitleColor(.white, for: .normal)
        titleLabel?.layer.shadowColor = UIColor.black.cgColor
        titleLabel?.layer.shadowOpacity = 0.5
        titleLabel?.layer.shadowRadius = 8
        titleLabel?.layer.shadowOffset = .zero
        isHidden = true
        accessibilityIdentifier = "capture.countdown"
        accessibilityLabel = L10n.tr("capture.selfTimer.cancel")
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    /// `turns` keeps the number upright for whoever holds the phone sideways, like the focus square.
    func show(_ seconds: Int, turns: Int) {
        setTitle(String(seconds), for: .normal)
        accessibilityValue = String(seconds)
        isHidden = false
        layer.removeAllAnimations()
        let upright = CGAffineTransform(rotationAngle: CGFloat(turns) * .pi / 2)
        guard !UIAccessibility.isReduceMotionEnabled else {
            transform = upright
            alpha = 1
            return
        }
        transform = upright.scaledBy(x: 1.35, y: 1.35)
        alpha = 0
        UIView.animate(withDuration: 0.35, delay: 0, options: [.curveEaseOut, .allowUserInteraction]) {
            self.transform = upright
            self.alpha = 1
        }
    }
}
