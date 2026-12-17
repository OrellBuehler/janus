import CoreImage
import CoreVideo
import Foundation
import JanusKit

/// Photos in place of the test patterns, for the store screenshots: `back.jpg` and `front.jpg` of a folder. They
/// stand still, so a picture is drawn again only when the format or the exposure changes.
final class DemoPictures {
    /// Enough for pictures that do not move, and light on the simulator's encoder.
    static let frameRate = 10
    static let shortSide = 1080
    static let longSide = 1920

    private struct Key: Hashable {
        var width: Int
        var height: Int
        var range: DynamicRange
        var bias: Double
    }

    private let context = CIContext()
    private let images: [CameraPosition: CIImage]
    private var drawn: [CameraPosition: (key: Key, buffer: CVPixelBuffer)] = [:]

    init?(directory: URL) {
        var images: [CameraPosition: CIImage] = [:]
        for camera in CameraPosition.allCases {
            images[camera] = CIImage(contentsOf: directory.appendingPathComponent("\(camera.rawValue).jpg"))
        }
        guard images.count == CameraPosition.allCases.count else { return nil }
        self.images = images
    }

    func buffer(camera: CameraPosition, width: Int, height: Int, range: DynamicRange, bias: Double) -> CVPixelBuffer? {
        let key = Key(width: width, height: height, range: range, bias: bias)
        if let known = drawn[camera], known.key == key {
            return known.buffer
        }
        guard let image = images[camera], let buffer = PixelBuffers.make(width: width, height: height, range: range)
        else { return nil }
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        let scale = max(bounds.width / image.extent.width, bounds.height / image.extent.height)
        let scaled = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let centered = scaled.transformed(by: CGAffineTransform(
            translationX: bounds.midX - scaled.extent.midX,
            y: bounds.midY - scaled.extent.midY
        ))
        let exposed = centered.applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: bias])
        let name = range == .sdr ? CGColorSpace.itur_709 : CGColorSpace.itur_2100_HLG
        context.render(exposed, to: buffer, bounds: bounds, colorSpace: CGColorSpace(name: name))
        drawn[camera] = (key, buffer)
        return buffer
    }
}
