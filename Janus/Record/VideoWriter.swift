@preconcurrency import AVFoundation
import JanusKit
import VideoToolbox

enum VideoWriterError: Error {
    case cannotAddInput
    case notStarted
    case failed(String)
}

struct VideoFormat {
    var width: Int
    var height: Int
    var range: DynamicRange
    var frameRate: Int
    var transform: CGAffineTransform = .identity
    var quality = VideoQuality.standard

    var bitrate: Int {
        StoragePolicy.bitrate(
            canvas: Canvas(width: width, height: height),
            frameRate: frameRate,
            range: range,
            quality: quality
        )
    }

    /// Frame reordering costs the encoder more work, which a live recording cannot spare; an export keeps it.
    func settings(realTime: Bool) -> [String: Any] {
        let color: [String: Any] = switch range {
        case .sdr:
            [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ]
        case .hlg:
            [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_2020,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_2100_HLG,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_2020,
            ]
        }
        let profile = range == .hlg ? kVTProfileLevel_HEVC_Main10_AutoLevel : kVTProfileLevel_HEVC_Main_AutoLevel
        var compression: [String: Any] = [
            AVVideoAverageBitRateKey: bitrate,
            AVVideoExpectedSourceFrameRateKey: frameRate,
            AVVideoProfileLevelKey: profile as String,
        ]
        if realTime {
            compression[AVVideoAllowFrameReorderingKey] = false
        }
        return [
            AVVideoCodecKey: AVVideoCodecType.hevc,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoColorPropertiesKey: color,
            AVVideoCompressionPropertiesKey: compression,
        ]
    }
}

/// Where the sound of a file starts and ends and how long it was missing in between, in seconds of the file.
private struct SoundLog {
    var dropped = 0
    /// How often sound that is kept for the writer found it busy.
    var busy = 0
    private var start: Double?
    private var end = 0.0
    private var longestGap = 0.0

    mutating func add(from time: Double, duration: Double) {
        if start == nil {
            start = time
        } else {
            longestGap = max(longestGap, time - end)
        }
        end = time + (duration.isFinite ? duration : 0)
    }

    var summary: String {
        let kept = busy > 0 ? ", writer busy \(busy) times" : ""
        guard let start else { return "no sound, \(dropped) dropped\(kept)" }
        let format = "sound %.2f to %.2f s, longest gap %.2f s, %d dropped"
        return String(format: format, start, end, longestGap, dropped) + kept
    }
}

/// One HEVC .mov with an optional audio track. Not thread safe: use from one queue.
final class VideoWriter: @unchecked Sendable {
    let url: URL
    private let writer: AVAssetWriter
    private let videoInput: AVAssetWriterInput
    private let adaptor: AVAssetWriterInputPixelBufferAdaptor
    private let audioInput: AVAssetWriterInput?
    private(set) var startTime: CMTime?
    private(set) var frameCount = 0
    private(set) var lastTime = CMTime.invalid
    private var isFinished = false
    private(set) var picturesFinished = false
    private(set) var audioFinished = false
    private var sound = SoundLog()

