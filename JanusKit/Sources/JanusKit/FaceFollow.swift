import Foundation

/// The rules of a small picture that follows the face in it. Faces and places are in the upright, unmirrored picture
/// of a camera, 0 to 1 from the top left: where the crop of a pane lives, so mirroring changes nothing here.
public enum FaceFollow {
    /// Room to move also where the picture would show the whole image of its camera.
    public static let minZoom = 1.15
    /// Where the eyes of the face end up, from the top of the picture.
    public static let eyeHeight = 0.42
    /// Where the eyes sit in a detected face, from its top.
    static let eyesInFace = 0.4
    static let timeConstant = 0.35
    /// The way back to the section chosen by hand is slower.
    static let returnTimeConstant = 1.2
    /// In widths of the camera's picture per second.
    static let maxSpeed = 0.5
    /// The same for the change from that section to the face, in full changes per second.
    static let maxEngageSpeed = 2.0
    /// Movements below this part of the size of the face move nothing.
    static let deadZone = 0.2
    /// A face that is gone keeps its place this long.
    static let hold = 2.0
    /// The followed face has to be gone this long before another one takes its place.
    static let lostAfter = 1.0
    /// Another face takes over when its area is this much larger.
    static let clearlyLarger = 1.5
    /// A face not looked at for longer than this is not expected any further from where it was.
    static let reachTime = 0.4

    /// Seconds between two searches for faces while the cameras run; nil stops them.
    public static func detectionInterval(for level: ThermalLevel) -> Double? {
        switch level {
        case .nominal, .fair: 0.2
        case .serious: 1
        case .critical, .shutdown: nil
        }
    }

    /// Whether two upright pictures of a camera have the same shape. A face found in one is only known to be at the
    /// same place in the other then: a photo can show more than the video does.
    public static func isSameShape(_ first: Canvas, _ second: Canvas) -> Bool {
        abs(first.aspect / second.aspect - 1) < 0.01
    }

    /// What is left of a distance after `duration`: at full speed while it is far, then closing in exponentially.
    static func remaining(_ distance: Double, after duration: Double, speed: Double, timeConstant: Double) -> Double {
        var distance = distance
        var duration = duration
        let knee = speed * timeConstant
        if distance > knee {
            let cruise = (distance - knee) / speed
            guard duration > cruise else { return distance - speed * duration }
            duration -= cruise
            distance = knee
        }
        return distance * exp(-duration / timeConstant)
    }
}

/// Where a picture that follows a face looks.
public struct FaceAim: Hashable, Sendable {
    /// Between the eyes.
    public var point: LayoutPoint
    /// 1 shows the face, 0 the section chosen by hand, in between it is on the way from one to the other.
    public var weight: Double

    public init(point: LayoutPoint, weight: Double = 1) {
        self.point = point
        self.weight = weight
    }
}

/// Chooses which of the faces to follow and stays with it.
public struct FaceSelector: Sendable {
    private var face: LayoutRect?
    /// The other faces of the last search.
    private var others: [LayoutRect] = []
    private var seen = 0.0

    public init() {}

    /// The face to follow now, nil while the followed one is gone.
    public mutating func select(_ faces: [LayoutRect], at time: Double) -> LayoutRect? {
        let largest = faces.max { $0.area < $1.area }
        if let current = face {
            // A face that moves gets further from where it was the longer it was not looked at.
            let reach = max(current.width, current.height)
                + FaceFollow.maxSpeed * min(time - seen, FaceFollow.reachTime)
            // With a face fewer than before, one more than twice as near to where another one was is that other one.
            let isShort = faces.count <= others.count
            let same = faces
                .filter { candidate in
                    let moved = candidate.distance(to: current)
                    return moved <= reach && !(isShort && others.contains { 2 * candidate.distance(to: $0) < moved })
                }
                .min { $0.distance(to: current) < $1.distance(to: current) }
            if let same {
                if let largest, largest.area > same.area * FaceFollow.clearlyLarger {
                    return follow(largest, of: faces, at: time)
                }
                return follow(same, of: faces, at: time)
            }
            if time - seen < FaceFollow.lostAfter {
                if isShort {
                    others = faces
                }
                return nil
            }
        }
        return follow(largest, of: faces, at: time)
    }

    private mutating func follow(_ next: LayoutRect?, of faces: [LayoutRect], at time: Double) -> LayoutRect? {
        face = next
        others = faces.filter { $0 != next }
        seen = time
        return next
    }
}

