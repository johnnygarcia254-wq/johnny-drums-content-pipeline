import XCTest
@testable import DrumReelsCore

/// Hybrid visual dots on synthetic material: the audio sets the timing, the dot picks the drum.
final class VisualDotsTests: XCTestCase {
    let rate = 48_000.0

    func testDotRelabelsAHitButTheAudioKeepsTheTiming() {
        let snareTimes = [1.0, 2.0, 3.0, 4.0, 5.0]
        var x = [Float](repeating: 0, count: Int(6 * rate))
        let snare = SampleBank.sample(.snare, sampleRate: rate)
        for t in snareTimes {
            let start = Int(t * rate)
            for j in 0..<snare.count where start + j < x.count { x[start + j] += snare[j] }
        }
        let analysis = HitAnalysis(mono: x, sampleRate: rate)

        // A 30 fps, 36 × 20 grid. At each hit the snare dot's area changes for one frame just before the
        // sound, except at 2.0 s, where the hi-hat dot's area changes instead.
        let columns = 36, rows = 20, fps = 30.0
        let frameCount = Int(6 * fps)
        var frames = [UInt8](repeating: 100, count: frameCount * columns * rows)
        func paint(_ frame: Int, _ cx: Int, _ cy: Int) {
            for j in (cy - 2)...(cy + 2) { for i in (cx - 2)...(cx + 2) { frames[frame * columns * rows + j * columns + i] = 220 } }
        }
        let snareCell = (x: 10, y: 10), hatCell = (x: 26, y: 10)
        for t in snareTimes {
            let f = Int(t * fps) - 1
            if t == 2.0 { paint(f, hatCell.x, hatCell.y) } else { paint(f, snareCell.x, snareCell.y) }
        }
        let grid = MotionGrid(columns: columns, rows: rows, times: (0..<frameCount).map { Double($0) / fps }, frames: frames)
        var dots = DotSettings()
        dots.setZone(VisualZone(instrument: .snare, x: (Float(snareCell.x) + 0.5) / Float(columns),
                                y: (Float(snareCell.y) + 0.5) / Float(rows)))
        dots.setZone(VisualZone(instrument: .hihat, x: (Float(hatCell.x) + 0.5) / Float(columns),
                                y: (Float(hatCell.y) + 0.5) / Float(rows)))
        let evidence = DotEvidence(grid: grid, settings: dots, audioStartSeconds: 0)

        let plain = analysis.hits(settings: TriggerSettings())
        XCTAssertEqual(plain.filter { $0.instrument == .snare }.count, 5)
        XCTAssertFalse(plain.contains { $0.instrument == .hihat }, "an untaught hi-hat must not trigger without a dot")
        XCTAssertFalse(plain.contains { $0.instrument == .kick }, "a snare-only take must give no kicks")

        let hits = analysis.hits(settings: TriggerSettings(), dots: evidence)
        for t in snareTimes {
            let near = hits.filter { abs(Double($0.frame) / rate - t) < 0.002 }
            let expected: DrumInstrument = t == 2.0 ? .hihat : .snare
            XCTAssertEqual(near.map(\.instrument), [expected], "at \(t): \(near)")
        }
        XCTAssertTrue(hits.contains { $0.instrument == .hihat && $0.byDot })

        // A dot that is switched off has no say.
        dots.setZone(VisualZone(instrument: .hihat, x: (Float(hatCell.x) + 0.5) / Float(columns),
                                y: (Float(hatCell.y) + 0.5) / Float(rows), enabled: false))
        let off = analysis.hits(settings: TriggerSettings(), dots: DotEvidence(grid: grid, settings: dots, audioStartSeconds: 0))
        XCTAssertFalse(off.contains { $0.instrument == .hihat })
    }

