import AVFoundation

/// A playable composition: the source video, the source's original audio and the processed
/// render, all on the source timeline. Only one audio track is audible at a time (see ListenMode),
/// and switching modes swaps the audio mix without rebuilding or seeking.
public struct PreviewComposition {
    public let composition: AVComposition
    public let originalAudioTrackID: CMPersistentTrackID
    public let processedAudioTrackID: CMPersistentTrackID

    public func audioMix(for mode: ListenMode) -> AVAudioMix {
        let volumes = mode.trackVolumes
        let mix = AVMutableAudioMix()
        var params: [AVAudioMixInputParameters] = []
        for (id, volume) in [(originalAudioTrackID, volumes.original), (processedAudioTrackID, volumes.processed)] {
            guard let track = composition.track(withTrackID: id) else { continue }
            let p = AVMutableAudioMixInputParameters(track: track)
            p.setVolume(volume, at: .zero)
            params.append(p)
        }
        mix.inputParameters = params
        return mix
    }

    public func makePlayerItem(mode: ListenMode) -> AVPlayerItem {
        let item = AVPlayerItem(asset: composition)
        item.audioMix = audioMix(for: mode)
        return item
    }
}

public enum PreviewBuilder {
    public static func build(sourceURL: URL, processedAudioURL: URL, audioStart: CMTime) async throws -> PreviewComposition {
        let source = AVURLAsset(url: sourceURL)
        guard let video = try await source.loadTracks(withMediaType: .video).first else { throw PipelineError.noVideoTrack }
        guard let originalAudio = try await source.loadTracks(withMediaType: .audio).first else { throw PipelineError.noAudioTrack }
        let processedAsset = AVURLAsset(url: processedAudioURL)
        guard let processed = try await processedAsset.loadTracks(withMediaType: .audio).first else {
            throw PipelineError.renderFailed("render file has no audio track")
        }

        let comp = AVMutableComposition()
        guard let v = comp.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid),
              let o = comp.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid),
              let p = comp.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw PipelineError.renderFailed("could not create composition tracks")
        }
        // Each source track keeps its own position on the source timeline.
        let videoRange = try await video.load(.timeRange)
        try v.insertTimeRange(videoRange, of: video, at: videoRange.start)
        v.preferredTransform = try await video.load(.preferredTransform)

        let originalRange = try await originalAudio.load(.timeRange)
        try o.insertTimeRange(originalRange, of: originalAudio, at: originalRange.start)

        // The render starts at the first decoded sample of the original audio.
        let processedRange = try await processed.load(.timeRange)
        try p.insertTimeRange(CMTimeRange(start: .zero, duration: processedRange.duration), of: processed, at: audioStart)

        return PreviewComposition(composition: comp, originalAudioTrackID: o.trackID, processedAudioTrackID: p.trackID)
    }
}
