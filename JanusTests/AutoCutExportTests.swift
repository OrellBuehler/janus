@preconcurrency import AVFoundation
@testable import Janus
import JanusKit
import XCTest

final class AutoCutExportTests: XCTestCase {
    private let canvas = Canvas(width: 360, height: 640)
    private let queue = DispatchQueue(label: "auto-cut-tests")

    /// Two files whose sides take turns of two seconds, the back one first. The one who has the turn talks for 1.6 s,
    /// and the other microphone hears a third of it.
    private func record(frames: Int, soundFrom: Int = 0) async throws -> RecordingResult {
        try XCTSkipUnless(Encoders.hevc(), "no HEVC encoder on this simulator")
        let setup = try RecordingSetup(
            name: "REC_0001",
            directory: temporaryDirectory(),
            canvas: canvas,
            range: .sdr,
            frameRate: 30,
            audio: true,
            mirrorFront: true,
            driver: .back,
            sound: .frontAndBack
        )
        let format = VideoFormat(
            width: 320,
            height: 180,
            range: .sdr,
            frameRate: 30,
            transform: CGAffineTransform(rotationAngle: .pi / 2)
        )
        let layout = LayoutState.preset(.pip, canvasAspect: canvas.aspect)
        let recorder = try TwoFileRecorder(setup: setup, formats: [.back: format, .front: format], layout: layout)
        let back = try TestBuffers.solid(width: 320, height: 180, range: .sdr, color: .backColor)
        let front = try TestBuffers.solid(width: 320, height: 180, range: .sdr, color: .frontColor)
        for frame in 0 ..< frames {
            let time = CMTime(value: CMTimeValue(1000 + frame * 20), timescale: 600)
            recorder.append(CameraFrame(camera: .front, buffer: front, time: time))
            recorder.append(CameraFrame(camera: .back, buffer: back, time: time))
            if frame >= soundFrom {
                let start = SoundBlock.position(at: time.seconds)
                let talking: CameraPosition = (frame / 60) % 2 == 0 ? .back : .front
                for side in CameraPosition.allCases {
                    let gain: Float = frame % 60 >= 48 ? 0.003 : side == talking ? 1 : 0.3
                    let samples = SyntheticSound.tone(of: side, start ..< start + 1600).map { $0 * gain }
                    let buffer = try XCTUnwrap(SoundBuffers.make(SoundBlock(start: start, samples: samples)))
                    recorder.append(AudioSample(buffer: buffer, side: side))
                }
            }
            recorder.record(layout, at: time)
            // Slower than real time: the simulator's two software encoders need it to keep every frame.
            usleep(100_000)
        }
        let queue = queue
        let finished = Finished()
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            recorder.finish(queue: queue) { result in
                finished.result = result
                continuation.resume()
            }
        }
        return try XCTUnwrap(finished.result)
    }

    private func picture(of url: URL, at seconds: Double) async throws -> CVPixelBuffer {
        let asset = AVURLAsset(url: url)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        let track = try XCTUnwrap(tracks.first)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: PixelBuffers.pixelFormat(for: .sdr),
        ])
        reader.timeRange = CMTimeRange(
            start: CMTime(seconds: seconds, preferredTimescale: 600),
            duration: CMTime(value: 1, timescale: 2)
        )
        reader.add(output)
        XCTAssertTrue(reader.startReading())
        var picture: CVPixelBuffer?
        while picture == nil, let sample = output.copyNextSampleBuffer() {
            picture = CMSampleBufferGetImageBuffer(sample)
        }
        return try XCTUnwrap(picture, "no picture at \(seconds) s")
    }

    func testTakingTurnsCutsToWhoeverSpeaksAndIsExported() async throws {
        let result = try await record(frames: 180)
        XCTAssertEqual(result.errors, [])
        let url = try XCTUnwrap(result.sidecar)
        let directory = url.deletingLastPathComponent()
        let sidecar = try Sidecar.decode(Data(contentsOf: url))
        XCTAssertNil(sidecar.autoCutBlocker(isVideo: true, timeline: sidecar.timeline))

        let analysis = try await SoundAnalysis.analyze(sidecar: sidecar, directory: directory, pace: .lively)
        XCTAssertEqual(analysis.cuts.map(\.large), [.back, .front, .back], analysis.summary)
        for (cut, time) in zip(analysis.cuts, [0, 1.8, 3.8]) {
            XCTAssertEqual(cut.time, time, accuracy: 0.2, analysis.summary)
        }

        let edited = sidecar.timeline.cut(analysis.cuts, pace: .lively, replacing: nil).timeline
        let exported = try await Recompositor.export(
            sidecarURL: url,
            choice: .timeline(edited),
            output: directory.appendingPathComponent("cut.mov")
        )
        let small = LayoutState.preset(.pip, canvasAspect: canvas.aspect).panes[1].frame.center
        for (time, large) in [(0.8, RGB.backColor), (2.8, .frontColor), (4.8, .backColor)] {
            let buffer = try await picture(of: exported, at: time)
            try assertColor(TestBuffers.color(in: buffer, x: 0.25, y: 0.25), large, accuracy: 0.08)
            try assertColor(
                TestBuffers.color(in: buffer, x: small.x, y: small.y),
                large == .backColor ? .frontColor : .backColor,
                accuracy: 0.08
            )
        }
        // The sound that follows the large picture follows the cuts: whoever talks is heard in full.
        let sound = try await TestSound.read(exported)
        XCTAssertEqual(try TestSound.amplitude(of: .back, in: sound, from: 0.3, to: 1.4), 0.3, accuracy: 0.03)
        XCTAssertLessThan(try TestSound.amplitude(of: .front, in: sound, from: 0.3, to: 1.4), 0.04)
        XCTAssertEqual(try TestSound.amplitude(of: .front, in: sound, from: 2.4, to: 3.4), 0.3, accuracy: 0.03)
        XCTAssertLessThan(try TestSound.amplitude(of: .back, in: sound, from: 2.4, to: 3.4), 0.04)

        // From where front and back were lost both files hold the same sound: nothing after that is compared.
        var lost = sidecar
        lost.soundSharedFrom = 3.9
        let until = try await SoundAnalysis.analyze(sidecar: lost, directory: directory, pace: .lively)
        XCTAssertEqual(until.cuts.map(\.large), [.back, .front], until.summary)
        XCTAssertFalse(until.lostSides)
        lost.soundSharedFrom = 1
        let early = try await SoundAnalysis.analyze(sidecar: lost, directory: directory, pace: .lively)
        XCTAssertEqual(early.cuts, [], early.summary)
        XCTAssertTrue(early.lostSides)
    }

    func testSoundThatStartsLateOrEndsEarlyHasNoLevelThere() async throws {
        let result = try await record(frames: 45, soundFrom: 15)
        XCTAssertEqual(result.errors, [])
        let levels = try await SoundAnalysis.levels(of: XCTUnwrap(result.videos.first), until: 2)
        XCTAssertEqual(levels.count, 40)
        XCTAssertTrue(levels.prefix(8).allSatisfy { $0.isNaN || $0 < -60 }, "\(levels)")
        XCTAssertTrue(levels[12 ..< 22].allSatisfy { $0 > -30 }, "\(levels)")
        XCTAssertFalse(levels.suffix(8).contains { !$0.isNaN }, "\(levels)")
    }

    func testTheAnalysisStopsWhenItIsCancelledWhileItReads() async throws {
        let result = try await record(frames: 45)
        let url = try XCTUnwrap(result.sidecar)
        let sidecar = try Sidecar.decode(Data(contentsOf: url))
        let reading = Reading()
        let analysis = Task {
            try await SoundAnalysis.analyze(
                sidecar: sidecar,
                directory: url.deletingLastPathComponent(),
                pace: .normal
            ) { progress in
                reading.reports.append(progress)
                withUnsafeCurrentTask { $0?.cancel() }
            }
        }
        do {
            _ = try await analysis.value
            XCTFail("a cancelled analysis gives no result")
        } catch {
            XCTAssertTrue(error is CancellationError, "\(error)")
        }
        XCTAssertEqual(reading.reports.count, 1, "read on after it was cancelled: \(reading.reports)")
        XCTAssertLessThan(try XCTUnwrap(reading.reports.first), 0.5, "not cancelled while the first file was read")
    }
}

private final class Finished: @unchecked Sendable {
    var result: RecordingResult?
}

private final class Reading: @unchecked Sendable {
    var reports: [Double] = []
}
