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
    /// Where the sound lies in the file and how loud each side was, for the diagnostics.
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
    var sound = SoundSource.everything
    /// Stabilized pictures arrive after their sound.
    var picturesAreLate = false
    /// Where the recording starts, written into its files.
    var position: Position?
}

/// Both recorders are driven from the pipeline queue only.
protocol Recorder: AnyObject, Sendable {
    var setup: RecordingSetup { get }
    var isStarted: Bool { get }
    var droppedFrames: Int { get }
    /// Set once a writer cannot go on: the engine then ends the recording and keeps what exists.
    var failure: String? { get }
    /// Begins the files at `time` instead of with the first frame: what was captured before is left out.
    func start(at time: CMTime)
    func append(_ frame: CameraFrame)
    func append(_ audio: AudioSample)
    func record(_ layout: LayoutState, at time: CMTime)
    /// A face found while recording, on the clock of the frames.
    func record(_ face: FaceSample, of camera: CameraPosition)
    func finish(queue: DispatchQueue, completion: @escaping @Sendable (RecordingResult) -> Void)
}

extension Recorder {
    /// A composited recording has the face in its picture already.
    func record(_: FaceSample, of _: CameraPosition) {}
}

/// Offers the writers what they could not take until they do, before their files are closed; two seconds at most.
private func offerRest(
    on queue: DispatchQueue,
    until deadline: DispatchTime = .now() + 2,
    offer: @escaping @Sendable () -> Bool,
    then: @escaping @Sendable () -> Void
) {
    guard !offer(), DispatchTime.now() < deadline else {
        then()
        return
    }
    queue.asyncAfter(deadline: .now() + 0.01) {
        offerRest(on: queue, until: deadline, offer: offer, then: then)
    }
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
    private var faces: [CameraPosition: [FaceSample]] = [:]
    private var startTime: CMTime?
    private var startFailure: String?
    private(set) var droppedFrames = 0
    private var sides = SideSounds()
    /// Set once the files get their own side each; the sidecar says so.
    private var hasSideSounds = false
    /// From where on, in seconds, both files get the sound from all around.
    private var sharedFrom: Double?
    private var endTime = CMTime.zero

    var failure: String? {
        startFailure ?? writers.values.compactMap(\.error).first
    }

    init(setup: RecordingSetup, formats: [CameraPosition: VideoFormat], layout: LayoutState) throws {
        self.setup = setup
        var writers: [CameraPosition: VideoWriter] = [:]
        for (camera, format) in formats {
            let url = setup.directory.appendingPathComponent("\(setup.name)_\(camera.rawValue).mov")
            writers[camera] = try VideoWriter(url: url, format: format, audio: setup.audio, position: setup.position)
        }
        self.writers = writers
        log = LayoutEventLog(frameRate: setup.frameRate, initial: layout)
    }

    var isStarted: Bool {
        startTime != nil
    }

    func start(at time: CMTime) {
        guard startTime == nil else { return }
        for writer in writers.values {
            do {
                try writer.start(at: time)
            } catch {
                startFailure = String(describing: error)
            }
        }
        startTime = time
    }

    func append(_ frame: CameraFrame) {
        if startTime == nil {
            guard frame.camera == setup.driver else { return }
            start(at: frame.time)
        }
        guard let startTime, frame.time >= startTime else { return }
        if frame.camera == setup.driver {
            endTime = frame.time
        }
        guard let writer = writers[frame.camera] else { return }
        if !writer.append(frame.buffer, at: frame.time) {
            droppedFrames += 1
        }
    }

    func append(_ audio: AudioSample) {
        guard setup.sound == .frontAndBack else {
            for writer in writers.values {
                writer.append(audio: audio.buffer)
            }
            return
        }
        // Before the start the writers take nothing: a hole must not be filled from there.
        guard let startTime else { return }
        if let side = audio.side {
            // What still arrives from a side after the source fell back is not wanted.
            guard sharedFrom == nil else { return }
            hasSideSounds = true
            write(audio.buffer, to: side)
        } else {
            if sharedFrom == nil {
                sharedFrom = max((CMSampleBufferGetPresentationTimeStamp(audio.buffer) - startTime).seconds, 0)
            }
            for side in CameraPosition.allCases {
                write(audio.buffer, to: side)
            }
        }
    }

    private func write(_ sound: CMSampleBuffer, to side: CameraPosition) {
        guard let writer = writers[side] else { return }
        sides.add(sound, side: side) { writer.offer(audio: $0) }
    }

    private func writeRest() {
        for (side, writer) in writers {
            sides.flush(side) { writer.offer(audio: $0) }
        }
    }

    func record(_ layout: LayoutState, at time: CMTime) {
        // Pictures keep coming when sound may not: what waits for a writer is offered with each.
        writeRest()
        guard let startTime else {
            log = LayoutEventLog(frameRate: setup.frameRate, initial: layout)
            return
        }
        log.record(layout, at: (time - startTime).seconds)
    }

    func record(_ face: FaceSample, of camera: CameraPosition) {
        faces[camera, default: []].append(face)
    }

    func finish(queue: DispatchQueue, completion: @escaping @Sendable (RecordingResult) -> Void) {
        // No picture follows: a writer that holds the sound back for one takes the rest now.
        for writer in writers.values {
            writer.finishPictures()
        }
        offerRest(on: queue) {
            self.writeRest()
            return !self.sides.isWaiting || self.failure != nil
        } then: {
            self.complete(queue: queue, completion: completion)
        }
    }

    private func complete(queue: DispatchQueue, completion: @escaping @Sendable (RecordingResult) -> Void) {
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
        let faceTracks = startTime.flatMap { FaceTracks(faces, since: $0.seconds) }
        let dropped = droppedFrames
        let counts = ordered.map(\.1.frameCount)
        var errors = ordered.compactMap(\.1.error)
        sides.giveUp()
        sides.miss(until: endTime)
        let lostAt = hasSideSounds ? sharedFrom : nil
        // With one sound both files carry it; the export takes it from the first.
        let tracks = hasSideSounds ? ordered : Array(ordered.prefix(1))
        let summaries = tracks.compactMap(\.1.soundSummary) + [sides.summary].compactMap(\.self)
        let sound = summaries.isEmpty ? nil : summaries.joined(separator: ", ")
        let source: SoundSource? = hasSideSounds ? .frontAndBack : nil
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
                    layoutEvents: events,
                    sound: source,
                    soundSharedFrom: lostAt,
                    faceTracks: faceTracks,
                    location: setup.position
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
    /// What is on the GPU, and what is rendered and waits for the writer.
    private var line = PictureLine<(buffer: CVPixelBuffer, time: CMTime)>()
    private var startFailure: String?
    private var isFinishing = false
    private var isFinished = false
    private var pendingFinish: (() -> Void)?
    /// Front and back sound on their way into the one track; nil with the sound from all around.
    private var mixdown: SoundMixdown?
    /// The sound from all around has taken the place of front and back.
    private var isShared = false
    private var endTime = CMTime.zero
    private var levels = SoundLevels(back: 1, front: SoundLevels.lowered)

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
        writer = try VideoWriter(url: url, format: format, audio: setup.audio, position: setup.position)
        guard let pool = PixelBufferPool(canvas: setup.canvas, range: setup.range) else {
            throw VideoWriterError.failed("no pixel buffer pool")
        }
        self.pool = pool
    }

    var isStarted: Bool {
        writer.isStarted
    }

    /// Where the file begins, on the clock of the frames. Tests read it through the queue.
    var startTime: CMTime? {
        writer.startTime
    }

    func start(at time: CMTime) {
        guard !writer.isStarted else { return }
        do {
            try writer.start(at: time)
        } catch {
            startFailure = String(describing: error)
            return
        }
        if setup.sound == .frontAndBack {
            mixdown = SoundMixdown(curve: SoundCurve(levels), start: time)
            holdSound(after: time)
        }
    }

    /// A picture that is still to come may change the levels for sound that is here already.
    private func holdSound(after time: CMTime) {
        if setup.picturesAreLate {
            mixdown?.hold(after: time)
        }
    }

    func append(_: CameraFrame) {}

    func append(_ audio: AudioSample) {
        guard setup.sound == .frontAndBack else {
            writer.append(audio: audio.buffer)
            return
        }
        // Before the start there is nothing to mix into, as for the writer itself.
        guard mixdown != nil else { return }
        if let side = audio.side {
            guard !isShared else { return }
            mix(audio.buffer, side: side)
        } else {
            if !isShared {
                // What waits for its partner goes first. The mixer then fills the way to the sound from all around,
                // which the writer would otherwise close.
                mixdown?.takeOver()
                isShared = true
            }
            mix(audio.buffer, side: .back)
        }
    }

    private func mix(_ sound: CMSampleBuffer, side: CameraPosition) {
        if mixdown?.add(sound, side: side) == true {
            writeMix()
        } else if side == .back {
            writer.append(audio: sound)
        }
    }

    /// Offers what can be mixed now. What the writer cannot take, the mixer keeps.
    private func writeMix() {
        // A piece nobody can take yet is not worth mixing, unless the oldest has to go.
        guard mixdown?.isWaiting == true, mixdown?.isOverfull == true || writer.takesAudio() else { return }
        mixdown?.drain { writer.offer(audio: $0) }
    }

    private func writeRest() {
        // Nothing is mixed for a writer that cannot take it now.
        guard mixdown?.isWaiting == true, writer.takesAudio() else { return }
        mixdown?.finish { writer.offer(audio: $0) }
    }

    func record(_ layout: LayoutState, at time: CMTime) {
        levels = SoundLevels(.follow, layout: layout)
        mixdown?.change(to: levels, at: time)
        holdSound(after: time)
        // Pictures keep coming when sound may not: what waits for the writer is offered with each.
        writeMix()
    }

    /// A buffer to render the frame for `time` into, or nil when the encoder is behind and the frame is dropped.
    /// `together` for a frame that was released with others: all of those get one.
    func outputBuffer(at time: CMTime, together: Bool = false) -> CVPixelBuffer? {
        if !writer.isStarted {
            start(at: time)
        }
        guard let startTime = writer.startTime, time >= startTime else { return nil }
        writePictures()
        guard line.admit(together: together, isReady: writer.isReady) else {
            droppedFrames += 1
            return nil
        }
        guard let buffer = pool.next() else {
            line.cancel()
            droppedFrames += 1
            return nil
        }
        return buffer
    }

    func commit(_ buffer: CVPixelBuffer, at time: CMTime) {
        if isFinished {
            line.cancel()
        } else {
            endTime = time
            line.rendered((buffer: buffer, time: time))
            writePictures()
        }
        finishIfDrained()
    }

    /// Gives back a buffer from `outputBuffer` whose frame could not be rendered.
    func discard() {
        line.cancel()
        droppedFrames += 1
        finishIfDrained()
    }

    /// Offers the writer the pictures that are rendered. What it cannot take now waits.
    private func writePictures() {
        let writer = writer
        droppedFrames += line.write(isReady: { writer.isReady }, append: { writer.append($0.buffer, at: $0.time) })
    }

    private func finishIfDrained() {
        if !line.isRendering {
            runPendingFinish()
        }
    }

    /// Waits for the frames still on the GPU, then finishes the file; a frame that never comes back cannot hang it.
    func finish(queue: DispatchQueue, completion: @escaping @Sendable (RecordingResult) -> Void) {
        guard !isFinishing else { return }
        isFinishing = true
        pendingFinish = { self.complete(queue: queue, completion: completion) }
        if line.isRendering {
            queue.asyncAfter(deadline: .now() + 0.5) { self.runPendingFinish() }
        } else {
            runPendingFinish()
        }
    }

    private func runPendingFinish() {
        guard let run = pendingFinish else { return }
        pendingFinish = nil
        run()
    }

    private func complete(queue: DispatchQueue, completion: @escaping @Sendable (RecordingResult) -> Void) {
        offerRest(on: queue) {
            self.writePictures()
            return !self.line.isWaiting || self.writer.error != nil
        } then: {
            self.completeSound(queue: queue, completion: completion)
        }
    }

    private func completeSound(queue: DispatchQueue, completion: @escaping @Sendable (RecordingResult) -> Void) {
        isFinished = true
        droppedFrames += line.giveUp()
        // No picture follows: a writer that holds the sound back for one takes the rest now.
        writer.finishPictures()
        // What still waits for the other side or for the writer belongs in the file.
        offerRest(on: queue) {
            self.writeRest()
            return self.mixdown?.isWaiting != true || self.writer.error != nil
        } then: {
            self.close(queue: queue, completion: completion)
        }
    }

    private func close(queue: DispatchQueue, completion: @escaping @Sendable (RecordingResult) -> Void) {
        let setup = setup
        let dropped = droppedFrames
        let count = writer.frameCount
        let writerError = writer.error
        mixdown?.giveUp()
        mixdown?.miss(until: endTime)
        let summaries = [writer.soundSummary, mixdown?.summary].compactMap(\.self)
        let sound = summaries.isEmpty ? nil : summaries.joined(separator: ", ")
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
