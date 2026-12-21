@preconcurrency import AVFoundation
import CoreImage
import JanusKit

/// Looks through a recorded picture for the face a small picture follows: for a recording that has no faces stored,
/// because it was made without following or followed only in part.
enum FaceAnalysis {
    /// Searches per second of video.
    private static let rate = 4.0
    private static let longSide = 640

    static func video(
        _ url: URL,
        detector: FaceDetecting,
        progress: @escaping @Sendable (Double) -> Void = { _ in }
    ) async throws -> FaceTrack {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw RecompositorError.missingTrack
        }
        let end = try await track.load(.timeRange).end.seconds
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: longSide, height: longSide)
        // A picture close by is as good as the exact one and much cheaper to decode.
        let tolerance = CMTime(seconds: 0.5 / rate, preferredTimescale: 600)
        generator.requestedTimeToleranceBefore = tolerance
        generator.requestedTimeToleranceAfter = tolerance
        let times = stride(from: 0, to: max(end, 0.01), by: 1 / rate).map {
            CMTime(seconds: $0, preferredTimescale: 600)
        }
        var found: [(time: Double, faces: [LayoutRect])] = []
        var done = 0
        for await picture in generator.images(for: times) {
            try Task.checkCancellation()
            done += 1
            if let image = try? picture.image {
                let faces = try detector.faces(in: CIImage(cgImage: image))
                found.append((picture.requestedTime.seconds, faces))
            }
            progress(Double(done) / Double(times.count))
        }
        try Task.checkCancellation()
        guard !found.isEmpty else { throw RecompositorError.cannotRead("no pictures") }
        var selector = FaceSelector()
        return FaceTrack(samples: found.sorted { $0.time < $1.time }.map {
            FaceSample(time: $0.time, face: selector.select($0.faces, at: $0.time))
        })
    }

    /// A photo is one sample.
    static func still(_ image: CIImage, detector: FaceDetecting) throws -> FaceTrack {
        var selector = FaceSelector()
        return try FaceTrack(samples: [FaceSample(time: 0, face: selector.select(detector.faces(in: image), at: 0))])
    }
}
