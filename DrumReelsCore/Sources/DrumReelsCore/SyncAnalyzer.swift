import AVFoundation
import Accelerate

/// Offset of the exported audio against the source's original audio in one window.
public struct SyncMeasurement: Sendable, Equatable {
    public let windowStartSeconds: Double
    public let windowSeconds: Double
    /// Positive = exported audio is late relative to the original.
    public let offsetMilliseconds: Double
    /// Normalized cross-correlation at the peak (1 = identical shape). Low values mean the
    /// window had too little distinct material or processing changed it heavily.
    public let correlation: Double
    /// True when the peak sat on the edge of the search range (offset may be larger than reported).
    public let hitSearchLimit: Bool

    /// Proposed floor, not an agreed tolerance. A true offset outside the search range can produce
    /// a false peak inside the range (not at its edge); its correlation is then near zero
    /// (observed ~0.005 in the reference tests, versus ~0.9 for an EQ+reverb copy).
    public static let minimumReliableCorrelation = 0.3

    public var isReliable: Bool { correlation >= Self.minimumReliableCorrelation && !hitSearchLimit }
}

public struct SyncReport: Sendable {
    public let start: SyncMeasurement
    public let end: SyncMeasurement
    /// end.offset - start.offset
    public let driftMilliseconds: Double
    /// Exported video track start/duration minus the source's (should be 0 for passthrough video).
    public let videoStartDeltaMilliseconds: Double
    public let videoDurationDeltaMilliseconds: Double
    public let method: String
}

/// Measures the exported file against the source file it came from.
///
/// Method: the source's own audio track is the timing reference, because in the source it is
/// already in sync with the picture, and the export copies the picture samples unchanged.
/// Both files' audio are decoded by the same reader path to mono 48 kHz; a window near the
/// beginning and one near the end are cross-correlated (normalized, ±`maxLagMilliseconds`),
/// with parabolic interpolation around the peak for sub-sample resolution. Video track timing
/// is compared separately from track metadata.
public enum SyncAnalyzer {
    public static let analysisRate: Double = 48_000

    public static func measure(originalURL: URL, exportedURL: URL, windowSeconds: Double = 4,
                               maxLagMilliseconds: Double = 100) async throws -> SyncReport {
        let original = AVURLAsset(url: originalURL)
        let exported = AVURLAsset(url: exportedURL)
        let originalDuration = try await original.load(.duration).seconds
        let exportedDuration = try await exported.load(.duration).seconds
        let duration = min(originalDuration, exportedDuration)
        let window = min(windowSeconds, duration / 2)
        let endStart = max(0, duration - window - 0.05) // stay clear of the final partial packet
        let maxLag = Int(maxLagMilliseconds / 1000 * analysisRate)

        func measureWindow(_ start: Double) async throws -> SyncMeasurement {
            let ref = try await readMono(original, start: start, duration: window)
            let cand = try await readMono(exported, start: start, duration: window)
            let est = estimateOffset(reference: ref, candidate: cand, maxLag: maxLag)
            return SyncMeasurement(windowStartSeconds: start, windowSeconds: window,
                                   offsetMilliseconds: est.lagSamples / analysisRate * 1000,
                                   correlation: est.correlation, hitSearchLimit: est.hitLimit)
        }
        // A window with no clear hits (silence or a quiet ending) gives no usable peak. In that case
        // step inward one window at a time, up to `maxSearchSteps` times, and keep the first reliable
        // window. If none is found, the unreliable result is returned and the app says so.
        let maxSearchSteps = 8
        var s = try await measureWindow(0)
        var e = try await measureWindow(endStart)
        var step = 1
        while !s.isReliable, step <= maxSearchSteps, Double(step + 1) * window < endStart {
            let m = try await measureWindow(Double(step) * window)
            if m.isReliable { s = m }
            step += 1
        }
        step = 1
        while !e.isReliable, step <= maxSearchSteps, endStart - Double(step) * window > s.windowStartSeconds + window {
            let m = try await measureWindow(endStart - Double(step) * window)
            if m.isReliable { e = m }
            step += 1
        }

        let srcVideo = try await original.loadTracks(withMediaType: .video).first
        let outVideo = try await exported.loadTracks(withMediaType: .video).first
        var startDelta = Double.nan, durationDelta = Double.nan
        if let a = srcVideo, let b = outVideo {
            let ra = try await a.load(.timeRange), rb = try await b.load(.timeRange)
            startDelta = (rb.start.seconds - ra.start.seconds) * 1000
            durationDelta = (rb.duration.seconds - ra.duration.seconds) * 1000
        }
        return SyncReport(start: s, end: e, driftMilliseconds: e.offsetMilliseconds - s.offsetMilliseconds,
                          videoStartDeltaMilliseconds: startDelta, videoDurationDeltaMilliseconds: durationDelta,
                          method: "Audio cross-correlation vs. source audio, \(Int(window)) s windows near the start and the end (moved inward past quiet parts), ±\(Int(maxLagMilliseconds)) ms, mono 48 kHz; video track timing from metadata")
    }

