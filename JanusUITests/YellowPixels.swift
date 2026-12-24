import XCTest

extension XCUIElement {
    /// How much of the element is drawn in the yellow of a switched on button, from 0 to 1. A glass button can say
    /// that it is on and still show white. The test patterns have no yellow.
    @MainActor
    var yellowShare: Double {
        guard let picture = screenshot().image.cgImage,
              let space = CGColorSpace(name: CGColorSpace.sRGB)
        else { return 0 }
        let (width, height) = (picture.width, picture.height)
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let isDrawn = pixels.withUnsafeMutableBytes { bytes in
            guard let context = CGContext(
                data: bytes.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
            else { return false }
            context.draw(picture, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard isDrawn else { return 0 }
        let yellow = stride(from: 0, to: pixels.count, by: 4).count(where: { index in
            pixels[index] > 200 && pixels[index + 1] > 150 && pixels[index + 2] < 110
        })
        return Double(yellow) / Double(width * height)
    }
}
