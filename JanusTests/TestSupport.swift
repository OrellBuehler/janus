@preconcurrency import AVFoundation
import CoreImage
import CoreVideo
import ImageIO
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

    /// A piece of a tone, as the microphone hands it out.
    static func tone(at time: CMTime, samples count: Int) throws -> CMSampleBuffer {
        var description = AudioStreamBasicDescription(
            mSampleRate: 48000,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 2,
            mFramesPerPacket: 1,
            mBytesPerFrame: 2,
            mChannelsPerFrame: 1,
            mBitsPerChannel: 16,
            mReserved: 0
        )
        var createdFormat: CMAudioFormatDescription?
        CMAudioFormatDescriptionCreate(
            allocator: kCFAllocatorDefault,
            asbd: &description,
            layoutSize: 0,
            layout: nil,
            magicCookieSize: 0,
            magicCookie: nil,
            extensions: nil,
            formatDescriptionOut: &createdFormat
        )
        let format = try XCTUnwrap(createdFormat)
        let step = 2 * Double.pi * 440 / 48000
        let samples: [Int16] = (0 ..< count).map { Int16(8000 * sin(Double($0) * step)) }
        let size = count * MemoryLayout<Int16>.size
        var createdBlock: CMBlockBuffer?
        CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault,
            memoryBlock: nil,
            blockLength: size,
            blockAllocator: kCFAllocatorDefault,
            customBlockSource: nil,
            offsetToData: 0,
            dataLength: size,
            flags: kCMBlockBufferAssureMemoryNowFlag,
            blockBufferOut: &createdBlock
        )
        let block = try XCTUnwrap(createdBlock)
        CMBlockBufferReplaceDataBytes(
            with: samples,
            blockBuffer: block,
            offsetIntoDestination: 0,
            dataLength: size
        )
        var sample: CMSampleBuffer?
        CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: kCFAllocatorDefault,
            dataBuffer: block,
            formatDescription: format,
            sampleCount: count,
            presentationTimeStamp: time,
            packetDescriptions: nil,
            sampleBufferOut: &sample
        )
        return try XCTUnwrap(sample)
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

