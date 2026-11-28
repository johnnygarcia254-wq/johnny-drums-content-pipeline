import AVFoundation

// Milestones 1B–1C: drum triggers from the room mic.
// Hits are found offline in the extracted audio and a sample layer is mixed into the render at those
// exact frames. Kick and snare work untaught. Toms and cymbals need teaching: the owner marks a few
// hits of each drum and the app labels hits by the nearest learned sound fingerprint.
// No AI separation, no downloads; the samples are generated in code.

public enum DrumInstrument: String, Codable, Sendable, CaseIterable, Identifiable {
    case kick, snare, tom1, tom2, tom3, tom4, crash, ride1, ride2, hihat

    public enum Group: Sendable { case kickSnare, toms, cymbals }

    public var id: Self { self }

    public var label: String {
        switch self {
        case .kick: return "Kick"
        case .snare: return "Snare"
        case .tom1: return "Tom 1"
        case .tom2: return "Tom 2"
        case .tom3: return "Tom 3"
        case .tom4: return "Tom 4"
        case .crash: return "Crash"
        case .ride1: return "Ride 1"
        case .ride2: return "Ride 2"
        case .hihat: return "Hi-hat"
        }
    }

    public var group: Group {
        switch self {
        case .kick, .snare: return .kickSnare
        case .tom1, .tom2, .tom3, .tom4: return .toms
        case .crash, .ride1, .ride2, .hihat: return .cymbals
        }
    }

    public static let toms: [DrumInstrument] = [.tom1, .tom2, .tom3, .tom4]
    public static let cymbals: [DrumInstrument] = [.crash, .ride1, .ride2, .hihat]

    /// Default hidden detection stem: kick = low-pass 100 Hz, snare = high-pass 1.5 kHz (the wires).
    public var defaultDetectionBand: DetectionBand {
        switch self {
        case .kick: return DetectionBand(low: 20, high: 100)
        case .snare: return DetectionBand(low: 1500, high: 16000)
        default: return DetectionBand(low: 20, high: 16000)
        }
    }
}

/// The pass band of a hidden detection stem, in Hz. A low edge at or below 25 Hz means no high-pass;
/// a high edge at or above 15 kHz means no low-pass. The stem is never played; it only finds hits.
public struct DetectionBand: Codable, Equatable, Sendable {
    public var low: Float
    public var high: Float

    public init(low: Float, high: Float) {
        self.low = low
        self.high = high
    }
}

public struct DetectedHit: Codable, Sendable, Equatable {
    public let instrument: DrumInstrument
    /// Onset position in the extracted audio (same timeline as the render input).
    public let frame: Int64
    /// 0.2...1, from the hit's level relative to the loudest hit in its detection band.
    public let velocity: Float
    /// True when a visual dot changed the label the sound alone would have given.
    public let byDot: Bool
    /// True when the owner added or relabelled this hit by hand.
    public let edited: Bool
    /// True when a "fire on movement alone" dot triggered it.
    public let fromMovement: Bool

    public init(instrument: DrumInstrument, frame: Int64, velocity: Float, byDot: Bool = false, edited: Bool = false,
                fromMovement: Bool = false) {
        self.instrument = instrument
        self.frame = frame
        self.velocity = velocity
        self.byDot = byDot
        self.edited = edited
        self.fromMovement = fromMovement
    }
}

/// The owner's corrections to one take's hits: removed, relabelled and added hits. Detected hits are
/// matched by position within 10 ms, so edits survive small shifts when settings change.
public struct HitEdits: Codable, Equatable, Sendable {
    public var removed: [Int64] = []
    public var relabeled: [Int64: DrumInstrument] = [:]
    public var added: [DetectedHit] = []

    public init() {}

    public var isEmpty: Bool { removed.isEmpty && relabeled.isEmpty && added.isEmpty }
    public var count: Int { removed.count + relabeled.count + added.count }

    public func apply(to hits: [DetectedHit], sampleRate: Double) -> [DetectedHit] {
        let tolerance = Int64(0.01 * sampleRate)
        func near(_ a: Int64, _ b: Int64) -> Bool { abs(a - b) <= tolerance }
        var out: [DetectedHit] = []
        for hit in hits {
            if removed.contains(where: { near($0, hit.frame) }) { continue }
            if let key = relabeled.keys.first(where: { near($0, hit.frame) }), let label = relabeled[key] {
                out.append(DetectedHit(instrument: label, frame: hit.frame, velocity: hit.velocity, byDot: hit.byDot, edited: true,
                                       fromMovement: hit.fromMovement))
            } else {
                out.append(hit)
            }
        }
        out += added
        return out.sorted { $0.frame < $1.frame }
    }

    /// Removes a hit: a hand-added one is dropped from `added`; a detected one is remembered as removed.
    public mutating func remove(_ hit: DetectedHit) {
        if let i = added.firstIndex(of: hit) { added.remove(at: i); return }
        relabeled[hit.frame] = nil
        removed.append(hit.frame)
    }

    public mutating func relabel(_ hit: DetectedHit, to instrument: DrumInstrument) {
        if let i = added.firstIndex(of: hit) {
            added[i] = DetectedHit(instrument: instrument, frame: hit.frame, velocity: hit.velocity, edited: true)
        } else {
            relabeled[hit.frame] = instrument
        }
    }

    public mutating func add(_ instrument: DrumInstrument, frame: Int64, velocity: Float = 0.8) {
        added.append(DetectedHit(instrument: instrument, frame: frame, velocity: velocity, edited: true))
    }
}

public struct TriggerChannelSettings: Codable, Equatable, Sendable {
    public var enabled = true
    /// 0...100. Kick and snare only; toms and cymbals use their group's sensitivity.
    public var sensitivity: Float = 50
    /// 0...100. Sample level added on top of the room mic.
    public var blend: Float = 50
    /// Kick and snare only: owner-tuned detection stem edges in Hz (nil = the drum's default).
    public var detectionLow: Float?
    public var detectionHigh: Float?
    /// Which built-in sample to trigger (kick and snare: 0...4, see SampleBank.variantNames).
    public var sampleVariant = 0

