import AVFoundation
import CoreVideo
@testable import DrumReelsCore

/// Builds a small synthetic "drum take": H.264 video at 30 fps whose frames flash white on each
/// hit, plus mono 48 kHz AAC audio with a short decaying burst at the same instants.
/// Hit times are known exactly, so timing can be checked without any real recording.
enum SyntheticMovieFactory {
    struct Fixture {
        let url: URL
        let hitTimes: [Double]
        let duration: Double
        let sampleRate: Double
    }

    static func make(in directory: URL, duration: Double = 6, hitTimes: [Double] = [0.5, 1.75, 3.0, 4.25, 5.5],
                     sampleRate: Double = 48_000, fps: Int32 = 30) async throws -> Fixture {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("synthetic-take.mov")
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)

        let width = 320, height = 240
        let videoIn = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height
        ])
        videoIn.expectsMediaDataInRealTime = false
        let audioIn = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 128_000
        ])
        audioIn.expectsMediaDataInRealTime = false
        writer.add(videoIn)
        writer.add(audioIn)
        guard writer.startWriting() else { throw writer.error ?? PipelineError.writerFailed("fixture") }
        writer.startSession(atSourceTime: .zero)

        // Video frames
        let frameCount = Int(duration * Double(fps))
        let hitFrames = Set(hitTimes.map { Int(($0 * Double(fps)).rounded(.down)) })
        var frame = 0
        let nextVideo: () -> CMSampleBuffer? = {
            guard frame < frameCount else { return nil }
            defer { frame += 1 }
            return try? makeVideoSample(width: width, height: height, bright: hitFrames.contains(frame),
                                        time: CMTime(value: CMTimeValue(frame), timescale: fps),
                                        duration: CMTime(value: 1, timescale: fps))
        }

        // Audio
        let signal = hitSignal(duration: duration, hitTimes: hitTimes, sampleRate: sampleRate)
        let chunk = 1024
        var position = 0
        let nextAudio: () -> CMSampleBuffer? = {
            guard position < signal.count else { return nil }
            let end = min(position + chunk, signal.count)
            defer { position = end }
            return try? makeAudioSample(Array(signal[position..<end]), sampleRate: sampleRate, startFrame: Int64(position))
        }

        let ok = await WriterPump.run([WriterPump.Feed(input: videoIn, next: nextVideo),
                                       WriterPump.Feed(input: audioIn, next: nextAudio)])
        guard ok else { writer.cancelWriting(); throw writer.error ?? PipelineError.writerFailed("fixture append") }
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? PipelineError.writerFailed("fixture finish") }
        return Fixture(url: url, hitTimes: hitTimes, duration: duration, sampleRate: sampleRate)
    }

    /// Silence with a 6 ms decaying 2 kHz + noise burst at each hit (deterministic noise).
    static func hitSignal(duration: Double, hitTimes: [Double], sampleRate: Double) -> [Float] {
        var x = [Float](repeating: 0, count: Int(duration * sampleRate))
        var seed: UInt32 = 12345
        func noise() -> Float {
            seed = seed &* 1_664_525 &+ 1_013_904_223
            return Float(Int32(bitPattern: seed)) / Float(Int32.max)
        }
        let burst = Int(0.006 * sampleRate)
        for t in hitTimes {
            let start = Int((t * sampleRate).rounded())
            for i in 0..<burst where start + i < x.count {
                let env = expf(-Float(i) / Float(burst) * 5)
                let tone = sinf(2 * .pi * 2000 * Float(i) / Float(sampleRate))
                x[start + i] = 0.6 * env * (0.7 * tone + 0.3 * noise())
            }
        }
        return x
    }

    static func makeAudioSample(_ samples: [Float], sampleRate: Double, startFrame: Int64) throws -> CMSampleBuffer {
        var asbd = AudioStreamBasicDescription(mSampleRate: sampleRate, mFormatID: kAudioFormatLinearPCM,
                                               mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
                                               mBytesPerPacket: 4, mFramesPerPacket: 1, mBytesPerFrame: 4,
                                               mChannelsPerFrame: 1, mBitsPerChannel: 32, mReserved: 0)
        var format: CMAudioFormatDescription?
        var status = CMAudioFormatDescriptionCreate(allocator: kCFAllocatorDefault, asbd: &asbd, layoutSize: 0, layout: nil,
                                                    magicCookieSize: 0, magicCookie: nil, extensions: nil,
                                                    formatDescriptionOut: &format)
        guard status == noErr, let format else { throw PipelineError.writerFailed("audio format \(status)") }
        let bytes = samples.count * 4
        var block: CMBlockBuffer?
        status = CMBlockBufferCreateWithMemoryBlock(allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: bytes,
                                                    blockAllocator: kCFAllocatorDefault, customBlockSource: nil,
                                                    offsetToData: 0, dataLength: bytes, flags: 0, blockBufferOut: &block)
        guard status == noErr, let block else { throw PipelineError.writerFailed("block \(status)") }
        status = samples.withUnsafeBytes {
            CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: bytes)
        }
        guard status == noErr else { throw PipelineError.writerFailed("block fill \(status)") }
        var sample: CMSampleBuffer?
        status = CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: kCFAllocatorDefault, dataBuffer: block, formatDescription: format, sampleCount: samples.count,
            presentationTimeStamp: CMTime(value: startFrame, timescale: CMTimeScale(sampleRate)),
            packetDescriptions: nil, sampleBufferOut: &sample)
        guard status == noErr, let sample else { throw PipelineError.writerFailed("audio sample \(status)") }
        return sample
    }

    static func makeVideoSample(width: Int, height: Int, bright: Bool, time: CMTime, duration: CMTime) throws -> CMSampleBuffer {
        var pixelBuffer: CVPixelBuffer?
        let attrs = [kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any]()] as CFDictionary
        guard CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA, attrs, &pixelBuffer) == kCVReturnSuccess,
              let pixelBuffer else { throw PipelineError.writerFailed("pixel buffer") }
        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        if let base = CVPixelBufferGetBaseAddress(pixelBuffer) {
            memset(base, bright ? 0xF0 : 0x20, CVPixelBufferGetBytesPerRow(pixelBuffer) * height)
        }
        CVPixelBufferUnlockBaseAddress(pixelBuffer, [])
        var format: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreateForImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: pixelBuffer, formatDescriptionOut: &format)
        guard let format else { throw PipelineError.writerFailed("video format") }
        var timing = CMSampleTimingInfo(duration: duration, presentationTimeStamp: time, decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        let status = CMSampleBufferCreateReadyWithImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: pixelBuffer,
                                                              formatDescription: format, sampleTiming: &timing,
                                                              sampleBufferOut: &sample)
        guard status == noErr, let sample else { throw PipelineError.writerFailed("video sample \(status)") }
        return sample
    }
}
