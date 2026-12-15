import Foundation

public enum RecordingKind: String, Codable, Sendable {
    case video
    case photo
}

public enum RecordingName {
    public static func base(kind: RecordingKind, number: Int) -> String {
        let prefix = kind == .video ? "REC" : "IMG"
        let digits = String(number)
        return prefix + "_" + String(repeating: "0", count: max(0, 4 - digits.count)) + digits
    }

    public static func number(from name: String) -> Int? {
        let parts = name.split(separator: "_")
        guard parts.count >= 2, parts[0] == "REC" || parts[0] == "IMG" else { return nil }
        return Int(parts[1].prefix { $0.isNumber })
    }

    public static func next(existing: [String]) -> Int {
        (existing.compactMap(number(from:)).max() ?? 0) + 1
    }
}

public enum StoragePolicy {
    public static let stopBelowBytes: Int64 = 300_000_000
    public static let startSeconds = 30.0

    public static let maxBitrate = 120_000_000

    public static func bitrate(
        canvas: Canvas,
        frameRate: Int,
        range: DynamicRange,
        quality: VideoQuality = .standard
    ) -> Int {
        let pixels = Double(canvas.width * canvas.height)
        let base = pixels * Double(frameRate) * quality.bitsPerPixel
        return min(Int(base * (range == .hlg ? 1.25 : 1)), maxBitrate)
    }

    public static func requiredToStart(bitrates: [Int]) -> Int64 {
        let bytesPerSecond = Double(bitrates.reduce(0, +)) / 8
        return stopBelowBytes + Int64(bytesPerSecond * startSeconds)
    }

    public static func canStart(freeBytes: Int64, bitrates: [Int]) -> Bool {
        freeBytes >= requiredToStart(bitrates: bitrates)
    }

    public static func mustStop(freeBytes: Int64) -> Bool {
        freeBytes < stopBelowBytes
    }
}
