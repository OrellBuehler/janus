import CoreImage
import CoreImage.CIFilterBuiltins
import ImageIO
import JanusKit

/// Composes the photos of the two cameras into one still with the layout of the preview. Core Image, because the
/// Metal compositor belongs to the capture queue and is sized for the video canvas; this runs on any queue.
enum PhotoComposer {
    private static let context = CIContext()

    /// `photos` are encoded images with their orientation tag; the result is HEIC at the canvas aspect.
    static func compose(
        photos: [CameraPosition: Data],
        layout: LayoutState,
        canvas: Canvas,
        mirrorFront: Bool
    ) -> Data? {
        var images: [CameraPosition: CIImage] = [:]
        for (camera, data) in photos {
            guard let image = CIImage(data: data, options: [.applyOrientationProperty: true]) else { continue }
            let origin = CGAffineTransform(translationX: -image.extent.minX, y: -image.extent.minY)
            images[camera] = image.transformed(by: origin)
        }
        guard !images.isEmpty, canvas.aspect > 0 else { return nil }
        let sizes = images.mapValues { image in
            Canvas(width: Int(image.extent.width.rounded()), height: Int(image.extent.height.rounded()))
        }
        let size = StillCanvas.canvas(layout: layout, aspect: canvas.aspect, sources: sizes)
        let width = Double(size.width)
        let height = Double(size.height)
        var result = CIImage(color: .black).cropped(to: CGRect(x: 0, y: 0, width: width, height: height))
        for pane in layout.sortedPanes {
            guard let source = images[pane.camera] else { continue }
            let extent = source.extent
            let rect = pane.sourceRect(canvasAspect: canvas.aspect, sourceAspect: extent.width / extent.height)
            // Layout and crop coordinates run from the top left, Core Image from the bottom left.
            let crop = CGRect(
                x: rect.x * extent.width,
                y: (1 - rect.maxY) * extent.height,
                width: rect.width * extent.width,
                height: rect.height * extent.height
            )
            let target = CGRect(
                x: pane.frame.x * width,
                y: height - pane.frame.maxY * height,
                width: pane.frame.width * width,
                height: pane.frame.height * height
            )
            var image = source.cropped(to: crop)
                .transformed(by: CGAffineTransform(translationX: -crop.minX, y: -crop.minY))
            if mirrorFront, pane.camera == .front {
                image = image.transformed(by: CGAffineTransform(scaleX: -1, y: 1)
                    .concatenating(CGAffineTransform(translationX: crop.width, y: 0)))
            }
            let scale = CGAffineTransform(scaleX: target.width / crop.width, y: target.height / crop.height)
            image = image.transformed(by: scale)
                .transformed(by: CGAffineTransform(translationX: target.minX, y: target.minY))
                .cropped(to: target)
            if pane.cornerRadius > 0 {
                let generator = CIFilter.roundedRectangleGenerator()
                generator.extent = target
                generator.radius = Float(pane.cornerRadius * target.height)
                generator.color = .white
                if let mask = generator.outputImage {
                    result = image.applyingFilter("CIBlendWithAlphaMask", parameters: [
                        kCIInputBackgroundImageKey: result,
                        kCIInputMaskImageKey: mask,
                    ])
                    continue
                }
            }
            result = image.composited(over: result)
        }
        result = result.cropped(to: CGRect(x: 0, y: 0, width: width, height: height))
        guard let colorSpace = CGColorSpace(name: CGColorSpace.displayP3) else { return nil }
        let sources = images.map { "\($0.key.rawValue) \(Int($0.value.extent.width))x\(Int($0.value.extent.height))" }
        Diagnostics.shared.log(
            "photo",
            "composed \(size.width)x\(size.height) from \(sources.sorted().joined(separator: ", "))"
        )
        return context.heifRepresentation(of: result, format: .RGBA8, colorSpace: colorSpace, options: [:])
    }

    /// "4032x3024" from the header of an encoded image, for the log.
    static func pixelSize(of data: Data) -> String {
        guard
            let source = CGImageSourceCreateWithData(data as CFData, nil),
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let width = properties[kCGImagePropertyPixelWidth] as? Int,
            let height = properties[kCGImagePropertyPixelHeight] as? Int
        else { return "?" }
        return "\(width)x\(height)"
    }
}
