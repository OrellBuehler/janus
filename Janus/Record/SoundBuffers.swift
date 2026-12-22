@preconcurrency import AVFoundation
import JanusKit

/// Capture and reader buffers as one channel of floats at the rate of the mix, and back.
enum SoundBuffers {
    struct Content {
        var samples: [Float]
        var position: Int
        var format: PCMFormat
    }

    /// Nil for a buffer without sound or in a layout this cannot read.
    static func read(_ buffer: CMSampleBuffer) -> Content? {
        let time = CMSampleBufferGetPresentationTimeStamp(buffer)
        guard
            time.isNumeric,
            let description = CMSampleBufferGetFormatDescription(buffer),
            let stream = CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee,
            let format = format(of: stream)
        else { return nil }
        let mono = try? buffer.withAudioBufferList { list, _ in
            let planes = list.map { UnsafeRawBufferPointer(start: $0.mData, count: Int($0.mDataByteSize)) }
            return PCMSamples.mono(planes, format: format)
        }
        guard let mono, !mono.isEmpty else { return nil }
        let block = PCMSamples.block(mono, rate: format.sampleRate, at: time.seconds)
        return Content(samples: block.samples, position: block.start, format: format)
    }

    private static func format(of stream: AudioStreamBasicDescription) -> PCMFormat? {
        let flags = stream.mFormatFlags
        guard
            stream.mFormatID == kAudioFormatLinearPCM,
            flags & (kAudioFormatFlagIsBigEndian | kLinearPCMFormatFlagsSampleFractionMask) == 0
        else { return nil }
        let isFloat = flags & kAudioFormatFlagIsFloat != 0
        let sample: PCMFormat.Sample? = switch (isFloat, stream.mBitsPerChannel) {
        case (true, 32): .float32
        case (false, 16): .int16
        case (false, 32): .int32
        default: nil
        }
        guard let sample else { return nil }
        return PCMFormat(
            sample: sample,
            channels: Int(stream.mChannelsPerFrame),
            isInterleaved: flags & kAudioFormatFlagIsNonInterleaved == 0,
            sampleRate: stream.mSampleRate
        )
    }

    /// Mono float sound at the rate of the mix.
    static func make(_ block: SoundBlock) -> CMSampleBuffer? {
        var stream = AudioStreamBasicDescription(
            mSampleRate: SoundBlock.sampleRate,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 4,
            mFramesPerPacket: 1,
            mBytesPerFrame: 4,
            mChannelsPerFrame: 1,
            mBitsPerChannel: 32,
            mReserved: 0
        )
        var format: CMAudioFormatDescription?
        CMAudioFormatDescriptionCreate(
            allocator: kCFAllocatorDefault,
            asbd: &stream,
            layoutSize: 0,
            layout: nil,
            magicCookieSize: 0,
            magicCookie: nil,
            extensions: nil,
            formatDescriptionOut: &format
        )
        let size = block.samples.count * MemoryLayout<Float>.size
        var data: CMBlockBuffer?
        CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault,
            memoryBlock: nil,
            blockLength: size,
            blockAllocator: kCFAllocatorDefault,
            customBlockSource: nil,
            offsetToData: 0,
            dataLength: size,
            flags: kCMBlockBufferAssureMemoryNowFlag,
            blockBufferOut: &data
        )
        guard let format, let data, size > 0 else { return nil }
        let copied = block.samples.withUnsafeBytes { bytes in
            bytes.baseAddress.map {
                CMBlockBufferReplaceDataBytes(with: $0, blockBuffer: data, offsetIntoDestination: 0, dataLength: size)
            }
        }
        guard copied == noErr else { return nil }
        var buffer: CMSampleBuffer?
        CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: kCFAllocatorDefault,
            dataBuffer: data,
            formatDescription: format,
            sampleCount: block.samples.count,
            presentationTimeStamp: CMTime(
                value: CMTimeValue(block.start),
                timescale: CMTimeScale(SoundBlock.sampleRate)
            ),
            packetDescriptions: nil,
            sampleBufferOut: &buffer
        )
        return buffer
    }
}

/// What each side delivered, for the diagnostics: its format once, and at the end how loud it was and how often it
/// was not there.
private struct SoundSideLog {
    private var formats: [CameraPosition: PCMFormat] = [:]

    mutating func note(_ format: PCMFormat, side: CameraPosition) {
        guard formats[side] != format else { return }
        formats[side] = format
        Diagnostics.shared.log("sound", "\(side.rawValue) buffers \(format.label)")
    }

