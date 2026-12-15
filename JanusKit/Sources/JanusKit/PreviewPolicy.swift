/// While nothing records, the camera runs a lighter format than the one a recording uses.
public enum PreviewPolicy {
    public static let maxResolution = VideoResolution.hd1080
    public static let maxFrameRate = 30

    /// The same picture at no more than 1080p and 30 frames per second.
    public static func rung(for target: Rung) -> Rung {
        Rung(min(target.resolution, maxResolution), min(target.frameRate, maxFrameRate))
    }

    /// A target at or below the cap is previewed in its own format: nothing switches.
    public static func needsSwitch(for target: Rung) -> Bool {
        rung(for: target) != target
    }
}
