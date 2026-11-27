import AVFoundation

public struct ExportResult: Sendable {
    public let fileURL: URL
    public let fileType: AVFileType
    public let audioSampleRate: Double
}

/// Writes a new movie: the source's video samples copied without re-encoding (same timestamps,
/// same rotation transform) plus one AAC stereo track made from the processed render.
/// The original audio track is not included, so the export cannot contain both copies.
public enum VideoExporter {
    public static let aacBitRate = 256_000

    public static func export(sourceURL: URL, processedAudioURL: URL, audioStart: CMTime,
                              to outputURL: URL,
                              progress: (@Sendable (Double) -> Void)? = nil) async throws -> ExportResult {
        let source = AVURLAsset(url: sourceURL)
        guard let videoTrack = try await source.loadTracks(withMediaType: .video).first else { throw PipelineError.noVideoTrack }
        let videoRange = try await videoTrack.load(.timeRange)
        let transform = try await videoTrack.load(.preferredTransform)
        let videoFormat = try await videoTrack.load(.formatDescriptions).first

        let processed = AVURLAsset(url: processedAudioURL)
        guard let audioTrack = try await processed.loadTracks(withMediaType: .audio).first else {
            throw PipelineError.renderFailed("render file has no audio track")
        }
        guard let audioDesc = try await audioTrack.load(.formatDescriptions).first,
              let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(audioDesc)?.pointee else {
            throw PipelineError.unsupportedAudioFormat("render file format")
        }
        let sampleRate = asbd.mSampleRate

        // Readers
        let videoReader = try AVAssetReader(asset: source)
        let videoOut = AVAssetReaderTrackOutput(track: videoTrack, outputSettings: nil) // compressed samples, passthrough
        videoOut.alwaysCopiesSampleData = false
        videoReader.add(videoOut)

        let audioReader = try AVAssetReader(asset: processed)
        let audioOut = AVAssetReaderTrackOutput(track: audioTrack, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false
        ])
        audioReader.add(audioOut)

        // Writer: MP4 first; fall back to QuickTime if the source codec cannot go into MP4 unchanged.
        let (writer, fileType) = try makeWriter(outputURL: outputURL, videoFormat: videoFormat)
        let writtenURL = writer.outputURL
        let videoIn = AVAssetWriterInput(mediaType: .video, outputSettings: nil, sourceFormatHint: videoFormat)
        videoIn.transform = transform
        videoIn.expectsMediaDataInRealTime = false

