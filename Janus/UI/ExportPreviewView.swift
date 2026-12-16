@preconcurrency import AVFoundation
import JanusKit
import UIKit

struct ExportPreviewImages: @unchecked Sendable {
    var back: CGImage?
    var front: CGImage?

    static func load(back: URL, front: URL) async -> ExportPreviewImages {
        let backImage = await frame(of: back)
        let frontImage = await frame(of: front)
        return ExportPreviewImages(back: backImage, front: frontImage)
    }

    private static func frame(of url: URL) async -> CGImage? {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 1080, height: 1080)
        for seconds in [0.3, 0.0] {
            let time = CMTime(seconds: seconds, preferredTimescale: 600)
            do {
                let result = try await generator.image(at: time)
                return result.image
            } catch {
                continue
            }
        }
        return nil
    }
}

/// A still of the exported video: one picture per camera, drawn into the panes of a layout.
final class ExportPreviewView: UIView {
    var images = ExportPreviewImages() {
        didSet { setNeedsDisplay() }
    }

    var layout: LayoutState? {
        didSet { setNeedsDisplay() }
    }

    var canvasAspect = 9.0 / 16.0
    var mirrorFront = true
    var mirrorBack = false
    var isDraggable = false
    /// Outlines the small picture while gestures choose the part of its camera it shows.
    var isChoosingSection = false {
        didSet { setNeedsDisplay() }
    }

    var onMove: ((LayoutPoint) -> Void)?
    var onPinch: ((Double) -> Void)?
    var onTap: (() -> Void)?
    var onEnd: (() -> Void)?
    let pan = UIPanGestureRecognizer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        contentMode = .redraw
        clipsToBounds = true
        layer.cornerRadius = 8
        layer.cornerCurve = .continuous
        pan.maximumNumberOfTouches = 1
        pan.addTarget(self, action: #selector(panned))
        addGestureRecognizer(pan)
        addGestureRecognizer(UIPinchGestureRecognizer(target: self, action: #selector(pinched)))
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped)))
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard isDraggable, bounds.width > 0, bounds.height > 0 else { return false }
        guard let layout, let index = layout.pipIndex else { return false }
        // A pinch hardly fits into the small picture, and a tap anywhere ends choosing its section.
        if gestureRecognizer is UIPinchGestureRecognizer { return true }
        if gestureRecognizer is UITapGestureRecognizer, isChoosingSection { return true }
        let location = gestureRecognizer.location(in: self)
        let point = LayoutPoint(x: Double(location.x / bounds.width), y: Double(location.y / bounds.height))
        let frame = layout.panes[index].frame
        let slop = 0.05
        let padded = LayoutRect(
            x: frame.x - slop,
            y: frame.y - slop,
            width: frame.width + 2 * slop,
            height: frame.height + 2 * slop
        )
        return padded.contains(point)
    }

    @objc private func panned(_ recognizer: UIPanGestureRecognizer) {
        guard bounds.width > 0, bounds.height > 0 else { return }
        switch recognizer.state {
        case .changed:
            let translation = recognizer.translation(in: self)
            recognizer.setTranslation(.zero, in: self)
            let delta = LayoutPoint(
                x: Double(translation.x / bounds.width),
                y: Double(translation.y / bounds.height)
            )
            onMove?(delta)
        case .ended, .cancelled, .failed:
            onEnd?()
        default:
            break
        }
    }

    @objc private func pinched(_ recognizer: UIPinchGestureRecognizer) {
        switch recognizer.state {
        case .changed:
            let scale = Double(recognizer.scale)
            recognizer.scale = 1
            onPinch?(scale)
        case .ended, .cancelled, .failed:
            onEnd?()
        default:
            break
        }
    }

    @objc private func tapped() {
        onTap?()
    }

    func sourceAspect(for camera: CameraPosition) -> Double? {
        let picture = camera == .front ? images.front : images.back
        guard let picture, picture.height > 0 else { return nil }
        return Double(picture.width) / Double(picture.height)
    }

    override func draw(_: CGRect) {
        guard let context = UIGraphicsGetCurrentContext(), let layout, canvasAspect > 0 else { return }
        let width = bounds.width
        let height = bounds.height
        for pane in layout.sortedPanes {
            let picture: CGImage? = pane.camera == .front ? images.front : images.back
            guard let picture, picture.height > 0 else { continue }
            let pictureWidth = Double(picture.width)
            let pictureHeight = Double(picture.height)
            let source = pane.sourceRect(canvasAspect: canvasAspect, sourceAspect: pictureWidth / pictureHeight)
            let crop = CGRect(
                x: source.x * pictureWidth,
                y: source.y * pictureHeight,
                width: source.width * pictureWidth,
                height: source.height * pictureHeight
            )
            guard let cropped = picture.cropping(to: crop) else { continue }
            let target = CGRect(
                x: pane.frame.x * width,
                y: pane.frame.y * height,
                width: pane.frame.width * width,
                height: pane.frame.height * height
            )
            context.saveGState()
            // The thumbnail shows the fading edge as a smaller shape.
            let feather = pane.featherWidth(width: target.width, height: target.height) / 2
            let radius = max(pane.radius(width: target.width, height: target.height) - feather, 0)
            let path = UIBezierPath(roundedRect: target.insetBy(dx: feather, dy: feather), cornerRadius: radius)
            context.addPath(path.cgPath)
            context.clip()
            if pane.camera == .front ? mirrorFront : mirrorBack {
                context.translateBy(x: target.minX + target.maxX, y: 0)
                context.scaleBy(x: -1, y: 1)
            }
            UIImage(cgImage: cropped).draw(in: target)
            context.restoreGState()
        }
        guard isChoosingSection, let index = layout.pipIndex else { return }
        let pane = layout.panes[index]
        let outline = CGRect(
            x: pane.frame.x * width,
            y: pane.frame.y * height,
            width: pane.frame.width * width,
            height: pane.frame.height * height
        ).insetBy(dx: 1, dy: 1)
        let radius = pane.radius(width: outline.width, height: outline.height)
        let path = UIBezierPath(roundedRect: outline, cornerRadius: radius)
        path.lineWidth = 2
        UIColor.systemYellow.setStroke()
        path.stroke()
    }
}
