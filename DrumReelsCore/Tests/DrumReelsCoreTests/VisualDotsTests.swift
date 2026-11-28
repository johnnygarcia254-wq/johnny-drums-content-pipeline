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
