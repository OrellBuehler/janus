import Foundation
@testable import JanusKit

let portraitAspect = 9.0 / 16.0
let landscapeAspect = 16.0 / 9.0

func isClose(_ lhs: Double, _ rhs: Double, tolerance: Double = 1e-9) -> Bool {
    abs(lhs - rhs) <= tolerance
}

func makeFormat(
    _ index: Int,
    _ resolution: VideoResolution,
    fps: ClosedRange<Double> = 1 ... 60,
    depth: PixelDepth = .eight,
    hlg: Bool = false,
    multiCam: Bool = true,
    fov: Double = 0
) -> FormatDescriptor {
    FormatDescriptor(
        index: index,
        width: resolution.width,
        height: resolution.height,
        minFrameRate: fps.lowerBound,
        maxFrameRate: fps.upperBound,
        depth: depth,
        supportsHLG: hlg,
        isMultiCamSupported: multiCam,
        fieldOfView: fov
    )
}

func makeFormats(
    _ resolutions: [VideoResolution],
    startIndex: Int = 0,
    fps: ClosedRange<Double> = 1 ... 60,
    depth: PixelDepth = .eight,
    hlg: Bool = false
) -> [FormatDescriptor] {
    resolutions.enumerated().map { offset, resolution in
        makeFormat(startIndex + offset, resolution, fps: fps, depth: depth, hlg: hlg)
    }
}

func makeTable(_ mode: CaptureMode = .dual, hlg: [Rung] = [], sdr: [Rung] = []) -> CapabilityTable {
    var entries: [CapabilityEntry] = []
    for range in DynamicRange.allCases {
        let supported = range == .hlg ? hlg : sdr
        for rung in Rung.ladder {
            entries.append(CapabilityEntry(mode: mode, range: range, rung: rung, supported: supported.contains(rung)))
        }
    }
    return CapabilityTable(entries: entries)
}

struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return value ^ (value >> 31)
    }
}