    /// Pots and pans: a sound that is nothing like a drum still triggers when a dot moves with it.
    func testAnySoundTriggersThroughADot() {
        let times = [1.0, 2.0, 3.0, 4.0]
        var x = [Float](repeating: 0, count: Int(5 * rate))
        let n = Int(0.6 * rate)
        for t in times {   // a "pan": two clangy partials and a tiny click
            let start = Int(t * rate)
            for j in 0..<n where start + j < x.count {
                let s = Double(j) / rate
                var v = 0.7 * sin(2 * Double.pi * 620 * s) * exp(-s / 0.25) + 0.3 * sin(2 * Double.pi * 1480 * s) * exp(-s / 0.15)
                if s < 0.003 { v += 0.2 * exp(-s / 0.001) }
                x[start + j] += Float(v * 0.8)
            }
        }
        let analysis = HitAnalysis(mono: x, sampleRate: rate)
        XCTAssertFalse(analysis.hits(settings: TriggerSettings()).contains { $0.instrument == .tom2 })

        let columns = 36, rows = 20, fps = 30.0
        let frameCount = Int(5 * fps)
        var frames = [UInt8](repeating: 90, count: frameCount * columns * rows)
        for t in times {
            let f = Int(t * fps) - 1
            for j in 8...12 { for i in 4...8 { frames[f * columns * rows + j * columns + i] = 230 } }
        }
        let grid = MotionGrid(columns: columns, rows: rows, times: (0..<frameCount).map { Double($0) / fps }, frames: frames)
        var dots = DotSettings()
        dots.setZone(VisualZone(instrument: .tom2, x: 6.5 / Float(columns), y: 10.5 / Float(rows)))
        let hits = analysis.hits(settings: TriggerSettings(), dots: DotEvidence(grid: grid, settings: dots, audioStartSeconds: 0))
        for t in times {
            XCTAssertTrue(hits.contains { $0.instrument == .tom2 && abs(Double($0.frame) / rate - t) < 0.002 },
                          "pan hit at \(t) should trigger Tom 2 through its dot")
        }
    }

    /// "Fire on movement alone": strikes trigger with no sound (about one frame of timing), and snap to a
    /// sound when one starts within 40 ms. Off, the same movement triggers nothing.
    func testMovementAloneFiresAndSnapsToSound() {
        let strikeTimes = [1.0, 2.0, 3.0, 4.0]
        var x = [Float](repeating: 0, count: Int(5 * rate))
        var seed: UInt32 = 3
        for i in x.indices {   // quiet room
            seed = seed &* 1_664_525 &+ 1_013_904_223
            x[i] = (Float(seed) / Float(UInt32.max) * 2 - 1) * 0.001
        }
        // Only the strike at 3.0 s makes a sound (a soft pad tap starting 10 ms after the frame change).
        let soundStart = 3.0 - 1.0 / 30 / 2 + 0.01
        for j in 0..<Int(0.15 * rate) {
            let t = Double(j) / rate
            x[Int(soundStart * rate) + j] += Float(0.4 * sin(2 * Double.pi * 300 * t) * exp(-t / 0.03))
        }
        let analysis = HitAnalysis(mono: x, sampleRate: rate)

        let columns = 36, rows = 20, fps = 30.0
        let frameCount = Int(5 * fps)
        var frames = [UInt8](repeating: 90, count: frameCount * columns * rows)
        for t in strikeTimes {
            let f = Int(t * fps)
            for j in 8...12 { for i in 20...24 { frames[f * columns * rows + j * columns + i] = 230 } }
        }
        let grid = MotionGrid(columns: columns, rows: rows, times: (0..<frameCount).map { Double($0) / fps }, frames: frames)
        var dots = DotSettings()
        dots.setZone(VisualZone(instrument: .snare, x: 22.5 / Float(columns), y: 10.5 / Float(rows), videoOnly: true))
        let hits = analysis.hits(settings: TriggerSettings(), dots: DotEvidence(grid: grid, settings: dots, audioStartSeconds: 0))
        let snares = hits.filter { $0.instrument == .snare }
        XCTAssertEqual(snares.count, strikeTimes.count, "one hit per strike: \(snares.map { Double($0.frame) / rate })")
        for t in strikeTimes where t != 3.0 {
            XCTAssertTrue(snares.contains { $0.fromMovement && abs(Double($0.frame) / rate - t) <= 1.0 / fps },
                          "silent strike at \(t) should fire from movement within one frame")
        }
        XCTAssertTrue(snares.contains { abs(Double($0.frame) / rate - soundStart) < 0.002 },
                      "the strike with a sound should land on the sound")

        dots.setZone(VisualZone(instrument: .snare, x: 22.5 / Float(columns), y: 10.5 / Float(rows), videoOnly: false))
        let off = analysis.hits(settings: TriggerSettings(), dots: DotEvidence(grid: grid, settings: dots, audioStartSeconds: 0))
        XCTAssertFalse(off.contains { $0.fromMovement }, "movement-only firing must be off when the switch is off")
    }

