/// The layout of uncompressed sound, as a capture or reader buffer describes it.
public struct PCMFormat: Hashable, Sendable {
    public enum Sample: String, Sendable {
        case float32
        case int16
        case int32

        var size: Int {
            self == .int16 ? 2 : 4
        }
    }

    public var sample: Sample
    public var channels: Int
    public var isInterleaved: Bool
    public var sampleRate: Double

    public init(sample: Sample, channels: Int, isInterleaved: Bool, sampleRate: Double) {
        self.sample = sample
        self.channels = channels
        self.isInterleaved = isInterleaved
        self.sampleRate = sampleRate
    }

    public var label: String {
        let order = isInterleaved ? "interleaved" : "planar"
        return "\(sample.rawValue) \(channels) ch \(order) \(Int(sampleRate)) Hz"
    }
}

public enum PCMSamples {
    /// The channels of a block as one. Interleaved sound comes in one buffer, planar sound in one per channel.
    public static func mono(_ buffers: [UnsafeRawBufferPointer], format: PCMFormat) -> [Float] {
        let channels = max(format.channels, 1)
        let size = format.sample.size
        let stride = format.isInterleaved ? channels : 1
        let planes = format.isInterleaved ? Array(buffers.prefix(1)) : Array(buffers.prefix(channels))
        guard let frames = planes.map({ $0.count / (size * stride) }).min(), frames > 0 else { return [] }
        var mixed = [Float](repeating: 0, count: frames)
        for plane in planes {
            for channel in 0 ..< stride {
                for frame in 0 ..< frames {
                    let offset = (frame * stride + channel) * size
                    mixed[frame] += value(plane, at: offset, as: format.sample)
                }
            }
        }
        let count = Float(planes.count * stride)
        return count > 1 ? mixed.map { $0 / count } : mixed
    }

    private static func value(_ buffer: UnsafeRawBufferPointer, at offset: Int, as sample: PCMFormat.Sample) -> Float {
        switch sample {
        case .float32: buffer.loadUnaligned(fromByteOffset: offset, as: Float.self)
        case .int16: Float(buffer.loadUnaligned(fromByteOffset: offset, as: Int16.self)) / 32768
        case .int32: Float(buffer.loadUnaligned(fromByteOffset: offset, as: Int32.self)) / 2_147_483_648
        }
    }

    /// A buffer of `rate` that starts at `time`, at the rate of the mix. It gets as many samples as its time spans, so
    /// that buffer after buffer neither runs ahead of the timestamps nor falls behind.
    public static func block(_ samples: [Float], rate: Double, at time: Double) -> SoundBlock {
        let start = SoundBlock.position(at: time)
        guard rate > 0, rate != SoundBlock.sampleRate else { return SoundBlock(start: start, samples: samples) }
        let end = SoundBlock.position(at: time + Double(samples.count) / rate)
        return SoundBlock(start: start, samples: resample(samples, count: end - start))
    }

    /// `count` samples over the time of the given ones, by drawing lines between them.
    public static func resample(_ samples: [Float], count: Int) -> [Float] {
        guard count != samples.count, !samples.isEmpty else { return samples }
        let step = Double(samples.count) / Double(count)
        return (0 ..< max(count, 0)).map { index in
            let place = Double(index) * step
            let first = min(Int(place), samples.count - 1)
            let second = min(first + 1, samples.count - 1)
            let part = Float(place - Double(first))
            return samples[first] + (samples[second] - samples[first]) * min(max(part, 0), 1)
        }
    }
}
