@preconcurrency import AVFoundation
import JanusKit

struct RecordingResult {
    var name: String
    var directory: URL
    var videos: [URL]
    var sidecar: URL?
    var errors: [String]
    var droppedFrames: Int
    var frameCounts: [Int]
    /// Where the sound lies in the file, for the diagnostics.
    var sound: String?
}

struct RecordingSetup {
    var name: String
    var directory: URL
    var canvas: Canvas
    var range: DynamicRange
    var frameRate: Int
    var audio: Bool
    var mirrorFront: Bool
    var mirrorBack = false
    var driver: CameraPosition
    var second = SecondSource.front
    var quality = VideoQuality.standard
}

/// Both recorders are driven from the pipeline queue only.
protocol Recorder: AnyObject, Sendable {
    var setup: RecordingSetup { get }
    var isStarted: Bool { get }
    var droppedFrames: Int { get }
    /// Set once a writer cannot go on: the engine then ends the recording and keeps what exists.
    var failure: String? { get }
    func append(_ frame: CameraFrame)
    func append(_ audio: AudioSample)
    func record(_ layout: LayoutState, at time: CMTime)
    func finish(queue: DispatchQueue, completion: @escaping @Sendable (RecordingResult) -> Void)
}

private final class ResultBox: @unchecked Sendable {
    private let lock = NSLock()
    private var videos: [Int: URL] = [:]
    private var errors: [String] = []

    func set(_ result: Result<URL, Error>, index: Int) {
        lock.withLock {
            switch result {
            case let .success(url): videos[index] = url
            case let .failure(error): errors.append(String(describing: error))
            }
        }
    }

    var sortedVideos: [URL] {
        lock.withLock { videos.sorted { $0.key < $1.key }.map(\.value) }
    }

    var allErrors: [String] {
        lock.withLock { errors }
    }
}

final class TwoFileRecorder: Recorder, @unchecked Sendable {
    let setup: RecordingSetup
    private let writers: [CameraPosition: VideoWriter]
    private var log: LayoutEventLog
    private var startTime: CMTime?
    private var startFailure: String?
    private(set) var droppedFrames = 0

    var failure: String? {
        startFailure ?? writers.values.compactMap(\.error).first
    }

    init(setup: RecordingSetup, formats: [CameraPosition: VideoFormat], layout: LayoutState) throws {
        self.setup = setup
        var writers: [CameraPosition: VideoWriter] = [:]
        for (camera, format) in formats {
            let url = setup.directory.appendingPathComponent("\(setup.name)_\(camera.rawValue).mov")
            writers[camera] = try VideoWriter(url: url, format: format, audio: setup.audio)
        }
        self.writers = writers
        log = LayoutEventLog(frameRate: setup.frameRate, initial: layout)
    }

    var isStarted: Bool {
        startTime != nil
    }

    func append(_ frame: CameraFrame) {
        if startTime == nil {
            guard frame.camera == setup.driver else { return }
            for writer in writers.values {
                do {
                    try writer.start(at: frame.time)
                } catch {
                    startFailure = String(describing: error)
                }
            }
            startTime = frame.time
        }
        guard let writer = writers[frame.camera] else { return }
        if !writer.append(frame.buffer, at: frame.time) {
            droppedFrames += 1
        }
    }

    func append(_ audio: AudioSample) {
        for writer in writers.values {
            writer.append(audio: audio.buffer)
        }
    }

    func record(_ layout: LayoutState, at time: CMTime) {
        guard let startTime else {
            log = LayoutEventLog(frameRate: setup.frameRate, initial: layout)
            return
        }
        log.record(layout, at: (time - startTime).seconds)
    }

    func finish(queue: DispatchQueue, completion: @escaping @Sendable (RecordingResult) -> Void) {
        let group = DispatchGroup()
        let box = ResultBox()
        let ordered = CameraPosition.allCases.compactMap { camera in writers[camera].map { (camera, $0) } }
        for (index, entry) in ordered.enumerated() {
            group.enter()
            entry.1.finish { result in
                box.set(result, index: index)
                group.leave()
            }
        }
        let setup = setup
        let events = log.events
        let dropped = droppedFrames
        let counts = ordered.map(\.1.frameCount)
        var errors = ordered.compactMap(\.1.error)
        // Both files carry the same sound; the export takes it from the first.
        let sound = ordered.first?.1.soundSummary
        let names = ordered.map { "\(setup.name)_\($0.0.rawValue).mov" }
        // One camera shown twice has one file for both pictures.
        let hasBoth = names.count == 2 || (names.count == 1 && setup.second == .same)
        group.notify(queue: queue) {
            errors += box.allErrors
            var sidecarURL: URL?
            if hasBoth, let back = names.first, let front = names.last {
                let sidecar = Sidecar(
                    canvas: setup.canvas,
                    dynamicRange: setup.range,
                    frameRate: setup.frameRate,
                    mirrorFront: setup.mirrorFront,
                    mirrorBack: setup.mirrorBack ? true : nil,
                    secondSource: setup.second,
                    files: SidecarFiles(back: back, front: front),
                    layoutEvents: events
                )
                let url = setup.directory.appendingPathComponent("\(setup.name).json")
                do {
                    try sidecar.encoded().write(to: url, options: .atomic)
                    sidecarURL = url
                } catch {
                    errors.append("sidecar: \(error.localizedDescription)")
                }
            }
            completion(RecordingResult(
                name: setup.name,
                directory: setup.directory,
                videos: box.sortedVideos,
                sidecar: sidecarURL,
                errors: errors,
                droppedFrames: dropped,
                frameCounts: counts,
                sound: sound
            ))
        }
    }
}

