import AVFoundation

// Milestone 1B, first slice: kick and snare triggers from the room mic.
// Hits are found offline in the extracted audio; a sample layer is mixed into the render at
// those exact frames. No AI separation, no downloads; the samples are generated in code.

public enum DrumInstrument: String, Codable, Sendable, CaseIterable {
    case kick, snare
}

public struct DetectedHit: Sendable, Equatable {
    public let instrument: DrumInstrument
    /// Onset position in the extracted audio (same timeline as the render input).
    public let frame: Int64
    /// 0.2...1, from the hit's level relative to the loudest hit of that instrument.
    public let velocity: Float

    public init(instrument: DrumInstrument, frame: Int64, velocity: Float) {
        self.instrument = instrument
        self.frame = frame
        self.velocity = velocity
    }
}

public struct TriggerChannelSettings: Codable, Equatable, Sendable {
    public var enabled = true
    /// 0...100. Higher finds quieter hits (and more false ones).
    public var sensitivity: Float = 50
    /// 0...100. Sample level added on top of the room mic.
    public var blend: Float = 50

    public init() {}
}

public struct TriggerSettings: Codable, Equatable, Sendable {
    public var kick = TriggerChannelSettings()
    public var snare = TriggerChannelSettings()

    public init() {}

    public subscript(_ instrument: DrumInstrument) -> TriggerChannelSettings {
        get { instrument == .kick ? kick : snare }
        set { if instrument == .kick { kick = newValue } else { snare = newValue } }
    }
}

// MARK: - Detection

struct Biquad {
    var b0: Float, b1: Float, b2: Float, a1: Float, a2: Float
    var x1: Float = 0, x2: Float = 0, y1: Float = 0, y2: Float = 0

    /// RBJ cookbook low-pass or high-pass, Q 0.707.
    static func make(lowpass: Bool, frequency: Double, sampleRate: Double, q: Double = 0.7071) -> Biquad {
        let w0 = 2 * Double.pi * frequency / sampleRate
        let cw = cos(w0)
        let alpha = sin(w0) / (2 * q)
        let a0 = 1 + alpha
        let b0: Double, b1: Double, b2: Double
        if lowpass {
            b0 = (1 - cw) / 2; b1 = 1 - cw; b2 = (1 - cw) / 2
        } else {
            b0 = (1 + cw) / 2; b1 = -(1 + cw); b2 = (1 + cw) / 2
        }
        return Biquad(b0: Float(b0 / a0), b1: Float(b1 / a0), b2: Float(b2 / a0),
                      a1: Float(-2 * cw / a0), a2: Float((1 - alpha) / a0))
    }

    mutating func process(_ x: Float) -> Float {
        let y = b0 * x + b1 * x1 + b2 * x2 - a1 * y1 - a2 * y2
        x2 = x1; x1 = x; y2 = y1; y1 = y
        return y
    }
}

/// Per-hop RMS of the full signal, a low band (kick, < 100 Hz) and a high band (snare wires, > 1.5 kHz).
struct BandAccumulator {
    let sampleRate: Double
    var lp1: Biquad, lp2: Biquad, hp1: Biquad, hp2: Biquad
    var sumFull: Float = 0, sumLow: Float = 0, sumHigh: Float = 0
    var count = 0
    var full: [Float] = [], low: [Float] = [], high: [Float] = []

    init(sampleRate: Double) {
        self.sampleRate = sampleRate
        lp1 = Biquad.make(lowpass: true, frequency: 100, sampleRate: sampleRate)
        lp2 = lp1
        hp1 = Biquad.make(lowpass: false, frequency: 1500, sampleRate: sampleRate)
        hp2 = hp1
    }

    mutating func feed(_ x: Float) {
        let l = lp2.process(lp1.process(x))
        let h = hp2.process(hp1.process(x))
        sumFull += x * x; sumLow += l * l; sumHigh += h * h
        count += 1
        if count == HitAnalysis.hopSize {
            let n = Float(HitAnalysis.hopSize)
            full.append((sumFull / n).squareRoot())
            low.append((sumLow / n).squareRoot())
            high.append((sumHigh / n).squareRoot())
            sumFull = 0; sumLow = 0; sumHigh = 0; count = 0
        }
    }

    func finish() -> HitAnalysis {
        HitAnalysis(sampleRate: sampleRate, full: full, low: low, high: high)
    }
}

