@preconcurrency import AVFoundation
import JanusKit
import QuartzCore
import UIKit

/// Plays a recording kept as files in the editor. AVFoundation decodes both files in step and plays the sound; every
/// picture on the screen is drawn by the compositor of the recording and of the export, with the layout of its time.
@MainActor
final class EditorVideo {
    let view = PreviewView()
    let player = AVPlayer()
    /// The layout to draw at a time of the recording.
    var layoutAt: (Double) -> LayoutState
    /// A new picture is on the screen, or playback started or stopped.
    var onChange: (() -> Void)?

    private(set) var duration = 0.0
    /// The time of the picture on the screen.
    private(set) var time = 0.0
    private(set) var frameDuration = 1.0 / 30

    private let sidecar: Sidecar
    private let directory: URL
    private var compositor: Compositor?
    private var output: AVPlayerItemVideoOutput?
    private var frames: EditorFrames?
    private var shown: EditorFrame?
    private var tapConnected = false
    private var turns: [CameraPosition: Int] = [:]
    private var aspects: [CameraPosition: Double] = [:]
    private var link: CADisplayLink?
    private var needsDraw = false
    private var seekTarget: CMTime?
    private var isSeeking = false
    private var endObserver: (any NSObjectProtocol)?
    private var soundTracks: [CameraPosition: CMPersistentTrackID] = [:]
    private var soundCurve: SoundCurve?

    init(sidecar: Sidecar, directory: URL, layoutAt: @escaping (Double) -> LayoutState) {
        self.sidecar = sidecar
        self.directory = directory
        self.layoutAt = layoutAt
        view.configure(range: sidecar.dynamicRange)
        view.isUserInteractionEnabled = false
    }

    var isPlaying: Bool {
        player.rate != 0
    }

    /// Aspect of a camera's upright picture.
    func sourceAspect(for camera: CameraPosition) -> Double? {
        aspects[sidecar.files.isOneFile ? .back : camera]
    }

    func load() async throws {
        let composition = try await EditorComposition.make(sidecar: sidecar, directory: directory)
        turns = composition.turns
        aspects = composition.aspects
        duration = composition.duration
        frameDuration = composition.frameDuration
        frames = composition.frames
        let compositor = try Compositor()
        compositor.configure(canvas: sidecar.canvas, range: sidecar.dynamicRange)
        self.compositor = compositor

        let item = AVPlayerItem(asset: composition.asset)
        item.videoComposition = composition.videoComposition
        soundTracks = composition.soundTracks
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: PixelBuffers.pixelFormat(for: sidecar.dynamicRange),
        ])
        item.add(output)
        self.output = output
        player.actionAtItemEnd = .pause
        player.replaceCurrentItem(with: item)
        applySound()
        connectTap()
        endObserver = NotificationCenter.default.addObserver(
            forName: AVPlayerItem.didPlayToEndTimeNotification,
            object: item,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in self?.onChange?() }
        }
        seek(to: 0)
    }

    /// How loud front and back sound play over the time of the recording.
    func setSound(_ curve: SoundCurve) {
        guard curve != soundCurve else { return }
        soundCurve = curve
        applySound()
    }

    private func applySound() {
        guard let soundCurve, !soundTracks.isEmpty else { return }
        player.currentItem?.audioMix = EditorComposition.audioMix(soundCurve, tracks: soundTracks)
    }

    /// The compositor of the player exists once its item has a video composition; until it gets the store of
    /// frames, the frames it decodes are lost.
    private func connectTap() {
        guard !tapConnected, let tap = player.currentItem?.customVideoCompositor as? EditorFrameTap else { return }
        tap.frames = frames
        tapConnected = true
        if shown == nil {
            seek(to: time)
        }
    }

    func start() {
        guard link == nil else { return }
        let target = EditorDisplayLinkTarget(self)
        let link = CADisplayLink(target: target, selector: #selector(EditorDisplayLinkTarget.step))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    func stop() {
        link?.invalidate()
        link = nil
        player.pause()
    }

    func close() {
        stop()
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
        }
        endObserver = nil
        player.replaceCurrentItem(with: nil)
    }

    func play() {
        // The player's own time: the last picture can be older than the end.
        if player.currentTime().seconds >= duration - frameDuration {
            seek(to: 0)
        }
        player.play()
        onChange?()
    }

    func pause() {
        player.pause()
        onChange?()
    }

    /// Scrubbing asks for exact frames; while one seek runs only the last wish waits for it. The end is the last
    /// picture: past it there is none to show.
    func seek(to seconds: Double) {
        let last = duration - frameDuration / 2
        seekTarget = CMTime(seconds: max(0, min(seconds, last)), preferredTimescale: 600)
        if !isSeeking {
            performSeek()
        }
    }

    private func performSeek() {
        guard let target = seekTarget else { return }
        seekTarget = nil
        isSeeking = true
        player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.isSeeking = false
                self?.performSeek()
            }
        }
    }

    /// The layout changed: the picture on the screen is drawn again, also while the video stands still.
    func setNeedsDisplay() {
        needsDraw = true
    }

    fileprivate func step(at hostTime: CFTimeInterval) {
        connectTap()
        if let output, let frames {
            let itemTime = output.itemTime(forHostTime: hostTime)
            if output.hasNewPixelBuffer(forItemTime: itemTime) {
                var displayTime = CMTime.invalid
                _ = output.copyPixelBuffer(forItemTime: itemTime, itemTimeForDisplay: &displayTime)
                let seconds = displayTime.isNumeric ? displayTime.seconds : itemTime.seconds
                if let frame = frames.frame(at: seconds) {
                    shown = frame
                    time = frame.time
                    frames.discard(before: frame.time)
                    needsDraw = true
                    onChange?()
                }
            }
        }
        if needsDraw {
            draw()
        }
    }

    private func draw() {
        guard let shown, let compositor else { return }
        var request = RenderRequest(
            layout: layoutAt(shown.time),
            buffers: shown.buffers,
            sidecar: sidecar,
            turns: turns
        )
        request.preview = PreviewTarget(layer: view.metalLayer)
        // A frame the GPU has no room for yet is drawn on the next tick.
        needsDraw = !compositor.render(request)
    }
}