/// The chosen face at one moment, rounded so that a recording replays exactly what the camera followed. Stored as
/// `[time]` without a face and `[time, x, y, width, height]` with one.
public struct FaceSample: Codable, Hashable, Sendable {
    public let time: Double
    public let face: LayoutRect?

    public init(time: Double, face: LayoutRect?) {
        func rounded(_ value: Double) -> Double {
            (value * 1000).rounded() / 1000
        }
        self.time = rounded(time)
        self.face = face.map {
            LayoutRect(x: rounded($0.x), y: rounded($0.y), width: rounded($0.width), height: rounded($0.height))
        }
    }

    public init(from decoder: Decoder) throws {
        var container = try decoder.unkeyedContainer()
        let time = try container.decode(Double.self)
        var face: LayoutRect?
        if !container.isAtEnd {
            face = try LayoutRect(
                x: container.decode(Double.self),
                y: container.decode(Double.self),
                width: container.decode(Double.self),
                height: container.decode(Double.self)
            )
        }
        self.init(time: time, face: face)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.unkeyedContainer()
        try container.encode(time)
        if let face {
            for value in [face.x, face.y, face.width, face.height] {
                try container.encode(value)
            }
        }
    }
}

/// Moves the aim of a picture after its face, calmly. Only the samples change it: where it is at a time follows from
/// them alone, however often it is asked.
public struct FaceMotion: Sendable {
    private(set) var time = 0.0
    private var point = LayoutPoint.center
    private var target = LayoutPoint.center
    private var weight = 0.0
    private var zone = LayoutPoint(x: 0, y: 0)
    private var isMoving = false
    private var seen: Double?
    private var isFresh = true
    /// A recording that has its face from the start shows it from the start; live the picture goes to it.
    private let startsOnFace: Bool

    public init(startsOnFace: Bool = false) {
        self.startsOnFace = startsOnFace
    }

    /// Samples come in the order of their times.
    public mutating func add(_ sample: FaceSample) {
        if let aim = aim(at: sample.time) {
            point = aim.point
            weight = aim.weight
        }
        time = sample.time
        if abs(target.x - point.x) <= zone.x / 4, abs(target.y - point.y) <= zone.y / 4 {
            isMoving = false
        }
        let isThere = startsOnFace && isFresh
        isFresh = false
        guard let face = sample.face else { return }
        let eyes = LayoutPoint(x: face.x + face.width / 2, y: face.y + face.height * FaceFollow.eyesInFace)
        zone = LayoutPoint(x: face.width * FaceFollow.deadZone, y: face.height * FaceFollow.deadZone)
        if isThere {
            weight = 1
        }
        if isThere || weight < 0.01 {
            // Nothing of an old place shows: the picture goes from the section chosen by hand straight to the face.
            point = eyes
            isMoving = false
        } else if abs(eyes.x - point.x) > zone.x || abs(eyes.y - point.y) > zone.y {
            isMoving = true
        }
        target = eyes
        seen = sample.time
    }

    /// Nil before the first face.
    public func aim(at time: Double) -> FaceAim? {
        guard let seen else { return nil }
        let elapsed = max(0, time - self.time)
        return FaceAim(point: point(after: elapsed), weight: weight(after: elapsed, seen: seen))
    }

    private func point(after duration: Double) -> LayoutPoint {
        let x = target.x - point.x
        let y = target.y - point.y
        let distance = (x * x + y * y).squareRoot()
        guard isMoving, distance > 0 else { return point }
        let left = FaceFollow.remaining(
            distance,
            after: duration,
            speed: FaceFollow.maxSpeed,
            timeConstant: FaceFollow.timeConstant
        ) / distance
        return LayoutPoint(x: target.x - x * left, y: target.y - y * left)
    }

    /// Towards the face while it is there and for a while after, then back.
    private func weight(after duration: Double, seen: Double) -> Double {
        let rising = max(0, min(duration, seen + FaceFollow.hold - time))
        let risen = 1 - FaceFollow.remaining(
            1 - weight,
            after: rising,
            speed: FaceFollow.maxEngageSpeed,
            timeConstant: FaceFollow.timeConstant
        )
        let falling = duration - rising
        return falling > 0 ? risen * exp(-falling / FaceFollow.returnTimeConstant) : risen
    }
}

/// The face of one camera over a recording, a few samples per second: what playback and the export follow.
public struct FaceTrack: Codable, Hashable, Sendable {
    public let samples: [FaceSample]

