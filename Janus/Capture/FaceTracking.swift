import CoreImage
import CoreMedia
import ImageIO
import JanusKit
import QuartzCore
import Vision

/// Finds the faces in an upright picture: rectangles from 0 to 1 with the origin at the top left. Takes as long as
/// the search takes, so never on the main thread or the pipeline queue.
protocol FaceDetecting: Sendable {
    func faces(in image: CIImage) throws -> [LayoutRect]
}

struct VisionFaceDetector: FaceDetecting {
    private static let context = CIContext(options: [.cacheIntermediates: false])
    /// Faces large enough to follow are still found at this size.
    private static let longSide: CGFloat = 640

    func faces(in image: CIImage) throws -> [LayoutRect] {
        let scale = min(1, Self.longSide / max(image.extent.width, image.extent.height))
        let small = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        guard let picture = Self.context.createCGImage(small, from: small.extent.integral) else { return [] }
        let request = VNDetectFaceRectanglesRequest()
        try VNImageRequestHandler(cgImage: picture, options: [:]).perform([request])
        return (request.results ?? []).map { face in
            let box = face.boundingBox
            return LayoutRect(x: box.minX, y: 1 - box.maxY, width: box.width, height: box.height)
        }
    }
}

/// The test patterns have no face: this one stands still a bit left of and above the middle.
struct SyntheticFaceDetector: FaceDetecting {
    static let face = LayoutRect(x: 0.15, y: 0.15, width: 0.3, height: 0.17)

    func faces(in _: CIImage) throws -> [LayoutRect] {
        [Self.face]
    }
}

extension CGImagePropertyOrientation {
    /// Shows a camera buffer, which stays in sensor orientation, turned by `quarterTurns` upright.
    init(quarterTurns: Int) {
        switch quarterTurns {
        case 1: self = .right
        case 2: self = .down
        case 3: self = .left
        default: self = .up
        }
    }
}

/// Looks for the face in the camera a small picture follows, a few times a second, and keeps where that picture
/// should look. Confined to the pipeline queue; only the search itself runs on a queue of its own, one at a time.
final class FaceTracking: @unchecked Sendable {
    private struct Camera {
        /// The faces are places in the upright picture: after a turn of the phone they mean something else.
        var turns: Int
        var selector = FaceSelector()
        var motion = FaceMotion()
    }

    /// The samples a recording gets from before its start, so that it begins where the preview was.
    private static let historyLength = 4.0

    var onSample: ((FaceSample, CameraPosition) -> Void)?

    private let detector: FaceDetecting
    private let queue: DispatchQueue
    private let search = DispatchQueue(
        label: "ch.orellbuehler.janus.faces",
        qos: .utility,
        autoreleaseFrequency: .workItem
    )
    private var cameras: [CameraPosition: Camera] = [:]
    private var history: [CameraPosition: [FaceSample]] = [:]
    /// The time of the newest frame: a result counts from then on, so a replay of the samples moves as the live
    /// picture did.
    private var now = 0.0
    private var lastSearch = -Double.infinity
    private var isSearching = false
    private var generation = 0
    private var searches = 0
    private var searchTime = 0.0
    private var skipped = 0
    private var failed = 0

    init(detector: FaceDetecting, queue: DispatchQueue) {
        self.detector = detector
        self.queue = queue
    }

    /// Called with every frame drawn; searches it when the last search is long enough ago. `camera` names the
    /// pictures the faces belong to: one camera shown twice is one.
    func look(at frame: CameraFrame, as camera: CameraPosition, turns: Int, time: Double, thermal: ThermalLevel) {
        now = time
        if cameras[camera]?.turns != turns {
            cameras[camera] = Camera(turns: turns)
            history[camera] = nil
        }
        // A little early is on time: frames do not arrive exactly on the beat.
        guard let interval = FaceFollow.detectionInterval(for: thermal), time - lastSearch > interval - 0.01
        else { return }
        lastSearch = time
        guard !isSearching else {
            skipped += 1
            return
        }
        isSearching = true
        let generation = generation
        let detector = detector
        search.async {
            let began = CACurrentMediaTime()
            let image = CIImage(cvPixelBuffer: frame.buffer)
                .oriented(CGImagePropertyOrientation(quarterTurns: turns))
            let result = Result { try detector.faces(in: image) }
            let took = CACurrentMediaTime() - began
            self.queue.async {
                self.found(result, camera: camera, turns: turns, generation: generation, took: took)
            }
        }
    }

    func aim(of camera: CameraPosition, at time: Double) -> FaceAim? {
        cameras[camera]?.motion.aim(at: time)
    }

    var recent: [CameraPosition: [FaceSample]] {
        history.mapValues { samples in samples.filter { $0.time >= now - Self.historyLength } }
    }

    func reset() {
        generation += 1
        cameras = [:]
        history = [:]
        lastSearch = -Double.infinity
    }

    /// What the searches since the last report cost, for the diagnostics; nil without any.
    func report() -> String? {
        defer {
            searches = 0
            searchTime = 0
            skipped = 0
            failed = 0
        }
        guard searches > 0 || skipped > 0 else { return nil }
        let average = searches > 0 ? searchTime / Double(searches) * 1000 : 0
        return "\(searches) searches, \(String(format: "%.0f", average)) ms on average, "
            + "\(skipped) skipped while busy, \(failed) failed"
    }

    private func found(
        _ result: Result<[LayoutRect], Error>,
        camera: CameraPosition,
        turns: Int,
        generation: Int,
        took: Double
    ) {
        isSearching = false
        guard generation == self.generation, var state = cameras[camera], state.turns == turns else { return }
        searches += 1
        searchTime += took
        switch result {
        case let .failure(error):
            failed += 1
            if failed == 1 {
                Diagnostics.shared.log("faces", "search failed: \(error)")
            }
        case let .success(faces):
            let sample = FaceSample(time: now, face: state.selector.select(faces, at: now))
            state.motion.add(sample)
            cameras[camera] = state
            history[camera, default: []].append(sample)
            history[camera]?.removeAll { $0.time < now - Self.historyLength }
            onSample?(sample, camera)
        }
    }
}
