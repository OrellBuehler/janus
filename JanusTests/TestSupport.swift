import CoreImage
import CoreVideo
@testable import Janus
import JanusKit
import VideoToolbox
import XCTest

struct RGB: Equatable {
    var red: Double
    var green: Double
    var blue: Double

    static let backColor = RGB(red: 0.2, green: 0.4, blue: 0.8)
    static let frontColor = RGB(red: 0.9, green: 0.5, blue: 0.2)
    static let black = RGB(red: 0, green: 0, blue: 0)
}

enum TestBuffers {
    static func solid(width: Int, height: Int, range: DynamicRange, color: RGB) throws -> CVPixelBuffer {
        let buffer = try XCTUnwrap(PixelBuffers.make(width: width, height: height, range: range))
        SyntheticPattern.solid(buffer, red: color.red, green: color.green, blue: color.blue)
        return buffer
    }

    /// Left half one colour, right half another; `stacked` puts the left one on top instead.
    static func halves(
        width: Int,
        height: Int,
        range: DynamicRange,
        left: RGB,
        right: RGB,
        stacked: Bool = false
    ) throws -> CVPixelBuffer {
        let buffer = try XCTUnwrap(PixelBuffers.make(width: width, height: height, range: range))
        let coding = ColorCoding(range: range)
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        for plane in 0 ..< 2 {
            let base = try XCTUnwrap(CVPixelBufferGetBaseAddressOfPlane(buffer, plane))
            let stride = CVPixelBufferGetBytesPerRowOfPlane(buffer, plane)
            let planeWidth = CVPixelBufferGetWidthOfPlane(buffer, plane)
            let planeHeight = CVPixelBufferGetHeightOfPlane(buffer, plane)
            for row in 0 ..< planeHeight {
                for x in 0 ..< planeWidth {
                    let isFirst = stacked ? row < planeHeight / 2 : x < planeWidth / 2
                    let color = isFirst ? left : right
                    let encoded = coding.encode(red: color.red, green: color.green, blue: color.blue)
                    let samples = plane == 0 ? [encoded.luma] : [encoded.cb, encoded.cr]
                    for (offset, sample) in samples.enumerated() {
                        let value = UInt16((sample * 65535).rounded())
                        let index = x * samples.count + offset
                        let pointer = base + row * stride
                        if range == .sdr {
                            pointer.assumingMemoryBound(to: UInt8.self)[index] = UInt8(value >> 8)
                        } else {
                            pointer.assumingMemoryBound(to: UInt16.self)[index] = value
                        }
                    }
                }
            }
        }
        return buffer
    }

    /// The colour at a normalised position of a biplanar buffer.
    static func color(in buffer: CVPixelBuffer, x: Double, y: Double) throws -> RGB {
        let range = try XCTUnwrap(PixelBuffers.range(of: buffer))
        let coding = ColorCoding(range: range)
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        func sample(plane: Int, component: Int, components: Int) throws -> Double {
            let base = try XCTUnwrap(CVPixelBufferGetBaseAddressOfPlane(buffer, plane))
            let width = CVPixelBufferGetWidthOfPlane(buffer, plane)
            let height = CVPixelBufferGetHeightOfPlane(buffer, plane)
            let column = min(Int(x * Double(width)), width - 1)
            let row = min(Int(y * Double(height)), height - 1)
            let pointer = base + row * CVPixelBufferGetBytesPerRowOfPlane(buffer, plane)
            let index = column * components + component
            if range == .sdr {
                return Double(pointer.assumingMemoryBound(to: UInt8.self)[index]) / 255
            }
            return Double(pointer.assumingMemoryBound(to: UInt16.self)[index]) / 65535
        }
        let decoded = try coding.decode(
            luma: sample(plane: 0, component: 0, components: 1),
            cb: sample(plane: 1, component: 0, components: 2),
            cr: sample(plane: 1, component: 1, components: 2)
        )
        return RGB(red: decoded.red, green: decoded.green, blue: decoded.blue)
    }
}

