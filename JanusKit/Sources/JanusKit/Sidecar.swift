import Foundation

public struct LayoutEvent: Codable, Hashable, Sendable {
    public var time: Double
    public var layout: LayoutState

    public init(time: Double, layout: LayoutState) {
        self.time = time
        self.layout = layout
    }
}

public struct SidecarFiles: Codable, Hashable, Sendable {
    public var back: String
    /// The same file as `back` when one camera is shown twice.
    public var front: String

    public var isOneFile: Bool {
        back == front
    }

    public init(back: String, front: String) {
        self.back = back
        self.front = front
    }
}

public struct Sidecar: Codable, Hashable, Sendable {
    public static let currentVersion = 1

    public var version: Int
    public var canvas: Canvas
    public var dynamicRange: DynamicRange
    public var frameRate: Int?
    public var mirrorFront: Bool
    /// Set when the front camera is shown twice: then the main picture is mirrored too.
    public var mirrorBack: Bool?
    public var secondSource: SecondSource?
    public var files: SidecarFiles
    public var layoutEvents: [LayoutEvent]
    /// The layouts as changed in the editor; the recorded ones stay in `layoutEvents`.
    public var editedEvents: [LayoutEvent]?
    /// `frontAndBack` when each file has the sound of its own direction: the back file the back-facing one, the front
    /// file the front-facing one. Otherwise, and in older recordings, the sound of the back file is the recording's.
    public var sound: SoundSource?
    /// What the editor was told to play of the two; nil follows the large picture.
    public var soundMix: SoundMix?
    /// Set when front and back were lost while recording: from here on, in seconds, both files hold the same sound.
    public var soundSharedFrom: Double?
    /// Where the faces were, for pictures that follow them: from the recording or found by the editor.
    public var faceTracks: FaceTracks?
    /// Where the recording was made, when the settings ask for it: an export writes it into its file.
    public var location: Position?
    /// The automatic cuts in `editedEvents`, to replace or to take away again.
    public var autoCut: AutoCutRecord?

    public init(
        canvas: Canvas,
        dynamicRange: DynamicRange,
        frameRate: Int?,
        mirrorFront: Bool = true,
        mirrorBack: Bool? = nil,
        secondSource: SecondSource? = nil,
        files: SidecarFiles,
        layoutEvents: [LayoutEvent],
        editedEvents: [LayoutEvent]? = nil,
        sound: SoundSource? = nil,
        soundMix: SoundMix? = nil,
        soundSharedFrom: Double? = nil,
        faceTracks: FaceTracks? = nil,
        location: Position? = nil,
        autoCut: AutoCutRecord? = nil
    ) {
        version = Sidecar.currentVersion
        self.canvas = canvas
        self.dynamicRange = dynamicRange
        self.frameRate = frameRate
        self.mirrorFront = mirrorFront
        self.mirrorBack = mirrorBack
        self.secondSource = secondSource
        self.files = files
        self.layoutEvents = layoutEvents
        self.editedEvents = editedEvents
        self.sound = sound
        self.soundMix = soundMix
        self.soundSharedFrom = soundSharedFrom
        self.faceTracks = faceTracks
        self.location = location
        self.autoCut = autoCut
    }

    /// True when front and back sound are kept apart, one in each file.
    public var hasSideSounds: Bool {
        sound == .frontAndBack && !files.isOneFile
    }

    /// The file with the sound that faces the same way as `side`, for a recording with side sounds.
    public func soundFile(of side: CameraPosition) -> String {
        side == .back ? files.back : files.front
    }

    enum CodingKeys: String, CodingKey {
        case version, canvas, dynamicRange, frameRate, mirrorFront, mirrorBack, secondSource, files, layoutEvents
        case editedEvents, sound, soundMix, soundSharedFrom, faceTracks, location, autoCut
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decode(Int.self, forKey: .version)
        guard version <= Sidecar.currentVersion else {
            throw DecodingError.dataCorruptedError(
                forKey: .version,
                in: container,
                debugDescription: "sidecar version \(version) is newer than this app"
            )
        }
        canvas = try container.decode(Canvas.self, forKey: .canvas)
        dynamicRange = try container.decode(DynamicRange.self, forKey: .dynamicRange)
        frameRate = try container.decodeIfPresent(Int.self, forKey: .frameRate)
        mirrorFront = try container.decodeIfPresent(Bool.self, forKey: .mirrorFront) ?? true
        mirrorBack = try container.decodeIfPresent(Bool.self, forKey: .mirrorBack)
        secondSource = try? container.decodeIfPresent(SecondSource.self, forKey: .secondSource)
        files = try container.decode(SidecarFiles.self, forKey: .files)
        layoutEvents = try container.decode([LayoutEvent].self, forKey: .layoutEvents)
        editedEvents = try? container.decodeIfPresent([LayoutEvent].self, forKey: .editedEvents)
        sound = try? container.decodeIfPresent(SoundSource.self, forKey: .sound)
        soundMix = try? container.decodeIfPresent(SoundMix.self, forKey: .soundMix)
        soundSharedFrom = try? container.decodeIfPresent(Double.self, forKey: .soundSharedFrom)
        faceTracks = try? container.decodeIfPresent(FaceTracks.self, forKey: .faceTracks)
        location = try? container.decodeIfPresent(Position.self, forKey: .location)
        autoCut = try? container.decodeIfPresent(AutoCutRecord.self, forKey: .autoCut)
    }

    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(self)
    }

    public static func decode(_ data: Data) throws -> Sidecar {
        try JSONDecoder().decode(Sidecar.self, from: data)
    }

    /// The layouts as recorded.
    public var recordedTimeline: LayoutTimeline {
        LayoutTimeline(events: layoutEvents, fallback: .preset(.pip, canvasAspect: canvas.aspect))
    }

    /// The layouts as last edited, or as recorded.
    public var timeline: LayoutTimeline {
        editedEvents.map { LayoutTimeline(events: $0, fallback: recordedTimeline.layout(at: 0)) } ?? recordedTimeline
    }
}

public struct LayoutEventLog: Sendable {
    public private(set) var events: [LayoutEvent] = []
    let frameDuration: Double

    public init(frameRate: Int, initial: LayoutState) {
        frameDuration = 1.0 / Double(max(frameRate, 1))
        events = [LayoutEvent(time: 0, layout: initial)]
    }

    public mutating func record(_ layout: LayoutState, at time: Double) {
        let time = max(time, 0)
        guard let last = events.last else {
            events = [LayoutEvent(time: time, layout: layout)]
            return
        }
        guard last.layout != layout else { return }
        if frameIndex(time) <= frameIndex(last.time) {
            if events.count > 1, events[events.count - 2].layout == layout {
                events.removeLast()
            } else {
                events[events.count - 1].layout = layout
            }
        } else {
            events.append(LayoutEvent(time: time, layout: layout))
        }
    }

    private func frameIndex(_ time: Double) -> Double {
        (time / frameDuration + 1e-6).rounded(.down)
    }
}