/// The display link holds its target: this one lets the editor go.
@MainActor
private final class EditorDisplayLinkTarget: NSObject {
    private weak var video: EditorVideo?

    init(_ video: EditorVideo) {
        self.video = video
    }

    @objc func step(_ link: CADisplayLink) {
        video?.step(at: link.targetTimestamp)
    }
}

/// Both files of a recording on one timeline, as the export lines them up, with the compositor that hands their
/// pictures to the editor.
struct EditorComposition: @unchecked Sendable {
    let asset: AVComposition
    let videoComposition: AVVideoComposition
    let frames: EditorFrames
    var turns: [CameraPosition: Int] = [:]
    /// The aspects of the upright pictures.
    var aspects: [CameraPosition: Double] = [:]
    /// Front and back sound; empty when a recording has one sound.
    var soundTracks: [CameraPosition: CMPersistentTrackID] = [:]
    /// Where the pictures end: the sound of the file can run a little longer.
    let duration: Double
    let frameDuration: Double

    static func make(sidecar: Sidecar, directory: URL) async throws -> EditorComposition {
        let oneFile = sidecar.files.isOneFile
        let backAsset = AVURLAsset(url: directory.appendingPathComponent(sidecar.files.back))
        let frontAsset = oneFile ? nil : AVURLAsset(url: directory.appendingPathComponent(sidecar.files.front))
        let composition = AVMutableComposition()
        var turns: [CameraPosition: Int] = [:]
        var aspects: [CameraPosition: Double] = [:]

        guard let backSource = try await backAsset.loadTracks(withMediaType: .video).first,
              let backTrack = try await insert(backSource, into: composition, type: .video)
        else {
            throw EditorError.noVideo
        }
        let back = try await describe(backSource)
        turns[.back] = back.turns
        aspects[.back] = back.aspect
        var frontTrack: AVMutableCompositionTrack?
        var soundTracks: [CameraPosition: CMPersistentTrackID] = [:]
        if let frontAsset {
            guard let frontSource = try await frontAsset.loadTracks(withMediaType: .video).first else {
                throw EditorError.noVideo
            }
            frontTrack = try await insert(frontSource, into: composition, type: .video)
            let front = try await describe(frontSource)
            turns[.front] = front.turns
            aspects[.front] = front.aspect
        } else {
            turns[.front] = turns[.back]
            aspects[.front] = aspects[.back]
        }
        // With one sound both files carry it: the back file's is played.
        let sources: [(CameraPosition, AVURLAsset?)] = [(.back, backAsset), (.front, frontAsset)]
        for (side, asset) in sources {
            guard let asset, side == .back || sidecar.hasSideSounds,
                  let audio = try await asset.loadTracks(withMediaType: .audio).first,
                  let track = try await insert(audio, into: composition, type: .audio)
            else { continue }
            if sidecar.hasSideSounds {
                soundTracks[side] = track.trackID
            }
        }
        let duration = try await backSource.load(.timeRange).end.seconds
        let frameRate = max(sidecar.frameRate ?? 30, 1)

        guard let asset = composition.copy() as? AVComposition else { throw EditorError.noVideo }
        var configuration = try await AVVideoComposition.Configuration(for: asset)
        configuration.customVideoCompositorClass = sidecar.dynamicRange == .hlg
            ? EditorFrameTapHLG.self
            : EditorFrameTap.self
        configuration.frameDuration = CMTime(value: 1, timescale: CMTimeScale(frameRate))
        configuration.renderSize = CGSize(width: sidecar.canvas.width, height: sidecar.canvas.height)
        configuration.sourceTrackIDForFrameTiming = backTrack.trackID
        switch sidecar.dynamicRange {
        case .sdr:
            configuration.colorPrimaries = AVVideoColorPrimaries_ITU_R_709_2
            configuration.colorTransferFunction = AVVideoTransferFunction_ITU_R_709_2
            configuration.colorYCbCrMatrix = AVVideoYCbCrMatrix_ITU_R_709_2
        case .hlg:
            configuration.colorPrimaries = AVVideoColorPrimaries_ITU_R_2020
            configuration.colorTransferFunction = AVVideoTransferFunction_ITU_R_2100_HLG
            configuration.colorYCbCrMatrix = AVVideoYCbCrMatrix_ITU_R_2020
        }
        return EditorComposition(
            asset: asset,
            videoComposition: AVVideoComposition(configuration: configuration),
            frames: EditorFrames(backTrack: backTrack.trackID, frontTrack: frontTrack?.trackID),
            turns: turns,
            aspects: aspects,
            soundTracks: soundTracks,
            duration: duration,
            frameDuration: 1 / Double(frameRate)
        )
    }

