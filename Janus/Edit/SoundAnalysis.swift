@preconcurrency import AVFoundation
import JanusKit
import QuartzCore

/// Reads how loud front and back sound of a recording are over time and finds where the large picture should change.
/// Only one level per window is kept in memory, whatever the length of the recording.
enum SoundAnalysis {
    static func analyze(
        sidecar: Sidecar,
        directory: URL,
        pace: CutPace,
        progress: @escaping @Sendable (Double) -> Void = { _ in }
    ) async throws -> SpeakerAnalysis {
        let began = CACurrentMediaTime()
        let back = AVURLAsset(url: directory.appendingPathComponent(sidecar.soundFile(of: .back)))
        guard let video = try await back.loadTracks(withMediaType: .video).first else {
            throw RecompositorError.missingTrack
        }
        let duration = try await video.load(.timeRange).end.seconds
        // From `soundSharedFrom` on both files hold the same sound: nothing to compare.
        let compared = min(duration, sidecar.soundSharedFrom ?? duration)
        let sides = CameraPosition.allCases
        var read: [CameraPosition: [Double]] = [:]
        for (index, side) in sides.enumerated() {
            let url = directory.appendingPathComponent(sidecar.soundFile(of: side))
            read[side] = try await levels(of: url, until: compared) {
                progress((Double(index) + $0) / Double(sides.count))
            }
        }
        try Task.checkCancellation()
        var analysis = SpeakerDetector.analyze(
            front: read[.front] ?? [],
            back: read[.back] ?? [],
            duration: duration,
            pace: pace
        )
        analysis.lostSides = sidecar.lostSideSoundsEarly(duration: duration)
        analysis.sidesEnd = sidecar.sideSoundsEnd(duration: duration)
        let took = String(format: "%.1f s in %.1f s", compared, CACurrentMediaTime() - began)
        Diagnostics.shared.log("cuts", "\(pace.rawValue), read \(took): \(analysis.summary)")
        return analysis
    }

    /// The levels of the sound of a file from its start: NaN where the track has none, because it starts late or
    /// ends early.
    static func levels(
        of url: URL,
        until: Double,
        progress: @Sendable (Double) -> Void = { _ in }
    ) async throws -> [Double] {
        try Task.checkCancellation()
        var meter = LoudnessMeter(duration: until)
        let asset = AVURLAsset(url: url)
        guard until > 0, let track = try await asset.loadTracks(withMediaType: .audio).first else {
            return meter.levels
        }
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ])
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw RecompositorError.cannotRead("audio output") }
        reader.add(output)
        reader.timeRange = CMTimeRange(start: .zero, duration: CMTime(seconds: until, preferredTimescale: 48000))
        guard reader.startReading() else {
            throw RecompositorError.cannotRead(reader.error?.localizedDescription ?? "start")
        }
        defer { reader.cancelReading() }
        var reported = 0
        while let sample = output.copyNextSampleBuffer() {
            try Task.checkCancellation()
            guard let content = SoundBuffers.read(sample) else { continue }
            meter.add(content.samples, at: content.position)
            let percent = Int(Double(content.position) / (until * SoundBlock.sampleRate) * 100)
            if percent > reported {
                reported = min(percent, 100)
                progress(Double(reported) / 100)
            }
        }
        try Task.checkCancellation()
        if reader.status == .failed {
            throw RecompositorError.cannotRead(reader.error?.localizedDescription ?? "read failed")
        }
        progress(1)
        return meter.levels
    }
}
