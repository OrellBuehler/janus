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
        mirrorFront: Bool,
        mirrorBack: Bool = false
    ) -> Data? {
        var images: [CameraPosition: CIImage] = [:]
        var properties: [CameraPosition: [String: Any]] = [:]
        for (camera, data) in photos {
            guard let image = CIImage(data: data, options: [.applyOrientationProperty: true]) else { continue }
            properties[camera] = image.properties
            let origin = CGAffineTransform(translationX: -image.extent.minX, y: -image.extent.minY)
            images[camera] = image.transformed(by: origin)
        }
        guard !images.isEmpty, canvas.aspect > 0 else { return nil }
        let sizes = images.mapValues { image in
            Canvas(width: Int(image.extent.width.rounded()), height: Int(image.extent.height.rounded()))
        }
        let size = StillCanvas.canvas(layout: layout, aspect: canvas.aspect, sources: sizes)
        var result = image(
            sources: images,
            layout: layout,
            canvasAspect: canvas.aspect,
            size: size,
            mirrorFront: mirrorFront,
            mirrorBack: mirrorBack
        )
        // The photo carries the lens and exposure of the main picture, not of whichever pane was drawn last.
        let main = properties[layout.primary] ?? properties.values.first ?? [:]
        result = result.settingProperties(metadata(from: main, width: size.width, height: size.height))
        guard let colorSpace = CGColorSpace(name: CGColorSpace.displayP3) else { return nil }
        let sources = images.map { "\($0.key.rawValue) \(Int($0.value.extent.width))x\(Int($0.value.extent.height))" }
        Diagnostics.shared.log(
            "photo",
            "composed \(size.width)x\(size.height) from \(sources.sorted().joined(separator: ", "))"
        )
        return context.heifRepresentation(of: result, format: .RGBA8, colorSpace: colorSpace, options: [:])
    }

    /// The layout drawn with `sources` (upright, their extent starting at zero) at `size`: the composed photo, and
    /// the editor's preview of it at a smaller size.
    static func image(
        sources images: [CameraPosition: CIImage],
        layout: LayoutState,
        canvasAspect: Double,
        size: Canvas,
        mirrorFront: Bool,
        mirrorBack: Bool
    ) -> CIImage {
        let width = Double(size.width)
        let height = Double(size.height)
        var result = CIImage(color: .black).cropped(to: CGRect(x: 0, y: 0, width: width, height: height))
        for pane in layout.sortedPanes {
            guard let source = images[pane.camera] else { continue }
            let extent = source.extent
            let rect = pane.sourceRect(canvasAspect: canvasAspect, sourceAspect: extent.width / extent.height)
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
            if pane.camera == .front ? mirrorFront : mirrorBack {
                image = image.transformed(by: CGAffineTransform(scaleX: -1, y: 1)
                    .concatenating(CGAffineTransform(translationX: crop.width, y: 0)))
            }
            let scale = CGAffineTransform(scaleX: target.width / crop.width, y: target.height / crop.height)
            image = image.transformed(by: scale)
                .transformed(by: CGAffineTransform(translationX: target.minX, y: target.minY))
                .cropped(to: target)
            let radius = pane.radius(width: target.width, height: target.height)
            let feather = pane.featherWidth(width: target.width, height: target.height)
            if radius > 0 || feather > 0 {
                // The fading edge is a blurred mask: close to the ramp of the video shader, not identical.
                let generator = CIFilter.roundedRectangleGenerator()
                generator.extent = target.insetBy(dx: feather / 2, dy: feather / 2)
                generator.radius = Float(max(radius - feather / 2, 0))
                generator.color = .white
                var shape = generator.outputImage
                if feather > 0 {
                    shape = shape?.applyingGaussianBlur(sigma: feather / 4).cropped(to: target)
                }
                if let mask = shape {
                    result = image.applyingFilter("CIBlendWithAlphaMask", parameters: [
                        kCIInputBackgroundImageKey: result,
                        kCIInputMaskImageKey: mask,
                    ])
                    continue
                }
            }
            result = image.composited(over: result)
        }
        return result.cropped(to: CGRect(x: 0, y: 0, width: width, height: height))
    }

    /// A composed image for the screen, in the color space of the saved photo.
    static func picture(of image: CIImage) -> CGImage? {
        guard let colorSpace = CGColorSpace(name: CGColorSpace.displayP3) else { return nil }
        return context.createCGImage(image, from: image.extent, format: .RGBA8, colorSpace: colorSpace)
    }

    /// The metadata of a source photo for the composed one: upright, with the size of the result.
    private static func metadata(from source: [String: Any], width: Int, height: Int) -> [String: Any] {
        var result = source
        result[kCGImagePropertyOrientation as String] = 1
        result[kCGImagePropertyPixelWidth as String] = width
        result[kCGImagePropertyPixelHeight as String] = height
        if var tiff = result[kCGImagePropertyTIFFDictionary as String] as? [String: Any] {
            tiff[kCGImagePropertyTIFFOrientation as String] = 1
            result[kCGImagePropertyTIFFDictionary as String] = tiff
        }
        if var exif = result[kCGImagePropertyExifDictionary as String] as? [String: Any] {
            exif[kCGImagePropertyExifPixelXDimension as String] = width
            exif[kCGImagePropertyExifPixelYDimension as String] = height
            result[kCGImagePropertyExifDictionary as String] = exif
        }
        return result
    }

    /// "4032x3024" from the header of an encoded image, for the log.
    static func pixelSize(of data: Data) -> String {
        guard let stored = header(of: data)?.size else { return "?" }
        return "\(stored.width)x\(stored.height)"
    }

    /// The size of an encoded image as it is shown, turned as its orientation tag says.
    static func uprightSize(of data: Data) -> Canvas? {
        header(of: data).map { $0.orientation > 4 ? $0.size.rotated : $0.size }
    }

    private static func header(of data: Data) -> (size: Canvas, orientation: Int)? {
        guard
            let source = CGImageSourceCreateWithData(data as CFData, nil),
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let width = properties[kCGImagePropertyPixelWidth] as? Int,
            let height = properties[kCGImagePropertyPixelHeight] as? Int
        else { return nil }
        let orientation = properties[kCGImagePropertyOrientation] as? Int ?? 1
        return (Canvas(width: width, height: height), orientation)
    }
}
