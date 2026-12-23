import Foundation

/// A lens on the back; the front camera counts as `wide`.
public enum Lens: String, Codable, CaseIterable, Sendable {
    case ultraWide
    case wide
    case telephoto
}

public extension SecondSource {
    /// The back lens behind the second picture, if it is one.
    var lens: Lens? {
        switch self {
        case .ultraWide: .ultraWide
        case .telephoto: .telephoto
        case .front, .same: nil
        }
    }
}

/// One lens the camera of a picture can run.
public struct LensOption: Hashable, Sendable {
    public var lens: Lens
    /// What it shows at a device zoom of 1, relative to the wide lens: 0.5, 1, 5.
    public var factor: Double
    /// The device zoom factors it takes.
    public var zoom: ClosedRange<Double>

    public init(lens: Lens, factor: Double = 1, zoom: ClosedRange<Double>) {
        self.lens = lens
        self.factor = factor
        self.zoom = zoom
    }
}

/// The camera a zoom belongs to. It keeps its zoom through swaps and while other cameras come and go.
public enum ZoomedCamera: Hashable, Sendable {
    case back
    case front
    case second(Lens)

    public init(slot: CameraPosition, second: SecondSource) {
        if slot == .back {
            self = .back
        } else if let lens = second.lens {
            self = .second(lens)
        } else {
            self = .front
        }
    }
}

/// A virtual camera behind a picture: the lenses it changes between by its zoom alone.
public struct VirtualZoom: Hashable, Sendable {
    public var lenses: [Lens]
    /// What it shows at a device zoom of 1, relative to the wide lens.
    public var factor: Double
    /// The device zoom factors it takes.
    public var zoom: ClosedRange<Double>

    public init(lenses: [Lens], factor: Double, zoom: ClosedRange<Double>) {
        self.lenses = lenses
        self.factor = factor
        self.zoom = zoom
    }
}

/// What the zoom of one picture can do with the cameras that run.
public struct ZoomInfo: Hashable, Sendable {
    public var camera: ZoomedCamera
    /// Widest first. Only the main back camera has more than one.
    public var lenses: [LensOption]
    public var running: Lens
    public var isFront: Bool
    /// One camera shows both pictures: its zoom would change both, so the large picture is cropped instead.
    public var isShownTwice: Bool
    /// Set while a virtual camera runs in place of the lens `running`.
    public var virtual: VirtualZoom?

    public init(
        camera: ZoomedCamera,
        lenses: [LensOption],
        running: Lens = .wide,
        isFront: Bool = false,
        isShownTwice: Bool = false,
        virtual: VirtualZoom? = nil
    ) {
        self.camera = camera
        self.lenses = lenses
        self.running = running
        self.isFront = isFront
        self.isShownTwice = isShownTwice
        self.virtual = virtual
    }

    /// The lenses the camera that runs reaches by its zoom alone.
    public var covered: [Lens] {
        virtual?.lenses ?? [running]
    }
}

public struct ZoomItem: Hashable, Sendable {
    public enum State: Hashable, Sendable {
        case active
        case available
        /// It needs another lens than the one that runs, and that cannot change now.
        case unavailable
    }

    public var factor: Double
    public var state: State

    public init(factor: Double, state: State = .available) {
        self.factor = factor
        self.state = state
    }
}

public struct Zoom: Hashable, Sendable {
    /// The lens the factor belongs to.
    public var lens: Lens
    /// Whether another camera has to run for it.
    public var switches: Bool
    /// The device zoom factor of the camera that runs then.
    public var deviceFactor: Double
    /// The factor as shown, relative to the wide lens; the crop of the large picture when one camera is shown twice.
    public var factor: Double
    public var items: [ZoomItem]
}

public enum ZoomPolicy {
    /// The most a picture is enlarged, as shown; a longer lens goes to at least twice of its own.
    public static let maxFactor = 10.0
    /// The front camera zooms by enlarging its picture alone.
    public static let maxFrontFactor = 4.0

    /// What each lens of a virtual device shows relative to its wide one, from the zoom factors at which the device
    /// switches from one lens to the next. `lenses` are the virtual device's, widest first.
    public static func lensFactors(of lenses: [Lens], switchOvers: [Double]) -> [Lens: Double] {
        guard switchOvers.count == lenses.count - 1, let wide = lenses.firstIndex(of: .wide) else {
            return [.wide: 1]
        }
        let starts = [1] + switchOvers
        guard starts[wide] > 0 else { return [.wide: 1] }
        return Dictionary(zip(lenses, starts.map { $0 / starts[wide] })) { first, _ in first }
    }