func assertColor(
    _ actual: RGB,
    _ expected: RGB,
    accuracy: Double = 0.04,
    file: StaticString = #filePath,
    line: UInt = #line
) {
    XCTAssertEqual(actual.red, expected.red, accuracy: accuracy, "red", file: file, line: line)
    XCTAssertEqual(actual.green, expected.green, accuracy: accuracy, "green", file: file, line: line)
    XCTAssertEqual(actual.blue, expected.blue, accuracy: accuracy, "blue", file: file, line: line)
}

func temporaryDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

enum Encoders {
    static func hevc(main10: Bool = false) -> Bool {
        var created: VTCompressionSession?
        let status = VTCompressionSessionCreate(
            allocator: nil,
            width: 320,
            height: 180,
            codecType: kCMVideoCodecType_HEVC,
            encoderSpecification: nil,
            imageBufferAttributes: nil,
            compressedDataAllocator: nil,
            outputCallback: nil,
            refcon: nil,
            compressionSessionOut: &created
        )
        guard status == noErr, let session = created else { return false }
        defer { VTCompressionSessionInvalidate(session) }
        guard main10 else { return true }
        return VTSessionSetProperty(
            session,
            key: kVTCompressionPropertyKey_ProfileLevel,
            value: kVTProfileLevel_HEVC_Main10_AutoLevel
        ) == noErr
    }
}

/// The synthetic cameras with photo outputs: delivers HEIC photos like `AVCapturePhotoOutput` would.
final class PhotoOutputSource: FrameSource, @unchecked Sendable {
    private let inner: SyntheticFrameSource
    private let queue: DispatchQueue
    private(set) var photoRequests = 0
    private(set) var delivered: [CameraPosition: Data] = [:]

    init(queue: DispatchQueue) {
        inner = SyntheticFrameSource(queue: queue)
        self.queue = queue
    }

    var sink: FrameSink? {
        get { inner.sink }
        set { inner.sink = newValue }
    }

    var isMultiCamSupported: Bool {
        inner.isMultiCamSupported
    }

    var hasAudio: Bool {
        inner.hasAudio
    }

    var orientation: SourceOrientation {
        inner.orientation
    }

    var hasPhotoOutputs: Bool {
        true
    }

    func formats(for camera: CameraPosition) -> [FormatDescriptor] {
        inner.formats(for: camera)
    }

    func secondFormats(_ second: SecondSource) -> [FormatDescriptor] {
        inner.secondFormats(second)
    }

    func availability(of second: SecondSource) -> SecondAvailability {
        inner.availability(of: second)
    }

    func probe(second: SecondSource, completion: @escaping @Sendable ([CapabilityEntry]) -> Void) {
        inner.probe(second: second, completion: completion)
    }

    func apply(_ request: SourceRequest, completion: @escaping @Sendable (AppliedFormat?) -> Void) {
        inner.apply(request, completion: completion)
    }

    func stop(completion: (@Sendable () -> Void)?) {
        inner.stop(completion: completion)
    }

    func capFrameRate(_ rate: Int?) {
        inner.capFrameRate(rate)
    }

    func capturePhotos(
        of cameras: [CameraPosition],
        turns _: [CameraPosition: Int],
        completion: @escaping @Sendable (PhotoOutcome) -> Void
    ) {
        queue.async {
            self.photoRequests += 1
            let colors: [CameraPosition: CIColor] = [
                .back: CIColor(red: 0.2, green: 0.4, blue: 0.8),
                .front: CIColor(red: 0.9, green: 0.5, blue: 0.2),
            ]
            var photos: [CapturedPhoto] = []
            for camera in cameras {
                let rect = CGRect(x: 0, y: 0, width: 600, height: 800)
                let image = CIImage(color: colors[camera] ?? .black).cropped(to: rect)
                let space = CGColorSpace(name: CGColorSpace.sRGB)
                guard let space, let data = CIContext().heifRepresentation(
                    of: image,
                    format: .RGBA8,
                    colorSpace: space,
                    options: [:]
                )
                else { continue }
                self.delivered[camera] = data
                photos.append(CapturedPhoto(camera: camera, data: data))
            }
            completion(.captured(photos))
        }
    }
}
