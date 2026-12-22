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
    /// How long the writer may take nothing at all before the export gives up, in seconds.
    private static let stallLimit = 30.0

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
        // The aspects of the upright pictures.
        var aspects: [CameraPosition: Double] = [:]
        for (camera, asset) in assets {
            guard let track = try await asset.loadTracks(withMediaType: .video).first else {
                throw RecompositorError.missingTrack
            }
            tracks[camera] = track
            turns[camera] = try await Recompositor.turns(from: track.load(.preferredTransform))
            let size = try await track.load(.naturalSize)
            if size.width > 0, size.height > 0 {
                let isTurned = turns[camera, default: 0] % 2 != 0
                aspects[camera] = Double(isTurned ? size.height / size.width : size.width / size.height)
            }
        }
        let faces = FacePaths(sidecar)
        guard
            let backAsset = assets[.back], let frontAsset = assets[.front],
            let backTrack = tracks[.back], let frontTrack = tracks[.front]
        else {
            throw RecompositorError.missingTrack
        }
        let duration = try await backAsset.load(.duration).seconds
        var sounds = try await ExportSound(assets: assets, hasSideSounds: sidecar.hasSideSounds)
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
        let readers = [backReader, frontReader].compactMap(\.self) + sounds.readers
        for reader in readers where !reader.startReading() {
            throw RecompositorError.cannotRead(reader.error?.localizedDescription ?? "start")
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
        let writer = try VideoWriter(
            url: output,
            format: format,
            audio: !sounds.isEmpty,
            realTime: realTime,
            position: sidecar.location
        )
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
            func state(_ picture: CMSampleBuffer?, _ sound: CMSampleBuffer?) -> String {
                func describe(_ sample: CMSampleBuffer?, _ isReady: Bool) -> String {
                    let next = sample
                        .map { String(format: "%.2f s", CMSampleBufferGetPresentationTimeStamp($0).seconds) }
                    return "\(next ?? "ended") ready \(isReady)"
                }
                let elapsed = Int(Date().timeIntervalSince(began))
                return "at frame \(frames), picture \(describe(picture, writer.isReady)), "
                    + "sound \(describe(sound, writer.isAudioReady)), after \(elapsed) s"
            }
            /// A reader can hand out samples without a picture, for a gap at the start of a track: skip those.
            func nextPicture(_ output: AVAssetReaderTrackOutput?) -> CMSampleBuffer? {
                while let sample = output?.copyNextSampleBuffer() {
                    if CMSampleBufferGetImageBuffer(sample) != nil {
                        return sample
                    }
                }
                return nil
            }
            var picture = nextPicture(backOutput)
            var front = nextPicture(frontOutput)
            var nextFront = nextPicture(frontOutput)
            guard let first = picture else {
                throw RecompositorError.cannotRead(backReader.error?.localizedDescription ?? "no pictures")
            }
            let start = CMSampleBufferGetPresentationTimeStamp(first)
            try writer.start(at: start)
            if sidecar.hasSideSounds {
                let curve = SoundCurve(
                    timeline: timeline,
                    mix: sidecar.soundMix ?? .follow,
                    sharedFrom: sidecar.soundSharedFrom
                )
                sounds.mix(curve, from: start)
            }
            var sound = sounds.next()
            var waitingSince: Date?

            feed: while true {
                try Task.checkCancellation()
                let step = TrackFeed.step(
                    pictures: TrackFeed.Track(
                        next: picture.map { CMSampleBufferGetPresentationTimeStamp($0).seconds },
                        isReady: writer.isReady,
                        isFinished: writer.picturesFinished
                    ),
                    sound: TrackFeed.Track(
                        next: sound.map { CMSampleBufferGetPresentationTimeStamp($0).seconds },
                        isReady: writer.isAudioReady,
                        isFinished: writer.audioFinished
                    )
                )
                if step != .wait {
                    waitingSince = nil
                }
                switch step {
                case .done:
                    break feed
                case .finishPictures:
                    writer.finishPictures()
                case .finishSound:
                    writer.finishAudio()
                case .sound:
                    if let sound {
                        writer.append(audio: sound)
                    }
                    sound = sounds.next()
                case .picture:
                    guard let back = picture else { continue }
                    picture = nextPicture(backOutput)
                    let time = CMSampleBufferGetPresentationTimeStamp(back)
                    while let candidate = nextFront, CMSampleBufferGetPresentationTimeStamp(candidate) <= time {
                        front = candidate
                        nextFront = nextPicture(frontOutput)
                    }
                    if writer.lastTime.isValid, time <= writer.lastTime { continue }
                    guard let backBuffer = CMSampleBufferGetImageBuffer(back),
                          let target = pool.next()
                    else { continue }
                    var buffers: [CameraPosition: CVPixelBuffer] = [.back: backBuffer]
                    if frontOutput == nil {
                        buffers[.front] = backBuffer
                    } else if let front, let frontBuffer = CMSampleBufferGetImageBuffer(front) {
                        buffers[.front] = frontBuffer
                    }
                    var request = RenderRequest(
                        layout: faces.resolve(
                            timeline.layout(at: time.seconds),
                            at: time.seconds,
                            canvasAspect: sidecar.canvas.aspect
                        ) { aspects[$0] },
                        buffers: buffers,
                        sidecar: sidecar,
                        turns: turns
                    )
                    request.output = target
                    compositor.render(request, wait: true)
                    guard writer.append(target, at: time) else {
                        throw RecompositorError.writer(writer.error ?? "append failed \(state(picture, sound))")
                    }
                    frames += 1
                    if duration > 0, frames % 10 == 0 {
                        progress(min(time.seconds / duration, 1))
                    }
                case .wait:
                    let since = waitingSince ?? Date()
                    waitingSince = since
                    guard writer.error == nil, Date().timeIntervalSince(since) < stallLimit else {
                        throw RecompositorError.writer(writer.error ?? "stalled \(state(picture, sound))")
                    }
                    try await Task.sleep(for: .milliseconds(2))
                }
            }
            for reader in readers where reader.status == .failed {
                throw RecompositorError.cannotRead(reader.error?.localizedDescription ?? "read failed")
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

/// The sound of an export: the track of the back file as it is, or front and back sound mixed as the editor plays
/// them. Each track has a reader of its own: the writer takes the sound seconds ahead of the pictures.
private struct ExportSound {
    private(set) var readers: [AVAssetReader] = []
    private var outputs: [CameraPosition: AVAssetReaderTrackOutput] = [:]
    private var pending: [CameraPosition: CMSampleBuffer] = [:]
    private var mixdown: SoundMixdown?

    var isEmpty: Bool {
        outputs.isEmpty
    }

    init(assets: [CameraPosition: AVURLAsset], hasSideSounds: Bool) async throws {
        var settings: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM]
        if hasSideSounds {
            // The mixer reads the samples itself, so their layout is not left to the reader.
            settings[AVLinearPCMBitDepthKey] = 32
            settings[AVLinearPCMIsFloatKey] = true
            settings[AVLinearPCMIsBigEndianKey] = false
            settings[AVLinearPCMIsNonInterleaved] = false
        }
        for side in hasSideSounds ? CameraPosition.allCases : [.back] {
            guard let asset = assets[side], let track = try await asset.loadTracks(withMediaType: .audio).first
            else { continue }
            let reader = try AVAssetReader(asset: asset)
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
            guard reader.canAdd(output) else { continue }
            reader.add(output)
            readers.append(reader)
            outputs[side] = output
        }
    }

    /// Both sides become one, with nothing before `start`.
    mutating func mix(_ curve: SoundCurve, from start: CMTime) {
        // Offline there is no hurry: a side is never left out because its reader hands out longer pieces.
        mixdown = SoundMixdown(curve: curve, start: start, wait: 2)
        for side in CameraPosition.allCases {
            read(side)
        }
    }

    mutating func next() -> CMSampleBuffer? {
        guard mixdown != nil else { return outputs[.back]?.copyNextSampleBuffer() }
        while true {
            if let sound = mixdown?.drain() {
                return sound
            }
            // The side that is behind goes on: neither runs far ahead of the other.
            let behind = pending.min {
                CMSampleBufferGetPresentationTimeStamp($0.value) < CMSampleBufferGetPresentationTimeStamp($1.value)
            }
            guard let behind else { return mixdown?.finish() }
            mixdown?.add(behind.value, side: behind.key)
            read(behind.key)
        }
    }

    private mutating func read(_ side: CameraPosition) {
        pending[side] = outputs[side]?.copyNextSampleBuffer()
        if pending[side] == nil {
            mixdown?.close(side)
        }
    }
}
