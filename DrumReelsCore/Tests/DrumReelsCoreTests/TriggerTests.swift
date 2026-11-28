import XCTest
@testable import DrumReelsCore

/// Milestone 1B first slice, on synthetic material only (built-in kick and snare at known frames).
/// These do not measure accuracy on real takes; that needs the owner's recordings.
final class TriggerTests: XCTestCase {
    let rate = 48_000.0

    func makeTake(kicks: [Double], snares: [Double], duration: Double) -> [Float] {
        var x = [Float](repeating: 0, count: Int(duration * rate))
        var seed: UInt32 = 7
        for i in x.indices {   // quiet noise floor
            seed = seed &* 1_664_525 &+ 1_013_904_223
            x[i] = (Float(seed) / Float(UInt32.max) * 2 - 1) * 0.001
        }
        let kick = SampleBank.sample(.kick, sampleRate: rate)
        let snare = SampleBank.sample(.snare, sampleRate: rate)
        for (times, sound) in [(kicks, kick), (snares, snare)] {
            for t in times {
                let start = Int(t * rate)
                for j in 0..<sound.count where start + j < x.count { x[start + j] += sound[j] }
            }
        }
        return x
    }

    func testFindsKickAndSnareOnsetsWithin2ms() {
        let kicks = [0.5, 1.5, 2.5, 3.5, 4.5]
        let snares = [1.0, 2.0, 3.0, 4.0, 5.0]
        let analysis = HitAnalysis(mono: makeTake(kicks: kicks, snares: snares, duration: 6), sampleRate: rate)
        let k = analysis.hits(for: .kick, sensitivity: 50)
        let s = analysis.hits(for: .snare, sensitivity: 50)
        XCTAssertEqual(k.count, kicks.count, "kick hits at \(k.map { Double($0.frame) / rate })")
        XCTAssertEqual(s.count, snares.count, "snare hits at \(s.map { Double($0.frame) / rate })")
        for (hit, t) in zip(k, kicks) { XCTAssertEqual(Double(hit.frame) / rate, t, accuracy: 0.002, "kick at \(t)") }
        for (hit, t) in zip(s, snares) { XCTAssertEqual(Double(hit.frame) / rate, t, accuracy: 0.002, "snare at \(t)") }

        var settings = TriggerSettings()
        settings[.snare].enabled = false
        XCTAssertEqual(analysis.hits(settings: settings).count, kicks.count, "disabled snare must give no snare hits")
    }

    /// Retuning a stem to the same band must change nothing; a clean synthetic take must stand out clearly.
    func testDetectionStemRetuningAndSeparation() {
        let kicks = [0.5, 1.5, 2.5, 3.5, 4.5]
        let snares = [1.0, 2.0, 3.0, 4.0, 5.0]
        let mono = makeTake(kicks: kicks, snares: snares, duration: 6)
        let analysis = HitAnalysis(mono: mono, sampleRate: rate)
        XCTAssertEqual(analysis.detectionBand(for: .kick), DrumInstrument.kick.defaultDetectionBand)

        for instrument in [DrumInstrument.kick, .snare] {
            let band = instrument.defaultDetectionBand
            let levels = HitAnalysis.stemLevels(mono: mono, sampleRate: rate, band: band)
            let retuned = analysis.replacingStem(instrument, band: band, levels: levels)
            XCTAssertEqual(retuned.hits(for: instrument, sensitivity: 50), analysis.hits(for: instrument, sensitivity: 50),
                           "same band must give the same \(instrument) hits")
            let db = analysis.separationDB(for: instrument, sensitivity: 50) ?? 0
            XCTAssertGreaterThan(db, 10, "\(instrument) hits should stand out clearly on synthetic material")
        }

        // A snare stem moved to the body (150–400 Hz) is a different stem: the band is recorded.
        let body = DetectionBand(low: 150, high: 400)
        let moved = analysis.replacingStem(.snare, band: body,
                                           levels: HitAnalysis.stemLevels(mono: mono, sampleRate: rate, band: body))
        XCTAssertEqual(moved.detectionBand(for: .snare), body)
    }

    /// Seven distinct, usable kick and snare samples (incl. two metal each), and the layer plays the chosen one.
    func testKickAndSnareVariants() {
        for instrument in [DrumInstrument.kick, .snare] {
            XCTAssertEqual(SampleBank.variantNames(for: instrument).count, 7)
            var seen: [[Float]] = []
            for variant in 0..<7 {
                let s = SampleBank.sample(instrument, variant: variant, sampleRate: rate)
                XCTAssertGreaterThan(s.count, Int(0.1 * rate), "\(instrument) \(variant) too short")
                let peak = s.map { abs($0) }.max() ?? 0
                XCTAssertEqual(peak, 0.9, accuracy: 0.01, "\(instrument) \(variant) peak")
                XCTAssertFalse(s.contains { !$0.isFinite }, "\(instrument) \(variant) has a bad sample")
                XCTAssertFalse(seen.contains(s), "\(instrument) \(variant) duplicates another variant")
                seen.append(s)
            }
        }
        XCTAssertEqual(SampleBank.sample(.kick, sampleRate: rate), SampleBank.sample(.kick, variant: 0, sampleRate: rate))

        var settings = TriggerSettings()
        settings[.snare].blend = 100
        settings[.snare].sampleVariant = 3
        let layer = SampleLayer(hits: [DetectedHit(instrument: .snare, frame: 0, velocity: 1)], settings: settings, sampleRate: rate)
        let rimshot = SampleBank.sample(.snare, variant: 3, sampleRate: rate)
        var out = [Float](repeating: 0, count: rimshot.count)
        out.withUnsafeMutableBufferPointer { layer.add(into: $0.baseAddress!, startFrame: 0, count: $0.count) }
        XCTAssertEqual(out, rimshot, "the layer must play the chosen variant")
    }