/// Reads the sound of files back and finds the test tones in it.
enum TestSound {
    /// One channel of floats at 48 kHz.
    static var settings: [String: Any] {
        [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: 48000,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
    }

    static func read(_ url: URL) async throws -> [Float] {
        let asset = AVURLAsset(url: url)
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        let track = try XCTUnwrap(tracks.first)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
        return try read(output, of: reader)
    }

    /// Each sample at the place its timestamp says.
    static func read(_ output: AVAssetReaderOutput, of reader: AVAssetReader) throws -> [Float] {
        reader.add(output)
        XCTAssertTrue(reader.startReading())
        var sound: [Float] = []
        while let sample = output.copyNextSampleBuffer() {
            let count = CMSampleBufferGetNumSamples(sample)
            guard count > 0, let data = CMSampleBufferGetDataBuffer(sample) else { continue }
            var samples = [Float](repeating: 0, count: count)
            let size = count * MemoryLayout<Float>.size
            CMBlockBufferCopyDataBytes(data, atOffset: 0, dataLength: size, destination: &samples)
            let place = max(SoundBlock.position(at: CMSampleBufferGetPresentationTimeStamp(sample).seconds), 0)
            if place > sound.count {
                sound += [Float](repeating: 0, count: place - sound.count)
            }
            sound += samples
        }
        XCTAssertEqual(reader.status, .completed)
        return sound
    }

    /// How strong the tone of a side is between two times; `SyntheticSound` plays it with 0.3.
    static func amplitude(of side: CameraPosition?, in sound: [Float], from: Double, to: Double) throws -> Double {
        let end = SoundBlock.position(at: to)
        let range = try XCTUnwrap(
            end <= sound.count ? SoundBlock.position(at: from) ..< end : nil,
            "the sound ends at \(Double(sound.count) / SoundBlock.sampleRate) s"
        )
        // In short pieces: sound that is being fitted to its timestamps slips against the pure tone.
        let pieces = stride(from: range.lowerBound, to: end, by: 4800).map { $0 ..< min($0 + 4800, end) }
        let sum = pieces.reduce(0) { $0 + amplitude(of: side, in: sound, at: $1) * Double($1.count) }
        return sum / Double(range.count)
    }

    /// The usual strength of a tone over a file: a window around a gap does not matter.
    static func level(of side: CameraPosition?, in sound: [Float]) throws -> Double {
        let window = 4800
        let starts = stride(from: window, to: sound.count - 2 * window, by: window)
        let levels = starts.map { amplitude(of: side, in: sound, at: $0 ..< $0 + window) }.sorted()
        return try XCTUnwrap(levels.isEmpty ? nil : levels[levels.count / 2], "only \(sound.count) samples")
    }

    private static func amplitude(of side: CameraPosition?, in sound: [Float], at range: Range<Int>) -> Double {
        let step = 2 * Double.pi * SyntheticSound.frequency(of: side) / SoundBlock.sampleRate
        var real = 0.0
        var imaginary = 0.0
        for index in range {
            real += Double(sound[index]) * cos(Double(index) * step)
            imaginary += Double(sound[index]) * sin(Double(index) * step)
        }
        return 2 * (real * real + imaginary * imaginary).squareRoot() / Double(range.count)
    }

    /// A capture buffer in any layout of uncompressed sound.
    static func buffer(
        _ data: [UInt8],
        frames: Int,
        description: AudioStreamBasicDescription,
        at time: CMTime
    ) throws -> CMSampleBuffer {
        var description = description
        var createdFormat: CMAudioFormatDescription?
        CMAudioFormatDescriptionCreate(
            allocator: kCFAllocatorDefault,
            asbd: &description,
            layoutSize: 0,
            layout: nil,
            magicCookieSize: 0,
            magicCookie: nil,
            extensions: nil,
            formatDescriptionOut: &createdFormat
        )
        let format = try XCTUnwrap(createdFormat)
        var createdBlock: CMBlockBuffer?
        CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault,
            memoryBlock: nil,
            blockLength: data.count,
            blockAllocator: kCFAllocatorDefault,
            customBlockSource: nil,
            offsetToData: 0,
            dataLength: data.count,
            flags: kCMBlockBufferAssureMemoryNowFlag,
            blockBufferOut: &createdBlock
        )
        let block = try XCTUnwrap(createdBlock)
        CMBlockBufferReplaceDataBytes(with: data, blockBuffer: block, offsetIntoDestination: 0, dataLength: data.count)
        var sample: CMSampleBuffer?
        CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: kCFAllocatorDefault,
            dataBuffer: block,
            formatDescription: format,
            sampleCount: frames,
            presentationTimeStamp: time,
            packetDescriptions: nil,
            sampleBufferOut: &sample
        )
        return try XCTUnwrap(sample)
    }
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

/// The GPS block of a photo file; nil without one.
func gps(in url: URL) throws -> [CFString: Any]? {
    let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
    let properties = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
    return properties[kCGImagePropertyGPSDictionary] as? [CFString: Any]
}

/// The colour at a place of a saved photo, from the top left.
func color(inPhoto url: URL, x: Double, y: Double) throws -> RGB {
    let image = try XCTUnwrap(CIImage(contentsOf: url, options: [.applyOrientationProperty: true]))
    let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
    var pixel = [UInt8](repeating: 0, count: 4)
    let point = CGRect(
        x: (x * image.extent.width).rounded(.down),
        y: ((1 - y) * image.extent.height).rounded(.down),
        width: 1,
        height: 1
    )
    CIContext().render(image, toBitmap: &pixel, rowBytes: 4, bounds: point, format: .RGBA8, colorSpace: space)
    return RGB(red: Double(pixel[0]) / 255, green: Double(pixel[1]) / 255, blue: Double(pixel[2]) / 255)
}

/// The place a movie file names; nil without one.
func place(in url: URL) async throws -> String? {
    let metadata = try await AVURLAsset(url: url).load(.metadata)
    let items = AVMetadataItem.metadataItems(from: metadata, filteredByIdentifier: .quickTimeMetadataLocationISO6709)
    return try await items.first?.load(.stringValue)
}

/// When the sound can be heard: the reader fills the time before it with silence.
func firstTone(in url: URL) async throws -> Double? {
    let asset = AVURLAsset(url: url)
    let tracks = try await asset.loadTracks(withMediaType: .audio)
    let track = try XCTUnwrap(tracks.first)
    let reader = try AVAssetReader(asset: asset)
    let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
        AVFormatIDKey: kAudioFormatLinearPCM,
        AVSampleRateKey: 48000,
        AVNumberOfChannelsKey: 1,
        AVLinearPCMBitDepthKey: 16,
        AVLinearPCMIsFloatKey: false,
        AVLinearPCMIsBigEndianKey: false,
        AVLinearPCMIsNonInterleaved: false,
    ])
    reader.add(output)
    XCTAssertTrue(reader.startReading())
    while let sample = output.copyNextSampleBuffer() {
        let count = CMSampleBufferGetNumSamples(sample)
        guard count > 0, let block = CMSampleBufferGetDataBuffer(sample) else { continue }
        var samples = [Int16](repeating: 0, count: count)
        let size = count * MemoryLayout<Int16>.size
        CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: size, destination: &samples)
        if let first = samples.firstIndex(where: { abs(Int($0)) > 2000 }) {
            return CMSampleBufferGetPresentationTimeStamp(sample).seconds + Double(first) / 48000
        }
    }
    return nil
}

