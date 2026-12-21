import JanusKit
import UIKit

/// Shows a photo kept as two files in the editor, drawn by `PhotoComposer` as the exported photo, at the size of the
/// screen.
@MainActor
final class EditorPhoto {
    let view: UIImageView = StageImageView()
    var layoutAt: (Double) -> LayoutState

    private let sidecar: Sidecar
    private let directory: URL
    private var pictures = SourcePictures()
    private var isDrawing = false
    private var needsDraw = false

    init(sidecar: Sidecar, directory: URL, layoutAt: @escaping (Double) -> LayoutState) {
        self.sidecar = sidecar
        self.directory = directory
        self.layoutAt = layoutAt
        view.backgroundColor = .black
        view.contentMode = .scaleToFill
        view.isUserInteractionEnabled = false
    }

    func sourceAspect(for camera: CameraPosition) -> Double? {
        pictures.aspect(of: camera)
    }

    /// The upright picture of a camera, once loaded.
    func picture(of camera: CameraPosition) -> CIImage? {
        pictures.images[camera]
    }

    func load(maxPixels: Int) async {
        let sidecar = sidecar
        let directory = directory
        pictures = await Task.detached(priority: .userInitiated) {
            SourcePictures.photos(sidecar: sidecar, directory: directory, maxPixels: maxPixels)
        }.value
        setNeedsDisplay()
    }

    /// Draws again with the current layout; while a picture is being drawn the next waits for it.
    func setNeedsDisplay() {
        needsDraw = true
        guard !isDrawing else { return }
        let scale = view.window?.screen.nativeScale ?? view.traitCollection.displayScale
        let width = Int((view.bounds.width * scale).rounded())
        guard width > 0, !pictures.images.isEmpty else { return }
        needsDraw = false
        isDrawing = true
        let pictures = pictures
        let layout = layoutAt(0)
        let sidecar = sidecar
        Task { [weak self] in
            let image = await Task.detached(priority: .userInitiated) {
                Unchecked(pictures.composed(layout: layout, sidecar: sidecar, width: width))
            }.value
            guard let self else { return }
            isDrawing = false
            if let picture = image.value {
                view.image = UIImage(cgImage: picture)
            }
            if needsDraw {
                setNeedsDisplay()
            }
        }
    }
}

/// Takes the size of the stage: the size of its picture would push the controls off the screen.
private final class StageImageView: UIImageView {
    override var intrinsicContentSize: CGSize {
        CGSize(width: UIView.noIntrinsicMetric, height: UIView.noIntrinsicMetric)
    }
}
