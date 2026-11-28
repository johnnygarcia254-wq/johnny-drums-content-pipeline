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
        settings.snare.enabled = false
        XCTAssertEqual(analysis.hits(settings: settings).count, kicks.count, "disabled snare must give no snare hits")
    }

    func testSampleLayerPlacesSampleAtItsFrameAcrossBlocks() {
        var settings = TriggerSettings()
        settings.kick.blend = 100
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
}

// 2026-11-28 — Claude (Claude Code), owner-approved: new tests for milestone 1B (detection timing on
// synthetic hits, sample placement across render blocks).