    func summary(_ stats: (CameraPosition) -> SoundStats?) -> String? {
        guard !formats.isEmpty else { return nil }
        let sides = CameraPosition.allCases.map { side in
            "\(side.rawValue) \(stats(side)?.summary ?? "no sound")"
        }
        return sides.joined(separator: "; ")
    }
}

/// Both sides of the sound as the one track of a composited file or of an export.
struct SoundMixdown {
    private var mixer: SoundMixer
    private var log = SoundSideLog()

    /// Nothing before `start` is heard.
    init(curve: SoundCurve, start: CMTime, wait: Double = 0.5) {
        let rate = CMTimeScale(SoundBlock.sampleRate)
        let origin = CMTimeConvertScale(start, timescale: rate, method: .roundAwayFromZero)
        mixer = SoundMixer(curve: curve, origin: Int(origin.value), wait: wait)
    }

    mutating func change(to levels: SoundLevels, at time: CMTime) {
        mixer.change(to: levels, at: time.seconds)
    }

    /// Keeps what follows `time` back until a later picture is in, or the end.
    mutating func hold(after time: CMTime) {
        mixer.limit = SoundBlock.position(at: time.seconds)
    }

    /// False when the buffer cannot be read.
    @discardableResult
    mutating func add(_ buffer: CMSampleBuffer, side: CameraPosition) -> Bool {
        guard CMSampleBufferGetNumSamples(buffer) > 0 else { return true }
        guard let content = SoundBuffers.read(buffer) else { return false }
        log.note(content.format, side: side)
        mixer.add(content.samples, at: content.position, side: side)
        return true
    }

    mutating func close(_ side: CameraPosition) {
        mixer.close(side)
    }

    mutating func takeOver() {
        mixer.takeOver()
    }

    /// The next piece, at most a second of it: call until there is none.
    mutating func drain() -> CMSampleBuffer? {
        mixer.drain().flatMap(SoundBuffers.make)
    }

    /// The next piece of what is left.
    mutating func finish() -> CMSampleBuffer? {
        mixer.finish().flatMap(SoundBuffers.make)
    }

    /// Something waits to be mixed or to be taken.
    var isWaiting: Bool {
        mixer.isWaiting
    }

    var isOverfull: Bool {
        mixer.isOverfull
    }

    /// The file is closed: what still waits is lost.
    mutating func giveUp() {
        mixer.giveUp()
    }

    /// Offers `write` what can be mixed now. A piece it refuses comes again.
    mutating func drain(write: (CMSampleBuffer) -> Bool) {
        mixer.drain { block in
            guard let buffer = SoundBuffers.make(block) else { return false }
            return write(buffer)
        }
    }

    /// The same for everything that is left.
    mutating func finish(write: (CMSampleBuffer) -> Bool) {
        mixer.finish { block in
            guard let buffer = SoundBuffers.make(block) else { return false }
            return write(buffer)
        }
    }

    mutating func miss(until time: CMTime) {
        mixer.miss(until: SoundBlock.position(at: time.seconds))
    }

    /// Nil when neither side delivered anything.
    var summary: String? {
        log.summary { mixer.stats(of: $0) }
    }
}

/// Front and back sound as each goes into its own file.
struct SideSounds {
    private var streams: [CameraPosition: SoundStream] = [:]
    private var log = SoundSideLog()

    /// Offers `write` what belongs into the file of a side: without holes, or the captured buffer itself when it
    /// cannot be read. What it refuses is kept and comes again.
    mutating func add(_ captured: CMSampleBuffer, side: CameraPosition, write: (CMSampleBuffer) -> Bool) {
        guard CMSampleBufferGetNumSamples(captured) > 0 else { return }
        guard let content = SoundBuffers.read(captured) else {
            _ = write(captured)
            return
        }
        log.note(content.format, side: side)
        streams[side, default: SoundStream()].add(content.samples, at: content.position) { block in
            guard let buffer = SoundBuffers.make(block) else { return false }
            return write(buffer)
        }
    }

    /// Something waits for one of the writers.
    var isWaiting: Bool {
        streams.values.contains(where: \.isWaiting)
    }

    /// Offers `write` what waits for the file of a side.
    mutating func flush(_ side: CameraPosition, write: (CMSampleBuffer) -> Bool) {
        streams[side]?.flush { block in
            guard let buffer = SoundBuffers.make(block) else { return false }
            return write(buffer)
        }
    }

    /// The files are closed: what still waits is lost.
    mutating func giveUp() {
        for side in streams.keys {
            streams[side]?.giveUp()
        }
    }

    mutating func miss(until time: CMTime) {
        let end = SoundBlock.position(at: time.seconds)
        for side in streams.keys {
            streams[side]?.miss(until: end)
        }
    }

    var summary: String? {
        log.summary { streams[$0]?.stats }
    }
}