extension SyntheticFrameSource {
    /// Enough for what the tests record, and few enough for a simulator to compose and encode them while the pipeline
    /// queue keeps up.
    static let testPictures = 15
}

extension FrameSource {
    /// The synthetic cameras behind any of the sources the tests use.
    var syntheticCameras: SyntheticFrameSource? {
        self as? SyntheticFrameSource ?? (self as? PhotoOutputSource)?.inner ?? (self as? MicrophoneSource)?.cameras
    }
}

/// The synthetic cameras with a microphone: a tone without gaps for as long as the engine wants sound.
final class MicrophoneSource: FrameSource, FrameSink, @unchecked Sendable {
    let cameras: SyntheticFrameSource
    weak var sink: FrameSink?
    private let queue: DispatchQueue
    private var timer: DispatchSourceTimer?
    /// On the source's queue: when the sound was last asked for.
    private(set) var soundStart = CMTime.zero
    private var samples = 0
    /// On the source's queue: when each picture of the back camera that was handed on was captured.
    private(set) var pictureTimes: [Double] = []

    init(queue: DispatchQueue) {
        cameras = SyntheticFrameSource(queue: queue)
        self.queue = queue
        cameras.sink = self
    }

    func receive(_ frame: CameraFrame) {
        if frame.camera == .back {
            pictureTimes.append(frame.time.seconds)
        }
        sink?.receive(frame)
    }

    func receive(_ audio: AudioSample) {
        sink?.receive(audio)
    }

    func receive(_ event: SourceEvent) {
        sink?.receive(event)
    }

    var isMultiCamSupported: Bool {
        cameras.isMultiCamSupported
    }

    let hasAudio = true

    var orientation: SourceOrientation {
        cameras.orientation
    }

    func formats(for camera: CameraPosition) -> [FormatDescriptor] {
        cameras.formats(for: camera)
    }

    func secondFormats(_ second: SecondSource) -> [FormatDescriptor] {
        cameras.secondFormats(second)
    }

    func availability(of second: SecondSource) -> SecondAvailability {
        cameras.availability(of: second)
    }

    func probe(second: SecondSource, completion: @escaping @Sendable ([CapabilityEntry]) -> Void) {
        cameras.probe(second: second, completion: completion)
    }

    func apply(_ request: SourceRequest, completion: @escaping @Sendable (AppliedFormat?) -> Void) {
        cameras.apply(request, completion: completion)
    }

    func stop(completion: (@Sendable () -> Void)?) {
        cameras.stop(completion: completion)
    }

    /// Called on the engine's queue, as the tone is delivered.
    func setAudio(_ sound: SoundSource?) {
        timer?.cancel()
        timer = nil
        guard sound != nil else { return }
        soundStart = now
        samples = 0
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: 1.0 / 30)
        timer.setEventHandler { [weak self] in self?.tick() }
        timer.resume()
        self.timer = timer
    }

    /// In the small blocks a microphone delivers: a late tick must not hand out one that reaches far past a stop.
    private func tick() {
        let total = Int((now - soundStart).seconds * 48000)
        while samples < total {
            let count = min(total - samples, 1024)
            let time = soundStart + CMTime(value: CMTimeValue(samples), timescale: 48000)
            guard let tone = try? TestBuffers.tone(at: time, samples: count) else { return }
            samples += count
            sink?.receive(AudioSample(buffer: tone))
        }
    }
}