    public init(samples: [FaceSample]) {
        self.samples = samples.sorted { $0.time < $1.time }
    }

    public init(from decoder: Decoder) throws {
        try self.init(samples: decoder.singleValueContainer().decode([FaceSample].self))
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(samples)
    }

    public var hasFaces: Bool {
        samples.contains { $0.face != nil }
    }

    /// Whether faces were looked for all through the stretch, without a longer pause than `maxGap`.
    public func covers(_ stretch: ClosedRange<Double>, maxGap: Double = 2.5) -> Bool {
        var last = stretch.lowerBound
        for sample in samples[samples.partitionIndex { $0.time >= stretch.lowerBound - maxGap }...] {
            guard sample.time - last <= maxGap else { return false }
            last = max(last, sample.time)
            if last >= stretch.upperBound - maxGap {
                return true
            }
        }
        return false
    }

    /// This track with `other` where it has nothing: what the camera followed stays, and only a pause longer than
    /// `maxGap`, also before its first sample, is filled from `other`. After its last sample a somewhat shorter one
    /// counts: `other` ends a little before the recording does.
    public func filled(with other: FaceTrack, maxGap: Double = 2.5) -> FaceTrack {
        guard !samples.isEmpty else { return other }
        guard let start = other.samples.first?.time, let end = other.samples.last?.time else { return self }
        let added = other.samples.filter { sample in
            let next = samples.partitionIndex { $0.time >= sample.time }
            if next < samples.count, samples[next].time == sample.time {
                return false
            }
            let before = next > 0 ? samples[next - 1].time : min(start, 0)
            guard next < samples.count else { return end - before > maxGap - 0.5 }
            return samples[next].time - before > maxGap
        }
        return FaceTrack(samples: samples + added)
    }

    public var path: FacePath {
        FacePath(self)
    }
}

/// The motion after every sample of a track, so that any time can be looked up.
public struct FacePath: Sendable {
    let hasFaces: Bool
    private var states: [FaceMotion] = []
    private let startsOnFace: Bool

    init(_ track: FaceTrack) {
        hasFaces = track.hasFaces
        startsOnFace = track.samples.first.map { $0.time <= 0.5 && $0.face != nil } ?? false
        var motion = FaceMotion(startsOnFace: startsOnFace)
        states.reserveCapacity(track.samples.count)
        for sample in track.samples {
            motion.add(sample)
            states.append(motion)
        }
    }

    public func aim(at time: Double) -> FaceAim? {
        let next = states.partitionIndex { $0.time > time }
        if next > 0 {
            return states[next - 1].aim(at: time)
        }
        return startsOnFace ? states.first.flatMap { $0.aim(at: $0.time) } : nil
    }
}

/// The faces of both cameras as stored in the sidecar; one camera shown twice has its track in `back`.
public struct FaceTracks: Codable, Hashable, Sendable {
    public var back: FaceTrack?
    public var front: FaceTrack?

    public init(back: FaceTrack? = nil, front: FaceTrack? = nil) {
        self.back = back
        self.front = front
    }

    /// The samples of a recording on the clock of its cameras, from its start on; nil without any.
    public init?(_ samples: [CameraPosition: [FaceSample]], since start: Double) {
        guard samples.values.contains(where: { !$0.isEmpty }) else { return nil }
        for (camera, taken) in samples where !taken.isEmpty {
            self[camera] = FaceTrack(samples: taken.map { FaceSample(time: $0.time - start, face: $0.face) })
        }
    }

    public subscript(camera: CameraPosition) -> FaceTrack? {
        get { camera == .back ? back : front }
        set {
            if camera == .back {
                back = newValue
            } else {
                front = newValue
            }
        }
    }
}

public extension Sidecar {
    /// One camera shown twice is one file and one track.
    func faceCamera(_ camera: CameraPosition) -> CameraPosition {
        files.isOneFile ? .back : camera
    }

    /// The cameras whose faces `timeline` follows somewhere the track does not cover: their files are to be looked
    /// through.
    func missingFaces(in timeline: LayoutTimeline, duration: Double) -> [CameraPosition] {
        var missing: [CameraPosition] = []
        for (index, event) in timeline.events.enumerated() {
            guard let pane = event.layout.followingPane, event.time <= duration else { continue }
            let camera = faceCamera(event.layout.panes[pane].camera)
            let next = index + 1 < timeline.events.count ? timeline.events[index + 1].time : duration
            let stretch = event.time ... max(event.time, min(next, duration))
            if !missing.contains(camera), !(faceTracks?[camera]?.covers(stretch) ?? false) {
                missing.append(camera)
            }
        }
        return missing
    }
}