    public init() {}
}

public struct TriggerSettings: Codable, Equatable, Sendable {
    public var channels: [DrumInstrument: TriggerChannelSettings] = [:]
    public var tomsEnabled = true
    public var cymbalsEnabled = true
    /// 0...100, for the shared tom and cymbal detectors.
    public var tomsSensitivity: Float = 50
    public var cymbalsSensitivity: Float = 50

    public init() {}

    public subscript(_ instrument: DrumInstrument) -> TriggerChannelSettings {
        get { channels[instrument] ?? TriggerChannelSettings() }
        set { channels[instrument] = newValue }
    }

    /// The detection stem band in use for `instrument` (owner-tuned edges, else the default).
    public func detectionBand(for instrument: DrumInstrument) -> DetectionBand {
        let d = instrument.defaultDetectionBand
        return DetectionBand(low: self[instrument].detectionLow ?? d.low, high: self[instrument].detectionHigh ?? d.high)
    }

    /// On, and its group (toms or cymbals) is on.
    public func isActive(_ instrument: DrumInstrument) -> Bool {
        guard self[instrument].enabled else { return false }
        switch instrument.group {
        case .kickSnare: return true
        case .toms: return tomsEnabled
        case .cymbals: return cymbalsEnabled
        }
    }
}

/// Learned sound fingerprints (examples taught by the owner). Reusable across takes.
public struct TriggerCalibration: Codable, Equatable, Sendable {
    public var examples: [DrumInstrument: [[Float]]] = [:]

    public init() {}

    public func count(_ instrument: DrumInstrument) -> Int { examples[instrument]?.count ?? 0 }
    public func isTaught(_ instrument: DrumInstrument) -> Bool { count(instrument) > 0 }

    public mutating func add(_ features: [Float], for instrument: DrumInstrument) {
        examples[instrument, default: []].append(features)
    }

    public mutating func forget(_ instrument: DrumInstrument) { examples[instrument] = nil }

    func centroid(_ instrument: DrumInstrument) -> [Float]? {
        guard let list = examples[instrument], let first = list.first else { return nil }
        var sum = [Float](repeating: 0, count: first.count)
        for v in list where v.count == sum.count { for i in sum.indices { sum[i] += v[i] } }
        return sum.map { $0 / Float(list.count) }
    }
}

// MARK: - Filters and band envelopes

struct Biquad {
    var b0: Float, b1: Float, b2: Float, a1: Float, a2: Float
    var x1: Float = 0, x2: Float = 0, y1: Float = 0, y2: Float = 0

    enum Kind { case lowpass, highpass, bandpass }