    /// Decodes `duration` seconds from `start` as mono Float at `analysisRate`.
    public static func readMono(_ asset: AVAsset, start: Double, duration: Double) async throws -> [Float] {
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        guard !tracks.isEmpty else { throw PipelineError.noAudioTrack }
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderAudioMixOutput(audioTracks: tracks, audioSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
            AVSampleRateKey: analysisRate,
            AVNumberOfChannelsKey: 1
        ])
        reader.add(output)
        reader.timeRange = CMTimeRange(start: CMTime(seconds: start, preferredTimescale: 48_000),
                                       duration: CMTime(seconds: duration, preferredTimescale: 48_000))
        guard reader.startReading() else { throw PipelineError.readerFailed(reader.error?.localizedDescription ?? "sync reader") }
        var samples: [Float] = []
        samples.reserveCapacity(Int(duration * analysisRate) + 4096)
        while let sb = output.copyNextSampleBuffer() {
            guard let block = CMSampleBufferGetDataBuffer(sb) else { continue }
            let length = CMBlockBufferGetDataLength(block)
            var chunk = [Float](repeating: 0, count: length / MemoryLayout<Float>.size)
            _ = chunk.withUnsafeMutableBytes {
                CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: $0.baseAddress!)
            }
            samples.append(contentsOf: chunk)
        }
        guard reader.status == .completed else { throw PipelineError.readerFailed(reader.error?.localizedDescription ?? "sync read") }
        return samples
    }

    /// Normalized cross-correlation over lags -maxLag...maxLag. Positive lag = candidate is late.
    public static func estimateOffset(reference: [Float], candidate: [Float], maxLag: Int)
        -> (lagSamples: Double, correlation: Double, hitLimit: Bool) {
        guard !reference.isEmpty, !candidate.isEmpty, maxLag >= 0 else { return (0, 0, true) }
        // Prefix sums of squares for the per-lag energy normalization.
        func prefix(_ x: [Float]) -> [Double] {
            var p = [Double](repeating: 0, count: x.count + 1)
            for i in 0..<x.count { p[i + 1] = p[i] + Double(x[i]) * Double(x[i]) }
            return p
        }
        let pr = prefix(reference), pc = prefix(candidate)
        var scores = [Double](repeating: -2, count: 2 * maxLag + 1)
        reference.withUnsafeBufferPointer { r in
            candidate.withUnsafeBufferPointer { c in
                for lag in -maxLag...maxLag {
                    let rStart = max(0, -lag), cStart = max(0, lag)
                    let n = min(reference.count - rStart, candidate.count - cStart)
                    guard n > 64 else { continue }
                    var dot: Float = 0
                    vDSP_dotpr(r.baseAddress! + rStart, 1, c.baseAddress! + cStart, 1, &dot, vDSP_Length(n))
                    let er = pr[rStart + n] - pr[rStart], ec = pc[cStart + n] - pc[cStart]
                    let denom = (er * ec).squareRoot()
                    scores[lag + maxLag] = denom > 0 ? Double(dot) / denom : 0
                }
            }
        }
        guard let best = scores.indices.max(by: { scores[$0] < scores[$1] }) else { return (0, 0, true) }
        var refined = Double(best)
        if best > 0, best < scores.count - 1 {
            let a = scores[best - 1], b = scores[best], c = scores[best + 1]
            let d = a - 2 * b + c
            if d < 0 { refined += 0.5 * (a - c) / d }
        }
        let hitLimit = best == 0 || best == scores.count - 1
        return (refined - Double(maxLag), scores[best], hitLimit)
    }
}

// 2026-11-27 — Claude (Claude Code), owner-approved: measure() now moves a start or end window
// inward past quiet parts (an iPhone take with a quiet ending gave r = 0 and a false -100 ms).