        var layout = AudioChannelLayout()
        layout.mChannelLayoutTag = kAudioChannelLayoutTag_Stereo
        let layoutData = Data(bytes: &layout, count: MemoryLayout<AudioChannelLayout>.size)
        let audioIn = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: 2,
            AVChannelLayoutKey: layoutData,
            AVEncoderBitRateKey: aacBitRate
        ])
        audioIn.expectsMediaDataInRealTime = false

        guard writer.canAdd(videoIn), writer.canAdd(audioIn) else {
            throw PipelineError.writerFailed("writer refused the video or audio input")
        }
        writer.add(videoIn)
        writer.add(audioIn)

        guard videoReader.startReading() else { throw PipelineError.readerFailed(videoReader.error?.localizedDescription ?? "video reader") }
        guard audioReader.startReading() else { throw PipelineError.readerFailed(audioReader.error?.localizedDescription ?? "audio reader") }
        guard writer.startWriting() else { throw PipelineError.writerFailed(writer.error?.localizedDescription ?? "startWriting") }
        writer.startSession(atSourceTime: CMTimeMinimum(videoRange.start, audioStart))

        let total = max(videoRange.end.seconds, 0.001)
        let ok = await WriterPump.run([
            WriterPump.Feed(input: videoIn) {
                guard let sample = videoOut.copyNextSampleBuffer() else { return nil }
                let t = CMSampleBufferGetPresentationTimeStamp(sample)
                if t.isValid { progress?(min(t.seconds / total, 1)) }
                return sample
            },
            WriterPump.Feed(input: audioIn) {
                guard let sample = audioOut.copyNextSampleBuffer() else { return nil }
                return audioStart == .zero ? sample : retimed(sample, by: audioStart)
            }
        ])

        if !ok || videoReader.status == .failed || audioReader.status == .failed {
            writer.cancelWriting()
            let reason = writer.error?.localizedDescription ?? videoReader.error?.localizedDescription
                ?? audioReader.error?.localizedDescription ?? "append failed"
            throw PipelineError.writerFailed(reason)
        }
        await writer.finishWriting()
        guard writer.status == .completed else {
            throw PipelineError.writerFailed(writer.error?.localizedDescription ?? "writer status \(writer.status.rawValue)")
        }
        progress?(1)
        return ExportResult(fileURL: writtenURL, fileType: fileType, audioSampleRate: sampleRate)
    }

    private static func makeWriter(outputURL: URL, videoFormat: CMFormatDescription?) throws -> (AVAssetWriter, AVFileType) {
        let mp4 = try AVAssetWriter(outputURL: outputURL, fileType: .mp4)
        let probe = AVAssetWriterInput(mediaType: .video, outputSettings: nil, sourceFormatHint: videoFormat)
        if mp4.canAdd(probe) { return (mp4, .mp4) }
        let movURL = outputURL.deletingPathExtension().appendingPathExtension("mov")
        return (try AVAssetWriter(outputURL: movURL, fileType: .mov), .mov)
    }

    /// Shifts a sample buffer's presentation times by `offset`.
    static func retimed(_ sample: CMSampleBuffer, by offset: CMTime) -> CMSampleBuffer? {
        var count: CMItemCount = 0
        CMSampleBufferGetSampleTimingInfoArray(sample, entryCount: 0, arrayToFill: nil, entriesNeededOut: &count)
        var timing = [CMSampleTimingInfo](repeating: CMSampleTimingInfo(), count: count)
        CMSampleBufferGetSampleTimingInfoArray(sample, entryCount: count, arrayToFill: &timing, entriesNeededOut: &count)
        for i in timing.indices where timing[i].presentationTimeStamp.isValid {
            timing[i].presentationTimeStamp = timing[i].presentationTimeStamp + offset
            if timing[i].decodeTimeStamp.isValid { timing[i].decodeTimeStamp = timing[i].decodeTimeStamp + offset }
        }
        var out: CMSampleBuffer?
        let status = CMSampleBufferCreateCopyWithNewTiming(allocator: kCFAllocatorDefault, sampleBuffer: sample,
                                                           sampleTimingEntryCount: count, sampleTimingArray: &timing,
                                                           sampleBufferOut: &out)
        return status == noErr ? out : nil
    }
}

/// Feeds several writer inputs concurrently (the writer interleaves them) until each source runs dry.
public enum WriterPump {
    public struct Feed {
        public let input: AVAssetWriterInput
        public let next: () -> CMSampleBuffer?
        public init(input: AVAssetWriterInput, next: @escaping () -> CMSampleBuffer?) {
            self.input = input
            self.next = next
        }
    }

    /// Returns false if any append failed.
    public static func run(_ feeds: [Feed]) async -> Bool {
        await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            let group = DispatchGroup()
            let lock = NSLock()
            var allOK = true
            for (index, feed) in feeds.enumerated() {
                group.enter()
                var finished = false
                let queue = DispatchQueue(label: "drumreels.writer.\(index)")
                feed.input.requestMediaDataWhenReady(on: queue) {
                    guard !finished else { return }
                    while feed.input.isReadyForMoreMediaData {
                        guard let sample = feed.next() else {
                            finished = true
                            feed.input.markAsFinished()
                            group.leave()
                            return
                        }
                        if !feed.input.append(sample) {
                            lock.lock(); allOK = false; lock.unlock()
                            finished = true
                            feed.input.markAsFinished()
                            group.leave()
                            return
                        }
                    }
                }
            }
            group.notify(queue: .global()) { continuation.resume(returning: allOK) }
        }
    }
}
