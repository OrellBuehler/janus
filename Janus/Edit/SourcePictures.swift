@preconcurrency import AVFoundation
import CoreImage
import ImageIO
import JanusKit

/// Upright pictures of both cameras of a recording kept as files, smaller than the originals: for the photo editor
/// and the library. Drawn with `PhotoComposer`, the code that writes a composed photo.
struct SourcePictures: @unchecked Sendable {
    var images: [CameraPosition: CIImage] = [:]

    /// The two photos, scaled down so the longer side has at most `maxPixels`.
    static func photos(sidecar: Sidecar, directory: URL, maxPixels: Int) -> SourcePictures {
        var result = SourcePictures()
        for camera in CameraPosition.allCases {
            let name = camera == .front ? sidecar.files.front : sidecar.files.back
            let url = directory.appendingPathComponent(name)
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { continue }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixels,
            ]
            guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { continue }
            result.images[camera] = CIImage(cgImage: image)
        }
        return result
    }

    /// One picture of each video, upright, near `seconds`.
    static func videoFrames(sidecar: Sidecar, directory: URL, seconds: Double, maxPixels: Int) async -> SourcePictures {
        var result = SourcePictures()
        for camera in CameraPosition.allCases {
            let name = camera == .front ? sidecar.files.front : sidecar.files.back
            let url = directory.appendingPathComponent(name)
            if let image = await frame(of: url, seconds: seconds, maxPixels: maxPixels) {
                result.images[camera] = CIImage(cgImage: image)
            }
        }
        return result
    }

    private static func frame(of url: URL, seconds: Double, maxPixels: Int) async -> CGImage? {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: maxPixels, height: maxPixels)
        for time in [seconds, 0] {
            if let result = try? await generator.image(at: CMTime(seconds: time, preferredTimescale: 600)) {
                return result.image
            }
        }
        return nil
    }

    func aspect(of camera: CameraPosition) -> Double? {
        guard let extent = images[camera]?.extent, extent.height > 0 else { return nil }
        return extent.width / extent.height
    }

    /// The layout drawn `width` pixels wide at the aspect of the canvas.
    func composed(layout: LayoutState, sidecar: Sidecar, width: Int) -> CGImage? {
        guard !images.isEmpty, width > 0, sidecar.canvas.aspect > 0 else { return nil }
        let height = max(Int((Double(width) / sidecar.canvas.aspect).rounded()), 1)
        let image = PhotoComposer.image(
            sources: images,
            layout: layout,
            canvasAspect: sidecar.canvas.aspect,
            size: Canvas(width: width, height: height),
            mirrorFront: sidecar.mirrorFront,
            mirrorBack: sidecar.mirrorBack ?? false
        )
        return PhotoComposer.picture(of: image)
    }
}
