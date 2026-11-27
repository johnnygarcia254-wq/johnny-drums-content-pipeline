import XCTest
@testable import DrumReelsCore

final class SettingsTests: XCTestCase {
    func testCodableRoundTrip() throws {
        var s = KitStripSettings()
        s.levelDB = -4.5
        s.eqBands[1].gainDB = 6
        s.reverb.room = .plate
        let data = try JSONEncoder().encode(s)
        XCTAssertEqual(try JSONDecoder().decode(KitStripSettings.self, from: data), s)
    }

    func testClampingKeepsUnitRanges() {
        var s = KitStripSettings()
        s.levelDB = 99
        s.eqBands[0].gainDB = -99
        s.eqBands[0].frequency = 5
        s.compressor.thresholdDB = -99
        s.compressor.attackSeconds = 0
        s.reverb.wetPercent = 300
        let c = s.clamped()
        XCTAssertEqual(c.levelDB, 12)
        XCTAssertEqual(c.eqBands[0].gainDB, -18)
        XCTAssertEqual(c.eqBands[0].frequency, 20)
        XCTAssertEqual(c.compressor.thresholdDB, -40)
        XCTAssertEqual(c.compressor.attackSeconds, 0.0001)
        XCTAssertEqual(c.reverb.wetPercent, 100)
    }

    func testBypassGainIsUnity() {
        var s = KitStripSettings()
        s.levelDB = -6
        XCTAssertEqual(s.outputGain, 0.501, accuracy: 0.001)
        s.processingBypassed = true
        XCTAssertEqual(s.outputGain, 1)
    }

    func testListenModesNeverDouble() {
        for mode in ListenMode.allCases {
            let v = mode.trackVolumes
            XCTAssertEqual(v.original + v.processed, 1)
            XCTAssertTrue(v.original == 0 || v.processed == 0)
        }
    }
}

final class OffsetEstimatorTests: XCTestCase {
    func burstSignal(count: Int, shift: Int) -> [Float] {
        var x = [Float](repeating: 0, count: count)
        var seed: UInt32 = 7
        for hit in stride(from: 2000, to: count - 2000, by: 7919) {
            for i in 0..<300 where hit + shift + i < count && hit + shift + i >= 0 {
                seed = seed &* 1_664_525 &+ 1_013_904_223
                x[hit + shift + i] = Float(Int32(bitPattern: seed)) / Float(Int32.max) * expf(-Float(i) / 60)
            }
        }
        return x
    }

    func testFindsKnownShiftBothDirections() {
        for shift in [-123, 0, 37, 480] {
            let ref = burstSignal(count: 48_000, shift: 0)
            let cand = burstSignal(count: 48_000, shift: shift)
            let est = SyncAnalyzer.estimateOffset(reference: ref, candidate: cand, maxLag: 960)
            XCTAssertEqual(est.lagSamples, Double(shift), accuracy: 0.2, "shift \(shift)")
            XCTAssertGreaterThan(est.correlation, 0.99)
            XCTAssertFalse(est.hitLimit)
        }
    }

    func testFlagsShiftBeyondSearchRange() {
        let ref = burstSignal(count: 48_000, shift: 0)
        let cand = burstSignal(count: 48_000, shift: 2000)
        let est = SyncAnalyzer.estimateOffset(reference: ref, candidate: cand, maxLag: 500)
        let m = SyncMeasurement(windowStartSeconds: 0, windowSeconds: 1, offsetMilliseconds: est.lagSamples / 48,
                                correlation: est.correlation, hitSearchLimit: est.hitLimit)
        XCTAssertFalse(m.isReliable, "out-of-range shift must not be reported as a reliable offset")
    }
}
