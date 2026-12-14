public struct ColorCoding: Hashable, Sendable {
    public var kr: Double
    public var kb: Double
    public var lumaOffset: Double
    public var lumaScale: Double
    public var chromaOffset: Double
    public var chromaScale: Double

    public var kg: Double {
        1 - kr - kb
    }

    public init(range: DynamicRange) {
        switch range {
        case .sdr:
            kr = 0.2126
            kb = 0.0722
            lumaOffset = 16.0 / 255.0
            lumaScale = 219.0 / 255.0
            chromaOffset = 128.0 / 255.0
            chromaScale = 224.0 / 255.0
        case .hlg:
            kr = 0.2627
            kb = 0.0593
            let unit = 64.0 / 65535.0
            lumaOffset = 64.0 * unit
            lumaScale = 876.0 * unit
            chromaOffset = 512.0 * unit
            chromaScale = 896.0 * unit
        }
    }

    public func encode(red: Double, green: Double, blue: Double) -> (luma: Double, cb: Double, cr: Double) {
        let y = kr * red + kg * green + kb * blue
        let cb = (blue - y) / (2 * (1 - kb))
        let cr = (red - y) / (2 * (1 - kr))
        return (lumaOffset + y * lumaScale, chromaOffset + cb * chromaScale, chromaOffset + cr * chromaScale)
    }

    public func decode(luma: Double, cb: Double, cr: Double) -> (red: Double, green: Double, blue: Double) {
        let y = (luma - lumaOffset) / lumaScale
        let pb = (cb - chromaOffset) / chromaScale
        let pr = (cr - chromaOffset) / chromaScale
        let red = y + 2 * (1 - kr) * pr
        let blue = y + 2 * (1 - kb) * pb
        let green = (y - kr * red - kb * blue) / kg
        return (red, green, blue)
    }
}
