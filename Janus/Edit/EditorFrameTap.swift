@preconcurrency import AVFoundation
import CoreVideo
import JanusKit

/// The pictures of both files at one moment of a recording, as the player decoded them.
struct EditorFrame: @unchecked Sendable {
    let time: Double
    let back: CVPixelBuffer
    let front: CVPixelBuffer?

    var buffers: [CameraPosition: CVPixelBuffer] {
        var buffers: [CameraPosition: CVPixelBuffer] = [.back: back]
        buffers[.front] = front
        return buffers
    }
}

/// Frames the player decoded, kept until the screen shows them: filled on the player's queue, read on the main one.
final class EditorFrames: @unchecked Sendable {
    let backTrack: CMPersistentTrackID
    /// Nil when one camera is shown twice: the one file serves both pictures.
    let frontTrack: CMPersistentTrackID?
    private let lock = NSLock()
    private var frames: [EditorFrame] = []
    private var lastFront: CVPixelBuffer?
    /// Each frame holds two decoded pictures: only the few the player decodes ahead of the screen.
    private static let capacity = 6

    init(backTrack: CMPersistentTrackID, frontTrack: CMPersistentTrackID?) {
        self.backTrack = backTrack
        self.frontTrack = frontTrack
    }

    /// A missing front picture is the last one before it, as in the export.
    func store(time: Double, back: CVPixelBuffer, front: CVPixelBuffer?) {
        lock.withLock {
            if let front {
                lastFront = front
            }
            let partner: CVPixelBuffer? = frontTrack == nil ? back : (front ?? lastFront)
            frames.removeAll { abs($0.time - time) < 1e-6 }
            frames.append(EditorFrame(time: time, back: back, front: partner))
            if frames.count > Self.capacity {
                frames.removeFirst(frames.count - Self.capacity)
            }
        }
    }

    func frame(at time: Double) -> EditorFrame? {
        lock.withLock {
            frames.min { abs($0.time - time) < abs($1.time - time) }
        }
    }

    /// The screen has gone past these.
    func discard(before time: Double) {
        lock.withLock {
            frames.removeAll { $0.time < time - 1e-6 }
        }
    }
}

enum EditorError: Error {
    case noVideo
    case noFrame
}

/// The player's compositor in the editor. It composes nothing: it hands the pictures of both files to
/// `EditorFrames` and gives the player one of them unchanged, which nobody sees. The editor draws the pictures with
/// the compositor of the recording and of the export.
class EditorFrameTap: NSObject, AVVideoCompositing, @unchecked Sendable {
    var sourcePixelBufferAttributes: [String: any Sendable]?
    var requiredPixelBufferAttributesForRenderContext: [String: any Sendable]
    private let lock = NSLock()
    private var sink: EditorFrames?

    init(range: DynamicRange) {
        let attributes: [String: any Sendable] = [
            kCVPixelBufferPixelFormatTypeKey as String: [PixelBuffers.pixelFormat(for: range)],
            kCVPixelBufferMetalCompatibilityKey as String: true,
        ]
        sourcePixelBufferAttributes = attributes
        requiredPixelBufferAttributesForRenderContext = attributes
        super.init()
    }

    /// AVFoundation makes the compositor itself.
    override convenience init() {
        self.init(range: .sdr)
    }

    var frames: EditorFrames? {
        get { lock.withLock { sink } }
        set { lock.withLock { sink = newValue } }
    }

    var supportsHDRSourceFrames: Bool {
        true
    }

    var supportsWideColorSourceFrames: Bool {
        true
    }

    func renderContextChanged(_: AVVideoCompositionRenderContext) {}

    func startRequest(_ request: AVAsynchronousVideoCompositionRequest) {
        let tracks = request.sourceTrackIDs.map(\.int32Value)
        // Where neither file has a picture (one starts or ends a little earlier), the player still needs a frame:
        // a failed request would stop playback.
        let source = tracks.lazy.compactMap { request.sourceFrame(byTrackID: $0) }.first
        guard let shown = source ?? request.renderContext.newPixelBuffer() else {
            request.finish(with: EditorError.noFrame)
            return
        }
        if let frames, let back = request.sourceFrame(byTrackID: frames.backTrack) {
            let front = frames.frontTrack.flatMap { request.sourceFrame(byTrackID: $0) }
            frames.store(time: request.compositionTime.seconds, back: back, front: front)
        }
        request.finish(withComposedVideoFrame: shown)
    }
}

/// The same for recordings in HLG: the source pictures stay 10 bit.
final class EditorFrameTapHLG: EditorFrameTap, @unchecked Sendable {
    /// Matches the convenience initializer of the superclass, which it cannot call: no override.
    convenience init() {
        self.init(range: .hlg)
    }
}