    /// The zoom for a wanted factor; nil asks for the camera's own 1x. Without `maySwitch` it stays with the camera
    /// that runs.
    public static func zoom(_ wanted: Double?, info: ZoomInfo, maySwitch: Bool) -> Zoom {
        guard let main = info.lenses.first(where: { $0.lens == .wide }) ?? info.lenses.first else {
            return Zoom(lens: info.running, switches: false, deviceFactor: 1, factor: 1, items: [])
        }
        let running = info.lenses.first { $0.lens == info.running } ?? main
        // What runs: the lens, or the virtual camera with all of its own.
        let own = info.virtual.map { LensOption(lens: running.lens, factor: $0.factor, zoom: $0.zoom) } ?? running
        let covered = info.covered
        let ceiling = ceiling(for: info)
        func reach(_ option: LensOption) -> ClosedRange<Double> {
            let lowest = option.factor * option.zoom.lowerBound
            return lowest ... max(lowest, min(option.factor * option.zoom.upperBound, ceiling))
        }
        let usable = maySwitch ? info.lenses + [own] : [own]
        let lowest = usable.map { reach($0).lowerBound }.min() ?? main.factor
        let highest = usable.map { reach($0).upperBound }.max() ?? main.factor
        let factor = (wanted ?? main.factor).clamped(lowest, highest)
        // What the pill reads decides: a factor that shows as 5 belongs to a lens of 5.
        let shown = (factor * 10).rounded() / 10
        let home = maySwitch ? info.lenses.last { reach($0).lowerBound <= shown + 1e-9 } ?? running : running
        let switches = maySwitch && !covered.contains(home.lens)
        let target = switches ? home : own
        let deviceFactor = info.isShownTwice
            ? 1
            : (factor / target.factor).clamped(target.zoom.lowerBound, target.zoom.upperBound)

        var factors = info.lenses.map(\.factor)
        let double = 2 * main.factor
        if !factors.contains(where: { isSame($0, double) }),
           info.lenses.contains(where: { reach($0).contains(double) })
        {
            factors.append(double)
        }
        var items = factors.sorted().map { value in
            let home = info.lenses.first { isSame($0.factor, value) } ?? main
            let reachable = maySwitch || covered.contains(home.lens)
            return ZoomItem(factor: value, state: reachable ? .available : .unavailable)
        }
        let active = items.lastIndex { $0.state == .available && $0.factor <= shown + 1e-9 }
            ?? items.firstIndex { $0.state == .available }
        if let active {
            items[active].state = .active
        }
        return Zoom(lens: home.lens, switches: switches, deviceFactor: deviceFactor, factor: factor, items: items)
    }

    private static func ceiling(for info: ZoomInfo) -> Double {
        if info.isShownTwice {
            return LayoutLimits.maxCropZoom
        }
        if info.isFront {
            return maxFrontFactor
        }
        return max(maxFactor, 2 * (info.lenses.map(\.factor).max() ?? 1))
    }

    private static func isSame(_ lhs: Double, _ rhs: Double) -> Bool {
        abs(lhs - rhs) < 0.05
    }
}

/// The zoom each camera was set to, for as long as the app runs.
public struct ZoomControl: Hashable, Sendable {
    public private(set) var factors: [ZoomedCamera: Double] = [:]

    public init() {}

    public func zoom(for info: ZoomInfo, maySwitch: Bool) -> Zoom {
        ZoomPolicy.zoom(factors[info.camera], info: info, maySwitch: maySwitch)
    }

    /// Sets the wanted factor as far as the camera goes, and says what that means.
    @discardableResult
    public mutating func set(_ factor: Double, info: ZoomInfo, maySwitch: Bool) -> Zoom {
        let zoom = ZoomPolicy.zoom(factor, info: info, maySwitch: maySwitch)
        factors[info.camera] = zoom.factor
        return zoom
    }
}

/// How the zoom crosses from one back camera to another: the old one goes as far towards the wanted factor as it can,
/// the new one starts there, or as close as it can, and goes on. Factors as shown.
public struct ZoomHandover: Hashable, Sendable {
    /// Where the old camera goes while it still delivers.
    public var leave: Double
    /// Where the new one starts, so that its first picture shows what the last one did.
    public var arrive: Double

    public init(from current: Double, to wanted: Double, old: ClosedRange<Double>, new: ClosedRange<Double>) {
        leave = wanted.clamped(min(old.lowerBound, current), max(old.upperBound, current))
        arrive = leave.clamped(new.lowerBound, new.upperBound)
    }
}

public enum ZoomRamp {
    /// The powers of two a second, as a camera takes it, to get from one zoom to another in `duration`; nil where
    /// there is nothing to do.
    public static func rate(from: Double, to: Double, over duration: Double) -> Double? {
        let steps = abs(log2(to / from))
        guard steps > 0.01, duration > 0 else { return nil }
        return steps / duration
    }
}

public enum ZoomText {
    /// At most one decimal: "0.5", "1", "1.4".
    public static func number(_ factor: Double, separator: String = ".") -> String {
        let tenths = Int((factor * 10).rounded())
        guard tenths % 10 != 0 else { return String(tenths / 10) }
        return "\(tenths / 10)\(separator)\(tenths % 10)"
    }

    /// As the pill writes it, ".5" without the zero.
    public static func short(_ factor: Double, separator: String = ".") -> String {
        let text = number(factor, separator: separator)
        return text.hasPrefix("0") && text.count > 1 ? String(text.dropFirst()) : text
    }
}