final class CompositedRecorder: Recorder, @unchecked Sendable {
    let setup: RecordingSetup
    private let writer: VideoWriter
    private let pool: PixelBufferPool
    private(set) var droppedFrames = 0
    private var inFlight = 0
    private let maxInFlight = 3
    private var startFailure: String?
    private var isFinishing = false
    private var isFinished = false
    private var pendingFinish: (() -> Void)?

    var failure: String? {
        startFailure ?? writer.error
    }

    init(setup: RecordingSetup) throws {
        self.setup = setup
        let format = VideoFormat(
            width: setup.canvas.width,
            height: setup.canvas.height,
            range: setup.range,
            frameRate: setup.frameRate,
            quality: setup.quality
        )
        let url = setup.directory.appendingPathComponent("\(setup.name).mov")
        writer = try VideoWriter(url: url, format: format, audio: setup.audio)
        guard let pool = PixelBufferPool(canvas: setup.canvas, range: setup.range) else {
            throw VideoWriterError.failed("no pixel buffer pool")
        }
        self.pool = pool
    }

    var isStarted: Bool {
        writer.isStarted
    }

    func append(_: CameraFrame) {}

    func append(_ audio: AudioSample) {
        writer.append(audio: audio.buffer)
    }

    func record(_: LayoutState, at _: CMTime) {}

    /// A buffer to render the frame for `time` into, or nil when the encoder is behind and the frame is dropped.
    func outputBuffer(at time: CMTime) -> CVPixelBuffer? {
        if !writer.isStarted {
            do {
                try writer.start(at: time)
            } catch {
                startFailure = String(describing: error)
                return nil
            }
        }
        guard writer.isReady, inFlight < maxInFlight, let buffer = pool.next() else {
            droppedFrames += 1
            return nil
        }
        inFlight += 1
        return buffer
    }

    func commit(_ buffer: CVPixelBuffer, at time: CMTime) {
        inFlight -= 1
        if !isFinished, !writer.append(buffer, at: time) {
            droppedFrames += 1
        }
        finishIfDrained()
    }

    /// Gives back a buffer from `outputBuffer` whose frame could not be rendered.
    func discard() {
        inFlight -= 1
        droppedFrames += 1
        finishIfDrained()
    }

    private func finishIfDrained() {
        if inFlight <= 0 {
            runPendingFinish()
        }
    }

    /// Waits for the frames still on the GPU, then finishes the file; a frame that never comes back cannot hang it.
    func finish(queue: DispatchQueue, completion: @escaping @Sendable (RecordingResult) -> Void) {
        guard !isFinishing else { return }
        isFinishing = true
        pendingFinish = { self.complete(queue: queue, completion: completion) }
        if inFlight <= 0 {
            runPendingFinish()
        } else {
            queue.asyncAfter(deadline: .now() + 0.5) { self.runPendingFinish() }
        }
    }

    private func runPendingFinish() {
        guard let run = pendingFinish else { return }
        pendingFinish = nil
        run()
    }

    private func complete(queue: DispatchQueue, completion: @escaping @Sendable (RecordingResult) -> Void) {
        isFinished = true
        let setup = setup
        let dropped = droppedFrames
        let count = writer.frameCount
        let writerError = writer.error
        let sound = writer.soundSummary
        writer.finish { result in
            queue.async {
                var errors = [writerError].compactMap(\.self)
                var videos: [URL] = []
                switch result {
                case let .success(url): videos = [url]
                case let .failure(error): errors.append(String(describing: error))
                }
                completion(RecordingResult(
                    name: setup.name,
                    directory: setup.directory,
                    videos: videos,
                    sidecar: nil,
                    errors: errors,
                    droppedFrames: dropped,
                    frameCounts: [count],
                    sound: sound
                ))
            }
        }
    }
}