    /// The owner's fixes: remove, relabel and add, matched within 10 ms of the detected position.
    func testHitEdits() {
        let hits = [DetectedHit(instrument: .kick, frame: 1000, velocity: 1),
                    DetectedHit(instrument: .snare, frame: 48_000, velocity: 1),
                    DetectedHit(instrument: .snare, frame: 96_000, velocity: 1)]
        var edits = HitEdits()
        edits.remove(hits[0])
        edits.relabel(hits[1], to: .tom2)
        edits.add(.crash, frame: 72_000)
        // Re-detection moved the hits by a few samples; edits must still apply.
        let shifted = hits.map { DetectedHit(instrument: $0.instrument, frame: $0.frame + 100, velocity: $0.velocity) }
        let result = edits.apply(to: shifted, sampleRate: rate)
        XCTAssertEqual(result.map(\.instrument), [.tom2, .crash, .snare])
        XCTAssertTrue(result[0].edited && result[1].edited && !result[2].edited)
        XCTAssertEqual(edits.count, 3)

        edits.remove(result[1])   // a hand-added hit is simply dropped
        XCTAssertTrue(edits.added.isEmpty)
    }

    func testSampleLayerPlacesSampleAtItsFrameAcrossBlocks() {
        var settings = TriggerSettings()
        settings[.kick].blend = 100
        let layer = SampleLayer(hits: [DetectedHit(instrument: .kick, frame: 1000, velocity: 1)],
                                settings: settings, sampleRate: rate)
        let kick = SampleBank.sample(.kick, sampleRate: rate)
        var out = [Float](repeating: 0, count: 1000 + kick.count + 500)
        out.withUnsafeMutableBufferPointer { p in
            var start = 0
            while start < p.count {   // odd block size so the sample straddles block edges
                let n = min(3000, p.count - start)
                layer.add(into: p.baseAddress! + start, startFrame: Int64(start), count: n)
                start += n
            }
        }
        XCTAssertEqual(out[999], 0)
        for j in stride(from: 0, to: kick.count, by: 97) {
            XCTAssertEqual(out[1000 + j], kick[j], accuracy: 1e-6)
        }
        XCTAssertEqual(out[1000 + kick.count], 0)
    }

    /// Teach one example of each drum, then check that later hits are found and labelled.
    /// Synthetic sounds repeat exactly, so this checks the mechanism, not real-world accuracy.
    func testTaughtDrumsAreFoundAndLabelled() {
        let plan: [(Double, DrumInstrument)] = [
            (0.5, .kick), (1.0, .snare), (1.5, .tom1), (2.0, .tom2), (2.5, .tom3), (3.0, .tom4),
            (3.5, .hihat), (4.0, .crash), (6.0, .ride1), (7.5, .ride2),
            (9.0, .kick), (9.5, .snare), (10.0, .tom1), (10.5, .tom2), (11.0, .tom3), (11.5, .tom4),
            (12.0, .hihat), (12.5, .crash), (14.5, .ride1), (16.0, .ride2)
        ]
        var x = makeTake(kicks: [], snares: [], duration: 17.6)
        var sounds: [DrumInstrument: [Float]] = [:]
        for (t, instrument) in plan {
            let sound = sounds[instrument] ?? SampleBank.sample(instrument, sampleRate: rate)
            sounds[instrument] = sound
            let start = Int(t * rate)
            for j in 0..<sound.count where start + j < x.count { x[start + j] += sound[j] }
        }
        let analysis = HitAnalysis(mono: x, sampleRate: rate)

        var calibration = TriggerCalibration()
        for (t, instrument) in plan.prefix(10) {
            // Teach the way the app does: from a playhead 60 ms after the hit.
            let onset = analysis.onsetNear(frame: Int64((t + 0.06) * rate), within: Int64(0.15 * rate))
            XCTAssertNotNil(onset, "no onset found near \(t)")
            if let onset {
                XCTAssertEqual(Double(onset) / rate, t, accuracy: 0.002, "teaching onset for \(instrument)")
                if let f = analysis.features(at: onset) { calibration.add(f, for: instrument) }
            }
        }
        XCTAssertTrue(DrumInstrument.allCases.allSatisfy { calibration.isTaught($0) })

        let hits = analysis.hits(settings: TriggerSettings(), calibration: calibration)
        for (t, instrument) in plan.suffix(10) {
            let near = hits.filter { abs(Double($0.frame) / rate - t) < 0.002 }
            XCTAssertTrue(near.contains { $0.instrument == instrument },
                          "expected \(instrument) at \(t), found \(near.map(\.instrument))")
        }

        var settings = TriggerSettings()
        settings.cymbalsEnabled = false
        let noCymbals = analysis.hits(settings: settings, calibration: calibration)
        XCTAssertFalse(noCymbals.contains { $0.instrument.group == .cymbals }, "cymbal group switch must silence all cymbals")
    }
}

// 2026-11-28 — Claude (Claude Code), owner-approved: new tests for milestone 1B (detection timing on
// synthetic hits, sample placement across render blocks).
// 2026-11-28 — Claude (Claude Code), owner-approved: 1C test (teach from the playhead, label all ten drums,
// group switch); settings use the per-drum subscript.
// 2026-11-28 — Claude (Claude Code), owner-approved: test for retuning kick/snare detection stems and the separation measure.
// 2026-11-28 — Claude (Claude Code), owner-approved: test for the five kick and snare variants.
// 2026-11-28 — Claude (Claude Code), owner-approved: variant test now covers the seven kicks and snares.
// 2026-11-28 — Claude (Claude Code), owner-approved: hit edits test.
