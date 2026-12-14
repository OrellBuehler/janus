import CoreVideo
import JanusKit

enum PixelBuffers {
    static func pixelFormat(for range: DynamicRange) -> OSType {
        switch range {
        case .sdr: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        case .hlg: kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
        }
    }

    static func range(of buffer: CVPixelBuffer) -> DynamicRange? {
        switch CVPixelBufferGetPixelFormatType(buffer) {
        case kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange: .sdr
        case kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange: .hlg
        default: nil
        }
    }

    static func attributes(width: Int, height: Int, range: DynamicRange) -> [CFString: Any] {
        [
            kCVPixelBufferPixelFormatTypeKey: pixelFormat(for: range),
            kCVPixelBufferWidthKey: width,
            kCVPixelBufferHeightKey: height,
            kCVPixelBufferMetalCompatibilityKey: true,
            kCVPixelBufferIOSurfacePropertiesKey: [CFString: Any](),
        ]
    }

    static func make(width: Int, height: Int, range: DynamicRange) -> CVPixelBuffer? {
        var buffer: CVPixelBuffer?
        let attributes = attributes(width: width, height: height, range: range) as CFDictionary
        CVPixelBufferCreate(kCFAllocatorDefault, width, height, pixelFormat(for: range), attributes, &buffer)
        if let buffer {
            tag(buffer, range: range)
        }
        return buffer
    }

    static func tag(_ buffer: CVPixelBuffer, range: DynamicRange) {
        let primaries: CFString
        let transfer: CFString
        let matrix: CFString
        switch range {
        case .sdr:
            primaries = kCVImageBufferColorPrimaries_ITU_R_709_2
            transfer = kCVImageBufferTransferFunction_ITU_R_709_2
            matrix = kCVImageBufferYCbCrMatrix_ITU_R_709_2
        case .hlg:
            primaries = kCVImageBufferColorPrimaries_ITU_R_2020
            transfer = kCVImageBufferTransferFunction_ITU_R_2100_HLG
            matrix = kCVImageBufferYCbCrMatrix_ITU_R_2020
        }
        CVBufferSetAttachment(buffer, kCVImageBufferColorPrimariesKey, primaries, .shouldPropagate)
        CVBufferSetAttachment(buffer, kCVImageBufferTransferFunctionKey, transfer, .shouldPropagate)
        CVBufferSetAttachment(buffer, kCVImageBufferYCbCrMatrixKey, matrix, .shouldPropagate)
    }
}

final class PixelBufferPool: @unchecked Sendable {
    let canvas: Canvas
    let range: DynamicRange
    private let pool: CVPixelBufferPool

    init?(canvas: Canvas, range: DynamicRange) {
        self.canvas = canvas
        self.range = range
        var pool: CVPixelBufferPool?
        let attributes = PixelBuffers.attributes(
            width: canvas.width,
            height: canvas.height,
            range: range
        ) as CFDictionary
        let poolAttributes = [kCVPixelBufferPoolMinimumBufferCountKey: 3] as CFDictionary
        CVPixelBufferPoolCreate(kCFAllocatorDefault, poolAttributes, attributes, &pool)
        guard let pool else { return nil }
        self.pool = pool
    }

    func next() -> CVPixelBuffer? {
        var buffer: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &buffer)
        if let buffer {
            PixelBuffers.tag(buffer, range: range)
        }
        return buffer
    }
}
