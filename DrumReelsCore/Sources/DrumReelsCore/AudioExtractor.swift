import AVFoundation

/// The embedded microphone audio, decoded once to an uncompressed working file.
public struct ExtractedAudio: Sendable {
    /// Stereo, deinterleaved Float32 CAF at the source sample rate. Mono sources are copied to
    /// both channels without a level change, so the whole chain always runs in stereo.
    public let fileURL: URL
    public let sampleRate: Double
    public let sourceChannelCount: Int
    public let frameCount: AVAudioFramePosition
    /// Source-timeline time of the first decoded sample. Processed audio is placed here.
    public let startTime: CMTime
    public let sourceDuration: CMTime
    /// Gaps or overlaps of more than one frame between decoded buffers (expected 0).
    public let timestampDiscontinuities: Int

    public var durationSeconds: Double { Double(frameCount) / sampleRate }
}

public enum AudioExtractor {
    public static func extract(from sourceURL: URL, to outputURL: URL) async throws -> ExtractedAudio {
        let asset = AVURLAsset(url: sourceURL)
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else {
            throw PipelineError.noAudioTrack
        }
        let duration = try await asset.load(.duration)
        let descriptions = try await track.load(.formatDescriptions)
        guard let desc = descriptions.first,
              let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(desc)?.pointee else {
            throw PipelineError.unsupportedAudioFormat("missing stream description")
        }
        let sampleRate = asbd.mSampleRate
        let channels = Int(asbd.mChannelsPerFrame)
        guard (1...2).contains(channels) else {
            throw PipelineError.unsupportedAudioFormat("\(channels) channels (prototype supports mono or stereo)")
        }
        guard sampleRate == 44_100 || sampleRate == 48_000 else {
            throw PipelineError.unsupportedAudioFormat("\(Int(sampleRate)) Hz (prototype supports 44.1 or 48 kHz)")
        }

        let reader = try AVAssetReader(asset: asset)
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false
        ]
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
        output.alwaysCopiesSampleData = false
        reader.add(output)
        guard reader.startReading() else {
            throw PipelineError.readerFailed(reader.error?.localizedDescription ?? "startReading failed")
        }

        guard let stereo = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2) else {
            throw PipelineError.unsupportedAudioFormat("stereo working format")
        }
        // Derived working file inside the project's work/ folder; AVAudioFile replaces an earlier
        // copy of it. The original under original/ is never opened for writing.
        let file = try AVAudioFile(forWriting: outputURL, settings: stereo.settings)

        var startTime: CMTime = .invalid
        var expectedNext: CMTime = .invalid
        var discontinuities = 0
        var total: AVAudioFramePosition = 0
        let oneFrame = CMTime(value: 1, timescale: CMTimeScale(sampleRate))

        while let sample = output.copyNextSampleBuffer() {
            let frames = CMSampleBufferGetNumSamples(sample)
            guard frames > 0, let block = CMSampleBufferGetDataBuffer(sample) else { continue }
            let pts = CMSampleBufferGetPresentationTimeStamp(sample)
            if !startTime.isValid { startTime = pts }
            if expectedNext.isValid, CMTimeAbsoluteValue(pts - expectedNext) > oneFrame { discontinuities += 1 }
            expectedNext = pts + CMTime(value: CMTimeValue(frames), timescale: CMTimeScale(sampleRate))

            let byteCount = CMBlockBufferGetDataLength(block)
            var interleaved = [Float](repeating: 0, count: byteCount / MemoryLayout<Float>.size)
            let status = interleaved.withUnsafeMutableBytes {
                CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: byteCount, destination: $0.baseAddress!)
            }
            guard status == kCMBlockBufferNoErr else { throw PipelineError.readerFailed("block copy \(status)") }

            let n = min(frames, interleaved.count / channels)
            guard let buffer = AVAudioPCMBuffer(pcmFormat: stereo, frameCapacity: AVAudioFrameCount(n)),
                  let out = buffer.floatChannelData else { throw PipelineError.readerFailed("buffer allocation") }
            buffer.frameLength = AVAudioFrameCount(n)
            let left = out[0], right = out[1]
            for i in 0..<n {
                left[i] = interleaved[i * channels]
                right[i] = channels == 1 ? interleaved[i] : interleaved[i * channels + 1]
            }
            try file.write(from: buffer)
            total += AVAudioFramePosition(n)
        }
        guard reader.status == .completed else {
            throw PipelineError.readerFailed(reader.error?.localizedDescription ?? "reader status \(reader.status.rawValue)")
        }
        guard total > 0 else { throw PipelineError.noAudioTrack }

        return ExtractedAudio(fileURL: outputURL, sampleRate: sampleRate, sourceChannelCount: channels,
                              frameCount: total, startTime: startTime.isValid ? startTime : .zero,
                              sourceDuration: duration, timestampDiscontinuities: discontinuities)
    }
}