/// Band envelopes of one take. Picking hits from it is fast, so sensitivity changes do not re-read audio.
///
/// Method: a hit is a local peak in the rise of the band's smoothed level (kick: low band over 16 hops,
/// snare: high band over 4 hops) above a threshold set by sensitivity relative to the take's strongest rises; at most one hit
/// per instrument per 60 ms. The onset frame is then taken from the unfiltered signal (no filter delay):
/// the first 64-sample hop where its level passes 25% of the rise. Resolution is one hop (1.3 ms at 48 kHz).
/// Known limit: cymbals and hi-hats also have high-frequency energy and can be taken for snare hits.
public struct HitAnalysis: Sendable {
    public static let hopSize = 64
    public let sampleRate: Double
    let full: [Float]
    let low: [Float]
    let high: [Float]

    init(sampleRate: Double, full: [Float], low: [Float], high: [Float]) {
        self.sampleRate = sampleRate
        self.full = full
        self.low = low
        self.high = high
    }

    public init(mono: [Float], sampleRate: Double) {
        var acc = BandAccumulator(sampleRate: sampleRate)
        for x in mono { acc.feed(x) }
        self = acc.finish()
    }

    /// Reads an audio file (any channel count; channels are averaged) and builds the envelopes.
    public static func analyze(fileURL: URL) throws -> HitAnalysis {
        let file = try AVAudioFile(forReading: fileURL)
        let format = file.processingFormat
        let capacity: AVAudioFrameCount = 8192
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else {
            throw PipelineError.renderFailed("hit analysis buffer")
        }
        var acc = BandAccumulator(sampleRate: format.sampleRate)
        let channels = Int(format.channelCount)
        while file.framePosition < file.length {
            try file.read(into: buffer, frameCount: capacity)
            let n = Int(buffer.frameLength)
            if n == 0 { break }
            guard let data = buffer.floatChannelData else { throw PipelineError.renderFailed("hit analysis data") }
            for i in 0..<n {
                var sum: Float = 0
                for c in 0..<channels { sum += data[c][i] }
                acc.feed(sum / Float(channels))
            }
        }
        return acc.finish()
    }

    /// Hits of every enabled instrument, in time order.
    public func hits(settings: TriggerSettings) -> [DetectedHit] {
        var all: [DetectedHit] = []
        for instrument in DrumInstrument.allCases where settings[instrument].enabled {
            all += hits(for: instrument, sensitivity: settings[instrument].sensitivity)
        }
        return all.sorted { $0.frame < $1.frame }
    }

    /// `sensitivity` is 0...100.
    public func hits(for instrument: DrumInstrument, sensitivity: Float) -> [DetectedHit] {
        let band = instrument == .kick ? low : high
        let count = band.count
        guard count > 8, full.count == count else { return [] }

        // Level smoothed over `window` hops, and its rise over `lag` hops. The kick band needs the longer
        // window (about 21 ms): its low tone makes the per-hop level ripple, which a short window turns
        // into extra hits (seen in a Python dry run of this code: 25 kicks found for 5).
        let window = instrument == .kick ? 16 : 4
        let lag = instrument == .kick ? 6 : 3
        var smooth = [Float](repeating: 0, count: count)
        var running: Float = 0
        for h in 0..<count {
            running += band[h]
            if h >= window { running -= band[h - window] }
            smooth[h] = running / Float(window)
        }
        var rise = [Float](repeating: 0, count: count)
        for h in lag..<count { rise[h] = max(0, smooth[h] - smooth[h - lag]) }

        // Reference = 99.9th percentile of the positive rises (robust to one freak spike).
        let positive = rise.filter { $0 > 0 }.sorted()
        guard !positive.isEmpty else { return [] }
        let reference = positive[min(positive.count - 1, Int(Double(positive.count) * 0.999))]
        guard reference > 0 else { return [] }
        let s = min(max(sensitivity / 100, 0), 1)
        let threshold = reference * (0.03 + 0.47 * (1 - s))
        let refractory = max(1, Int(0.06 * sampleRate) / Self.hopSize)
        let loudest = band.max() ?? 1

        var result: [DetectedHit] = []
        var last = -refractory - 1
        for h in 1..<(count - 1) where rise[h] > threshold && rise[h] >= rise[h - 1] && rise[h] > rise[h + 1] {
            guard h - last > refractory else { continue }
            last = h
            // Onset from the unfiltered level.
            let lo = max(0, h - window - 6)
            let hi = min(count - 1, h + 2)
            let base = full[lo]
            let top = full[lo...hi].max() ?? base
            let mark = base + 0.25 * (top - base)
            var k = lo
            while k < hi && full[k] < mark { k += 1 }
            let peak = band[h...min(count - 1, h + 6)].max() ?? 0
            let velocity = min(1, max(0.2, (peak / max(loudest, 1e-9)).squareRoot()))
            result.append(DetectedHit(instrument: instrument, frame: Int64(k * Self.hopSize), velocity: velocity))
        }
        return result
    }
}