    /// RBJ cookbook filters (band-pass with 0 dB peak gain).
    static func make(_ kind: Kind, frequency: Double, sampleRate: Double, q: Double = 0.7071) -> Biquad {
        let w0 = 2 * Double.pi * min(frequency, sampleRate * 0.45) / sampleRate
        let cw = cos(w0)
        let alpha = sin(w0) / (2 * q)
        let a0 = 1 + alpha
        let b0: Double, b1: Double, b2: Double
        switch kind {
        case .lowpass: b0 = (1 - cw) / 2; b1 = 1 - cw; b2 = (1 - cw) / 2
        case .highpass: b0 = (1 + cw) / 2; b1 = -(1 + cw); b2 = (1 + cw) / 2
        case .bandpass: b0 = alpha; b1 = 0; b2 = -alpha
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

/// A hidden detection stem filter: two high-pass stages at `low` and two low-pass stages at `high`
/// (each skipped when its edge is effectively off).
struct StemFilter {
    var stages: [Biquad]

    init(band: DetectionBand, sampleRate: Double) {
        var s: [Biquad] = []
        if band.low > 25 {
            let hp = Biquad.make(.highpass, frequency: Double(band.low), sampleRate: sampleRate)
            s += [hp, hp]
        }
        if band.high < 15000 {
            let lp = Biquad.make(.lowpass, frequency: Double(band.high), sampleRate: sampleRate)
            s += [lp, lp]
        }
        stages = s
    }

    mutating func process(_ x: Float) -> Float {
        var y = x
        for i in stages.indices { y = stages[i].process(y) }
        return y
    }
}

/// Per-hop RMS of the full signal, the kick and snare detection stems, and an 8-band octave bank
/// (60 Hz … 8 kHz) used for fingerprints and the tom/cymbal detectors.
struct BandAccumulator {
    static let bankCenters: [Double] = [60, 120, 250, 500, 1000, 2000, 4000, 8000]

    let sampleRate: Double
    let kickBand: DetectionBand, snareBand: DetectionBand
    var kickFilter: StemFilter, snareFilter: StemFilter
    var bankFilters: [Biquad]
    var sumFull: Float = 0, sumLow: Float = 0, sumHigh: Float = 0
    var bankSums: [Float]
    var count = 0
    var full: [Float] = [], low: [Float] = [], high: [Float] = []
    var bank: [[Float]]

    init(sampleRate: Double,
         kickBand: DetectionBand = DrumInstrument.kick.defaultDetectionBand,
         snareBand: DetectionBand = DrumInstrument.snare.defaultDetectionBand) {
        self.sampleRate = sampleRate
        self.kickBand = kickBand
        self.snareBand = snareBand
        kickFilter = StemFilter(band: kickBand, sampleRate: sampleRate)
        snareFilter = StemFilter(band: snareBand, sampleRate: sampleRate)
        bankFilters = Self.bankCenters.map { Biquad.make(.bandpass, frequency: $0, sampleRate: sampleRate, q: 1.41) }
        bankSums = [Float](repeating: 0, count: Self.bankCenters.count)
        bank = [[Float]](repeating: [], count: Self.bankCenters.count)
    }

    mutating func feed(_ x: Float) {
        let l = kickFilter.process(x)
        let h = snareFilter.process(x)
        sumFull += x * x; sumLow += l * l; sumHigh += h * h
        for b in 0..<bankFilters.count {
            let y = bankFilters[b].process(x)
            bankSums[b] += y * y
        }
        count += 1
        if count == HitAnalysis.hopSize {
            let n = Float(HitAnalysis.hopSize)
            full.append((sumFull / n).squareRoot())
            low.append((sumLow / n).squareRoot())
            high.append((sumHigh / n).squareRoot())
            for b in 0..<bankSums.count {
                bank[b].append((bankSums[b] / n).squareRoot())
                bankSums[b] = 0
            }
            sumFull = 0; sumLow = 0; sumHigh = 0; count = 0
        }
    }

    func finish() -> HitAnalysis {
        HitAnalysis(sampleRate: sampleRate, full: full, low: low, high: high, bank: bank,
                    kickBand: kickBand, snareBand: snareBand)
    }
}

/// Per-hop RMS of one detection stem only (used when the owner retunes a kick or snare filter).
struct StemAccumulator {
    var filter: StemFilter
    var sum: Float = 0
    var count = 0
    var levels: [Float] = []

    init(band: DetectionBand, sampleRate: Double) {
        filter = StemFilter(band: band, sampleRate: sampleRate)
    }

    mutating func feed(_ x: Float) {
        let y = filter.process(x)
        sum += y * y
        count += 1
        if count == HitAnalysis.hopSize {
            levels.append((sum / Float(HitAnalysis.hopSize)).squareRoot())
            sum = 0; count = 0
        }
    }
}

// MARK: - Analysis, detection and labelling

/// Band envelopes of one take. Picking hits from it is fast, so setting changes do not re-read audio.
///
/// Detection: a hit is a local peak in the rise of a band's smoothed level above a threshold set by
/// sensitivity relative to the take's strongest rises, at most one per 60 ms per detector. Detectors:
/// kick (low band, 16-hop window), snare (high band, 4 hops), toms (120–500 Hz bank bands, 8 hops),
/// cymbals (4–8 kHz bank bands, 4 hops). The onset frame comes from the unfiltered level (no filter
/// delay): the first 64-sample hop past 25% of the rise (1.3 ms resolution at 48 kHz).
///
/// Labelling: each detected onset gets a fingerprint (attack level in 8 octave bands, level-normalized,
/// plus how fast each band decays) and takes the label of the nearest taught drum among its detector's
/// candidates. An untaught kick or snare keeps its own detector's label unless a taught drum is close.
/// Known limits: one label per detector per onset (a kick and crash together can give one of them from
/// a shared detector, but each also has its own detector); accuracy on real takes is not yet measured.
public struct HitAnalysis: Sendable {
    public static let hopSize = 64
    /// Fingerprint distance above which an untaught kick/snare onset keeps its own label.
    static let rejectDistance: Float = 2.0

    public let sampleRate: Double
    let full: [Float]
    /// Kick detection stem (per-hop level) and the band it was made with.
    private(set) var low: [Float]
    private(set) var kickBand: DetectionBand
    /// Snare detection stem (per-hop level) and the band it was made with.
    private(set) var high: [Float]
    private(set) var snareBand: DetectionBand
    let bank: [[Float]]

    init(sampleRate: Double, full: [Float], low: [Float], high: [Float], bank: [[Float]],
         kickBand: DetectionBand, snareBand: DetectionBand) {
        self.sampleRate = sampleRate
        self.full = full
        self.low = low
        self.high = high
        self.bank = bank
        self.kickBand = kickBand
        self.snareBand = snareBand
    }

    public init(mono: [Float], sampleRate: Double) {
        var acc = BandAccumulator(sampleRate: sampleRate)
        for x in mono { acc.feed(x) }
        self = acc.finish()
    }

    /// Feeds an audio file (any channel count; channels are averaged) to `feed`, sample by sample.
    private static func readMono(_ fileURL: URL, _ feed: (Float) -> Void) throws -> Double {
        let file = try AVAudioFile(forReading: fileURL)
        let format = file.processingFormat
        let capacity: AVAudioFrameCount = 8192
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else {
            throw PipelineError.renderFailed("hit analysis buffer")
        }
        let channels = Int(format.channelCount)
        while file.framePosition < file.length {
            try file.read(into: buffer, frameCount: capacity)
            let n = Int(buffer.frameLength)
            if n == 0 { break }
            guard let data = buffer.floatChannelData else { throw PipelineError.renderFailed("hit analysis data") }
            for i in 0..<n {
                var sum: Float = 0
                for c in 0..<channels { sum += data[c][i] }
                feed(sum / Float(channels))
            }
        }
        return format.sampleRate
    }

    /// Reads an audio file and builds all envelopes, with the given kick and snare detection stems.
    public static func analyze(fileURL: URL,
                               kickBand: DetectionBand = DrumInstrument.kick.defaultDetectionBand,
                               snareBand: DetectionBand = DrumInstrument.snare.defaultDetectionBand) throws -> HitAnalysis {
        let rate = try AVAudioFile(forReading: fileURL).processingFormat.sampleRate
        var acc = BandAccumulator(sampleRate: rate, kickBand: kickBand, snareBand: snareBand)
        _ = try readMono(fileURL) { acc.feed($0) }
        return acc.finish()
    }

    /// One detection stem's per-hop level, for retuning a kick or snare filter without a full re-analysis.
    public static func stemLevels(fileURL: URL, band: DetectionBand) throws -> [Float] {
        let rate = try AVAudioFile(forReading: fileURL).processingFormat.sampleRate
        var acc = StemAccumulator(band: band, sampleRate: rate)
        _ = try readMono(fileURL) { acc.feed($0) }
        return acc.levels
    }

    public static func stemLevels(mono: [Float], sampleRate: Double, band: DetectionBand) -> [Float] {
        var acc = StemAccumulator(band: band, sampleRate: sampleRate)
        for x in mono { acc.feed(x) }
        return acc.levels
    }

    /// The band the kick or snare stem was made with.
    public func detectionBand(for instrument: DrumInstrument) -> DetectionBand? {
        switch instrument {
        case .kick: return kickBand
        case .snare: return snareBand
        default: return nil
        }
    }

    /// A copy with the kick or snare detection stem replaced (levels from `stemLevels`).
    public func replacingStem(_ instrument: DrumInstrument, band: DetectionBand, levels: [Float]) -> HitAnalysis {
        guard levels.count == full.count else { return self }
        var copy = self
        switch instrument {
        case .kick: copy.low = levels; copy.kickBand = band
        case .snare: copy.high = levels; copy.snareBand = band
        default: break
        }
        return copy
    }

    /// How far the kick or snare hits stand out in their detection stem, in dB: the average rise at
    /// the detected hits over the median rise of the whole stem. Higher means a cleaner stem.
    public func separationDB(for instrument: DrumInstrument, sensitivity: Float) -> Float? {
        let band: [Float], window: Int, lag: Int
        switch instrument {
        case .kick: band = low; window = 16; lag = 6
        case .snare: band = high; window = 4; lag = 3
        default: return nil
        }
        let found = onsets(band: band, window: window, lag: lag, sensitivity: sensitivity, minPresence: Self.minimumPresence)
        guard !found.isEmpty else { return nil }
        let positive = rise(of: band, window: window, lag: lag).filter { $0 > 0 }.sorted()
        guard !positive.isEmpty else { return nil }
        let median = positive[positive.count / 2]
        let average = found.map(\.peakRise).reduce(0, +) / Float(found.count)
        guard median > 0, average > 0 else { return nil }
        return 20 * log10(average / median)
    }

    // MARK: Onsets

    struct Onset {
        let hop: Int
        let frame: Int64
        let velocity: Float
        /// The detector's rise at its peak (used for the separation measure).
        let peakRise: Float
    }

    private func sum(_ bands: [Int]) -> [Float] {
        var out = [Float](repeating: 0, count: full.count)
        for b in bands where b < bank.count && bank[b].count == out.count {
            for i in out.indices { out[i] += bank[b][i] }
        }
        return out
    }

    /// Rise of `band` smoothed over `window` hops, compared `lag` hops back.
    private func rise(of band: [Float], window: Int, lag: Int) -> [Float] {
        let count = band.count
        var smooth = [Float](repeating: 0, count: count)
        var running: Float = 0
        for h in 0..<count {
            running += band[h]
            if h >= window { running -= band[h - window] }
            smooth[h] = running / Float(window)
        }
        var rise = [Float](repeating: 0, count: count)
        if count > lag { for h in lag..<count { rise[h] = max(0, smooth[h] - smooth[h - lag]) } }
        return rise
    }

    /// First hop at or after `lo` (up to `hi`) where the unfiltered level passes 25% of its rise.
    private func onsetHop(from lo: Int, to hi: Int) -> Int {
        let base = full[lo]
        let top = full[lo...hi].max() ?? base
        let mark = base + 0.25 * (top - base)
        var k = lo
        while k < hi && full[k] < mark { k += 1 }
        return k
    }

    /// Minimum share of the total level a kick or snare hit must have in its own stem (15%). In a dry
    /// run real kicks had about 56% and snares 74% in their stems, while a snare leaked only 5% into the
    /// kick stem and a kick 0.4% into the snare stem; without this floor a take with no kicks found
    /// "kicks" on every snare (cloud run #11).
    static let minimumPresence: Float = 0.15

    func onsets(band: [Float], window: Int, lag: Int, sensitivity: Float, minPresence: Float = 0) -> [Onset] {
        let count = band.count
        guard count > window + lag + 2, full.count == count else { return [] }
        let r = rise(of: band, window: window, lag: lag)
        // Reference = 99.9th percentile of the positive rises (robust to one freak spike).
        let positive = r.filter { $0 > 0 }.sorted()
        guard !positive.isEmpty else { return [] }
        let reference = positive[min(positive.count - 1, Int(Double(positive.count) * 0.999))]
        guard reference > 0 else { return [] }
        let s = min(max(sensitivity / 100, 0), 1)
        let threshold = reference * (0.03 + 0.47 * (1 - s))
        let refractory = max(1, Int(0.06 * sampleRate) / Self.hopSize)
        let loudest = band.max() ?? 1

        var result: [Onset] = []
        var last = -refractory - 1
        for h in 1..<(count - 1) where r[h] > threshold && r[h] >= r[h - 1] && r[h] > r[h + 1] {
            guard h - last > refractory else { continue }
            if minPresence > 0 {
                let end = min(count - 1, h + 6)
                let share = (band[h...end].max() ?? 0) / max(full[h...end].max() ?? 0, 1e-9)
                if share < minPresence { continue }
            }
            last = h
            let k = onsetHop(from: max(0, h - window - 6), to: min(count - 1, h + 2))
            let peak = band[h...min(count - 1, h + 6)].max() ?? 0
            let velocity = min(1, max(0.2, (peak / max(loudest, 1e-9)).squareRoot()))
            result.append(Onset(hop: k, frame: Int64(k * Self.hopSize), velocity: velocity, peakRise: r[h]))
        }
        return result
    }

    // MARK: Fingerprints

    /// Attack level per octave band (first 30 ms, level-normalized) and each band's decay
    /// (80–250 ms level minus attack level), in natural-log units. Nil too close to the end.
    public func features(at frame: Int64) -> [Float]? {
        let start = Int(frame) / Self.hopSize
        let attackHops = max(2, Int(0.03 * sampleRate) / Self.hopSize)
        let tailFrom = start + Int(0.08 * sampleRate) / Self.hopSize
        let tailTo = start + Int(0.25 * sampleRate) / Self.hopSize
        guard start >= 0, start + attackHops <= full.count, !bank.isEmpty else { return nil }
        var attack = [Float](), decay = [Float]()
        for b in bank.indices {
            let a = mean(bank[b], start, start + attackHops)
            let t = tailFrom < tailTo && tailTo <= bank[b].count ? mean(bank[b], tailFrom, tailTo) : a * 0.1
            attack.append(log(a + 1e-6))
            decay.append(log(t + 1e-6) - log(a + 1e-6))
        }
        let average = attack.reduce(0, +) / Float(attack.count)
        return attack.map { $0 - average } + decay.map { $0 * 0.5 }
    }

    private func mean(_ x: [Float], _ from: Int, _ to: Int) -> Float {
        guard from < to, from >= 0, to <= x.count else { return 0 }
        var s: Float = 0
        for i in from..<to { s += x[i] }
        return s / Float(to - from)
    }

    /// The strongest onset within `within` frames of `frame` (for teaching from the playhead).
    public func onsetNear(frame: Int64, within: Int64) -> Int64? {
        let count = full.count
        guard count > 12 else { return nil }
        let center = Int(frame) / Self.hopSize
        let span = max(1, Int(within) / Self.hopSize)
        let lo = max(4, center - span), hi = min(count - 2, center + span)
        guard lo < hi else { return nil }
        let r = rise(of: full, window: 4, lag: 3)
        var best = lo
        for h in lo...hi where r[h] > r[best] { best = h }
        guard r[best] > 0 else { return nil }
        let k = onsetHop(from: max(0, best - 10), to: min(count - 1, best + 2))
        return Int64(k * Self.hopSize)
    }

    /// The label from the sound fingerprint, and whether it is a confident match (a taught drum within
    /// `rejectDistance`). Untaught fallbacks to the detector's own drum are not confident.
    private func classify(frame: Int64, candidates: [DrumInstrument], primary: DrumInstrument?,
                          calibration: TriggerCalibration) -> (label: DrumInstrument?, confident: Bool) {
        let taught = candidates.filter { calibration.isTaught($0) }
        guard !taught.isEmpty, let f = features(at: frame) else { return (primary, false) }
        var best: DrumInstrument?
        var bestDistance = Float.greatestFiniteMagnitude
        for c in taught {
            guard let centroid = calibration.centroid(c), centroid.count == f.count else { continue }
            var d: Float = 0
            for i in f.indices { let e = f[i] - centroid[i]; d += e * e }
            d = d.squareRoot()
            if d < bestDistance { bestDistance = d; best = c }
        }
        if let primary, !calibration.isTaught(primary), bestDistance > Self.rejectDistance { return (primary, false) }
        return (best ?? primary, best != nil && bestDistance <= Self.rejectDistance)
    }

    /// The stem a drum's sound is looked for in: kick and snare their detection stems, toms and cymbals
    /// their bank bands, with matching smoothing.
    private func detectionStem(for instrument: DrumInstrument) -> (band: [Float], window: Int, lag: Int) {
        switch instrument {
        case .kick: return (low, 16, 6)
        case .snare: return (high, 4, 3)
        case .tom1, .tom2, .tom3, .tom4: return (sum([1, 2, 3]), 8, 4)
        case .crash, .ride1, .ride2, .hihat: return (sum([6, 7]), 4, 3)
        }
    }

    private func stemRise(_ band: [Float], window: Int, lag: Int) -> (rise: [Float], reference: Float) {
        let r = rise(of: band, window: window, lag: lag)
        let positive = r.filter { $0 > 0 }.sorted()
        let reference = positive.isEmpty ? 0 : positive[min(positive.count - 1, Int(Double(positive.count) * 0.999))]
        return (r, reference)
    }

    /// The onset frame of the strongest local bump (at least 2% of the stem's reference rise) within 25 ms of
    /// `seconds`, ignoring bumps 2–30 ms after a hit already in `taken` (that hit's ring). Nil if none.
    private func snap(_ seconds: Double, stem: (rise: [Float], reference: Float), taken: [Int64], floor: Float) -> Int64? {
        let r = stem.rise
        guard stem.reference > 0, r.count > 3 else { return nil }
        let lo = max(1, Int((seconds - 0.025) * sampleRate) / Self.hopSize)
        let hi = min(r.count - 2, Int((seconds + 0.025) * sampleRate) / Self.hopSize)
        guard lo <= hi else { return nil }
        let ringFrom = Int64(0.002 * sampleRate), ringTo = Int64(0.03 * sampleRate)
        var best: Int64?
        var bestRise: Float = 0
        for h in lo...hi where r[h] > 0.02 * stem.reference && r[h] >= r[h - 1] && r[h] > r[h + 1]
            && full[min(full.count - 1, h + 3)] >= floor {
            let frame = Int64(onsetHop(from: max(0, h - 10), to: min(r.count - 1, h + 2)) * Self.hopSize)
            if taken.contains(where: { frame - $0 > ringFrom && frame - $0 < ringTo }) { continue }
            if r[h] > bestRise { bestRise = r[h]; best = frame }
        }
        return best
    }

    // MARK: Hits

    /// Kick or snare from its own detector, unlabelled (kept for the untaught case and the tests).
    public func hits(for instrument: DrumInstrument, sensitivity: Float) -> [DetectedHit] {
        switch instrument {
        case .kick:
            return onsets(band: low, window: 16, lag: 6, sensitivity: sensitivity, minPresence: Self.minimumPresence)
                .map { DetectedHit(instrument: .kick, frame: $0.frame, velocity: $0.velocity) }
        case .snare:
            return onsets(band: high, window: 4, lag: 3, sensitivity: sensitivity, minPresence: Self.minimumPresence)
                .map { DetectedHit(instrument: .snare, frame: $0.frame, velocity: $0.velocity) }
        default:
            return []
        }
    }

    /// Hits of every active drum, labelled with the calibration (and the visual dots, if given), in time order.
    /// A dot that moved clearly at a hit relabels it when `dots.decides` is on, or when the sound match is unsure.
    public func hits(settings: TriggerSettings, calibration: TriggerCalibration = TriggerCalibration(),
                     dots: DotEvidence? = nil) -> [DetectedHit] {
        let dotDrums = dots?.instruments ?? []
        let allToms = DrumInstrument.toms, allCymbals = DrumInstrument.cymbals
        struct Detector {
            let band: [Float]; let window: Int; let lag: Int; let sensitivity: Float
            let candidates: [DrumInstrument]; let primary: DrumInstrument?
            var minPresence: Float = 0
            /// Any-sound detector: a hit only counts when a dot moved clearly (pots, pans, anything).
            var dotOnly = false
        }
        var detectors = [
            Detector(band: low, window: 16, lag: 6, sensitivity: settings[.kick].sensitivity,
                     candidates: [.kick] + allToms, primary: .kick, minPresence: Self.minimumPresence),
            Detector(band: high, window: 4, lag: 3, sensitivity: settings[.snare].sensitivity,
                     candidates: [.snare] + allToms + allCymbals, primary: .snare, minPresence: Self.minimumPresence)
        ]
        if allToms.contains(where: { calibration.isTaught($0) || dotDrums.contains($0) }) {
            detectors.append(Detector(band: sum([1, 2, 3]), window: 8, lag: 4, sensitivity: settings.tomsSensitivity,
                                      candidates: [.kick, .snare] + allToms, primary: nil))
        }
        if allCymbals.contains(where: { calibration.isTaught($0) || dotDrums.contains($0) }) {
            detectors.append(Detector(band: sum([6, 7]), window: 4, lag: 3, sensitivity: settings.cymbalsSensitivity,
                                      candidates: [.snare] + allCymbals, primary: nil))
        }

        if let dots, !dots.isEmpty {
            detectors.append(Detector(band: full, window: 4, lag: 3, sensitivity: dots.anySoundSensitivity,
                                      candidates: dots.instruments, primary: nil, dotOnly: true))
        }

        var all: [DetectedHit] = []
        for d in detectors {
            for onset in onsets(band: d.band, window: d.window, lag: d.lag, sensitivity: d.sensitivity,
                                minPresence: d.minPresence) {
                if d.dotOnly {
                    guard let dots, let voted = dots.vote(atAudioSeconds: Double(onset.frame) / sampleRate, among: d.candidates),
                          settings.isActive(voted) else { continue }
                    all.append(DetectedHit(instrument: voted, frame: onset.frame, velocity: onset.velocity, byDot: true))
                    continue
                }
                let sound = classify(frame: onset.frame, candidates: d.candidates, primary: d.primary,
                                     calibration: calibration)
                var chosen = sound.label
                var byDot = false
                if let dots, !dots.isEmpty, dots.decides || !sound.confident,
                   let voted = dots.vote(atAudioSeconds: Double(onset.frame) / sampleRate, among: d.candidates) {
                    byDot = voted != chosen
                    chosen = voted
                }
                guard let label = chosen, settings.isActive(label) else { continue }
                all.append(DetectedHit(instrument: label, frame: onset.frame, velocity: onset.velocity, byDot: byDot))
            }
        }
        // Dot strokes ("catch fast notes" and "fire on movement alone"): each stroke the dot sees is matched
        // to the strongest bump in that drum's own sound within 25 ms, skipping the ring just after hits
        // already found (dry run: 96/96 strokes of a fast 16th fill landed within 2 ms). With no bump, a
        // "movement alone" dot still fires on video timing; a "catch fast notes" dot does not.
        if let dots {
            let strikes = dots.movementStrikes()
            if !strikes.isEmpty {
                var stems: [DrumInstrument: (rise: [Float], reference: Float)] = [:]
                let fullStem = stemRise(full, window: 4, lag: 3)
                let near = Int64(0.03 * sampleRate)
                // Bumps must be real sound, at least 4x the take's median level (not background hiss).
                let floor = full.isEmpty ? 0 : full.sorted()[full.count / 2] * 4
                for strike in strikes where settings.isActive(strike.instrument) && strike.audioSeconds >= 0 {
                    let instrument = strike.instrument
                    let strikeFrame = Int64(strike.audioSeconds * sampleRate)
                    let taken = all.filter { $0.instrument == instrument }.map(\.frame)
                    if taken.contains(where: { abs($0 - strikeFrame) <= near }) { continue }   // already a hit there
                    let stem: (rise: [Float], reference: Float)
                    if let cached = stems[instrument] {
                        stem = cached
                    } else {
                        let d = detectionStem(for: instrument)
                        stem = stemRise(d.band, window: d.window, lag: d.lag)
                        stems[instrument] = stem
                    }
                    var frame = snap(strike.audioSeconds, stem: stem, taken: taken, floor: floor)
                    if frame == nil { frame = snap(strike.audioSeconds, stem: fullStem, taken: taken, floor: floor) }
                    if frame == nil, strike.videoOnly { frame = strikeFrame }
                    guard let frame else { continue }
                    all.append(DetectedHit(instrument: instrument, frame: frame, velocity: strike.strength,
                                           byDot: true, fromMovement: true))
                }
            }
        }

        // Several detectors can find the same hit: keep one per drum within 30 ms.
        all.sort { $0.frame < $1.frame }
        let minGap = Int64(0.03 * sampleRate)
        var lastKept: [DrumInstrument: Int64] = [:]
        var result: [DetectedHit] = []
        for hit in all {
            if let previous = lastKept[hit.instrument], hit.frame - previous < minGap { continue }
            lastKept[hit.instrument] = hit.frame
            result.append(hit)
        }
        return result
    }
}

/// What the Hits timeline's waveform shows.
public enum WaveSource: String, CaseIterable, Identifiable, Sendable {
    case mix = "Mix"
    case kick = "Kick stem"
    case snare = "Snare stem"
    case toms = "Toms band"
    case cymbals = "Cymbals band"
    public var id: Self { self }
}

extension HitAnalysis {
    /// Seconds per envelope value (one 64-sample hop).
    public var hopSeconds: Double { Double(Self.hopSize) / sampleRate }

    /// Per-hop level of the chosen source, for drawing a waveform with the trigger markers on it.
    public func envelope(_ source: WaveSource) -> [Float] {
        switch source {
        case .mix: return full
        case .kick: return low
        case .snare: return high
        case .toms: return sum([1, 2, 3])
        case .cymbals: return sum([6, 7])
        }
    }
}

// MARK: - Built-in samples

/// Simple synthesized drum sounds (no downloads or licensing). Deterministic.
/// Kick and snare have five variants each; variant 0 is the original sound.
public enum SampleBank {
    public static let kickNames = ["Punch", "Deep", "Tight", "808", "Vintage", "Metal", "Metal Tight"]
    public static let snareNames = ["Crack", "Fat", "Tight", "Rimshot", "Lo-fi", "Metal", "Metal Ring"]

    /// The selectable sample names for a drum (one built-in sound for the others).
    public static func variantNames(for instrument: DrumInstrument) -> [String] {
        switch instrument {
        case .kick: return kickNames
        case .snare: return snareNames
        default: return ["Built-in"]
        }
    }

    public static func sample(_ instrument: DrumInstrument, variant: Int = 0, sampleRate: Double) -> [Float] {
        var seed = UInt32(0x1234 + 0x101 * (DrumInstrument.allCases.firstIndex(of: instrument) ?? 0))
        func noise() -> Float {
            seed = seed &* 1_664_525 &+ 1_013_904_223
            return Float(seed) / Float(UInt32.max) * 2 - 1
        }
        func make(_ seconds: Double, _ value: (Double) -> Double) -> [Float] {
            let n = Int(seconds * sampleRate)
            var out = [Float](repeating: 0, count: n)
            for i in 0..<n { out[i] = Float(value(Double(i) / sampleRate)) }
            return out
        }
        /// Pitched drum: frequency glides from `from` to `to`, amplitude decays with `decay`.
        func pitched(_ seconds: Double, from: Double, to: Double, glide: Double, decay: Double, click: Double) -> [Float] {
            var phase = 0.0
            return make(seconds) { t in
                let f = to + (from - to) * exp(-t / glide)
                phase += 2 * Double.pi * f / sampleRate
                var v = sin(phase) * exp(-t / decay)
                if t < 0.004 { v += Double(noise()) * click * exp(-t / 0.001) }
                return v
            }
        }
        /// Bright noise (second difference of white noise) with metallic partials.
        func metal(_ seconds: Double, noiseLevel: Double, noiseDecay: Double, partials: [Double],
                   partialLevel: Double, partialDecay: Double, ping: Double) -> [Float] {
            var p1: Float = 0, p2: Float = 0
            return make(seconds) { t in
                let w = noise()
                let bright = Double(w - 2 * p1 + p2) / 4
                p2 = p1; p1 = w
                var v = bright * noiseLevel * exp(-t / noiseDecay) + bright * ping * exp(-t / 0.01)
                for f in partials { v += sin(2 * Double.pi * f * t) * partialLevel * exp(-t / partialDecay) }
                return v
            }
        }

        /// Snare: decaying body tones plus first-difference noise (the wires), optional stick click.
        func snare(_ seconds: Double, tones: [(freq: Double, level: Double, decay: Double)],
                   noiseLevel: Double, noiseDecay: Double, click: Double = 0) -> [Float] {
            var previous: Float = 0
            return make(seconds) { t in
                let white = noise()
                let bright = white - previous   // first difference: tilts the noise toward the wires
                previous = white
                var body = 0.0
                for tone in tones { body += tone.level * sin(2 * Double.pi * tone.freq * t) * exp(-t / tone.decay) }
                var v = body + noiseLevel * Double(bright) * exp(-t / noiseDecay)
                if click > 0, t < 0.003 { v += click * exp(-t / 0.0007) }
                return v
            }
        }

        /// Beater click for metal kicks: a short high tone plus bright noise.
        func beaterClick(_ seconds: Double, tone: Double, level: Double, decay: Double) -> [Float] {
            var previous: Float = 0
            return make(seconds) { t in
                let white = noise()
                let bright = Double(white - previous)
                previous = white
                return (level * sin(2 * Double.pi * tone * t) + 0.6 * level * bright) * exp(-t / decay)
            }
        }
        func mix(_ a: [Float], _ b: [Float]) -> [Float] {
            var out = a.count >= b.count ? a : b
            let other = a.count >= b.count ? b : a
            for i in other.indices { out[i] += other[i] }
            return out
        }

        var out: [Float]
        switch instrument {
        case .kick:
            switch variant {
            case 5:   // Metal: tight low thump with a sharp beater click
                out = mix(pitched(0.35, from: 180, to: 55, glide: 0.012, decay: 0.12, click: 0),
                          beaterClick(0.03, tone: 3200, level: 0.9, decay: 0.004))
            case 6:   // Metal Tight: shorter and clickier, for fast double-kick parts
                out = mix(pitched(0.18, from: 200, to: 60, glide: 0.008, decay: 0.06, click: 0),
                          beaterClick(0.025, tone: 4000, level: 1.0, decay: 0.003))
            case 1:   // Deep: low, long boom
                out = pitched(0.8, from: 90, to: 40, glide: 0.05, decay: 0.35, click: 0.05)
            case 2:   // Tight: short, clicky
                out = pitched(0.25, from: 160, to: 60, glide: 0.015, decay: 0.07, click: 0.3)
            case 3:   // 808: long sub tone, gently saturated
                out = pitched(1.2, from: 70, to: 48, glide: 0.02, decay: 0.5, click: 0.02).map { Float(tanh(1.8 * Double($0))) }
            case 4:   // Vintage: rounder, softened top
                var lp: Float = 0
                out = pitched(0.5, from: 110, to: 55, glide: 0.04, decay: 0.15, click: 0.1).map { (x: Float) -> Float in
                    lp += 0.3 * (x - lp)
                    return lp
                }
            default:  // Punch (original)
                out = pitched(0.45, from: 120, to: 45, glide: 0.03, decay: 0.18, click: 0.15)
            }
        case .snare:
            switch variant {
            case 5:   // Metal: bright, cracking, squashed
                out = snare(0.3, tones: [(220, 0.6, 0.05), (400, 0.35, 0.03)], noiseLevel: 0.9, noiseDecay: 0.08, click: 0.8)
                    .map { Float(tanh(2.2 * Double($0))) }
            case 6:   // Metal Ring: higher tuned, with more ring
                out = snare(0.45, tones: [(260, 0.5, 0.12), (520, 0.3, 0.15), (1100, 0.12, 0.1)],
                            noiseLevel: 0.7, noiseDecay: 0.09, click: 0.6)
            case 1:   // Fat: lower, longer body and wires
                out = snare(0.4, tones: [(160, 0.7, 0.09), (280, 0.3, 0.06)], noiseLevel: 0.6, noiseDecay: 0.16)
            case 2:   // Tight: high, short
                out = snare(0.2, tones: [(240, 0.5, 0.03)], noiseLevel: 0.8, noiseDecay: 0.06)
            case 3:   // Rimshot: ringing high tones and a stick click
                out = snare(0.25, tones: [(450, 0.8, 0.02), (900, 0.4, 0.015)], noiseLevel: 0.4, noiseDecay: 0.05, click: 0.6)
            case 4:   // Lo-fi: the original, then 6-bit and sample-and-hold every 4 samples
                let source = snare(0.3, tones: [(185, 0.5, 0.06), (330, 0.3, 0.04)], noiseLevel: 0.7, noiseDecay: 0.11)
                let peak = max(source.map { abs($0) }.max() ?? 1, 1e-6)
                var held: Float = 0
                out = source.enumerated().map { (pair: (offset: Int, element: Float)) -> Float in
                    if pair.offset % 4 == 0 { held = (pair.element / peak * 31).rounded() / 31 * peak }
                    return held
                }
            default:  // Crack (original)
                out = snare(0.3, tones: [(185, 0.5, 0.06), (330, 0.3, 0.04)], noiseLevel: 0.7, noiseDecay: 0.11)
            }
        case .tom1: out = pitched(0.7, from: 230, to: 190, glide: 0.05, decay: 0.18, click: 0.1)
        case .tom2: out = pitched(0.7, from: 180, to: 150, glide: 0.05, decay: 0.22, click: 0.1)
        case .tom3: out = pitched(0.8, from: 140, to: 115, glide: 0.06, decay: 0.27, click: 0.1)
        case .tom4: out = pitched(0.9, from: 105, to: 85, glide: 0.06, decay: 0.32, click: 0.1)
        case .crash:
            out = metal(2.0, noiseLevel: 0.6, noiseDecay: 0.6, partials: [3200, 4570, 5810, 7230],
                        partialLevel: 0.06, partialDecay: 0.8, ping: 0.4)
        case .ride1:
            out = metal(1.5, noiseLevel: 0.08, noiseDecay: 0.7, partials: [2840, 4120, 5390, 6510],
                        partialLevel: 0.2, partialDecay: 0.5, ping: 0.3)
        case .ride2:
            out = metal(1.5, noiseLevel: 0.08, noiseDecay: 0.7, partials: [2560, 3710, 4850, 5860],
                        partialLevel: 0.2, partialDecay: 0.45, ping: 0.3)
        case .hihat:
            out = metal(0.15, noiseLevel: 1.0, noiseDecay: 0.025, partials: [],
                        partialLevel: 0, partialDecay: 1, ping: 0.2)
        }
        let peak = out.map { abs($0) }.max() ?? 1
        let target: Float = instrument.group == .cymbals ? 0.7 : 0.9
        if peak > 0 { for i in out.indices { out[i] *= target / peak } }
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
        // Only synthesize the sounds that are actually used, once per drum and chosen variant.
        var sounds: [[Float]] = []
        var indexOf: [String: Int] = [:]
        var built: [Event] = []
        for hit in hits {
            let channel = settings[hit.instrument]
            guard settings.isActive(hit.instrument), channel.blend > 0 else { continue }
            let key = "\(hit.instrument.rawValue)#\(channel.sampleVariant)"
            let index: Int
            if let existing = indexOf[key] {
                index = existing
            } else {
                index = sounds.count
                indexOf[key] = index
                sounds.append(SampleBank.sample(hit.instrument, variant: channel.sampleVariant, sampleRate: sampleRate))
            }
            built.append(Event(frame: hit.frame, sampleIndex: index, gain: channel.blend / 100 * hit.velocity))
        }
        samples = sounds
        maxLength = sounds.map(\.count).max() ?? 0
        events = built.sorted { $0.frame < $1.frame }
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
// 2026-11-28 — Claude (Claude Code), owner-approved ("do all the triggers"): 1C — ten drums, tom and
// cymbal groups, octave-band fingerprints with owner teaching (calibration), extra detectors, new samples.
// 2026-11-28 — Claude (Claude Code), owner-approved ("start off with just kick and snare"): owner-tunable
// hidden detection stems for kick and snare (DetectionBand, StemFilter, stem retuning, separation in dB).
// 2026-11-28 — Claude (Claude Code), owner-approved ("5 snare and 5 bass samples"): five synthesized kick and
// five snare variants (SampleBank.variantNames), per-drum sampleVariant, layer builds only the sounds in use.
// 2026-11-28 — Claude (Claude Code), owner-approved: hybrid dots — hits(settings:calibration:dots:) lets a
// clearly moving dot relabel a hit (always, or only when the sound match is unsure); DetectedHit.byDot.
// 2026-11-28 — Claude (Claude Code), owner-approved: 15% presence floor for kick and snare onsets (cloud run #11
// found kicks on every snare in a snare-only take).
// 2026-11-28 — Claude (Claude Code), owner-approved ("add metal snare and kick samples"): Metal and Metal Tight
// kicks (beater click), Metal and Metal Ring snares.
// 2026-11-28 — Claude (Claude Code), owner-approved ("triggering timeline to reconcile", "pots and pans"): HitEdits
// (remove/relabel/add, matched within 10 ms), DetectedHit.edited, any-sound detector labelled only by dots.
// 2026-11-28 — Claude (Claude Code), owner-approved ("see where it's triggering on the peaks"): WaveSource and
// HitAnalysis.envelope for the Hits timeline waveform.
// 2026-11-28 — Claude (Claude Code), owner-approved: movement-only dot hits (snapped to sound within 40 ms);
// DetectedHit.fromMovement.
// 2026-11-28 — Claude (Claude Code), owner-approved: dot strokes snap to the strongest bump in the drum's own
// stem within 25 ms (skipping the ring after found hits); "catch fast notes" needs that bump, "movement alone" does not.
