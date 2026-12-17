@preconcurrency import AVFoundation
import JanusKit

enum LayoutChoice: Hashable {
    case recorded
    case preset(LayoutPreset, primary: CameraPosition)
    case custom(LayoutState)
    case timeline(LayoutTimeline)
}

extension RenderRequest {
    /// A frame of a recording kept as files: the editor shows it and the export writes it with the same request.
    init(
        layout: LayoutState,
        buffers: [CameraPosition: CVPixelBuffer],
        sidecar: Sidecar,
        turns: [CameraPosition: Int]
    ) {
        self.init(layout: layout, buffers: buffers)
        mirrorFront = sidecar.mirrorFront
        mirrorBack = sidecar.mirrorBack ?? false
        self.turns = turns
    }
}

enum RecompositorError: Error {
    case noSidecar
    case missingTrack
    case cannotRead(String)
    case noCompositor
    case writer(String)
}

/// Turns a two-file recording, or the one clean file of a camera shown twice, into one composited file, with the
/// recorded layout or a new one.
enum Recompositor {
    static func turns(from transform: CGAffineTransform) -> Int {
        let angle = atan2(Double(transform.b), Double(transform.a))
        return (Int((angle / (.pi / 2)).rounded()) % 4 + 4) % 4
    }

    static func export(
        sidecarURL: URL,
        choice: LayoutChoice,
        output: URL,
        quality: VideoQuality = .standard,
        progress: @escaping @Sendable (Double) -> Void = { _ in }
    ) async throws -> URL {
        guard let data = try? Data(contentsOf: sidecarURL), let sidecar = try? Sidecar.decode(data) else {
            throw RecompositorError.noSidecar
        }
        let directory = sidecarURL.deletingLastPathComponent()
        let assets: [CameraPosition: AVURLAsset] = [
            .back: AVURLAsset(url: directory.appendingPathComponent(sidecar.files.back)),
            .front: AVURLAsset(url: directory.appendingPathComponent(sidecar.files.front)),
        ]
        var tracks: [CameraPosition: AVAssetTrack] = [:]
        var turns: [CameraPosition: Int] = [:]
        for (camera, asset) in assets {
            guard let track = try await asset.loadTracks(withMediaType: .video).first else {
                throw RecompositorError.missingTrack
            }
            tracks[camera] = track
            turns[camera] = try await Recompositor.turns(from: track.load(.preferredTransform))
        }
        guard
            let backAsset = assets[.back], let frontAsset = assets[.front],
            let backTrack = tracks[.back], let frontTrack = tracks[.front]
        else {
            throw RecompositorError.missingTrack
        }
        let duration = try await backAsset.load(.duration).seconds
        let audioTrack = try await backAsset.loadTracks(withMediaType: .audio).first
        let frameRate = sidecar.frameRate ?? 30

        let pixelSettings: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: PixelBuffers.pixelFormat(for: sidecar.dynamicRange),
            kCVPixelBufferMetalCompatibilityKey as String: true,
        ]
        func videoOutput(_ track: AVAssetTrack, reader: AVAssetReader) throws -> AVAssetReaderTrackOutput {
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: pixelSettings)
            output.alwaysCopiesSampleData = false
            guard reader.canAdd(output) else { throw RecompositorError.cannotRead("video output") }
            reader.add(output)
            return output
        }
        let backReader = try AVAssetReader(asset: backAsset)
        // One camera shown twice is one file: every frame serves both pictures.
        let frontReader = try sidecar.files.isOneFile ? nil : AVAssetReader(asset: frontAsset)
        let backOutput = try videoOutput(backTrack, reader: backReader)
        let frontOutput = try frontReader.map { try videoOutput(frontTrack, reader: $0) }
        var audioOutput: AVAssetReaderTrackOutput?
        if let audioTrack {
            let settings: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM]
            let output = AVAssetReaderTrackOutput(track: audioTrack, outputSettings: settings)
            if backReader.canAdd(output) {
                backReader.add(output)
                audioOutput = output
            }
        }
        guard backReader.startReading(), frontReader?.startReading() ?? true else {
            let message = backReader.error?.localizedDescription ?? frontReader?.error?.localizedDescription ?? "start"
            throw RecompositorError.cannotRead(message)
        }

        guard let compositor = try? Compositor(), let pool = PixelBufferPool(
            canvas: sidecar.canvas,
            range: sidecar.dynamicRange
        )
        else {
            throw RecompositorError.noCompositor
        }
        compositor.configure(canvas: sidecar.canvas, range: sidecar.dynamicRange)
        let format = VideoFormat(
            width: sidecar.canvas.width,
            height: sidecar.canvas.height,
            range: sidecar.dynamicRange,
            frameRate: frameRate,
            quality: quality
        )
        // The simulator's software encoder needs seconds per frame in its offline mode.
        #if targetEnvironment(simulator)
        let realTime = true
        #else
        let realTime = false
        #endif
        let writer = try VideoWriter(url: output, format: format, audio: audioOutput != nil, realTime: realTime)
        let began = Date()

        let timeline: LayoutTimeline = switch choice {
        case .recorded: sidecar.recordedTimeline
        case let .preset(preset, primary): LayoutTimeline(.preset(
                preset,
                primary: primary,
                canvasAspect: sidecar.canvas.aspect
            ))
        case let .custom(layout): LayoutTimeline(layout)
        case let .timeline(edited): edited
        }
        var frames = 0
        do {
            /// A reader can hand out samples without a picture, for a gap at the start of a track: skip those.
            func nextPicture(_ output: AVAssetReaderTrackOutput?) -> CMSampleBuffer? {
                while let sample = output?.copyNextSampleBuffer() {
                    if CMSampleBufferGetImageBuffer(sample) != nil {
                        return sample
                    }
                }
                return nil
            }
            var front = nextPicture(frontOutput)
            var nextFront = nextPicture(frontOutput)
            var pendingAudio = audioOutput?.copyNextSampleBuffer()

            while let back = backOutput.copyNextSampleBuffer() {
                try Task.checkCancellation()
                let time = CMSampleBufferGetPresentationTimeStamp(back)
                while let candidate = nextFront, CMSampleBufferGetPresentationTimeStamp(candidate) <= time {
                    front = candidate
                    nextFront = nextPicture(frontOutput)
                }
                if writer.lastTime.isValid, time <= writer.lastTime { continue }
                guard let backBuffer = CMSampleBufferGetImageBuffer(back), let target = pool.next() else { continue }
                if !writer.isStarted {
                    try writer.start(at: time)
                }
                var buffers: [CameraPosition: CVPixelBuffer] = [.back: backBuffer]
                if frontOutput == nil {
                    buffers[.front] = backBuffer
                } else if let front, let frontBuffer = CMSampleBufferGetImageBuffer(front) {
                    buffers[.front] = frontBuffer
                }
                var request = RenderRequest(
                    layout: timeline.layout(at: time.seconds),
                    buffers: buffers,
                    sidecar: sidecar,
                    turns: turns
                )
                request.output = target
                compositor.render(request, wait: true)
                guard writer.appendBlocking(target, at: time) else {
                    let elapsed = Int(Date().timeIntervalSince(began))
                    let state = "at \(time.seconds) s, frame \(frames), ready \(writer.isReady), after \(elapsed) s"
                    throw RecompositorError.writer(writer.error ?? "append failed \(state)")
                }
                frames += 1
                while let audio = pendingAudio, CMSampleBufferGetPresentationTimeStamp(audio) <= time {
                    writer.appendBlocking(audio: audio)
                    pendingAudio = audioOutput?.copyNextSampleBuffer()
                }
                if pendingAudio == nil {
                    // An offline writer holds the video back until the audio input catches up or is finished.
                    writer.finishAudio()
                }
                if duration > 0, frames % 10 == 0 {
                    progress(min(time.seconds / duration, 1))
                }
            }
            while let audio = pendingAudio {
                writer.appendBlocking(audio: audio)
                pendingAudio = audioOutput?.copyNextSampleBuffer()
            }
            if backReader.status == .failed {
                throw RecompositorError.cannotRead(backReader.error?.localizedDescription ?? "read failed")
            }
        } catch {
            writer.cancel()
            throw error
        }

        let result: Result<URL, Error> = await withCheckedContinuation { continuation in
            writer.finish { continuation.resume(returning: $0) }
        }
        progress(1)
        Diagnostics.shared.log("export", "recomposed \(frames) frames to \(output.lastPathComponent)")
        return try result.get()
    }
}