    /// The fades of the curve on the two sound tracks of the composition.
    static func audioMix(_ curve: SoundCurve, tracks: [CameraPosition: CMPersistentTrackID]) -> AVAudioMix {
        let rate = CMTimeScale(SoundBlock.sampleRate)
        let mix = AVMutableAudioMix()
        mix.inputParameters = tracks.map { side, track -> AVAudioMixInputParameters in
            let parameters = AVMutableAudioMixInputParameters()
            parameters.trackID = track
            parameters.setVolume(Float(curve.initial[side]), at: .zero)
            for ramp in curve.ramps(for: side) {
                let start = CMTime(seconds: ramp.start, preferredTimescale: rate)
                let end = CMTime(seconds: ramp.end, preferredTimescale: rate)
                guard end > start else { continue }
                parameters.setVolumeRamp(
                    fromStartVolume: Float(ramp.from),
                    toEndVolume: Float(ramp.to),
                    timeRange: CMTimeRange(start: start, end: end)
                )
            }
            return parameters
        }
        return mix
    }

    private static func insert(
        _ source: AVAssetTrack,
        into composition: AVMutableComposition,
        type: AVMediaType
    ) async throws -> AVMutableCompositionTrack? {
        let range = try await source.load(.timeRange)
        let track = composition.addMutableTrack(withMediaType: type, preferredTrackID: kCMPersistentTrackID_Invalid)
        // Each part keeps its place in time: the files line up as in the export.
        try track?.insertTimeRange(range, of: source, at: range.start)
        return track
    }

    /// The quarter turns of a raw file and the aspect of its upright picture.
    private static func describe(_ track: AVAssetTrack) async throws -> (turns: Int, aspect: Double?) {
        let quarterTurns = try await Recompositor.turns(from: track.load(.preferredTransform))
        let size = try await track.load(.naturalSize)
        guard size.width > 0, size.height > 0 else { return (quarterTurns, nil) }
        let aspect = Double(size.width / size.height)
        return (quarterTurns, quarterTurns % 2 == 0 ? aspect : 1 / aspect)
    }
}