/// The faces of a recording as its sidecar has them, ready to draw any of its frames.
public struct FacePaths: Sendable {
    private var paths: [CameraPosition: FacePath] = [:]
    private var isOneFile = false

    public init() {}

    public init(_ sidecar: Sidecar) {
        isOneFile = sidecar.files.isOneFile
        for camera in CameraPosition.allCases {
            paths[camera] = sidecar.faceTracks?[camera]?.path
        }
    }

    /// Whether there is a face to follow anywhere in the picture of `camera`.
    public func hasFaces(of camera: CameraPosition) -> Bool {
        paths[isOneFile ? .back : camera]?.hasFaces == true
    }

    /// The layout as it is drawn at `time`, with the section of a picture that follows a face. `sourceAspect` is the
    /// aspect of the upright picture of a camera.
    public func resolve(
        _ layout: LayoutState,
        at time: Double,
        canvasAspect: Double,
        sourceAspect: (CameraPosition) -> Double?
    ) -> LayoutState {
        guard let index = layout.followingPane, let aspect = sourceAspect(layout.panes[index].camera) else {
            return layout
        }
        let camera = isOneFile ? .back : layout.panes[index].camera
        return layout.following(paths[camera]?.aim(at: time), canvasAspect: canvasAspect, sourceAspect: aspect)
    }
}

public extension Pane {
    /// The pane while it follows a face: a little zoomed, the eyes a bit above its middle, and as far from the
    /// section chosen by hand to the face as `aim` says.
    func following(_ aim: FaceAim?, canvasAspect: Double, sourceAspect: Double) -> Pane {
        var pane = self
        pane.cropZoom = max(cropZoom, FaceFollow.minZoom)
        let own = pane.sourceRect(canvasAspect: canvasAspect, sourceAspect: sourceAspect)
        var center = own.center
        if let aim {
            let down = (0.5 - FaceFollow.eyeHeight) * own.height
            pane.cropCenter = LayoutPoint(x: aim.point.x, y: aim.point.y + down)
            let face = pane.sourceRect(canvasAspect: canvasAspect, sourceAspect: sourceAspect).center
            center.x += (face.x - center.x) * aim.weight
            center.y += (face.y - center.y) * aim.weight
        }
        pane.cropCenter = center
        return pane
    }
}

public extension LayoutState {
    /// The small picture while it follows a face.
    var followingPane: Int? {
        pipIndex.flatMap { panes[$0].followsFace == true ? $0 : nil }
    }

    var followsFace: Bool {
        followingPane != nil
    }

    /// Only the small picture follows a face; the flag stays with its place when the pictures swap.
    mutating func setFollowsFace(_ follows: Bool) {
        guard let index = pipIndex else { return }
        panes[index].followsFace = follows ? true : nil
    }

    /// The layout as it is drawn: the pane that follows a face has its section from `aim`, the face of its camera.
    func following(_ aim: FaceAim?, canvasAspect: Double, sourceAspect: Double) -> LayoutState {
        guard let index = followingPane else { return self }
        var layout = self
        layout.panes[index] = panes[index].following(aim, canvasAspect: canvasAspect, sourceAspect: sourceAspect)
        return layout
    }

    /// Before a section is chosen by hand: the pane stops following and keeps what `shown` has on the screen.
    mutating func takeSection(paneAt index: Int, from shown: LayoutState) {
        guard panes.indices.contains(index), shown.panes.indices.contains(index), panes[index].followsFace == true
        else { return }
        panes[index].cropZoom = shown.panes[index].cropZoom
        panes[index].cropCenter = shown.panes[index].cropCenter
        panes[index].followsFace = nil
    }
}

private extension Array {
    /// The index of the first element for which `isLater` holds, in an array where it then holds for all after it.
    func partitionIndex(where isLater: (Element) -> Bool) -> Int {
        var low = 0
        var high = count
        while low < high {
            let middle = (low + high) / 2
            if isLater(self[middle]) {
                high = middle
            } else {
                low = middle + 1
            }
        }
        return low
    }
}

private extension LayoutRect {
    var area: Double {
        width * height
    }

    func distance(to other: LayoutRect) -> Double {
        let x = center.x - other.center.x
        let y = center.y - other.center.y
        return (x * x + y * y).squareRoot()
    }
}