// MARK: - Built-in samples

/// Simple synthesized drum sounds (no downloads or licensing). Deterministic.
public enum SampleBank {
    public static func sample(_ instrument: DrumInstrument, sampleRate: Double) -> [Float] {
        var seed: UInt32 = instrument == .kick ? 0x1234 : 0x5678
        func noise() -> Float {
            seed = seed &* 1_664_525 &+ 1_013_904_223
            return Float(seed) / Float(UInt32.max) * 2 - 1
        }
        var out: [Float]
        switch instrument {
        case .kick:
            let n = Int(0.45 * sampleRate)
            out = [Float](repeating: 0, count: n)
            var phase = 0.0
            for i in 0..<n {
                let t = Double(i) / sampleRate
                let f = 45 + 75 * exp(-t / 0.03)
                phase += 2 * Double.pi * f / sampleRate
                var v = sin(phase) * exp(-t / 0.18)
                if t < 0.004 { v += Double(noise()) * 0.15 * exp(-t / 0.001) }
                out[i] = Float(v)
            }
        case .snare:
            let n = Int(0.3 * sampleRate)
            out = [Float](repeating: 0, count: n)
            var previous: Float = 0
            for i in 0..<n {
                let t = Double(i) / sampleRate
                let white = noise()
                let bright = white - previous   // first difference: tilts the noise toward the wires
                previous = white
                let body = 0.5 * sin(2 * Double.pi * 185 * t) * exp(-t / 0.06)
                    + 0.3 * sin(2 * Double.pi * 330 * t) * exp(-t / 0.04)
                out[i] = Float(body) + 0.7 * bright * Float(exp(-t / 0.11))
            }
        }
        let peak = out.map { abs($0) }.max() ?? 1
        if peak > 0 { for i in out.indices { out[i] *= 0.9 / peak } }
        return out
    }
}

// MARK: - Sample layer

/// The trigger samples placed at the detected hits, ready to be added block by block during a render.
public struct SampleLayer: Sendable {
    struct Event: Sendable {
        let frame: Int64
        let sampleIndex: Int
        let gain: Float
    }

    let samples: [[Float]]
    let events: [Event]
    let maxLength: Int

    public init(hits: [DetectedHit], settings: TriggerSettings, sampleRate: Double) {
        let instruments = DrumInstrument.allCases
        samples = instruments.map { SampleBank.sample($0, sampleRate: sampleRate) }
        maxLength = samples.map(\.count).max() ?? 0
        events = hits.compactMap { hit in
            let channel = settings[hit.instrument]
            guard channel.enabled, channel.blend > 0, let index = instruments.firstIndex(of: hit.instrument) else { return nil }
            return Event(frame: hit.frame, sampleIndex: index, gain: channel.blend / 100 * hit.velocity)
        }
        .sorted { $0.frame < $1.frame }
    }

    public var isEmpty: Bool { events.isEmpty }
    public var eventCount: Int { events.count }

    /// Adds the layer for frames `startFrame ..< startFrame + count` into `destination`.
    public func add(into destination: UnsafeMutablePointer<Float>, startFrame: Int64, count: Int) {
        guard !events.isEmpty, count > 0 else { return }
        let end = startFrame + Int64(count)
        // First event that can still reach this block.
        var lo = 0, hi = events.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if events[mid].frame + Int64(maxLength) <= startFrame { lo = mid + 1 } else { hi = mid }
        }
        var i = lo
        while i < events.count, events[i].frame < end {
            let event = events[i]
            let sample = samples[event.sampleIndex]
            let from = max(startFrame, event.frame)
            let to = min(end, event.frame + Int64(sample.count))
            if from < to {
                for f in from..<to {
                    destination[Int(f - startFrame)] += sample[Int(f - event.frame)] * event.gain
                }
            }
            i += 1
        }
    }
}

// 2026-11-28 — Claude (Claude Code), owner-approved ("let's go to the next phase"): new file for
// milestone 1B, first slice (room-mic kick/snare detection, built-in samples, sample layer).
