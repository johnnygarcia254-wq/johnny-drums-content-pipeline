import AVFoundation
import AudioToolbox

public struct RenderResult: Sendable {
    public let fileURL: URL
    public let frameCount: AVAudioFramePosition
    /// Frames removed from the start of the render to cancel the chain's delay.
    public let compensatedLatencyFrames: AVAudioFramePosition
    /// Sum of the audio units' self-reported latency (AUAudioUnit.latency), for comparison.
    public let reportedLatencySeconds: Double
    /// Highest absolute sample value written. Above 1.0 the AAC export will clip.
    public let peak: Float
    public let effectsUsed: [String]

    public var clips: Bool { peak > 1.0 }
}

/// Renders the extracted audio through the whole-kit chain (EQ -> compressor -> reverb -> level)
/// with AVAudioEngine's offline manual rendering, faster than real time.
///
/// Timing: before each render the identical chain (same units, same order, neutral settings)
/// renders a single impulse; the impulse's output position is the chain's delay. That many frames
/// are dropped from the start of the real render and the same number of extra frames are pulled
/// at the end, so output frame N lines up with input frame N and the length is unchanged.
/// Disabled effects are left out of the graph entirely, so a bypassed effect adds no delay.
public enum OfflineRenderer {
    public static let maximumFrameCount: AVAudioFrameCount = 4096

    public static func render(_ input: ExtractedAudio, settings rawSettings: KitStripSettings,
                              to outputURL: URL,
                              sampleLayer: SampleLayer? = nil,
                              progress: ((Double) -> Void)? = nil) throws -> RenderResult {
        let settings = rawSettings.clamped()
        let source = try AVAudioFile(forReading: input.fileURL)
        let format = source.processingFormat
        let totalFrames = source.length

        let latency = try measureLatency(settings: settings, format: format)

        let chain = try Chain(settings: settings, format: format, neutral: false)
        defer { chain.engine.stop() }
        chain.player.scheduleFile(source, at: nil)
        chain.player.play()

        let out = try AVAudioFile(forWriting: outputURL, settings: format.settings)
        guard let scratch = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: maximumFrameCount) else {
            throw PipelineError.renderFailed("scratch buffer")
        }
        let gain = settings.outputGain
        var peak: Float = 0
        var written: AVAudioFramePosition = 0

        try chain.pull(totalFrames: totalFrames + latency.frames, skip: latency.frames) { buffer, offset, count in
            let n = Int(min(AVAudioFramePosition(count), totalFrames - written))
            guard n > 0 else { return }
            scratch.frameLength = AVAudioFrameCount(n)
            for ch in 0..<Int(format.channelCount) {
                let src = buffer.floatChannelData![ch] + offset
                let dst = scratch.floatChannelData![ch]
                for i in 0..<n { dst[i] = src[i] * gain }
                // Trigger samples go on after the kit chain, at their exact frames, same in every channel.
                sampleLayer?.add(into: dst, startFrame: written, count: n)
                for i in 0..<n {
                    let a = abs(dst[i])
                    if a > peak { peak = a }
                }
            }
            try out.write(from: scratch)
            written += AVAudioFramePosition(n)
            progress?(Double(written) / Double(max(totalFrames, 1)))
        }

        return RenderResult(fileURL: outputURL, frameCount: written,
                            compensatedLatencyFrames: latency.frames,
                            reportedLatencySeconds: latency.reportedSeconds,
                            peak: peak, effectsUsed: chain.effectNames + ((sampleLayer?.isEmpty ?? true) ? [] : ["Samples"]))
    }

    /// Renders one impulse through the chain with neutral parameters and returns where it comes out.
    public static func measureLatency(settings: KitStripSettings, format: AVAudioFormat)
        throws -> (frames: AVAudioFramePosition, reportedSeconds: Double) {
        let chain = try Chain(settings: settings.clamped(), format: format, neutral: true)
        defer { chain.engine.stop() }
        let reported = chain.reportedLatencySeconds
        if chain.effectNames.isEmpty { return (0, reported) }

        let length = AVAudioFrameCount(format.sampleRate * 0.25)
        guard let impulse = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: length) else {
            throw PipelineError.renderFailed("impulse buffer")
        }
        impulse.frameLength = length
        for ch in 0..<Int(format.channelCount) {
            let p = impulse.floatChannelData![ch]
            for i in 0..<Int(length) { p[i] = 0 }
            p[0] = 0.5
        }
        chain.player.scheduleBuffer(impulse, at: nil)
        chain.player.play()

        let searchFrames = AVAudioFramePosition(format.sampleRate * 0.5)
        var bestIndex: AVAudioFramePosition = 0
        var bestValue: Float = 0
        var position: AVAudioFramePosition = 0
        try chain.pull(totalFrames: searchFrames, skip: 0) { buffer, offset, count in
            let left = buffer.floatChannelData![0] + offset
            for i in 0..<Int(count) where abs(left[i]) > bestValue {
                bestValue = abs(left[i])
                bestIndex = position + AVAudioFramePosition(i)
            }
            position += AVAudioFramePosition(count)
        }
        guard bestValue > 0 else { throw PipelineError.renderFailed("latency impulse produced silence") }
        return (bestIndex, reported)
    }
}

/// One offline engine graph: player -> [EQ] -> [dynamics] -> [reverb] -> main mixer.
private final class Chain {
    let engine = AVAudioEngine()
    let player = AVAudioPlayerNode()
    private(set) var units: [AVAudioUnit] = []
    private(set) var effectNames: [String] = []