    init(url: URL, format: VideoFormat, audio: Bool, realTime: Bool = true, position: Position? = nil) throws {
        self.url = url
        try? FileManager.default.removeItem(at: url)
        writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        writer.shouldOptimizeForNetworkUse = false
        if let position {
            writer.metadata = [VideoWriter.locationItem(position)]
        }
        if realTime {
            // Fragments keep what was recorded playable when the app dies before the file is finished.
            writer.movieFragmentInterval = CMTime(seconds: 4, preferredTimescale: 600)
        }
        // Creating an input with settings the writer cannot apply raises an exception instead of an error.
        let settings = format.settings(realTime: realTime)
        guard writer.canApply(outputSettings: settings, forMediaType: .video) else {
            throw VideoWriterError.cannotAddInput
        }
        videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        videoInput.expectsMediaDataInRealTime = realTime
        videoInput.transform = format.transform
        adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: videoInput, sourcePixelBufferAttributes: nil)
        guard writer.canAdd(videoInput) else { throw VideoWriterError.cannotAddInput }
        writer.add(videoInput)
        if audio {
            var settings: [String: Any] = [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 48000,
                AVNumberOfChannelsKey: 1,
                AVEncoderBitRateKey: 128_000,
            ]
            if !writer.canApply(outputSettings: settings, forMediaType: .audio) {
                settings[AVEncoderBitRateKey] = 96000
            }
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: settings)
            input.expectsMediaDataInRealTime = realTime
            if writer.canAdd(input) {
                writer.add(input)
                audioInput = input
            } else {
                audioInput = nil
            }
        } else {
            audioInput = nil
        }
    }

    /// Where the file was made, in the form Photos and other players read.
    private static func locationItem(_ position: Position) -> AVMetadataItem {
        let item = AVMutableMetadataItem()
        item.identifier = .quickTimeMetadataLocationISO6709
        item.dataType = kCMMetadataDataType_QuickTimeMetadataLocation_ISO6709 as String
        item.value = position.iso6709 as NSString
        return item
    }

    var isStarted: Bool {
        startTime != nil
    }

    var isReady: Bool {
        videoInput.isReadyForMoreMediaData
    }

    var isAudioReady: Bool {
        audioInput?.isReadyForMoreMediaData ?? false
    }

    /// Where the sound of the file lies, for the diagnostics; nil without a sound track.
    var soundSummary: String? {
        audioInput == nil ? nil : sound.summary
    }

    var error: String? {
        writer.status == .failed ? (writer.error?.localizedDescription ?? "writer failed") : nil
    }

    func start(at time: CMTime) throws {
        guard startTime == nil else { return }
        guard writer.startWriting() else {
            throw VideoWriterError.failed(writer.error?.localizedDescription ?? "cannot start writing")
        }
        writer.startSession(atSourceTime: time)
        startTime = time
    }

    @discardableResult
    func append(_ buffer: CVPixelBuffer, at time: CMTime) -> Bool {
        guard !isFinished, let startTime, writer.status == .writing, time >= startTime else { return false }
        if lastTime.isValid, time <= lastTime { return false }
        guard videoInput.isReadyForMoreMediaData else { return false }
        // The second camera's first frame comes a little after the start: without this its file would begin
        // with a gap, which plays and exports as a black frame.
        let stamp = frameCount == 0 ? startTime : time
        guard adaptor.append(buffer, withPresentationTime: stamp) else { return false }
        lastTime = time
        frameCount += 1
        return true
    }

    /// False when the writer did not take it.
    @discardableResult
    func append(audio sample: CMSampleBuffer) -> Bool {
        guard !isFinished, !audioFinished, let audioInput, let startTime, writer.status == .writing else {
            return false
        }
        let time = CMSampleBufferGetPresentationTimeStamp(sample)
        guard time >= startTime else { return false }
        guard audioInput.isReadyForMoreMediaData, audioInput.append(sample) else {
            sound.dropped += 1
            return false
        }
        sound.add(from: (time - startTime).seconds, duration: CMSampleBufferGetDuration(sample).seconds)
        return true
    }

    /// Whether the writer can take sound that is kept for it. Without a sound track it is done with at once.
    func takesAudio() -> Bool {
        guard audioInput != nil else { return true }
        if !isAudioReady {
            sound.busy += 1
        }
        return isAudioReady
    }

    /// For sound that is kept: false while the writer cannot take more, so that it comes again. One it will never
    /// take is done with.
    func offer(audio sample: CMSampleBuffer) -> Bool {
        guard takesAudio() else { return false }
        append(audio: sample)
        return true
    }

    /// No more pictures: an offline writer stops waiting for them.
    func finishPictures() {
        guard !picturesFinished else { return }
        picturesFinished = true
        if writer.status == .writing {
            videoInput.markAsFinished()
        }
    }

    /// No more sound: an offline writer stops waiting for it.
    func finishAudio() {
        guard !audioFinished else { return }
        audioFinished = true
        if writer.status == .writing {
            audioInput?.markAsFinished()
        }
    }

    func cancel() {
        if writer.status == .writing {
            writer.cancelWriting()
        }
    }

    func finish(completion: @escaping @Sendable (Result<URL, Error>) -> Void) {
        let url = url
        // Sound alone is no video: without a picture there is no file.
        guard startTime != nil, frameCount > 0, writer.status == .writing else {
            let message = writer.error?.localizedDescription
            if writer.status == .writing || writer.status == .unknown {
                writer.cancelWriting()
            }
            completion(.failure(message.map(VideoWriterError.failed) ?? VideoWriterError.notStarted))
            return
        }
        isFinished = true
        finishPictures()
        finishAudio()
        let writer = writer
        writer.finishWriting {
            if writer.status == .completed {
                completion(.success(url))
            } else {
                completion(.failure(VideoWriterError.failed(writer.error?.localizedDescription ?? "finish failed")))
            }
        }
    }
}