/// The synthetic cameras with photo outputs: delivers HEIC photos like `AVCapturePhotoOutput` would.
final class PhotoOutputSource: FrameSource, @unchecked Sendable {
    /// One for all photos: a new one compiles its kernels again.
    private static let context = CIContext()
    let inner: SyntheticFrameSource
    private let queue: DispatchQueue
    private(set) var photoRequests = 0
    /// For each format asked for: whether a lighter one was asked for beside it, to run while nothing records.
    private(set) var lighterAsked: [Bool] = []
    /// The sound each session was to be wired for.
    private(set) var soundsAsked: [SoundSource] = []
    private(set) var delivered: [CameraPosition: Data] = [:]
    /// A back lens it finds no format for.
    var refusedLens: Lens?
    /// While set, a format or a photo is answered only by `answer`.
    var holdsFormats = false
    var holdsPhotos = false
    /// While set, a photo is answered with this failure.
    var photoFailure: String?
    /// While set, the photos of an answer cannot be read.
    var garblesPhotos = false
    private var held: [() -> Void] = []
    /// While set, a format is made but the engine hears of it only at `finish`.
    var holdsCompletions = false
    private var unfinished: [() -> Void] = []
    /// While set, the present stands here: what is drawn over a change of the lens moves only as the test moves it.
    var stoppedClock: Double?
    /// What the last request asked to write into the photos.
    private(set) var requestedPosition: Position?

    var zoom: [CameraPosition: Double] {
        inner.zoom
    }

    /// On the source's queue: lets through what was held back.
    func answer() {
        holdsFormats = false
        holdsPhotos = false
        let waiting = held
        held = []
        for reply in waiting {
            reply()
        }
    }

    /// On the source's queue: hands the engine the formats it has not heard of.
    func finish() {
        holdsCompletions = false
        let waiting = unfinished
        unfinished = []
        for reply in waiting {
            reply()
        }
    }

    init(queue: DispatchQueue) {
        inner = SyntheticFrameSource(queue: queue)
        self.queue = queue
    }

    var now: CMTime {
        stoppedClock.map { CMTime(seconds: $0, preferredTimescale: 1_000_000_000) } ?? inner.now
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

    func formats(of camera: BackCamera) -> [FormatDescriptor] {
        inner.formats(of: camera)
    }

    func virtualCameras(mode: CaptureMode, second: SecondSource) -> [BackCamera] {
        inner.virtualCameras(mode: mode, second: second)
    }

    func lensOptions(for slot: CameraPosition, mode: CaptureMode, second: SecondSource) -> [LensOption] {
        inner.lensOptions(for: slot, mode: mode, second: second)
    }

    func setZoom(_ factors: [CameraPosition: Double], ramps: Bool) {
        inner.setZoom(factors, ramps: ramps)
    }

    func apply(_ request: SourceRequest, completion: @escaping @Sendable (AppliedFormat?) -> Void) {
        lighterAsked.append(request.previewPlan != nil)
        soundsAsked.append(request.sound)
        let reply = {
            if request.lens == self.refusedLens {
                self.queue.async { completion(nil) }
            } else {
                self.inner.apply(request) { applied in
                    if self.holdsCompletions {
                        self.unfinished.append { completion(applied) }
                    } else {
                        completion(applied)
                    }
                }
            }
        }
        if holdsFormats {
            held.append(reply)
        } else {
            reply()
        }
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
        position: Position?,
        completion: @escaping @Sendable (PhotoOutcome) -> Void
    ) {
        queue.async {
            self.photoRequests += 1
            self.requestedPosition = position
            let colors: [CameraPosition: CIColor] = [
                .back: CIColor(red: 0.2, green: 0.4, blue: 0.8),
                .front: CIColor(red: 0.9, green: 0.5, blue: 0.2),
            ]
            var photos: [CapturedPhoto] = []
            for camera in cameras {
                let rect = CGRect(x: 0, y: 0, width: 600, height: 800)
                var image = CIImage(color: colors[camera] ?? .black).cropped(to: rect)
                if let position {
                    image = image.settingProperties([kCGImagePropertyGPSDictionary as String: position.gpsProperties])
                }
                let space = CGColorSpace(name: CGColorSpace.sRGB)
                guard let space, let data = PhotoOutputSource.context.heifRepresentation(
                    of: image,
                    format: .RGBA8,
                    colorSpace: space,
                    options: [:]
                )
                else { continue }
                self.delivered[camera] = data
                photos.append(CapturedPhoto(camera: camera, data: data))
            }
            let reply = {
                let taken = photos.map { photo in
                    self.garblesPhotos ? CapturedPhoto(camera: photo.camera, data: Data([0])) : photo
                }
                completion(self.photoFailure.map(PhotoOutcome.failed) ?? .captured(taken))
            }
            if self.holdsPhotos {
                self.held.append(reply)
            } else {
                reply()
            }
        }
    }
}