    init(settings: KitStripSettings, format: AVAudioFormat, neutral: Bool) throws {
        engine.attach(player)
        if !settings.processingBypassed {
            if settings.eqEnabled { add(Self.makeEQ(settings.eqBands, neutral: neutral), "EQ") }
            if settings.compressorEnabled {
                let compressor = try Self.makeCompressor(settings.compressor, neutral: neutral)
                add(compressor, "Compressor")
            }
            if settings.reverbEnabled { add(Self.makeReverb(settings.reverb, neutral: neutral), "Reverb") }
        }
        var previous: AVAudioNode = player
        for unit in units {
            engine.connect(previous, to: unit, format: format)
            previous = unit
        }
        engine.connect(previous, to: engine.mainMixerNode, format: format)
        engine.mainMixerNode.outputVolume = 1

        try engine.enableManualRenderingMode(.offline, format: format,
                                             maximumFrameCount: OfflineRenderer.maximumFrameCount)
        try engine.start()
    }

    private func add(_ unit: AVAudioUnit, _ name: String) {
        engine.attach(unit)
        units.append(unit)
        effectNames.append(name)
    }

    var reportedLatencySeconds: Double { units.reduce(0) { $0 + $1.auAudioUnit.latency } }

    /// Pulls `totalFrames` frames, hands each block (after dropping the first `skip` frames) to `consume`.
    func pull(totalFrames: AVAudioFramePosition, skip: AVAudioFramePosition,
              consume: (AVAudioPCMBuffer, Int, Int) throws -> Void) throws {
        guard let buffer = AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat,
                                            frameCapacity: engine.manualRenderingMaximumFrameCount) else {
            throw PipelineError.renderFailed("render buffer")
        }
        var remainingSkip = skip
        var pulled: AVAudioFramePosition = 0
        var retries = 0
        while pulled < totalFrames {
            let request = AVAudioFrameCount(min(AVAudioFramePosition(buffer.frameCapacity), totalFrames - pulled))
            let status = try engine.renderOffline(request, to: buffer)
            switch status {
            case .success:
                retries = 0
            case .cannotDoInCurrentContext, .insufficientDataFromInputNode:
                retries += 1
                if retries > 100 { throw PipelineError.renderFailed("engine did not produce audio (\(status.rawValue))") }
                continue
            case .error:
                throw PipelineError.renderFailed("renderOffline returned error")
            @unknown default:
                throw PipelineError.renderFailed("unknown render status \(status.rawValue)")
            }
            let got = Int(buffer.frameLength)
            pulled += AVAudioFramePosition(got)
            var offset = 0
            if remainingSkip > 0 {
                let drop = Int(min(remainingSkip, AVAudioFramePosition(got)))
                remainingSkip -= AVAudioFramePosition(drop)
                offset = drop
            }
            if got - offset > 0 { try consume(buffer, offset, got - offset) }
        }
    }

    // MARK: Units

    private static func makeEQ(_ bands: [EQBand], neutral: Bool) -> AVAudioUnitEQ {
        let eq = AVAudioUnitEQ(numberOfBands: bands.count)
        eq.globalGain = 0
        for (i, band) in bands.enumerated() {
            let p = eq.bands[i]
            switch band.kind {
            case .lowShelf: p.filterType = .lowShelf
            case .parametric: p.filterType = .parametric
            case .highShelf: p.filterType = .highShelf
            }
            p.frequency = band.frequency
            p.bandwidth = band.bandwidthOctaves
            p.gain = neutral ? 0 : band.gainDB
            p.bypass = !band.enabled   // bands default to bypassed, so this must be set explicitly
        }
        return eq
    }

    private static func makeCompressor(_ c: CompressorSettings, neutral: Bool) throws -> AVAudioUnitEffect {
        let desc = AudioComponentDescription(componentType: kAudioUnitType_Effect,
                                             componentSubType: kAudioUnitSubType_DynamicsProcessor,
                                             componentManufacturer: kAudioUnitManufacturer_Apple,
                                             componentFlags: 0, componentFlagsMask: 0)
        let unit = AVAudioUnitEffect(audioComponentDescription: desc)
        let au = unit.audioUnit
        func set(_ id: AudioUnitParameterID, _ value: Float) throws {
            let status = AudioUnitSetParameter(au, id, kAudioUnitScope_Global, 0, value, 0)
            guard status == noErr else { throw PipelineError.renderFailed("compressor parameter \(id): \(status)") }
        }
        // Neutral = threshold at its maximum (+20 dB) so nothing is compressed, and 0 dB gain.
        try set(kDynamicsProcessorParam_Threshold, neutral ? 20 : c.thresholdDB)
        try set(kDynamicsProcessorParam_HeadRoom, c.headroomDB)
        try set(kDynamicsProcessorParam_AttackTime, c.attackSeconds)
        try set(kDynamicsProcessorParam_ReleaseTime, c.releaseSeconds)
        try set(kDynamicsProcessorParam_OverallGain, neutral ? 0 : c.makeupGainDB)
        return unit
    }

    private static func makeReverb(_ r: ReverbSettings, neutral: Bool) -> AVAudioUnitReverb {
        let reverb = AVAudioUnitReverb()
        switch r.room {
        case .smallRoom: reverb.loadFactoryPreset(.smallRoom)
        case .mediumRoom: reverb.loadFactoryPreset(.mediumRoom)
        case .largeRoom: reverb.loadFactoryPreset(.largeRoom)
        case .mediumHall: reverb.loadFactoryPreset(.mediumHall)
        case .plate: reverb.loadFactoryPreset(.plate)
        }
        // Neutral = dry only, so the impulse peak is the direct path, not a reflection.
        reverb.wetDryMix = neutral ? 0 : r.wetPercent
        return reverb
    }
}

// 2026-11-28 — Claude (Claude Code), owner-approved: render() takes an optional SampleLayer (1B trigger
// samples, added after the kit chain at exact frames; "Samples" listed in effectsUsed when present).