    /// The owner's report: fast snare fills lose their quieter 16th notes. Sixteen notes 60 ms apart (16ths
    /// at 250 BPM), accents on every fourth, the rest at a quarter of the level. Sound alone finds only the
    /// accents; with a "catch fast notes" dot (60 fps video), nearly every note is found, each within 2 ms.
    func testCatchFastNotesFindsAFastFill() {
        let snare = SampleBank.sample(.snare, sampleRate: rate)
        var x = [Float](repeating: 0, count: Int(4 * rate))
        var seed: UInt32 = 7
        for i in x.indices {
            seed = seed &* 1_664_525 &+ 1_013_904_223
            x[i] = (Float(seed) / Float(UInt32.max) * 2 - 1) * 0.001
        }
        let fill = (0..<16).map { 1.5 + 0.06 * Double($0) }
        var strokes: [(Double, Float)] = [(0.5, 1), (1.0, 1)]
        for (i, t) in fill.enumerated() { strokes.append((t, i % 4 == 0 ? 1 : 0.25)) }
        for (t, gain) in strokes {
            let start = Int(t * rate)
            for j in 0..<snare.count where start + j < x.count { x[start + j] += gain * snare[j] }
        }
        let analysis = HitAnalysis(mono: x, sampleRate: rate)
        func found(_ hits: [DetectedHit]) -> Int {
            fill.filter { t in hits.contains { $0.instrument == .snare && abs(Double($0.frame) / rate - t) < 0.002 } }.count
        }
        let soundOnly = analysis.hits(settings: TriggerSettings())
        XCTAssertLessThanOrEqual(found(soundOnly), 6, "sound alone should miss most quiet fill notes (the reported problem)")

        let columns = 36, rows = 20, fps = 60.0
        let frameCount = Int(4 * fps)
        var frames = [UInt8](repeating: 90, count: frameCount * columns * rows)
        for (t, _) in strokes {   // the stick lands in the dot at every stroke
            let f = Int((t * fps).rounded())
            for j in 8...12 { for i in 14...18 { frames[f * columns * rows + j * columns + i] = 230 } }
        }
        let grid = MotionGrid(columns: columns, rows: rows, times: (0..<frameCount).map { Double($0) / fps }, frames: frames)
        var dots = DotSettings()
        dots.setZone(VisualZone(instrument: .snare, x: 16.5 / Float(columns), y: 10.5 / Float(rows), catchFastNotes: true))
        let hybrid = analysis.hits(settings: TriggerSettings(), dots: DotEvidence(grid: grid, settings: dots, audioStartSeconds: 0))
        XCTAssertGreaterThanOrEqual(found(hybrid), 15, "hybrid found \(found(hybrid))/16 fill notes")
        let snares = hybrid.filter { $0.instrument == .snare }
        XCTAssertLessThanOrEqual(snares.count, strokes.count + 1, "no pile of extra snares: \(snares.map { Double($0.frame) / rate })")
    }

    func testOldSavedDotsStillLoad() throws {
        let json = #"{"zones":[{"instrument":"snare","x":0.3,"y":0.4,"radius":0.1,"enabled":true}],"sensitivity":50,"dotDecides":true}"#
        let dots = try JSONDecoder().decode(DotSettings.self, from: Data(json.utf8))
        XCTAssertEqual(dots.zones.first?.videoOnly, false)
        XCTAssertEqual(dots.zones.first?.x ?? 0, 0.3, accuracy: 1e-6)
    }

    func testMotionGridReadsTheVideoAndSeesTheFlashes() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("DotsTest-\(UUID().uuidString)")
        let fixture = try await SyntheticMovieFactory.make(in: dir)
        let grid = try await MotionGrid.read(videoURL: fixture.url)
        XCTAssertEqual(grid.columns, 36)
        XCTAssertEqual(Double(grid.times.count), fixture.duration * 30, accuracy: 2)
        XCTAssertEqual(grid.displayAspect, 320.0 / 240.0, accuracy: 0.1)
        let motion = grid.motion(in: VisualZone(instrument: .snare, x: 0.5, y: 0.5, radius: 0.1))
        let typical = max(motion.sorted()[motion.count / 2], 0.5)
        for t in fixture.hitTimes {
            let near = grid.times.indices.filter { abs(grid.times[$0] - t) <= 0.05 }
            let peak = near.map { motion[$0] }.max() ?? 0
            XCTAssertGreaterThan(peak, 5 * typical, "flash at \(t) not seen")
        }
    }
}

// 2026-11-28 — Claude (Claude Code), owner-approved: new tests for the hybrid visual dots.
// 2026-11-28 — Claude (Claude Code), owner-approved: also checks a snare-only take gives no kicks (presence floor).
// 2026-11-28 — Claude (Claude Code), owner-approved: any-sound (pots and pans) dot test.
// 2026-11-28 — Claude (Claude Code), owner-approved: movement-alone firing test and old-dot loading test.
// 2026-11-28 — Claude (Claude Code), owner-approved: fast-fill test for the "catch fast notes" hybrid.
